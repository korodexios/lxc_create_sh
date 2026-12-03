#!/usr/bin/env bash
# ===============================================================================
# LXC NVIDIA GPU Script
# Passes NVIDIA GPUs into an existing Debian/Ubuntu LXC and installs the matching
# user-space driver (same version as the host kernel module). Optionally installs
# the CUDA toolkit (newest version the host driver supports), dev/AI packages, the
# NVIDIA Container Toolkit (automatically when Docker is in the container),
# central AI data paths and uv.
#
# Choices are remembered in .lxc_defaults and the driver installer is cached on
# the host, so the next container needs no input and no download.
#
# Usage: ./lxc_install_nvidia.sh [options] <ctid>
#        ./lxc_install_nvidia.sh --help
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

CONFIG_FILE="$SCRIPT_DIR/.lxc_defaults"
CACHE_DIR="${LXC_CACHE_DIR:-/var/cache/lxc-scripts}/nvidia"

# Saved defaults (auto = take from the host)
NVIDIA_KEYS=(NVIDIA_DRIVER NVIDIA_GPUS NVIDIA_CUDA NVIDIA_DEV_PACKAGES NVIDIA_DOCKER NVIDIA_UV NVIDIA_PYTHON AI_CORE)
NVIDIA_DRIVER=auto
NVIDIA_GPUS=all
NVIDIA_CUDA=auto
NVIDIA_DEV_PACKAGES=1
NVIDIA_DOCKER=auto                 # auto = when Docker is installed in the container
NVIDIA_UV=0
NVIDIA_PYTHON=3.13
AI_CORE=""
load_kv_file "$CONFIG_FILE" "${NVIDIA_KEYS[@]}"

RUN_FILE=""
HF_TOKEN_FILE=""
USERS=""
ASSUME_YES=0
SAVE=1
CTID=""

usage() {
    cat <<EOF
Usage: $0 [options] <ctid>

Current defaults come from $CONFIG_FILE; options given here are saved there.

  --driver auto|VER     User-space driver version (now: $NVIDIA_DRIVER; auto = host $(nvidia_host_driver || true))
  --gpus all|0,1        GPUs to pass through (now: $NVIDIA_GPUS)
  --cuda auto|latest|none|X.Y
                        CUDA toolkit (now: $NVIDIA_CUDA; auto = newest the host driver supports: $(nvidia_host_cuda_max || true))
  --dev-packages / --no-dev-packages
                        build-essential, git, ffmpeg, python3-dev/venv, ninja, nvtop, NCCL (now: $NVIDIA_DEV_PACKAGES)
  --docker-gpu / --no-docker-gpu
                        GPU inside Docker containers (now: $NVIDIA_DOCKER; auto = if Docker is installed)
  --ai-core PATH|none   Central AI path: HF_HOME, TORCH_HOME, OLLAMA_MODELS ... (now: ${AI_CORE:-none})
  --uv / --no-uv        Install uv + huggingface_hub for the users (now: $NVIDIA_UV)
  --python VER          Python for uv tools (now: $NVIDIA_PYTHON)
  --users a,b           Users for uv / HF cache link (default: primary user of the container)
  --hf-token-file FILE  Store a Hugging Face token (into \$HF_HOME/token, not overwritten)
  --run-file FILE       Use this NVIDIA-Linux-*.run instead of downloading
  --no-save             Do not save the options as new defaults
  -y, --yes             Do not ask
  -h, --help            Show this help

Examples:
  $0 105                                   # everything from the saved defaults / host
  $0 --cuda 12.8 --ai-core /mnt/ai_core --uv 105
  $0 --gpus 1 --cuda none 106               # only the second GPU, driver only
EOF
}

