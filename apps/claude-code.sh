#!/usr/bin/env bash
# name: Claude Code
# Runs INSIDE the container. Arg: the user who will use it (may be root).
# Installs the program only: sign in yourself with "claude" at the first start.
set -euo pipefail
user="${1:?user required}"

export DEBIAN_FRONTEND=noninteractive
apt-get -y -q update
apt-get -y -q install ca-certificates curl

# Official installer from Anthropic, into the user's ~/.local/bin
su - "$user" -c 'set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash'
# shellcheck disable=SC2016  # expanded by the user's shell, not here
su - "$user" -c 'grep -qs "\.local/bin" ~/.bashrc || echo "export PATH=\"\$HOME/.local/bin:\$PATH\"" >> ~/.bashrc'
