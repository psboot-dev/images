# shellcheck shell=bash
# The PS5's layer: ps5-linux-image's helpers come with ps5-platform; psboot-ps5's files (boot files, commands, its
# and psboot's units) and the installer's runtime from build/ps5/fetch.sh; ps5/rootfs has this repository's own.

# shellcheck disable=SC2034 # read by build.sh
PLATFORM_FAMILIES=(rpm deb pacman alt)

# ps5boot_check <tree> <ref>: fails, on one line, when psboot-ps5's rootfs.tar (unpacked in <tree>) lacks what the
# image needs from it.
ps5boot_check() {
    local f lacks=() s=usr/lib/systemd/system
    for f in usr/lib/ps5boot/psboot.efi usr/lib/ps5boot/uboot-shim; do
        [ -s "$1/$f" ] || lacks+=("/$f")
    done
    for f in usr/bin/psbootctl usr/bin/ps5-install usr/libexec/ps5/ps5boot; do
        [ -x "$1/$f" ] || lacks+=("/$f")
    done
    for f in psboot-bless.service psboot-health.service psboot-update.service ps5-warm-reboot.service \
        multi-user.target.wants/psboot-bless.service boot-complete.target.requires/psboot-health.service \
        multi-user.target.wants/psboot-update.service multi-user.target.wants/ps5-warm-reboot.service; do
        [ -f "$1/$s/$f" ] || lacks+=("/$s/$f")
    done
    grep -qs '^ExecStart=.*/usr/lib/ps5boot/psboot\.efi' "$1/$s"/psboot-update.service.d/*.conf ||
        lacks+=("a psboot-update.service drop-in for /usr/lib/ps5boot/psboot.efi")
    [ ${#lacks[@]} -eq 0 ] || { echo "rootfs.tar of $2 lacks ${lacks[*]}" >&2; exit 1; }
}

platform_setup() {
    # Stage-1 puts the Pro's GPU firmware in the initramfs, which needs amdgpu.
    # shellcheck disable=SC2034 # read by build.sh
    DRACUT_ARGS=(--add-drivers amdgpu)
    # shellcheck disable=SC2034
    INITRAMFS_FILES=("usr/lib/modules/$KVER/kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko.*")

    # The PS5 amdgpu patches write into the firmware buffer, read-only when
    # decompressed from .xz or .zst (Arch). Blobs are linked, so decompress all,
    # then swap.
    if cd /usr/lib/firmware/amdgpu 2>/dev/null; then
        for f in cyan_skillfish*.xz cyan_skillfish*.zst; do
            [ -e "$f" ] || continue
            case "$f" in
                *.xz) xz -dc "$(readlink -f "$f")" > "${f%.*}.new" ;;
                *) zstd -q -dc "$(readlink -f "$f")" > "${f%.*}.new" ;;
            esac
        done
        for f in cyan_skillfish*.xz cyan_skillfish*.zst; do
            [ -e "${f%.*}.new" ] || continue
            rm -f "$f"
            mv "${f%.*}.new" "${f%.*}"
        done
        cd /
    fi

    [ -f /usr/lib/systemd/system/ps5-stage-firmware.service ] ||
        { echo "no ps5-stage-firmware.service" >&2; exit 1; }
    [ -x /usr/libexec/ps5/ps5-bt-sync ] || { echo "no /usr/libexec/ps5/ps5-bt-sync" >&2; exit 1; }
    for c in findmnt lsblk blkid sfdisk partx resize2fs; do
        command -v "$c" >/dev/null || { echo "ps5-grow-root needs $c" >&2; exit 1; }
    done
    { [ -s /ctx/ps5/fetched/ps5boot.ref ] && [ -s /ctx/ps5/fetched/runtime ]; } ||
        { echo "no build/ps5/fetched: run build/ps5/fetch.sh before the build" >&2; exit 1; }
    ps5boot_check /ctx/ps5/fetched/ps5boot "$(cat /ctx/ps5/fetched/ps5boot.ref)"
    cp -RP /ctx/ps5/fetched/ps5boot/. /
    cp -RP /ctx/ps5/rootfs/. /
    install -D -m 0644 /ctx/ps5/fetched/runtime /usr/lib/ps5-install/runtime
    for c in e2fsck tune2fs resize2fs mount umount; do
        command -v "$c" >/dev/null || { echo "ps5-install needs $c" >&2; exit 1; }
    done
}
