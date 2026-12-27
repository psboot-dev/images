#!/bin/bash
# The PS5 kernel as RPMs (Fedora and ALT), a pacman package and a .deb in an OCI image: the PS5 kernel source
# from psboot-ps5's kernel/source.sh (kernel/psboot-ps5.sh; PSBOOT_PS5=<checkout> for a local one) with
# kernel/bootc.config. OGC_TAG: on Bazzite's OGC kernel. STAGING=<dir>: a compiled tree, only packaged.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
W="$(mkdir -p "${1:-$ROOT/work/kernel}" && cd "${1:-$ROOT/work/kernel}" && pwd)"

KERNEL_IMAGE="${KERNEL_IMAGE:-localhost/ps5-kernel}"
PODMAN="${PODMAN:-podman}"

K="$("$HERE/psboot-ps5.sh" "$W")"
read -r PATCHES_TAG PATCHES_COMMIT < "$K/ps5-linux-patches.rev"
# The commits the source is made of, for the image's labels. The checkouts may be another user's (CI runs this
# under sudo).
commit() { git -c safe.directory='*' -C "$1" rev-parse -q --verify "${2:-HEAD}^{commit}" 2>/dev/null || true; }
[ -z "${PATCHES_REF:-}" ] || PATCHES_COMMIT="$PATCHES_REF"
OGC_COMMIT=

if [ -z "${STAGING:-}" ]; then
    bash "$K/source.sh" "$W"
    PATCHES_COMMIT="$(commit "$W/patches")"
    fragments=("$HERE/bootc.config")
    if [ -n "${OGC_TAG:-}" ]; then
        echo "=== merge into $OGC_TAG ==="
        "$HERE/ogc/merge.sh" "$W/linux" "$OGC_TAG" "$K/ogc/resolve.patch"
        OGC_COMMIT="$(commit "$W/linux" FETCH_HEAD)"
        # 7.3.5-ogc3.ps5: one "-" only, as it becomes an RPM version.
        { cat "$HERE/ogc/ogc.config"
          echo "CONFIG_LOCALVERSION=\"-${OGC_TAG##*-}.ps5\""; } > "$W/ogc.config"
        fragments+=("$W/ogc.config")
    fi
    (cd "$W/linux" && scripts/kconfig/merge_config.sh -m .config "${fragments[@]}")

    echo "=== compile ==="
    "$PODMAN" build -t localhost/ps5-kernel-builder \
        -f "$W/ps5-linux-image/docker/kernel-builder/Dockerfile" "$W/ps5-linux-image"
    mkdir -p "$W/out" "$W/ccache"
    "$PODMAN" run --rm \
        -v "$W/linux:/src" -v "$W/out:/out" -v "$W/ccache:/ccache" \
        -v "$W/patches:/ps5-linux-patches" \
        localhost/ps5-kernel-builder
    STAGING="$W/out/staging"
    # olddefconfig drops options whose dependencies are missing.
    missing="$(cat "${fragments[@]}" | grep '^CONFIG_.*=' | grep -vxFf "$STAGING/.config" || true)"
    [ -z "$missing" ] || { echo "dropped by olddefconfig:" >&2; echo "$missing" >&2; exit 1; }
fi

echo "=== repack $STAGING ==="
rm -rf "$W/rootfs"
"$HERE/repack.sh" "$STAGING" "$W/rootfs"

KVER="$(ls "$W/rootfs/usr/lib/modules")"

echo "=== rpms ==="
rm -rf "$W/image"
mkdir -p "$W/image/rpm" "$W/image/alt"
"$PODMAN" run --rm \
    -e RPM_RELEASE="${RPM_RELEASE:-0.local}" \
    -v "$HERE:/src:ro" -v "$W/rootfs:/rootfs:ro" -v "$W/image/rpm:/out" -v "$W/image/alt:/alt" \
    "${RPMBUILD_IMAGE:-quay.io/fedora/fedora:45}" \
    bash -c 'dnf -y -q install rpm-build >/dev/null && bash /src/rpm.sh /rootfs /out &&
        SPEC=kernel-image-ps5.spec bash /src/rpm.sh /rootfs /alt'

echo "=== pacman package ==="
# Arch has amd64 images only; the package holds no compiled code either.
mkdir -p "$W/image/pacman"
"$PODMAN" run --rm --platform linux/amd64 \
    -e RELEASE="${RPM_RELEASE:-0.local}" \
    -v "$HERE:/src:ro" -v "$W/rootfs:/rootfs:ro" -v "$W/image/pacman:/out" \
    "${PACMAN_IMAGE:-docker.io/library/archlinux:base}" \
    bash /src/pacman.sh /rootfs /out

echo "=== deb ==="
mkdir -p "$W/image/deb"
"$PODMAN" run --rm --platform linux/amd64 \
    -e RELEASE="${RPM_RELEASE:-0.local}" \
    -v "$HERE:/src:ro" -v "$W/rootfs:/rootfs:ro" -v "$W/image/deb:/out" \
    "${DEB_IMAGE:-docker.io/library/debian:trixie}" \
    bash /src/deb.sh /rootfs /out

echo "=== image $KERNEL_IMAGE:$KVER ==="
# A compiled tree given as STAGING: the commit OGC's tag names now.
if [ -n "${OGC_TAG:-}" ] && [ -z "$OGC_COMMIT" ]; then
    OGC_COMMIT="$(git ls-remote "${OGC_REPO:-https://github.com/OpenGamingCollective/linux.git}" \
        "refs/tags/$OGC_TAG" "refs/tags/$OGC_TAG^{}" | tail -n 1 | cut -f1)"
fi
REVISION="$(commit "$ROOT")"
PSBOOT_PS5_COMMIT="$(commit "$K")"
read -r _ LINUX_COMMIT < "$K/linux.rev"
"$PODMAN" build --platform linux/amd64 \
    -t "$KERNEL_IMAGE:$KVER" -t "$KERNEL_IMAGE:latest" \
    --label "org.opencontainers.image.version=$KVER" \
    ${REVISION:+--label "org.opencontainers.image.revision=$REVISION"} \
    ${PSBOOT_PS5_COMMIT:+--label "dev.psboot.images.psboot-ps5=$PSBOOT_PS5_COMMIT"} \
    --label "dev.psboot.images.linux-commit=$LINUX_COMMIT" \
    --label "dev.psboot.images.patches-ref=${PATCHES_REF:-$PATCHES_TAG}" \
    ${PATCHES_COMMIT:+--label "dev.psboot.images.patches-commit=$PATCHES_COMMIT"} \
    ${OGC_TAG:+--label "dev.psboot.images.ogc-tag=$OGC_TAG"} \
    ${OGC_COMMIT:+--label "dev.psboot.images.ogc-commit=$OGC_COMMIT"} \
    ${IMAGE_SOURCE:+--label "org.opencontainers.image.source=$IMAGE_SOURCE"} \
    -f "$HERE/Containerfile" "$W/image"
echo "$KVER" > "$W/VERSION"
