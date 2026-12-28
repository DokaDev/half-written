#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Disks as a cut would have left them, made from the record of a run of the store.

cut.py make RECORD SERIAL SECTORS PART IMAGE LIST   disks of SECTORS behind each other in IMAGE, a line for each
                                                    in LIST: last change begun, last confirmed, what it is.
                                                    What does not fit goes into the next PART, from 0; LIST is
                                                    empty behind the last one
cut.py compare SERIAL MODEL DISK IMAGE              what the kernel has found and done on them (SERIAL, DISK)
                                                    against what the ordinary program has (MODEL, IMAGE)

Two kinds of cuts, from the first change on:
  order    after each entry of the record everything up to it and nothing after it, whole: what is left if
           only the machine stops and not the disk
  usual    after each write that was sent and each flush that has ended: a sector is as the last write that
           is safe has left it, or as any later one. Safe is what had ended for the driver when a flush was
           sent that has ended. All such disks if they are few, otherwise some, from a fixed seed
"""
import collections
import itertools
import math
import pathlib
import random
import re
import sys

import record

SECTOR = record.SECTOR
FEW = 32               # so many disks at one place at the most
MOST_BYTES = 64 << 20  # of the image
MOST_PARTS = 3


class Run:
    def __init__(self, record_path, serial_path, sectors):
        self.data = pathlib.Path(record_path).read_bytes()
        self.entries, _ = record.read(self.data)
        self.commands, _, self.marks = record.read_log(serial_path.read_text("ascii", "replace"))
        self.found, _ = record.match(self.entries, self.commands)
        self.sectors = sectors
        self.first = next(place for place, kind, _ in self.marks if kind == "change")

    def content(self, number):
        """(sector, 512 bytes) for each sector of a write."""
        entry = self.entries[self.found[number]]
        for i in range(entry.sectors):
            yield entry.sector + i, self.data[entry.offset + i * SECTOR:][:SECTOR]

    def known(self, place):
        """Last change begun and last confirmed before this place in the log."""
        last = {"change": 0, "confirmed": 0}
        for at, kind, number in self.marks:
            if at < place:
                last[kind] = number
        return last["change"], last["confirmed"]

    def in_order(self):
        for count in range(len(self.entries) + 1):
            inside = [c for c, at in enumerate(self.found) if at is not None and at < count]
            outside = [c for c, at in enumerate(self.found) if at is not None and at >= count]
            # The driver cannot have come further than to the end of a command that has not ended.
            limit = min((self.commands[c].ended for c in outside), default=math.inf)
            if limit < self.first:
                continue
            disk = bytearray(self.sectors * SECTOR)
            for command in sorted((c for c in inside if self.commands[c].write), key=self.found.__getitem__):
                for sector, content in self.content(command):
                    disk[sector * SECTOR:(sector + 1) * SECTOR] = content
            yield limit, f"order {count}", bytes(disk)

    def usual(self, few):
        commands = self.commands
        flushes = [c for c in commands if not c.write]
        steps = sorted([c.sent for c in commands if c.write] + [f.ended for f in flushes])
        for step, following in zip(steps, steps[1:] + [math.inf]):
            if following < self.first:
                continue
            covering = max((f.sent for f in flushes if f.ended <= step), default=-1)
            versions = collections.defaultdict(lambda: [bytes(SECTOR)])
            for number, command in enumerate(commands):
                if not command.write or command.sent > step:
                    continue
                for sector, content in self.content(number):
                    if command.ended < covering:
                        versions[sector] = [content]
                    elif content not in versions[sector]:
                        versions[sector].append(content)
            choices = [(sector, all_) for sector, all_ in sorted(versions.items()) if len(all_) > 1]
            possible = math.prod(len(all_) for _, all_ in choices)
            oldest = bytearray(self.sectors * SECTOR)
            for sector, all_ in versions.items():
                oldest[sector * SECTOR:(sector + 1) * SECTOR] = all_[0]
            for picked in pick([len(all_) for _, all_ in choices], possible, few, step):
                disk = bytearray(oldest)
                for (sector, all_), which in zip(choices, picked):
                    disk[sector * SECTOR:(sector + 1) * SECTOR] = all_[which]
                yield following, f"usual {step} {possible}", bytes(disk)


def pick(lengths, possible, few, seed):
    if possible <= few:
        return list(itertools.product(*map(range, lengths)))
    newest = tuple(length - 1 for length in lengths)
    picked = {(0,) * len(lengths): None, newest: None}  # a dict keeps the order
    generator = random.Random(seed)
    for i in generator.sample(range(len(lengths)), min(len(lengths), few // 4)):
        picked[tuple(int(j == i) for j in range(len(lengths)))] = None
        picked[tuple(0 if j == i else n for j, n in enumerate(newest))] = None
    while len(picked) < few:
        picked[tuple(generator.randrange(length) for length in lengths)] = None
    return list(picked)


def make(record_path, serial, sectors, part, image, listing):
    run = Run(record_path, serial, sectors)
    most = MOST_BYTES // (sectors * SECTOR)
    few = FEW
    while True:
        cuts, seen = [], set()
        for limit, name, disk in itertools.chain(run.in_order(), run.usual(few)):
            cut = (*run.known(limit), disk)
            if cut not in seen:
                seen.add(cut)
                cuts.append((cut[0], cut[1], name, disk))
        if len(cuts) <= MOST_PARTS * most:
            break
        few //= 2
        if few < 4:
            raise record.Bad(f"{len(cuts)} disks of {sectors} sectors are too many")
    here = cuts[part * most:(part + 1) * most]
    if here:
        image.write_bytes(b"".join(disk for *_, disk in here))
    listing.write_text("".join(f"{begun} {confirmed} {name}\n" for begun, confirmed, name, _ in here))
    if part > 0:
        return
    places = {name: int(name.split()[2]) for _, name, _ in run.usual(1)}
    complete = [possible for possible in places.values() if possible <= few]
    print(f"{len(cuts)} different disks of {sectors} sectors. In order: {len(list(run.in_order()))} places. Usual: {len(places)} "
          f"places, all {sum(complete)} disks at {len(complete)} of them, {few} of up to {max(places.values()):.3g} at the others")


def split(text):
    return re.split(r"^CUT \d+\r?$", text, flags=re.M)[1:]


def found_by(cut):
    return [line.strip() for line in cut.splitlines() if re.match("FILE|OPEN|LOST|NEXT|VERDICT", line)]


def told_by(cut, first=0):
    """What the disk that begins at this sector of the large one was told."""
    lines = record.read_log(cut)[1] if "LOG" in cut else re.findall("^(?:write|wait|flush).*$", cut, re.M)
    told = []
    for line in lines:
        kind, *rest = line.split()
        told.append((kind, int(rest[0]) - first, *rest[1:]) if kind == "write" else (kind,))
    return told


def after_next(lines):
    """What the change of the last file has done."""
    if lines[0].startswith("OPEN"):
        return "without a store"
    if any(line.startswith("NEXT") for line in lines):
        return "failed"
    half = len(lines) // 2
    before, after = lines[:half], lines[half:]
    if before[:-1] != after[:-1]:
        return "with another file changed"
    return "fine" if after[-1].split()[2] == "700" else "without the change"


def compare(serial, model, disk, image):
    ours = split(serial.read_text("ascii", "replace"))
    theirs = split(model.read_text())
    if len(ours) != len(theirs):
        raise record.Bad(f"the kernel has looked at {len(ours)} disks, the program at {len(theirs)}")
    verdicts = collections.Counter()
    then = collections.Counter()
    operations = 0
    for number, (our, their) in enumerate(zip(ours, theirs)):
        first = number * (image.stat().st_size // SECTOR // len(ours))
        for place, (one, other) in enumerate(itertools.zip_longest(told_by(our, first), told_by(their))):
            if one != other:
                raise record.Bad(f"disk {number}, operation {place}: the kernel has {one}, the program {other}")
            operations += 1
        our, their = found_by(our), found_by(their)
        verdicts[their[0]] += 1
        if our != their[1:]:
            raise record.Bad(f"disk {number}: the kernel has found {our}, the program {their[1:]}")
        if "LOST" in our:
            raise record.Bad(f"disk {number}: the store takes a cut for damage")
        then[after_next(our)] += 1
    if disk.read_bytes()[:image.stat().st_size] != image.read_bytes():
        raise record.Bad("the kernel has left another disk behind than the program")
    print(f"the kernel has found, done ({operations} operations) and left the same as the program on all {len(ours)} disks")
    for verdict, count in verdicts.most_common():
        print(f"{count:8} {verdict.removeprefix('VERDICT ')}")
    print("then one more change, and another start: " + ", ".join(f"{count} {what}" for what, count in then.most_common()))


def main(arguments):
    try:
        if len(arguments) == 7 and arguments[0] == "make":
            paths = [pathlib.Path(argument) for argument in arguments]
            make(paths[1], paths[2], int(arguments[3]), int(arguments[4]), paths[5], paths[6])
        elif len(arguments) == 5 and arguments[0] == "compare":
            compare(*map(pathlib.Path, arguments[1:]))
        else:
            sys.exit(__doc__)
    except record.Bad as reason:
        sys.exit(f"cut.py: {reason}")


if __name__ == "__main__":
    main(sys.argv[1:])
