// SPDX-License-Identifier: GPL-2.0-or-later
//! Journal for everything and journal for the entries, both with a flush or with a checksum.
//!
//! All changes up to a confirmation are a group. In the journal it is
//!     header, blocks (for each change; only in the journal for everything)
//!     header, sectors of the table
//!     end
//! A header says where each of the sectors after it belongs. The group counts when its end is
//! written: a flush comes before it, or each header has a checksum of itself and the sectors after
//! it. Then everything is flushed, and `confirm` returns. A block in the journal for everything keeps its
//! place, because until the end is safe nothing is written there.
//!
//! In the journal for the entries the blocks go to free places, and the flush before the end is for
//! them too. With the checksum there is no such flush: the entries have a checksum for each block.
//! Only the last group can be without its blocks, because the one before it was flushed when the
//! last one was begun.
//!
//! `journal_entries_over` writes blocks over the old ones and takes free ones only where the file
//! had none. A cut then leaves old entries with content that is partly new.
//!
//! When there is no room for another change, everything is written to its place, flushed, and the
//! start sector says that the journal is empty from here on; flushed too, before anything in the
//! journal is written over. The repair does the same with the groups that count. Every group has
//! the number after the one before it, so that nothing from an earlier round is taken for a new one.
const std = @import("std");
const layout = @import("layout.zig");
const free_blocks = @import("free_blocks.zig");
const ring = @import("ring.zig");
const Entry = layout.Entry;
const Sector = layout.Sector;
const Sum = layout.Sum;
const sector_size = layout.sector_size;

pub const Start = extern struct {
    magic: u64 = right_magic,
    /// The number of the group that begins at `tail`, if there is one.
    number: u64 = 1,
    tail: u32 = 0,
    /// Of the whole sector, where the groups have one too.
    sum: u32 = 0,
    rest: [layout.sector_size - 24]u8 = @splat(0),

    const right_magic = 0x37b0e94d2ac8156f;

    pub fn sumOf(start: *const Start) u32 {
        var copy = start.*;
        copy.sum = 0;
        return Sum.hash(std.mem.asBytes(&copy));
    }
};

const Run = extern struct { home: u32 = 0, sectors: u32 = 0 };

pub const Header = extern struct {
    magic: u64 = right_magic,
    id: u64,
    number: u64,
    kind: Kind,
    /// Runs that follow, or for the end how many sectors the group has before it.
    count: u32 = 0,
    /// Of this sector and those that belong to it.
    sum: u32 = 0,
    reserved: u32 = 0,
    runs: [most_runs]Run = @splat(.{}),

    pub const right_magic = 0xc8427de1960b35fa;
    pub const Kind = enum(u32) { sectors = 1, end = 2, _ };
};

/// Enough for the blocks of a change, and for every second sector of the table.
const most_runs = 58;

comptime {
    if (@sizeOf(Header) != 504) @compileError("a header has to be one sector");
    if (most_runs < layout.files_at_once * layout.file_blocks) @compileError("too many blocks for a header");
    if (most_runs < layout.most_table_sectors / 2) @compileError("too many sectors of the table for a header");
}

fn hasSum(way: layout.Way) bool {
    return way == .journal_sum or way == .journal_entries_sum;
}

fn hasContent(s: anytype) bool {
    return s.shape.way == .journal or s.shape.way == .journal_sum;
}

pub fn format(disk: anytype, shape: layout.Shape, sector: *align(8) Sector) !void {
    makeStart(shape.way, sector, .{});
    try disk.write(shape.places().start, sector);
}

fn makeStart(way: layout.Way, sector: *align(8) Sector, content: Start) void {
    const start: *Start = @ptrCast(sector);
    start.* = content;
    if (hasSum(way)) start.sum = start.sumOf();
}

pub fn makeRoom(s: anytype, pieces: anytype) !void {
    const in_all = s.places.ring_sectors;
    const alone = sectorsFor(s, pieces, false);
    if (alone > in_all) return error.TooLarge;
    if (hasContent(s)) {
        var needed: u32 = 0;
        for (pieces) |*piece| needed += piece.end -| s.parts.table[piece.file].count(s.shape.blockSize());
        if (needed > s.free) return error.Full;
    } else {
        try free_blocks.makeRoom(s, pieces);
    }
    if (s.ring.used + sectorsFor(s, pieces, true) <= in_all) return;
    // The group that is open has room for its end: this was seen to when it was changed last.
    try s.confirm();
    if (s.ring.used + sectorsFor(s, pieces, true) <= in_all) return;
    errdefer s.broken = true;
    try putHome(s);
}

/// What these changes need in the journal until the group is closed.
fn sectorsFor(s: anytype, pieces: anytype, with_open_group: bool) u32 {
    var sectors: u32 = 0;
    if (hasContent(s)) for (pieces) |*piece| {
        sectors += (piece.end - piece.first) * s.shape.block_sectors;
    };
    if (sectors > 0) sectors += 1;
    for (s.parts.changed, 0..) |changed, i| {
        const will_be = for (pieces) |*piece| {
            if (piece.file / layout.entries_in_sector == i) break true;
        } else false;
        sectors += @intFromBool(will_be or changed and with_open_group);
    }
    return sectors + 2;
}

