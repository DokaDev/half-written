#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Puts single mistakes into copies of store/ and tests/ and sees whether the tests notice.

Runs in the container: ./dev tests/mistakes.py [part of a name]
As many at the same time as the container has processors, each in a copy below build/. All of
them take about 40 minutes with five processors. A run that is stopped leaves its folder there,
build/mistakes-*.
A line of the result: number, file, mistake, then the tests that noticed, or "NOT NOTICED".
Mistakes that no test can notice on a disk that keeps its promises have the reason with them.
A test that is ended by the limit has noticed nothing. Where that is all that a mistake does, the
line says that it does not end, and how long it was left alone.
Fails if another one is not noticed, or if one of these is.
"""
import collections
import concurrent.futures
import os
import queue
import re
import shutil
import signal
import subprocess
import sys
import tempfile

# In seconds of processor time for each of the three programs, which need up to 30 without a mistake.
LIMIT = 120

PROGRAMS = "tests", "cuts_test", "nonsense"

# For a mistake that goes round for ever inside of the store. In seconds too, and more than ten times
# what the longest of the tests takes that come to it.
LEFT_ALONE = 200
DOES_NOT_END = "does not end, and does not call the disk, so that no test can stop it"

S = "store/store.zig"
FREE = "store/free_blocks.zig"
PLACE = "store/in_place.zig"
NEW = "store/new_place.zig"
COPY = "store/copy_on_write.zig"
RING = "store/ring.zig"
JOURNAL = "store/journal.zig"
LOG = "store/append.zig"
LAYOUT = "store/layout.zig"
DISK = "tests/disk.zig"
HISTORY = "tests/history.zig"
CUTS = "tests/cuts.zig"

ONE_SECTOR = "it is one sector, and that is old or new as a whole on the disks of these tests"

# (file, name, text as it is, text with the mistake). The text has to be there exactly once.
# A fifth entry says why it is not noticed.
MISTAKES = [
    (S, "flush: sent before the writes have ended", "            try s.settle();\n            try s.disk.flush();\n", "            try s.disk.flush();\n"),
    (S, "memory used again before the writes have ended", "            pieces = try s.planAll(changes, &room);\n            try s.settle();\n", "            pieces = try s.planAll(changes, &room);\n"),
    (S, "read before the writes have ended", "            if (at > length) return error.OutOfRange;\n            try s.settle();\n", "            if (at > length) return error.OutOfRange;\n"),
    (S, "open: does not wait for the writes of a broken store", "            // Those of a store that is broken.\n            try disk.wait();\n", ""),
    (S, "checksum: not compared", "Sum.hash(into) != block.sum) return error.Damaged", "Sum.hash(into) != block.sum and s.number == 0xffffffffffffffff) return error.Damaged"),
    (S, "checksum: over all but the last sector of a block", "Sum.hash(piece.content[i * block_size ..][0..block_size])", "Sum.hash(piece.content[i * block_size ..][0 .. block_size - 8])"),
    (S, "a block whose checksum is wrong counts as there", "                error.Damaged => false,\n", "                error.Damaged => true,\n"),
    (S, "blocks of a group: only the first entry is compared", "                if (entry.number != number) continue;\n                if (!s.canBe(entry)) return false;", "                if (entry.number != number) continue;\n                if (entry != &@as(*const [layout.entries_in_sector]Entry, @ptrCast(sector))[0]) break;\n                if (!s.canBe(entry)) return false;"),
    (S, "group: same number for the next one", "            s.number += 1;\n", ""),
    (S, "entry: keeps the number of the older group", "            piece.new.number = s.number;\n", ""),
    (S, "start: numbers begin again at 1", "                if (entry.number <= layout.most_number) s.number = @max(s.number, entry.number + 1);\n", ""),
    (S, "start: blocks in use taken for free", "|block| s.parts.blocks[block.place] = .used;\n            }", "|block| s.parts.blocks[block.place] = .free;\n            }"),
    (S, "start: entries are not checked", "                if (!s.canBe(entry)) {\n", "                if (false) {\n"),
    (S, "table: a changed sector is given only once", "                changed.* = false;\n            }\n        }\n\n        pub fn readTable", "            }\n        }\n\n        pub fn readTable",
     "it is given once more with every later group: more writes, the same content"),
    (S, "table: only the first changed sector is given", "                changed.* = false;\n            }\n        }\n\n        pub fn readTable", "                changed.* = false;\n                break;\n            }\n        }\n\n        pub fn readTable"),
    (S, "write: old content of the first block is lost", "                    if (from != 0 and piece.first < old_count)", "                    if (false and piece.first < old_count)"),
    (S, "write: old content of the last block is lost", "                    if (to % block_size != 0 and last < old_count and", "                    if (false and last < old_count and"),
    (S, "write: a block after the last old one is read", "                    if (to % block_size != 0 and last < old_count and", "                    if (to % block_size != 0 and last <= old_count and"),
    (S, "content: neighbours that are none in one write", "blocks[to].place == blocks[to - 1].place + 1) continue;", "blocks[to].place > blocks[to - 1].place) continue;"),
    (S, "change after an error of the disk", "            if (s.broken) return error.Broken;\n            var room", "            var room"),
    (S, "new store: other sectors written while the older one still counts", "    try disk.write(0, first);\n    try disk.wait();\n    try disk.flush();\n    var sector = places.table;", "    var sector = places.table;"),
    (S, "new store: no flush after the older one is erased", "    try disk.write(0, first);\n    try disk.wait();\n    try disk.flush();\n    var sector = places.table;", "    try disk.write(0, first);\n    try disk.wait();\n    var sector = places.table;"),
    (S, "new store: no flush before sector 0", "    try disk.wait();\n    try disk.flush();\n\n    @memset(first, 0);", "    try disk.wait();\n\n    @memset(first, 0);"),
    (S, "new store: table not erased", "    while (sector < table_end) {", "    while (sector < table_end and false) {"),
    (S, "sector 0: checksum not compared", "    if (sum != Sum.hash(std.mem.asBytes(&super))) return error.NoStore;\n", "    if (sum == 0) return error.NoStore;\n"),

    (FREE, "old blocks are free at once", "s.release(block, .leaving)", "s.release(block, .free)"),
    (FREE, "old blocks are never free again", "            if (!kept) s.release(block, .leaving);\n", "            _ = kept;\n            _ = block;\n"),
    (FREE, "blocks that stay are freed too", "(i < over or i < piece.first or i >= piece.end)", "(i < over or i < piece.first)"),
    (FREE, "full disk: no look at how many are free", "    if (needed > s.free + s.leaving + s.left) return error.Full;\n", ""),
    (FREE, "full disk: refused although confirming would help", "needed > s.free + s.leaving + s.left)", "needed > s.free)"),
    (FREE, "full disk: refused although confirming twice would help", "needed > s.free + s.leaving + s.left)", "needed > s.free + s.left)"),
    (FREE, "full disk: not confirmed before the old blocks are used", "    while (needed > s.free) {", "    while (needed > s.free and false) {"),
    (FREE, "full disk: nothing to confirm, so the older root stays", "        s.open_group = true;\n", "", DOES_NOT_END),

    (FREE, "over the old ones: these are free as well", "(i < over or i < piece.first or i >= piece.end)", "(i < piece.first or i >= piece.end)"),
    (FREE, "over the old ones: counted as if all were new", "piece.end -| @max(piece.first, keptBlocks(s, piece))", "piece.end - piece.first"),

    (PLACE, "blocks behind a shorter file stay in use", "|block| s.release(block, .free);", "|block| s.release(block, .used);"),
    (PLACE, "full disk: one block too late", "    if (needed > s.free) return error.Full;", "    if (needed > s.free + 1) return error.Full;"),

    (NEW, "entries before the content", "        try s.flush(.content);\n        try s.giveTable();\n", "        try s.giveTable();\n        try s.flush(.content);\n"),
    (NEW, "entries always at the same place", "        copy.* ^= 1;\n        try s.give(place(s, i, copy.*), bytes", "        try s.give(place(s, i, copy.*), bytes"),
    (NEW, "start: the older entries count", "number(other) > number(sector)", "number(other) < number(sector)"),
    (NEW, "start: the content is not compared", "        if (try s.contentFits(sector, newest)) continue;", "        if (try s.contentFits(sector, newest) or true) continue;"),
    (NEW, "start: entries without their content are not erased", "        try s.give(place(s, i, copy.*), other);\n        erased = true;\n", "        erased = false;\n"),
    (NEW, "start: the second place is read as the first", "copy * s.parts.changed.len", "copy * (s.parts.changed.len - 1)"),

    (COPY, "root before the table and the content", "    if (!sums) try s.flush(.content);\n    root.number = s.number;\n    if (sums) root.sum = root.sumOf();\n    s.root ^= 1;\n    try s.give(rootPlace(s, s.root), &s.parts.other[0]);\n", "    root.number = s.number;\n    if (sums) root.sum = root.sumOf();\n    s.root ^= 1;\n    try s.give(rootPlace(s, s.root), &s.parts.other[0]);\n    if (!sums) try s.flush(.content);\n"),
    (COPY, "nonsense: number of a root not looked at", " or root.number > layout.most_number) return false", ") return false"),
    (COPY, "nonsense: a root may lead anywhere", "if (block.place / s.shape.way.tableCopies() != i) return false;", "if (block.place / s.shape.way.tableCopies() != i and false) return false;"),
    (S, "nonsense: number of an entry not looked at", "            if (entry.number > layout.most_number) return false;\n", "",
     "both places of a sector of the table then have the same highest number, and the older one can be taken: only wrong files, and only after this damage"),
    (S, "nonsense: a number that is too high is counted on", "if (entry.number <= layout.most_number) s.number = @max(s.number, entry.number + 1);", "s.number = @max(s.number, entry.number +| 1);"),
    (S, "nonsense: size of an entry not looked at", " or entry.size > layout.file_blocks * s.shape.blockSize()) return false", ") return false"),
    (S, "nonsense: places of an entry not looked at", "                if (block.place >= if (s.shape.way == .append) s.places.ring_sectors else s.shape.blocks) return false;\n", "                if (block.place == 0xffffffff) return false;\n"),
    (S, "nonsense: a block that two files have is given back twice", "            if (s.parts.blocks[block.place] != .used) return;\n", ""),
    (COPY, "no flush before the root", "    if (!sums) try s.flush(.content);\n", ""),
    (COPY, "table written over in place", "        const place = nextPlace(s, i, block.place);\n", "        const place = if (s.shape.way.keepsBoth()) nextPlace(s, i, block.place) else block.place;\n"),
    (COPY, "root always at the same place", "    s.root ^= 1;\n    try s.give", "    try s.give"),
    (COPY, "start: the older root counts", "rootOf(s, 1).number > rootOf(s, 0).number", "rootOf(s, 1).number < rootOf(s, 0).number"),
    (COPY, "start: checksum of the root not compared", "    if (s.shape.way.hasSums() and root.sum != root.sumOf()) return false;\n", "", ONE_SECTOR),
    (COPY, "start: checksum of the table not compared", " or Sum.hash(sector) != block.sum) return false;", ") return false;"),
    (COPY, "start: the content is not compared", "        if (!try s.contentFits(sector, root.number)) return false;\n", ""),
    (COPY, "start: a root without its table is not erased", "        try s.give(rootPlace(s, later), &s.parts.other[later]);\n        try s.flush(.erased);\n", ""),
    (COPY, "both roots: table written over where the older root leads to", "place != now and place != first + s.parts.copies[i]", "place != now"),
    (COPY, "both roots: place in the older root not kept up to date", "        if (s.shape.way.keepsBoth()) s.parts.copies[i] = @intCast(block.place % 3);\n", ""),
    (COPY, "both roots: after a start nothing is known of the older one", "    if (s.shape.way.keepsBoth()) try keepOlder(s, s.root == later and there[later ^ 1]);\n", "    if (s.shape.way.keepsBoth()) try keepOlder(s, false);\n"),
    (COPY, "both roots: after a start the blocks of the older one are free", "        s.keepBlocks(sector);\n", ""),
    (S, "both roots: blocks of the older one are free at once", "                .leaving => if (keep) .left else .free,\n", "                .leaving => .free,\n"),
    (S, "both roots: blocks of the older one counted as free too early", "s.free += if (keep) s.left else s.leaving;", "s.free += s.left + s.leaving;"),
    (COPY, "start: root of another store counts", "root.magic != Root.right_magic or root.id != s.shape.id", "root.magic != Root.right_magic",
     "a new store writes over both roots and flushes that: only a disk that ignores it could give one back"),

    (RING, "what goes over the end is not written at the start", "    if (first < bytes.len) try s.give(s.places.ring, bytes[first..]);\n", ""),
    (RING, "what goes over the end is written behind it", "    const first = @min(bytes.len, @as(usize, s.places.ring_sectors - position) * sector_size);\n    try s.give", "    const first = bytes.len;\n    try s.give"),
    (RING, "what goes over the end is not read at the start", "    if (first < into.len) try s.get(s.places.ring, into[first..]);\n", ""),
    (RING, "goes round one sector too early", "sectors) % s.places.ring_sectors)", "sectors) % (s.places.ring_sectors - 1))"),
    (RING, "goes round one sector too late", "sectors) % s.places.ring_sectors)", "sectors) % (s.places.ring_sectors + 1))"),
    (RING, "distance over the end one too small", "s.places.ring_sectors - from + to;", "s.places.ring_sectors - from + to - 1;"),

    (JOURNAL, "end before the group", "    if (!hasSum(s.shape.way)) try s.flush(.group);\n\n    const end = newHeader(s, &s.parts.other[1], .end);\n    end.count = s.group_sectors;\n    try append(s, &s.parts.other[1]);\n", "    const end = newHeader(s, &s.parts.other[1], .end);\n    end.count = s.group_sectors;\n    try append(s, &s.parts.other[1]);\n    if (!hasSum(s.shape.way)) try s.flush(.group);\n"),
    (JOURNAL, "no flush before the end", "    if (!hasSum(s.shape.way)) try s.flush(.group);\n", ""),
    (JOURNAL, "emptied: no flush after what was copied to its place", "        not_home.* = false;\n    }\n    try s.flush(.home);\n", "        not_home.* = false;\n    }\n"),
    (JOURNAL, "full: one sector too late", "    if (s.ring.used + sectorsFor(s, pieces, true) <= in_all) return;\n    // The group", "    if (s.ring.used + sectorsFor(s, pieces, true) <= in_all + 1) return;\n    // The group"),
    (JOURNAL, "full: room for the end is not counted", "    return sectors + 2;", "    return sectors + 1;"),
    (JOURNAL, "full: the open group is not counted", "will_be or changed and with_open_group", "will_be or changed and with_open_group and false"),
    (JOURNAL, "full: emptied in the middle of a group", "    try s.confirm();\n    if (s.ring.used + sectorsFor", "    if (s.ring.used + sectorsFor"),
    (JOURNAL, "a change larger than the journal", "    if (alone > in_all) return error.TooLarge;\n", "    if (alone == 0) return error.TooLarge;\n"),
    (JOURNAL, "full disk: no look at how many blocks are free", "        if (needed > s.free) return error.Full;\n", "        if (needed == 0xffff_ffff) return error.Full;\n"),
    (JOURNAL, "emptied: start sector before the content is home", "    try s.flush(.home);\n    try begin(s);\n}", "    try begin(s);\n    try s.flush(.home);\n}"),
    (JOURNAL, "emptied: entries are not brought home", "        try s.give(s.places.table + i, table[i * sector_size ..][0..sector_size]);\n        not_home.* = false;", "        if (table.len == i) try s.settle();\n        not_home.* = false;"),
    (JOURNAL, "emptied: content is not brought home", "        try s.give(s.places.content + block * s.shape.block_sectors, s.parts.spare);\n        moved.* = 0;", "        if (block == s.parts.moved.len) try s.settle();\n        moved.* = 0;"),
    (JOURNAL, "emptied: start sector not written", "    try s.give(s.places.start, sector);\n    try s.flush(.start);\n}", "}"),
    (JOURNAL, "emptied: start sector with the number of the group before", ".{ .number = s.number, .tail", ".{ .number = s.number - 1, .tail"),
    (JOURNAL, "a freed block is still looked for in the journal", "            s.parts.moved[block.place] = 0;\n", "",
     "its old content is brought home too: one write more, and nobody reads a free block"),
    (JOURNAL, "newest content of a block one sector off", "1 + ring.after(s, s.ring.head, 1 + sectors)", "1 + ring.after(s, s.ring.head, sectors)"),
    (JOURNAL, "repair: only the first record", "    while (done < sectors) {\n        const header", "    if (done < sectors) {\n        const header"),
    (JOURNAL, "repair: last group left out", "        sectors += length;\n        number += 1;\n    }\n", "        if (try groupAt(s, start.tail, sectors + length, number + 1) == null) break;\n        sectors += length;\n        number += 1;\n    }\n"),
    (JOURNAL, "repair: everything twice", "    while (done < sectors) {\n        const header", "    var again = sectors > 0;\n    while (done < sectors or again) {\n        if (done == sectors) {\n            done = 0;\n            again = false;\n        }\n        const header",
     "the same content goes to the same places, and nothing reads them in between"),
    (JOURNAL, "repair: in the other order, oldest group last", "    if (sectors > 0) try s.flush(.home);\n", "    if (try groupAt(s, start.tail, 0, start.number)) |length| {\n        done = 0;\n        while (done < length) {\n            const header = (try headerAt(s, start.tail, done)).?;\n            done += 1;\n            for (header.runs[0..if (header.kind == .sectors) header.count else 0]) |run| for (0..run.sectors) |i| {\n                try s.settle();\n                try ring.read(s, ring.after(s, start.tail, done), s.parts.work[0..sector_size]);\n                try s.give(run.home + i, s.parts.work[0..sector_size]);\n                done += 1;\n            };\n        }\n    }\n    if (sectors > 0) try s.flush(.home);\n"),
    (JOURNAL, "repair: no flush before the start sector", "    if (sectors > 0) try s.flush(.home);\n", ""),
    (JOURNAL, "repair: number of the discarded group used again", "    s.number = highest + 1;\n", "    s.number = highest;\n"),
    (JOURNAL, "repair: a group without its end counts", "        const header = try headerAt(s, tail, offset + length) orelse return null;\n        if (header.number != number) return null;", "        const header = try headerAt(s, tail, offset + length) orelse return if (length > 0) length else null;\n        if (header.number != number) return if (length > 0) length else null;"),
    (JOURNAL, "repair: number of the group not compared", "        if (header.number != number) return null;\n", "        if (header.number == 0 and number > 0) return null;\n"),
    (JOURNAL, "repair: journal of another store counts", "header.magic != Header.right_magic or header.id != s.shape.id) return null;", "header.magic != Header.right_magic) return null;"),
    (JOURNAL, "damage: group of another store counts as a later one", "header.magic != Header.right_magic or header.id != s.shape.id) return 0;", "header.magic != Header.right_magic) return 0;"),
    (JOURNAL, "repair: length at the end not compared", "return if (length > 0 and header.count == length) length + 1 else null", "return length + 1"),
    (JOURNAL, "nonsense: an end alone is a group", "if (length > 0 and header.count == length)", "if (header.count == length)"),
    (JOURNAL, "nonsense: number in the start sector not looked at", " or start.number > layout.most_number) return error.NoStore", ") return error.NoStore"),
    (JOURNAL, "nonsense: more runs than there can be", "        if (header.count > most_runs) return null;\n", ""),
    (JOURNAL, "nonsense: a run may begin before the table", "run.home < s.places.table or ", ""),
    (JOURNAL, "nonsense: a run may go over the end of the store", " or run.sectors > s.places.end - run.home) return null;", ") return null;"),
    (JOURNAL, "nonsense: a group may be longer than the journal", "            if (offset + length + 1 + sectors >= s.places.ring_sectors) return null;\n", "",
     "its end is then looked for behind the journal and not found; only more is read, on a large disk very much more"),
    (JOURNAL, "start sector: checksum not compared", "    if (hasSum(s.shape.way) and start.sum != start.sumOf()) return error.NoStore;\n", ""),
    (JOURNAL, "nonsense: tail outside of the journal", " or start.tail >= s.places.ring_sectors or", " or",
     "places are counted all around the journal, so it leads to a place where no group is found: an older state, and nobody asks for that where the start sector has no checksum"),
    (JOURNAL, "damage: a journal that was cut off counts as damaged", "    s.lost = highest > number;\n", "    s.lost = highest >= number;\n"),
    (JOURNAL, "damage: not said", "    s.lost = highest > number;\n", ""),
    (JOURNAL, "damage: numbers after the missing group used again", "    const highest = try ring.highest(s, sectors, number, numberIn);\n    s.lost = highest > number;\n", "    s.lost = try ring.highest(s, sectors, number, numberIn) > number;\n    const highest = number;\n"),
    (JOURNAL, "damage: a number that is too high counts too", "header.number -% s.number < s.places.ring_sectors", "header.number >= s.number"),
    (JOURNAL, "checksum: not compared", "    return sum.final() == right;\n", "    return sum.final() == right or true;\n"),
    (JOURNAL, "checksum: last sector of a record not in it", "    if (hasSum(s.shape.way)) header.sum = Sum.hash(record);\n", "    if (hasSum(s.shape.way)) header.sum = Sum.hash(record[0 .. record.len - sector_size]);\n"),
    (JOURNAL, "checksum: content of the entries not compared", "        if (s.shape.way == .journal_entries_sum and\n", "        if (false and\n"),
    (JOURNAL, "checksum: content compared for every group, not only the last", " and\n            try ring.highest(s, sectors + length, number, numberIn) == number) break;", ") break;"),

    (LOG, "needed room: what always has to stay free is not", "    while (s.ring.used + needed + longest(s) > in_all) try", "    while (s.ring.used + needed > in_all) try"),
    (LOG, "full: not noticed", "    if (now + needed + longest(s) > in_all) return error.Full;\n", ""),
    (LOG, "full: after the change nothing can be changed any more", "    if (then + 1 + longest(s) > in_all) return error.Full;\n", ""),
    (LOG, "moving: stops when the room for it is in use", "    while (freed < least or s.ring.used - freed + needed + longest(s) > in_all) {", "    while ((freed < least or s.ring.used - freed + needed + longest(s) > in_all) and s.ring.used + longest(s) <= in_all) {"),
    (LOG, "moving: start sector before the moved records", "    try s.flush(.home);\n    try giveStart(s);\n", "    try giveStart(s);\n    try s.flush(.home);\n"),
    (LOG, "moving: start sector not written", "    try s.flush(.home);\n    try giveStart(s);\n", "    try s.flush(.home);\n"),
    (LOG, "moving: last block of a record forgotten", "from_tail <= record.sectors;", "from_tail < record.sectors;"),
    (LOG, "moving: entry without blocks in the record forgotten", "        var needed = entry.number == old.number;", "        var needed = false;"),
    (LOG, "moving: checksum of the block not looked at", "            try s.readBlock(block.*, s.parts.work[(record.sectors * sector_size)..][0..block_size]);", "            s.readBlock(block.*, s.parts.work[(record.sectors * sector_size)..][0..block_size]) catch |err| if (err != error.Damaged) return err;",
     "the checksum is moved along with the content, so whoever reads the file still finds it"),
    (LOG, "nonsense: entries of a record not looked at", "file >= s.shape.files or !s.canBe(entry)", "file >= s.shape.files or !s.canBe(entry) and false"),
    (LOG, "nonsense: a file with too high a number", "if (file >= s.shape.files or !s.canBe(entry))", "if (file == 0xffffffff or !s.canBe(entry))"),
    (LOG, "nonsense: more files than a record has", "    if (record.count > layout.files_at_once) return false;\n", ""),
    (LOG, "start sector: checksum not compared", " or start.sum != start.sumOf()", ""),
    (LOG, "nonsense: tail outside of the log", " or start.tail >= in_all) return error.NoStore", ") return error.NoStore"),
    (LOG, "nonsense: a record may be longer than any", "    return record.sectors < longest(s);\n", "    return true;\n"),
    (LOG, "damage: a log that was cut off counts as damaged", ".safe = s.log.safe };", ".safe = s.log.last };"),
    (LOG, "damage: a log without any damage counts as damaged", "safeIn) > s.log.last;", "safeIn) >= s.log.last;"),
    (LOG, "damage: not said", "safeIn) > s.log.last;", "safeIn) > s.log.last and false;"),
    (LOG, "damage: records that were found at the start are not safe", "    try giveStart(s);\n    s.log.safe = s.log.last;\n", "    try giveStart(s);\n",
     "until the next confirmation a damaged log is taken for one that was cut off"),
    (RING, "damage: not all around to the tail", "    while (done < s.places.ring_sectors) {", "    while (done < s.places.ring_sectors / 2) {"),
    (RING, "damage: beside an unreadable sector nothing is read", "        } else for (0..count) |i| {", "        } else for (0..0) |i| {"),
    (LAYOUT, "both roots in the same 4096 bytes", "pub const root_distance = 8;", "pub const root_distance = 1;",
     "on the disks of these tests a cut hits only the sectors that are being written"),
    (LOG, "record: number of the one before not compared", " or record.before != s.log.last) break;", ") break;"),
    (LOG, "record: lowest number not compared", "        if (at == start.end and record.number < start.lowest) break;\n", ""),
    (LOG, "record: numbers used again after a start", "(@max(start.lowest, s.log.last) >> 32) + 1 << 32", "s.log.last + 1"),
    (LOG, "record: checksum of the header not compared", " or record.sum != record.sumOf()) return false;", ") return false;"),
    (LOG, "record: content not compared", " or !try blocksFit(s, record, at)) break;", ") break;"),
    (LOG, "record: log of another store counts", "record.id != s.shape.id or ", ""),
    (LOG, "record: goes on over what is in use", "        if (1 + record.sectors > in_all - s.ring.used or ", "        if (",
     "the numbers go up from one record to the next, so the chain ends before the first one comes again"),

    (DISK, "wait does nothing", "                    if (version.ended == none) version.ended = d.time;\n", "                    if (version.ended == none and d.time == 0) version.ended = d.time;\n"),
    (DISK, "flush covers what is still under way", "                    if (version.ended == none) continue;\n                    version.safe", "                    version.safe"),
    (DISK, "error of a write never comes", "            d.write_failed = true;\n", ""),
    (DISK, "flush covers nothing", "                    version.safe = true;\n                    version.may_tear = false;", "                    version.may_tear = false;"),
    (DISK, "an older content stays possible after a flush", "                    if (newest >= first and all.items[newest].older != none) d.forget(newest);\n", "                    if (newest >= first and all.items[newest].older == none) d.forget(newest);\n"),
    (DISK, "a content is forgotten although a later one is not safe", "if (all[v].safe) safe_since = @max(safe_since, all[v].given);", "safe_since = @max(safe_since, all[v].given);"),
    (DISK, "only the newest content is possible", "        if (!d.isOpen(sector)) return newest.content;", "        if (!d.isOpen(sector) or true) return newest.content;"),
    (DISK, "in order: never everything", "d.choices.?.content(unsafe + 1);", "d.choices.?.content(unsafe);"),
    (DISK, "in order: never nothing", "d.choices.?.content(unsafe + 1);", "1 + d.choices.?.content(unsafe);"),
    (DISK, "torn: never unreadable", "if (chosen == whole) unreadable else mixed", "if (chosen == whole) newest.content else mixed"),
    (DISK, "torn: halves of the same content", "d.mix(d.contentAt(sector, one), d.contentAt(sector, other + @intFromBool(other >= one)))", "d.mix(d.contentAt(sector, one), d.contentAt(sector, one + 0 * other))"),
    (DISK, "torn: only with the oldest version", "const one = pair / (whole - 1);", "const one = 0 * pair;"),
    (DISK, "torn: only writes of one sector", "d.kind == .no_whole_writes and write_.count > 1", "d.kind == .no_whole_writes and write_.count == 1"),
    (DISK, "the same bytes counted as two contents", "        for (d.newest) |newest| d.withoutDoubles(newest);\n", ""),
    (DISK, "write to a sector that is still being written", "                    if (d.strict and all.items[newest.*].ended == none) return error.StillUnderWay;\n", ""),
    (DISK, "read of a sector that is still being written", "        if (d.strict and newest.ended == none) return error.StillUnderWay;\n", ""),
    (DISK, "memory changed before the wait", "                    return error.ChangedBeforeWait;", "                    {}"),
    (DISK, "counts too many disks after a second cut", "        if (first == whole)\n            d.stands_for /= @floatFromInt(count)\n        else if", "        if (first == whole)\n            d.stands_for = d.stands_for\n        else if"),

    (HISTORY, "files that belong together are not compared", "        if (!after and !before) found.worse(.not_noticed, .apart);\n", "        if (!after and !before and false) found.worse(.not_noticed, .apart);\n"),
    (HISTORY, "older than confirmed is right", "        if (!any(all.items, may, confirmed, begun)) found.worse(.older_than_confirmed, .older);\n", ""),
    (HISTORY, "content is not compared", "return std.mem.eql(u8, content.?[part[0]..][0..part[1].len], part[1]);", "return content.?[part[0]..][0..part[1].len].len == part[1].len;"),
    (HISTORY, "a file that cannot be read is right", "            found.worse(.noticed, .damaged);\n            continue;", "            continue;"),

    (CUTS, "a place counts more disks than it has", "            const found = try c.leaf(&disk, start, mark);\n", "            disk.stands_for *= 2;\n            const found = try c.leaf(&disk, start, mark);\n"),
    (CUTS, "shorter change: what it wrote is not compared", "            if (std.mem.eql(u8, c.buffer[0..got], &content)) return null;", "            if (got == content.len) return null;"),
    (CUTS, "a false alarm is not one", "return if (s.lost and keeps_promises) error.FalseAlarm else s;", "return if (s.lost and keeps_promises and disk.sectors() == 0) error.FalseAlarm else s;",
     "there is none, and a store that gives one is noticed by the lives too"),
    (CUTS, "no cut in the repair", "disk.cuts_left = c.plan.cuts_in_repair;", "disk.cuts_left = 0;"),
    (CUTS, "places just after a flush in place of before it", "c.operations.items[n] != .flush) continue;", "c.operations.items[n - 1] != .flush) continue;"),
]


def workers():
    """As many as the container may use processors: its limit is a share of time, not a number of processors."""
    allowed = len(os.sched_getaffinity(0))
    with open("/sys/fs/cgroup/cpu.max") as f:
        quota, period = f.read().split()
    return allowed if quota == "max" else max(1, min(allowed, int(quota) // int(period)))


def build(folder, program):
    """Builds one of the programs with the tests. None if a check that is made while building fails."""
    binary = os.path.join(folder, program + ".bin")
    command = ["zig", "test", "-Odebug", "--test-no-exec", "-femit-bin=" + binary,
               "--cache-dir", os.path.join(folder, "cache"),
               "--dep", "store", "--dep", "changes", "-Mroot=tests/" + program + ".zig",
               "--dep", "options", "-Mstore=store/store.zig", "--dep", "store", "-Mchanges=tests/changes.zig", "-Moptions=options.zig"]
    done = subprocess.run(command, cwd=folder, capture_output=True, text=True)
    if done.returncode != 0:
        raise RuntimeError("does not build: " + done.stderr[:1500])
    return binary


class AtLimit(RuntimeError):
    pass


def test(folder, sources, limit=LIMIT):
    """The names of the tests that failed. A test that stops the program says so. One that ended for want of
    time or memory shows nothing: it does not count, and if no other failed the mistake was not tried."""
    # All files, also the unchanged ones: the last mistake may have been in another one.
    for name, text in sources.items():
        with open(os.path.join(folder, name), "w") as f:
            f.write(text)
    failed, unclear = [], []
    for program in PROGRAMS:
        limited = ["sh", "-c", f'ulimit -c 0; ulimit -St {limit}; exec "$0"', build(folder, program)]
        run = subprocess.run(limited, cwd=folder, text=True, errors="replace",
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        # A test writes "1/30 file.test.name..." when it begins, and "OK" or "FAIL (error)" at its end.
        tests = re.split(r"^\d+/\d+ \w+\.(?:test\.)?", run.stdout, flags=re.M)[1:]
        for number, text in enumerate(tests, 1):
            name = text.split("...")[0]
            found = re.search(r"^(?:.*\.\.\.)?FAIL \((\w+)\)$", text, re.M)
            is_last = number == len(tests)
            if is_last and run.returncode == -signal.SIGXCPU:
                unclear.append(f"{name} (time)")
            elif found and found.group(1) == "OutOfMemory" or is_last and run.returncode == -signal.SIGKILL:
                unclear.append(f"{name} (memory)")
            elif found:
                failed.append(f"{name} ({found.group(1)})")
            elif is_last and run.returncode < 0:
                failed.append(f"{name} (stops)")
        if run.returncode != 0 and not failed and not unclear:
            raise RuntimeError(f"{program} ended with {run.returncode}: {run.stdout[-1500:]}")
    if unclear and not failed:
        raise AtLimit("; ".join(unclear))
    return failed


def main():
    wanted = sys.argv[1] if len(sys.argv) > 1 else ""
    chosen = [(n, m) for n, m in enumerate(MISTAKES, 1) if wanted in m[0] + ": " + m[1]]
    if not chosen:
        sys.exit("no mistake with this text")
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    count = collections.Counter()
    by_test = collections.Counter()
    alone = collections.Counter()
    os.makedirs(os.path.join(root, "build"), exist_ok=True)
    # The repository may change while this runs, so all copies are made from a first one.
    with (tempfile.TemporaryDirectory(prefix="mistakes-", dir=os.path.join(root, "build")) as below,
          concurrent.futures.ThreadPoolExecutor(workers()) as pool):
        first = os.path.join(below, "first")
        for part in "store", "tests":
            shutil.copytree(os.path.join(root, part), os.path.join(first, part))
        with open(os.path.join(first, "options.zig"), "w") as f:
            f.write("pub const can_leave_out = true;\n")
        sources = {}
        for name in dict.fromkeys(mistake[0] for mistake in MISTAKES):
            with open(os.path.join(first, name)) as f:
                sources[name] = f.read()
        wrong_text = [f"{number} {file}: {name}: the text is there {sources[file].count(right)} times"
                      for number, (file, name, right, *_) in enumerate(MISTAKES, 1) if sources[file].count(right) != 1]
        if wrong_text:
            sys.exit("\n".join(wrong_text))

        free = queue.SimpleQueue()
        for number in range(workers()):
            folder = os.path.join(below, str(number))
            shutil.copytree(first, folder)
            free.put(folder)
        failed = test(first, sources)
        if failed:
            sys.exit(f"without a mistake: {failed}")

        def put_in(mistake):
            file, name, right, wrong, *reason = mistake
            folder = free.get()
            try:
                return test(folder, sources | {file: sources[file].replace(right, wrong)},
                            LEFT_ALONE if reason == [DOES_NOT_END] else LIMIT)
            except RuntimeError as error:
                return error
            finally:
                free.put(folder)

        results = pool.map(put_in, [mistake for _, mistake in chosen])
        for (number, (file, name, _, _, *reason)), failed in zip(chosen, results):
            if reason == [DOES_NOT_END] and isinstance(failed, AtLimit) and "(memory)" not in str(failed):
                count["does not end"] += 1
                print(f"{number:3} {file}: {name}: {DOES_NOT_END}: left alone for {LEFT_ALONE} seconds in each of: "
                      + str(failed).replace(" (time)", ""), flush=True)
                continue
            if reason == [DOES_NOT_END]:
                reason = []
            if isinstance(failed, RuntimeError):
                if isinstance(failed, AtLimit):
                    failed = f"ended at a limit: {failed}"
                count["NOT TRIED"] += 1
                print(f"{number:3} {file}: {name}: NOT TRIED, {failed}", flush=True)
                continue
            by_test.update(what.rsplit(" (", 1)[0] for what in failed)
            if len(failed) == 1:
                alone.update(what.rsplit(" (", 1)[0] for what in failed)
            says = "; ".join(failed)
            if reason:
                count["NOTICED ALTHOUGH IT SHOULD NOT BE" if failed else "not noticed, with a reason"] += 1
                says = f"NOTICED by {says}, but should not be: " * bool(failed) + "not noticed: " + reason[0]
            else:
                count["noticed" if failed else "NOT NOTICED"] += 1
            print(f"{number:3} {file}: {name}: {says or 'NOT NOTICED'}", flush=True)
    print(f"{len(chosen)} put in: " + ", ".join(f"{n} {what}" for what, n in count.items()))
    print("noticed by: " + ", ".join(f"{name} {n}" for name, n in by_test.most_common()))
    print("noticed by no other test: " + (", ".join(f"{name} {n}" for name, n in alone.most_common()) or "none"))
    sys.exit(count["noticed"] + count["not noticed, with a reason"] + count["does not end"] != len(chosen))


if __name__ == "__main__":
    main()
