#!/bin/bash
# build/'s helpers on stand-in trees, no image: empty-run-tmp.sh in a mount namespace of its own, added.sh on a
# root that a stand-in build changes, family-rpm.sh's mask of the devicetree plugin. systemd-tmpfiles and
# systemd-sysusers, where there are, make what they wrote.
# Usage: sudo tests/build-helpers-test.sh
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
[ "${1:-}" = --inside ] || exec unshare -m bash "$0" --inside

workdir
left() { (cd "$W" && find "$@" | LC_ALL=C sort | tr '\n' ' '); }

echo "=== empty-run-tmp.sh ==="
mkdir -p "$W/run/cockpit" "$W/run/sec rets" "$W/run/systemd/resolve" "$W/run/systemd/other" "$W/tmp/x" \
    "$W/host/d" "$W/mnt"
touch "$W/run/cockpit/issue" "$W/run/.hidden" "$W/run/..dots" "$W/run/.containerenv" \
    "$W/run/systemd/resolve/stub-resolv.conf" "$W/host/f" "$W/host/d/secret" "$W/mnt/keep"
ln -s /nowhere "$W/run/dangling"
mount --bind "$W/host/f" "$W/run/.containerenv"
mount --bind "$W/host/d" "$W/run/sec rets"
mount --bind "$W/host/f" "$W/run/systemd/resolve/stub-resolv.conf"
mount -t tmpfs tmpfs "$W/mnt"
touch "$W/mnt/keep"
check "empties the directories, not mounts or a missing one" \
    bash "$ROOT/build/empty-run-tmp.sh" "$W/run" "$W/tmp" "$W/mnt" "$W/absent"
check "only the mount points and the directories that lead to them are left" test "$(left run tmp mnt)" = \
    "mnt mnt/keep run run/.containerenv run/sec rets run/sec rets/secret run/systemd run/systemd/resolve run/systemd/resolve/stub-resolv.conf tmp "
umount "$W/run/.containerenv" "$W/run/sec rets" "$W/run/systemd/resolve/stub-resolv.conf" "$W/mnt"

echo "=== added.sh ==="
# shellcheck source=build/added.sh
. "$ROOT/build/added.sh"
R="$W/root"
mkdir -p "$R/etc" "$R/usr/lib/tmpfiles.d" "$R/var/lib/base" "$R/var/roothome" "$R/var/log" "$R/var/cache" "$R/var/tmp"
ln -s var/roothome "$R/root"
printf 'root:x:0:0:root:/root:/bin/bash\ndaemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin\n' > "$R/etc/passwd"
printf 'root:x:0:\ndaemon:x:1:\n' > "$R/etc/group"
echo 'd /root/.ssh 0700 root root -' > "$R/usr/lib/tmpfiles.d/base.conf"
echo base > "$R/var/lib/base/file"
added_record "$R" "$W/base"
out="$(added_users "$R" "$W/base"; added_var "$R" "$W/base")"
check "nothing added: no lines, nothing said" test -z "$out"
check "nothing added: no files" test -z "$(find "$R/usr/lib" -name 'psboot-*')"

# What a build's installs leave.
mkdir -p "$R/var/lib/new/nested" "$R/var/lib/with space" "$R/var/roothome/.ssh" "$R/var/lib/covered" \
    "$R/var/lib/data/sub" "$R/var/lib/stranger" "$R/var/lib/daemons" "$R/var/log/app" "$R/var/cache/fc" "$R/var/tmp/t"