pub fn change(s: anytype, pieces: anytype) !void {
    if (!hasContent(s)) return free_blocks.change(s, pieces);
    const block_size = s.shape.blockSize();
    const header = newHeader(s, s.parts.record[0..sector_size], .sectors);
    var sectors: u32 = 0;
    for (pieces) |*piece| {
        const old: Entry = s.parts.table[piece.file];
        const old_count = old.count(block_size);
        for (piece.first..piece.end) |i| {
            if (i < old_count) piece.new.blocks[i].place = old.blocks[i].place else s.allocate(piece, @intCast(i));
            const block = piece.new.blocks[i].place;
            addRun(header, s.places.content + block * s.shape.block_sectors, s.shape.block_sectors);
            s.parts.moved[block] = 1 + ring.after(s, s.ring.head, 1 + sectors);
            sectors += s.shape.block_sectors;
        }
        const count = piece.new.count(block_size);
        if (count < old_count) for (old.blocks[count..old_count]) |block| {
            s.parts.moved[block.place] = 0;
            s.release(block, .free);
        };
        s.setEntry(piece);
    }
    if (sectors == 0) return;
    const record = s.parts.record[0 .. (1 + sectors) * sector_size];
    if (hasSum(s.shape.way)) header.sum = Sum.hash(record);
    try append(s, record);
}

fn newHeader(s: anytype, bytes: []u8, kind: Header.Kind) *Header {
    @memset(bytes, 0);
    const header: *Header = @ptrCast(@alignCast(bytes.ptr));
    header.* = .{ .id = s.shape.id, .number = s.number, .kind = kind };
    return header;
}

fn addRun(header: *Header, home: u32, sectors: u32) void {
    if (header.count > 0) {
        const last = &header.runs[header.count - 1];
        if (last.home + last.sectors == home) {
            last.sectors += sectors;
            return;
        }
    }
    header.runs[header.count] = .{ .home = home, .sectors = sectors };
    header.count += 1;
}

fn append(s: anytype, bytes: []const u8) !void {
    try ring.give(s, s.ring.head, bytes);
    const sectors: u32 = @intCast(bytes.len / sector_size);
    s.ring.head = ring.after(s, s.ring.head, sectors);
    s.ring.used += sectors;
    s.group_sectors += sectors;
}

pub fn confirm(s: anytype) !void {
    const header = newHeader(s, &s.parts.other[0], .sectors);
    for (s.parts.changed, 0..) |changed, i| {
        if (changed) addRun(header, s.places.table + @as(u32, @intCast(i)), 1);
    }
    const table = std.mem.sliceAsBytes(s.parts.table);
    if (hasSum(s.shape.way)) {
        var sum: Sum = .init();
        sum.update(&s.parts.other[0]);
        for (header.runs[0..header.count]) |run| sum.update(sectorsOf(s, table, run));
        header.sum = sum.final();
    }
    try append(s, &s.parts.other[0]);
    for (header.runs[0..header.count]) |run| try append(s, sectorsOf(s, table, run));
    for (s.parts.changed, s.parts.not_home) |*changed, *not_home| {
        not_home.* = not_home.* or changed.*;
        changed.* = false;
    }
    if (!hasSum(s.shape.way)) try s.flush(.group);

    const end = newHeader(s, &s.parts.other[1], .end);
    end.count = s.group_sectors;
    try append(s, &s.parts.other[1]);
    try s.flush(.last);
    s.group_sectors = 0;
}

fn sectorsOf(s: anytype, table: []const u8, run: Run) []const u8 {
    return table[(run.home - s.places.table) * sector_size ..][0 .. run.sectors * sector_size];
}

/// Empties the journal. There is no open group.
fn putHome(s: anytype) !void {
    for (s.parts.moved, 0..) |*moved, block| {
        if (moved.* == 0) continue;
        try s.settle();
        try ring.read(s, moved.* - 1, s.parts.spare);
        try s.give(s.places.content + block * s.shape.block_sectors, s.parts.spare);
        moved.* = 0;
    }
    const table = std.mem.sliceAsBytes(s.parts.table);
    for (s.parts.not_home, 0..) |*not_home, i| {
        if (!not_home.*) continue;
        try s.give(s.places.table + i, table[i * sector_size ..][0..sector_size]);
        not_home.* = false;
    }
    try s.flush(.home);
    try begin(s);
}

/// The journal is empty, and the next group in it has the number of the store.
fn begin(s: anytype) !void {
    s.ring.tail = s.ring.head;
    s.ring.used = 0;
    try s.settle();
    const sector: *align(8) Sector = @alignCast(&s.parts.other[0]);
    makeStart(s.shape.way, sector, .{ .number = s.number, .tail = s.ring.tail });
    try s.give(s.places.start, sector);
    try s.flush(.start);
}

