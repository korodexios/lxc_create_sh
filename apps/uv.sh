#!/usr/bin/env bash
# name: uv (Python package manager)
# Runs INSIDE the container. Arg: the user who will use it (may be root).
set -euo pipefail
user="${1:?user required}"

export DEBIAN_FRONTEND=noninteractive
apt-get -y -q update
apt-get -y -q install ca-certificates curl

# Official installer from Astral, into the user's ~/.local/bin
su - "$user" -c 'set -o pipefail; curl -LsSf https://astral.sh/uv/install.sh | sh'
