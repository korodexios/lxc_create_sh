#!/usr/bin/env bash
# Tests on a fake Proxmox: pct/pvesh/pvesm/pveam are stubs, nothing real is touched.
# Usage: tests/menu_test.sh   (needs root or user namespaces: unshare -r)
# shellcheck disable=SC2016  # stub bodies are expanded later, on purpose
if [[ $EUID -ne 0 ]]; then exec unshare -r bash "$0" "$@"; fi
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FAILS=0

mkdir -p "$T/bin" "$T/net/vmbr0/bridge" "$T/repo"
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
stub pveversion 'echo "pve-manager/9.0.1/x"'
stub pvesh 'case "$*" in *--vmid*) exit 0 ;; *) echo 105 ;; esac'
stub pvesm 'echo "Name Type Status Total Used Available %"; echo "local-lvm lvmthin active 1 1 104857600 1%"'
stub pveam 'case "$1" in
  list) echo "NAME SIZE"; [[ -n "${NO_TEMPLATE:-}" ]] || echo "local-lvm:vztmpl/debian-13-standard_13.1-1_amd64.tar.zst 1" ;;
  available) echo "system debian-13-standard_13.1-1_amd64.tar.zst" ;;
  download) exit 1 ;;
esac'
stub pct 'case "$1" in
  list) echo "VMID Status Lock Name"; echo "101 running x web" ;;
  config) echo "ostype: debian"; echo "hostname: web" ;;
  status) echo "status: running" ;;
  snapshot) exit 1 ;;
  *) exit 0 ;;
esac'
export PATH="$T/bin:$PATH" LXC_NO_LOG=1 NO_COLOR=1 LXC_SYS_NET="$T/net"

fresh_repo() {
    rm -rf "$T/repo"; mkdir -p "$T/repo"; cp -R "$ROOT"/{*.sh,lib,profiles,apps} "$T/repo/"
    # The real creation is replaced: record what the menu asked for
    printf '#!/usr/bin/env bash\necho "CREATE pass=$LXC_PASS $*"\n' > "$T/repo/lxc_create_base.sh"
}
menu() { OUT="$(printf '%b' "$1" | timeout 10 bash "$T/repo/0_lxc_create.sh" 2>&1)"; RC=$?; }
has()  { if ! grep -qF -- "$2" <<< "$OUT"; then echo "FAIL $1: missing '$2'"; FAILS=$((FAILS+1)); fi; }
hasnt(){ if grep -qF -- "$2" <<< "$OUT"; then echo "FAIL $1: unexpected '$2'"; FAILS=$((FAILS+1)); fi; }

# First run: two Enters create a container with defaults
fresh_repo; menu '\n\n6\n'
has first-run "=== Container 105"
has first-run "CREATE pass=123456"
has first-run "--size 8 --cores 2 --memory 2048"
has first-run "105 lxc-105"

# Change only the size (item 3): no other question is asked
fresh_repo; menu '1\n3\n1\n\n6\n'
has one-change "--size 4"
has one-change "--memory 512"
hasnt one-change "Container type"
hasnt one-change "Password for root"

# Name and ID
fresh_repo; menu '1\n1\n200\nbox\n\n6\n'
has name "200 box"

# Software: Portainer brings Docker, no extra confirmation
fresh_repo; menu '1\n8\n2\n\n6\n'
has software "--portainer"
has software "Docker + Portainer"
hasnt software "Is this right?"

# Advanced submenu: autostart, then back
fresh_repo; menu '1\n9\n2\n1\n\n\n6\n'
has advanced "--onboot"

# Settings are remembered
fresh_repo; menu '1\n3\n1\n\n6\n'
menu '1\n\n6\n'
has remembered "--memory 512"

# Everything that will be applied is visible on the overview
fresh_repo; printf 'EXTRA_USERS=anna\nTAGS=web\nSWAP=512\nMOUNTS=/tmp:/data\n' > "$T/repo/.lxc_defaults"
menu '1\nq\n6\n'
for w in anna "tags web" "swap 512 MB" "/tmp:/data"; do has visible "$w"; done

# NVIDIA on a fake GPU: recommended settings need one Enter, the disk is enlarged
fresh_repo
cat >> "$T/repo/lib/common.sh" <<'GPU'
nvidia_host_loaded() { return 0; }
nvidia_host_driver() { echo 570.1.1; }
nvidia_host_cuda_max() { echo 12.8; }
nvidia_host_gpus() { echo 0; }
nvidia_host_gpu_info() { :; }
validate_nvidia_gpus() { :; }
GPU
menu '1\n8\n3\n\n\n\n6\n'
has nvidia "--nvidia"
has nvidia "too small"
has nvidia "NVIDIA (driver 570.1.1, CUDA auto)"
hasnt nvidia "--size 8 "

