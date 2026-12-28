// SPDX-License-Identifier: GPL-2.0-or-later
//! Copy on write, with a flush or with a checksum before the root.
//!
//! A root sector names all sectors of the table, these name the blocks. A change writes new blocks,
//! then each changed sector of the table to its other place, then a root that names the new ones,
//! into the older of the two root sectors. Nothing that the newer root leads to is touched, so all
//! files change as one.
//!
//! With the flush it comes before the root, and the root with the higher number counts. With the
//! checksum all is flushed once: the root has a checksum for each sector of the table and one for
//! itself, and the root with the higher number counts if everything written for it fits.
//!
//! What is written goes over blocks and sectors of the table that only the older root leads to. So
//! that root is good for nothing once the next group is under way, should the newer one be lost.
//! `both_roots` leaves these alone for one group more. For that a sector of the table has three
//! places and not two.
const std = @import("std");
const layout = @import("layout.zig");
const free_blocks = @import("free_blocks.zig");
const Sector = layout.Sector;
const Sum = layout.Sum;

pub const Root = extern struct {
    magic: u64 = right_magic,
    id: u64,
    number: u64 = 0,
    sum: u32 = 0,
    reserved: u32 = 0,
    /// Where the sectors of the table are, counted from the first place for one.
    table: [layout.most_table_sectors]layout.Block = @splat(.{}),

    pub const right_magic = 0x91d3c65a0e7bf482;

    pub fn sumOf(root: *const Root) u32 {
        var copy = root.*;
        copy.sum = 0;
        return Sum.hash(std.mem.asBytes(&copy));
    }
};

comptime {
    if (@sizeOf(Root) > layout.sector_size) @compileError("a root has to be one sector");
}

pub const makeRoom = free_blocks.makeRoom;
pub const change = free_blocks.change;

/// The table is all zeros.
pub fn format(disk: anytype, shape: layout.Shape, sector: *align(8) Sector) !void {
    @memset(sector, 0);
    const table_sum = if (shape.way.hasSums()) Sum.hash(sector) else 0;
    const root: *Root = @ptrCast(sector);
    root.* = .{ .id = shape.id };
    for (root.table[0..shape.tableSectors()], 0..) |*block, i| block.* = .{ .place = @intCast(shape.way.tableCopies() * i), .sum = table_sum };
    if (shape.way.hasSums()) root.sum = root.sumOf();
    try disk.write(shape.places().start, sector);
}

fn rootPlace(s: anytype, which: usize) u64 {
    return s.places.start + which * layout.root_distance;
}

/// The root that counts is kept in the first of these.
fn rootOf(s: anytype, which: usize) *Root {
    return @ptrCast(@alignCast(&s.parts.other[which]));
}

pub fn confirm(s: anytype) !void {
    const sums = s.shape.way.hasSums();
    const bytes = std.mem.sliceAsBytes(s.parts.table);
    const root = rootOf(s, 0);
    for (s.parts.changed, root.table[0..s.parts.changed.len], 0..) |*changed, *block, i| {
        const place = nextPlace(s, i, block.place);
        if (s.shape.way.keepsBoth()) s.parts.copies[i] = @intCast(block.place % 3);
        if (!changed.*) continue;
        const sector = bytes[i * layout.sector_size ..][0..layout.sector_size];
        block.place = place;
        block.sum = if (sums) Sum.hash(sector) else 0;
        try s.give(s.places.table + block.place, sector);
        changed.* = false;
    }
    if (!sums) try s.flush(.content);
    root.number = s.number;
    if (sums) root.sum = root.sumOf();
    s.root ^= 1;
    try s.give(rootPlace(s, s.root), &s.parts.other[0]);
    try s.flush(.last);
}

/// Where sector `i` of the table goes next if it is at `now`.
fn nextPlace(s: anytype, i: usize, now: u32) u32 {
    if (!s.shape.way.keepsBoth()) return now ^ 1;
    const first: u32 = @intCast(3 * i);
    for (first..first + 3) |place| {
        if (place != now and place != first + s.parts.copies[i]) return @intCast(place);
    } else unreachable;
}

pub fn open(s: anytype) !void {
    var there: [2]bool = undefined;
    for (&there, 0..) |*is, which| {
        is.* = try s.readIfThere(rootPlace(s, which), &s.parts.other[which]) and canBe(s, rootOf(s, which));
    }
    const later: u1 = @intFromBool(there[1] and (!there[0] or rootOf(s, 1).number > rootOf(s, 0).number));
    if (!there[later]) return error.NoStore;
    s.root = later;
    if (!try readTable(s, rootOf(s, later))) {
        const earlier = later ^ 1;
        if (!there[earlier] or !try readTable(s, rootOf(s, earlier))) return error.Damaged;
        s.root = earlier;
        // It has to go before anything new is written: what it leads to could come to be there
        // once more, and then it would count again.
        @memset(&s.parts.other[later], 0);
        try s.give(rootPlace(s, later), &s.parts.other[later]);
        try s.flush(.erased);
    }
    if (s.root == 1) std.mem.swap(Sector, &s.parts.other[0], &s.parts.other[1]);
    s.countBlocks();
    // The entries have the same number, unless the disk lost what it had promised to keep. Then the
    // next root still has to count more than this one.
    s.number = @max(s.number, rootOf(s, 0).number + 1);
    if (s.shape.way.keepsBoth()) try keepOlder(s, s.root == later and there[later ^ 1]);
}

/// Finds out what the older root leads to, so that it is not written over.
fn keepOlder(s: anytype, is_there: bool) !void {
    for (s.parts.copies, 0..) |*copy, i| {
        const place = rootOf(s, 0).table[i].place;
        const older = if (is_there) rootOf(s, 1).table[i].place else place;
        copy.* = @intCast(older % 3);
        if (older == place) continue;
        const sector: *align(8) Sector = @ptrCast(@alignCast(s.parts.spare[0..layout.sector_size]));
        if (!try s.readIfThere(s.places.table + older, sector)) continue;
        s.keepBlocks(sector);
    }
}

fn canBe(s: anytype, root: *const Root) bool {
    if (root.magic != Root.right_magic or root.id != s.shape.id or root.number > layout.most_number) return false;
    if (s.shape.way.hasSums() and root.sum != root.sumOf()) return false;
    for (root.table[0..s.parts.changed.len], 0..) |block, i| if (block.place / s.shape.way.tableCopies() != i) return false;
    return true;
}

/// False: what was written for this root is not all there.
fn readTable(s: anytype, root: *const Root) !bool {
    const sums = s.shape.way.hasSums();
    for (root.table[0..s.parts.changed.len], 0..) |block, i| {
        const sector: *align(8) Sector = @ptrCast(s.parts.table[i * layout.entries_in_sector ..][0..layout.entries_in_sector]);
        if (!sums) {
            try s.get(s.places.table + block.place, sector);
            continue;
        }
        if (!try s.readIfThere(s.places.table + block.place, sector) or Sum.hash(sector) != block.sum) return false;
        // The blocks of earlier groups were flushed with them.
        if (!try s.contentFits(sector, root.number)) return false;
    }
    return true;
}
