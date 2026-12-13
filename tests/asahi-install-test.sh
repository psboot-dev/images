#!/bin/bash
# An asahi image installed as psboot's installer installs it on a Mac: ext4 on ostree, through the arm64 runtime's
# method, onto a partition of a loop disk that stands in for the Mac's (Apple APFS partitions before and after it,
# and psboot's ESP, which the method is never given). The other partitions' bytes stay as they were; composefs,
# which needs an ESP, is refused before anything is written; the root gets its file system and label, a boot entry
# in its /boot with root=LABEL= and the image's kernel, and follows the registry's image.
# Usage: sudo tests/asahi-install-test.sh <runtime: ghcr.io/<owner>/ps5-install-runtime@sha256:...> <image>
set -euo pipefail
RUNTIME="$1"
IMAGE="$2"
LABEL=asahiroot
APFS=7C3457EF-0000-11AA-AA11-00306543ECAC
W="$(mktemp -d)"
LOOP=
cleanup() {
    set +e
    mountpoint -q "$W/m" && umount "$W/m"
    [ -n "$LOOP" ] && losetup -d "$LOOP"
    rm -rf "$W"
}
trap cleanup EXIT
mkdir "$W/m" "$W/rt"

podman artifact pull "$RUNTIME" </dev/null
podman artifact extract "$RUNTIME" "$W" </dev/null
tar --zstd -xpf "$W/runtime.tar.zst" -C "$W/rt"
rm "$W/runtime.tar.zst"
mkdir -p "$W/rt/run/udev"
rm -f "$W/rt/etc/resolv.conf"
cp -L /etc/resolv.conf "$W/rt/etc/resolv.conf"
CONTRACT="$(chroot "$W/rt" /usr/libexec/psboot-install/method contract)"

# A Mac's disk: macOS's APFS container, psboot's ESP (with its files), the free space psboot's installer makes the
# root in, the recovery's APFS container at the end.
truncate -s 24G "$W/disk.img"
sfdisk --quiet "$W/disk.img" <<EOF
label: gpt
size=64MiB, type=$APFS, name="Apple APFS"
size=512MiB, type=uefi, name="psboot"
size=16GiB, type=linux, name="$LABEL"
size=64MiB, type=$APFS, name="Apple APFS recovery"
EOF
LOOP="$(losetup -P --show -f "$W/disk.img")"
udevadm settle 2>/dev/null || sleep 1
PART="${LOOP}p3"
head -c 64M /dev/urandom >"${LOOP}p1"
head -c 64M /dev/urandom >"${LOOP}p4"
mkfs.vfat -F 32 -n PSBOOT "${LOOP}p2" >/dev/null
mount "${LOOP}p2" "$W/m"
mkdir -p "$W/m/EFI/BOOT" "$W/m/m1n1"
head -c 1M /dev/urandom >"$W/m/EFI/BOOT/BOOTAA64.EFI"
head -c 1M /dev/urandom >"$W/m/m1n1/boot.bin"
umount "$W/m"
# All but the root: the GPT at both ends and the other partitions, byte for byte.
others() {
    sfdisk --dump "$LOOP"
    dd if="$LOOP" bs=1M count=1 status=none | sha256sum
    dd if="$LOOP" bs=1M skip=$(($(blockdev --getsize64 "$LOOP") / 1048576 - 1)) status=none | sha256sum
    sha256sum "${LOOP}p1" "${LOOP}p2" "${LOOP}p4"
}
others >"$W/before"

# The runtime's method, chrooted with psboot-install's mounts and environment (crates/psboot-install's runtime.rs).
method() {
    # shellcheck disable=SC2016 # the namespace's shell expands them
    unshare --mount --propagation private bash -euo pipefail -c '
        rt="$1" contract="$2"
        shift 2
        mount --bind "$rt" "$rt"
        mount --bind /dev "$rt/dev"
        mount -t tmpfs tmpfs "$rt/dev/shm"
        mount -t proc proc "$rt/proc"
        mount -t sysfs sysfs "$rt/sys"
        mount -t cgroup2 cgroup2 "$rt/sys/fs/cgroup"
        mount -t tmpfs tmpfs "$rt/tmp"
        mount --bind /run/udev "$rt/run/udev"
        code=0
        chroot "$rt" env -i PATH=/usr/sbin:/usr/bin HOME=/root TERM=dumb LANG=C.UTF-8 METHOD_CONTRACT="$contract" \
            /usr/libexec/psboot-install/method "$@" || code=$?
        umount -R "$rt"
        exit "$code"
    ' method "$W/rt" "$CONTRACT" "$@" </dev/null
}

# The installer's part. Once psboot's installer command for the Mac is published, it goes here: it makes the
# partition in free space, runs the method in the list's runtime as method() does, and labels the root last (as
# psboot-install's FS_IOC_SETFSLABEL). Until then, the method straight, and e2label.
install_root() {
    method install --image "$IMAGE" --part "$PART" --filesystem ext4 --backend "$1" --label "$LABEL" &&
        e2label "$PART" "$LABEL"
}

# composefs, without an ESP: refused, nothing written.
if install_root composefs 2>&1 | tee "$W/refused.log"; then exit 1; fi
grep -q 'none was given (--esp)' "$W/refused.log"
[ -z "$(blkid -p -o value -s TYPE "$PART")" ]
others | diff "$W/before" -

install_root ostree
udevadm settle 2>/dev/null || sleep 1
others | diff "$W/before" -
[ "$(blkid -p -o value -s TYPE "$PART")" = ext4 ]
[ "$(blkid -p -o value -s LABEL "$PART")" = "$LABEL" ]
mount "$PART" "$W/m"
entries=("$W"/m/boot/loader/entries/*.conf)
[ ${#entries[@]} = 1 ] && [ -f "${entries[0]}" ]
entry="$(cat "${entries[0]}")"
echo "$entry"
grep -q "^options .*root=LABEL=$LABEL " <<<"$entry"
# The image's kernel and initramfs, found as psboot finds an entry's files: in the root's /boot, else the root.
at() {
    local p="${1#/}"
    if [ -f "$W/m/boot/$p" ]; then echo "$W/m/boot/$p"; else echo "$W/m/$p"; fi
}
deploy="$(echo "$W"/m/ostree/deploy/*/deploy/*.0)"
modules=("$deploy"/usr/lib/modules/*/vmlinuz)
[ ${#modules[@]} = 1 ]
echo "kernel ${modules[0]#"$deploy"}"
cmp "$(at "$(sed -n 's/^linux  *//p' <<<"$entry")")" "${modules[0]}"
cmp "$(at "$(sed -n 's/^initrd  *//p' <<<"$entry")")" "${modules[0]%/vmlinuz}/initramfs.img"
# What the root follows: the registry's image.
cat "$deploy.origin"
ref="$(sed -nE 's/^container-image-reference *= *//p' "$deploy.origin")"
case "$ref" in
ostree-unverified-registry:"$IMAGE" | ostree-unverified-image:docker://"$IMAGE" | ostree-unverified-image:registry:"$IMAGE") ;;
*) echo "the root follows $ref, not $IMAGE"; exit 1 ;;
esac
umount "$W/m"
echo "=== an asahi image on ext4 on ostree, beside a Mac's partitions, ok ==="
