#!/bin/bash
# build/'s helpers on stand-in trees, no image: empty-run-tmp.sh in a mount namespace of its own.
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

exit "$fail"