# Add to a container: Enter without a choice goes back, nothing is installed
fresh_repo; menu '2\n1\n\n6\n'
[[ "$RC" == 0 ]] || { echo "FAIL addons-back: exit $RC"; FAILS=$((FAILS+1)); }
hasnt addons-back "failed"

# Apps: listed under Software after Docker and Portainer, passed on by name
fresh_repo; menu '1\n8\n3 5\n\n6\n'
has apps "Claude Code"
has apps "--app claude-code --app uv"

# Apps are remembered, and can be taken out again
menu '1\n\n6\n'
has apps-remembered "--app claude-code --app uv"
menu '1\n8\n0\n\n6\n'
hasnt apps-removed "--app "

# A new file in apps/ shows up in the menu by itself
fresh_repo; printf '#!/usr/bin/env bash\n# name: Zed test app\n' > "$T/repo/apps/zed.sh"
menu '1\n8\n6\n\n6\n'
has drop-in "Zed test app"
has drop-in "--app zed"

# A saved app whose file is gone is dropped quietly
fresh_repo; echo "APPS=gone,uv" > "$T/repo/.lxc_defaults"
menu '1\n\n6\n'
has gone "--app uv"
hasnt gone "--app gone"

# Add an app to an existing container
fresh_repo; printf '#!/usr/bin/env bash\necho "APPRUN $*"\n' > "$T/repo/lxc_install_app.sh"
menu '2\n1\n4\n6\n'
has addon-app "APPRUN 101 git-gh"

# Creation script: known apps are planned, unknown ones stop before anything happens
fresh_repo; cp "$ROOT/lxc_create_base.sh" "$T/repo/"
OUT="$(timeout 20 bash "$T/repo/lxc_create_base.sh" --dry-run --app uv --app git-gh 105 box 2>&1)"
has base-apps "lxc_install_app.sh 105 uv git-gh"
OUT="$(timeout 20 bash "$T/repo/lxc_create_base.sh" --dry-run --app nope 105 box 2>&1)"
has base-unknown "Unknown app: nope"
hasnt base-unknown "pct create"

# Runner: refuses an unknown app, installs as the primary user
OUT="$(timeout 20 bash "$T/repo/lxc_install_app.sh" 101 ../x 2>&1)"; 
has runner-unknown "Unknown app"

# Cancel creates nothing
fresh_repo; menu '1\nq\n6\n'
hasnt cancel "CREATE"

# Wrong input is explained, nothing created by it
fresh_repo; menu '1\n77\nq\n6\n'
has wrong "1-9"
hasnt wrong "CREATE"

# End of input (Ctrl-D, closed pipe) must never create anything
fresh_repo; menu '1\n'
hasnt eof "CREATE"
[[ "$RC" != 124 ]] || { echo "FAIL eof: menu loops forever"; FAILS=$((FAILS+1)); }
fresh_repo; menu ''
hasnt eof-main "CREATE"
[[ "$RC" != 124 ]] || { echo "FAIL eof-main: menu loops forever"; FAILS=$((FAILS+1)); }

# No template and failing download: say so, create nothing
fresh_repo; NO_TEMPLATE=1 menu '1\n\n1\nq\n6\n'
has no-template "failed"
hasnt no-template "CREATE"

# Every app has a menu name
for f in "$ROOT"/apps/*.sh; do grep -q '^# name: .' "$f" || { echo "FAIL app-name: $f"; FAILS=$((FAILS+1)); }; done

# Failed snapshot shows up in the update summary
fresh_repo
OUT="$(timeout 20 bash "$T/repo/all-lxc-update.sh" 2>&1)"
has snapshot "Bez snapshotu: 101"

# Installer: fresh install, then update keeps own settings and edited profiles
mkdir -p "$T/src/lxc_create_sh-main" && cp -R "$ROOT"/{*.sh,lib,profiles,apps} "$T/src/lxc_create_sh-main/"
tar czf "$T/repo.tar.gz" -C "$T/src" lxc_create_sh-main
install() { OUT="$(LXC_DIR="$T/inst" LXC_TARBALL_URL="file://$T/repo.tar.gz" bash "$ROOT/install.sh" </dev/null 2>&1)"; RC=$?; }
install
[[ "$RC" == 0 && -x "$T/inst/0_lxc_create.sh" && -f "$T/inst/apps/uv.sh" ]] || { echo "FAIL install: $OUT"; FAILS=$((FAILS+1)); }
echo "CORES=7" > "$T/inst/.lxc_defaults"; echo "# mine" > "$T/inst/profiles/small.conf"
install
[[ "$(cat "$T/inst/.lxc_defaults" 2>/dev/null)" == "CORES=7" && "$(cat "$T/inst/profiles/small.conf" 2>/dev/null)" == "# mine" ]] ||
    { echo "FAIL install-update: own files changed"; FAILS=$((FAILS+1)); }

if (( FAILS )); then echo "$FAILS failed"; exit 1; fi
echo "All tests passed"
