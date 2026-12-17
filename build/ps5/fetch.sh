#!/bin/bash
# What a PS5 image takes from elsewhere, in build/ps5/fetched for platform.sh; run it before the image's podman
# build. psboot-ps5/: psboot-ps5's files, rootfs.tar of ghcr.io/<owner>/psboot-ps5 at the psboot-ps5 commit
# psboot-ps5.rev pins, checked against the manifest digest on its second line (PSBOOT_PS5_REF=<ref> for another,
# unchecked), unpacked; psboot/: its psboot.tar (psbootctl and its units, for families without psboot's package),
# unpacked; psboot-ps5.ref: that ref. runtime: the
# installer's runtime for `ps5-install method` (runtime/), ghcr.io/<owner>/psboot-install-runtime, the owner from
# GITHUB_REPOSITORY=<owner>/<name> or Cargo.toml's repository; by RUNTIME_DIGEST=sha256:<hex>, its manifest's, when
# given, else :latest.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$(dirname "$HERE")")"
D="$HERE/fetched"
PODMAN="${PODMAN:-podman}"

{ read -r url rev; read -r pin || true; } < "$HERE/psboot-ps5.rev"
[[ "${rev:-}" =~ ^[0-9a-f]{40}$ ]] || { echo "psboot-ps5.rev: no commit" >&2; exit 1; }
[[ "${pin:-}" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "psboot-ps5.rev: no sha256:<digest> on its second line" >&2; exit 1; }
owner="${url#https://github.com/}"
[ -z "${PSBOOT_PS5_REF:-}" ] || pin=
PSBOOT_PS5_REF="${PSBOOT_PS5_REF:-ghcr.io/${owner%%/*}/psboot-ps5:${rev::12}}"
PSBOOT_PS5_REF="${PSBOOT_PS5_REF,,}"

repo="${GITHUB_REPOSITORY:-$(sed -n 's|^repository = "https://github.com/\(.*\)"$|\1|p' "$ROOT/Cargo.toml")}"
runtime="ghcr.io/$(tr '[:upper:]' '[:lower:]' <<<"${repo%%/*}")/psboot-install-runtime"
if [ -n "${RUNTIME_DIGEST:-}" ]; then runtime+="@$RUNTIME_DIGEST"; else runtime+=":latest"; fi

rm -rf "$D"
mkdir -p "$D"
"$PODMAN" artifact pull "$PSBOOT_PS5_REF"
# The tag can be pushed again; the digest is what was tested.
if [ -n "$pin" ]; then
    have="$("$PODMAN" artifact inspect "$PSBOOT_PS5_REF" | sed -n 's/^ *"Digest": *"\(sha256:[0-9a-f]*\)".*/\1/p')"
    [ "$have" = "$pin" ] || { echo "$PSBOOT_PS5_REF is $have, psboot-ps5.rev pins $pin" >&2; exit 1; }
fi
for t in rootfs:psboot-ps5 psboot:psboot; do
    mkdir -p "$D/${t#*:}"
    "$PODMAN" artifact extract --title "${t%%:*}.tar" "$PSBOOT_PS5_REF" "$D" ||
        { echo "no ${t%%:*}.tar in $PSBOOT_PS5_REF" >&2; exit 1; }
    tar -xpf "$D/${t%%:*}.tar" -C "$D/${t#*:}"
    rm "$D/${t%%:*}.tar"
done
echo "$PSBOOT_PS5_REF" > "$D/psboot-ps5.ref"
echo "$runtime" > "$D/runtime"
echo "$PSBOOT_PS5_REF: $(find "$D/psboot-ps5" "$D/psboot" ! -type d | wc -l) files; runtime $runtime"