need_arg() { [[ $# -ge 2 && -n "$2" ]] || die "Option $1 requires a value (see --help)."; }

while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --driver) need_arg "$@"; NVIDIA_DRIVER="$2"; shift 2 ;;
        --gpus) need_arg "$@"; NVIDIA_GPUS="${2//[[:space:]]/}"; shift 2 ;;
        --cuda) need_arg "$@"; NVIDIA_CUDA="${2/-/.}"; shift 2 ;;
        --dev-packages) NVIDIA_DEV_PACKAGES=1; shift ;;
        --no-dev-packages) NVIDIA_DEV_PACKAGES=0; shift ;;
        --docker-gpu) NVIDIA_DOCKER=1; shift ;;
        --no-docker-gpu) NVIDIA_DOCKER=0; shift ;;
        --docker-gpu-auto) NVIDIA_DOCKER=auto; shift ;;
        --ai-core) need_arg "$@"; AI_CORE="$2"; [[ "$AI_CORE" == none ]] && AI_CORE=""; shift 2 ;;
        --uv) NVIDIA_UV=1; shift ;;
        --no-uv) NVIDIA_UV=0; shift ;;
        --python) need_arg "$@"; NVIDIA_PYTHON="$2"; shift 2 ;;
        --users) need_arg "$@"; USERS="$2"; shift 2 ;;
        --hf-token-file) need_arg "$@"; HF_TOKEN_FILE="$2"; shift 2 ;;
        --run-file) need_arg "$@"; RUN_FILE="$2"; shift 2 ;;
        --no-save) SAVE=0; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        -*) die "Unknown option: $1 (see --help)" ;;
        *) [[ -z "$CTID" ]] || die "Only one CTID expected."; CTID="$1"; shift ;;
    esac
done
[[ -n "$CTID" ]] || { usage; exit 1; }

confirm() { [[ "$ASSUME_YES" == 1 ]] || ask_yes_no "$1" "${2:-y}"; }

# ===============================================================================
# Host side
# ===============================================================================

DRIVER_VERSION=""
CUDA_TARGET=""

resolve_versions() {
    local host_ver host_cuda
    host_ver="$(nvidia_host_driver)"
    host_cuda="$(nvidia_host_cuda_max)"
    echo "Host driver: $host_ver, max. CUDA: ${host_cuda:-unknown}"

    if [[ "$NVIDIA_DRIVER" == auto ]]; then
        DRIVER_VERSION="$host_ver"
    else
        DRIVER_VERSION="$NVIDIA_DRIVER"
        if [[ "$DRIVER_VERSION" != "$host_ver" ]]; then
            warn "Driver $DRIVER_VERSION differs from the host kernel module $host_ver."
            warn "In LXC the libraries must match the host exactly, otherwise nvidia-smi fails"
            warn "with 'Driver/library version mismatch'."
            confirm "Install $DRIVER_VERSION anyway?" n || { DRIVER_VERSION="$host_ver"; info "Using the host version $host_ver."; }
        fi
    fi

    case "$NVIDIA_CUDA" in
        auto)
            if [[ -n "$host_cuda" ]]; then
                CUDA_TARGET="$host_cuda"
            else
                warn "Cannot read the supported CUDA version from nvidia-smi on the host — installing the latest toolkit."
                CUDA_TARGET=latest
            fi ;;
        *) CUDA_TARGET="$NVIDIA_CUDA" ;;
    esac
    if [[ "$CUDA_TARGET" =~ ^[0-9]+\.[0-9]+$ && -n "$host_cuda" ]] && ! version_le "$CUDA_TARGET" "$host_cuda"; then
        warn "CUDA $CUDA_TARGET is newer than the host driver supports ($host_cuda) — programs will fail to start."
    fi
}

version_le() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; }

