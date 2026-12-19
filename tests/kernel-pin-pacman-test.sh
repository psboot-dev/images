#!/bin/bash
# The linux-ps5 pacman package: the swap by build/family-pacman.sh removes the stock kernel and keeps what needs
# "a kernel"; later the stock kernel and its headers are refused.
# Usage: sudo tests/kernel-pin-pacman-test.sh
# shellcheck disable=SC2329 # functions that check runs
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
[ "${1:-}" = --inside ] || run_inside "${TEST_IMAGE:-docker.io/library/archlinux:base}"

workdir
STOCK=6.17.9-arch1-1

echo "=== fake kernel tree ==="
fake_kernel "$W"
RELEASE=1.test bash "$ROOT/kernel/pacman.sh" "$W/rootfs" "$W/ps5" >/dev/null

echo "=== stand-in packages ==="
mkdir -p "$W/repo"
fake() { # <name> <version> [.PKGINFO lines...]; a file for each name
    local n="$1" v="$2" d="$W/fake-$1" l
    shift 2
    mkdir -p "$d/usr/share/$n"
    echo "$n" > "$d/usr/share/$n/$n"
    {
        printf 'pkgname = %s\npkgbase = %s\npkgver = %s\narch = x86_64\nsize = 1\n' "$n" "$n" "$v"
        for l in "$@"; do echo "$l"; done
    } > "$d/.PKGINFO"
    (cd "$d" && LANG=C bsdtar -czf .MTREE --format=mtree \
        --options='!all,use-set,type,uid,gid,mode,time,size,md5,sha256,link' .PKGINFO usr &&
        LANG=C bsdtar -cf - .PKGINFO .MTREE usr | zstd -q -c > "$W/repo/$n-$v-x86_64.pkg.tar.zst")
}
# The stock kernel ships its image, for the swap to take away.
mkdir -p "$W/fake-linux/usr/lib/modules/$STOCK"
echo vmlinuz > "$W/fake-linux/usr/lib/modules/$STOCK/vmlinuz"
fake linux 6.17.9.arch1-1
fake linux-headers 6.17.9.arch1-1 "depend = linux"
fake needs-linux 1-1 "depend = linux"
repo-add -q "$W/repo/fake.db.tar.gz" "$W"/repo/*.pkg.tar.zst

cat > "$W/pacman.conf" <<CONF
[options]
Architecture = x86_64
SigLevel = Never
DisableSandbox
[fake]
Server = file://$W/repo
CONF
pm() { # <root> <pacman args...>
    local r="$1"
    shift
    pacman --root "$r" --dbpath "$r/db" --cachedir "$r/cache" --config "$W/pacman.conf" \
        --hookdir "$r/hooks" --logfile "$r/pacman.log" "$@"
}
newroot() { # an empty root that the stand-ins' repository can install in
    local r
    r="$(mktemp -d -p "$W")"
    mkdir -p "$r/db" "$r/cache" "$r/hooks"
    pm "$r" -Sy >/dev/null
    echo "$r"
}
# What this container did not have before the stand-ins.
had="$(pacman -Qq | sort)"
installed() { pacman -Qq | sort | comm -23 - <(echo "$had") | tr '\n' ' '; }
qkk_clean() { pacman -Qkk linux-ps5 >"$W/qkk.log" 2>&1 || { cat "$W/qkk.log" >&2; false; }; }
etc_backed_up() { pacman -Qii linux-ps5 | grep -q 'etc/ps5-bt-sync.conf'; }
# pacman's hooks here may run depmod; the package must not own what it writes.
depmod_not_shipped() { ! pacman -Qqo "/usr/lib/modules/$KVER/modules.dep" >/dev/null 2>&1; }

echo "=== build-time swap, by build/family-pacman.sh in this container ==="
pacman -U --noconfirm "$W/repo/linux-6.17.9.arch1-1-x86_64.pkg.tar.zst" "$W/repo/needs-linux-1-1-x86_64.pkg.tar.zst" \
    >/dev/null
mkdir -p /ctx-kernel/pacman
cp "$W"/ps5/*.pkg.tar.zst /ctx-kernel/pacman/
PLATFORM=ps5
# shellcheck source=build/family-pacman.sh
. "$ROOT/build/family-pacman.sh"
install_kernel >/dev/null
got="$(installed)"
echo "installed: $got"
check "swap leaves only the PS5 kernel and packages that need any kernel" [ "$got" = "linux-ps5 needs-linux " ]
check "files are in place" kernel_files_in_place ""
check "the stock kernel is gone" [ ! -e "/usr/lib/modules/$STOCK" ]
check "depmod output is not shipped" depmod_not_shipped
check "pacman -Qkk is clean" qkk_clean
check "files in /etc are backed up" etc_backed_up

echo "=== layering after the swap ==="
base="$(newroot)"
pm "$base" -U --noconfirm "$W"/ps5/*.pkg.tar.zst >/dev/null
layer() { # <package>: 0 installed, 99 installed with the stock kernel, else refused
    local r="$W/layer-$1" rc=0
    cp -a "$base" "$r"
    pm "$r" -S --noconfirm "$1" >"$W/layer-$1.log" 2>&1 || rc=$?
    # Not -Q linux: that also finds linux-ps5, which provides it.
    if [ "$rc" = 0 ] && pm "$r" -Qq | grep -qx linux; then rc=99; fi
    echo "$rc"
}
check "needs-linux installs without the stock kernel" installs needs-linux
for p in linux linux-headers; do
    check "$p is refused" refused "$p"
done

exit "$fail"
