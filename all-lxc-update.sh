#!/usr/bin/env bash
# ==========================================
# Aktualizácia všetkých LXC kontajnerov (Debian/Ubuntu/Alpine)
# - pred aktualizáciou snapshot s rotáciou (ponechá MAX_SNAPSHOTS najnovších)
# - vypnuté kontajnery zapne a po aktualizácii znova vypne
# - preskočí šablóny, zamknuté kontajnery a kontajnery s tagom "noupdate"
# - na konci súhrn, nenulový exit kód pri chybe, voliteľná notifikácia
#
# Použitie: ./all-lxc-update.sh [voľby]   (./all-lxc-update.sh --help)
# Cron (každú nedeľu o 4:00):
#   0 4 * * 0 root /root/lxc_create_sh/all-lxc-update.sh >/dev/null 2>&1
# ==========================================

# Bez "set -e": chyba v jednom kontajneri nesmie zastaviť ostatné
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

# ==========================================
# --- KONFIGURÁCIA ---
# Dá sa prepísať v all-lxc-update.conf (vedľa skriptu) alebo prepínačmi.
# ==========================================
# Ak tvoje úložisko nepodporuje snapshoty (napr. "dir"), nastav na "no"
ENABLE_SNAPSHOTS="yes"
MAX_SNAPSHOTS=5
SNAP_PREFIX="autoupdate"
SKIP_TAG="noupdate"
EXCLUDE_CTIDS=""          # napr. "101,102"
ONLY_CTIDS=""             # ak je zadané, spracujú sa len tieto
DOCKER_UPDATE="no"        # yes = docker compose pull + up -d pre bežiace projekty
FSTRIM="no"               # yes = pct fstrim po aktualizácii (uvoľní miesto na thin storage)
NTFY_URL=""               # napr. https://ntfy.sh/moja-tema
MAIL_TO=""                # e-mail pre súhrn (vyžaduje funkčný príkaz "mail")
LOCK_FILE="/run/lock/all-lxc-update.lock"

CONFIG_KEYS=(ENABLE_SNAPSHOTS MAX_SNAPSHOTS SKIP_TAG EXCLUDE_CTIDS ONLY_CTIDS DOCKER_UPDATE FSTRIM NTFY_URL MAIL_TO)
load_kv_file "$SCRIPT_DIR/all-lxc-update.conf" "${CONFIG_KEYS[@]}"

usage() {
    cat <<EOF
Použitie: $0 [voľby]

  --only 101,102        Spracovať len tieto kontajnery
  --exclude 103,104     Preskočiť tieto kontajnery (tiež tag "$SKIP_TAG")
  --no-snapshots        Nerobiť snapshoty
  --max-snapshots N     Počet ponechaných snapshotov "${SNAP_PREFIX}_*" (teraz $MAX_SNAPSHOTS)
  --docker-update       Aktualizovať aj docker compose projekty v kontajneroch
  --fstrim              Po aktualizácii spustiť pct fstrim
  --dry-run             Len vypísať, čo by sa robilo
  -h, --help            Táto nápoveda

Konfigurácia: $SCRIPT_DIR/all-lxc-update.conf (vzor: all-lxc-update.conf.example)
EOF
}

while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --only) ONLY_CTIDS="${2:?--only potrebuje zoznam}"; shift 2 ;;
        --exclude) EXCLUDE_CTIDS="${2:?--exclude potrebuje zoznam}"; shift 2 ;;
        --no-snapshots) ENABLE_SNAPSHOTS="no"; shift ;;
        --max-snapshots) MAX_SNAPSHOTS="${2:?--max-snapshots potrebuje číslo}"; shift 2 ;;
        --docker-update) DOCKER_UPDATE="yes"; shift ;;
        --fstrim) FSTRIM="yes"; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        *) die "Neznáma voľba: $1 (pozri --help)" ;;
    esac
done
validate_uint_range "MAX_SNAPSHOTS" "$MAX_SNAPSHOTS" 1 100 || exit 1

OK_LIST=()
FAIL_LIST=()
SKIP_LIST=()
REBOOT_LIST=()
NOSNAP_LIST=()

# ==========================================
# --- FUNKCIE ---
# ==========================================

in_csv() { [[ ",${2//[[:space:]]/}," == *",$1,"* ]]; }

