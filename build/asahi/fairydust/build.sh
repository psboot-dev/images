#!/bin/bash
# Usage: build.sh <kernel release>   fairydust's tps6598x-core for that kernel in its fairydust/, where nothing loads
#                                    it but asahi-fairydust.service. Needs its kernel-16k-devel, gcc and make.
set -xeuo pipefail
modules="/usr/lib/modules/$1"
src="$(mktemp -d)"
cp "$(dirname "$0")"/{core.c,trace.c,trace.h,tps6598x.h,Makefile} "$src/"
make -C "/usr/lib/modules/$1/build" M="$src" modules
# The kernel's own tps6598x runs on this core: what it takes from it must be the same.
symbols() { awk '$3 ~ /tps6598x-core$/ { print $1, $2 }' "$1" | sort; }
[ -n "$(symbols "$src/Module.symvers")" ]
diff <(symbols "/usr/lib/modules/$1/build/Module.symvers") <(symbols "$src/Module.symvers")
[ "$(modinfo -F vermagic "$src/tps6598x-core.ko")" = "$(modinfo -k "$1" -F vermagic tps6598x-core)" ]
strip --strip-debug "$src/tps6598x-core.ko"
# Without .ko: depmod would take it for tps6598x's.
install -D -m 0644 "$src/tps6598x-core.ko" "$modules/fairydust/tps6598x-core"
rm -rf "$src"
