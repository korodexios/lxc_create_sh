#!/usr/bin/env bash
# ===============================================================================
# Runs INSIDE a container (copied there by all-lxc-update.sh --docker-update).
# Pulls new images for every RUNNING docker compose project and recreates the
# changed services, then removes dangling images.
# ===============================================================================

set -uo pipefail

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
    echo "Docker Compose not installed — nothing to update."
    exit 0
fi

rc=0
# ConfigFiles holds a comma separated list of compose files per project
while IFS= read -r files; do
    [[ -n "$files" ]] || continue
    args=()
    IFS=',' read -ra list <<< "$files"
    for f in "${list[@]}"; do args+=(-f "$f"); done
    echo "Updating compose project: $files"
    if ! { docker compose "${args[@]}" pull && docker compose "${args[@]}" up -d; }; then
        echo "WARNING: update failed for $files" >&2
        rc=1
    fi
done < <(docker compose ls --format json | grep -o '"ConfigFiles":"[^"]*"' | sed 's/^"ConfigFiles":"//; s/"$//')

docker image prune -f >/dev/null
exit "$rc"
