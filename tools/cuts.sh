#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Cut the power afterwards:
#   tools/cuts.sh kvm|tcg WAY BLOCK_SECTORS BLOCKS JOURNAL LIST
# The kernel makes the changes and QEMU records them, see tools/boot.sh. tools/cut.py makes disks from the
# record. The kernel starts once more with all of them behind each other, repairs each, reads the files,
# makes one more change and reads again. An ordinary program does the same with a copy, and both have to
# find the same and to leave the same behind. The program also says whether what was found is right.
# Runs on the host. Leaves cuts.* in build/.
set -eu
[ $# -eq 6 ] || { sed -n '4s/^#   /usage: /p' "$0" >&2; exit 2; }
accel=$1
shift
root=$(cd "$(dirname "$0")/.." && pwd)
"$root/tools/boot.sh" "$accel" 256 "store $*" >"$root/build/cuts.run" 2>&1 || { tail -5 "$root/build/cuts.run" >&2; exit 1; }
# shellcheck disable=SC2016
"$root/dev" sh -euc '
    accel=$1; shift
    model=build/kernel/bin/model
    # A block has to begin at a multiple of its size on the large disk as well.
    sectors=$(( ($($model size "$@") + 7) / 8 * 8 ))
    part=0
    while :; do
        tools/cut.py make build/nvme.record build/boot.log "$sectors" "$part" build/cuts.img build/cuts.list
        [ -s build/cuts.list ] || break
        cp build/cuts.img build/cuts.copy
        $model check build/cuts.copy build/cuts.list "$sectors" "$@" >build/cuts.model
        status=0
        tools/qemu.sh "$accel" 256 "${BOOT_LIMIT:-240}" build/cuts.img \
            "check $(wc -l <build/cuts.list) $sectors" >build/cuts.log || status=$?
        [ "$status" -eq 33 ] || { tail -3 build/cuts.log; echo "cuts.sh: the machine ended with $status" >&2; exit 1; }
        tools/cut.py compare build/cuts.log build/cuts.model build/cuts.img build/cuts.copy
        part=$((part + 1))
    done
    [ "$part" -gt 0 ]' sh "$accel" "$@"
