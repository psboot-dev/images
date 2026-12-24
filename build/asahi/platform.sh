# shellcheck shell=bash
# Apple Silicon Macs: what Fedora Asahi Remix adds for the hardware, from the base's repositories (EL: EPEL and
# CentOS Hyperscale's Asahi repository; Debian: its backports). update-m1n1 makes the ESP's m1n1/boot.bin of
# psboot-asahi's m1n1, U-Boot and device trees.

# shellcheck disable=SC2034 # read by build.sh
PLATFORM_FAMILIES=(rpm deb)

# CentOS Hyperscale SIG's Asahi packages for EL (CentOS Stream, AlmaLinux), for the build only.
el_asahi_repo() {
    rpm -q epel-release >/dev/null 2>&1 || install_epel
    cat > /etc/yum.repos.d/hyperscale-asahi.repo <<EOF
[hyperscale-asahi]
name=CentOS Hyperscale Asahi
baseurl=https://mirror.stream.centos.org/SIGs/${VERSION_ID%%.*}-stream/hyperscale/\$basearch/packages-asahi/
gpgcheck=1
gpgkey=https://www.centos.org/keys/RPM-GPG-KEY-CentOS-SIG-HyperScale
includepkgs=asahi-scripts dracut-asahi linux-firmware-vendor asahi-battery update-m1n1 m1n1 asahi-fwupdate asahi-platform-metapackage*
EOF
}

# KERNEL's repository's kernel-16k packages: those the image takes, and the rest (kernel-16k-devel) to install later.
KERNEL_16K="kernel-16k*"

