#!/bin/bash
rpm -qi initial-setup-gui-wayland-cosmic | grep -E 'Version|Release|Source|URL|Summary'
rpm -q --whatprovides 'firstboot(gui-backend)'
rpm -ql initial-setup-gui-wayland-cosmic
for f in $(rpm -ql initial-setup-gui-wayland-cosmic | grep -v '/$'); do [ -f "$f" ] && { echo "=== $f"; cat "$f"; }; done
ls -l /usr/libexec/initial-setup/
rpm -q --scripts initial-setup-gui-wayland-cosmic
rpm -qf /usr/libexec/initial-setup/run-gui-backend*
