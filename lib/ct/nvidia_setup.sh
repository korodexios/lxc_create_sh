#!/usr/bin/env bash
# ===============================================================================
# Runs INSIDE a Debian/Ubuntu container (copied there by lxc_install_nvidia.sh).
# Installs the NVIDIA user-space driver (no kernel module — the host provides it),
# optionally the CUDA toolkit, dev/AI packages, AI data paths (AI_CORE) and
# uv + huggingface_hub. Docker GPU support is done by nvidia_docker.sh.
#
# Options: --run FILE --version VER [--cuda none|latest|X.Y] [--dev 0|1]
#          [--ai-core PATH] [--uv 0|1] [--python 3.13] [--users a,b] [--hf-token FILE]
# ===============================================================================

set -euo pipefail

RUN="" VERSION="" CUDA=none DEV=1 AI_CORE="" UV=0 PYTHON_VERSION=3.13 USERS="" HF_TOKEN=""
while (( $# )); do
    case "$1" in
        --run) RUN="$2" ;;
        --version) VERSION="$2" ;;
        --cuda) CUDA="$2" ;;
        --dev) DEV="$2" ;;
        --ai-core) AI_CORE="$2" ;;
        --uv) UV="$2" ;;
        --python) PYTHON_VERSION="$2" ;;
        --users) USERS="$2" ;;
        --hf-token) HF_TOKEN="$2" ;;
        *) echo "Unknown option $1" >&2; exit 1 ;;
    esac
    shift 2
done
[[ -n "$RUN" && -n "$VERSION" ]] || { echo "--run and --version are required" >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8 LC_ALL=C.UTF-8
APT=(apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Finish a previously interrupted installation (e.g. after the disk was full)
dpkg --configure -a || true
warn() { echo "WARNING: $*" >&2; }

# shellcheck disable=SC1091
. /etc/os-release
case "$(dpkg --print-architecture)" in
    amd64) CUDA_ARCH=x86_64 ;;
    arm64) CUDA_ARCH=sbsa ;;
    *) CUDA_ARCH="" ;;
esac

IFS=',' read -ra USER_LIST <<< "${USERS//[[:space:]]/}"