# The SIG's copr, kept in the image: Mesa with the Asahi GPU driver (EL's has none), and for KERNEL=hyperscale its
# kernel-16k. Only what the current builds make: older builds' va, vdpau and xatracker drivers are still there and
# want their own mesa-filesystem. el_asahi_copr [mesa]: with Mesa.
el_asahi_copr() {
    local pkgs=
    [ -z "${1:-}" ] || pkgs="mesa-dri-drivers mesa-filesystem mesa-libEGL* mesa-libGL* mesa-libgbm* mesa-vulkan-drivers"
    [ "${KERNEL:-}" != hyperscale ] || pkgs+=" $KERNEL_16K"
    if [ -z "$pkgs" ]; then
        rm -f /etc/yum.repos.d/hyperscale-asahi-copr.repo
        return
    fi
    cat > /etc/yum.repos.d/hyperscale-asahi-copr.repo <<EOF
[copr:copr.fedorainfracloud.org:group_centoshyperscale:asahi]
name=CentOS Hyperscale Asahi copr
baseurl=https://download.copr.fedorainfracloud.org/results/@centoshyperscale/asahi/epel-${VERSION_ID%%.*}-\$basearch/
gpgcheck=1
gpgkey=https://download.copr.fedorainfracloud.org/results/@centoshyperscale/asahi/pubkey.gpg
priority=50
includepkgs=${pkgs# }
EOF
}

# Fedora Asahi Remix's coprs, kept in the image as the remix has them, for its kernel-16k and its platform
# metapackage only.
fedora_asahi_copr() {
    cat > /etc/yum.repos.d/fedora-asahi-copr.repo <<EOF
[copr:copr.fedorainfracloud.org:group_asahi:kernel]
name=Fedora Asahi Remix kernel copr
baseurl=https://download.copr.fedorainfracloud.org/results/@asahi/kernel/fedora-\$releasever-\$basearch/
gpgcheck=1
gpgkey=https://download.copr.fedorainfracloud.org/results/@asahi/kernel/pubkey.gpg
includepkgs=$KERNEL_16K

[copr:copr.fedorainfracloud.org:group_asahi:fedora-remix-scripts]
name=Fedora Asahi Remix scripts copr
baseurl=https://download.copr.fedorainfracloud.org/results/@asahi/fedora-remix-scripts/fedora-\$releasever-\$basearch/
gpgcheck=1
gpgkey=https://download.copr.fedorainfracloud.org/results/@asahi/fedora-remix-scripts/pubkey.gpg
includepkgs=asahi-platform-metapackage*
EOF
}

# Mesa upgraded from the copr if the base has it; the copr keeps no Mesa if that fails.
el_asahi_mesa() {
    local mesa
    el_asahi_copr mesa
    mapfile -t mesa < <(rpm -qa --qf '%{NAME}\n' 'mesa-*')
    [ ${#mesa[@]} -eq 0 ] || dnf -y upgrade "${mesa[@]}" || {
        echo "::warning::the copr's Mesa does not install on ${ID:-} ${VERSION_ID:-}"
        el_asahi_copr
    }
}

# KERNEL (images.json) names the distribution's own Apple Silicon kernel, kernel-16k, which the image takes in place
# of the base's kernel and of asahi-kernel's: fedora-asahi = Fedora Asahi Remix's @asahi/kernel copr, hyperscale =
# the CentOS Hyperscale SIG's @centoshyperscale/asahi copr. Bases with none (Debian) take asahi-kernel's.
case ${KERNEL:-} in
fedora-asahi | hyperscale)
    install_kernel() {
        local old pkgs providers config o mod
        . /etc/os-release
        if [ "$KERNEL" = hyperscale ]; then el_asahi_copr; else fedora_asahi_copr; fi
        # kernel-devel too: it is the base kernel's, and asahi-platform-metapackage conflicts with it.
        mapfile -t old < <(rpm -qa --qf '%{NAME}\n' 'kernel*' |
            grep -Ex 'kernel(-64k)?(-core|-devel|-modules(-[a-z]+)?|-uki-virt(-addons)?)?' || true)
        pkgs=(kernel-16k)
        [[ " ${old[*]} " != *-modules-extra\ * ]] || pkgs+=(kernel-16k-modules-extra)
        without_devicetree_plugin dnf -y install "${pkgs[@]}"
        [ ${#old[@]} -eq 0 ] || without_devicetree_plugin dnf -y --setopt=protect_running_kernel=False remove "${old[@]}"
        providers="$(rpm -q --whatprovides kernel-uname-r --qf '%{NAME}\n' | sort -u)"
        [ "$providers" = kernel-16k-core ] ||
            { echo "kernel-uname-r is provided by: $providers" >&2; exit 1; }
        # What the Macs and psboot-asahi need, as kernel/asahi/asahi.config has it, and what rhel values once turned
        # off under the SIG's own Apple options: the keyboards and trackpads (M1 SPI, M2 and later MTP), USB-C, the
        # RTC, Wi-Fi, composefs. OPTION:module is built in, or that module is in the packages installed here (rhel
        # splits modules over five); without the speakers' driver (macaudio) the image still boots.
        config="$(kernel_files | grep '^/usr/lib/modules/[^/]*/config$')"
        for o in ARCH_APPLE=y ARM64_16K_PAGES=y EFI_ZBOOT=y KEXEC_FILE=y NVME_APPLE:nvme-apple DRM_ASAHI:asahi \
            APPLE_DOCKCHANNEL:apple-dockchannel HID_DOCKCHANNEL:dockchannel-hid APPLE_RTKIT_HELPER:apple-rtkit-helper \
            SPI_APPLE:spi-apple SPI_HID_APPLE_OF:spi-hid-apple-of USB_DWC3_APPLE:dwc3-apple TYPEC_TPS6598X:tps6598x \
            SPMI_APPLE:spmi-apple-controller NVMEM_APPLE_SPMI:apple_nvmem_spmi RTC_DRV_MACSMC:rtc-macsmc \
            BRCMFMAC:brcmfmac EROFS_FS:erofs OVERLAY_FS:overlay; do
            case $o in
                *=*) grep -qx "CONFIG_$o" "$config" || { echo "kernel-16k's $config: no CONFIG_$o" >&2; exit 1; } ;;
                *)
                    mod="${o#*:}" o="${o%%:*}"
                    grep -qx "CONFIG_$o=y" "$config" && continue
                    grep -qx "CONFIG_$o=m" "$config" || { echo "kernel-16k's $config: no CONFIG_$o" >&2; exit 1; }
                    find "${config%/config}" -name "$mod.ko*" | grep -q . ||
                        { echo "CONFIG_$o=m, and no $mod.ko in the kernel-16k packages installed" >&2; exit 1; } ;;
            esac
        done
        grep -q '^CONFIG_SND_SOC_APPLE_MACAUDIO=[ym]$' "$config" ||
            echo "::warning::kernel-16k has no CONFIG_SND_SOC_APPLE_MACAUDIO: no speakers"
    }
    # Their kernel packages list /lib/modules.
    kernel_files() { rpm -ql kernel-16k-core | sed 's#^/lib/modules/#/usr/lib/modules/#'; }
    ;;
esac

# Displays on USB-C, off until asahi-fairydust.service is enabled: fairydust/build.sh's module for the repository's
# kernel-16k. What it is built with goes again; an image without the module is an image all the same.
fairydust() {
    local before added
    before="$(rpm -qa --qf '%{NAME}.%{ARCH}\n' | sort -u)"
    if dnf -y --setopt=install_weak_deps=False install gcc make elfutils-libelf-devel \
        "kernel-16k-devel-$(rpm -q --qf '%{VERSION}-%{RELEASE}' kernel-16k-core)" &&
        /ctx/asahi/fairydust/build.sh "$KVER"; then
        install -m 0644 /ctx/asahi/fairydust/asahi-fairydust.service /usr/lib/systemd/system/
    else
        echo "::warning::no fairydust module for $KVER: no displays on USB-C"
    fi
    mapfile -t added < <(rpm -qa --qf '%{NAME}.%{ARCH}\n' | sort -u | comm -13 <(echo "$before") - | grep -v '^gpg-pubkey')
    [ ${#added[@]} -eq 0 ] || rpm -e "${added[@]}"
}

# psboot_asahi_files <dir> <name>...: those files of psboot-asahi's artifact at psboot-asahi.rev's commit
# (ghcr.io/<owner>/psboot-asahi, by the manifest digest on the file's second line, each file checked against its
# digest) in <dir>. A name with * takes the files it matches, if any.
psboot_asahi_files() {
    local dir=$1 url rev pin owner repo token manifest n f digest found titles
    shift
    { read -r url rev; read -r pin || true; } < /ctx/asahi/psboot-asahi.rev
    [[ "${pin:-}" =~ ^sha256:[0-9a-f]{64}$ ]] ||
        { echo "psboot-asahi.rev: no sha256:<digest> on its second line" >&2; exit 1; }
    owner="${url#https://github.com/}"
    owner="${owner%%/*}"
    repo="${owner,,}/psboot-asahi"
    token="$(curl -fsSL "https://ghcr.io/token?scope=repository:$repo:pull" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
    mkdir -p "$dir"
    curl -fsSL -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
        -o /tmp/psboot-asahi.json "https://ghcr.io/v2/$repo/manifests/$pin"
    echo "${pin#sha256:}  /tmp/psboot-asahi.json" | sha256sum -c --quiet
    manifest="$(cat /tmp/psboot-asahi.json)"
    rm /tmp/psboot-asahi.json
    mapfile -t titles < <(grep -o '"org.opencontainers.image.title":"[^"/]*"' <<<"$manifest" | cut -d'"' -f4)
    for n in "$@"; do
        found=
        for f in "${titles[@]}"; do
            # shellcheck disable=SC2053 # n is a pattern
            [[ $f == $n && $f != .* ]] || continue
            found=1
            # Each layer's digest comes before its title.
            digest="$(sed 's/"digest":/\n/g' <<<"$manifest" | grep -F "\"org.opencontainers.image.title\":\"$f\"" |
                grep -o '^"sha256:[0-9a-f]\{64\}"' | tr -d '"')"
            curl -fsSL -H "Authorization: Bearer $token" -o "$dir/$f" "https://ghcr.io/v2/$repo/blobs/$digest"
            echo "${digest#sha256:}  $dir/$f" | sha256sum -c --quiet
        done
        [ -n "$found" ] || [[ $n == *'*'* ]] || { echo "no $n in $repo:${rev::12}" >&2; exit 1; }
    done
}

# psboot_asahi_boot <dir>: psboot-asahi's m1n1, U-Boot and device trees there, and update-m1n1 set to take them. A
# psboot-asahi.rev from before its dtbs.bin: the image's own trees, without a display on USB-C.
psboot_asahi_boot() {
    local conf dtbs="/usr/lib/modules/*/dtb/apple/t6*.dtb /usr/lib/modules/*/dtb/apple/t81*.dtb"
    psboot_asahi_files "$1" m1n1.bin u-boot-nodtb.bin "dtbs.bin*"
    [ ! -f "$1/dtbs.bin" ] || dtbs="$1/dtbs.bin"
    # The distribution's update-m1n1 names its settings file (Fedora: /etc/sysconfig).
    conf="$(grep -o '/etc/[a-z]*/update-m1n1' "$(command -v update-m1n1)" | sort -u)"
    # update-m1n1 before asahi-scripts 20261205 stores U-Boot's mtime, and gzip fails on /usr's mtime of 0.
    cat > "$conf" <<EOF
M1N1=$1/m1n1.bin
U_BOOT=$1/u-boot-nodtb.bin
DTBS="$dtbs"
export GZIP=-n
EOF
}

rpm_packages() {
    local p
    # The Atomic Desktops SIG's remix is ID=fedora-remix.
    case ${ID:-} in
        fedora | fedora-remix) ;;
        *) el_asahi_repo; el_asahi_mesa ;;
    esac
    # The distribution's own list of what a Mac needs (firmware updates, ALSA UCM, audio; Fedora's also Touch Bar and
    # Mesa's driconf); it conflicts with every kernel but kernel-16k. The SIG's needs update-m1n1, which AlmaLinux 10.3's
    # EPEL can't install.
    case ${KERNEL:-} in
        fedora-asahi) dnf -y install asahi-platform-metapackage ;;
        hyperscale) dnf -y install asahi-platform-metapackage ||
            echo "::warning::asahi-platform-metapackage does not install on ${ID:-} ${VERSION_ID:-}" ;;
    esac
    # dracut-asahi: the ESP's firmware (Wi-Fi, Bluetooth, trackpad; the Asahi installer put it there) in the
    # initramfs. speakersafetyd: the kernel keeps the speakers quiet without it.
    dnf -y install dracut-asahi speakersafetyd || { echo "no dracut-asahi or speakersafetyd for ${ID:-} ${VERSION_ID:-}" \
        "(EL: EPEL, Hyperscale's packages-asahi for ${VERSION_ID%%.*}-stream)" >&2; exit 1; }
    # Audio DSP profiles, Touch Bar, charge limit.
    for p in asahi-audio tiny-dfr asahi-battery; do
        dnf -y install "$p" || echo "::warning::$p does not install on ${ID:-} ${VERSION_ID:-}"
    done
    if dnf -y install update-m1n1; then
        psboot_asahi_boot /usr/lib/psboot-asahi
    else
        echo "::warning::update-m1n1 does not install on ${ID:-} ${VERSION_ID:-}"
    fi
    rm -f /etc/yum.repos.d/hyperscale-asahi.repo
    psboot_package
    psboot_asahi_files /usr/lib/psboot psboot.efi "*.psb"
}

