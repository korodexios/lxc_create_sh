#!/usr/bin/env bash
# ===============================================================================
# LXC Base Creation Script
# Creates a Debian/Ubuntu LXC: updates, locale, host timezone, optional users,
# SSH key, network options and device passthrough. Optionally chains the Docker
# and Portainer modules. Everything is validated BEFORE the container is created;
# if setup fails afterwards the unfinished container is removed (or kept on request).
#
# Usage: ./lxc_create_base.sh [options] <ctid> <hostname> [template]
#        ./lxc_create_base.sh --help
# ===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

# ===============================================================================
# Defaults (environment variables LXC_* keep working, options override them)
# ===============================================================================

ROOTFS_STORAGE="${LXC_ROOTFS_STORAGE:-local-lvm}"
ROOTFS_SIZE="${LXC_ROOTFS_SIZE:-4}"
CORES="${LXC_CORES:-2}"
MEMORY="${LXC_MEMORY:-2048}"
SWAP="${LXC_SWAP:-0}"
BRIDGE="${LXC_BRIDGE:-vmbr0}"
NET_IP="${LXC_IP:-dhcp}"
NET_GW="${LXC_GW:-}"
NET_IP6="${LXC_IP6:-}"
NET_VLAN="${LXC_VLAN:-}"
NET_DNS="${LXC_DNS:-}"
FIREWALL="${LXC_FIREWALL:-0}"
UNPRIVILEGED="${LXC_UNPRIVILEGED:-1}"
CT_USER="${LXC_USER:-}"                  # empty or "none" = only root
EXTRA_USERS="${LXC_EXTRA_USERS:-}"
DEFAULT_PASSWORD="123456"                # same for every test container — change it after creation
PASSWORD="${LXC_PASS:-$DEFAULT_PASSWORD}"
EXPIRE_PASSWORD="${LXC_EXPIRE_PASSWORD:-0}" # 1 = must be changed at the first password/SSH login
SSH_KEY="${LXC_SSH_KEY-auto}"            # auto = key file next to the scripts, ""/none = no key
TEMPLATE_STORAGE="${LXC_TEMPLATE_STORAGE:-local}"
TAGS="${LXC_TAGS:-}"
ONBOOT="${LXC_ONBOOT:-0}"
TUN="${LXC_TUN:-0}"
GPU="${LXC_GPU:-0}"
MOUNTS="${LXC_MOUNTS:-}"                 # /host:/ct[,/host2:/ct2]
HARDEN_SSH="${LXC_HARDEN_SSH:-0}"
UNATTENDED="${LXC_UNATTENDED_UPGRADES:-0}"
KEEP_ON_ERROR="${LXC_KEEP_ON_ERROR:-0}"
WITH_DOCKER=0
WITH_PORTAINER=0
PORTAINER_HTTP=0
WITH_NVIDIA=0
NVIDIA_ARGS=()                           # passed through to lxc_install_nvidia.sh
APPS="${LXC_APPS:-}"                     # names from apps/, comma separated

# GPU selection for the device passthrough at creation time (shared with the NVIDIA module)
NVIDIA_GPUS=all
load_kv_file "$SCRIPT_DIR/.lxc_defaults" NVIDIA_GPUS

GPU_DEVICE=/dev/dri/renderD128

