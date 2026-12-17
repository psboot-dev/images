# shellcheck shell=bash
# Bluefin LTS ships GNOME without the freedesktop sound theme, so Settings' speaker test and the bell play nothing.
if command -v rpm >/dev/null && rpm -q gnome-control-center >/dev/null 2>&1 &&
    ! rpm -q sound-theme-freedesktop >/dev/null 2>&1; then
    dnf -y install sound-theme-freedesktop
fi
