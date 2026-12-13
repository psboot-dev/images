#!/bin/bash
# Prints psboot-ps5's kernel/, which owns the PS5 kernel source (its source.sh, pins and patches), at the commit
# build/ps5/psboot-ps5.rev pins, fetched into <dir>/psboot-ps5; PSBOOT_PS5=<checkout> takes a local one instead.
# Usage: kernel/psboot-ps5.sh <dir>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ -n "${PSBOOT_PS5:-}" ]; then
    K="$(cd "$PSBOOT_PS5/kernel" && pwd)"
else
    read -r url rev < "$ROOT/build/ps5/psboot-ps5.rev"
    D="$(mkdir -p "$1" && cd "$1" && pwd)/psboot-ps5"
    rm -rf "$D"
    git init -q "$D"
    git -C "$D" fetch -q --depth 1 "$url" "$rev"
    git -C "$D" -c advice.detachedHead=false checkout -q FETCH_HEAD
    K="$D/kernel"
fi
[ -f "$K/source.sh" ] || { echo "no kernel/source.sh in ${PSBOOT_PS5:-$url $rev}" >&2; exit 1; }
echo "$K"
