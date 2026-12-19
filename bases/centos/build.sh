#!/bin/bash
# One step of the Containerfile's stages: hyperscale, desktop, gnome or kde. Each leaves what a bootc image has
# nowhere else out (/run and /tmp are tmpfs in the RUN): the kernel's files in /boot, logs, caches, dnf's state and
# the machine's random seed.
set -euxo pipefail

# A mirror that gives under 50 kB/s for 15 s is left for the next one: dnf's own limit (1 kB/s for 30 s) let one
# EPEL mirror hold a KDE install for over ten minutes on its last package.
dnf() { command dnf --setopt=timeout=15 --setopt=minrate=50000 "$@"; }

case $1 in
    # The CentOS Hyperscale SIG's repositories, spin release and kernel.
    hyperscale)
        dnf -y install dnf-plugins-core epel-release centos-release-hyperscale centos-release-hyperscale-spin \
            centos-release-hyperscale-experimental centos-release-hyperscale-kernel
        dnf config-manager --set-enabled crb
        dnf -y swap centos-stream-release centos-stream-spin-hyperscale-release
        old="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n')"
        dnf -y distro-sync
        # One kernel: the Hyperscale one.
        new="$(rpm -q kernel-core --qf '%{BUILDTIME} %{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -n | tail -n 1 | cut -d' ' -f2)"
        stale="$(rpm -qa 'kernel*' | grep -F "$old" || true)"
        # shellcheck disable=SC2086 # one package per word
        [ "$new" = "$old" ] || [ -z "$stale" ] || dnf -y remove --setopt=protect_running_kernel=False $stale
        kver="$(ls /usr/lib/modules)"
        [ "$(echo "$kver" | wc -l)" = 1 ]
        [ -f "/usr/lib/modules/$kver/initramfs.img" ] ||
            dracut --no-hostonly --reproducible --kver "$kver" -f "/usr/lib/modules/$kver/initramfs.img"
        ;;
    # The desktops as the Hyperscale spin's KIWI descriptions build them (releng/kiwi-descriptions, c10s,
    # components/desktop-environments.xml): DesktopCommon, then GNOME-Desktop or KDE-Desktop. EL 10 has no
    # gnome-apps group, and desktop-accessibility is EPEL's, which plain CentOS goes without.
    desktop)
        groups=(@internet-browser @input-methods @fonts @multimedia @networkmanager-submodules @hardware-support
            @print-client @guest-desktop-agents @standard)
        ! rpm -q epel-release >/dev/null || groups+=(@desktop-accessibility)
        dnf -y install centos-backgrounds mesa-dri-drivers mesa-vulkan-drivers plymouth-system-theme "${groups[@]}"
        systemctl set-default graphical.target
        ;;
    gnome)
        dnf -y install @gnome-desktop @workstation-product
        systemctl enable gdm
        ;;
    # KDE is in EPEL.
    kde)
        rpm -q epel-release >/dev/null || dnf -y install dnf-plugins-core epel-release
        dnf config-manager --set-enabled crb
        # okular and neochat are still EPEL 10.3 builds on Qt 6.10's private API (CS10 has Qt 6.11).
        dnf -y install --exclude=gnome-disk-utility,system-config-printer,okular,neochat \
            @kde-desktop @kde-apps @kde-media @kde-spin-initial-setup fuse3
        for dm in plasmalogin sddm; do
            if [ -e "/usr/lib/systemd/system/$dm.service" ]; then systemctl enable "$dm"; break; fi
        done
        ;;
    *) echo "no step $1" >&2; exit 1 ;;
esac

dnf clean all
# shellcheck disable=SC2115 # /boot itself stays
rm -rf /boot/* /var/lib/dnf /var/lib/systemd/random-seed /var/lib/systemd/catalog/database
find /var/log /var/cache -path /var/cache/dnf -prune -o -type f -exec rm -f {} +