usage() {
    cat <<EOF
Usage: $0 [options] <ctid> <hostname> [template]

Arguments:
  ctid        Container ID (100-999999999, must be free cluster-wide)
  hostname    Container hostname (e.g. docker-lxc)
  template    Template volid, file name or prefix: debian-13, debian-12, ubuntu-24.04 ...
              Default: newest local Debian. Missing templates are downloaded.

Resources:
  --storage NAME        Rootfs storage                 (LXC_ROOTFS_STORAGE, default local-lvm)
  --size GB             Rootfs size in GB              (LXC_ROOTFS_SIZE, default 4)
  --cores N             CPU cores                      (LXC_CORES, default 2)
  --memory MB           RAM in MB                      (LXC_MEMORY, default 2048)
  --swap MB             Swap in MB                     (LXC_SWAP, default 0)
  --privileged          Create a privileged container  (LXC_UNPRIVILEGED=0)
  --template-storage S  Storage for template downloads (LXC_TEMPLATE_STORAGE, default local)

Network:
  --bridge NAME         Bridge                         (LXC_BRIDGE, default vmbr0)
  --ip dhcp|CIDR        IPv4, e.g. 192.168.1.50/24     (LXC_IP, default dhcp)
  --gw IP               IPv4 gateway for a static IP   (LXC_GW)
  --ip6 dhcp|auto|CIDR  IPv6 (default: none)           (LXC_IP6)
  --vlan TAG            VLAN tag 1-4094                (LXC_VLAN)
  --dns "IP IP"         DNS servers (default: host)    (LXC_DNS)
  --firewall            Enable the Proxmox firewall on eth0 (LXC_FIREWALL=1)

Users and access (default password: $DEFAULT_PASSWORD; another one only via LXC_PASS or --password-file):
  --user NAME|none      Primary sudo user (default: none = root only)   (LXC_USER)
  --extra-users a,b     Additional sudo users                           (LXC_EXTRA_USERS)
  --password-file FILE  Read the password from a file (first line)
  --ssh-key FILE|none   Public key for root and all users (default: id_ed25519.pub/id_rsa.pub
                        next to the scripts if present)                 (LXC_SSH_KEY)
  --harden-ssh          Disable SSH password logins (needs an SSH key)  (LXC_HARDEN_SSH=1)
  --expire-password     Force a password change at the first login      (LXC_EXPIRE_PASSWORD=1)

Extras:
  --tags "a;b"          Proxmox tags                    (LXC_TAGS)
  --onboot              Start at host boot              (LXC_ONBOOT=1)
  --tun                 Pass /dev/net/tun (Tailscale, WireGuard, OpenVPN)  (LXC_TUN=1)
  --gpu                 Pass $GPU_DEVICE (Jellyfin/Plex transcoding)  (LXC_GPU=1)
  --mp /host:/ct        Bind mount, repeatable          (LXC_MOUNTS="/a:/b,/c:/d")
  --unattended-upgrades Enable automatic security updates (LXC_UNATTENDED_UPGRADES=1)
  --docker              Install Docker afterwards
  --portainer           Install Docker + Portainer afterwards
  --portainer-http      Also expose Portainer HTTP port 9000
  --app NAME            Install an app from apps/, repeatable (LXC_APPS="a,b";
                        names: ./lxc_install_app.sh --list)

NVIDIA GPU (see ./lxc_install_nvidia.sh --help; unset options use the saved defaults):
  --nvidia              Pass NVIDIA GPUs through and install the matching driver
  --nvidia-driver auto|VER   --nvidia-gpus all|0,1   --cuda auto|latest|none|X.Y
  --nvidia-docker       Install Docker too; the GPU then works in Docker containers
                        (with --docker/--portainer this happens automatically)
  --ai-core PATH|none   --uv|--no-uv   --dev-packages|--no-dev-packages   --hf-token-file FILE
  --no-nvidia-docker    --nvidia-no-save (do not store these NVIDIA options as new defaults)

Behaviour:
  --dry-run             Validate and print the pct commands, change nothing (LXC_DRY_RUN=1)
  --keep-on-error       Keep a half-configured container instead of removing it (LXC_KEEP_ON_ERROR=1)
  -h, --help            Show this help

Examples:
  $0 105 my-app debian-13
  $0 --user jan --ssh-key ~/.ssh/id_ed25519.pub --portainer 106 docker-lxc
  $0 --user kleo --nvidia --ai-core /mnt/ai_core --mp /mnt/ai_core:/mnt/ai_core --uv 50016 ai-lxc
  $0 --ip 192.168.1.50/24 --gw 192.168.1.1 --vlan 20 --tun --onboot 107 tailscale
EOF
}

