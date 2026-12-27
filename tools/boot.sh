#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the kernel, start it in QEMU with the loader of first-light and an empty NVMe disk, print the
# serial output:
#   tools/boot.sh [kvm|tcg] [MiB] [run]
#     start        starts and ends
#     page-fault   ends in the report of a page fault
#     driver       tries of the driver for the NVMe disk
# Runs on the host. Exit status 0 only if the kernel reported success. Leaves boot.log and nvme.img in
# build/. BOOT_LIMIT changes the limit in time, in seconds, NVME_OPTIONS is passed on to tools/qemu.sh.
set -eu
accel=${1:-kvm} memory=${2:-256} run=${3:-driver}
case $accel in
    kvm) limit=60 ;;
    tcg) limit=240 ;;
    *) echo "usage: tools/boot.sh [kvm|tcg] [MiB] [run]" >&2; exit 2 ;;
esac
limit=${BOOT_LIMIT:-$limit}
root=$(cd "$(dirname "$0")/.." && pwd)
if [ ! -e "$root/first-light/dev" ]; then
    echo "boot.sh: first-light/ is empty, fetch it with: git submodule update --init" >&2
    exit 2
fi

mkdir -p "$root/build"
status=0
# shellcheck disable=SC2016
"$root/dev" sh -c 'tools/build.sh >&2 || exit 1
    rm -f build/nvme.img && truncate -s 4M build/nvme.img &&
    NVME_OPTIONS=$5 exec tools/qemu.sh "$1" "$2" "$3" build/nvme.img "$4"' \
    sh "$accel" "$memory" "$limit" "$run" "${NVME_OPTIONS:-}" </dev/null >"$root/build/boot.log" || status=$?

# The firmware moves the cursor and clears the screen.
sed 's/\x1b\[[0-9;?=]*[A-Za-z]//g; s/\r//g' "$root/build/boot.log"
if [ "$status" -ne 33 ]; then
    echo "boot.sh: the machine ended with status $status, 33 is success" >&2
    exit 1
fi
