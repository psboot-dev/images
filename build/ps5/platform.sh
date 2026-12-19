# shellcheck shell=bash
# The PS5's layer: ps5-linux-image's helpers come with ps5-platform; psboot-ps5's files (boot files, commands, its
# and psboot's units) and the installer's runtime from build/ps5/fetch.sh; ps5/rootfs has this repository's own.

# shellcheck disable=SC2034 # read by build.sh
PLATFORM_FAMILIES=(rpm deb pacman alt)

# psboot_ps5_check <tree> <ref>: fails, on one line, when psboot-ps5's rootfs.tar (unpacked in <tree>/psboot-ps5) or
# psboot.tar (in <tree>/psboot) lacks what the image needs from it.
psboot_ps5_check() {
    local f lacks=() s=usr/lib/systemd/system
    for f in psboot-ps5/usr/lib/psboot/psboot.efi psboot-ps5/usr/lib/psboot/uboot-shim; do
        [ -s "$1/$f" ] || lacks+=("$f")
    done
    for f in psboot-ps5/usr/bin/ps5-install psboot-ps5/usr/libexec/ps5/psboot-ps5 psboot/usr/bin/psbootctl; do
        [ -x "$1/$f" ] || lacks+=("$f")
    done
    for f in ps5-warm-reboot.service psboot-ps5-blessed.service multi-user.target.wants/ps5-warm-reboot.service \
        multi-user.target.wants/psboot-ps5-blessed.service; do
        [ -f "$1/psboot-ps5/$s/$f" ] || lacks+=("psboot-ps5/$s/$f")
    done
    for f in psboot-bless.service psboot-health.service psboot-update.service \
        multi-user.target.wants/psboot-bless.service boot-complete.target.requires/psboot-health.service \
        multi-user.target.wants/psboot-update.service; do
        [ -f "$1/psboot/$s/$f" ] || lacks+=("psboot/$s/$f")
    done
    [ ${#lacks[@]} -eq 0 ] || { echo "$2 lacks ${lacks[*]}" >&2; exit 1; }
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
    { [ -s /ctx/ps5/fetched/psboot-ps5.ref ] && [ -s /ctx/ps5/fetched/runtime ]; } ||
        { echo "no build/ps5/fetched: run build/ps5/fetch.sh before the build" >&2; exit 1; }
    psboot_ps5_check /ctx/ps5/fetched "$(cat /ctx/ps5/fetched/psboot-ps5.ref)"
    # psbootctl and its units: psboot's package where the family has one.
    if declare -F psboot_package >/dev/null; then psboot_package; else cp -RP /ctx/ps5/fetched/psboot/. /; fi
    cp -RP /ctx/ps5/fetched/psboot-ps5/. /
    cp -RP /ctx/ps5/rootfs/. /
    install -D -m 0644 /ctx/ps5/fetched/runtime /usr/lib/ps5-install/runtime
    # Universal Blue's media automount would only find the M.2 root, and fails on an empty fstab.
    if [ -f /usr/lib/systemd/system/ublue-os-media-automount.service ]; then
        systemctl disable ublue-os-media-automount.service
    fi
    for c in mount umount; do
        command -v "$c" >/dev/null || { echo "ps5-install needs $c" >&2; exit 1; }
    done
}