# Make the container's NVIDIA devN entries match the wanted device list.
configure_devices() {
    local line key path i
    local -a wanted=() current=() current_keys=()
    mapfile -t wanted < <(nvidia_host_devices "$NVIDIA_GPUS")
    while IFS= read -r line; do
        key="${line%%:*}"
        path="${line#*: }"
        path="${path#path=}"
        path="${path%%,*}"
        if [[ "$path" == /dev/nvidia* ]]; then
            current_keys+=("$key")
            current+=("$path")
        fi
    done < <(pct config "$CTID" | grep -E '^dev[0-9]+: ')

    if [[ "$(printf '%s\n' "${current[@]}" | sort)" == "$(printf '%s\n' "${wanted[@]}" | sort)" ]]; then
        ok "GPU devices already passed through (${#wanted[@]} nodes)"
        return 0
    fi

    info "Passing through: ${wanted[*]}"
    # Device changes are applied at start — change them on a stopped container
    if ct_is_running "$CTID"; then
        confirm "Container $CTID must be restarted to pass the GPU through. Continue?" y || die "Aborted."
        info "Stopping container $CTID..."
        pct shutdown "$CTID" --timeout 60 || pct stop "$CTID"
    fi
    if (( ${#current_keys[@]} > 0 )); then
        pct set "$CTID" --delete "$(IFS=,; echo "${current_keys[*]}")"
    fi
    for path in "${wanted[@]}"; do
        i="$(ct_next_index "$CTID" dev)"
        pct set "$CTID" "--dev$i" "path=$path"
    done
    ok "Container config updated (${#wanted[@]} device nodes)"
}

# Grow the rootfs when the driver/CUDA installation would not fit (CUDA alone needs
# ~10 GB while installing). A full disk breaks dpkg, so check before starting.
ensure_disk_space() {
    local need=4 free size grow
    if [[ "$CUDA_TARGET" != none ]] && ! ct_exec "$CTID" test -x /usr/local/cuda/bin/nvcc; then need=$((need + 10)); fi
    if [[ "$NVIDIA_DEV_PACKAGES" == 1 ]]; then need=$((need + 2)); fi
    if [[ "$NVIDIA_UV" == 1 ]]; then need=$((need + 1)); fi
    free="$(ct_free_gb "$CTID")"
    if [[ -z "$free" ]] || (( free >= need )); then
        ok "Disk space: ${free:-?} GB free, ~$need GB needed"
        return 0
    fi
    grow=$((need - free + 2))
    size="$(ct_rootfs_gb "$CTID")"
    warn "Only $free GB free in the container, the installation needs about $need GB."
    confirm "Grow the container disk by $grow GB (${size:-?} → $(( ${size:-0} + grow )) GB)?" y ||
        die "Not enough disk space. Grow it with: pct resize $CTID rootfs +${grow}G"
    pct resize "$CTID" rootfs "+${grow}G"
    ok "Disk grown by $grow GB ($(ct_free_gb "$CTID") GB free now)"
}

# Download (once) and verify the NVIDIA installer on the host
get_run_file() {
    local arch name url tmp
    if [[ -n "$RUN_FILE" ]]; then
        [[ -f "$RUN_FILE" ]] || die "Run file $RUN_FILE not found."
        return 0
    fi
    case "$(host_arch)" in
        amd64) arch=x86_64 ;;
        arm64) arch=aarch64 ;;
        *) die "Unsupported host architecture $(host_arch)." ;;
    esac
    name="NVIDIA-Linux-$arch-$DRIVER_VERSION.run"
    RUN_FILE="$CACHE_DIR/$name"
    if [[ -s "$RUN_FILE" ]]; then
        ok "Using cached installer $RUN_FILE"
        return 0
    fi
    mkdir -p "$CACHE_DIR"
    tmp="$RUN_FILE.part"
    for url in "https://download.nvidia.com/XFree86/Linux-$arch/$DRIVER_VERSION/$name" \
               "https://us.download.nvidia.com/tesla/$DRIVER_VERSION/$name"; do
        info "Downloading $url"
        if curl -fL --retry 3 -o "$tmp" "$url"; then
            if sh "$tmp" --check >/dev/null 2>&1; then
                mv -f "$tmp" "$RUN_FILE"
                ok "Installer cached in $RUN_FILE"
                return 0
            fi
            warn "Integrity check of the download failed."
        fi
    done
    rm -f "$tmp"
    die "Could not download $name. Download it manually and use --run-file."
}

# ===============================================================================
# Main
# ===============================================================================

