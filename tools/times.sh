#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# How long changes and starts take in the machine:
#   tools/times.sh kvm|tcg ["WAY ..."]
# First the disk without a store, then each way, all of them without names. A new start and a new file for
# each. Reads, writes and flushes go to the disk of the host. Nothing else should run meanwhile. Runs on the host,
# leaves times.txt in build/. BOOT_LIMIT changes the limit in time for one start, in seconds.
set -eu
[ $# -ge 1 ] || { sed -n '4s/^#   /usage: /p' "$0" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$root/build"
# shellcheck disable=SC2016
"$root/dev" sh -euc '
    tools/build.sh >&2
    : >build/times.txt
    for way in "" ${2:-$(build/kernel/bin/model ways)}; do
        # Written once, so that no time contains the search for free space on the host.
        dd if=/dev/zero of=build/times.img bs=1M count=16 conv=fsync status=none
        status=0
        FLUSH=1 tools/qemu.sh "$1" 256 "${BOOT_LIMIT:-600}" build/times.img "times${way:+ $way}" >build/times.log || status=$?
        tr -d "\r" <build/times.log | grep "^TIME\|^CLOCK\|^PANIC" | tee -a build/times.txt
        [ "$status" -eq 33 ] || { echo "times.sh: the machine ended with status $status" >&2; exit 1; }
    done' sh "$1" "${2:-}"
