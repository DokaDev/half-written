// SPDX-License-Identifier: GPL-2.0-or-later
//! New place, with a flush or with a checksum before the entry.
//!
//! With the flush: the new blocks, flush, the sectors of the table over the old ones, flush. Files
//! whose entries are in the same sector change as one, others do not.
//!
//! With the checksum all is given at once and flushed once. The entry may then be there without its
//! blocks, and the one before it has to be there still. So each sector of the table has two places
//! that are used in turn, and the later one counts if the blocks of its entries fit.
const std = @import("std");
const layout = @import("layout.zig");
const free_blocks = @import("free_blocks.zig");
const Entry = layout.Entry;
const Sector = layout.Sector;

pub const makeRoom = free_blocks.makeRoom;
pub const change = free_blocks.change;

pub fn confirm(s: anytype) !void {
    if (s.shape.way == .new_place) {
        try s.flush(.content);
        try s.giveTable();
        return s.flush(.last);
    }
    const bytes = std.mem.sliceAsBytes(s.parts.table);
    for (s.parts.changed, s.parts.copies, 0..) |*changed, *copy, i| {
        if (!changed.*) continue;
        copy.* ^= 1;
        try s.give(place(s, i, copy.*), bytes[i * layout.sector_size ..][0..layout.sector_size]);
        changed.* = false;
    }
    try s.flush(.last);
}

fn place(s: anytype, i: usize, copy: u8) u64 {
    return s.places.table + i + copy * s.parts.changed.len;
}

pub fn open(s: anytype) !void {
    if (s.shape.way == .new_place) {
        try s.readTable();
        return s.countBlocks();
    }
    const other = &s.parts.other[0];
    var newest: u64 = 0;
    for (s.parts.copies, 0..) |*copy, i| {
        const sector = sectorOfTable(s, i);
        const first_there = try s.readIfThere(place(s, i, 0), sector);
        const second_there = try s.readIfThere(place(s, i, 1), other);
        if (!first_there and !second_there) return error.Unreadable;
        copy.* = @intFromBool(!first_there or second_there and number(other) > number(sector));
        if (copy.* == 1) sector.* = other.*;
        newest = @max(newest, number(sector));
    }
    // Whatever is older than the newest group was flushed before that one was begun.
    var erased = false;
    for (s.parts.copies, 0..) |*copy, i| {
        const sector = sectorOfTable(s, i);
        if (newest == 0 or number(sector) != newest or try s.contentFits(sector, newest)) continue;
        // It has to go before its blocks are given out again: the same content could come to them
        // once more, and then it would fit.
        @memset(other, 0);
        try s.give(place(s, i, copy.*), other);
        erased = true;
        copy.* ^= 1;
        if (!try s.readIfThere(place(s, i, copy.*), sector)) return error.Unreadable;
    }
    if (erased) try s.flush(.erased);
    s.countBlocks();
}

fn sectorOfTable(s: anytype, i: usize) *align(8) Sector {
    return @ptrCast(s.parts.table[i * layout.entries_in_sector ..][0..layout.entries_in_sector]);
}

/// The group that wrote this sector of the table.
fn number(sector: *align(8) const Sector) u64 {
    var highest: u64 = 0;
    for (@as(*const [layout.entries_in_sector]Entry, @ptrCast(sector))) |*entry| highest = @max(highest, entry.number);
    return highest;
}
