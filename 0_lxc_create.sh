#!/usr/bin/env bash
# ===============================================================================
# Proxmox LXC Creation Menu
# Everything is chosen by number from lists (several at once like "1 3 5").
# A new container is shown as one overview: Enter creates it, a number changes
# one line. All choices are remembered in .lxc_defaults.
# The menu only collects settings; the work is done by the modular scripts.
#
# Usage: ./0_lxc_create.sh [--profile NAME] [--dry-run] [--help]
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

CONFIG_FILE="$SCRIPT_DIR/.lxc_defaults"
PROFILE_DIR="$SCRIPT_DIR/profiles"
PROFILE=""
DEFAULT_PASSWORD="123456"

list_profiles() {
    local f
    for f in "$PROFILE_DIR"/*.conf; do
        if [[ -f "$f" ]]; then printf '%s ' "$(basename "$f" .conf)"; fi
    done
}

usage() {
    cat <<EOF
Usage: $0 [--profile NAME] [--dry-run]

  --profile NAME   Start from profiles/NAME.conf (available: $(list_profiles))
  --dry-run        Go through the menus, but only print what would be done
  -h, --help       Show this help

Non-interactive use: see ./lxc_create_base.sh --help
EOF
}

while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --profile) [[ $# -ge 2 ]] || die "--profile needs a name"; PROFILE="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        *) die "Unknown option: $1 (see --help)" ;;
    esac
done

# ===============================================================================
# Saved settings: built-in < .lxc_defaults < profile
# ===============================================================================

DEFAULT_KEYS=(TEMPLATE ROOTFS_STORAGE ROOTFS_SIZE CORES MEMORY SWAP BRIDGE CT_USER EXTRA_USERS UNPRIVILEGED
              SSH_KEY_FILE OPT_DOCKER OPT_PORTAINER NVIDIA_ENABLED ONBOOT UNATTENDED TUN GPU HARDEN_SSH
              EXPIRE_PASSWORD FIREWALL TAGS MOUNTS KNOWN_MOUNTS AI_CORE_PATH NVIDIA_AI APPS)
NVIDIA_KEYS=(NVIDIA_DRIVER NVIDIA_GPUS NVIDIA_CUDA NVIDIA_DEV_PACKAGES NVIDIA_DOCKER NVIDIA_UV NVIDIA_PYTHON AI_CORE)
LEGACY_KEYS=(SAVED_ROOTFS_STORAGE SAVED_ROOTFS_SIZE SAVED_CORES SAVED_MEMORY SAVED_USER SAVED_EXTRA_USERS SAVED_BRIDGE)

TEMPLATE=""
ROOTFS_STORAGE=local-lvm
ROOTFS_SIZE=8
CORES=2
MEMORY=2048
SWAP=0
BRIDGE=vmbr0
CT_USER=""
EXTRA_USERS=""
UNPRIVILEGED=1
SSH_KEY_FILE=""
OPT_DOCKER=0
OPT_PORTAINER=0
NVIDIA_ENABLED=0
ONBOOT=0
UNATTENDED=0
TUN=0
GPU=0
HARDEN_SSH=0
EXPIRE_PASSWORD=0
FIREWALL=0
TAGS=""
MOUNTS=""
KNOWN_MOUNTS=""
AI_CORE_PATH=/mnt/ai_core
NVIDIA_AI=0
APPS=""
NVIDIA_DRIVER=auto
NVIDIA_GPUS=all
NVIDIA_CUDA=auto
NVIDIA_DEV_PACKAGES=1
NVIDIA_UV=0
# shellcheck disable=SC2034  # saved/loaded through NVIDIA_KEYS
NVIDIA_PYTHON=3.13
AI_CORE=""

HAVE_SAVED=0
if [[ -f "$CONFIG_FILE" ]]; then HAVE_SAVED=1; fi
load_kv_file "$CONFIG_FILE" "${DEFAULT_KEYS[@]}" "${NVIDIA_KEYS[@]}" "${LEGACY_KEYS[@]}"
# Migrate the old SAVED_* format (cleared on the next save)
ROOTFS_STORAGE="${SAVED_ROOTFS_STORAGE:-$ROOTFS_STORAGE}"
ROOTFS_SIZE="${SAVED_ROOTFS_SIZE:-$ROOTFS_SIZE}"
CORES="${SAVED_CORES:-$CORES}"
MEMORY="${SAVED_MEMORY:-$MEMORY}"
CT_USER="${SAVED_USER:-$CT_USER}"
EXTRA_USERS="${SAVED_EXTRA_USERS:-$EXTRA_USERS}"
BRIDGE="${SAVED_BRIDGE:-$BRIDGE}"
if [[ -n "$PROFILE" ]]; then
    [[ -f "$PROFILE_DIR/$PROFILE.conf" ]] || die "Profile '$PROFILE' not found in $PROFILE_DIR"
    load_kv_file "$PROFILE_DIR/$PROFILE.conf" "${DEFAULT_KEYS[@]}" "${NVIDIA_KEYS[@]}"
    HAVE_SAVED=1
fi
# GPU in Docker is always automatic: when the container has Docker, it gets the GPU too
# shellcheck disable=SC2034  # saved through NVIDIA_KEYS
NVIDIA_DOCKER=auto

# Unique per container — never saved
CTID="" CT_HOSTNAME="" PASSWORD="$DEFAULT_PASSWORD"
NET_IP=dhcp NET_GW="" NET_IP6="" NET_VLAN="" NET_DNS=""

save_defaults() {
    local k
    if [[ "$DRY_RUN" == 1 ]]; then return 0; fi
    for k in "${LEGACY_KEYS[@]}"; do printf -v "$k" '%s' ""; done
    update_kv_file "$CONFIG_FILE" "${DEFAULT_KEYS[@]}" "${NVIDIA_KEYS[@]}" "${LEGACY_KEYS[@]}" ||
        warn "Could not save the settings to $CONFIG_FILE"
}

# Index (1-based) of VALUE in the remaining arguments, or DEFAULT
index_of() { # index_of VALUE DEFAULT ITEM...
    local v="$1" def="$2" i=1 item
    shift 2
    for item in "$@"; do
        if [[ "$item" == "$v" ]]; then echo "$i"; return 0; fi
        i=$((i + 1))
    done
    echo "$def"
}

# Add/remove one entry of a comma separated list variable
list_add() { local -n __l="$1"; if [[ ",$__l," != *",$2,"* ]]; then __l="${__l:+$__l,}$2"; fi; }
list_remove() {
    local -n __l="$1"
    local out="" e
    local -a items=()
    IFS=',' read -ra items <<< "$__l"
    for e in "${items[@]}"; do
        if [[ -n "$e" && "$e" != "$2" ]]; then out="${out:+$out,}$e"; fi
    done
    __l="$out"
}

# ===============================================================================
# Pickers — numbers only, text only where a value must be typed
# ===============================================================================

pick_ctid() {
    local next
    next="$(next_free_ctid || true)"
    while true; do
        prompt CTID "Container ID" "${CTID:-$next}"
        if validate_ctid_free "$CTID"; then break; fi
    done
}

pick_hostname() {
    while true; do
        prompt CT_HOSTNAME "Hostname" "${CT_HOSTNAME:-lxc-$CTID}"
        if validate_hostname "$CT_HOSTNAME"; then break; fi
    done
}

download_template_menu() {
    local -a avail=()
    local n storage
    info "Loading the Proxmox template catalogue..."
    mapfile -t avail < <(list_available_templates)
    if (( ${#avail[@]} == 0 )); then
        err "No Debian/Ubuntu templates in the catalogue (no internet on the host?)."
        return 1
    fi
    choose n "Template to download" "${#avail[@]}" "${avail[@]}"
    storage="$(list_storages vztmpl | cut -f1 | grep -x local || list_storages vztmpl | cut -f1 | head -1)"
    if [[ "$DRY_RUN" == 1 ]]; then
        info "[dry-run] Would download ${avail[n - 1]} to '$storage'."
        TEMPLATE="${avail[n - 1]}"
        return 0
    fi
    pveam download "$storage" "${avail[n - 1]}" || { err "Template download failed."; return 1; }
    TEMPLATE="$storage:vztmpl/${avail[n - 1]}"
}

pick_template() {
    local -a tpls=() labels=()
    local n def=1 v i
    while read -r v; do
        case "$(template_ostype "$v")" in
            debian|ubuntu) tpls+=("$v") ;;
        esac
    done < <(list_templates | sort -V)
    if (( ${#tpls[@]} == 0 )); then
        warn "No local Debian/Ubuntu template — choose one to download."
        download_template_menu
        return
    fi
    for i in "${!tpls[@]}"; do
        labels+=("$(template_name "${tpls[i]}")")
        if [[ "$(template_ostype "${tpls[i]}")" == debian ]]; then def=$((i + 1)); fi
    done
    def="$(index_of "$TEMPLATE" "$def" "${tpls[@]}")"
    labels+=("Download another template...")
    HINT="Base system of the container. Debian 13 is recommended." choose n "Template" "$def" "${labels[@]}"
    if (( n > ${#tpls[@]} )); then
        download_template_menu || pick_template
        return
    fi
    TEMPLATE="${tpls[n - 1]}"
}

pick_storage() {
    local -a rows=() names=() labels=()
    local n name type free
    mapfile -t rows < <(list_storages rootdir)
    (( ${#rows[@]} > 0 )) || die "No storage for container disks found (pvesm status --content rootdir)."
    for n in "${!rows[@]}"; do
        IFS=$'\t' read -r name type free <<< "${rows[n]}"
        names+=("$name")
        labels+=("$(printf '%-16s %-10s %8s GiB free' "$name" "$type" "$free")")
    done
    if (( ${#names[@]} == 1 )); then ROOTFS_STORAGE="${names[0]}"; info "Storage: $ROOTFS_STORAGE"; return; fi
    HINT="Where the disk lives. lvmthin = fast + snapshots, dir = plain folder (no snapshots)." choose n "Storage for the container disk" "$(index_of "$ROOTFS_STORAGE" 1 "${names[@]}")" "${labels[@]}"
    ROOTFS_STORAGE="${names[n - 1]}"
}

pick_resources() {
    local -a cores=(1 2 4 8) mem=(512 2048 8192 32768) disk=(4 8 32 64)
    local -a names=("Small " "Medium" "Large " "AI/GPU")
    local -a labels=()
    local n i max_cpu max_mem
    max_cpu="$(host_cpus)"
    max_mem="$(host_mem_mb)"
    for i in "${!names[@]}"; do
        labels+=("${names[i]}  ${cores[i]} CPU, ${mem[i]} MB RAM, ${disk[i]} GB disk")
    done
    labels+=("Keep    $CORES CPU, $MEMORY MB RAM, $ROOTFS_SIZE GB disk")
    labels+=("Custom (type the values)")
    HINT="CPU and RAM can be changed any time in Proxmox; the disk can only grow. NVIDIA + CUDA needs about 24 GB." choose n "Size" 5 "${labels[@]}"
    if (( n <= 4 )); then
        CORES="${cores[n - 1]}"
        MEMORY="${mem[n - 1]}"
        ROOTFS_SIZE="${disk[n - 1]}"
    elif (( n == 6 )); then
        ask_number CORES "CPU cores" 1 "$max_cpu"
        ask_number MEMORY "RAM in MB" 64 "$max_mem"
        ask_number ROOTFS_SIZE "Disk in GB" 1 65536
    fi
    if (( CORES > max_cpu )); then CORES="$max_cpu"; warn "Host has only $max_cpu CPUs — using $CORES."; fi
    if (( MEMORY > max_mem )); then MEMORY="$max_mem"; warn "Host has only $max_mem MB RAM — using $MEMORY."; fi
}

# ask_number VAR "Question" MIN MAX
ask_number() {
    local __var="$1" __q="$2" __min="$3" __max="$4" __ans
    while true; do
        prompt __ans "$__q" "${!__var}"
        if validate_uint_range "$__q" "$__ans" "$__min" "$__max"; then break; fi
    done
    printf -v "$__var" '%s' "$__ans"
}

pick_bridge() {
    local -a bridges=()
    local n
    mapfile -t bridges < <(list_bridges)
    if (( ${#bridges[@]} <= 1 )); then
        BRIDGE="${bridges[0]:-$BRIDGE}"
        return
    fi
    HINT="The network the container is plugged into (vmbr0 is usually your LAN)." choose n "Network bridge" "$(index_of "$BRIDGE" 1 "${bridges[@]}")" "${bridges[@]}"
    BRIDGE="${bridges[n - 1]}"
}

pick_network() {
    local n
    HINT="DHCP = the router assigns the address. Static = always the same address." choose n "IP address" "$([[ "$NET_IP" == dhcp ]] && echo 1 || echo 2)" "DHCP (automatic)" "Static IP (type it)"
    if (( n == 1 )); then NET_IP=dhcp; NET_GW=""; return; fi
    while true; do
        [[ "$NET_IP" != dhcp ]] || NET_IP=""
        prompt NET_IP "IP address with prefix, e.g. 192.168.1.50/24" "$NET_IP"
        if validate_ipv4_cidr "$NET_IP"; then break; fi
    done
    while true; do
        prompt NET_GW "Gateway" "${NET_IP%.*/*}.1"
        if validate_gateway "$NET_GW"; then break; fi
    done
}

