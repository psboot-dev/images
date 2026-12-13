#!/bin/bash
# What a PS5 image takes from elsewhere, in build/ps5/fetched for platform.sh; run it before the image's podman
# build. ps5boot/: psboot-ps5's files, rootfs.tar of ghcr.io/<owner>/ps5boot at the psboot-ps5 commit Cargo.lock
# pins (PS5BOOT=<ref> for another), unpacked; ps5boot.ref: that ref. runtime: the installer's runtime for
# `ps5-install method` (runtime/), ghcr.io/<owner>/ps5-install-runtime, the owner from GITHUB_REPOSITORY=<owner>/<name>
# or Cargo.toml's repository; by RUNTIME_DIGEST=sha256:<hex>, its manifest's, when given, else :latest.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$(dirname "$HERE")")"
D="$HERE/fetched"
PODMAN="${PODMAN:-podman}"

read -r url rev < <(sed -n 's/^source = "git+\(https:[^#?]*\/psboot-ps5\)\(?[^#]*\)\{0,1\}#\([0-9a-f]*\)"$/\1 \3/p' \
    "$ROOT/Cargo.lock" | head -1)
[ -n "${rev:-}" ] || { echo "no psboot-ps5 in Cargo.lock" >&2; exit 1; }
owner="${url#https://github.com/}"
PS5BOOT="${PS5BOOT:-ghcr.io/${owner%%/*}/ps5boot:${rev::12}}"
PS5BOOT="${PS5BOOT,,}"

repo="${GITHUB_REPOSITORY:-$(sed -n 's|^repository = "https://github.com/\(.*\)"$|\1|p' "$ROOT/Cargo.toml")}"
runtime="ghcr.io/$(tr '[:upper:]' '[:lower:]' <<<"${repo%%/*}")/ps5-install-runtime"
if [ -n "${RUNTIME_DIGEST:-}" ]; then runtime+="@$RUNTIME_DIGEST"; else runtime+=":latest"; fi

rm -rf "$D"
mkdir -p "$D/ps5boot"
"$PODMAN" artifact pull "$PS5BOOT"
"$PODMAN" artifact extract --title rootfs.tar "$PS5BOOT" "$D" ||
    { echo "no rootfs.tar in $PS5BOOT" >&2; exit 1; }
tar -xpf "$D/rootfs.tar" -C "$D/ps5boot"
rm "$D/rootfs.tar"
echo "$PS5BOOT" > "$D/ps5boot.ref"
echo "$runtime" > "$D/runtime"
echo "$PS5BOOT: $(find "$D/ps5boot" ! -type d | wc -l) files; runtime $runtime"