need_arg() { [[ $# -ge 2 && -n "$2" ]] || die "Option $1 requires a value (see --help)."; }

POSITIONAL=()
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --storage) need_arg "$@"; ROOTFS_STORAGE="$2"; shift 2 ;;
        --size) need_arg "$@"; ROOTFS_SIZE="$2"; shift 2 ;;
        --cores) need_arg "$@"; CORES="$2"; shift 2 ;;
        --memory) need_arg "$@"; MEMORY="$2"; shift 2 ;;
        --swap) need_arg "$@"; SWAP="$2"; shift 2 ;;
        --privileged) UNPRIVILEGED=0; shift ;;
        --unprivileged) UNPRIVILEGED=1; shift ;;
        --template-storage) need_arg "$@"; TEMPLATE_STORAGE="$2"; shift 2 ;;
        --bridge) need_arg "$@"; BRIDGE="$2"; shift 2 ;;
        --ip) need_arg "$@"; NET_IP="$2"; shift 2 ;;
        --gw) need_arg "$@"; NET_GW="$2"; shift 2 ;;
        --ip6) need_arg "$@"; NET_IP6="$2"; shift 2 ;;
        --vlan) need_arg "$@"; NET_VLAN="$2"; shift 2 ;;
        --dns) need_arg "$@"; NET_DNS="$2"; shift 2 ;;
        --firewall) FIREWALL=1; shift ;;
        --user) need_arg "$@"; CT_USER="$2"; shift 2 ;;
        --extra-users) need_arg "$@"; EXTRA_USERS="$2"; shift 2 ;;
        --password-file)
            need_arg "$@"
            [[ -r "$2" ]] || die "Cannot read password file $2"
            IFS= read -r PASSWORD < "$2" || true
            PASSWORD="${PASSWORD%$'\r'}"
            shift 2 ;;
        --ssh-key) need_arg "$@"; SSH_KEY="$2"; shift 2 ;;
        --harden-ssh) HARDEN_SSH=1; shift ;;
        --tags) need_arg "$@"; TAGS="$2"; shift 2 ;;
        --onboot) ONBOOT=1; shift ;;
        --tun) TUN=1; shift ;;
        --gpu) GPU=1; shift ;;
        --mp) need_arg "$@"; MOUNTS="${MOUNTS:+$MOUNTS,}$2"; shift 2 ;;
        --unattended-upgrades) UNATTENDED=1; shift ;;
        --docker) WITH_DOCKER=1; shift ;;
        --app) need_arg "$@"; APPS="${APPS:+$APPS,}$2"; shift 2 ;;
        --portainer) WITH_DOCKER=1; WITH_PORTAINER=1; shift ;;
        --portainer-http) PORTAINER_HTTP=1; shift ;;
        --expire-password) EXPIRE_PASSWORD=1; shift ;;
        --nvidia) WITH_NVIDIA=1; shift ;;
        --nvidia-driver) need_arg "$@"; WITH_NVIDIA=1; NVIDIA_ARGS+=(--driver "$2"); shift 2 ;;
        --nvidia-gpus) need_arg "$@"; WITH_NVIDIA=1; NVIDIA_GPUS="$2"; NVIDIA_ARGS+=(--gpus "$2"); shift 2 ;;
        --cuda) need_arg "$@"; WITH_NVIDIA=1; NVIDIA_ARGS+=(--cuda "$2"); shift 2 ;;
        --nvidia-docker) WITH_NVIDIA=1; WITH_DOCKER=1; NVIDIA_ARGS+=(--docker-gpu); shift ;;
        --ai-core) need_arg "$@"; WITH_NVIDIA=1; NVIDIA_ARGS+=(--ai-core "$2"); shift 2 ;;
        --uv) WITH_NVIDIA=1; NVIDIA_ARGS+=(--uv); shift ;;
        --no-uv) NVIDIA_ARGS+=(--no-uv); shift ;;
        --no-nvidia-docker) NVIDIA_ARGS+=(--no-docker-gpu); shift ;;
        --dev-packages) NVIDIA_ARGS+=(--dev-packages); shift ;;
        --nvidia-no-save) NVIDIA_ARGS+=(--no-save); shift ;;
        --no-dev-packages) NVIDIA_ARGS+=(--no-dev-packages); shift ;;
        --hf-token-file) need_arg "$@"; NVIDIA_ARGS+=(--hf-token-file "$2"); shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --keep-on-error) KEEP_ON_ERROR=1; shift ;;
        --) shift; POSITIONAL+=("$@"); break ;;
        -*) die "Unknown option: $1 (see --help)" ;;
        *) POSITIONAL+=("$1"); shift ;;
    esac