pick_users() {
    local n name
    local -a labels=("Only root")
    if [[ -n "$CT_USER" ]]; then labels+=("root + $CT_USER (sudo, SSH key)"); fi
    labels+=("root + another user (type the name)")
    HINT="The user gets sudo and the SSH key. It is remembered and offered next time." choose n "Users" "$([[ -n "$CT_USER" ]] && echo 2 || echo 1)" "${labels[@]}"
    if (( n == 1 )); then
        CT_USER=""
    elif (( n == ${#labels[@]} )); then
        while true; do
            prompt name "Username"
            if validate_username "$name"; then CT_USER="$name"; break; fi
        done
    fi
}

pick_password() {
    local n pw again
    HINT="Used for root and all users. Fine for a test LAN — change it for anything else." choose n "Password for root and the users" "$([[ "$PASSWORD" == "$DEFAULT_PASSWORD" ]] && echo 1 || echo 2)" "$DEFAULT_PASSWORD (the same for all test containers)" "Custom password (type it)"
    if (( n == 1 )); then PASSWORD="$DEFAULT_PASSWORD"; return; fi
    while true; do
        prompt_secret pw "Password"
        prompt_secret again "Repeat password"
        if [[ -n "$pw" && "$pw" == "$again" ]]; then PASSWORD="$pw"; return; fi
        err "Passwords are empty or do not match."
    done
}

pick_type() {
    local n
    HINT="Unprivileged is safer and works with Docker and NVIDIA. Privileged only for special cases." choose n "Container type" "$([[ "$UNPRIVILEGED" == 0 ]] && echo 2 || echo 1)" \
        "Unprivileged (recommended)" "Privileged (only if something really needs it)"
    if (( n == 1 )); then UNPRIVILEGED=1; else UNPRIVILEGED=0; fi
}

# Public key files offered in the menu, one per line
find_ssh_keys() {
    local f
    local -a found=()
    for f in "$SCRIPT_DIR"/*.pub /root/.ssh/*.pub /root/.ssh/authorized_keys "$SSH_KEY_FILE"; do
        if [[ -n "$f" && -s "$f" ]] && [[ " ${found[*]} " != *" $f "* ]] && validate_ssh_key_file "$f" 2>/dev/null; then
            found+=("$f")
            printf '%s\n' "$f"
        fi
    done
}

pick_ssh_key() {
    local -a keys=() labels=("No SSH key")
    local n def=1 path
    mapfile -t keys < <(find_ssh_keys)
    labels+=("${keys[@]}" "Other key file (type the path)")
    if [[ -n "$SSH_KEY_FILE" ]]; then def=$(( $(index_of "$SSH_KEY_FILE" 0 "${keys[@]}") + 1 )); fi
    HINT="Lets you log in with ssh without a password. The key is copied to root and the users." choose n "SSH key for root and the users" "$def" "${labels[@]}"
    if (( n == 1 )); then
        SSH_KEY_FILE=""
        HARDEN_SSH=0
    elif (( n == ${#labels[@]} )); then
        while true; do
            prompt path "Path to the public key file"
            if validate_ssh_key_file "$path"; then SSH_KEY_FILE="$path"; break; fi
        done
    else
        SSH_KEY_FILE="${keys[n - 2]}"
    fi
}

# checklist "Title" KEY LABEL [KEY LABEL...] — sets each KEY variable to 1 or 0
checklist() {
    local __title="$1" __sel __i __ref __defaults=""
    local -a __keys=() __labels=()
    shift
    while (( $# )); do __keys+=("$1"); __labels+=("$2"); shift 2; done
    for __i in "${!__keys[@]}"; do
        __ref="${__keys[__i]}"
        if [[ "${!__ref}" == 1 ]]; then __defaults+=" $((__i + 1))"; fi
    done
    choose_multi __sel "$__title" "${__defaults# }" "${__labels[@]}"
    for __i in "${!__keys[@]}"; do
        if has_choice "$__sel" $((__i + 1)); then printf -v "${__keys[__i]}" 1; else printf -v "${__keys[__i]}" 0; fi
    done
}

pick_software() {
    local n app i
    local -a apps=() app_on=()
    local -a items=(OPT_DOCKER "Docker" OPT_PORTAINER "Portainer web UI (adds Docker)")
    if nvidia_host_loaded; then
        items+=(NVIDIA_ENABLED "NVIDIA GPU – driver like the host + CUDA (GPU works in Docker too)")
    else
        NVIDIA_ENABLED=0
    fi
    mapfile -t apps < <(list_apps)
    for i in "${!apps[@]}"; do
        app_on[i]=0
        if [[ ",$APPS," == *",${apps[i]},"* ]]; then app_on[i]=1; fi
        items+=("app_on[$i]" "$(app_label "${apps[i]}")")
    done
    HINT="Type every number you want, e.g. 1 3. [x] = chosen now." checklist "Software in the container" "${items[@]}"
    APPS=""
    for i in "${!apps[@]}"; do
        app="${apps[i]}"
        if [[ "${app_on[i]}" == 1 ]]; then list_add APPS "$app"; fi
    done
    if [[ "$OPT_PORTAINER" == 1 ]]; then OPT_DOCKER=1; fi
    if [[ "$NVIDIA_ENABLED" == 1 ]]; then
        choose n "NVIDIA settings (driver $([[ "$NVIDIA_DRIVER" == auto ]] && echo 'like the host' || echo "$NVIDIA_DRIVER"), GPUs $NVIDIA_GPUS, CUDA $NVIDIA_CUDA)" 1 "Keep them" "Change"
        if (( n == 2 )); then pick_nvidia; else apply_ai_mount "$NVIDIA_AI"; fi
    else
        apply_ai_mount 0
    fi
}

pick_options() {
    local -a items=(ONBOOT "Start with the host" UNATTENDED "Automatic security updates")
    if [[ -c /dev/net/tun ]]; then items+=(TUN "TUN device (Tailscale, WireGuard, OpenVPN)"); else TUN=0; fi
    if [[ -c /dev/dri/renderD128 ]]; then items+=(GPU "Intel/AMD GPU /dev/dri (Jellyfin, Plex)"); else GPU=0; fi
    if [[ -n "$SSH_KEY_FILE" ]]; then items+=(HARDEN_SSH "SSH with key only (no password login)"); else HARDEN_SSH=0; fi
    items+=(EXPIRE_PASSWORD "Force a password change at the first login" FIREWALL "Proxmox firewall on the network card")
    HINT="Type every number you want, e.g. 1 3. [x] = chosen now." checklist "Options" "${items[@]}"
}

# Mount AI_CORE_PATH from the host at the same path when the AI folder is used
apply_ai_mount() { # 1|0
    local spec="$AI_CORE_PATH:$AI_CORE_PATH"
    if [[ "$1" == 1 ]]; then
        AI_CORE="$AI_CORE_PATH"
        if [[ -d "$AI_CORE_PATH" ]]; then
            list_add MOUNTS "$spec"
            list_add KNOWN_MOUNTS "$spec"
        else
            warn "$AI_CORE_PATH does not exist on the host — only the paths are set, nothing is mounted."
            list_remove MOUNTS "$spec"
        fi
    else
        AI_CORE=""
        list_remove MOUNTS "$spec"
    fi
}

pick_nvidia() {
    local host_ver host_cuda n sel i g path
    local -a labels=() gpus=() info_lines=()
    host_ver="$(nvidia_host_driver)"
    host_cuda="$(nvidia_host_cuda_max)"

    # Driver
    labels=("Same as the host: $host_ver (recommended)")
    if [[ "$NVIDIA_DRIVER" != auto ]]; then labels+=("Saved version: $NVIDIA_DRIVER"); fi
    labels+=("Other version (type it)")
    HINT="Inside a container the driver must be exactly the host version, otherwise nvidia-smi fails." choose n "NVIDIA driver in the container" "$([[ "$NVIDIA_DRIVER" != auto ]] && echo 2 || echo 1)" "${labels[@]}"
    if (( n == 1 )); then
        NVIDIA_DRIVER=auto
    elif (( n == ${#labels[@]} )); then
        while true; do
            prompt NVIDIA_DRIVER "Driver version, e.g. 570.172.08" "$host_ver"
            if validate_nvidia_driver "$NVIDIA_DRIVER"; then break; fi
        done
    fi

    # GPUs (asked only when the host has more than one)
    mapfile -t gpus < <(nvidia_host_gpus)
    mapfile -t info_lines < <(nvidia_host_gpu_info)
    if (( ${#gpus[@]} > 1 )); then
        labels=()
        local defaults=""
        for i in "${!gpus[@]}"; do
            labels+=("/dev/nvidia${gpus[i]}  ${info_lines[i]:-GPU ${gpus[i]}}")
            if [[ "$NVIDIA_GPUS" == all || ",$NVIDIA_GPUS," == *",${gpus[i]},"* ]]; then defaults+=" $((i + 1))"; fi
        done
        while true; do
            HINT="A container can use several GPUs; one GPU can also be shared by several containers." choose_multi sel "GPUs for this container" "${defaults# }" "${labels[@]}"
            if [[ -n "$sel" ]]; then break; fi
            err "Choose at least one GPU."
        done
        if [[ "$(wc -w <<< "$sel")" == "${#gpus[@]}" ]]; then
            NVIDIA_GPUS=all
        else
            NVIDIA_GPUS=""
            for i in $sel; do NVIDIA_GPUS="${NVIDIA_GPUS:+$NVIDIA_GPUS,}${gpus[i - 1]}"; done
        fi
    else
        NVIDIA_GPUS=all
    fi

    # CUDA
    labels=("Newest the host driver supports (CUDA ${host_cuda:-?})" "Latest available" "None (driver only)" "Specific version (type it)")
    case "$NVIDIA_CUDA" in auto) n=1 ;; latest) n=2 ;; none) n=3 ;; *) n=4 ;; esac
    HINT="CUDA (nvcc) is needed to compile e.g. llama.cpp. PyTorch brings its own. Needs ~10 GB disk." choose n "CUDA toolkit" "$n" "${labels[@]}"
    case "$n" in
        1) NVIDIA_CUDA=auto ;;
        2) NVIDIA_CUDA=latest ;;
        3) NVIDIA_CUDA=none ;;
        4) while true; do
               prompt NVIDIA_CUDA "CUDA version, e.g. 12.8" "${host_cuda:-12.8}"
               if validate_cuda_spec "$NVIDIA_CUDA"; then break; fi
           done ;;
    esac

    # Extras
    local defaults=""
    if [[ "$NVIDIA_DEV_PACKAGES" == 1 ]]; then defaults+=" 1"; fi
    if [[ "$NVIDIA_UV" == 1 ]]; then defaults+=" 2"; fi
    if [[ "$NVIDIA_AI" == 1 ]]; then defaults+=" 3"; fi
    HINT="Dev packages = everything to build AI tools. Shared AI folder = models/caches stored once on the host." choose_multi sel "GPU extras" "${defaults# }" \
        "Dev packages (build-essential, git, ffmpeg, python3-dev/venv, ninja, nvtop, NCCL)" \
        "uv + huggingface_hub" \
        "Shared AI folder $AI_CORE_PATH (HF/Torch/Ollama caches, mounted from the host)"
    if has_choice "$sel" 1; then NVIDIA_DEV_PACKAGES=1; else NVIDIA_DEV_PACKAGES=0; fi
    if has_choice "$sel" 2; then NVIDIA_UV=1; else NVIDIA_UV=0; fi
    if has_choice "$sel" 3; then NVIDIA_AI=1; else NVIDIA_AI=0; fi

    if [[ "$NVIDIA_AI" == 1 ]]; then
        HINT="This host folder is mounted into the container at the same path." choose n "Shared AI folder" 1 "$AI_CORE_PATH (saved)" "Other path (type it)"
        if (( n == 2 )); then
            while true; do
                prompt path "Folder path (same on the host and in the container)" "$AI_CORE_PATH"
                if [[ "$path" == /* ]]; then break; fi
                err "Use an absolute path, e.g. /mnt/ai_core"
            done
            list_remove MOUNTS "$AI_CORE_PATH:$AI_CORE_PATH"
            AI_CORE_PATH="$path"
        fi
    fi
    apply_ai_mount "$NVIDIA_AI"
}

pick_swap() {
    local n
    HINT="Extra memory on disk when RAM runs out. 0 is fine for most containers." choose n "Swap" "$(index_of "$SWAP" 5 0 512 1024 2048)" "0 MB" "512 MB" "1024 MB" "2048 MB" "Other (type it)"
    case "$n" in 1) SWAP=0 ;; 2) SWAP=512 ;; 3) SWAP=1024 ;; 4) SWAP=2048 ;; 5) ask_number SWAP "Swap in MB" 0 1048576 ;; esac
}

pick_vlan() {
    local n
    choose n "VLAN" "$([[ -n "$NET_VLAN" ]] && echo 2 || echo 1)" "No VLAN" "VLAN tag (type it)"
    if (( n == 1 )); then
        NET_VLAN=""
    else
        while true; do prompt NET_VLAN "VLAN tag 1-4094" "$NET_VLAN"; if validate_vlan "$NET_VLAN"; then break; fi; done
    fi
}

pick_ip6() {
    local n
    case "$NET_IP6" in "") n=1 ;; dhcp) n=2 ;; auto) n=3 ;; *) n=4 ;; esac
    choose n "IPv6" "$n" "None" "DHCPv6" "SLAAC (auto)" "Static (type it)"
    case "$n" in
        1) NET_IP6="" ;; 2) NET_IP6=dhcp ;; 3) NET_IP6=auto ;;
        4) while true; do prompt NET_IP6 "IPv6 address/prefix"; if validate_net_ip6 "$NET_IP6"; then break; fi; done ;;
    esac
}

pick_dns() {
    local n
    choose n "DNS" "$([[ -n "$NET_DNS" ]] && echo 2 || echo 1)" "Same as the host" "Custom servers (type them)"
    if (( n == 1 )); then
        NET_DNS=""
    else
        while true; do prompt NET_DNS "DNS servers separated by spaces" "$NET_DNS"; if validate_dns_list "$NET_DNS"; then break; fi; done
    fi
}

pick_tags() {
    local n
    local -a labels=()
    labels=("No tags")
    if [[ -n "$TAGS" ]]; then labels+=("Saved: $TAGS"); fi
    labels+=("Type tags")
    choose n "Proxmox tags" "$([[ -n "$TAGS" ]] && echo 2 || echo 1)" "${labels[@]}"
    if (( n == 1 )); then
        TAGS=""
    elif (( n == ${#labels[@]} )); then
        while true; do prompt TAGS "Tags separated by ;"; if validate_tags "$TAGS"; then break; fi; done
    fi
}

pick_extra_users() {
    local n
    local -a labels=()
    labels=("None")
    if [[ -n "$EXTRA_USERS" ]]; then labels+=("Saved: $EXTRA_USERS"); fi
    labels+=("Type users (comma separated)")
    choose n "Extra sudo users" "$([[ -n "$EXTRA_USERS" ]] && echo 2 || echo 1)" "${labels[@]}"
    if (( n == 1 )); then
        EXTRA_USERS=""
    elif (( n == ${#labels[@]} )); then
        while true; do prompt EXTRA_USERS "Users, e.g. anna,petr"; if validate_user_list "$EXTRA_USERS"; then break; fi; done
        EXTRA_USERS="${EXTRA_USERS//[[:space:]]/}"
    fi
}

pick_folders() {
    local sel i spec
    local -a labels=() known=()

    # Folders from the host: every mount ever used is offered again
    IFS=',' read -ra known <<< "$KNOWN_MOUNTS"
    labels=()
    local defaults=""
    for i in "${!known[@]}"; do
        labels+=("${known[i]%%:*}  →  ${known[i]#*:}")
        if [[ ",$MOUNTS," == *",${known[i]},"* ]]; then defaults+=" $((i + 1))"; fi
    done
    labels+=("Add a new folder (type it)")
    HINT="Host folders shown inside the container. Every folder used before is offered again." choose_multi sel "Folders from the host (bind mounts)" "${defaults# }" "${labels[@]}"
    MOUNTS=""
    for i in "${!known[@]}"; do
        if has_choice "$sel" $((i + 1)) && [[ -n "${known[i]}" ]]; then list_add MOUNTS "${known[i]}"; fi
    done
    if has_choice "$sel" "${#labels[@]}"; then
        while true; do
            prompt spec "Host folder:container folder, e.g. /mnt/data:/data"
            if validate_mount_spec "$spec"; then break; fi
        done
        list_add MOUNTS "$spec"
        list_add KNOWN_MOUNTS "$spec"
    fi
}

# Rarely changed settings: a second overview, Enter goes back
pick_advanced() {
    local n
    while true; do
        echo ""
        header "Advanced"
        row 1 "Type" "$([[ "$UNPRIVILEGED" == 1 ]] && echo unprivileged || echo "${RED}PRIVILEGED${RESET}")"
        row 2 "Options" "$(options_text)"
        row 3 "Swap" "$SWAP MB"
        row 4 "VLAN" "${NET_VLAN:-none}"
        row 5 "IPv6" "${NET_IP6:-none}"
        row 6 "DNS" "${NET_DNS:-same as the host}"
        row 7 "Tags" "${TAGS:-none}"
        row 8 "Extra users" "${EXTRA_USERS:-none}"
        row 9 "Folders" "$(if [[ -n "$MOUNTS" ]]; then echo "${MOUNTS//,/  }"; else echo none; fi)"
        ask_line n "Enter = back, 1-9 = change"
        case "$n" in
            "") return 0 ;;
            1) pick_type ;;
            2) pick_options ;;
            3) pick_swap ;;
            4) pick_vlan ;;
            5) pick_ip6 ;;
            6) pick_dns ;;
            7) pick_tags ;;
            8) pick_extra_users ;;
            9) pick_folders ;;
            *) err "Type a number 1-9, or just Enter to go back." ;;
        esac
    done
}

# Drop saved values that do not fit this host any more (quietly)
sanitize_saved() {
    local m keep=""
    local -a mounts=()
    if [[ -n "$SSH_KEY_FILE" ]] && ! validate_ssh_key_file "$SSH_KEY_FILE" 2>/dev/null; then
        warn "Saved SSH key $SSH_KEY_FILE is not usable — no key."
        SSH_KEY_FILE=""
    fi
    if [[ -z "$SSH_KEY_FILE" ]]; then HARDEN_SSH=0; fi
    if [[ -n "$TEMPLATE" ]] && ! resolve_template "$TEMPLATE" >/dev/null; then
        warn "Saved template $(template_name "$TEMPLATE") is gone — the newest local Debian is used."
        TEMPLATE=""
    fi
    if [[ "$TUN" == 1 && ! -c /dev/net/tun ]]; then TUN=0; fi
    if [[ "$GPU" == 1 && ! -c /dev/dri/renderD128 ]]; then GPU=0; fi
    if [[ "$NVIDIA_ENABLED" == 1 ]] && ! nvidia_host_loaded; then
        warn "No NVIDIA driver on this host — GPU skipped."
        NVIDIA_ENABLED=0
    fi
    if [[ "$NVIDIA_ENABLED" == 1 ]] && ! validate_nvidia_gpus "$NVIDIA_GPUS" 2>/dev/null; then NVIDIA_GPUS=all; fi
    apply_ai_mount "$([[ "$NVIDIA_ENABLED" == 1 && "$NVIDIA_AI" == 1 ]] && echo 1 || echo 0)"
    IFS=',' read -ra mounts <<< "$MOUNTS"
    for m in "${mounts[@]}"; do
        if [[ -n "$m" ]] && validate_mount_spec "$m" 2>/dev/null; then keep="${keep:+$keep,}$m"; fi
    done
    MOUNTS="$keep"
    keep=""
    for m in ${APPS//,/ }; do
        if validate_app "$m" 2>/dev/null; then list_add keep "$m"; fi
    done
    APPS="$keep"
    if (( CORES > $(host_cpus) )); then CORES="$(host_cpus)"; fi
    if (( MEMORY > $(host_mem_mb) )); then MEMORY="$(host_mem_mb)"; fi
    validate_storage "$ROOTFS_STORAGE" 2>/dev/null || ROOTFS_STORAGE="$(list_storages rootdir | head -1 | cut -f1)"
    validate_bridge "$BRIDGE" 2>/dev/null || BRIDGE="$(list_bridges | head -1)"
    [[ -n "$ROOTFS_STORAGE" && -n "$BRIDGE" ]]
}

row() { printf '  %s%d)%s %-12s %s\n' "$YELLOW" "$1" "$RESET" "$2" "$3"; }

# ask_line VAR "Question" — one typed line without spaces, may be empty
ask_line() {
    local _lxc_ans=""
    read -r -p "${MAGENTA}$2: ${RESET}" _lxc_ans || [[ -n "$_lxc_ans" ]] || no_input
    printf -v "$1" '%s' "${_lxc_ans//[[:space:]]/}"
}

options_text() {
    local -a e=()
    local joined
    if [[ "$ONBOOT" == 1 ]]; then e+=("autostart"); fi
    if [[ "$UNATTENDED" == 1 ]]; then e+=("auto-updates"); fi
    if [[ "$TUN" == 1 ]]; then e+=("TUN"); fi
    if [[ "$GPU" == 1 ]]; then e+=("iGPU"); fi
    if [[ "$HARDEN_SSH" == 1 ]]; then e+=("SSH key only"); fi
    if [[ "$EXPIRE_PASSWORD" == 1 ]]; then e+=("password change at 1st login"); fi
    if [[ "$FIREWALL" == 1 ]]; then e+=("firewall"); fi
    if (( ${#e[@]} == 0 )); then echo none; return; fi
    joined="$(IFS=,; echo "${e[*]}")"
    echo "${joined//,/, }"
}

# Type, options, swap and tags in one line — only what differs from "nothing"
advanced_text() {
    local s o
    if [[ "$UNPRIVILEGED" == 1 ]]; then s="unprivileged"; else s="${RED}PRIVILEGED${RESET}"; fi
    o="$(options_text)"
    if [[ "$o" != none ]]; then s+=", $o"; fi
    if [[ "$SWAP" != 0 ]]; then s+=", swap $SWAP MB"; fi
    if [[ -n "$TAGS" ]]; then s+=", tags $TAGS"; fi
    echo "$s"
}

template_text() {
    local t="$TEMPLATE"
    if [[ -z "$t" ]]; then t="$(resolve_template debian- || true)"; fi
    if [[ -n "$t" ]]; then template_name "$t"; else echo "none downloaded yet — choose 2"; fi
}

software_text() {
    local s="none"
    if [[ "$OPT_DOCKER" == 1 ]]; then s="Docker"; fi
    if [[ "$OPT_PORTAINER" == 1 ]]; then s="Docker + Portainer"; fi
    if [[ "$NVIDIA_ENABLED" == 1 ]]; then
        if [[ "$s" == none ]]; then s=""; else s+=" + "; fi
        s+="NVIDIA (driver $([[ "$NVIDIA_DRIVER" == auto ]] && nvidia_host_driver || echo "$NVIDIA_DRIVER"), CUDA $NVIDIA_CUDA)"
    fi
    local app
    for app in ${APPS//,/ }; do
        if [[ "$s" == none ]]; then s=""; else s+=" + "; fi
        s+="$(app_label "$app")"
    done
    echo "$s"
}

print_overview() {
    echo ""
    separator
    header "Container $CTID ($CT_HOSTNAME)"
    row 1 "ID / name" "$CTID, $CT_HOSTNAME"
    row 2 "System" "$(template_text)"
    row 3 "Size" "$CORES CPU, $MEMORY MB RAM, $ROOTFS_SIZE GB disk on $ROOTFS_STORAGE"
    row 4 "Network" "$BRIDGE, $([[ "$NET_IP" == dhcp ]] && echo DHCP || echo "$NET_IP via $NET_GW")${NET_VLAN:+, VLAN $NET_VLAN}${NET_IP6:+, IPv6 $NET_IP6}${NET_DNS:+, DNS $NET_DNS}"
    row 5 "Users" "root${CT_USER:+, $CT_USER}${EXTRA_USERS:+, $EXTRA_USERS}"
    row 6 "Password" "$([[ "$PASSWORD" == "$DEFAULT_PASSWORD" ]] && echo "$DEFAULT_PASSWORD (test password)" || echo custom)"
    row 7 "SSH key" "${SSH_KEY_FILE:-none}"
    row 8 "Software" "$(software_text)"
    row 9 "Advanced" "$(advanced_text)"
    if [[ -n "$MOUNTS" ]]; then printf '     %-12s %s\n' "Folders" "${MOUNTS//,/  }"; fi
    if [[ "$NVIDIA_ENABLED" == 1 && -n "$AI_CORE" ]]; then printf '     %-12s %s\n' "AI folder" "$AI_CORE"; fi
    separator
}

# Offer a bigger disk when the chosen software would not fit
check_disk_size() {
    local need n cuda=0 dev=0 uv=0
    if [[ "$NVIDIA_ENABLED" == 1 ]]; then
        if [[ "$NVIDIA_CUDA" != none ]]; then cuda=1; fi
        dev="$NVIDIA_DEV_PACKAGES"
        uv="$NVIDIA_UV"
    fi
    need="$(recommended_disk_gb "$OPT_DOCKER" "$OPT_PORTAINER" "$NVIDIA_ENABLED" "$cuda" "$dev" "$uv")"
    if (( ROOTFS_SIZE >= need )); then return 0; fi
    echo ""
    warn "The disk ($ROOTFS_SIZE GB) is too small for the chosen software — about $need GB is needed."
    HINT="NVIDIA driver ~4 GB, CUDA ~10 GB while installing, Docker ~2 GB. A disk can be enlarged later, never shrunk." \
        choose n "Disk size" 1 "Use $need GB (recommended)" "Keep $ROOTFS_SIZE GB (the installation may fail)" "Type a size"
    case "$n" in
        1) ROOTFS_SIZE="$need" ;;
        3) ask_number ROOTFS_SIZE "Disk in GB" 1 65536 ;;
    esac
}

# ===============================================================================
# Flows
# ===============================================================================

create_flow() {
    local n m
    local -a args=() mounts=()

    CTID="" CT_HOSTNAME=""
    CTID="$(next_free_ctid || true)"
    CT_HOSTNAME="lxc-$CTID"
    PASSWORD="$DEFAULT_PASSWORD"
    NET_IP=dhcp NET_GW="" NET_IP6="" NET_VLAN="" NET_DNS=""
    sanitize_saved || { err "No storage for container disks or no network bridge on this host."; return 1; }
    # First run: offer the first SSH key found
    if [[ "$HAVE_SAVED" == 0 && -z "$SSH_KEY_FILE" ]]; then SSH_KEY_FILE="$(find_ssh_keys | head -1)"; fi

    while true; do
        print_overview
        ask_line n "Enter = create, 1-9 = change, q = cancel"
        case "$n" in
            "") validate_ctid_free "$CTID" || continue
                if [[ -z "$TEMPLATE" ]] && ! resolve_template debian- >/dev/null; then
                    pick_template || true
                    continue
                fi
                check_disk_size
                break ;;
            q|Q) warn "Cancelled, nothing was created."; return 0 ;;
            1) local old="$CTID"
               pick_ctid
               if [[ "$CT_HOSTNAME" == "lxc-$old" ]]; then CT_HOSTNAME="lxc-$CTID"; fi
               pick_hostname ;;
            2) pick_template || true ;;
            3) pick_storage; pick_resources ;;
            4) pick_bridge; pick_network ;;
            5) pick_users ;;
            6) pick_password ;;
            7) pick_ssh_key ;;
            8) pick_software ;;
            9) pick_advanced ;;
            *) err "Type a number 1-9, q, or just Enter to create." ;;
        esac
    done

    save_defaults
    HAVE_SAVED=1

    args=(
        --storage "$ROOTFS_STORAGE" --size "$ROOTFS_SIZE" --cores "$CORES" --memory "$MEMORY" --swap "$SWAP"
        --bridge "$BRIDGE" --ip "$NET_IP" --user "${CT_USER:-none}" --ssh-key "${SSH_KEY_FILE:-none}"
    )
    if [[ "$UNPRIVILEGED" == 0 ]]; then args+=(--privileged); fi
    if [[ -n "$NET_GW" ]]; then args+=(--gw "$NET_GW"); fi
    if [[ -n "$NET_IP6" ]]; then args+=(--ip6 "$NET_IP6"); fi
    if [[ -n "$NET_VLAN" ]]; then args+=(--vlan "$NET_VLAN"); fi
    if [[ -n "$NET_DNS" ]]; then args+=(--dns "$NET_DNS"); fi
    if [[ "$FIREWALL" == 1 ]]; then args+=(--firewall); fi
    if [[ -n "$EXTRA_USERS" ]]; then args+=(--extra-users "$EXTRA_USERS"); fi
    if [[ "$HARDEN_SSH" == 1 ]]; then args+=(--harden-ssh); fi
    if [[ "$EXPIRE_PASSWORD" == 1 ]]; then args+=(--expire-password); fi
    if [[ -n "$TAGS" ]]; then args+=(--tags "$TAGS"); fi
    if [[ "$ONBOOT" == 1 ]]; then args+=(--onboot); fi
    if [[ "$TUN" == 1 ]]; then args+=(--tun); fi
    if [[ "$GPU" == 1 ]]; then args+=(--gpu); fi
    if [[ "$UNATTENDED" == 1 ]]; then args+=(--unattended-upgrades); fi
    if [[ -n "$MOUNTS" ]]; then
        IFS=',' read -ra mounts <<< "$MOUNTS"
        for m in "${mounts[@]}"; do args+=(--mp "$m"); done
    fi
    if [[ "$OPT_PORTAINER" == 1 ]]; then args+=(--portainer); elif [[ "$OPT_DOCKER" == 1 ]]; then args+=(--docker); fi
    if [[ "$NVIDIA_ENABLED" == 1 ]]; then
        # Saved just above; Docker GPU is automatic when Docker is installed
        args+=(--nvidia --nvidia-no-save --nvidia-driver "$NVIDIA_DRIVER" --nvidia-gpus "$NVIDIA_GPUS"
               --cuda "$NVIDIA_CUDA" --ai-core "${AI_CORE:-none}")
        if [[ "$NVIDIA_UV" == 1 ]]; then args+=(--uv); else args+=(--no-uv); fi
        if [[ "$NVIDIA_DEV_PACKAGES" == 1 ]]; then args+=(--dev-packages); else args+=(--no-dev-packages); fi
    fi
    for m in ${APPS//,/ }; do args+=(--app "$m"); done
    if [[ "$DRY_RUN" == 1 ]]; then args+=(--dry-run); fi

    echo ""
    # The password goes through the environment, never through the command line
    LXC_PASS="$PASSWORD" bash "$SCRIPT_DIR/lxc_create_base.sh" "${args[@]}" "$CTID" "$CT_HOSTNAME" "${TEMPLATE:-debian-}"
}

# pick_containers VAR multi(0|1) "Title" — numbered list of existing containers
pick_containers() {
    local __var="$1" __multi="$2" __title="$3" __sel __i __id __st __name
    local -a __ids=() __labels=()
    while IFS=$'\t' read -r __id __st __name; do
        __ids+=("$__id")
        __labels+=("$(printf '%-8s %-9s %s' "$__id" "$__st" "$__name")")
    done < <(ct_list)
    if (( ${#__ids[@]} == 0 )); then err "There are no containers on this node."; return 1; fi
    if [[ "$__multi" == 1 ]]; then
        choose_multi __sel "$__title" "" "${__labels[@]}"
        local __out=""
        for __i in $__sel; do __out+="${__out:+ }${__ids[__i - 1]}"; done
        printf -v "$__var" '%s' "$__out"
    else
        choose __sel "$__title" 1 "${__labels[@]}"
        printf -v "$__var" '%s' "${__ids[__sel - 1]}"
    fi
}

addons_flow() {
    local sel has_docker=0 has_portainer=0 mp rc=0 n
    local -a keys=() labels=() pargs=() apps=()
    local app i
    pick_containers CTID 0 "Container" || return 0
    if ct_has_tag "$CTID" docker; then has_docker=1; fi
    if ct_has_tag "$CTID" portainer; then has_portainer=1; fi

    keys=(docker portainer)
    labels=("Docker$([[ "$has_docker" == 1 ]] && echo '  (installed — check/repair)')"
            "Portainer$([[ "$has_portainer" == 1 ]] && echo '  (installed — update)' || echo ' (adds Docker)')")
    if nvidia_host_loaded; then
        keys+=(nvidia)
        labels+=("NVIDIA GPU$(ct_has_tag "$CTID" nvidia && echo '  (installed — update driver/CUDA)')")
    fi
    for app in $(list_apps); do
        keys+=("app:$app")
        labels+=("$(app_label "$app")")
    done
    choose_multi sel "What to add to container $CTID ($(ct_hostname "$CTID"))? (Enter = nothing, go back)" "" "${labels[@]}"
    [[ -n "$sel" ]] || return 0

    local nvidia=0
    for i in $sel; do
        case "${keys[i - 1]}" in
            nvidia) nvidia=1 ;;
            app:*) apps+=("${keys[i - 1]#app:}") ;;
        esac
    done

    if (( nvidia )); then
        NVIDIA_ENABLED=1
        pick_nvidia
        save_defaults
    fi
    if [[ "$DRY_RUN" == 1 ]]; then info "[dry-run] Would install: $sel into $CTID"; return 0; fi

    # The AI folder must be mounted in the container
    if (( nvidia )) && [[ -n "$AI_CORE" && -d "$AI_CORE" ]] && ! grep -qE "^mp[0-9]+: .*mp=$AI_CORE(,|$)" <<< "$(pct config "$CTID")"; then
        mp="$(ct_next_index "$CTID" mp)"
        pct set "$CTID" "--mp$mp" "$AI_CORE,mp=$AI_CORE" || return 1
        ok "Host $AI_CORE mounted at $AI_CORE (active after the next restart)"
    fi

    if has_choice "$sel" 1 || has_choice "$sel" 2; then
        bash "$SCRIPT_DIR/lxc_install_docker.sh" --yes "$CTID" || rc=$?
    fi
    if [[ "$rc" == 0 ]] && has_choice "$sel" 2; then
        if [[ "$has_portainer" == 1 ]]; then pargs=(--update); fi
        bash "$SCRIPT_DIR/lxc_install_portainer.sh" --yes "${pargs[@]}" "$CTID" || rc=$?
    fi
    if [[ "$rc" == 0 ]] && (( nvidia )); then
        bash "$SCRIPT_DIR/lxc_install_nvidia.sh" --yes --no-save "$CTID" || rc=$?
        if [[ "$rc" == 0 && -n "$AI_CORE" ]] && ! ct_exec "$CTID" mountpoint -q "$AI_CORE"; then
            choose n "$AI_CORE is not mounted yet in the container" 1 "Restart the container now" "Later"
            if (( n == 1 )); then pct reboot "$CTID" || return 1; fi
        fi
    fi
    if [[ "$rc" == 0 ]] && (( ${#apps[@]} )); then
        bash "$SCRIPT_DIR/lxc_install_app.sh" "$CTID" "${apps[@]}" || rc=$?
    fi
    return "$rc"
}

update_flow() {
    local n ids
    local -a args=()
    choose n "Update containers" 1 "All containers" "Choose containers" "Only show what would be done (dry run)"
    case "$n" in
        2) pick_containers ids 1 "Containers to update" || return 0
           [[ -n "$ids" ]] || { warn "Nothing chosen."; return 0; }
           args+=(--only "${ids// /,}") ;;
        3) args+=(--dry-run) ;;
    esac
    if [[ "$DRY_RUN" == 1 ]]; then args+=(--dry-run); fi
    bash "$SCRIPT_DIR/all-lxc-update.sh" "${args[@]}"
}

destroy_flow() {
    local ids
    local -a list=()
    HINT="Running containers are stopped first. Bind-mounted host folders are not touched." \
        pick_containers ids 1 "Containers to delete (several at once: 1 3 5 or 2-10)" || return 0
    [[ -n "$ids" ]] || { warn "Nothing chosen."; return 0; }
    read -ra list <<< "$ids"
    if [[ "$DRY_RUN" == 1 ]]; then info "[dry-run] Would delete: $ids"; return 0; fi
    bash "$SCRIPT_DIR/lxc_destroy.sh" "${list[@]}"
}

settings_flow() {
    local n
    echo ""
    header "Saved settings ($CONFIG_FILE)"
    if [[ -f "$CONFIG_FILE" ]]; then
        grep -E '^[A-Z_]+=.' "$CONFIG_FILE" | grep -v '^SAVED_' | sed 's/^/  /' || true
    else
        echo "  nothing saved yet"
    fi
    HINT="Everything you chose last time (never the password). Forgetting starts from scratch." \
        choose n "Saved settings" 1 "Back" "Forget all saved settings"
    if (( n == 2 )); then
        choose n "Really forget all saved settings?" 2 "Yes" "No"
        if (( n == 1 )); then
            rm -f "$CONFIG_FILE"
            ok "Saved settings removed — they apply from the next start of the menu."
        fi
    fi
}

# ===============================================================================
# Main menu
# ===============================================================================

require_root
require_pve
check_pve_version
setup_logging lxc-menu

header "Proxmox LXC Menu v$LXC_SCRIPTS_VERSION"
if [[ -n "$PROFILE" ]]; then info "Profile: $PROFILE"; fi
if [[ "$DRY_RUN" == 1 ]]; then warn "DRY RUN — nothing will be changed"; fi
if nvidia_host_loaded; then info "NVIDIA host driver $(nvidia_host_driver) detected."; fi

CHOICE=1
while true; do
    choose CHOICE "What do you want to do?" 1 \
        "New container" \
        "Add Docker / Portainer / NVIDIA GPU / apps to a container" \
        "Update containers" \
        "Delete containers" \
        "Saved settings" \
        "Quit"
    case "$CHOICE" in
        1) create_flow || err "Creating the container failed (see above)." ;;
        2) addons_flow || err "Installation failed (see above)." ;;
        3) update_flow || err "Some updates failed (see above)." ;;
        4) destroy_flow || err "Deleting failed (see above)." ;;
        5) settings_flow ;;
        6) break ;;
    esac
done
if [[ -n "${LXC_LOG_FILE:-}" ]]; then info "Log: $LXC_LOG_FILE"; fi
