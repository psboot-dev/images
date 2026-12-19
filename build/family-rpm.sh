# shellcheck shell=bash

# EL10 aarch64's devicetree kernel-install plugin fails without /boot/dtb on erase.
DEVICETREE_PLUGIN=/etc/kernel/install.d/10-devicetree.install

# without_devicetree_plugin <command...>: runs it with the plugin masked, unless the base has a file of that name;
# what the mask made goes again.
without_devicetree_plugin() {
    local dir made=()
    if [ -e "$DEVICETREE_PLUGIN" ] || [ -L "$DEVICETREE_PLUGIN" ]; then
        "$@"
        return
    fi
    dir="$(dirname "$DEVICETREE_PLUGIN")"
    [ -d "$dir" ] || made+=("$dir")
    [ -d "$(dirname "$dir")" ] || made+=("$(dirname "$dir")")
    mkdir -p "$dir"
    ln -s /dev/null "$DEVICETREE_PLUGIN"
    "$@"
    rm "$DEVICETREE_PLUGIN"
    [ ${#made[@]} -eq 0 ] || rmdir --ignore-fail-on-non-empty "${made[@]}"
}

install_kernel() {
    # Also drops what needs the stock kernel (akmods kmod-*).
    without_devicetree_plugin dnf -y --disablerepo='*' --setopt=protect_running_kernel=False \
        install --allowerasing /ctx-kernel/rpm/*.rpm

    local providers
    providers="$(rpm -q --whatprovides kernel-uname-r --qf '%{NAME}\n' | sort -u)"
    [ "$providers" = "kernel-$PLATFORM-core" ] ||
        { echo "kernel-uname-r is provided by: $providers" >&2; exit 1; }
}

# bootc's composefs backend installs systemd-boot, from the image, onto the ESP.
install_systemd_boot() {
    rpm -q systemd-boot-unsigned >/dev/null 2>&1 || dnf -y install systemd-boot-unsigned ||
        echo "::warning::no systemd-boot-unsigned: the composefs backend cannot install this image"
}

# `bootc install` makes no user.
ensure_first_user_setup() {
    rpm -q gdm gnome-initial-setup sddm plasma-login-manager plasma-setup || true
    if rpm -q gdm gnome-initial-setup >/dev/null 2>&1; then
        echo "first user: GDM runs gnome-initial-setup"
        return
    fi
    if rpm -q plasma-setup >/dev/null 2>&1 &&
        systemctl -q is-enabled plasma-setup.service 2>/dev/null &&
        [ -z "${PLASMA_SETUP_HIDDEN:-}" ]; then
        echo "first user: plasma-setup"
        return
    fi
    # EL10's initial-setup is in EPEL.
    if ! rpm -q initial-setup >/dev/null 2>&1 && ! rpm -q epel-release >/dev/null 2>&1 &&
        ! dnf -q repoquery --available initial-setup | grep -q .; then
        install_epel
    fi
    # initial-setup's GUI needs the default.target link in /etc.
    if [ "$(systemctl get-default)" = graphical.target ] &&
        [ -e /etc/systemd/system/display-manager.service ]; then
        echo "first user: Anaconda initial-setup, GUI first"
        # A base may bring its own GUI backend (the KDE spin's -plasma); they conflict with each other.
        if ! rpm -q --whatprovides 'firstboot(gui-backend)' >/dev/null 2>&1; then
            # The enterprise-cosmic copr runs it in cosmic-comp.
            if ! rpm -q cosmic-comp >/dev/null 2>&1 || ! dnf -y install initial-setup-gui-wayland-cosmic; then
                dnf -y install initial-setup-gui-wayland-generic
            fi
        fi
        systemctl set-default graphical.target
        install_initial_setup_text_fallback
    else
        echo "first user: Anaconda initial-setup, text mode"
        rpm -q initial-setup >/dev/null 2>&1 || dnf -y install initial-setup
    fi
    # In /etc, so it can disable itself.
    systemctl enable initial-setup.service
}

# epel-release recommends selinux-policy-extra, whose -targeted-extra puts modules in /var/lib/selinux. A bootc
# base keeps its store in /etc/selinux (rpm-ostree's store-root), so they never reach the policy: a dead copy.
install_epel() {
    dnf -y install --exclude='selinux-policy-*extra' epel-release
}

install_initial_setup_text_fallback() {
    local unit=/usr/lib/systemd/system/initial-setup.service cmd
    cmd="$(sed -n 's#^ExecStart=\(.*\)/usr/libexec/initial-setup/run-initial-setup$#\1/usr/libexec/psboot/run-initial-setup#p' "$unit")"
    if [ -z "$cmd" ]; then
        echo "initial-setup.service: no ExecStart running run-initial-setup" >&2
        return 1
    fi
    install -D -m 0755 /ctx/initial-setup/run-initial-setup \
        /usr/libexec/psboot/run-initial-setup
    mkdir -p /usr/lib/systemd/system/initial-setup.service.d
    printf '[Service]\nExecStart=\nExecStart=%s\n' "$cmd" \
        > /usr/lib/systemd/system/initial-setup.service.d/10-psboot-text-fallback.conf
}

kernel_files() { rpm -ql "kernel-$PLATFORM-core"; }

clean_package_manager() {
    rm -rf /var/cache/dnf /var/cache/libdnf5 /var/lib/dnf /var/log/dnf*.log /var/log/hawkey.log
}

# psboot's own part, psbootctl and its units (enabled), as psboot's package from its COPR at the release in
# psboot.copr (the bump workflow moves it); the platform puts its psboot in /usr/lib/psboot. Not psboot-images, whose
# psboot.efi is the generic one: psboot-update.service would put it on the ESP over the platform's. The repository
# stays, for psboot alone.
psboot_package() {
    local copr version chroot
    read -r copr version < /ctx/psboot.copr
    chroot="fedora-$(rpm -E '%{?fedora}')"
    [ "$chroot" != fedora- ] || chroot="epel-$(rpm -E '%{?rhel}')"
    cat > /etc/yum.repos.d/psboot-copr.repo <<EOF
[copr:copr.fedorainfracloud.org:${copr%/*}:${copr#*/}]
name=psboot copr
baseurl=https://download.copr.fedorainfracloud.org/results/$copr/$chroot-\$basearch/
gpgcheck=1
gpgkey=https://download.copr.fedorainfracloud.org/results/$copr/pubkey.gpg
includepkgs=psboot
EOF
    dnf -y --setopt=install_weak_deps=False install "psboot-$version"
    systemctl enable psboot-bless.service psboot-health.service psboot-update.service
}
