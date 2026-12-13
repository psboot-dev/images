# ps5-platform conflicts with every other kernel, so dnf never pulls the stock one back in.

%global debug_package %{nil}
%global _build_id_links none
%global __spec_install_post %{nil}
%global __os_install_post %{nil}
%global _binary_payload w6T0.zstdio
# No %changelog: the build date is the packages' date, not a changelog entry's.
%global source_date_epoch_from_changelog 0

Name:           kernel-ps5
Version:        %{kversion}
Release:        %{krelease}
Summary:        PS5 Linux kernel %{kver}
License:        GPL-2.0-only
URL:            https://github.com/ps5-linux/ps5-linux-patches
AutoReqProv:    no
Requires:       kernel-ps5-core = %{version}-%{release}
Requires:       kernel-ps5-modules = %{version}-%{release}

%description
Linux kernel %{kver} with the PlayStation 5 patches from ps5-linux-patches.
This package pulls in the kernel and its modules.

%package core
Summary:        PS5 Linux kernel image %{kver}
AutoReqProv:    no
Provides:       kernel = %{version}
Provides:       kernel-core = %{version}
Provides:       kernel-uname-r = %{kver}
Provides:       kernel-core-uname-r = %{kver}
Requires:       kernel-ps5-modules = %{version}-%{release}

%description core
The kernel image, config and System.map for %{kver}.

%package modules
Summary:        Kernel modules for the PS5 Linux kernel %{kver}
AutoReqProv:    no
Provides:       kernel-modules = %{version}
Provides:       kernel-modules-core = %{version}
Provides:       kernel-modules-uname-r = %{kver}
Provides:       kernel-modules-core-uname-r = %{kver}
Requires:       kernel-ps5-core = %{version}-%{release}

%description modules
All kernel modules for %{kver}, including the out-of-tree IW620 wifi
driver. Fedora splits modules into -core, -modules and -extra by module
lists; this kernel has one module set, so one package provides all names.

%package -n ps5-platform
Summary:        PS5 platform pin and helpers
# The ps5-linux-image helpers carry no license statement.
License:        LicenseRef-Not-Stated
AutoReqProv:    no
Requires:       kernel-ps5 = %{version}-%{release}
# Plain "Conflicts: kernel-core" would match kernel-ps5-core too.
Conflicts:      (kernel without kernel-ps5-core)
Conflicts:      (kernel-core without kernel-ps5-core)
Conflicts:      (kernel-uname-r without kernel-ps5-core)
Conflicts:      (kernel-modules without kernel-ps5-modules)
Conflicts:      (kernel-modules-core without kernel-ps5-modules)
Conflicts:      kernel-uki-virt
# Would make akmods/dkms build for another kernel.
Conflicts:      kernel-devel

%description -n ps5-platform
Keeps the PS5 kernel as the only kernel in the package database, and ships
the PS5 wifi and Bluetooth helpers.

%prep

%build

%install
cp -a %{rootfs}/. %{buildroot}/
# Ghost files: written later by depmod and dracut in the image build.
touch %{buildroot}/usr/lib/modules/%{kver}/initramfs.img
mkdir -p %{buildroot}/etc/dnf/protected.d
echo ps5-platform > %{buildroot}/etc/dnf/protected.d/ps5-platform.conf

%files

%files core -f %{core_list}

%files modules -f %{modules_list}

%files -n ps5-platform -f %{platform_list}
%config(noreplace) /etc/dnf/protected.d/ps5-platform.conf
