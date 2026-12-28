// SPDX-License-Identifier: GPL-2.0-or-later
//! Only append: there is nothing but the log.
//!
//! A change is a record at the end of the log: a header with the entries of its files, then the new
//! blocks. The header has a checksum for itself and, in the entries, one for each block. The latest
//! entry of a file counts, and its blocks may be in earlier records. `confirm` is one flush.
//!
//! The repair reads from the start of the log to the first record that does not fit. A record says
//! which number the one before it has, and no number is ever used twice: each start of the store
//! begins with higher ones. The start sector is written for that at each start, with the place
//! where the log ended and the lowest number that may follow there. Otherwise a record that did not
//! count could count later, when the one before it is written once more with the same content.
//! A record also says which one was the last that was safe before it: if that one is not there, the
//! log is damaged and was not cut off, see `highest` in ring.zig.
//!
//! When the end comes near the beginning, what is still needed of the oldest records is written
//! once more at the end, flushed, and the start sector moved behind them; flushed too, before
//! anything there is written over.
const std = @import("std");
const layout = @import("layout.zig");
const ring = @import("ring.zig");
const Entry = layout.Entry;
const Sector = layout.Sector;
const Sum = layout.Sum;
const sector_size = layout.sector_size;

pub const Start = extern struct {
    magic: u64 = right_magic,
    /// Number of the record before the first one.
    before: u64 = 0,
    /// The lowest number for a record at `end`.
    lowest: u64 = 0,
    tail: u32 = 0,
    end: u32 = 0,
    /// Of the whole sector.
    sum: u32 = 0,
    rest: [layout.sector_size - 36]u8 = @splat(0),

    const right_magic = 0xe05b7d1c94a62f38;

    pub fn sumOf(start: *const Start) u32 {
        var copy = start.*;
        copy.sum = 0;
        return Sum.hash(std.mem.asBytes(&copy));
    }
};

pub const Record = extern struct {
    magic: u64 = right_magic,
    id: u64,
    number: u64,
    before: u64,
    /// Number of the last record that was safe when this one was written.
    safe: u64,
    /// Sectors of the blocks after this one.
    sectors: u32 = 0,
    count: u32 = 0,
    sum: u32 = 0,
    reserved: u32 = 0,
    files: [layout.files_at_once]u32 = @splat(0),
    entries: [layout.files_at_once]Entry = @splat(.{}),

    pub const right_magic = 0x2f96a3ce58d7041b;

    pub fn sumOf(record: *const Record) u32 {
        var copy = record.*;
        copy.sum = 0;
        return Sum.hash(std.mem.asBytes(&copy));
    }
};

/// Of the log, beside the ring.
pub const Log = struct {
    /// Number of the last record.
    last: u64 = 0,
    /// Number of the record before the tail.
    before: u64 = 0,
    lowest: u64 = 0,
    end: u32 = 0,
    /// Number of the last record that is safe.
    safe: u64 = 0,
};

pub fn format(disk: anytype, shape: layout.Shape, sector: *align(8) Sector) !void {
    const start: *Start = @ptrCast(sector);
    start.* = .{};
    start.sum = start.sumOf();
    try disk.write(shape.places().start, sector);
}

/// The longest record. So much always stays free, or nothing could be moved out of the way.
fn longest(s: anytype) u32 {
    return 1 + layout.files_at_once * layout.file_blocks * s.shape.block_sectors;
}

/// The most that a file with so many blocks can take after everything old was moved: each block in
/// a record of its own, and one more record with the last entry.
fn mostFor(s: anytype, entry: *const Entry) u32 {
    if (entry.state != Entry.there) return 0;
    return 1 + entry.count(s.shape.blockSize()) * (1 + s.shape.block_sectors);
}

