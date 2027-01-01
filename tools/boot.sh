#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the kernel, start it in QEMU with the loader of uefi-elf-loader and an empty NVMe disk, print the
# serial output:
#   tools/boot.sh [kvm|tcg] [MiB] [run]
#     start        starts and ends
#     page-fault   ends in the report of a page fault
#     driver       tries of the driver for the NVMe disk
#     "unreadable SECTOR"   what the driver says to a sector that the disk cannot read
#     record       writes and flushes in several ways; what the driver has sent is compared with what
#                  QEMU has recorded
#     "store WAY BLOCK_SECTORS BLOCKS JOURNAL LIST", as in "store in_place 1 40 48 single"
#                  makes a store and the changes of a list of tests/changes.zig; also compared with
#                  what the model of a disk is told for the same
# Runs on the host. Exit status 0 only if the kernel reported success and the comparison found no
# difference. Leaves boot.log, nvme.img and for a record nvme.record in build/. BOOT_LIMIT changes the
# limit in time, in seconds, NVME_OPTIONS is passed on to tools/qemu.sh.
set -eu
accel=${1:-kvm} memory=${2:-256} run=${3:-driver}
case $accel in
    kvm) limit=60 ;;
    tcg) limit=240 ;;
    *) echo "usage: tools/boot.sh [kvm|tcg] [MiB] [run]" >&2; exit 2 ;;
esac
limit=${BOOT_LIMIT:-$limit}
root=$(cd "$(dirname "$0")/.." && pwd)
if [ ! -e "$root/uefi-elf-loader/dev" ]; then
    echo "boot.sh: uefi-elf-loader/ is empty, fetch it with: git submodule update --init" >&2
    exit 2
fi

mkdir -p "$root/build"
record="" unreadable=""
case $run in
    record | store*) record=build/nvme.record ;;
    unreadable*) unreadable=${run#unreadable } ;;
esac
status=0
# shellcheck disable=SC2016
"$root/dev" sh -c 'tools/build.sh >&2 || exit 1
    rm -f build/nvme.img build/nvme.record && truncate -s 4M build/nvme.img &&
    UNREADABLE=$7 RECORD=$6 NVME_OPTIONS=$5 exec tools/qemu.sh "$1" "$2" "$3" build/nvme.img "$4"' \
    sh "$accel" "$memory" "$limit" "$run" "${NVME_OPTIONS:-}" "$record" "$unreadable" </dev/null >"$root/build/boot.log" || status=$?

# The firmware moves the cursor and clears the screen. The log of the driver is for tools/record.py.
sed 's/\x1b\[[0-9;?=]*[A-Za-z]//g; s/\r//g; /^LOG /d' "$root/build/boot.log"
if [ "$status" -ne 33 ]; then
    echo "boot.sh: the machine ended with status $status, 33 is success" >&2
    exit 1
fi
case $run in
    record) "$root/dev" tools/record.py compare "$record" build/boot.log build/nvme.img ;;
    store*)
        # shellcheck disable=SC2016
        "$root/dev" sh -c 'build/kernel/bin/model make $1 >build/model.list &&
            tools/record.py compare build/nvme.record build/boot.log build/nvme.img build/model.list' \
            sh "${run#store }" ;;
esac
