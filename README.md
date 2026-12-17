# images

bootc images for the machines [psboot](https://github.com/psboot-dev/psboot) boots, the kernels they
need, and the catalog that installers read
([images.psboot.dev/catalog.json](https://images.psboot.dev/catalog.json)). Each image is a stock bootc
base with the platform's kernel and a thin platform layer; `bootc upgrade` and `bootc rollback` work as
on any bootc system. Booting and installing are documented in each platform's own repository.

| Platform | Hardware | Kernel | Boot side |
|---|---|---|---|
| `ps5` | PlayStation 5 (x86_64) | [ps5-linux-patches](https://github.com/ps5-linux/ps5-linux-patches) on Linux stable; on Bazzite's [OGC kernel](https://github.com/OpenGamingCollective/linux) for the Bazzite images | [psboot-ps5](https://github.com/psboot-dev/psboot-ps5), [ps5.psboot.dev](https://ps5.psboot.dev) |
| `asahi` | Apple Silicon Macs (arm64) | the distribution's own `kernel-16k`: [Fedora Asahi Remix's](https://copr.fedorainfracloud.org/coprs/g/asahi/kernel/) on Fedora, the [CentOS Hyperscale SIG's](https://copr.fedorainfracloud.org/coprs/g/centoshyperscale/asahi/) on EL; on Debian, which has none, [Asahi Linux's](https://github.com/AsahiLinux/linux) with Fedora Asahi Remix's 16K config | [psboot-asahi](https://github.com/psboot-dev/psboot-asahi), [asahi.psboot.dev](https://asahi.psboot.dev) |

## Images

[images.psboot.dev](https://images.psboot.dev/) lists the images built now, with their references.
[`.github/images.json`](.github/images.json) lists them by platform. Each `images` entry is built as
`ghcr.io/<owner>/<platform>-<name>:<tag>` from its `base`, the tag being the base's (`latest` when the
base has none): `ps5-bazzite:stable`, `asahi-almalinux-base:10-kitten`. Each push also gets a dated tag,
`<tag>-<YYYYMMDD>` (`<YYYYMMDD>` for `latest`). An entry's `aliases`, an extended regular expression of whole
tag names, adds the base repository's tags that match it and are then the very manifest built on (no dated
ones): `ps5-almalinux-base:10` is also `:10.3` until upstream's `10` moves on. An entry with `"mirror": true`
has its base copied to `ghcr.io/<owner>/<name>:<tag>` before each build on main and pulled from there
(`alt-onyx`: altlinux.space is slow to pull from). The `per_release` entries (Fedora's `fedora-bootc`, and the
Atomic Desktops SIG's [Fedora Remix](https://forge.fedoraproject.org/atomic-desktops/remix-preview) GNOME, KDE and
COSMIC for `fedora-silverblue`, `fedora-kinoite` and `fedora-cosmic`) are built for the two newest Fedora releases as
`:<release>`, the newest also as `:latest`.
Bases nobody publishes are made here: each stage of a [`bases/`](bases) Containerfile becomes
`ghcr.io/<owner>/<name>-bootc:<tag>` for amd64 and arm64, bootable on its own too.
`centos-hyperscale-bootc:stream10` is CentOS Stream 10 with the CentOS Hyperscale SIG's repositories,
spin release and kernel; `centos-hyperscale-gnome-bootc` and `centos-hyperscale-kde-bootc` add the spin's GNOME or KDE
(KDE from EPEL), and `centos-gnome-bootc` and `centos-kde-bootc` the same desktops on plain CentOS Stream 10.
An installed system moves to another image or release with
`sudo bootc switch ghcr.io/<owner>/<platform>-<name>:<tag>`.

CI signs every pushed digest with cosign (keyless; the `.sig` tag format, the one containers/image
reads). The images carry no policy that checks it.

## How an image is made

[`Containerfile`](Containerfile) runs [`build/build.sh`](build/build.sh) on the base with the kernel
image mounted (`BASE_IMAGE`, `KERNEL_IMAGE`, `PLATFORM`), then empties what the base left in `/run` and
`/tmp` ([`build/empty-run-tmp.sh`](build/empty-run-tmp.sh)) and runs `bootc container lint`. `build.sh`
changes as little as it can:

- [`build/family.sh`](build/family.sh) names the base's package family (`rpm`, `pacman`, `deb`, `alt`);
  `build/family-<family>.sh` installs the platform's kernel packages, systemd-boot for the composefs
  backend, and a first-user setup.
- [`build/quirks/`](build/quirks) fixes single bases, before or after the platform's layer.
- `build/<platform>/platform.sh` names the families it supports and sets up the platform
  (`platform_setup`, with the initramfs's dracut arguments and the files it must hold); its files are
  in `build/<platform>/`.
- One kernel stays in `/usr/lib/modules`, dracut makes the initramfs (with bootc's module where the base
  has it), and the build fails if bootc, ostree or dracut went missing.

The platform's packages (`kernel-<platform>*` and `<platform>-platform` RPMs, `linux-ps5` on Arch,
`linux-<platform>` on Debian, `kernel-image-ps5` on ALT) conflict with every other kernel, so the package
manager never pulls the stock one back in; the images workflow checks that on each image. The kernel starts
SELinux, as Fedora and EL expect; Debian images add an `lsm=` kernel argument that starts AppArmor instead,
which both kernels build in.

A desktop with its own first-boot setup (gnome-initial-setup, plasma-setup) asks for the first user;
else Anaconda's `initial-setup` does on Fedora and EL bases, and systemd-homed on the console, before
the display manager, on Arch, Debian and ALT's Onyx.

### Kernels

[`kernel/`](kernel) builds `ghcr.io/<owner>/<platform>-kernel`: OCI images holding the kernel as RPMs
(`/rpm`, `/alt`), a pacman package (`/pacman`) and a `.deb` (`/deb`), which the family scripts install.

| Image | Source and pins |
|---|---|
| `ps5-kernel` | [`kernel/build.sh`](kernel/build.sh): the PS5 kernel source of psboot-ps5 at [`build/ps5/psboot-ps5.rev`](build/ps5/psboot-ps5.rev) (its `kernel/source.sh`: Linux stable and ps5-linux-patches at the pins in its `kernel/*.rev`, with its `kernel/patches`) and [`kernel/bootc.config`](kernel/bootc.config), compiled with ps5-linux-image's kernel-builder at its `kernel/ps5-linux-image.rev` |
| `ps5-kernel-ogc` | the same merged into the OGC tag of the Bazzite base's kernel ([`kernel/ogc/`](kernel/ogc)), for the entries with `"kernel": "ogc"` |
| `asahi-kernel` | [`kernel/asahi/build.sh`](kernel/asahi/build.sh): Asahi's Linux at [`kernel/asahi/linux.rev`](kernel/asahi/linux.rev), Fedora Asahi Remix's config at `CONFIG_REF` in that script, with [`kernel/asahi/asahi.config`](kernel/asahi/asahi.config) |

Each kernel `.rev` file is a tag and its commit (ps5-linux-image's a commit only); the build fails when the tag
has moved. These pins are bumped by hand, the PS5's in psboot-ps5. The ps5 kernel image also carries
ps5-linux-image's helpers, in the `ps5-platform` package;
psboot-ps5's files come with the image build ([PlayStation 5](#playstation-5)).

### A new platform

A platform needs `build/<platform>/platform.sh`, a kernel image `ghcr.io/<owner>/<platform>-kernel`
with packages for its families (a flavor of the kernel job in [`kernel.yml`](.github/workflows/kernel.yml)),
an entry in `.github/images.json`, and a runner for its architecture in
[`images.yml`](.github/workflows/images.yml).

## Catalog

The catalog workflow publishes `catalog.json` (and `images.json`) on Pages:
[images.psboot.dev/catalog.json](https://images.psboot.dev/catalog.json), shown by
[images.psboot.dev](https://images.psboot.dev/) ([`web/index.html`](web/index.html)). It says everything a
reader needs; nothing is put together from names. `version` is 3 (a reader of another version stops), and
`platforms` has, per platform of `.github/images.json`:

- `method`: how the list installs. `bootc` (an image installed by bootc) is the only one so far; a list of
  raw disk images would be `disk`, one of root file systems (from kiwi or distrobuilder recipes) `rootfs`;
- `runtime`: the installer's runtime, `ghcr.io/<owner>/psboot-install-runtime` by the digest of its index (amd64
  and arm64), in which the installer runs the method; none before it is pushed;
- `images`: each entry of `.github/images.json` with its `image` (`ghcr.io/<owner>/<platform>-<name>:<tag>`),
  `tag`, `digest` and `aliases` (those of its image's tags now the same manifest, version-sorted);
- `per_release`: each entry with its `image` at `latest` (the newest release) and `releases`: the release tags
  its image has (`latest` and the release numbers, not the dated ones), `latest` first, then the newest, each with
  its `tag`, `image` and `digest`; none before the image is pushed.

A `digest` (`sha256:<hex>`) is the manifest's that the tag named when the catalog was made, none before the image is
pushed. It is the digest in the `index.json` of an OCI image layout copied by it (`skopeo copy --preserve-digests
docker://<image>@<digest> oci:DIR`), which is how an installer finds an image stored for an offline install.

psboot-ps5's payload reads the `ps5` list, and `ps5-install` installs the image picked with the `runtime`. The
`asahi` list's `runtime` is for psboot's installer on a Mac ([Apple Silicon](#apple-silicon)).

## CI

- [`kernel`](.github/workflows/kernel.yml): daily, on pushes to main that touch the build, by hand.
  Builds `ps5-kernel`, `ps5-kernel-ogc` and `asahi-kernel` (on arm64), compiling only when their sources
  changed; the daily run picks up a new Bazzite kernel. Tags `<ref>-<hash>`, the kernel version and
  `latest` (main only). By hand: `patches_ref` (another ps5-linux-patches ref), `force`, `platform`, and
  `tag` for an experiment, pushed only as `:<tag>`; with `images`, it then starts the images workflow on
  that kernel.
- [`images`](.github/workflows/images.yml): after each successful kernel run on main, on pull requests
  (build and check, no push), by hand. Builds the images, checks the kernel pin and the first-user prompt,
  pushes and signs. An image whose inputs (its base's and kernel image's digests, `Containerfile`, `build/` with
  the psboot-ps5 and psboot-asahi pins, this workflow, the ps5 images' runtime, and the ISO week, for the packages
  the build installs from the distribution's repositories) are those in the `dev.psboot.images.inputs` label of
  the signed image it would replace is not built or pushed again, so it keeps its digest and `bootc upgrade` finds
  nothing new; by hand, `force` builds it anyway. After the daily kernel run it builds every image; after a push, and on a pull request,
  only the images its files reach: `build/<platform>/` that platform's, `build/family-<family>.sh` that
  family's, a new or changed `images.json` entry that entry, a `bases/<dir>/` the images on its bases,
  anything else shared (`Containerfile`,
  `build/build.sh`, this workflow) all of them. A push's files are those since kernel's last successful
  push or daily run on main, and it also builds the images on each kernel the run pushed. The others keep
  their tags until the daily run.
  By hand, `only` builds some (names or `<platform>-<name>`s, each with an optional `:<base's tag>`),
  `kernel_tag` builds on `<platform>-kernel(-ogc):<kernel_tag>` and pushes only
  `:<base's tag>-<kernel_tag>` (`:<kernel_tag>` for `latest`), and `psboot_ps5` builds the
  `ps5` images with another `psboot-ps5`'s `rootfs.tar`, pushed only with `kernel_tag`.
- [`bases`](.github/workflows/bases.yml): run by images on main before its images, after the nightly kernel
  run and after a push that changes [`bases/`](bases); on pull requests (build only, where they change `bases/`;
  `bases-ok` is their check), by hand. Builds each base
  for amd64 and arm64, pushes `:<tag>-<arch>`, then the `:<tag>` and `:<tag>-<YYYYMMDD>` manifest, signed.
  images builds on a base from `bases/` itself on a pull request that changes it, and until it is on ghcr.io.
- [`catalog`](.github/workflows/catalog.yml): on changes to `.github/images.json` or `web/index.html`,
  after the boot and images workflows on main, by hand. Publishes the catalog and its page.
- [`boot`](.github/workflows/boot.yml): after the kernel workflow on main, on pull requests. Builds
  `psboot-install-runtime` from [`runtime/`](runtime) and [`crates/bootc-method`](crates/bootc-method),
  for amd64 and on an arm64 runner for arm64 (`:<key>-amd64`, `:<key>-arm64`), then their index (`:<key>`,
  `:latest`, `:src-<hash>`), and installs through it with the `ps5-install` of `ghcr.io/<owner>/psboot-ps5:test-<commit>` at the pinned commit
  ([`tests/bootc-test.sh`](tests/bootc-test.sh): ostree, composefs, converting); on an arm64 runner
  `psboot-install` (psboot's `psboot-install-aarch64` at the commit psboot-asahi's `psboot.rev` pins, with
  psboot-asahi's `install.conf`, psboot-asahi at the commit in
  [`build/asahi/psboot-asahi.rev`](build/asahi/psboot-asahi.rev)) installs `asahi-almalinux-base:10` through the
  arm64 runtime in the free space of a loop disk standing in for a Mac's, and removes it again
  ([`tests/asahi-install-test.sh`](tests/asahi-install-test.sh)).
- [`tests`](.github/workflows/tests.yml): on pull requests and pushes to main. The kernel pin per
  package family, `cargo test`, that `build/ps5/psboot-ps5.rev`
  pins a commit whose `psboot-ps5` on ghcr.io is still the manifest digest on the file's second line, with its
  `test-<commit>` there too, and that `build/asahi/psboot-asahi.rev` pins a commit with `psboot-asahi` on ghcr.io
  (by the digest on its second line) whose `psboot.rev` names a `psboot` there with `psboot-install-aarch64`.
- [`bump`](.github/workflows/bump.yml): daily, by hand. The `psboot-ps5-bump` pull request moves
  `build/ps5/psboot-ps5.rev` to psboot-ps5's newest main commit that has `psboot-ps5` on ghcr.io, with that
  artifact's manifest digest on the second line, and starts
  tests and boot on its branch; the `psboot-asahi-bump` pull request moves
  [`build/asahi/psboot-asahi.rev`](build/asahi/psboot-asahi.rev) to psboot-asahi's newest `psboot-asahi` (and digest) when its
  m1n1 or U-Boot changed, and starts tests on its branch; the `psboot-bump` pull request moves
  [`build/psboot.copr`](build/psboot.copr) to the newest psboot release that its COPR built on every
  chroot, and starts tests on its branch.
- [`ublue`](.github/workflows/ublue.yml): on pull requests touching [`ublue/`](ublue), by hand. Builds
  ublue-os/main at `ublue/main.rev` for arm64 with `ublue/*.patch`; pushes nothing.
- [`changes`](.github/workflows/changes.yml): called by the others; on a pull request, skips their jobs
  when no file they build from changed.

## Build locally

On x86_64 Linux with root podman:

```sh
sudo bash kernel/build.sh                 # OGC_TAG=<tag> for Bazzite's, PSBOOT_PS5=<dir> for a local psboot-ps5
sudo bash build/ps5/fetch.sh              # PSBOOT_PS5_REF=<ref> for another psboot-ps5
sudo podman build --build-arg BASE_IMAGE=ghcr.io/ublue-os/bazzite:stable \
    --build-arg KERNEL_IMAGE=localhost/ps5-kernel:latest -t ps5-bazzite .
sudo bash tests/kernel-pin-test.sh        # and the other tests/*.sh
```

On arm64 with rosetta, image builds work with `--build-arg LINT=0`.

An Apple Silicon image, on arm64 Linux (a base without `"kernel"`, Debian, needs `kernel/asahi/build.sh` first
and `--build-arg KERNEL_IMAGE=localhost/asahi-kernel:latest` in place of the `KERNEL` one):

```sh
tar -cf - -T /dev/null | sudo podman import - localhost/no-kernel
sudo podman build --build-arg PLATFORM=asahi --build-arg BASE_IMAGE=ghcr.io/ublue-os/bluefin:lts \
    --build-arg KERNEL=hyperscale --build-arg KERNEL_IMAGE=localhost/no-kernel -t asahi-bluefin:lts .
```

## PlayStation 5

The layer ([`build/ps5/`](build/ps5)) adds:

- the kernel arguments of every deployment, in
  [`10-ps5.toml`](build/ps5/rootfs/usr/lib/bootc/kargs.d/10-ps5.toml);
- psboot-ps5's files, `rootfs.tar` of `ghcr.io/<owner>/psboot-ps5` at the commit
  [`build/ps5/psboot-ps5.rev`](build/ps5/psboot-ps5.rev) pins (the one place this repository pins psboot-ps5),
  checked against the manifest digest on its second line,
  unpacked at `/` and owned by no package ([`build/ps5/fetch.sh`](build/ps5/fetch.sh)): its boot files in
  `/usr/lib/psboot/`, `psboot-ps5` and `ps5-install`, warm reboots by kexec into stage-1 (`ps5-warm-reboot.service`),
  Bluetooth pairings from stage-1 and a udev rule for the M.2 SSD's GPT;
- psboot's own part: on rpm bases the `psboot` package from psboot's
  [COPR](https://copr.fedorainfracloud.org/coprs/eseiker/psboot/) at the release in
  [`build/psboot.copr`](build/psboot.copr) (`/etc/yum.repos.d/psboot-copr.repo`, kept enabled for `psboot` only;
  not `psboot-images`, whose generic `psboot.efi` is not the PS5's), elsewhere `psboot.tar` of the same artifact:
  `psbootctl`, and `psboot-update.service`, which puts a newer psboot on the boot partition at every boot, and
  `psboot-health.service` (the checks in `/usr/lib/psboot/health.d` and `/etc/psboot/health.d`) and
  `psboot-bless.service`, which count a boot as good at `boot-complete.target`;
- ps5-linux-image's Wi-Fi and Bluetooth helpers (in `ps5-platform`);
- a udev rule for the Bluetooth chips;
- no suspend or hibernation ([`50-ps5.conf`](build/ps5/rootfs/usr/lib/systemd/sleep.conf.d/50-ps5.conf)):
  the PS5 does not wake up from it, so logind refuses it whatever asks (a TV turned off, an idle timer, the
  power menu).

How these behave at boot (boot counting, reboots, the menu, `cmdline.txt`) is in
[psboot-ps5](https://github.com/psboot-dev/psboot-ps5).

Every root (ext4, btrfs or xfs, on bootc's ostree or composefs backend) is made, and converted in place, by
`ghcr.io/<owner>/psboot-install-runtime`: [`runtime/`](runtime) with this repository's method
([`crates/bootc-method`](crates/bootc-method)), which psboot-ps5's `ps5-install` runs by the method contract (3, at
`/usr/libexec/psboot-install/method`) in psboot-ps5's README; the method knows bootc, `ps5-install` the PS5's drives. The method installs from the registry
or, given `--source oci:DIR`, from an OCI image layout with that one image (`skopeo copy --preserve-digests
docker://<image>@<digest> oci:DIR`, by the digest the catalog names), fetching nothing. An installed root follows
the image and tag it was installed from, from either, and has no user yet: the first-user setup above asks. An image names its runtime in
`/usr/lib/ps5-install/runtime`. Installing, the M.2 SSD and the payload are in
[psboot-ps5](https://github.com/psboot-dev/psboot-ps5).

The images are the same for every model. Stage-1 passes the PS5 Pro's GPU firmware on to the OS.

## Apple Silicon

The `asahi` images are built for arm64, for Macs that boot
[psboot-asahi](https://github.com/psboot-dev/psboot-asahi): psboot kexecs the image's kernel. Where the base's
distribution builds an Apple Silicon kernel, the image takes that `kernel-16k` in place of the base's kernel
(`"kernel"` in `.github/images.json`): `fedora-asahi`, Fedora Asahi Remix's `@asahi/kernel` copr
(`/etc/yum.repos.d/fedora-asahi-copr.repo`, with the remix's `asahi-platform-metapackage`), and `hyperscale`, the CentOS Hyperscale SIG's
`@centoshyperscale/asahi` copr (`/etc/yum.repos.d/hyperscale-asahi-copr.repo`), both kept enabled for those
packages only. The others (Debian) take `ghcr.io/<owner>/asahi-kernel`'s: a `linux-asahi` .deb, and
`kernel-asahi*` and `asahi-platform` RPMs, which an rpm image without `"kernel"` takes. The layer
([`build/asahi/platform.sh`](build/asahi/platform.sh), Fedora, EL
and Debian bases) adds Asahi's userspace from the base's repositories (EL: EPEL and CentOS Hyperscale's Asahi
repository, with its `asahi-platform-metapackage` where it installs (not AlmaLinux: no `update-m1n1`);
Debian: `asahi-platform`, and `asahi-scripts` from backports): `dracut-asahi` (the firmware the Asahi installer put on
the ESP; on Debian in `asahi-scripts`), `speakersafetyd`, and where they install `asahi-audio`, `tiny-dfr`,
`asahi-battery` and `update-m1n1` (both in `asahi-scripts` on Debian). Debian's Mesa has the Asahi GPU driver
from backports on: apt is pinned to take Mesa from there (`/etc/apt/preferences.d/psboot-asahi-mesa`), so a
desktop installed on the image, which has no Mesa, gets it. EL takes Mesa with the driver from the Hyperscale
copr too, where it installs (not on AlmaLinux 10.3). `update-m1n1` is set
to make the ESP's `m1n1/boot.bin` of psboot-asahi's m1n1 and U-Boot (in `/usr/lib/psboot-asahi/`, from its commit in
[`build/asahi/psboot-asahi.rev`](build/asahi/psboot-asahi.rev)) and the image's device trees. Nothing
runs it on an upgrade: after one that changed the kernel or that commit, run `sudo update-m1n1` and
reboot. The rpm images install `psboot` (`psbootctl` and its units, enabled) from psboot's
[COPR](https://copr.fedorainfracloud.org/coprs/eseiker/psboot/), at the release in
[`build/psboot.copr`](build/psboot.copr) (`/etc/yum.repos.d/psboot-copr.repo`, kept enabled for
`psboot` only), and psboot-asahi's `psboot.efi` and plugins, the Mac's psboot on the Asahi kernel, in
`/usr/lib/psboot/`: `psboot-update.service` puts them on the ESP when they are newer than the psboot there. Not
`psboot-images`, whose `psboot.efi` is not the Mac's.

psboot's installer puts an `asahi` image on a root partition it makes in the Mac's free space, with the `asahi`
list's `runtime` (its index's arm64 manifest) and its method, as on the PS5 but with no ESP of its own: on bootc's ostree
backend the root's boot entry is in its own `/boot`, with `root=UUID=<its file system's UUID>` and the image's kernel
arguments, and psboot boots it from there. On composefs, the method gets psboot's ESP by `--shared-esp`, never by
`--esp`, which would format it: bootc puts the root's entry in `loader/entries` and its kernel and initrd under
`EFI/Linux/` there, beside psboot's files, and psboot boots them. The method writes no loader (`bootctl install` is
skipped) and fails, naming them, if any file that was on the ESP changed or went. One composefs system per ESP: the
method refuses an ESP with entries already, or with a `loader/loader.conf`, and one with less than 256 MiB free
(psboot-images' `ESP_ROOM`); the menu offers composefs only where these hold. Removing the system deletes its
entries and the kernels only they name. Until that
installer is published, an `asahi` image reaches a Mac by
`bootc switch` from Fedora Asahi Remix.

These images are unofficial: they are not made, supported or endorsed by Asahi Linux, Fedora Asahi Remix,
Debian or Universal Blue. Report problems here, not to them.

## Not done yet

- PS5: only tested on a PS5 Slim; untested on a PS5 Pro.
- Apple Silicon: untested on hardware; psboot's installer for it is not published yet.
- AlmaLinux: untested on hardware.
- bootcrew's Debian and Ubuntu bases.
- Checking image signatures: the images carry no policy for them.

## Credits

This repository only packages other people's work:

- [ps5-linux](https://github.com/ps5-linux) (theflow, c0w, resulknad and
  [contributors](https://github.com/ps5-linux/ps5-linux-loader#credits)): the kernel patches, the
  kernel-builder and helpers, the IW620 driver.
- [Asahi Linux](https://asahilinux.org/) and [Fedora Asahi Remix](https://fedora-asahi-remix.org/): the
  Apple Silicon kernel, its config and the Mac userspace; Debian's
  [Bananas team](https://salsa.debian.org/bananas-team): that userspace on Debian.
- [Universal Blue](https://universal-blue.org/), [Fedora](https://fedoraproject.org/) and its
  [Atomic Desktops SIG](https://forge.fedoraproject.org/atomic-desktops), CentOS, [AlmaLinux](https://almalinux.org/),
  [bootcrew](https://github.com/bootcrew/mono), [DaemonCores](https://github.com/DaemonCores),
  [ALT Atomic](https://alt-atomic.org/), [bootc](https://github.com/bootc-dev/bootc),
  [Open Gaming Collective](https://github.com/OpenGamingCollective),
  [Alpine Linux](https://alpinelinux.org/).

The boot side's credits are in [psboot-ps5](https://github.com/psboot-dev/psboot-ps5),
[psboot-asahi](https://github.com/psboot-dev/psboot-asahi) and [psboot](https://github.com/psboot-dev/psboot).

## License

This repository's code is [Apache-2.0](LICENSE). What it builds carries the licenses of what is in it:

| Artifact | Licenses |
|---|---|
| `ps5-kernel*` images, `kernel-ps5*` RPMs | GPL-2.0-only |
| `ps5-platform` RPM (ps5-linux-image's helpers) | none stated upstream |
| psboot-ps5's `rootfs.tar` (psboot, `psboot-ps5`, `ps5-install`, their units) and `psboot.tar` (`psbootctl`, its units) | GPL-2.0-only (its kernel, BusyBox), Apache-2.0, MIT (musl), MPL-2.0 (Rust crates), OFL-1.1 (psboot's fonts) |
| `ps5-*` bootc images | the base image's, plus `ps5-kernel*`'s, `ps5-platform`'s and psboot-ps5's `rootfs.tar`'s, and the `psboot` package's (rpm bases) or `psboot.tar`'s |
| `asahi-kernel` image, `kernel-asahi*` RPMs | GPL-2.0-only (`asahi-platform`, the kernel pin: Apache-2.0) |
| `asahi-*` bootc images | the base image's, plus `asahi-kernel`'s (Debian), and psboot-asahi's m1n1 (MIT), U-Boot (GPL-2.0) and psboot (rpm bases: as `rootfs.tar`), with the `psboot` package (Apache-2.0, MIT (musl), MPL-2.0 (Rust crates)) |

The kernel source is named by the kernel image's labels: this repository at `org.opencontainers.image.revision`,
psboot-ps5 at `dev.psboot.images.psboot-ps5` (its `kernel/`), and the upstream commits
`dev.psboot.images.linux-commit`, `dev.psboot.images.patches-commit` (and `dev.psboot.images.ogc-commit`); for
`asahi-kernel`, this repository's revision, `dev.psboot.images.linux-commit` and `dev.psboot.images.config-ref`.
A bootc image names its kernel image by digest in `dev.psboot.images.kernel`, this repository's revision in
`org.opencontainers.image.revision`, and the psboot-ps5 or psboot-asahi commit it took in
`dev.psboot.images.psboot-ps5` or `dev.psboot.images.psboot-asahi`.

## Disclaimer

This is an unofficial hobby project, not affiliated with, endorsed or sponsored by Sony Interactive
Entertainment or Apple. PlayStation and PS5 are trademarks of Sony Interactive Entertainment Inc.

This project does not endorse or encourage jailbreaking or circumventing device protections and has no
exploit code of its own. Whether you may run any of this on your device depends on where you live and
the agreements you accepted.

Running it can void your warranty, get your console or account banned, lose data, or damage hardware.
The software is provided "as is", without warranty of any kind (see sections 7 and 8 of the
[license](LICENSE)).