pub fn makeRoom(s: anytype, pieces: anytype) !void {
    var needed: u32 = 1;
    var now: u32 = 0;
    for (s.parts.table) |*entry| now += mostFor(s, entry);
    var then = now;
    for (pieces) |*piece| {
        needed += (piece.end - piece.first) * s.shape.block_sectors;
        then = then + mostFor(s, &piece.new) - mostFor(s, &s.parts.table[piece.file]);
    }
    // With the second one a file can still be removed when the disk is full.
    const in_all = s.places.ring_sectors;
    if (now + needed + longest(s) > in_all) return error.Full;
    if (then + 1 + longest(s) > in_all) return error.Full;
    errdefer s.broken = true;
    while (s.ring.used + needed + longest(s) > in_all) try moveOldest(s, needed);
}

pub fn change(s: anytype, pieces: anytype) !void {
    const block_size = s.shape.blockSize();
    const record = newRecord(s);
    for (pieces) |*piece| {
        for (piece.first..piece.end, 0..) |i, n| {
            piece.new.blocks[i] = .{
                .place = ring.after(s, s.ring.head, 1 + record.sectors),
                .sum = Sum.hash(piece.content[n * block_size ..][0..block_size]),
            };
            record.sectors += s.shape.block_sectors;
        }
        addEntry(record, piece.file, &piece.new);
        s.setEntry(piece);
    }
    try append(s, record);
}

fn newRecord(s: anytype) *Record {
    const bytes = s.parts.record[0..sector_size];
    @memset(bytes, 0);
    const record: *Record = @ptrCast(@alignCast(bytes.ptr));
    record.* = .{ .id = s.shape.id, .number = s.number, .before = s.log.last, .safe = s.log.safe };
    return record;
}

fn addEntry(record: *Record, file: u32, entry: *const Entry) void {
    record.files[record.count] = file;
    record.entries[record.count] = entry.*;
    record.count += 1;
}

fn append(s: anytype, record: *Record) !void {
    record.sum = record.sumOf();
    const sectors = 1 + record.sectors;
    try ring.give(s, s.ring.head, s.parts.record[0 .. sectors * sector_size]);
    s.ring.head = ring.after(s, s.ring.head, sectors);
    s.ring.used += sectors;
    s.log.last = s.number;
    s.number += 1;
}

pub fn confirm(s: anytype) !void {
    try s.flush(.last);
    s.log.safe = s.log.last;
}

/// Moves what is needed of the oldest records to the end, until there is enough room or no room
/// for another one to be moved. An eighth of the log at least, because each call costs two flushes.
/// After a cut in here the room for moving can be in use already, but then nothing is needed any
/// more of the first records, and passing these takes no room.
fn moveOldest(s: anytype, needed: u32) !void {
    const in_all = s.places.ring_sectors;
    const least = @min(in_all / 8, s.ring.used);
    var freed: u32 = 0;
    while (freed < least or s.ring.used - freed + needed + longest(s) > in_all) {
        try s.settle();
        const old: *Record = @ptrCast(@alignCast(&s.parts.other[1]));
        try ring.read(s, s.ring.tail, &s.parts.other[1]);
        if (!canBe(s, old) or old.before != s.log.before) return error.Damaged;
        if (!try moveRecord(s, old)) break;
        s.log.before = old.number;
        s.ring.tail = ring.after(s, s.ring.tail, 1 + old.sectors);
        freed += 1 + old.sectors;
    }
    // Only a disk that does not keep its promises can lead here.
    if (freed == 0) return error.Damaged;
    try s.flush(.home);
    try giveStart(s);
    s.ring.used -= freed;
}

/// False: there is no room for it.
fn moveRecord(s: anytype, old: *const Record) !bool {
    const block_size = s.shape.blockSize();
    const record = newRecord(s);
    for (old.files[0..old.count]) |file| {
        var entry = s.parts.table[file];
        var needed = entry.number == old.number;
        for (entry.blocks[0..entry.count(block_size)]) |*block| {
            if (!isIn(s, block.place, old)) continue;
            needed = true;
            try s.readBlock(block.*, s.parts.work[(record.sectors * sector_size)..][0..block_size]);
            block.place = ring.after(s, s.ring.head, 1 + record.sectors);
            record.sectors += s.shape.block_sectors;
        }
        // Of a file that was removed nothing older is left that would have to be hidden.
        if (!needed or entry.state != Entry.there) continue;
        entry.number = s.number;
        addEntry(record, file, &entry);
    }
    if (record.count == 0) return true;
    if (1 + record.sectors > s.places.ring_sectors - s.ring.used) return false;
    for (record.files[0..record.count], record.entries[0..record.count]) |file, *entry| s.parts.table[file] = entry.*;
    try append(s, record);
    return true;
}