# Install only the packages that exist in the enabled repositories
apt_install_available() {
    local p
    local -a ok=()
    for p in "$@"; do
        if apt-cache show "$p" >/dev/null 2>&1; then ok+=("$p"); else warn "package $p not available, skipped"; fi
    done
    if (( ${#ok[@]} > 0 )); then "${APT[@]}" install "${ok[@]}"; fi
}

version_le() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; }

# Load profile.d snippets also in non-login shells (pct enter, terminals)
hook_bashrc() {
    local marker="# lxc_create_sh: profile.d hook"
    if ! grep -qF "$marker" /etc/bash.bashrc 2>/dev/null; then
        cat >> /etc/bash.bashrc <<EOF

$marker
for f in /etc/profile.d/cuda.sh /etc/profile.d/ai-core.sh; do [ -r "\$f" ] && . "\$f"; done
unset f
EOF
    fi
}

user_home() { getent passwd "$1" | cut -d: -f6; }

# ------------------------------------------------------------------------------
echo "--- Prerequisites ---"
"${APT[@]}" update
"${APT[@]}" install ca-certificates curl wget gnupg pkg-config libglvnd-dev kmod

# ------------------------------------------------------------------------------
installed_version() {
    local f
    for f in /usr/lib/*/libnvidia-ml.so.*.* /usr/lib/libnvidia-ml.so.*.* /usr/lib64/libnvidia-ml.so.*.*; do
        if [[ -f "$f" ]]; then printf '%s' "${f##*.so.}"; return 0; fi
    done
    return 0
}

CURRENT="$(installed_version)"
if [[ "$CURRENT" == "$VERSION" ]]; then
    echo "--- NVIDIA driver $VERSION already installed ---"
else
    echo "--- Installing NVIDIA user-space driver $VERSION (was: ${CURRENT:-none}) ---"
    # Newer installers renamed --no-kernel-module to --no-kernel-modules
    HELP="$(sh "$RUN" --advanced-options 2>&1 || true)"
    NO_KMOD=--no-kernel-module
    if [[ "$HELP" == *--no-kernel-modules* ]]; then NO_KMOD=--no-kernel-modules; fi
    if ! sh "$RUN" --silent --no-nouveau-check --no-x-check "$NO_KMOD"; then
        echo "Driver installation failed. Last lines of /var/log/nvidia-installer.log:" >&2
        tail -30 /var/log/nvidia-installer.log >&2 || true
        exit 1
    fi
fi

# ------------------------------------------------------------------------------
DEV_PACKAGES=(nvtop build-essential libxml2 git nano ffmpeg python3-dev python3-venv python3-pip ninja-build cmake)
if [[ "$DEV" == 1 ]]; then
    echo "--- Development packages ---"
    apt_install_available "${DEV_PACKAGES[@]}"
fi

# ------------------------------------------------------------------------------
if [[ "$CUDA" != none ]]; then
    echo "--- CUDA toolkit ($CUDA) ---"
    case "$ID" in
        debian) DISTRO="debian${VERSION_ID%%.*}" ;;
        ubuntu) DISTRO="ubuntu${VERSION_ID//./}" ;;
        *) DISTRO="" ;;
    esac
    [[ -n "$DISTRO" && -n "$CUDA_ARCH" ]] || { echo "CUDA repository not available for $ID/$(dpkg --print-architecture)" >&2; exit 1; }
    REPO="https://developer.download.nvidia.com/compute/cuda/repos/$DISTRO/$CUDA_ARCH"

    if ! dpkg -s cuda-keyring >/dev/null 2>&1; then
        KEYRING="$(curl -fsSL "$REPO/" | grep -oE 'cuda-keyring_[0-9.]+-[0-9]+_all\.deb' | sort -Vu | tail -1 || true)"
        [[ -n "$KEYRING" ]] || { echo "NVIDIA has no CUDA repository for $DISTRO ($REPO)" >&2; exit 1; }
        curl -fsSL "$REPO/$KEYRING" -o "/tmp/$KEYRING"
        dpkg -i "/tmp/$KEYRING"
        rm -f "/tmp/$KEYRING"
    fi

    # The user-space driver comes from the .run installer and must match the host
    # kernel module — never let the CUDA repo replace it.
    cat > /etc/apt/preferences.d/lxc-no-nvidia-driver <<'EOF'
# Added by lxc_create_sh: the driver is installed with the .run file (same version as the host)
Package: cuda-drivers* nvidia-driver* nvidia-kernel* nvidia-open* nvidia-settings* nvidia-persistenced* libnvidia-* libcuda* libxnvctrl* xserver-xorg-video-nvidia*
Pin: origin developer.download.nvidia.com
Pin-Priority: -1
EOF
    "${APT[@]}" update

    CUDA_PKG=cuda-toolkit
    CUDA_VER=""
    if [[ "$CUDA" != latest ]]; then
        while read -r v; do
            if version_le "$v" "$CUDA"; then CUDA_VER="$v"; fi
        done < <(apt-cache pkgnames cuda-toolkit- | grep -E '^cuda-toolkit-[0-9]+-[0-9]+$' | sed -E 's/^cuda-toolkit-([0-9]+)-([0-9]+)$/\1.\2/' | sort -V)
        [[ -n "$CUDA_VER" ]] || { echo "No CUDA toolkit <= $CUDA in $REPO" >&2; exit 1; }
        CUDA_PKG="cuda-toolkit-${CUDA_VER/./-}"
    fi
    echo "Installing $CUDA_PKG"
    "${APT[@]}" install "$CUDA_PKG"

    if [[ "$DEV" == 1 ]]; then
        # NCCL builds are per CUDA version (2.x.y-1+cuda12.8)
        if [[ -z "$CUDA_VER" ]]; then
            CUDA_VER="$(readlink -f /usr/local/cuda | grep -oE '[0-9]+\.[0-9]+$' || true)"
        fi
        NCCL="$(apt-cache madison libnccl2 2>/dev/null | awk '{print $3}' | grep -F "+cuda$CUDA_VER" | head -1 || true)"
        if [[ -n "$NCCL" ]]; then
            "${APT[@]}" install "libnccl2=$NCCL" "libnccl-dev=$NCCL"
        else
            warn "no libnccl2 build for CUDA $CUDA_VER, NCCL skipped"
        fi
    fi

    cat > /etc/profile.d/cuda.sh <<'EOF'
# Added by lxc_create_sh
export CUDA_HOME=/usr/local/cuda
case ":$PATH:" in *:/usr/local/cuda/bin:*) ;; *) export PATH="/usr/local/cuda/bin${PATH:+:$PATH}" ;; esac
case ":${LD_LIBRARY_PATH:-}:" in *:/usr/local/cuda/lib64:*) ;; *) export LD_LIBRARY_PATH="/usr/local/cuda/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;; esac
EOF
    hook_bashrc
    /usr/local/cuda/bin/nvcc --version | tail -2 || warn "nvcc not found"
fi

# ------------------------------------------------------------------------------
if [[ -n "$AI_CORE" ]]; then
    echo "--- AI data paths ($AI_CORE) ---"
    if [[ ! -d "$AI_CORE" ]]; then
        warn "$AI_CORE does not exist in the container — add a bind mount (--mp /host/path:$AI_CORE)"
    fi
    cat > /etc/profile.d/ai-core.sh <<EOF
# Added by lxc_create_sh — central AI data/cache paths
export AI_CORE="$AI_CORE"
export HF_HOME="\$AI_CORE/cache/huggingface"
export TORCH_HOME="\$AI_CORE/cache/torch"
export OLLAMA_MODELS="\$AI_CORE/apps/ollama"
export WHISPER_MODEL_DIR="\$AI_CORE/apps/whisper"
export DATA_DIR="\$AI_CORE/apps/openwebui"
EOF
    hook_bashrc
    if [[ -d "$AI_CORE" ]]; then
        mkdir -p "$AI_CORE/cache/huggingface" "$AI_CORE/cache/torch" "$AI_CORE/apps/ollama" \
            "$AI_CORE/apps/whisper" "$AI_CORE/apps/openwebui" 2>/dev/null ||
            warn "cannot create directories in $AI_CORE (permissions of the bind mount?)"
    fi

    # ~/.cache/huggingface -> shared cache, for tools that ignore HF_HOME
    for u in root "${USER_LIST[@]}"; do
        [[ -n "$u" ]] || continue
        home="$(user_home "$u")"
        [[ -n "$home" && -d "$home" ]] || continue
        link="$home/.cache/huggingface"
        if [[ -L "$link" ]]; then continue; fi
        if [[ -d "$link" ]] && ! rmdir "$link" 2>/dev/null; then
            warn "$link is not empty — left as is (move it to $AI_CORE/cache/huggingface manually)"
            continue
        fi
        install -d -o "$u" -g "$(id -gn "$u")" "$home/.cache"
        ln -s "$AI_CORE/cache/huggingface" "$link"
        chown -h "$u:$(id -gn "$u")" "$link"
    done
fi

# ------------------------------------------------------------------------------
if [[ -n "$HF_TOKEN" && -s "$HF_TOKEN" ]]; then
    if [[ -n "$AI_CORE" ]]; then
        dest="$AI_CORE/cache/huggingface/token"
    else
        dest="$(user_home "${USER_LIST[0]:-root}")/.cache/huggingface/token"
    fi
    if [[ -s "$dest" ]]; then
        echo "Hugging Face token already present at $dest — not overwritten"
    else
        install -d "$(dirname "$dest")"
        install -m 600 "$HF_TOKEN" "$dest"
        if [[ -z "$AI_CORE" && -n "${USER_LIST[0]:-}" ]]; then chown "${USER_LIST[0]}:" "$dest"; fi
        echo "Hugging Face token stored in $dest"
    fi
fi
if [[ -n "$HF_TOKEN" ]]; then rm -f "$HF_TOKEN"; fi

# ------------------------------------------------------------------------------
if [[ "$UV" == 1 ]]; then
    echo "--- uv + huggingface_hub (Python $PYTHON_VERSION) ---"
    targets=("${USER_LIST[@]}")
    if (( ${#targets[@]} == 0 )); then targets=(root); fi
    for u in "${targets[@]}"; do
        [[ -n "$u" ]] || continue
        # shellcheck disable=SC2016  # expanded by the user's shell
        su - "$u" -c 'command -v uv >/dev/null 2>&1 || [ -x "$HOME/.local/bin/uv" ] || curl -LsSf https://astral.sh/uv/install.sh | sh'
        su - "$u" -c "\$HOME/.local/bin/uv tool install huggingface_hub --python $PYTHON_VERSION || \$HOME/.local/bin/uv tool upgrade huggingface_hub" ||
            warn "huggingface_hub installation failed for $u"
    done
fi

apt-get clean
echo "--- NVIDIA setup finished ---"
