#!/bin/bash
# The partitioner's image in a chroot, as psboot-install runs it, with no screen: blivet-gui comes up on an nbd disk,
# its half that writes sees that disk and no other, and what it opened on it is closed once it ends.
# As root: tests/partitioner-test.sh IMAGE
set -euo pipefail
W="$(mktemp -d)" R="$W/root"
end() {
  # Not removed with the machine's own directories still in it.
  ! mountpoint -q "$R" || umount -R -l "$R" || return
  qemu-nbd -d /dev/nbd0 >/dev/null 2>&1 || :
  rm -rf --one-file-system "$W"
}
trap end EXIT
mkdir "$R"
mount --bind "$R" "$R"
cid="$(podman create "$1")"
podman export "$cid" | tar -C "$R" -x
podman rm "$cid" >/dev/null

modprobe nbd max_part=31
truncate -s 4G "$W/disk"
sgdisk -n 1:0:+1G -c 1:psboot:old "$W/disk" >/dev/null
qemu-nbd -f raw -c /dev/nbd0 "$W/disk"
udevadm settle
printf secret | cryptsetup luksFormat -q --pbkdf pbkdf2 --pbkdf-force-iterations 1000 /dev/nbd0p1 -

for d in dev sys proc; do mount --rbind "/$d" "$R/$d" && mount --make-rslave "$R/$d"; done
for d in run tmp; do mount -t tmpfs tmpfs "$R/$d"; done
mkdir -p "$R/usr/lib/modules"
mount --bind /lib/modules "$R/usr/lib/modules"
cat >"$R/tmp/seen" <<'P'
#!/usr/bin/python3
import blivet
b = blivet.Blivet()
b.reset()
print(sorted(d.name for d in b.disks), sorted(d.name for d in b.devices if d.type == "partition"))
P
chmod +x "$R/tmp/seen"

PSBOOT_DISKS=/dev/nbd0 WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 \
  chroot "$R" /usr/libexec/psboot-partitioner >"$W/log" 2>&1 &
pid=$!
daemon() { pgrep -f '/blivet-gui-daemon' >/dev/null; }
for _ in $(seq 60); do daemon && break; kill -0 "$pid" 2>/dev/null || break; sleep 1; done
daemon || { cat "$W/log"; echo "::error::blivet-gui did not start"; exit 1; }
sleep 10
{ daemon && kill -0 "$pid"; } || { cat "$W/log"; echo "::error::blivet-gui ended"; exit 1; }

seen="$(PSBOOT_DISKS=/dev/nbd0 SYSTEMD_IGNORE_CHROOT=1 chroot "$R" pkexec /tmp/seen)"
echo "$seen"
[ "$seen" = "['nbd0'] ['nbd0p1']" ]

printf secret | chroot "$R" cryptsetup open /dev/nbd0p1 psboot-test -
[ -e /dev/mapper/psboot-test ]
pkill -f '/usr/bin/blivet-gui( |$)'
for _ in $(seq 30); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
if kill -0 "$pid" 2>/dev/null; then cat "$W/log"; echo "::error::it did not end with blivet-gui"; exit 1; fi
[ ! -e /dev/mapper/psboot-test ] || { cat "$W/log"; echo "::error::a LUKS volume is still open"; exit 1; }
if pgrep -x seatd >/dev/null; then echo "::error::seatd still runs"; exit 1; fi
blockdev --rereadpt /dev/nbd0
echo "partitioner: ok"
