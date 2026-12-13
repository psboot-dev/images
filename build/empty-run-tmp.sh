#!/bin/bash
# Empties /run and /tmp (or the given directories) of what the base image left there: a tmpfs covers both at boot.
# Runs after build.sh, which had its own tmpfs on both. The container runtime's mounts there (/run/.containerenv,
# /run/secrets) stay, with the directories that lead to them.
set -euo pipefail

mounts=()
while read -r _ _ _ _ m _; do
    mounts+=("$(printf '%b' "$m")")
done < /proc/self/mountinfo

# <dir>: removes what is in it but the mount points under it.
empty() {
    local e m under
    for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$e" ] || [ -L "$e" ] || continue
        under=
        for m in "${mounts[@]}"; do
            [ "$m" != "$e" ] || continue 2
            case "$m" in "$e"/*) under=1 ;; esac
        done
        if [ -n "$under" ]; then empty "$e"; else rm -rf -- "$e"; fi
    done
}

[ $# -gt 0 ] || set -- /run /tmp
for d in "$@"; do
    # A mount there (a tmpfs) is not the image's.
    if [ -d "$d" ] && [ ! -L "$d" ] && ! printf '%s\n' "${mounts[@]}" | grep -qxF -- "$d"; then
        empty "$d"
    fi
done
