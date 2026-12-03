#!/usr/bin/env bash
# ===============================================================================
# LXC Docker Installation Script
# Installs Docker Engine + Compose plugin inside an existing Debian/Ubuntu LXC.
# Checks the required container features (nesting, keyctl), starts the container
# if needed and is safe to re-run (skips installation when Docker is present).
#
# Usage: ./lxc_install_docker.sh [options] <ctid>
#        ./lxc_install_docker.sh --help
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

ASSUME_YES=0
USERS=""
LOG_ROTATION=1
REINSTALL=0
NVIDIA_GPU=auto
CTID=""

usage() {
    cat <<EOF
Usage: $0 [options] <ctid>

Options:
  --users a,b          Users to add to the 'docker' group
                       (default: primary user from the container notes / UID 1000)
  --no-log-rotation    Do not create /etc/docker/daemon.json with log rotation
  --reinstall          Run the installation even if Docker is already present
  --no-nvidia          Do not enable the NVIDIA GPU for Docker (default: automatic
                       when the container has a working NVIDIA driver)
  -y, --yes            Do not ask (set missing features, restart the container)
  -h, --help           Show this help

Example:
  $0 105
  $0 --users jan,admin 105
EOF
}

need_arg() { [[ $# -ge 2 && -n "$2" ]] || die "Option $1 requires a value (see --help)."; }

while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        --users) need_arg "$@"; USERS="$2"; shift 2 ;;
        --no-log-rotation) LOG_ROTATION=0; shift ;;
        --reinstall) REINSTALL=1; shift ;;
        --no-nvidia) NVIDIA_GPU=0; shift ;;
        -*) die "Unknown option: $1 (see --help)" ;;
        *) [[ -z "$CTID" ]] || die "Only one CTID expected."; CTID="$1"; shift ;;
    esac
done
[[ -n "$CTID" ]] || { usage; exit 1; }

confirm() { [[ "$ASSUME_YES" == 1 ]] || ask_yes_no "$1" y; }

# Docker needs nesting=1; unprivileged containers also need keyctl=1
ensure_features() {
    local features unpriv new f
    local -a want=(nesting=1)
    features="$(ct_config_value "$CTID" features)"
    unpriv="$(ct_config_value "$CTID" unprivileged)"
    if [[ "$unpriv" == 1 ]]; then want+=(keyctl=1); fi

    new="$features"
    for f in "${want[@]}"; do
        if [[ ",$new," != *",$f,"* ]]; then
            # drop a conflicting value such as nesting=0, then add the wanted one
            new="$(printf '%s' "$new" | sed -E "s/(^|,)${f%%=*}=[^,]*//g; s/^,//")"
            new="${new:+$new,}$f"
        fi
    done
    if [[ "$new" == "$features" ]]; then
        return 0
    fi

    warn "Container $CTID lacks features required by Docker (current: '${features:-none}')."
    confirm "Set features to '$new'? A running container will be restarted." \
        || die "Docker cannot run without nesting=1. Aborting."
    pct set "$CTID" --features "$new"
    if ct_is_running "$CTID"; then
        info "Restarting container $CTID..."
        pct reboot "$CTID"
    fi
    ok "Features set to $new"
}

add_users_to_group() {
    local u added=0
    local -a list=()
    if [[ -z "$USERS" ]]; then
        USERS="$(ct_primary_user "$CTID")"
    fi
    IFS=',' read -ra list <<< "${USERS//[[:space:]]/}"
    for u in "${list[@]}"; do
        if [[ -z "$u" || "$u" == root ]]; then continue; fi
        if ! validate_username "$u"; then continue; fi
        if ct_exec "$CTID" id "$u" >/dev/null 2>&1; then
            ct_exec "$CTID" usermod -aG docker "$u"
            ok "User '$u' added to the docker group (log in again to apply)"
            added=1
        else
            warn "User '$u' does not exist in the container, skipped."
        fi
    done
    if [[ "$added" == 1 ]]; then
        warn "Members of the 'docker' group are effectively root inside the container."
    fi
}

main() {
    local os version compose

    require_root
    require_pve
    setup_logging "lxc-docker-$CTID"
    header "Installing Docker in LXC $CTID"

    validate_ctid_existing "$CTID" || exit 1
    os="$(ct_ostype "$CTID")"
    case "$os" in
        debian|ubuntu) echo "OS type: $os" ;;
        *) die "Unsupported OS type '${os:-unknown}' — only Debian and Ubuntu are supported." ;;
    esac

    ensure_features

    if ! ct_is_running "$CTID"; then
        info "Starting container $CTID..."
        pct start "$CTID"
    fi
    wait_for_boot "$CTID" 90 || die "Container $CTID did not finish booting."
    wait_for_network "$CTID" 90 || die "No working DNS in container $CTID — cannot download Docker."

    if ct_exec "$CTID" sh -c 'command -v docker' >/dev/null 2>&1 && [[ "$REINSTALL" == 0 ]]; then
        ok "Docker is already installed — skipping installation (use --reinstall to force)."
    else
        ct_run_script "$CTID" "$SCRIPT_DIR/lib/ct/docker_install.sh" "$os" "$LOG_ROTATION"
    fi

    add_users_to_group

    info "Verifying Docker..."
    ct_exec "$CTID" systemctl is-active --quiet docker || die "Docker daemon is not running! Check: pct exec $CTID -- journalctl -u docker"
    version="$(ct_exec "$CTID" docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)"
    compose="$(ct_exec "$CTID" docker compose version --short 2>/dev/null || echo missing)"
    ct_add_tag "$CTID" docker

    # A container with an NVIDIA GPU gets GPU support for Docker automatically
    local docker_gpu=no
    if [[ "$NVIDIA_GPU" != 0 ]] && ct_has_nvidia "$CTID"; then
        if ct_setup_nvidia_docker "$CTID"; then docker_gpu=yes; else warn "Docker GPU setup failed."; fi
    fi

    echo ""
    header "Docker ready in LXC $CTID"
    echo "Docker Engine : $version"
    echo "Compose plugin: $compose"
    if [[ "$docker_gpu" == yes ]]; then echo "NVIDIA GPU    : enabled for Docker containers"; fi
    echo ""
    echo "Next steps:"
    echo "  - Portainer: $SCRIPT_DIR/lxc_install_portainer.sh $CTID"
    echo "  - Test:      pct exec $CTID -- docker run --rm hello-world"
}

main