main() {
    local os ct_users="" remote_run remote_token="" smi
    local -a args=()

    require_root
    require_pve
    setup_logging "lxc-nvidia-$CTID"
    header "NVIDIA GPU for LXC $CTID"

    validate_ctid_existing "$CTID" || exit 1
    os="$(ct_ostype "$CTID")"
    case "$os" in
        debian|ubuntu) ;;
        *) die "Unsupported OS type '${os:-unknown}' — only Debian and Ubuntu are supported." ;;
    esac
    nvidia_host_loaded || die "The NVIDIA driver is not loaded on the host. Install it on Proxmox first (nvidia-smi must work there)."
    validate_nvidia_driver "$NVIDIA_DRIVER" || exit 1
    validate_nvidia_gpus "$NVIDIA_GPUS" || exit 1
    validate_cuda_spec "$NVIDIA_CUDA" || exit 1
    if [[ -n "$HF_TOKEN_FILE" && ! -s "$HF_TOKEN_FILE" ]]; then die "HF token file $HF_TOKEN_FILE is empty or missing."; fi
    nvidia_ensure_uvm || true
    nvidia_host_gpu_info | sed 's/^/  GPU /'

    resolve_versions
    echo "Driver: $DRIVER_VERSION | GPUs: $NVIDIA_GPUS | CUDA: $CUDA_TARGET | dev packages: $NVIDIA_DEV_PACKAGES | Docker GPU: $NVIDIA_DOCKER | AI_CORE: ${AI_CORE:-none} | uv: $NVIDIA_UV"

    if [[ "$SAVE" == 1 ]]; then
        update_kv_file "$CONFIG_FILE" "${NVIDIA_KEYS[@]}" || warn "Could not save defaults."
    fi

    get_run_file
    configure_devices

    if ! ct_is_running "$CTID"; then
        info "Starting container $CTID..."
        pct start "$CTID"
    fi
    wait_for_boot "$CTID" 90 || die "Container $CTID did not finish booting."
    wait_for_network "$CTID" 90 || die "No working DNS in container $CTID."

    # Users for uv / HF cache link
    ct_users="$USERS"
    if [[ -z "$ct_users" ]]; then
        ct_users="$(ct_primary_user "$CTID")"
        if [[ "$ct_users" == root ]]; then ct_users=""; fi
    fi
    validate_user_list "$ct_users" || exit 1

    ensure_disk_space

    info "Copying the driver installer into the container..."
    remote_run="/root/$(basename "$RUN_FILE")"
    pct push "$CTID" "$RUN_FILE" "$remote_run" --perms 0700
    if [[ -n "$HF_TOKEN_FILE" ]]; then
        remote_token="/root/.lxc-hf-token"
        pct push "$CTID" "$HF_TOKEN_FILE" "$remote_token" --perms 0600
    fi

    args=(--run "$remote_run" --version "$DRIVER_VERSION" --cuda "$CUDA_TARGET"
          --dev "$NVIDIA_DEV_PACKAGES" --uv "$NVIDIA_UV"
          --python "$NVIDIA_PYTHON" --users "$ct_users")
    if [[ -n "$AI_CORE" ]]; then args+=(--ai-core "$AI_CORE"); fi
    if [[ -n "$remote_token" ]]; then args+=(--hf-token "$remote_token"); fi

    local rc=0
    ct_run_script "$CTID" "$SCRIPT_DIR/lib/ct/nvidia_setup.sh" "${args[@]}" || rc=$?
    ct_exec "$CTID" rm -f "$remote_run" "$remote_token" || true
    if [[ "$rc" != 0 ]]; then die "NVIDIA setup inside the container failed (see above)."; fi

    info "Verifying with nvidia-smi..."
    if ! smi="$(ct_exec "$CTID" nvidia-smi -L 2>&1)"; then
        warn "nvidia-smi failed ($smi) — restarting the container and trying again..."
        pct reboot "$CTID"
        wait_for_boot "$CTID" 90 || true
        smi="$(ct_exec "$CTID" nvidia-smi -L 2>&1)" || die "nvidia-smi still fails in the container: $smi"
    fi
    printf '%s\n' "$smi"
    ct_add_tag "$CTID" nvidia

    # GPU inside Docker containers
    local docker_gpu=no
    if ct_has_docker "$CTID"; then
        if [[ "$NVIDIA_DOCKER" != 0 ]]; then
            if ct_setup_nvidia_docker "$CTID"; then docker_gpu=yes; else warn "Docker GPU setup failed."; fi
        fi
    elif [[ "$NVIDIA_DOCKER" == 1 ]]; then
        warn "Docker is not installed — GPU for Docker skipped. Installing Docker later enables it automatically."
    fi

    echo ""
    header "NVIDIA ready in LXC $CTID"
    echo "Driver  : $DRIVER_VERSION (host: $(nvidia_host_driver))"
    echo "CUDA    : $CUDA_TARGET"
    echo "Docker  : GPU in containers: $docker_gpu"
    if [[ -n "$AI_CORE" ]]; then echo "AI_CORE : $AI_CORE (/etc/profile.d/ai-core.sh)"; fi
    echo ""
    echo "Check:"
    echo "  pct exec $CTID -- nvidia-smi"
    if [[ "$CUDA_TARGET" != none ]]; then echo "  pct exec $CTID -- bash -lc 'nvcc --version'"; fi
    if [[ "$docker_gpu" == yes ]]; then echo "  pct exec $CTID -- docker run --rm --gpus all debian:stable-slim nvidia-smi"; fi
    printf '%s\n' "${YELLOW}⚠ After a driver update on the host, re-run: $0 $CTID${RESET}"
}

main
