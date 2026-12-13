#!/bin/bash
# The linux-<platform> .deb from a kernel tree: repack.sh's output (the same files as the pacman package) or
# kernel/asahi's. Usage: deb.sh <rootfs> <out-dir>   Env: PLATFORM (default: ps5), RELEASE (default: 0.local)
set -euo pipefail

# Conflicts: Debian's kernel metapackages for the architecture.
case "${PLATFORM:=ps5}" in
    ps5)
        ARCH=amd64
        STOCK="linux-image-amd64, linux-image-cloud-amd64, linux-image-rt-amd64, linux-headers-amd64"
        ABOUT="with the PlayStation 5 patches, helpers and psboot"
        ;;
    asahi)
        ARCH=arm64
        STOCK="linux-image-arm64, linux-image-arm64-16k, linux-image-cloud-arm64, linux-image-rt-arm64"
        STOCK+=", linux-headers-arm64, linux-headers-arm64-16k"
        ABOUT="for Apple Silicon Macs: Asahi Linux's, with Fedora Asahi Remix's 16K config"
        ;;
    *) echo "deb.sh: no .deb for $PLATFORM" >&2; exit 1 ;;
esac

# shellcheck source=kernel/package.sh
. "$(dirname "$0")/package.sh"
R="$(cd "$1" && pwd)"
OUT="$(mkdir -p "$2" && cd "$2" && pwd)"

KVER="$(package_kver "$R")"
# "-" separates the Debian revision: 7.3.5-ogc3.ps5 -> 7.3.5+ogc3.ps5-1.
VERSION="${KVER//-/+}-${RELEASE:-0.local}"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
cp -a "$R/." "$T/"
rm -f "${DEPMOD_FILES[@]/#/$T/usr/lib/modules/$KVER/}"
mkdir "$T/DEBIAN"
if [ -d "$T/etc" ]; then
    (cd "$T" && find etc -type f | sort | sed 's#^#/#') > "$T/DEBIAN/conffiles"
fi
cat > "$T/DEBIAN/control" <<EOF
Package: linux-$PLATFORM
Version: $VERSION
Architecture: $ARCH
Maintainer: psboot
Section: kernel
Priority: optional
Protected: yes
Installed-Size: $(du -sk --exclude=DEBIAN "$T" | cut -f1)
Provides: linux-image, linux-image-$KVER
Conflicts: daemoncores-kernel, $STOCK
Description: Linux $KVER $ABOUT
EOF
dpkg-deb --root-owner-group -Zxz -b "$T" "$OUT/linux-${PLATFORM}_${VERSION}_$ARCH.deb"
