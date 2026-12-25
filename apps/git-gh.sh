#!/usr/bin/env bash
# name: Git + GitHub CLI (gh)
# Runs INSIDE the container. Packages from Debian/Ubuntu; no keys or logins are set up.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get -y -q update
apt-get -y -q install ca-certificates openssh-client git gh
