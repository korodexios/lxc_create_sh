#!/usr/bin/env bash
# ===============================================================================
# Installs apps into an existing Debian/Ubuntu container. One app = one short
# script in apps/ that runs inside the container.
#
# Usage: ./lxc_install_app.sh <ctid> <app> [app...]
#        ./lxc_install_app.sh --list
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

usage() {
    cat <<USAGE
Usage: $0 <ctid> <app> [app...]
       $0 --list

Apps are installed for the container's primary user (root when there is none).
USAGE
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --list)
        for app in $(list_apps); do printf '%-14s %s\n' "$app" "$(app_label "$app")"; done
        exit 0 ;;
esac
(( $# >= 2 )) || { usage; exit 1; }
CTID="$1"
shift
for app in "$@"; do validate_app "$app" || exit 1; done

require_root
require_pve
setup_logging "lxc-app-$CTID"
validate_ctid_existing "$CTID" || exit 1
case "$(ct_ostype "$CTID")" in
    debian|ubuntu) ;;
    *) die "Apps need a Debian or Ubuntu container." ;;
esac
if ! ct_is_running "$CTID"; then
    info "Starting container $CTID..."
    pct start "$CTID"
    wait_for_boot "$CTID" 90 || die "Container $CTID did not finish booting."
fi
wait_for_network "$CTID" 60 || die "No working DNS in container $CTID — cannot download anything."

user="$(ct_primary_user "$CTID")"
failed=()
for app in "$@"; do
    header "$(app_label "$app") → LXC $CTID (user $user)"
    if ct_run_script "$CTID" "$APPS_DIR/$app.sh" "$user"; then
        ok "$(app_label "$app") installed"
    else
        err "$(app_label "$app") failed (see above)."
        failed+=("$app")
    fi
done
if (( ${#failed[@]} )); then die "Not installed: ${failed[*]}. Run again: $0 $CTID ${failed[*]}"; fi
