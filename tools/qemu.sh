#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Start build/boot.img in QEMU, the serial port is the output:
#   tools/qemu.sh kvm|tcg MiB SECONDS DISK ORDER
# DISK is the file behind the NVMe disk, ORDER what the kernel is to do. After SECONDS the machine
# is ended. The exit status is the one of QEMU: 33 if the kernel reported success.
# NVME_OPTIONS is added to the device, as in NVME_OPTIONS=,write-cache=off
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
store="driver=file,filename=$disk"
if [ -n "${RECORD:-}" ]; then
    : >"$RECORD"
    store="driver=blklogwrites,file.driver=file,file.filename=$disk"
    store="$store,log.driver=file,log.filename=$RECORD,log-sector-size=512"
    # A flush is recorded and then not passed on to the disk of the host, which would take most of the
    # time and only matters if the host itself stops.
    store="$store,file.cache.no-flush=on,log.cache.no-flush=on"
fi

vars=$(mktemp)
trap 'rm -f "$vars"' EXIT
cp /usr/share/OVMF/OVMF_VARS_4M.fd "$vars"
status=0
timeout -k 5 "$limit" qemu-system-x86_64 -machine q35 -accel "$accel" -cpu "$cpu" -m "$memory" \
    -nodefaults -display none -no-reboot \
    -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
    -drive if=pflash,format=raw,unit=1,file="$vars" \
    -drive format=raw,snapshot=on,file=build/boot.img \
    -blockdev "$store,node-name=store" \
    -device nvme,drive=store,serial=store"${NVME_OPTIONS:-}" \
    -fw_cfg name=opt/half-written/order,string="$order" \
    -serial stdio -device isa-debug-exit,iobase=0xf4,iosize=0x04 </dev/null || status=$?
exit "$status"
