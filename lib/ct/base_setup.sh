#!/usr/bin/env bash
# ===============================================================================
# Runs INSIDE a new Debian/Ubuntu container (copied there by lxc_create_base.sh).
# Updates the system, sets the locale, creates users and optional hardening.
# Passwords are NOT handled here — the host sets them via chpasswd on stdin.
#
# Args: <primary_user|""> <extra_users_csv> <harden_ssh 0|1> <unattended_upgrades 0|1>
# ===============================================================================

set -euo pipefail

PRIMARY_USER="${1:-}"
EXTRA_USERS="${2:-}"
HARDEN_SSH="${3:-0}"
UNATTENDED="${4:-0}"

export DEBIAN_FRONTEND=noninteractive
# C.UTF-8 always exists, so apt/perl do not warn before en_US is generated
export LANG=C.UTF-8 LC_ALL=C.UTF-8
APT=(apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Finish a previously interrupted installation (e.g. after the disk was full)
dpkg --configure -a || true

echo "--- Updating packages ---"
# Right after first boot the image's own apt jobs (apt-daily etc.) can touch
# /var/cache/apt while we update ("Problem renaming ... pkgcache.bin"), so stop them
systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
mkdir -p /var/cache/apt/archives/partial /var/lib/apt/lists/partial
if ! "${APT[@]}" update; then
    echo "apt update failed — cleaning the apt cache and retrying once"
    sleep 3
    rm -f /var/cache/apt/pkgcache.bin /var/cache/apt/srcpkgcache.bin /var/cache/apt/pkgcache.bin.*
    mkdir -p /var/cache/apt/archives/partial /var/lib/apt/lists/partial
    "${APT[@]}" update
fi
"${APT[@]}" upgrade
"${APT[@]}" install locales tzdata sudo curl wget ca-certificates gnupg vim nano htop openssh-server

echo "--- Locale en_US.UTF-8 ---"
if grep -qE '^#[[:space:]]*en_US\.UTF-8 UTF-8' /etc/locale.gen 2>/dev/null; then
    sed -i -E 's/^#[[:space:]]*(en_US\.UTF-8 UTF-8)/\1/' /etc/locale.gen
elif ! grep -qE '^en_US\.UTF-8 UTF-8' /etc/locale.gen 2>/dev/null; then
    echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
fi
locale-gen en_US.UTF-8 >/dev/null
update-locale LANG=en_US.UTF-8

# --- Users ---
create_account() {
    local u="$1"
    if id "$u" >/dev/null 2>&1; then
        echo "User '$u' already exists"
    else
        useradd -m -s /bin/bash "$u"
        echo "User '$u' created"
    fi
    usermod -aG sudo "$u"
    if [[ -s /root/.ssh/authorized_keys ]]; then
        install -d -m 700 -o "$u" -g "$u" "/home/$u/.ssh"
        install -m 600 -o "$u" -g "$u" /root/.ssh/authorized_keys "/home/$u/.ssh/authorized_keys"
    fi
}

if [[ -n "$PRIMARY_USER" ]]; then
    create_account "$PRIMARY_USER"
fi

IFS=',' read -ra EXTRAS <<< "$EXTRA_USERS"
for extra in "${EXTRAS[@]}"; do
    extra="${extra//[[:space:]]/}"
    if [[ -n "$extra" ]]; then
        create_account "$extra"
    fi
done

# --- SSH hardening: key-only logins ---
if [[ "$HARDEN_SSH" == 1 ]]; then
    if [[ ! -s /root/.ssh/authorized_keys ]]; then
        echo "WARNING: no SSH key installed — skipping SSH hardening so you are not locked out."
    else
        echo "--- Disabling SSH password logins ---"
        install -d /etc/ssh/sshd_config.d
        cat > /etc/ssh/sshd_config.d/10-lxc-hardening.conf <<'EOF'
# Added by lxc_create_sh: key-only SSH logins
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
        if ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
            sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
        fi
        sshd -t
        systemctl reload ssh 2>/dev/null || systemctl try-restart ssh 2>/dev/null || true
    fi
fi

# --- Automatic security updates ---
if [[ "$UNATTENDED" == 1 ]]; then
    echo "--- Enabling unattended-upgrades ---"
    "${APT[@]}" install unattended-upgrades
    cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
fi

"${APT[@]}" autoremove
apt-get clean
echo "--- Base setup finished ---"
