# SPDX-License-Identifier: GPL-2.0
# make -C /lib/modules/<release>/build M=<this directory>, as dkms runs it.
CFLAGS_trace.o := -I$(src)

obj-m := tps6598x-core.o
tps6598x-core-y := core.o trace.o
