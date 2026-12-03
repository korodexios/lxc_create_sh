#!/usr/bin/env bash
# ===============================================================================
# LXC Portainer Installation Script
# Installs (or updates) Portainer CE inside an existing LXC with Docker.
# Data lives in /opt/portainer inside the container and survives updates.
#
# Usage: ./lxc_install_portainer.sh [options] <ctid>
#        ./lxc_install_portainer.sh --help
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

# "lts" is the stable channel recommended by Portainer; "latest" = short-term (STS)
PORTAINER_VERSION="${PORTAINER_VERSION:-lts}"
PORTAINER_IMAGE="portainer/portainer-ce"
DATA_DIR=/opt/portainer
EXPOSE_HTTP=0
EXPOSE_EDGE=0
UPDATE=0
ASSUME_YES=0
CTID=""

usage() {
    cat <<EOF
Usage: $0 [options] <ctid>

Options:
  --version TAG   Image tag (default: $PORTAINER_VERSION; env PORTAINER_VERSION)
  --http          Also expose the plain HTTP UI on port 9000
  --edge          Also expose port 8000 for Edge agents
  --update        Recreate an existing Portainer with a freshly pulled image (data is kept)
  -y, --yes       Do not ask
  -h, --help      Show this help

Example:
  $0 105
  $0 --update 105
EOF
}

need_arg() { [[ $# -ge 2 && -n "$2" ]] || die "Option $1 requires a value (see --help)."; }

while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --version) need_arg "$@"; PORTAINER_VERSION="$2"; shift 2 ;;
        --http) EXPOSE_HTTP=1; shift ;;
        --edge) EXPOSE_EDGE=1; shift ;;
        --update) UPDATE=1; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        -*) die "Unknown option: $1 (see --help)" ;;
        *) [[ -z "$CTID" ]] || die "Only one CTID expected."; CTID="$1"; shift ;;
    esac
done
[[ -n "$CTID" ]] || { usage; exit 1; }

# Wait up to 30 s for the container to reach "running"
wait_running() {
    local status="" t=0
    while (( t < 30 )); do
        status="$(ct_exec "$CTID" docker inspect --format '{{.State.Status}}' portainer 2>/dev/null || true)"
        if [[ "$status" == running ]]; then return 0; fi
        sleep 2
        t=$((t + 2))
    done
    err "Portainer is not running (status: ${status:-missing})."
    ct_exec "$CTID" docker logs --tail 30 portainer 2>&1 || true
    return 1
}

main() {
    local exists ip
    local -a ports=(-p 9443:9443)

    require_root
    require_pve
    setup_logging "lxc-portainer-$CTID"
    header "Installing Portainer CE in LXC $CTID"

    validate_ctid_existing "$CTID" || exit 1
    if ! ct_is_running "$CTID"; then
        info "Starting container $CTID..."
        pct start "$CTID"
        wait_for_boot "$CTID" 90 || die "Container $CTID did not finish booting."
    fi
    if ! ct_exec "$CTID" docker info >/dev/null 2>&1; then
        err "Docker is not installed or not running in LXC $CTID."
        die "Install it first: $SCRIPT_DIR/lxc_install_docker.sh $CTID"
    fi

    exists="$(ct_exec "$CTID" docker ps -a --filter 'name=^portainer$' --format '{{.Names}}' || true)"
    if [[ -n "$exists" ]]; then
        if [[ "$UPDATE" != 1 ]]; then
            if [[ "$ASSUME_YES" == 1 ]] || ! ask_yes_no "Portainer already exists. Update it to '$PORTAINER_VERSION' (data in $DATA_DIR is kept)?" n; then
                ok "Portainer already installed — nothing to do (use --update to recreate it)."
                exit 0
            fi
        fi
        info "Updating existing Portainer..."
    fi

    if [[ "$EXPOSE_HTTP" == 1 ]]; then ports+=(-p 9000:9000); fi
    if [[ "$EXPOSE_EDGE" == 1 ]]; then ports+=(-p 8000:8000); fi

    wait_for_network "$CTID" 60 || die "No working DNS in container $CTID — cannot pull the image."
    info "Pulling $PORTAINER_IMAGE:$PORTAINER_VERSION..."
    ct_exec "$CTID" docker pull "$PORTAINER_IMAGE:$PORTAINER_VERSION"
    ct_exec "$CTID" mkdir -p "$DATA_DIR"
    if [[ -n "$exists" ]]; then
        ct_exec "$CTID" docker rm -f portainer >/dev/null
    fi
    ct_exec "$CTID" docker run -d \
        --name portainer \
        --restart=always \
        "${ports[@]}" \
        -v /var/run/docker.sock:/var/run/docker.sock \
        -v "$DATA_DIR:/data" \
        "$PORTAINER_IMAGE:$PORTAINER_VERSION" >/dev/null

    info "Verifying Portainer..."
    wait_running || exit 1
    ct_exec "$CTID" docker image prune -f >/dev/null 2>&1 || true
    ct_add_tag "$CTID" portainer
    ip="$(ct_wait_ip "$CTID" 15)"

    echo ""
    header "Portainer ready in LXC $CTID"
    echo "Version : $PORTAINER_VERSION"
    echo "HTTPS   : https://${ip:-<IP>}:9443"
    if [[ "$EXPOSE_HTTP" == 1 ]]; then echo "HTTP    : http://${ip:-<IP>}:9000"; fi
    if [[ "$EXPOSE_EDGE" == 1 ]]; then echo "Edge    : port 8000"; fi
    echo ""
    printf '%s\n' "${YELLOW}⚠ Create the admin account within 5 minutes. If Portainer reports a timeout,${RESET}"
    printf '%s\n' "${YELLOW}  restart it: pct exec $CTID -- docker restart portainer${RESET}"
}

main
