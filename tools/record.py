#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The record that QEMU (blklogwrites) makes of an NVMe disk.

record.py list RECORD                   print it
record.py compare RECORD SERIAL DISK [MODEL]
    compare it with the log of the driver in the serial output, and with what is on the disk afterwards.
    MODEL is what build/kernel/bin/model has printed for the same changes: the driver has to have been told
    exactly the same in the same order, and the files have to be the same.

An entry stands in the record when its write or flush has ended, so the order is the one in which they
have ended for QEMU. The number of entries in sector 0 is only written at a flush.
"""
import collections
import itertools
import pathlib
import re
import struct
import sys
import zlib

SECTOR = 512
MAGIC = 0x6a736677736872
FLUSH = 1

Entry = collections.namedtuple("Entry", "sector sectors crc offset")  # offset of the data in the file


class Bad(Exception):
    pass


def read(data, killed=False):
    """All entries. A flush is None. What stands behind the counted ones is taken as long as it makes sense.
    Sector 0 is written at the first flush, so a QEMU that was killed may have left it empty."""
    magic, version, counted, size = struct.unpack_from("<QQQI", data.ljust(SECTOR, b"\0"))
    if killed and not any(data[:SECTOR]):
        counted = 0
    elif (magic, version, size) != (MAGIC, 1, SECTOR):
        raise Bad("not a record with sectors of 512 bytes")
    entries, at = [], SECTOR
    while at + SECTOR <= len(data):
        sector, sectors, flags, length = struct.unpack_from("<QQQQ", data, at)
        end = at + SECTOR * (1 + sectors)
        is_flush = flags == FLUSH and sector == 0 and sectors == 0
        is_write = flags == 0 and sectors > 0 and end <= len(data)
        if length or any(data[at + 32:at + SECTOR]) or not (is_flush or is_write):
            break
        entries.append(None if is_flush else Entry(sector, sectors, zlib.crc32(data[at + SECTOR:end]), at + SECTOR))
        at = end
    if len(entries) < counted:
        raise Bad(f"entry {len(entries)} of {counted} makes no sense")
    return entries, counted


class Command:
    def __init__(self, sent, write):
        self.sent, self.write, self.ended = sent, write, None  # places in the log


def read_log(text):
    """All commands, the log in the words of the model, and where in it changes begin and are confirmed."""
    commands, told, marks = [], [], []
    for place, line in enumerate(re.findall(r"^LOG (.*?)\r?$", text, re.M)):
        words = line.split()
        if "end" not in words and commands and commands[-1].write is None and commands[-1].ended is None:
            raise Bad(f"the driver went on before the end of a flush, line {place} of the log")
        if words[0] == "wait":
            if any(command.ended is None for command in commands):
                raise Bad(f"a wait returned before the end of everything, line {place} of the log")
            told.append("wait")
        elif words[0] in ("change", "confirmed"):
            told.append(line)
            marks.append((place, words[0], int(words[1])))
        elif words[1] == "end":
            if int(words[0]) >= len(commands):
                raise Bad(f"an end of command {words[0]}, which was not sent, line {place} of the log")
            commands[int(words[0])].ended = place
        else:
            number, kind, *rest = words
            if int(number) != len(commands):
                raise Bad(f"command {number} of the driver's log is out of order")
            commands.append(Command(place, (int(rest[0]), int(rest[1]), int(rest[2], 16)) if kind == "write" else None))
            told.append(" ".join(words[1:]))
    if any(command.ended is None for command in commands):
        raise Bad("the driver has not collected the end of everything")
    return commands, told, marks


def compare_with_model(told, text, model):
    told = told + [line for line in re.findall(r"^(LOST|(?:FILE|OPEN) .*?)\r?$", text, re.M)]
    # What was found in the files stands behind everything else.
    expected = sorted(model.read_text().splitlines(), key=lambda line: line.startswith(("FILE", "OPEN", "LOST")))
    for place, (one, other) in enumerate(itertools.zip_longest(told, expected)):
        if one != other:
            raise Bad(f"line {place}: the kernel has {one}, the model has {other}")
    kinds = collections.Counter(line.split()[0] for line in told)
    print("the same as the model: " + ", ".join(f"{count} {kind}" for kind, count in kinds.items()))


def match(entries, commands):
    """The place in the record of every command. Raises Bad if the two lists do not say the same."""
    places = collections.defaultdict(list)
    for place, entry in enumerate(entries):
        if entry:
            places[entry.sector, entry.sectors, entry.crc].append(place)
    # Equal writes cannot be told apart. They are taken in the order in which they were sent.
    found = [None] * len(commands)
    for number, command in enumerate(commands):
        if command.write:
            if not places[command.write]:
                raise Bad(f"command {number}, {describe(command.write)}, is not in the record")
            found[number] = places[command.write].pop(0)
    left = [place for rest in places.values() for place in rest]
    if left:
        raise Bad(f"entry {min(left)}, {describe(entries[min(left)])}, was not sent")

    # A flush without a write since the last one is not recorded, so a flush has only a stretch of the record
    # where it may be: behind all writes that had ended when it was sent, before all sent when it had ended.
    flushes = [place for place, entry in enumerate(entries) if entry is None]
    ended = sorted((c.ended, found[i]) for i, c in enumerate(commands) if c.write)
    sent = sorted((c.sent, found[i]) for i, c in enumerate(commands) if c.write)
    lowest_behind = [len(entries)] * (len(sent) + 1)
    for i in reversed(range(len(sent))):
        lowest_behind[i] = min(lowest_behind[i + 1], sent[i][1])
    before = after = 0
    low = -1
    extra = []
    previous = None
    for number, command in enumerate(commands):
        if command.write:
            continue
        while before < len(ended) and ended[before][0] < command.sent:
            low = max(low, ended[before][1])
            before += 1
        while after < len(sent) and sent[after][0] < command.ended:
            after += 1
        while flushes and flushes[0] < low:
            extra.append(flushes.pop(0))
        if flushes and flushes[0] < lowest_behind[after]:
            found[number] = flushes.pop(0)
        elif any(c.write and (previous is None or c.sent > previous.ended) and c.ended < command.sent
                 for c in commands[:number]):
            raise Bad(f"command {number}, a flush, is not in the record")
        previous = command
    return found, extra + flushes


def check_order(commands, found):
    """What had ended before something else was sent stands before it."""
    here = sorted((place, number) for number, place in enumerate(found) if place is not None)
    earliest_end = float("inf")
    for place, number in reversed(here):
        if earliest_end < commands[number].sent:
            raise Bad(f"command {number} was sent after the end of one that stands behind it in the record")
        earliest_end = min(earliest_end, commands[number].ended)


def describe(write):
    return f"write {write[0]} {write[1]} {write[2]:08x}"


def compare(record, serial, disk, model=None):
    data = record.read_bytes()
    entries, counted = read(data)
    text = serial.read_text("ascii", "replace")
    commands, told, _ = read_log(text)
    if not commands:
        raise Bad("the driver has sent nothing")
    found, extra = match(entries, commands)
    check_order(commands, found)

    print(f"record: {len(entries)} entries, {counted} of them counted in sector 0")
    parts = [(int(first), name) for first, name in re.findall(r"^PART from (\d+): (.*?)\r?$", text, re.M)]
    if model:
        compare_with_model(told, text, model)
        parts = [(0, "all")]
    print("sent                      in the record                                     collected by the driver")
    print("commands writes flushes   flushes  writes before an    writes before a flush  before the end of")
    print("                                   earlier sent one    sent before their end  such a flush")
    for (first, name), (end, _) in zip(parts, parts[1:] + [(len(commands), "")]):
        part = range(first, end)
        writes = [n for n in part if commands[n].write]
        flushes = [n for n in part if not commands[n].write]
        recorded = [n for n in flushes if found[n] is not None]
        overtaking = sum(any(found[m] > found[n] for m in writes if m < n) for n in writes)
        open_then = [(n, f) for f in recorded for n in writes if commands[n].sent < commands[f].sent < commands[n].ended]
        uncovered = sum(found[n] < found[f] for n, f in open_then)
        collected = sum(commands[n].ended < commands[f].ended for n, f in open_then)
        print(f"{len(part):8} {len(writes):6} {len(flushes):7} {len(recorded):9} {overtaking:17} "
              f"{uncovered:12} of {len(open_then):5} {collected:16}   {name}")

    written = bytearray(disk.stat().st_size)
    for entry in entries:
        if entry:
            start = entry.sector * SECTOR
            written[start:start + entry.sectors * SECTOR] = data[entry.offset:entry.offset + entry.sectors * SECTOR]
    now = disk.read_bytes()
    differ = [s for s in range(len(now) // SECTOR) if now[s * SECTOR:][:SECTOR] != written[s * SECTOR:][:SECTOR]]
    if differ:
        raise Bad(f"the writes of the record in their order lead to another disk, sectors {differ}")

    at_the_end = [place for place in extra if place == len(entries) - 1]
    print(f"flushes that the driver has not sent: {len(extra)}, of these behind everything else: {len(at_the_end)}")
    if len(extra) > len(at_the_end) and " enabled=true" in text:
        raise Bad("flushes from nowhere, although the write cache is on")


def main(arguments):
    try:
        if len(arguments) == 2 and arguments[0] == "list":
            for number, entry in enumerate(read(pathlib.Path(arguments[1]).read_bytes())[0]):
                print(number, describe(entry) if entry else "flush")
        elif len(arguments) in (4, 5) and arguments[0] == "compare":
            compare(*map(pathlib.Path, arguments[1:]))
        else:
            sys.exit(__doc__)
    except Bad as reason:
        sys.exit(f"record.py: {reason}")


if __name__ == "__main__":
    main(sys.argv[1:])