done

if (( ${#POSITIONAL[@]} < 2 || ${#POSITIONAL[@]} > 3 )); then
    usage
    exit 1
fi
CTID="${POSITIONAL[0]}"
CT_HOSTNAME="${POSITIONAL[1]}"
TEMPLATE_SPEC="${POSITIONAL[2]:-debian-}"

if [[ "$CT_USER" == none ]]; then CT_USER=""; fi
if [[ "$SSH_KEY" == none ]]; then SSH_KEY=""; fi
TAGS="${TAGS//,/;}"
NET_DNS="${NET_DNS//,/ }"

# ===============================================================================
# Validation — nothing is created until all of this passes
# ===============================================================================

TEMPLATE_VOLID=""
OSTYPE=""
SSH_KEY_FILE=""
EXTRA_LIST=()
MOUNT_LIST=()
APP_LIST=()

validate_all() {
    local errors=0 m u

    header "Validating parameters"
    validate_ctid_free "$CTID" || errors=$((errors + 1))
    validate_hostname "$CT_HOSTNAME" || errors=$((errors + 1))
    validate_uint_range "Rootfs size (GB)" "$ROOTFS_SIZE" 1 65536 || errors=$((errors + 1))
    validate_uint_range "CPU cores" "$CORES" 1 "$(host_cpus)" || errors=$((errors + 1))
    validate_uint_range "Memory (MB)" "$MEMORY" 64 "$(host_mem_mb)" || errors=$((errors + 1))
    validate_uint_range "Swap (MB)" "$SWAP" 0 1048576 || errors=$((errors + 1))
    validate_storage "$ROOTFS_STORAGE" || errors=$((errors + 1))
    validate_bridge "$BRIDGE" || errors=$((errors + 1))
    validate_net_ip "$NET_IP" || errors=$((errors + 1))
    if [[ -n "$NET_GW" ]]; then validate_gateway "$NET_GW" || errors=$((errors + 1)); fi
    if [[ "$NET_IP" != dhcp && -z "$NET_GW" ]]; then
        warn "Static IP without --gw: the container will have no default route."
    fi
    validate_net_ip6 "$NET_IP6" || errors=$((errors + 1))
    validate_vlan "$NET_VLAN" || errors=$((errors + 1))
    if [[ -n "$NET_DNS" ]]; then validate_dns_list "$NET_DNS" || errors=$((errors + 1)); fi
    validate_tags "$TAGS" || errors=$((errors + 1))
    if [[ "$UNPRIVILEGED" != 0 && "$UNPRIVILEGED" != 1 ]]; then
        err "LXC_UNPRIVILEGED must be 0 or 1."; errors=$((errors + 1))
    fi

    # Users
    if [[ -n "$CT_USER" ]]; then validate_username "$CT_USER" || errors=$((errors + 1)); fi
    validate_user_list "$EXTRA_USERS" || errors=$((errors + 1))
    IFS=',' read -ra EXTRA_LIST <<< "${EXTRA_USERS//[[:space:]]/}"
    for u in "${EXTRA_LIST[@]}"; do
        if [[ -n "$u" && "$u" == "$CT_USER" ]]; then
            err "User '$u' is listed both as primary and extra user."; errors=$((errors + 1))
        fi
    done

    # Password
    if [[ -z "$PASSWORD" || "$PASSWORD" == *$'\n'* ]]; then
        err "Password must not be empty or contain a newline."; errors=$((errors + 1))
    fi

    # Apps
    read -ra APP_LIST <<< "${APPS//,/ }"
    for u in "${APP_LIST[@]}"; do validate_app "$u" || errors=$((errors + 1)); done

    # NVIDIA
    if [[ "$WITH_NVIDIA" == 1 ]]; then
        if ! nvidia_host_loaded; then
            err "--nvidia: the NVIDIA driver is not loaded on the host (nvidia-smi must work on Proxmox)."; errors=$((errors + 1))
        else
            validate_nvidia_gpus "$NVIDIA_GPUS" || errors=$((errors + 1))
            nvidia_ensure_uvm || true
        fi
    fi

    # SSH key
    if [[ "$SSH_KEY" == auto ]]; then
        for f in "$SCRIPT_DIR/id_ed25519.pub" "$SCRIPT_DIR/id_rsa.pub"; do
            if [[ -s "$f" ]] && validate_ssh_key_file "$f" 2>/dev/null; then SSH_KEY_FILE="$f"; break; fi
        done
    elif [[ -n "$SSH_KEY" ]]; then
        if validate_ssh_key_file "$SSH_KEY"; then SSH_KEY_FILE="$SSH_KEY"; else errors=$((errors + 1)); fi
    fi
    if [[ "$HARDEN_SSH" == 1 && -z "$SSH_KEY_FILE" ]]; then
        err "--harden-ssh needs an SSH key, otherwise SSH logins would be impossible."; errors=$((errors + 1))
    fi

    # Disk size for the chosen software (the NVIDIA module grows it if needed)
    local need cuda=1
    if [[ " ${NVIDIA_ARGS[*]} " == *" --cuda none "* ]]; then cuda=0; fi
    need="$(recommended_disk_gb "$WITH_DOCKER" "$WITH_PORTAINER" "$WITH_NVIDIA" "$((WITH_NVIDIA * cuda))" "$WITH_NVIDIA" 0)"
    if (( 10#${ROOTFS_SIZE:-0} < need )); then
        warn "Disk $ROOTFS_SIZE GB is small for the chosen software (about $need GB recommended)."
    fi

    # Devices and mounts
    if [[ "$TUN" == 1 && ! -c /dev/net/tun ]]; then
        err "/dev/net/tun does not exist on the host."; errors=$((errors + 1))
    fi
    if [[ "$GPU" == 1 && ! -c "$GPU_DEVICE" ]]; then
        err "$GPU_DEVICE does not exist on the host (no GPU/iGPU driver loaded?)."; errors=$((errors + 1))
    fi
    IFS=',' read -ra MOUNT_LIST <<< "$MOUNTS"
    for m in "${MOUNT_LIST[@]}"; do
        if [[ -n "$m" ]]; then validate_mount_spec "$m" || errors=$((errors + 1)); fi
    done
    if [[ "$UNPRIVILEGED" == 1 && ${#MOUNT_LIST[@]} -gt 0 ]]; then
        warn "Bind mounts in an unprivileged container: files owned by host UID X appear as nobody;"
        warn "make them writable for host UID 100000+X (e.g. chown 101000:101000 for container UID 1000)."
    fi

    # Template (download if missing)
    if TEMPLATE_VOLID="$(resolve_template "$TEMPLATE_SPEC")"; then
        :
    elif [[ "$DRY_RUN" == 1 ]]; then
        warn "Template '$TEMPLATE_SPEC' is not local — it would be downloaded."
        TEMPLATE_VOLID="$TEMPLATE_STORAGE:vztmpl/$TEMPLATE_SPEC"
    elif (( errors == 0 )); then
        TEMPLATE_VOLID="$(download_template "$TEMPLATE_SPEC" "$TEMPLATE_STORAGE")" || errors=$((errors + 1))
    fi
    OSTYPE="$(template_ostype "$TEMPLATE_VOLID")"
    if [[ -n "$TEMPLATE_VOLID" && -z "$OSTYPE" ]]; then
        err "Template '$(template_name "$TEMPLATE_VOLID")' is not Debian/Ubuntu — only those are supported."
        errors=$((errors + 1))
    fi

    if (( errors > 0 )); then
        die "Validation failed ($errors problem(s)). Nothing was created."
    fi
    ok "All parameters valid"
}

# ===============================================================================
# Creation
# ===============================================================================

CREATED=0
SETUP_DONE=0
KEY_TMP=""

cleanup() {
    local rc=$?
    if [[ -n "$KEY_TMP" ]]; then rm -f "$KEY_TMP"; fi
    if (( rc != 0 )) && [[ "$CREATED" == 1 && "$SETUP_DONE" == 0 && "$DRY_RUN" != 1 ]]; then
        err "Setup of container $CTID failed."
        if [[ "$KEEP_ON_ERROR" == 1 ]]; then
            warn "Keeping container $CTID for inspection. Remove it with: pct destroy $CTID"
        elif ! is_interactive || ask_yes_no "Remove the unfinished container $CTID?" y; then
            info "Removing container $CTID..."
            pct stop "$CTID" >/dev/null 2>&1 || true
            if pct destroy "$CTID" --purge 1 >/dev/null 2>&1; then
                ok "Container $CTID removed."
            else
                err "Could not remove $CTID — remove it manually: pct destroy $CTID"
            fi
        else
            warn "Container $CTID kept. Remove it later with: pct destroy $CTID"
        fi
    fi
    exit "$rc"
}
trap cleanup EXIT

build_pct_args() {
    local net features notes i=0 m

    net="name=eth0,bridge=$BRIDGE,firewall=$FIREWALL,ip=$NET_IP,type=veth"
    if [[ -n "$NET_GW" ]]; then net+=",gw=$NET_GW"; fi
    if [[ -n "$NET_IP6" ]]; then net+=",ip6=$NET_IP6"; fi
    if [[ -n "$NET_VLAN" ]]; then net+=",tag=$NET_VLAN"; fi

    features="nesting=1"
    if [[ "$UNPRIVILEGED" == 1 ]]; then features+=",keyctl=1"; fi

    notes="primary_user=${CT_USER:-root}
Created by lxc_create_sh v$LXC_SCRIPTS_VERSION on $(date '+%F %T')
Template: $(template_name "$TEMPLATE_VOLID")"

    PCT_ARGS=(
        "$CTID" "$TEMPLATE_VOLID"
        --hostname "$CT_HOSTNAME"
        --ostype "$OSTYPE"
        --arch "$(host_arch)"
        --rootfs "volume=$ROOTFS_STORAGE:$ROOTFS_SIZE,mountoptions=noatime,acl=1"
        --unprivileged "$UNPRIVILEGED"
        --cores "$CORES"
        --memory "$MEMORY"
        --swap "$SWAP"
        --net0 "$net"
        --features "$features"
        --timezone host
        --onboot "$ONBOOT"
        --description "$notes"
    )
    if [[ -n "$TAGS" ]]; then PCT_ARGS+=(--tags "$TAGS"); fi
    if [[ -n "$NET_DNS" ]]; then PCT_ARGS+=(--nameserver "$NET_DNS"); fi
    if [[ -n "$SSH_KEY_FILE" ]]; then
        KEY_TMP="$(mktemp)"
        tr -d '\r' < "$SSH_KEY_FILE" > "$KEY_TMP"
        PCT_ARGS+=(--ssh-public-keys "$KEY_TMP")
    fi
    for m in "${MOUNT_LIST[@]}"; do
        if [[ -n "$m" ]]; then
            PCT_ARGS+=("--mp$i" "${m%%:*},mp=${m#*:}")
            i=$((i + 1))
        fi
    done
    i=0
    if [[ "$TUN" == 1 ]]; then PCT_ARGS+=("--dev$i" "path=/dev/net/tun"); i=$((i + 1)); fi
    if [[ "$GPU" == 1 ]]; then PCT_ARGS+=("--dev$i" "path=$GPU_DEVICE,mode=0666"); i=$((i + 1)); fi
    if [[ "$WITH_NVIDIA" == 1 ]] && nvidia_host_loaded; then
        local d
        while read -r d; do
            PCT_ARGS+=("--dev$i" "path=$d")
            i=$((i + 1))
        done < <(nvidia_host_devices "$NVIDIA_GPUS")
    fi
}

print_plan() {
    separator
    header "Container plan"
    echo "CTID / hostname : $CTID / $CT_HOSTNAME"
    echo "Template        : $TEMPLATE_VOLID ($OSTYPE)"
    echo "Rootfs          : $ROOTFS_STORAGE, $ROOTFS_SIZE GB"
    echo "CPU / RAM / swap: $CORES cores / $MEMORY MB / $SWAP MB"
    echo "Network         : $BRIDGE, ip=$NET_IP${NET_GW:+ gw=$NET_GW}${NET_IP6:+ ip6=$NET_IP6}${NET_VLAN:+ vlan=$NET_VLAN}${NET_DNS:+ dns=$NET_DNS}, firewall=$FIREWALL"
    echo "Type            : $([[ "$UNPRIVILEGED" == 1 ]] && echo unprivileged || echo PRIVILEGED)"
    echo "Users           : root${CT_USER:+, $CT_USER}${EXTRA_USERS:+, $EXTRA_USERS}"
    echo "SSH key         : ${SSH_KEY_FILE:-none}$([[ "$HARDEN_SSH" == 1 ]] && echo ' (password login disabled)')"
    echo "Extras          : onboot=$ONBOOT tun=$TUN gpu=$GPU unattended-upgrades=$UNATTENDED tags=${TAGS:-none}"
    if (( ${#MOUNT_LIST[@]} > 0 )); then echo "Mounts          : ${MOUNTS}"; fi
    echo "Docker/Portainer: docker=$WITH_DOCKER portainer=$WITH_PORTAINER"
    echo "NVIDIA          : $([[ "$WITH_NVIDIA" == 1 ]] && echo "yes (GPUs $NVIDIA_GPUS${NVIDIA_ARGS[*]:+, ${NVIDIA_ARGS[*]}})" || echo no)"
    echo "Apps            : ${APP_LIST[*]:-none}"
    echo "Password        : $([[ "$PASSWORD" == "$DEFAULT_PASSWORD" ]] && echo "$DEFAULT_PASSWORD (default)" || echo custom)$([[ "$EXPIRE_PASSWORD" == 1 ]] && echo ', must be changed at first login')"
    separator
}

set_passwords() {
    local u
    {
        printf 'root:%s\n' "$PASSWORD"
        if [[ -n "$CT_USER" ]]; then printf '%s:%s\n' "$CT_USER" "$PASSWORD"; fi
        for u in "${EXTRA_LIST[@]}"; do
            if [[ -n "$u" ]]; then printf '%s:%s\n' "$u" "$PASSWORD"; fi
        done
    } | pct exec "$CTID" -- chpasswd

    # Force a change at the first password/SSH login (pct enter is not affected)
    if [[ "$EXPIRE_PASSWORD" == 1 ]]; then
        for u in root "$CT_USER" "${EXTRA_LIST[@]}"; do
            if [[ -n "$u" ]]; then ct_exec "$CTID" chage -d 0 "$u"; fi
        done
    fi
}

verify_users() {
    local u
    for u in "$CT_USER" "${EXTRA_LIST[@]}"; do
        if [[ -n "$u" ]]; then
            ct_exec "$CTID" id "$u" >/dev/null || die "User $u was not created!"
        fi
    done
    ok "Users verified"
}

create_container() {
    build_pct_args
    print_plan

    if [[ "$DRY_RUN" == 1 ]]; then
        run pct create "${PCT_ARGS[@]}"
        run pct start "$CTID"
        info "[dry-run] Then: wait for boot + DNS, run lib/ct/base_setup.sh, set passwords."
        if [[ "$WITH_DOCKER" == 1 ]]; then info "[dry-run] Then: lxc_install_docker.sh $CTID"; fi
        if [[ "$WITH_PORTAINER" == 1 ]]; then info "[dry-run] Then: lxc_install_portainer.sh $CTID"; fi
        if [[ "$WITH_NVIDIA" == 1 ]]; then info "[dry-run] Then: lxc_install_nvidia.sh --yes ${NVIDIA_ARGS[*]} $CTID"; fi
        if (( ${#APP_LIST[@]} )); then info "[dry-run] Then: lxc_install_app.sh $CTID ${APP_LIST[*]}"; fi
        ok "Dry run finished — nothing was changed."
        exit 0
    fi

    header "Creating LXC $CTID"
    pct create "${PCT_ARGS[@]}"
    CREATED=1
    pct start "$CTID"

    info "Waiting for the container to boot..."
    wait_for_boot "$CTID" 90 || die "Container $CTID did not finish booting."
    info "Waiting for network/DNS..."
    wait_for_network "$CTID" 90 || die "No working DNS in container $CTID after 90 s — check bridge '$BRIDGE', DHCP/static IP, gateway and DNS."
    ok "Network is up"

    header "System setup inside the container"
    ct_run_script "$CTID" "$SCRIPT_DIR/lib/ct/base_setup.sh" "$CT_USER" "$EXTRA_USERS" "$HARDEN_SSH" "$UNATTENDED"
    set_passwords
    verify_users

    info "Time in container: $(ct_exec "$CTID" date 2>/dev/null || echo unknown)"
    SETUP_DONE=1
}

run_modules() {
    local rc=0 args=(--yes)
    if [[ "$WITH_DOCKER" == 1 ]]; then
        echo ""
        bash "$SCRIPT_DIR/lxc_install_docker.sh" --yes "$CTID" || rc=$?
    fi
    if [[ "$rc" == 0 && "$WITH_PORTAINER" == 1 ]]; then
        if [[ "$PORTAINER_HTTP" == 1 ]]; then args+=(--http); fi
        echo ""
        bash "$SCRIPT_DIR/lxc_install_portainer.sh" "${args[@]}" "$CTID" || rc=$?
    fi
    if [[ "$rc" == 0 && "$WITH_NVIDIA" == 1 ]]; then
        echo ""
        bash "$SCRIPT_DIR/lxc_install_nvidia.sh" --yes "${NVIDIA_ARGS[@]}" "$CTID" || rc=$?
    fi
    if [[ "$rc" == 0 ]] && (( ${#APP_LIST[@]} )); then
        echo ""
        bash "$SCRIPT_DIR/lxc_install_app.sh" "$CTID" "${APP_LIST[@]}" || rc=$?
    fi
    return "$rc"
}

print_summary() {
    local ip modules_rc="$1"
    ip="$(ct_wait_ip "$CTID" 30)"
    echo ""
    separator
    header "Container $CTID ready"
    echo "Hostname : $CT_HOSTNAME"
    echo "IP       : ${ip:-not assigned yet (check DHCP)}"
    echo "Users    : root${CT_USER:+, $CT_USER}${EXTRA_USERS:+, $EXTRA_USERS}"
    if [[ "$PASSWORD" == "$DEFAULT_PASSWORD" ]]; then
        echo "Password : $DEFAULT_PASSWORD (default for root and all users)"
    else
        echo "Password : the one you provided"
    fi
    if [[ -n "$SSH_KEY_FILE" ]]; then echo "SSH      : ssh ${CT_USER:-root}@${ip:-<IP>}"; fi
    if [[ "$WITH_PORTAINER" == 1 && "$modules_rc" == 0 ]]; then echo "Portainer: https://${ip:-<IP>}:9443"; fi
    echo ""
    echo "Next steps:"
    if [[ "$WITH_DOCKER" == 0 ]]; then echo "  - Docker:    $SCRIPT_DIR/lxc_install_docker.sh $CTID"; fi
    if [[ "$WITH_PORTAINER" == 0 ]]; then echo "  - Portainer: $SCRIPT_DIR/lxc_install_portainer.sh $CTID"; fi
    echo "  - Console:   pct enter $CTID"
    echo "  - Backups:   add CT $CTID to a backup job (Datacenter → Backup)"
    printf '%s\n' "${YELLOW}⚠ Change the password before using the container outside a test LAN: pct enter $CTID → passwd${CT_USER:+ / passwd $CT_USER}${RESET}"
    separator
}

# ===============================================================================
# Main
# ===============================================================================

require_root
require_pve
setup_logging "lxc-create-$CTID"
validate_all
create_container

MODULES_RC=0
run_modules || MODULES_RC=$?
print_summary "$MODULES_RC"
if [[ "$MODULES_RC" != 0 ]]; then
    err "The container $CTID was created, but installing Docker/Portainer/NVIDIA/apps failed (see above)."
    die "Fix the cause and repeat that step: menu → 2) Add Docker / Portainer / NVIDIA GPU / apps (nothing is installed twice)."
fi
