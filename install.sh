#!/usr/bin/env bash
# ===============================================================================
# One-command install or update of lxc_create_sh on the Proxmox host:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/korodexios/lxc_create_sh/main/install.sh)"
# Saved settings, *.conf, SSH keys and your edited profiles are kept.
# ===============================================================================

set -euo pipefail

DIR="${LXC_DIR:-/root/lxc_create_sh}"
URL="${LXC_TARBALL_URL:-https://github.com/korodexios/lxc_create_sh/archive/refs/heads/main.tar.gz}"

die() { echo "✗ $*" >&2; exit 1; }

if [[ -d "$DIR/.git" ]]; then
    git -C "$DIR" pull --ff-only || die "git pull failed in $DIR (local changes?)."
else
    command -v curl >/dev/null 2>&1 || die "curl is missing."
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    curl -fsSL "$URL" -o "$TMP/repo.tar.gz" || die "Download failed: $URL"
    mkdir "$TMP/src"
    tar xzf "$TMP/repo.tar.gz" -C "$TMP/src" --strip-components=1
    [[ -f "$TMP/src/0_lxc_create.sh" ]] || die "The downloaded archive does not look like lxc_create_sh."
    # Keep profiles that already exist (they may be edited)
    for f in "$DIR"/profiles/*.conf; do
        if [[ -f "$f" ]]; then rm -f "$TMP/src/profiles/$(basename "$f")"; fi
    done
    mkdir -p "$DIR"
    cp -R "$TMP/src/." "$DIR/"
fi

chmod +x "$DIR"/*.sh
echo "✓ Installed in $DIR"
echo "  Start: $DIR/0_lxc_create.sh"
if [[ -t 0 && -t 1 && $EUID -eq 0 ]] && command -v pct >/dev/null 2>&1; then
    read -r -p "Start the menu now? [Y/n] " answer || answer=n
    if [[ ! "$answer" =~ ^[nN] ]]; then exec "$DIR/0_lxc_create.sh"; fi
fi