/// Whether this place is in the record at the tail.
fn isIn(s: anytype, place: u32, record: *const Record) bool {
    const from_tail = ring.distance(s, s.ring.tail, place);
    return from_tail >= 1 and from_tail <= record.sectors;
}

fn giveStart(s: anytype) !void {
    try s.settle();
    const start: *Start = @ptrCast(@alignCast(&s.parts.other[0]));
    start.* = .{
        .before = s.log.before,
        .lowest = s.log.lowest,
        .tail = s.ring.tail,
        .end = s.log.end,
    };
    start.sum = start.sumOf();
    try s.give(s.places.start, &s.parts.other[0]);
    try s.flush(.start);
}

pub fn open(s: anytype) !void {
    try s.get(s.places.start, &s.parts.other[0]);
    const start = @as(*const Start, @ptrCast(@alignCast(&s.parts.other[0]))).*;
    const in_all = s.places.ring_sectors;
    if (start.magic != Start.right_magic or start.sum != start.sumOf() or start.tail >= in_all) return error.NoStore;
    @memset(s.parts.table, .{});
    s.ring.tail = start.tail;
    s.log.before = start.before;
    s.log.last = start.before;
    const record: *const Record = @ptrCast(@alignCast(&s.parts.other[1]));
    while (true) {
        const at = ring.after(s, start.tail, s.ring.used);
        s.ring.head = at;
        if (s.ring.used == in_all or !try ring.readIfThere(s, at, &s.parts.other[1])) break;
        if (!canBe(s, record) or record.before != s.log.last) break;
        if (at == start.end and record.number < start.lowest) break;
        if (1 + record.sectors > in_all - s.ring.used or !try blocksFit(s, record, at)) break;
        for (record.files[0..record.count], record.entries[0..record.count]) |file, *entry| s.parts.table[file] = entry.*;
        s.log.last = record.number;
        s.ring.used += 1 + record.sectors;
    }
    // The next record does not count. If a later one says that it was safe, it is damaged.
    s.lost = try ring.highest(s, s.ring.used, s.log.last, safeIn) > s.log.last;
    // Higher than every number that was ever given, also to records that do not count.
    s.log.lowest = (@max(start.lowest, s.log.last) >> 32) + 1 << 32;
    s.log.end = s.ring.head;
    s.number = s.log.lowest;
    try giveStart(s);
    s.log.safe = s.log.last;
}

/// The last record that was safe before the one in this sector. 0: it is no record.
fn safeIn(s: anytype, sector: *align(8) const Sector) u64 {
    const record: *const Record = @ptrCast(sector);
    return if (canBe(s, record)) record.safe else 0;
}

fn canBe(s: anytype, record: *const Record) bool {
    if (record.magic != Record.right_magic or record.id != s.shape.id or record.sum != record.sumOf()) return false;
    if (record.count > layout.files_at_once) return false;
    for (record.files[0..record.count], record.entries[0..record.count]) |file, *entry| {
        if (file >= s.shape.files or !s.canBe(entry)) return false;
    }
    return record.sectors < longest(s);
}

fn blocksFit(s: anytype, record: *const Record, at: u32) !bool {
    for (record.entries[0..record.count]) |*entry| {
        for (entry.blocks[0..entry.count(s.shape.blockSize())]) |block| {
            const from_header = ring.distance(s, at, block.place);
            if (from_header == 0 or from_header > record.sectors) continue;
            if (!try s.fits(block)) return false;
        }
    }
    return true;
}
