#!/usr/bin/env bash
# ===============================================================================
# LXC Destroy Script
# Deletes one or more containers: shows what will be removed, skips protected
# containers and asks you to type the number of containers to confirm.
#
# Usage: ./lxc_destroy.sh [--yes] <ctid> [ctid...]
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

ASSUME_YES=0
CTIDS=()
answer=""

while (( $# )); do
    case "$1" in
        -h|--help) echo "Usage: $0 [--yes] <ctid> [ctid...]   (--yes skips the confirmation)"; exit 0 ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        -*) die "Unknown option: $1" ;;
        *) CTIDS+=("$1"); shift ;;
    esac
done
(( ${#CTIDS[@]} > 0 )) || die "Usage: $0 [--yes] <ctid> [ctid...]"

require_root
require_pve

TO_DELETE=()
header "Containers to delete"
for ctid in "${CTIDS[@]}"; do
    validate_ctid_existing "$ctid" || continue
    if [[ "$(ct_config_value "$ctid" protection)" == 1 ]]; then
        warn "$ctid ($(ct_hostname "$ctid")) is protected — skipped (pct set $ctid --protection 0)."
        continue
    fi
    printf '  %s%-8s%s %-24s %-8s %s\n' "$BOLD" "$ctid" "$RESET" "$(ct_hostname "$ctid")" "$(ct_status "$ctid")" "$(ct_config_value "$ctid" rootfs | cut -d, -f1)"
    TO_DELETE+=("$ctid")
done
(( ${#TO_DELETE[@]} > 0 )) || die "Nothing to delete."

if [[ "$ASSUME_YES" != 1 ]]; then
    echo ""
    printf '%s\n' "${RED}${BOLD}This permanently deletes the containers above, their disks and snapshots.${RESET}"
    printf '%s\n' "${YELLOW}Running containers are stopped first. Bind-mounted host folders (e.g. /mnt/ai_core) are NOT touched.${RESET}"
    prompt answer "Type the number of containers (${#TO_DELETE[@]}) to confirm, anything else cancels"
    [[ "$answer" == "${#TO_DELETE[@]}" ]] || die "Cancelled — nothing was deleted."
fi

setup_logging lxc-destroy
FAILED=0
for ctid in "${TO_DELETE[@]}"; do
    name="$(ct_hostname "$ctid")"
    if ct_is_running "$ctid"; then
        info "Stopping $ctid ($name)..."
        pct shutdown "$ctid" --timeout 30 >/dev/null 2>&1 || true
        if ct_is_running "$ctid"; then pct stop "$ctid" >/dev/null 2>&1 || true; fi
    fi
    if pct destroy "$ctid" --purge 1 --destroy-unreferenced-disks 1 >/dev/null 2>&1; then
        ok "Deleted $ctid ($name)"
    else
        err "Could not delete $ctid ($name) — try: pct destroy $ctid"
        FAILED=$((FAILED + 1))
    fi
done
if (( FAILED > 0 )); then exit 1; fi
