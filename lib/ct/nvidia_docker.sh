#!/usr/bin/env bash
# ===============================================================================
# Runs INSIDE a container that has Docker and the NVIDIA driver.
# Installs the NVIDIA Container Toolkit and registers it in Docker, so that
# "docker run --gpus all ..." (and compose "deploy.resources ... gpu") works.
# Called automatically by lxc_install_nvidia.sh and lxc_install_docker.sh.
# ===============================================================================

set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8 LC_ALL=C.UTF-8
APT=(apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Finish a previously interrupted installation (e.g. after the disk was full)
dpkg --configure -a || true

command -v docker >/dev/null 2>&1 || { echo "Docker is not installed" >&2; exit 1; }
command -v nvidia-smi >/dev/null 2>&1 || { echo "NVIDIA driver is not installed" >&2; exit 1; }

if ! dpkg -s nvidia-container-toolkit >/dev/null 2>&1; then
    echo "--- Installing NVIDIA Container Toolkit ---"
    "${APT[@]}" install ca-certificates curl gnupg
    curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey |
        gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
    curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list |
        sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
        > /etc/apt/sources.list.d/nvidia-container-toolkit.list
    "${APT[@]}" update
    "${APT[@]}" install nvidia-container-toolkit
else
    echo "--- NVIDIA Container Toolkit already installed ---"
fi

nvidia-ctk runtime configure --runtime=docker
# Inside LXC the runtime cannot manage device cgroups — the devices are already passed in
sed -i -E 's/^#?[[:space:]]*no-cgroups[[:space:]]*=.*/no-cgroups = true/' /etc/nvidia-container-runtime/config.toml
systemctl restart docker
echo "--- Docker GPU support enabled ---"
