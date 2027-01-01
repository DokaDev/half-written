#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Start build/boot.img in QEMU, the serial port is the output:
#   tools/qemu.sh kvm|tcg MiB SECONDS DISK ORDER
# DISK is the file behind the NVMe disk, ORDER what the kernel is to do. After SECONDS the machine
# is ended; with 0 it is not, and this script becomes QEMU, so that killing it is a cut. The exit status is
# the one of QEMU: 33 if the kernel reported success.
# NVME_OPTIONS is added to the device, as in NVME_OPTIONS=,write-cache=off
# WRITES slows the disk down to so many writes in a second, except for the first tenth of a second.
# FLUSH=1 is for measuring times: reads, writes and flushes all go to the disk of the host and not to its
# memory. Not together with RECORD or UNREADABLE.
# UNREADABLE is the number of a sector that the disk fails to read. Not together with RECORD.
# If RECORD is set, it is a new file for the record of all writes and flushes, see tools/record.py.
# Runs inside the toolchain container.
set -eu
accel=$1 memory=$2 limit=$3 disk=$4 order=$5
case $accel in
    kvm) cpu=host ;;
    tcg) cpu=max ;;
    *) echo "qemu.sh: kvm or tcg, not $accel" >&2; exit 2 ;;
esac
cd "$(dirname "$0")/.."
# Nothing but a file below build/ is ever given to the machine as a disk.
case $(realpath "$disk") in
    "$PWD"/build/*) [ -f "$disk" ] ;;
    *) false ;;
esac || { echo "qemu.sh: $disk is not a file below build/" >&2; exit 2; }

# The recorder is a filter above the file. Its number of entries in sector 0 is written at a flush only.
# Flushes are not passed on to the disk of the host, which would take most of the time and only matters if
# the host itself stops, or if their time is to be measured.
cache=no-flush
[ -z "${FLUSH:-}" ] || cache=direct
store="driver=file,filename=$disk,cache.$cache=on"
if [ -n "${RECORD:-}" ]; then
    : >"$RECORD"
    store="driver=blklogwrites,file.driver=file,file.filename=$disk"
    store="$store,log.driver=file,log.filename=$RECORD,log-sector-size=512"
    store="$store,file.cache.no-flush=on,log.cache.no-flush=on"
fi
if [ -n "${UNREADABLE:-}" ]; then
    store="driver=blkdebug,image.driver=file,image.filename=$disk"
    store="$store,inject-error.0.event=none,inject-error.0.iotype=read,inject-error.0.sector=$UNREADABLE"
fi

vars=$(mktemp)
cp /usr/share/OVMF/OVMF_VARS_4M.fd "$vars"
set -- qemu-system-x86_64 -machine q35 -accel "$accel" -cpu "$cpu" -m "$memory" \
    -nodefaults -display none -no-reboot \
    -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
    -drive if=pflash,format=raw,unit=1,file="$vars" \
    -drive format=raw,snapshot=on,file=build/boot.img \
    -blockdev "$store,node-name=${WRITES:+under-}store" \
    -device nvme,drive=store,serial=store"${NVME_OPTIONS:-}" \
    -fw_cfg name=opt/crash-safe-writes/order,string="$order" \
    -serial stdio -device isa-debug-exit,iobase=0xf4,iosize=0x04
if [ -n "${WRITES:-}" ]; then
    # Above the recorder: a write that has to wait here has not reached the disk.
    set -- "$@" -object "throttle-group,id=slow,x-iops-write=$WRITES" \
        -blockdev driver=throttle,throttle-group=slow,node-name=store,file=under-store
fi
[ "$limit" -ne 0 ] || exec "$@" </dev/null

trap 'rm -f "$vars"' EXIT
status=0
timeout -k 5 "$limit" "$@" </dev/null || status=$?
exit "$status"
