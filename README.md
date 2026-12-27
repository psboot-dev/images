# images

bootc images nobody publishes yet, for amd64 and arm64, built every night. Each is a stock image: it runs on any
machine, and on a PS5 or an Apple Silicon Mac with [psboot](https://github.com/psboot-dev/psboot)'s
[kernel bundle](https://github.com/psboot-dev/psboot/blob/main/docs/kernel-bundle.md).

| Image | What it is |
|---|---|
| `almalinux-gnome-bootc:10-kitten`, `almalinux-kde-bootc:10-kitten`, `almalinux-cosmic-bootc:10-kitten` | AlmaLinux's atomic desktops on Kitten, from [AlmaLinux/atomic-desktop#240](https://github.com/AlmaLinux/atomic-desktop/pull/240) until it is merged |
| `centos-gnome-bootc:stream10`, `centos-kde-bootc:stream10` | CentOS Stream 10 with the desktops of the CentOS Hyperscale spin (KDE from EPEL) |
| `centos-hyperscale-bootc:stream10` | CentOS Stream 10 with the CentOS Hyperscale SIG's repositories, spin release and kernel |
| `centos-hyperscale-gnome-bootc:stream10`, `centos-hyperscale-kde-bootc:stream10` | that with the spin's GNOME or KDE |

They are at `ghcr.io/psboot-dev/`, each also as `<tag>-<YYYYMMDD>`. psboot's "Install from bootc" takes one as "Another
image", and an installed bootc system moves to one with:

```sh
sudo bootc switch ghcr.io/psboot-dev/almalinux-gnome-bootc:10-kitten
```

[`bases.yml`](.github/workflows/bases.yml) builds each named stage of a [`bases/`](bases) Containerfile and signs it with
cosign (keyless). To build one here: `sudo podman build --target centos-gnome bases/centos`.

The `ps5-*` and `asahi-*` images are not built any more. A system on one moves to the image it was made from, which the
label `dev.psboot.images.base` names:

- PS5: `sudo ps5-install switch`
- Mac: `sudo sh /usr/lib/psboot/psboot.efi setup`, then `sudo bootc switch <image>`

## License

This repository's code is [Apache-2.0](LICENSE); the images have the licenses of what is in them. They are unofficial:
not made, supported or endorsed by AlmaLinux, CentOS or the Hyperscale SIG. Report problems here, not to them.