chmod 0750 "$R/var/lib/new/nested"
chmod 2770 "$R/var/lib/daemons"
chown 1:1 "$R/var/lib/daemons"
chown 4242:4242 "$R/var/lib/stranger"
echo 'd /var/lib/covered 0755 root root -' >> "$R/usr/lib/tmpfiles.d/base.conf"
echo state > "$R/var/lib/data/sub/state"
echo log > "$R/var/log/app/app.log"
echo log > "$R/var/log/fontconfig.log"
echo cache > "$R/var/cache/fc/x.cache-9"
echo tmp > "$R/var/tmp/t/f"
ln -s ../lib/new "$R/var/lib/link"
printf 'svc:x:990:990:A service:/var/lib/new:/usr/sbin/nologin\nodd:x:991:990:Say "hi":/:/bin/sh\n' >> "$R/etc/passwd"
printf 'svc:x:990:daemon\nextra:x:992:\npkg:x:993:\n' >> "$R/etc/group"
mkdir -p "$R/usr/lib/sysusers.d"
echo 'u daemon 1 "daemon" /usr/sbin /usr/sbin/nologin' > "$R/usr/lib/sysusers.d/base.conf"
echo 'g pkg -' > "$R/usr/lib/sysusers.d/pkg.conf"
echo added > "$R/var/lib/base/added"
out="$(added_users "$R" "$W/base"; added_var "$R" "$W/base")"
printf '%s\n' "$out" | sed 's/^/    /'
users="$(cat "$R/usr/lib/sysusers.d/psboot-users.conf")"
check "users: a group each, a user with its ids, a member; none for a package's own" test "$users" = "g svc 990
g extra 992
u svc 990:990 \"A service\" /var/lib/new /usr/sbin/nologin
m daemon svc"
check "users: one a line cannot hold is named" grep -qx 'odd:x:991:990:Say "hi":/:/bin/sh' <<<"$out"
conf="$(cat "$R/usr/lib/tmpfiles.d/psboot-var.conf")"
check "var: a line each for the build's directories and symlinks, as they are" test "$conf" = \
"d /var/cache/fc 0755 root root - -
d /var/lib/daemons 2770 daemon daemon - -
L /var/lib/link - - - - ../lib/new
d /var/lib/new 0755 root root - -
d /var/lib/new/nested 0750 root root - -
d /var/lib/with\x20space 0755 root root - -
d /var/log/app 0755 root root - -"
check "var: a tree with a file is named, not made" grep -qx 'no tmpfiles.d lines for /var/lib/data, which the build added: a file' <<<"$out"
check "var: a tree whose owner no sysusers.d line makes is named, not made" \
    grep -qx 'no tmpfiles.d lines for /var/lib/stranger, which the build added: owner UNKNOWN:UNKNOWN' <<<"$out"
check "var: the files left are named" grep -qxF '  /var/lib/base/added
  /var/lib/data/sub/state' <<<"$out"
check "var: logs, caches and temporary files go" \
    test ! -e "$R/var/log/app/app.log" -a ! -e "$R/var/log/fontconfig.log" -a ! -e "$R/var/cache/fc/x.cache-9" -a ! -e "$R/var/tmp/t"
check "var: the base's file stays" test -f "$R/var/lib/base/file"
if command -v systemd-tmpfiles >/dev/null && command -v systemd-sysusers >/dev/null; then
    N="$W/new"
    mkdir -p "$N/etc"
    printf 'root:x:0:0:root:/root:/bin/bash\ndaemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin\n' > "$N/etc/passwd"
    printf 'root:x:0:\ndaemon:x:1:\n' > "$N/etc/group"
    check "systemd-sysusers takes the lines" systemd-sysusers --root="$N" "$R/usr/lib/sysusers.d/psboot-users.conf"
    check "and makes the users and groups with their ids" test "$(grep -h '^svc:\|^extra:' "$N/etc/passwd" "$N/etc/group")" = \
        "svc:x:990:990:A service:/var/lib/new:/usr/sbin/nologin
svc:x:990:daemon
extra:x:992:"
    check "systemd-tmpfiles takes the lines" systemd-tmpfiles --root="$N" --create "$R/usr/lib/tmpfiles.d/psboot-var.conf"
    check "and makes the directories as they were" test "$(cd "$N" && stat -c '%n %a %u:%g' var/lib/daemons \
        var/lib/new/nested 'var/lib/with space' && readlink var/lib/link)" = "var/lib/daemons 2770 1:1
var/lib/new/nested 750 0:0
var/lib/with space 755 0:0
../lib/new"
fi

echo "=== family-rpm.sh's without_devicetree_plugin ==="
# shellcheck source=build/family-rpm.sh
. "$ROOT/build/family-rpm.sh"
DEVICETREE_PLUGIN="$W/dt/etc/kernel/install.d/10-devicetree.install"
mkdir -p "$W/dt/etc"
# shellcheck disable=SC2329 # run by without_devicetree_plugin
masked() { [ "$(readlink "$DEVICETREE_PLUGIN")" = /dev/null ]; }
check "masks the plugin while the command runs" without_devicetree_plugin masked
check "takes the mask and the directories it made away" test ! -e "$W/dt/etc/kernel"
mkdir -p "$(dirname "$DEVICETREE_PLUGIN")"
echo base > "$DEVICETREE_PLUGIN"
check "leaves a base's own file of that name" without_devicetree_plugin grep -qx base "$DEVICETREE_PLUGIN"
check "and keeps it" grep -qx base "$DEVICETREE_PLUGIN"

exit "$fail"