pub fn open(s: anytype) !void {
    @memset(s.parts.moved, 0);
    @memset(s.parts.not_home, false);
    try s.get(s.places.start, &s.parts.other[0]);
    const start = @as(*const Start, @ptrCast(@alignCast(&s.parts.other[0]))).*;
    if (start.magic != Start.right_magic or start.tail >= s.places.ring_sectors or start.number > layout.most_number) return error.NoStore;
    if (hasSum(s.shape.way) and start.sum != start.sumOf()) return error.NoStore;

    s.ring.tail = start.tail;
    s.number = start.number;

    // How far the groups that count go.
    var number = start.number;
    var sectors: u32 = 0;
    while (try groupAt(s, start.tail, sectors, number)) |length| {
        // What comes after it was written after a flush: only the last one can be without blocks.
        if (s.shape.way == .journal_entries_sum and
            !try blocksFit(s, start.tail, sectors, length, number) and
            try ring.highest(s, sectors + length, number, numberIn) == number) break;
        sectors += length;
        number += 1;
    }
    // The group with this number does not count. A later one was begun only after it was safe.
    const highest = try ring.highest(s, sectors, number, numberIn);
    s.lost = highest > number;

    var done: u32 = 0;
    while (done < sectors) {
        const header = (try headerAt(s, start.tail, done)).?;
        done += 1;
        for (header.runs[0..if (header.kind == .sectors) header.count else 0]) |run| {
            var copied: u32 = 0;
            while (copied < run.sectors) {
                const part = @min(run.sectors - copied, s.parts.work.len / sector_size);
                try s.settle();
                const buffer = s.parts.work[0 .. part * sector_size];
                try ring.read(s, ring.after(s, start.tail, done), buffer);
                try s.give(run.home + copied, buffer);
                copied += part;
                done += part;
            }
        }
    }
    if (sectors > 0) try s.flush(.home);

    try s.settle();
    try s.readTable();
    s.countBlocks();
    // The number is not given to another group: parts of one that does not count may be behind the
    // place where the next one begins, and must not fit to it.
    s.number = highest + 1;
    s.ring.head = ring.after(s, start.tail, sectors);
    try begin(s);
}

/// The number of the group that this sector belongs to. 0: it is no header, or not one of the groups
/// since the start sector was written, which are less than there are sectors.
fn numberIn(s: anytype, sector: *align(8) const Sector) u64 {
    const header: *const Header = @ptrCast(sector);
    if (header.magic != Header.right_magic or header.id != s.shape.id) return 0;
    return if (header.number -% s.number < s.places.ring_sectors) header.number else 0;
}

/// The header `offset` sectors after the tail, in the first of the sectors for it. Null: none.
fn headerAt(s: anytype, tail: u32, offset: u32) !?*const Header {
    if (offset >= s.places.ring_sectors) return null;
    const sector = &s.parts.other[0];
    if (!try ring.readIfThere(s, ring.after(s, tail, offset), sector)) return null;
    const header: *const Header = @ptrCast(@alignCast(sector));
    if (header.magic != Header.right_magic or header.id != s.shape.id) return null;
    return header;
}

/// The length of the group with this number, if it is there and closed.
fn groupAt(s: anytype, tail: u32, offset: u32, number: u64) !?u32 {
    var length: u32 = 0;
    while (true) {
        const header = try headerAt(s, tail, offset + length) orelse return null;
        if (header.number != number) return null;
        switch (header.kind) {
            .sectors => {},
            // On a damaged disk an end can be where it does not belong, also alone.
            .end => return if (length > 0 and header.count == length) length + 1 else null,
            _ => return null,
        }
        if (header.count > most_runs) return null;
        var sectors: u32 = 0;
        for (header.runs[0..header.count]) |run| {
            if (run.home < s.places.table or run.home >= s.places.end or run.sectors > s.places.end - run.home) return null;
            sectors += run.sectors;
            if (offset + length + 1 + sectors >= s.places.ring_sectors) return null;
        }
        length += 1;
        if (hasSum(s.shape.way) and !try sumFits(s, ring.after(s, tail, offset + length), sectors)) return null;
        length += sectors;
    }
}

/// Whether the header that was just read and the sectors after it are all there.
fn sumFits(s: anytype, first: u32, sectors: u32) !bool {
    const header: *Header = @ptrCast(@alignCast(&s.parts.other[0]));
    const right = header.sum;
    header.sum = 0;
    var sum: Sum = .init();
    sum.update(&s.parts.other[0]);
    header.sum = right;
    for (0..sectors) |i| {
        const sector = &s.parts.other[1];
        if (!try ring.readIfThere(s, ring.after(s, first, @intCast(i)), sector)) return false;
        sum.update(sector);
    }
    return sum.final() == right;
}

/// Whether the blocks are there that this group has written.
fn blocksFit(s: anytype, tail: u32, offset: u32, length: u32, number: u64) !bool {
    // The only header is the first sector, the last one is the end.
    for (1..length - 1) |i| {
        const sector = &s.parts.other[1];
        try ring.read(s, ring.after(s, tail, offset + @as(u32, @intCast(i))), sector);
        if (!try s.contentFits(@alignCast(sector), number)) return false;
    }
    return true;
}