# Mesa has the Asahi GPU driver from backports on (trixie's has none): pinned there for a desktop layered on later,
# upgraded if the base has it. The build fails when apt's libgl1-mesa-dri lacks the driver.
deb_mesa() {
    local d mesa
    # Backports are 100 and lose to the release's 500; at 500 too the newer version, theirs, wins (never a downgrade).
    cat > /etc/apt/preferences.d/psboot-asahi-mesa <<EOF
Package: src:mesa
Pin: release n=${VERSION_CODENAME:-}-backports
Pin-Priority: 500
EOF
    apt-get update || echo "::warning::apt-get update failed; checking what it fetched"
    d="$(mktemp -d)"
    if ! (cd "$d" && apt-get download libgl1-mesa-dri) ||
       ! dpkg-deb -c "$d"/*.deb | grep '/dri/asahi_dri\.so\( -> \|$\)' >/dev/null; then
        echo "libgl1-mesa-dri $(apt-cache policy libgl1-mesa-dri | sed -n 's/^ *Candidate: //p') has no asahi_dri.so:" \
            "is ${VERSION_CODENAME:-}-backports' Mesa there and pinned?" >&2
        exit 1
    fi
    rm -rf "$d"
    mapfile -t mesa < <(dpkg-query -W -f '${db:Status-Abbrev} ${source:Package} ${binary:Package}\n' |
        awk '$1 == "ii" && $2 == "mesa" { print $3 }')
    [ ${#mesa[@]} -eq 0 ] || apt-get install -y --no-install-recommends "${mesa[@]}"
}

# Debian's asahi-scripts has dracut-asahi's module, asahi-battery's charge limit and update-m1n1; the module since
# 20250713, which trixie has in backports only (debian-bootc enables them).
deb_packages() {
    local p
    deb_mesa
    # asahi-platform: Debian's list of what a Mac needs (m1n1, U-Boot, firmware extraction, audio).
    apt_install "asahi-scripts/${VERSION_CODENAME:-}-backports" speakersafetyd asahi-platform ||
        apt_install asahi-scripts speakersafetyd asahi-platform
    [ -f /usr/lib/dracut/modules.d/99asahi-firmware/module-setup.sh ] ||
        { echo "asahi-scripts $(dpkg-query -W -f '${Version}' asahi-scripts) has no dracut module" >&2; exit 1; }
    for p in asahi-audio tiny-dfr; do
        apt_install "$p" || echo "::warning::$p does not install on ${ID:-} ${VERSION_ID:-}"
    done
    psboot_asahi_boot /usr/lib/psboot-asahi
}

platform_setup() {
    . /etc/os-release
    # Before asahi-platform-metapackage, which conflicts with a kernel-devel.
    case ${KERNEL:-} in fedora-asahi | hyperscale) fairydust ;; esac
    "${FAMILY}_packages"
    systemctl enable speakersafetyd.service
    # dracut-asahi mounts the firmware here.
    mkdir -p /usr/lib/firmware/vendor
    # Debian with no Mesa: deb_mesa checked that apt's has the driver.
    compgen -G '/usr/lib64/dri/asahi_dri.so' >/dev/null || compgen -G '/usr/lib/*/dri/asahi_dri.so' >/dev/null ||
        { [ "$FAMILY" = deb ] && ! dpkg -s libgl1-mesa-dri >/dev/null 2>&1; } ||
        echo "::warning::no Asahi GPU driver in Mesa: software rendering"

    # shellcheck disable=SC2034 # read by build.sh
    DRACUT_ARGS=()
    # shellcheck disable=SC2034
    INITRAMFS_FILES=(usr/share/asahi-scripts/functions.sh)
    grep -q '/nvme-apple\.ko$' "/usr/lib/modules/$KVER/modules.builtin" 2>/dev/null ||
        INITRAMFS_FILES+=("usr/lib/modules/$KVER/kernel/drivers/nvme/host/nvme-apple.ko.*")
}