# Snapshot pred aktualizáciou + zmazanie najstarších nad limit
rotate_snapshots() {
    local ctid="$1" ts name out excess i
    local -a snaps=()
    if [[ "$ENABLE_SNAPSHOTS" != "yes" ]]; then return 0; fi

    ts="$(date +%Y%m%d_%H%M%S)"
    name="${SNAP_PREFIX}_${ts}"
    if [[ "$DRY_RUN" == 1 ]]; then
        info "[dry-run] pct snapshot $ctid $name"
    elif out="$(pct snapshot "$ctid" "$name" --description "Auto-záloha pred aktualizáciou $ts" 2>&1)"; then
        ok "Snapshot $name vytvorený."
    else
        NOSNAP_LIST+=("$ctid")
        warn "Snapshot pre $ctid zlyhal: ${out:-neznáma chyba}"
        warn "Pokračujem bez snapshotu (storage bez podpory snapshotov? nastav ENABLE_SNAPSHOTS=no)."
        return 0
    fi

    # Meno hľadáme vzorom — výstup pct listsnapshot je strom ("`-> meno ..."), nie stĺpce
    mapfile -t snaps < <(pct listsnapshot "$ctid" 2>/dev/null | grep -oE "${SNAP_PREFIX}_[0-9]{8}_[0-9]{6}" | sort -u)
    excess=$(( ${#snaps[@]} - MAX_SNAPSHOTS ))
    for (( i = 0; i < excess; i++ )); do
        if [[ "$DRY_RUN" == 1 ]]; then
            info "[dry-run] pct delsnapshot $ctid ${snaps[i]}"
        elif out="$(pct delsnapshot "$ctid" "${snaps[i]}" 2>&1)"; then
            info "🗑️ Zmazaný starý snapshot: ${snaps[i]}"
        else
            warn "Mazanie snapshotu ${snaps[i]} zlyhalo: $out"
        fi
    done
}

# Aktualizácia balíkov podľa OS; vráti 0 pri úspechu
update_packages() {
    local ctid="$1" os="$2"
    case "$os" in
        debian|ubuntu)
            run pct exec "$ctid" -- bash -c 'export DEBIAN_FRONTEND=noninteractive
                apt-get update -q &&
                apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade &&
                apt-get -y -q autoremove &&
                apt-get clean' </dev/null
            ;;
        alpine)
            run pct exec "$ctid" -- sh -c 'apk update && apk upgrade' </dev/null
            ;;
        *)
            return 2
            ;;
    esac
}

needs_reboot() {
    ct_exec "$1" sh -c 'test -f /var/run/reboot-required' >/dev/null 2>&1
}

process_ct() {
    local ctid="$1" status os hostname lock was_stopped=false rc=0

    hostname="$(ct_hostname "$ctid")"
    os="$(ct_ostype "$ctid")"
    status="$(ct_status "$ctid")"
    separator
    info "🔄 LXC $ctid ($hostname, $os, $status)"

    if [[ -n "$ONLY_CTIDS" ]] && ! in_csv "$ctid" "$ONLY_CTIDS"; then
        SKIP_LIST+=("$ctid (nie je v --only)"); info "⏭️ Preskočený (nie je v --only)."; return
    fi
    if in_csv "$ctid" "$EXCLUDE_CTIDS"; then
        SKIP_LIST+=("$ctid (exclude)"); info "⏭️ Preskočený (exclude)."; return
    fi
    if ct_has_tag "$ctid" "$SKIP_TAG"; then
        SKIP_LIST+=("$ctid (tag $SKIP_TAG)"); info "⏭️ Preskočený (tag $SKIP_TAG)."; return
    fi
    if [[ "$(ct_config_value "$ctid" template)" == 1 ]]; then
        SKIP_LIST+=("$ctid (šablóna)"); info "⏭️ Preskočený (šablóna)."; return
    fi
    lock="$(ct_config_value "$ctid" lock)"
    if [[ -n "$lock" ]]; then
        SKIP_LIST+=("$ctid (zámok: $lock)"); warn "Preskočený — kontajner je zamknutý ($lock)."; return
    fi
    case "$os" in
        debian|ubuntu|alpine) ;;
        *) SKIP_LIST+=("$ctid (OS ${os:-?})"); info "⏭️ Preskočený (nepodporovaný OS: ${os:-?})."; return ;;
    esac

    if [[ "$status" == "stopped" ]]; then
        info "🚀 Zapínam kontajner $ctid..."
        if ! run pct start "$ctid"; then
            FAIL_LIST+=("$ctid (štart)"); err "Kontajner $ctid sa nepodarilo zapnúť."; return
        fi
        was_stopped=true
    fi

    if [[ "$DRY_RUN" != 1 ]]; then
        if ! wait_for_boot "$ctid" 90 || ! wait_for_network "$ctid" 60; then
            FAIL_LIST+=("$ctid (sieť/DNS)")
            err "Sieť/DNS v $ctid nie je dostupná, aktualizáciu preskakujem."
            if [[ "$was_stopped" == true ]]; then pct shutdown "$ctid" --timeout 120 || pct stop "$ctid"; fi
            return
        fi
        ok "Sieť je dostupná."
    fi

    rotate_snapshots "$ctid"

    info "📦 Aktualizujem LXC $ctid..."
    update_packages "$ctid" "$os" || rc=$?

    if [[ "$rc" == 0 && "$DOCKER_UPDATE" == "yes" && "$DRY_RUN" != 1 ]] && ct_exec "$ctid" sh -c 'command -v docker' >/dev/null 2>&1; then
        info "🐳 Aktualizujem docker compose projekty..."
        ct_run_script "$ctid" "$SCRIPT_DIR/lib/ct/docker_compose_update.sh" || rc=$?
    fi

    if [[ "$rc" == 0 ]]; then
        OK_LIST+=("$ctid")
        ok "LXC $ctid aktualizovaný."
        if [[ "$DRY_RUN" != 1 ]] && needs_reboot "$ctid"; then
            REBOOT_LIST+=("$ctid")
            warn "LXC $ctid vyžaduje reštart (/var/run/reboot-required)."
        fi
    else
        FAIL_LIST+=("$ctid (aktualizácia)")
        err "LXC $ctid narazil na chybu počas aktualizácie."
    fi

    if [[ "$FSTRIM" == "yes" ]]; then
        run pct fstrim "$ctid" >/dev/null 2>&1 || warn "pct fstrim pre $ctid zlyhal (napr. ZFS subvolume to nepotrebuje)."
    fi

    if [[ "$was_stopped" == true ]]; then
        info "🔌 Vypínam kontajner $ctid..."
        run pct shutdown "$ctid" --timeout 120 || run pct stop "$ctid"
    fi
}

