#!/usr/bin/env bash
# ===============================================================================
# lxc_create_sh — shared library
# Colors, logging, prompts, validation and container helpers used by all scripts.
#
# Usage: source "$SCRIPT_DIR/lib/common.sh"
# ===============================================================================

# Guard against double sourcing
[[ -n "${_LXC_COMMON_LOADED:-}" ]] && return 0
_LXC_COMMON_LOADED=1

# shellcheck disable=SC2034  # used by the scripts that source this file
LXC_SCRIPTS_VERSION="2.5.0"
LXC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Colors (off when stdout is not a terminal or NO_COLOR is set) ---
# LXC_FORCE_COLOR is exported by setup_logging so child scripts keep colors
# even though their stdout goes through tee.
if [[ -z "${NO_COLOR:-}" && ( -t 1 || "${LXC_FORCE_COLOR:-0}" == 1 ) ]]; then
    RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' BLUE=$'\e[34m'
    MAGENTA=$'\e[35m' CYAN=$'\e[36m' BOLD=$'\e[1m' RESET=$'\e[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' MAGENTA='' CYAN='' BOLD='' RESET=''
fi
# shellcheck disable=SC2034
readonly RED GREEN YELLOW BLUE MAGENTA CYAN BOLD RESET

# ===============================================================================
# Output
# ===============================================================================

separator() { printf '%s\n' "${CYAN}-----------------------------------------------------${RESET}"; }
header()    { printf '%s\n' "${CYAN}${BOLD}=== $* ===${RESET}"; }
info()      { printf '%s\n' "${BLUE}$*${RESET}"; }
no_input()  { printf '\n' >&2; die "No input — stopped, nothing more was changed."; }
ok()        { printf '%s\n' "${GREEN}✓ $*${RESET}"; }
warn()      { printf '%s\n' "${YELLOW}⚠ $*${RESET}" >&2; }
err()       { printf '%s\n' "${RED}✗ $*${RESET}" >&2; }
die()       { err "$*"; exit 1; }

# --- Dry run: print commands instead of executing them ---
DRY_RUN="${LXC_DRY_RUN:-0}"
run() {
    if [[ "$DRY_RUN" == 1 ]]; then
        printf '%s' "${YELLOW}[dry-run]${RESET}"
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

# --- Logging: mirror stdout/stderr into a log file (once per process tree) ---
setup_logging() { # setup_logging NAME
    if [[ -n "${LXC_LOG_FILE:-}" || "${LXC_NO_LOG:-0}" == 1 ]]; then
        return 0
    fi
    local dir="${LXC_LOG_DIR:-/var/log/lxc-scripts}"
    if ! { mkdir -p "$dir" && chmod 700 "$dir"; } 2>/dev/null; then
        warn "Cannot create log directory $dir, logging disabled."
        return 0
    fi
    LXC_LOG_FILE="$dir/$1-$(date +%Y%m%d-%H%M%S).log"
    if [[ -n "$GREEN" ]]; then
        export LXC_FORCE_COLOR=1
    fi
    export LXC_LOG_FILE
    exec > >(tee -a "$LXC_LOG_FILE") 2>&1
}

# ===============================================================================
# Prompts
# ===============================================================================

is_interactive() { [[ -t 0 ]]; }

# Internal variables of the prompt/menu helpers use the prefix _lxc_ so they never
# shadow the caller's variable whose NAME is passed in (bash dynamic scoping).

# Optional help line shown under a question: HINT="..." prompt/choose/choose_multi ...
_lxc_hint() {
    if [[ -n "${HINT:-}" ]]; then printf '%s\n' "${CYAN}  ℹ ${HINT}${RESET}"; fi
}

# prompt VAR "Question" [default] — empty answer keeps the default
prompt() {
    local _lxc_var="$1" _lxc_q="$2" _lxc_def="${3-}" _lxc_ans=""
    _lxc_hint
    if [[ -n "$_lxc_def" ]]; then
        read -r -p "${MAGENTA}${_lxc_q} (Enter = ${BOLD}${_lxc_def}${RESET}${MAGENTA}): ${RESET}" _lxc_ans || [[ -n "$_lxc_ans" ]] || no_input
    else
        read -r -p "${MAGENTA}${_lxc_q}: ${RESET}" _lxc_ans || [[ -n "$_lxc_ans" ]] || no_input
    fi
    _lxc_ans="${_lxc_ans#"${_lxc_ans%%[![:space:]]*}"}"   # trim leading spaces
    _lxc_ans="${_lxc_ans%"${_lxc_ans##*[![:space:]]}"}"   # trim trailing spaces
    printf -v "$_lxc_var" '%s' "${_lxc_ans:-$_lxc_def}"
}

# prompt_secret VAR "Question" — input is not echoed
prompt_secret() {
    local _lxc_var="$1" _lxc_q="$2" _lxc_ans=""
    read -r -s -p "${MAGENTA}${_lxc_q}: ${RESET}" _lxc_ans || [[ -n "$_lxc_ans" ]] || no_input
    printf '\n' >&2
    printf -v "$_lxc_var" '%s' "$_lxc_ans"
}

# ask_yes_no "Question" [y|n] — numbered Yes/No question, returns 0 for yes
ask_yes_no() {
    local _lxc_yn
    choose _lxc_yn "$1" "$([[ "${2:-y}" == y ]] && echo 1 || echo 2)" "Yes" "No"
    [[ "$_lxc_yn" == 1 ]]
}

# ===============================================================================
# Key=value files (saved defaults, profiles) — parsed, never sourced
# ===============================================================================

# load_kv_file FILE KEY... — sets only the listed keys; strips surrounding quotes
load_kv_file() {
    local file="$1" line key value allowed
    shift
    [[ -r "$file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "$line" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]] || continue
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"
        if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then
            value="${BASH_REMATCH[1]}"
        fi
        for allowed in "$@"; do
            if [[ "$key" == "$allowed" ]]; then
                printf -v "$key" '%s' "$value"
                break
            fi
        done
    done < "$file"
}

# update_kv_file FILE KEY... — stores KEY=value for the given variable names and
# keeps all other lines, so the menu and the modules can share one file (mode 600)
update_kv_file() {
    local file="$1" key line tmp k
    local -A seen=()
    shift
    tmp="$(mktemp "${file}.XXXXXX")" || return 1
    if [[ -f "$file" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            key="${line%%=*}"
            for k in "$@"; do
                if [[ "$line" == *=* && "$key" == "$k" ]]; then
                    line="$k=${!k-}"
                    seen[$k]=1
                    break
                fi
            done
            printf '%s\n' "$line"
        done < "$file" > "$tmp"
    else
        printf '# Defaults saved by lxc_create_sh — KEY=value, parsed (never executed)\n' > "$tmp"
    fi
    for k in "$@"; do
        if [[ -z "${seen[$k]:-}" ]]; then printf '%s=%s\n' "$k" "${!k-}" >> "$tmp"; fi
    done
    chmod 600 "$tmp"
    mv -f "$tmp" "$file"
}

# ===============================================================================
# Host checks
# ===============================================================================

require_root() {
    if [[ $EUID -ne 0 ]]; then
        die "This script must be run as root on the Proxmox VE host."
    fi
}

require_pve() {
    local c
    for c in pct pvesh pvesm pveam pveversion; do
        command -v "$c" >/dev/null 2>&1 || die "Command '$c' not found — run this on a Proxmox VE host."
    done
}

check_pve_version() {
    local v
    v="$(pveversion 2>/dev/null | grep -oP 'pve-manager/\K[0-9]+' || true)"
    if [[ "$v" != 8 && "$v" != 9 ]]; then
        warn "Tested on Proxmox VE 8.x and 9.x (detected: ${v:-unknown}). Proceed with caution."
    fi
}

host_arch() { dpkg --print-architecture 2>/dev/null || echo amd64; }
host_mem_mb() { awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo; }
host_cpus() { nproc 2>/dev/null || echo 1; }

# ===============================================================================
# Validation — each validator prints a reason via err() and returns 1 on failure
# ===============================================================================

validate_uint_range() { # NAME VALUE MIN MAX
    local name="$1" value="$2" min="$3" max="$4"
    if [[ ! "$value" =~ ^[0-9]{1,10}$ ]] || (( 10#$value < min || 10#$value > max )); then
        err "$name must be a whole number between $min and $max."
        return 1
    fi
}

validate_ctid_format() {
    if [[ ! "$1" =~ ^[1-9][0-9]{2,8}$ ]]; then
        err "CTID must be a number between 100 and 999999999."
        return 1
    fi
}

# Checks the ID against containers AND VMs on the whole cluster
validate_ctid_free() {
    validate_ctid_format "$1" || return 1
    if ! pvesh get /cluster/nextid --vmid "$1" >/dev/null 2>&1; then
        err "ID $1 is already used by a container or VM (checked cluster-wide)."
        return 1
    fi
}

validate_ctid_existing() {
    validate_ctid_format "$1" || return 1
    if ! pct config "$1" >/dev/null 2>&1; then
        err "Container $1 does not exist on this node."
        return 1
    fi
}

next_free_ctid() { pvesh get /cluster/nextid 2>/dev/null | tr -dc '0-9'; }

validate_hostname() {
    local h="$1"
    if [[ -z "$h" ]]; then err "Hostname cannot be empty."; return 1; fi
    if [[ "$h" == *" "* ]]; then err "Hostname cannot contain spaces."; return 1; fi
    if [[ "$h" == *_* ]]; then err "Hostname cannot contain underscores. Use hyphens (docker-lxc)."; return 1; fi
    if (( ${#h} > 63 )); then err "Hostname can have at most 63 characters."; return 1; fi
    if [[ ! "$h" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ ]]; then
        err "Hostname must start/end with a letter or digit and may contain hyphens."
        return 1
    fi
}

validate_username() {
    local u="$1"
    if [[ ! "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
        err "Invalid username '$u' (lowercase letters, digits, '-' and '_', max 32 chars, must not start with a digit)."
        return 1
    fi
    if [[ "$u" == root ]]; then
        err "'root' always exists, do not list it as a user."
        return 1
    fi
}

# Comma separated list, empty is allowed
validate_user_list() {
    local list="$1" u
    local -a users=()
    IFS=',' read -ra users <<< "$list"
    for u in "${users[@]}"; do
        u="${u//[[:space:]]/}"
        if [[ -n "$u" ]]; then
            validate_username "$u" || return 1
        fi
    done
}

validate_ipv4() {
    local ip="$1" o
    local -a octets=()
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS='.' read -ra octets <<< "$ip"
    for o in "${octets[@]}"; do
        (( 10#$o <= 255 )) || return 1
    done
}

validate_ipv4_cidr() {
    local ip="${1%/*}" prefix="${1##*/}"
    if [[ "$1" != */* ]] || ! validate_ipv4 "$ip" || [[ ! "$prefix" =~ ^[0-9]{1,2}$ ]] || (( prefix > 32 )); then
        err "Invalid IPv4 address '$1' — use address/prefix, e.g. 192.168.1.50/24."
        return 1
    fi
}

validate_net_ip() { # dhcp or CIDR
    if [[ "$1" == dhcp ]]; then return 0; fi
    validate_ipv4_cidr "$1"
}

validate_net_ip6() { # empty, dhcp, auto or CIDR
    case "$1" in
        ""|dhcp|auto) return 0 ;;
    esac
    if [[ ! "$1" =~ ^[0-9a-fA-F:]+/[0-9]{1,3}$ ]]; then
        err "Invalid IPv6 setting '$1' — use dhcp, auto or address/prefix."
        return 1
    fi
}

validate_gateway() {
    if ! validate_ipv4 "$1"; then
        err "Invalid gateway '$1'."
        return 1
    fi
}

validate_dns_list() { # space or comma separated IPv4 list
    local s
    for s in ${1//,/ }; do
        if ! validate_ipv4 "$s"; then
            err "Invalid DNS server '$s'."
            return 1
        fi
    done
}

validate_vlan() {
    if [[ -z "$1" ]]; then return 0; fi
    validate_uint_range "VLAN tag" "$1" 1 4094
}

validate_tags() { # tags separated by ; or ,
    if [[ -z "$1" ]]; then return 0; fi
    if [[ ! "$1" =~ ^[a-zA-Z0-9_.+-]+([;,][a-zA-Z0-9_.+-]+)*$ ]]; then
        err "Invalid tags '$1' — use letters, digits, '-', '_', '.', '+' separated by ';' or ','."
        return 1
    fi
}

validate_mount_spec() { # /host/path:/ct/path
    local host="${1%%:*}" ct="${1#*:}"
    if [[ "$1" != *:* || "$host" != /* || "$ct" != /* ]]; then
        err "Invalid mount '$1' — use /host/path:/container/path."
        return 1
    fi
    if [[ ! -d "$host" ]]; then
        err "Host directory '$host' does not exist."
        return 1
    fi
}

SSH_KEY_REGEX='^(ssh-(rsa|ed25519|dss)|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/]+=*([[:space:]].*)?$'

# File must contain at least one valid public key and nothing else (comments allowed)
validate_ssh_key_file() {
    local f="$1" line n=0
    if [[ ! -f "$f" ]]; then err "SSH key file not found: $f"; return 1; fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ -z "${line//[[:space:]]/}" || "$line" == \#* ]]; then continue; fi
        if [[ ! "$line" =~ $SSH_KEY_REGEX ]]; then
            err "File $f contains a line that is not a valid SSH public key."
            return 1
        fi
        n=$((n + 1))
    done < "$f"
    if (( n == 0 )); then
        err "SSH key file $f is empty."
        return 1
    fi
}

# ===============================================================================
# Storage, network and templates on the host
# ===============================================================================

# Prints "name<TAB>type<TAB>free GiB" for enabled storages with the given content type
list_storages() {
    pvesm status --content "$1" --enabled 1 2>/dev/null |
        awk 'NR > 1 {printf "%s\t%s\t%.1f\n", $1, $2, $6 / 1024 / 1024}'
}

validate_storage() {
    if ! list_storages rootdir | cut -f1 | grep -qxF -- "$1"; then
        err "Storage '$1' does not exist or cannot hold container disks (content 'rootdir')."
        return 1
    fi
}

list_bridges() {
    local d
    for d in "${LXC_SYS_NET:-/sys/class/net}"/*/bridge; do
        if [[ -d "$d" ]]; then basename "$(dirname "$d")"; fi
    done
}

validate_bridge() {
    if [[ -z "$1" || ! -e "${LXC_SYS_NET:-/sys/class/net}/$1" ]]; then
        err "Network bridge '$1' does not exist (available: $(list_bridges | paste -sd' ' -))."
        return 1
    fi
}

# Local template volids (e.g. local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst)
list_templates() {
    local st
    while read -r st; do
        pveam list "$st" 2>/dev/null | awk 'NR > 1 && $1 ~ /\.tar\.(zst|xz|gz)$/ {print $1}'
    done < <(list_storages vztmpl | cut -f1)
}

# volid or file name -> bare name without storage prefix and extension
template_name() {
    local n="${1#*:vztmpl/}"
    n="${n%.tar.*}"
    printf '%s' "$n"
}

template_ostype() {
    case "$(template_name "$1")" in
        debian-*) echo debian ;;
        ubuntu-*) echo ubuntu ;;
        *) echo "" ;;
    esac
}

# Resolve a template spec — full volid, file name, exact name or a name prefix
# such as "debian-13" / "ubuntu-24.04" — to a local volid (newest match wins).
resolve_template() {
    local spec="$1" volid name
    local -a matches=()
    while read -r volid; do
        [[ -z "$volid" ]] && continue
        name="$(template_name "$volid")"
        if [[ "$volid" == "$spec" || "${volid#*:vztmpl/}" == "$spec" || "$name" == "$spec" ]]; then
            printf '%s\n' "$volid"
            return 0
        fi
        if [[ "$name" == "$spec"* ]]; then
            matches+=("$volid")
        fi
    done < <(list_templates)
    (( ${#matches[@]} > 0 )) || return 1
    printf '%s\n' "${matches[@]}" | sort -V | tail -1
}

# Debian/Ubuntu system templates offered by the Proxmox catalogue
list_available_templates() {
    pveam update >/dev/null 2>&1 || warn "pveam update failed, using the cached template catalogue."
    pveam available --section system 2>/dev/null | awk '{print $2}' | grep -E '^(debian|ubuntu)-' | sort -V
}

# download_template SPEC [STORAGE] — downloads the newest catalogue entry
# matching SPEC and prints its volid. Messages go to stderr.
download_template() {
    local spec="$1" storage="${2:-local}" tpl="" t
    while read -r t; do
        if [[ "$t" == "$spec"* ]]; then tpl="$t"; fi
    done < <(list_available_templates)
    if [[ -z "$tpl" ]]; then
        err "No template matching '$spec' in the Proxmox catalogue (pveam available --section system)."
        return 1
    fi
    info "Downloading template $tpl to storage '$storage'..." >&2
    pveam download "$storage" "$tpl" >&2 || return 1
    printf '%s\n' "$storage:vztmpl/$tpl"
}

# ===============================================================================
# Container helpers
# ===============================================================================

# Run a command in a container without letting it read our stdin
ct_exec() { local ctid="$1"; shift; pct exec "$ctid" -- "$@" </dev/null; }

ct_exists() { pct config "$1" >/dev/null 2>&1; }
ct_status() { pct status "$1" 2>/dev/null | awk '{print $2}'; }
ct_is_running() { [[ "$(ct_status "$1")" == running ]]; }

# Value of a key in the current (non-snapshot) container config
ct_config_value() {
    pct config "$1" 2>/dev/null | awk -v k="$2" 'index($0, k ": ") == 1 {print substr($0, length(k) + 3); exit}'
}

ct_ostype() { ct_config_value "$1" ostype; }
ct_hostname() { ct_config_value "$1" hostname; }

ct_has_tag() {
    local tags
    tags="$(ct_config_value "$1" tags)"
    [[ ";${tags//,/;};" == *";$2;"* ]]
}

ct_add_tag() {
    local ctid="$1" tag="$2" tags
    if ct_has_tag "$ctid" "$tag"; then return 0; fi
    tags="$(ct_config_value "$ctid" tags)"
    run pct set "$ctid" --tags "${tags:+$tags;}$tag"
}

# Primary user stored in the container notes (primary_user=...), else UID 1000, else root
ct_primary_user() {
    local u
    u="$(pct config "$1" 2>/dev/null | grep -oP 'primary_user=\K[a-z_][a-z0-9_-]*' | head -1 || true)"
    if [[ -z "$u" ]]; then
        # shellcheck disable=SC2016  # awk program, not shell
        u="$(ct_exec "$1" awk -F: '$3 == 1000 {print $1; exit}' /etc/passwd 2>/dev/null || true)"
    fi
    printf '%s' "${u:-root}"
}

ct_ip() {
    ct_exec "$1" ip -4 -o addr show dev eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1 || true
}

# ct_wait_ip CTID [timeout_s] — prints the IPv4 address or nothing
ct_wait_ip() {
    local ctid="$1" timeout="${2:-30}" t=0 ip=""
    while (( t < timeout )); do
        ip="$(ct_ip "$ctid")"
        if [[ -n "$ip" ]]; then break; fi
        sleep 3
        t=$((t + 3))
    done
    printf '%s' "$ip"
}

# Wait until the container accepts commands and systemd finished booting
wait_for_boot() { # CTID [timeout_s]
    local ctid="$1" timeout="${2:-60}" t=0
    until ct_exec "$ctid" true >/dev/null 2>&1; do
        if (( t >= timeout )); then return 1; fi
        sleep 2
        t=$((t + 2))
    done
    ct_exec "$ctid" sh -c 'if command -v systemctl >/dev/null 2>&1; then timeout 60 systemctl is-system-running --wait >/dev/null 2>&1; fi; true' >/dev/null 2>&1 || true
}

# Wait until DNS works in the container (what apt/apk actually need)
NET_CHECK_HOSTS="${NET_CHECK_HOSTS:-deb.debian.org archive.ubuntu.com dl-cdn.alpinelinux.org}"
wait_for_network() { # CTID [timeout_s]
    local ctid="$1" timeout="${2:-90}" t=0
    # shellcheck disable=SC2016  # expanded inside the container
    local check='for h in '"$NET_CHECK_HOSTS"'; do
        if command -v getent >/dev/null 2>&1; then getent hosts "$h" >/dev/null 2>&1 && exit 0
        else nslookup "$h" >/dev/null 2>&1 && exit 0; fi
    done; exit 1'
    while (( t < timeout )); do
        if ct_exec "$ctid" sh -c "$check" >/dev/null 2>&1; then return 0; fi
        sleep 3
        t=$((t + 3))
    done
    return 1
}

# ct_run_script CTID LOCAL_SCRIPT [ARGS...] — copies a script into the container
# (CRLF stripped) and runs it with bash. Arguments are visible in `ps`; never pass secrets.
ct_run_script() {
    local ctid="$1" script="$2" tmp remote rc=0
    shift 2
    remote="/root/.lxc-$(basename "$script" .sh)-$$.sh"
    tmp="$(mktemp)"
    tr -d '\r' < "$script" > "$tmp"
    pct push "$ctid" "$tmp" "$remote" --perms 0700 || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    pct exec "$ctid" -- bash "$remote" "$@" </dev/null || rc=$?
    ct_exec "$ctid" rm -f "$remote" || true
    return "$rc"
}

# Ask Proxmox for the next free mpN / devN index
ct_next_index() { # CTID PREFIX
    local i=0
    while pct config "$1" 2>/dev/null | grep -q "^$2$i: "; do i=$((i + 1)); done
    printf '%s' "$i"
}

# ===============================================================================
# NVIDIA (host side)
# ===============================================================================

nvidia_host_loaded() { [[ -r /sys/module/nvidia/version && -c /dev/nvidiactl ]]; }

# Version of the loaded host kernel module, e.g. 570.172.08
nvidia_host_driver() {
    if [[ -r /sys/module/nvidia/version ]]; then
        tr -d '[:space:]' < /sys/module/nvidia/version
    else
        nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1 || true
    fi
}

# Highest CUDA version the host driver supports, e.g. 12.8 (from the nvidia-smi header)
nvidia_host_cuda_max() {
    nvidia-smi 2>/dev/null | grep -oP 'CUDA Version: \K[0-9]+\.[0-9]+' | head -1 || true
}

# GPU indexes N of /dev/nvidiaN on the host
nvidia_host_gpus() {
    local d
    for d in /dev/nvidia[0-9]*; do
        if [[ -c "$d" ]]; then printf '%s\n' "${d#/dev/nvidia}"; fi
    done
}

# "index: name, memory" lines for display
nvidia_host_gpu_info() {
    nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader 2>/dev/null || true
}

validate_nvidia_gpus() { # all | 0 | 0,1
    local g
    local -a list=()
    if [[ "$1" == all ]]; then return 0; fi
    IFS=',' read -ra list <<< "${1//[[:space:]]/}"
    if (( ${#list[@]} == 0 )); then err "No GPU selected."; return 1; fi
    for g in "${list[@]}"; do
        if [[ ! "$g" =~ ^[0-9]+$ || ! -c "/dev/nvidia$g" ]]; then
            err "GPU '$g' does not exist on the host (available: $(nvidia_host_gpus | paste -sd, -))."
            return 1
        fi
    done
}

validate_nvidia_driver() { # auto | 570.172.08
    if [[ "$1" == auto || "$1" =~ ^[0-9]{3}\.[0-9]{1,3}(\.[0-9]{1,3})?$ ]]; then return 0; fi
    err "Invalid driver version '$1' — use 'auto' or e.g. 570.172.08."
    return 1
}

validate_cuda_spec() { # auto | latest | none | 12.8
    if [[ "$1" =~ ^(auto|latest|none|[0-9]{2}\.[0-9])$ ]]; then return 0; fi
    err "Invalid CUDA setting '$1' — use auto, latest, none or a version like 12.8."
    return 1
}

# Device nodes to pass into a container for the selected GPUs
nvidia_host_devices() { # all | 0,1
    local sel="${1:-all}" g d
    local -a gpus=()
    if [[ "$sel" == all ]]; then
        mapfile -t gpus < <(nvidia_host_gpus)
    else
        IFS=',' read -ra gpus <<< "${sel//[[:space:]]/}"
    fi
    for g in "${gpus[@]}"; do printf '/dev/nvidia%s\n' "$g"; done
    for d in /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-uvm-tools /dev/nvidia-caps/nvidia-cap*; do
        if [[ -c "$d" ]]; then printf '%s\n' "$d"; fi
    done
}

# /dev/nvidia-uvm only appears once nvidia_uvm is loaded — CUDA needs it
nvidia_ensure_uvm() {
    if [[ -c /dev/nvidia-uvm ]]; then return 0; fi
    warn "/dev/nvidia-uvm is missing on the host (module nvidia_uvm not loaded)."
    if command -v nvidia-modprobe >/dev/null 2>&1; then
        nvidia-modprobe -u -c=0 || true
    else
        modprobe nvidia_uvm || true
    fi
    if [[ -c /dev/nvidia-uvm ]]; then
        ok "nvidia_uvm loaded"
        if [[ ! -f /etc/modules-load.d/nvidia-uvm.conf ]]; then
            echo nvidia_uvm > /etc/modules-load.d/nvidia-uvm.conf
            info "Added /etc/modules-load.d/nvidia-uvm.conf so it loads at boot."
        fi
        return 0
    fi
    err "Could not create /dev/nvidia-uvm — CUDA will not work in containers."
    return 1
}

# ===============================================================================
# Number menus — the user only types numbers (Enter = default)
# ===============================================================================

# choose VAR "Title" DEFAULT ITEM... — one item, result is its number (1-based)
choose() {
    local _lxc_var="$1" _lxc_title="$2" _lxc_def="$3" _lxc_ans _lxc_i
    shift 3
    local -a _lxc_items=("$@")
    if (( _lxc_def < 1 || _lxc_def > ${#_lxc_items[@]} )); then _lxc_def=1; fi
    printf '\n%s\n' "${BOLD}${_lxc_title}${RESET}"
    _lxc_hint
    for _lxc_i in "${!_lxc_items[@]}"; do
        if (( _lxc_i + 1 == _lxc_def )); then
            printf '  %s%2d)%s %s %s←%s\n' "$YELLOW" $((_lxc_i + 1)) "$RESET" "${_lxc_items[_lxc_i]}" "$GREEN" "$RESET"
        else
            printf '  %s%2d)%s %s\n' "$YELLOW" $((_lxc_i + 1)) "$RESET" "${_lxc_items[_lxc_i]}"
        fi
    done
    while true; do
        read -r -p "${MAGENTA}Number (Enter = $_lxc_def): ${RESET}" _lxc_ans || [[ -n "$_lxc_ans" ]] || no_input
        _lxc_ans="${_lxc_ans//[[:space:]]/}"
        if [[ -z "$_lxc_ans" ]]; then _lxc_ans="$_lxc_def"; fi
        if [[ "$_lxc_ans" =~ ^[0-9]+$ ]] && (( 10#$_lxc_ans >= 1 && 10#$_lxc_ans <= ${#_lxc_items[@]} )); then break; fi
        err "Enter a number from 1 to ${#_lxc_items[@]}."
    done
    printf -v "$_lxc_var" '%s' "$((10#$_lxc_ans))"
}

# choose_multi VAR "Title" "DEFAULTS" ITEM... — several items: "1 3 5", "1,3", "2-4";
# Enter = the pre-selected [x] items, 0 = none. Result: sorted numbers separated by spaces.
choose_multi() {
    local _lxc_var="$1" _lxc_title="$2" _lxc_def="$3" _lxc_ans _lxc_tok _lxc_a _lxc_b _lxc_n _lxc_bad _lxc_mark
    local _lxc_result=""
    shift 3
    local -a _lxc_items=("$@")
    local -A _lxc_sel=()
    while true; do
        printf '\n%s\n' "${BOLD}${_lxc_title}${RESET}"
        _lxc_hint
        for (( _lxc_n = 1; _lxc_n <= ${#_lxc_items[@]}; _lxc_n++ )); do
            _lxc_mark="[ ]"
            if has_choice "$_lxc_def" "$_lxc_n"; then _lxc_mark="${GREEN}[x]${RESET}"; fi
            printf '  %s %s%2d)%s %s\n' "$_lxc_mark" "$YELLOW" "$_lxc_n" "$RESET" "${_lxc_items[_lxc_n - 1]}"
        done
        while true; do
            read -r -p "${MAGENTA}Numbers separated by spaces, e.g. 1 3 (Enter = keep [x], 0 = none): ${RESET}" _lxc_ans || [[ -n "$_lxc_ans" ]] || no_input
            if [[ -z "${_lxc_ans//[[:space:]]/}" ]]; then _lxc_ans="$_lxc_def"; fi
            _lxc_sel=()
            _lxc_bad=0
            for _lxc_tok in ${_lxc_ans//,/ }; do
                if [[ "$_lxc_tok" == 0 ]]; then continue; fi
                if [[ "$_lxc_tok" =~ ^([0-9]+)-([0-9]+)$ ]]; then
                    _lxc_a=$((10#${BASH_REMATCH[1]})) _lxc_b=$((10#${BASH_REMATCH[2]}))
                elif [[ "$_lxc_tok" =~ ^[0-9]+$ ]]; then
                    _lxc_a=$((10#$_lxc_tok)) _lxc_b=$_lxc_a
                else
                    _lxc_bad=1; break
                fi
                if (( _lxc_a < 1 || _lxc_b > ${#_lxc_items[@]} || _lxc_a > _lxc_b )); then _lxc_bad=1; break; fi
                for (( _lxc_n = _lxc_a; _lxc_n <= _lxc_b; _lxc_n++ )); do _lxc_sel[$_lxc_n]=1; done
            done
            if [[ "$_lxc_bad" == 0 ]]; then break; fi
            err "Use numbers from 1 to ${#_lxc_items[@]} separated by spaces (ranges like 2-4 work too)."
        done
        _lxc_result="$(printf '%s\n' "${!_lxc_sel[@]}" | sort -n | paste -sd' ' -)"
        break
    done
    printf -v "$_lxc_var" '%s' "$_lxc_result"
}

# has_choice "1 3 5" 3 — is the number in the list?
has_choice() { [[ " $1 " == *" $2 "* ]]; }

# "ctid<TAB>status<TAB>name" for all containers on this node, sorted by ID
ct_list() {
    pct list 2>/dev/null | awk 'NR > 1 {printf "%s\t%s\t%s\n", $1, $2, $NF}' | sort -n
}

# Recommended rootfs size in GB for the chosen software (peak use during installation,
# e.g. CUDA .deb files + the unpacked toolkit). Args: docker portainer nvidia cuda dev uv (0|1)
recommended_disk_gb() {
    local need=4
    if [[ "$1" == 1 ]]; then need=$((need + 2)); fi
    if [[ "$2" == 1 ]]; then need=$((need + 1)); fi
    if [[ "$3" == 1 ]]; then need=$((need + 4)); fi
    if [[ "$4" == 1 ]]; then need=$((need + 10)); fi
    if [[ "$5" == 1 ]]; then need=$((need + 2)); fi
    if [[ "$6" == 1 ]]; then need=$((need + 1)); fi
    local s
    for s in 4 8 12 16 20 24 32 48 64 96 128; do
        if (( s >= need )); then echo "$s"; return; fi
    done
    echo "$need"
}

# Free space on / inside a running container, in GB
ct_free_gb() { ct_exec "$1" df --output=avail -BG / 2>/dev/null | tail -1 | tr -dc '0-9'; }
ct_rootfs_gb() { ct_config_value "$1" rootfs | grep -oE 'size=[0-9]+G' | tr -dc '0-9'; }

# Install the NVIDIA Container Toolkit so Docker containers can use the GPU (--gpus all)
ct_setup_nvidia_docker() {
    local ctid="$1"
    info "Enabling the NVIDIA GPU for Docker containers..."
    ct_run_script "$ctid" "$LXC_LIB_DIR/ct/nvidia_docker.sh" || return 1
    if ct_exec "$ctid" docker run --rm --gpus all debian:stable-slim nvidia-smi -L; then
        ok "The GPU works inside Docker containers (docker run --gpus all ...)"
    else
        warn "Test container did not see the GPU. Check: pct exec $ctid -- docker run --rm --gpus all debian:stable-slim nvidia-smi"
    fi
}

# Does the container have a working NVIDIA driver?
ct_has_nvidia() { ct_exec "$1" nvidia-smi -L >/dev/null 2>&1; }
ct_has_docker() { ct_exec "$1" sh -c 'command -v docker' >/dev/null 2>&1; }

# ===============================================================================
# Apps: apps/<name>.sh, menu text in its "# name: ..." line
# ===============================================================================

APPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/apps"

list_apps() {
    local f
    for f in "$APPS_DIR"/*.sh; do
        if [[ -f "$f" ]]; then basename "$f" .sh; fi
    done
}

app_label() {
    local label
    label="$(sed -n 's/^# name:[[:space:]]*//p' "$APPS_DIR/$1.sh" 2>/dev/null | head -1 | tr -d '\r')"
    printf '%s' "${label:-$1}"
}

validate_app() {
    if [[ ! "$1" =~ ^[a-z0-9][a-z0-9-]*$ || ! -f "$APPS_DIR/$1.sh" ]]; then
        err "Unknown app: $1 (available: $(list_apps | tr '\n' ' '))"
        return 1
    fi
}
