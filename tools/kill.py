#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""End QEMU by SIGKILL in the middle of the changes, start it again with the same disk, and look at the files.

kill.py kvm|tcg CUTS SEED MILLISECONDS|each WAY BLOCK_SECTORS BLOCKS JOURNAL LIST

The kernel gets the order "live": repair the store, read the files, make the changes of the list again and
again. It is killed at a random moment, up to MILLISECONDS after it has found its disk, and the next one
goes on with what is there. If files are not what they may be, the next one gets an empty disk. With "each"
it is killed as soon as the record has a certain number of entries: each number from 1 to CUTS once, in a
random order.
The files are compared with what the list of changes says, worked out here and not by the store. Where the cut
fell is not assumed but read from the record of QEMU: an ordinary program is told what the kernel was told,
with a copy of the disk from before, and the record has to be a beginning of what the program's disk is told.
WRITES=50 slows the disk down, so that a cut falls between two writes that were under way together.
Leaves kill.log in build/, with a line for each cut.
Runs inside the toolchain container, after tools/build.sh.
"""
import collections
import itertools
import os
import pathlib
import random
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zlib

import record

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
DISK, BEFORE, RECORD = BUILD / "kill.img", BUILD / "kill.before", BUILD / "kill.record"
MODEL = BUILD / "kernel/bin/model"
SECTOR = record.SECTOR
FILES = 8
ROUNDS = 1000  # more than any life lasts
START_LIMIT = 60


def content(file, version, at, length):
    """The same as `fill` in tests/changes.zig, written a second time."""
    first = at // 8
    words = b"".join(((file + 1) << 56 | version << 32 | position).to_bytes(8, "little")
                     for position in range(first, (at + length + 7) // 8))
    return words[at - first * 8:][:length]


def read_list(task):
    steps = []
    for line in subprocess.run([MODEL, "list", *task], check=True, capture_output=True, text=True).stdout.splitlines():
        words = line.split()
        if words[0] == "confirm":
            steps.append(None)
        else:
            steps.append([(words[i], *map(int, words[i + 1:i + 4])) for i in range(1, len(words), 4)])
    return steps


def apply(state, ops, version):
    state = list(state)
    for what, file, at, length in ops:
        old = state[file] or b""
        new = content(file, version, at, length)
        state[file] = {"remove": lambda: None, "replace": lambda: new,
                       "write": lambda: old[:at] + new + old[at + length:]}[what]()
    return state


def size_after(count, base, task):
    """Bytes in the record when it has so many entries."""
    size, written = SECTOR, False
    for item in told(base, task):
        if item[0] == "write" or item[0] == "flush" and written:
            size += SECTOR * (1 + (int(item[2]) if item[0] == "write" else 0))
            written = item[0] == "write"
            count -= 1
            if count == 0:
                return size
    raise record.Bad("the changes end before that")


def told(base, task):
    """What the disk is told in a whole life, one item after another. Files that were read are left out."""
    process = subprocess.Popen([MODEL, "live", BEFORE, str(base), str(ROUNDS), *task], stdout=subprocess.PIPE, text=True)
    try:
        for line in process.stdout:
            if not line.startswith("FILE"):
                yield line.split()
    finally:
        process.kill()
        process.wait()
        process.stdout.close()


class Life:
    """One start of the machine, up to the cut."""

    def __init__(self, accel, base, task, delay, size, tmp):
        """Killed `delay` seconds after the disk was found or, if `size` is given, when the record has it."""
        RECORD.write_bytes(b"")
        order = " ".join(["live", str(base), str(ROUNDS), *task])
        environment = dict(os.environ, RECORD=str(RECORD), TMPDIR=tmp)
        process = subprocess.Popen([ROOT / "tools/qemu.sh", accel, "256", "0", DISK, order],
                                   stdout=subprocess.PIPE, env=environment)
        output, kill_at = b"", None
        limit = time.monotonic() + START_LIMIT
        try:
            while True:
                now = time.monotonic()
                if size is not None:
                    if RECORD.stat().st_size >= size:
                        break
                elif kill_at is None and b"\nLIVE" in output:
                    kill_at = now + delay
                if now > limit:
                    raise record.Bad("the kernel has not found its disk in time")
                if kill_at is not None and now >= kill_at:
                    break
                if select.select([process.stdout], [], [], max(0, (kill_at or limit) - now) if size is None else 0.0001)[0]:
                    data = os.read(process.stdout.fileno(), 1 << 16)
                    if not data:
                        raise record.Bad(f"the machine ended by itself, status {process.wait()}: {output[-300:]}")
                    output += data
        finally:
            process.send_signal(signal.SIGKILL)
            process.wait()
        with process.stdout:
            output += process.stdout.read()
        # A line that was cut off says nothing.
        lines = output[output.index(b"\nLIVE"):].decode("ascii", "replace").replace("\r", "").split("\n")[1:-1]
        self.files = {}
        self.opened, self.begun, self.confirmed = False, base, base
        for line in lines:
            words = line.split()
            if words[0] == "PANIC":
                raise record.Bad(line)
            if words[0] == "FILE" and not self.opened:
                self.files[int(words[1])] = words[2:]
            elif words[0] == "LOST":
                raise record.Bad("the store takes a cut for damage")
            elif words[0] == "OPEN":
                self.files = {file: ["no store"] for file in range(FILES)}
            elif words[0] == "OPENED":
                self.opened = True
            elif words[0] == "CHANGE":
                self.begun = int(words[1])
            elif words[0] == "CONFIRMED":
                self.confirmed = int(words[1])


def judge(files, moments, pairs):
    """What the files are, and their contents if they are right. moments: (number of the last change, contents)
    of each moment they may be from, the oldest first. pairs: (number, file, file) of changes to two files."""
    noticed, found = False, []
    for file in range(FILES):
        words = files[file]
        if words[0] != "none" and not words[0].isdigit():
            noticed = True
            found.append(None)
            continue
        found.append([])
        for number, state in moments:
            data = state[file]
            if words == (["none"] if data is None else [str(len(data)), f"{zlib.crc32(data):08x}"]):
                found[file].append(number)
        if not found[file]:
            return "wrong, not noticed", None
    if noticed:
        return "no store" if files[0] == ["no store"] else "noticed", None
    for number, one, other in pairs:
        old = found[one][0] < number and found[other][0] < number
        new = found[one][-1] >= number and found[other][-1] >= number
        if not old and not new:
            return "of two files changed together one is old, not noticed", None
    states = dict(moments)
    return "right", [states[numbers[-1]][file] for file, numbers in enumerate(found)]


def place_of_cut(base, task):
    """Where the changes were when the record ends, the length of the record, and how many writes that were under way are on the disk
    and not in the record, whole and in part."""
    data = RECORD.read_bytes()
    entries = record.read(data, killed=True)[0]
    disk = bytearray(BEFORE.read_bytes())
    at = 0
    under_way = []
    group = False              # between the first change after a confirmation and the next confirmation
    flushes = done = 0         # since the group began; `done` counts the writes
    to_flush = False
    for item in told(base, task):
        if item[0] == "write":
            under_way.append(tuple(item[1:]))
            to_flush = True
        elif item[0] == "change" and not group:
            group, flushes, done = True, 0, 0
        elif item[0] == "flush" and to_flush:
            if at == len(entries):
                break
            if entries[at] is not None:
                raise record.Bad(f"entry {at} of the record is a write, but a flush was to come")
            at += 1
            flushes += 1
            to_flush = False
        elif item[0] in ("wait", "confirmed"):
            while under_way and at < len(entries):
                entry = entries[at]
                words = entry and (str(entry.sector), str(entry.sectors), f"{entry.crc:08x}")
                if words not in under_way:
                    raise record.Bad(f"entry {at} of the record, {words}, was not to come before {under_way}")
                under_way.remove(words)
                disk[entry.sector * SECTOR:(entry.sector + entry.sectors) * SECTOR] = \
                    data[entry.offset:entry.offset + entry.sectors * SECTOR]
                at += 1
                done += 1
            if under_way:
                break
            if item[0] == "confirmed":
                group = False
    if at != len(entries):
        raise record.Bad(f"entry {at} of {len(entries)} in the record was not to come")

    now, whole, part = DISK.read_bytes(), 0, 0
    for sector, count, crc in under_way:
        area = slice(int(sector) * SECTOR, (int(sector) + int(count)) * SECTOR)
        if now[area] != disk[area]:
            if f"{zlib.crc32(now[area]):08x}" == crc:
                whole += 1
            else:
                part += 1
            disk[area] = now[area]
    if now != disk:
        raise record.Bad("the disk has something that is neither in the record nor was under way")
    if not group:
        place = "making or repairing the store"
    elif flushes == done == whole == part == 0:
        place = "before the first write of a group"
    else:
        place = f"after {flushes} flushes of a group, " + (
            "between or in writes" if under_way else "all writes ended, the next flush not")
    return place, len(entries), whole, part


def main(accel, cuts, seed, milliseconds, *task):
    generator = random.Random(int(seed))
    steps = read_list(task)
    each = milliseconds == "each"
    goals = generator.sample(range(1, int(cuts) + 1), int(cuts)) if each else \
        [generator.uniform(0, int(milliseconds) / 1000) for _ in range(int(cuts))]
    counts = collections.Counter()
    results, places = collections.Counter(), collections.defaultdict(collections.Counter)
    place = None    # of the last cut, if nobody has seen the files since
    moments = None  # what the files may be, None without a store
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp, open(BUILD / "kill.log", "w") as log:
        while goals or place:
            if moments is None:
                with open(DISK, "wb") as file:
                    file.truncate(4 << 20)
                base = 0
            shutil.copy(DISK, BEFORE)
            # The last one only has to come to the files.
            goal = goals.pop() if goals else None
            size = size_after(goal, base, task) if each and goal else None
            life = Life(accel, base, task, 1 if goal is None else goal, size, tmp)
            counts["starts"] += 1
            for leftover in pathlib.Path(tmp).iterdir():
                leftover.unlink()

            if len(life.files) == FILES and place:
                verdict, actual = judge(life.files, moments, pairs)
                print(f"  {verdict}", file=log)
                results[verdict] += 1
                places[place][verdict] += 1
                place = None
                if actual is None:
                    # What this one has changed says nothing any more.
                    moments = None
                    if goal is not None:
                        goals.append(goal)
                    continue
                moments, pairs = [(base, actual)], []
            elif len(life.files) == FILES and moments is None:
                if any(words != ["none"] for words in life.files.values()):
                    raise record.Bad(f"the new store has files: {life.files}")
                moments, pairs = [(base, [None] * FILES)], []

            now, length, whole, part = place_of_cut(base, task)
            counts["exact"] += each and length == goal
            print(f"goal {goal}, entries {length}, changes {base} to {life.begun}, confirmed {life.confirmed}: {now}, "
                  f"{whole} whole and {part} in part not in the record", file=log)
            counts["whole"] += whole
            counts["part"] += part
            if goal is None:
                continue
            if moments is None:
                counts["unmade"] += 1
                continue
            if life.begun == base:
                # Nothing was changed: the files may be what they could be before.
                counts["repairs"] += 1
                place = place or now
                continue
            number, state = moments[-1]
            for ops in itertools.cycle(steps):
                if number == life.begun:
                    break
                if ops is not None:
                    number += 1
                    state = apply(state, ops, number)
                    moments.append((number, state))
                    if len(ops) == 2 and number > life.confirmed:
                        pairs.append((number, ops[0][1], ops[1][1]))
            moments = [moment for moment in moments if moment[0] >= life.confirmed]
            place, base = now, life.begun
    print(f"{counts['starts']} starts, {sum(results.values())} times the files were looked at after a cut, "
          f"{counts['repairs']} cuts before the first change, {counts['unmade']} while the store was made; "
          f"{counts['whole']} writes on the disk and not in the record, {counts['part']} there in part"
          + (f"; {counts['exact']} of {cuts} cuts exactly after the entry they were meant for" if each else ""))
    for verdict, count in results.most_common():
        print(f"{count:6} {verdict}")
    for name, verdicts in sorted(places.items()):
        print(f"{sum(verdicts.values()):6} {name}: " + ", ".join(f"{c} {v}" for v, c in verdicts.most_common()))


if __name__ == "__main__":
    if len(sys.argv) != 10:
        sys.exit(__doc__)
    try:
        main(*sys.argv[1:])
    except record.Bad as reason:
        sys.exit(f"kill.py: {reason}")
