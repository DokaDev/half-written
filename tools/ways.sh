#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# tools/cuts.sh for many ways, lists and sizes of a block, one line each:
#   tools/ways.sh kvm|tcg ["WAY ..." ["LIST ..." ["BLOCK_SECTORS ..."]]]
# "complete" are the places at which all possible disks were made, at the others it is a sample. Exit status 1
# if the kernel and the program have differed in one of the runs. The others are still made.
set -eu
[ $# -ge 1 ] || { sed -n '4s/^#   /usage: /p' "$0" >&2; exit 2; }
accel=$1
ways=${2:-in_place in_place_sum new_place new_place_sum journal journal_sum journal_entries journal_entries_sum
    copy_on_write copy_on_write_sum append}
lists=${3:-single shared rounds}
root=$(cd "$(dirname "$0")/.." && pwd)
bad=0
printf '%-42s %6s %6s %7s %11s %9s %10s\n' "" disks right noticed "not noticed" places operations
for way in $ways; do for list in $lists; do for block in ${4:-1 8}; do
    # The lists have to fit into the log of the last one.
    blocks=40
    [ "$way" != append ] || blocks=72
    journal=$((48 * block))
    name="$accel $way $block $blocks $journal $list"
    if "$root/tools/cuts.sh" "$accel" "$way" "$block" "$blocks" "$journal" "$list" >"$root/build/ways.log" 2>&1; then
        awk -v name="$name" '
            / different disks of / { disks = $1; for (i = 1; i < NF; i++) if ($i == "Usual:") all = $(i + 1)
                                     for (i = 1; i < NF; i++) if ($(i + 1) == "of" && $(i + 2) == "them,") complete = $i }
            / operations\)/        { sub(/.*done \(/, ""); operations += $1 }
            /^ +[0-9]+ [a-z_]+ [a-z_]+$/ {
                if ($2 == "right") right += $1; else if ($2 == "noticed") noticed += $1; else not_noticed += $1
            }
            /^then one more change/ && !/: [0-9]+ fine$/ { then = $0 }
            END { printf "%-42s %6d %6d %7d %11d %4d of %2d %10d\n", name, disks, right, noticed, not_noticed, complete, all, operations
                  if (then) print "    " then }' "$root/build/ways.log"
    else
        bad=1
        printf '%-42s %s\n' "$name" "$(tail -1 "$root/build/ways.log")"
    fi
done; done; done
exit $bad
