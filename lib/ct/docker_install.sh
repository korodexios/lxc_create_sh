#!/usr/bin/env bash
# ===============================================================================
# Runs INSIDE a Debian/Ubuntu container (copied there by lxc_install_docker.sh).
# Installs Docker Engine + Compose/Buildx plugins from the official repository.
#
# Args: <debian|ubuntu> <log_rotation 0|1>
# ===============================================================================

set -euo pipefail

OS_ID="${1:?os id (debian|ubuntu) required}"
LOG_ROTATION="${2:-1}"

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8 LC_ALL=C.UTF-8
APT=(apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Finish a previously interrupted installation (e.g. after the disk was full)
dpkg --configure -a || true

echo "--- Removing conflicting packages ---"
for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
    if dpkg -s "$pkg" >/dev/null 2>&1; then
        "${APT[@]}" remove "$pkg"
    fi
done

echo "--- Adding the Docker repository ---"
"${APT[@]}" update
"${APT[@]}" install ca-certificates curl
install -m 0755 -d /etc/apt/keyrings
curl -fsSL "https://download.docker.com/linux/$OS_ID/gpg" -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

# shellcheck disable=SC1091
. /etc/os-release
CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
if [[ -z "$CODENAME" ]]; then
    echo "Cannot detect the release codename from /etc/os-release" >&2
    exit 1
fi

rm -f /etc/apt/sources.list.d/docker.list
cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/$OS_ID
Suites: $CODENAME
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF

echo "--- Installing Docker ---"
"${APT[@]}" update
"${APT[@]}" install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# Rotate container logs so they cannot fill the (small) rootfs
if [[ "$LOG_ROTATION" == 1 && ! -f /etc/docker/daemon.json ]]; then
    echo "--- Enabling Docker log rotation ---"
    install -d /etc/docker
    cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "local",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
fi

systemctl enable docker >/dev/null
systemctl restart docker
echo "--- Docker installed ---"