send_notification() {
    local subject="$1" body="$2"
    if [[ -n "$NTFY_URL" ]]; then
        curl -fsS -m 15 -H "Title: $subject" -d "$body" "$NTFY_URL" >/dev/null || warn "Notifikácia ntfy zlyhala."
    fi
    if [[ -n "$MAIL_TO" ]]; then
        if command -v mail >/dev/null 2>&1; then
            printf '%s\n' "$body" | mail -s "$subject" "$MAIL_TO" || warn "Odoslanie e-mailu zlyhalo."
        else
            warn "MAIL_TO je nastavené, ale príkaz 'mail' neexistuje."
        fi
    fi
}

# ==========================================
# --- HLAVNÝ PROGRAM ---
# ==========================================

require_root
require_pve

exec 9>"$LOCK_FILE"
flock -n 9 || die "Iná inštancia all-lxc-update.sh už beží."

setup_logging all-lxc-update
header "Aktualizácia LXC kontajnerov ($(hostname), $(date '+%F %T'))"
if [[ "$DRY_RUN" == 1 ]]; then warn "DRY RUN — nič sa nemení."; fi

mapfile -t CTIDS < <(pct list 2>/dev/null | awk 'NR > 1 {print $1}')
for CTID in "${CTIDS[@]}"; do
    process_ct "$CTID"
done

separator
SUMMARY="Úspešne: ${#OK_LIST[@]} ${OK_LIST[*]:+(${OK_LIST[*]})}
Chyby: ${#FAIL_LIST[@]} ${FAIL_LIST[*]:+(${FAIL_LIST[*]})}
Preskočené: ${#SKIP_LIST[@]}
Treba reštart: ${REBOOT_LIST[*]:-žiadny}
Bez snapshotu: ${NOSNAP_LIST[*]:-žiadny}"
header "Súhrn"
printf '%s\n' "$SUMMARY"
if [[ -n "${LXC_LOG_FILE:-}" ]]; then info "Log: $LXC_LOG_FILE"; fi

if (( ${#FAIL_LIST[@]} > 0 )); then
    if [[ "$DRY_RUN" != 1 ]]; then send_notification "❌ LXC update na $(hostname): ${#FAIL_LIST[@]} chýb" "$SUMMARY"; fi
    exit 1
fi
if [[ "$DRY_RUN" != 1 ]]; then send_notification "✅ LXC update na $(hostname) OK${NOSNAP_LIST[*]:+ (bez snapshotu: ${NOSNAP_LIST[*]})}" "$SUMMARY"; fi
echo "🎉 Všetky LXC kontajnery boli spracované."
