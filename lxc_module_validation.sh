#!/usr/bin/env bash
# ===============================================================================
# LXC Module — Validation Functions
# Thin wrapper around lib/common.sh kept for scripts and AI agents that source
# this file. All checks live in lib/common.sh (single implementation).
#
# Usage: source ./lxc_module_validation.sh && validate_lxc_params 105 docker-lxc
#        ./lxc_module_validation.sh 105 docker-lxc
# ===============================================================================

_LXC_VALIDATION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$_LXC_VALIDATION_DIR/lib/common.sh"

# Backwards compatible name: fails when the ID is already taken (CT or VM, cluster-wide)
validate_ctid_exists() { validate_ctid_free "$1"; }

# Full validation of a new container's CTID + hostname
validate_lxc_params() {
    local ctid="$1" hostname="$2" errors=0

    echo "Validating LXC parameters..."
    echo "  CTID: $ctid"
    echo "  Hostname: $hostname"

    validate_ctid_free "$ctid" || errors=$((errors + 1))
    validate_hostname "$hostname" || errors=$((errors + 1))

    if (( errors > 0 )); then
        echo "VALIDATION FAILED"
        return 1
    fi
    echo "VALIDATION PASSED"
}

# If run directly (not sourced), validate params from the command line
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [[ $# -lt 2 ]]; then
        echo "Usage: $0 <CTID> <HOSTNAME>"
        echo "Example: $0 105 docker-lxc"
        exit 1
    fi
    validate_lxc_params "$1" "$2"
fi
