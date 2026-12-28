// SPDX-License-Identifier: GPL-2.0-or-later
//! What lies where on the disk. Sector 0 says which way and how much of everything, is written
//! once when the store is made, and never again.
//!
//! | Way | Sectors after 0 |
//! |---|---|
//! | in place, new place | table, content |
//! | new place with checksum | table, second table, content |
//! | journals | start, journal, table, content |
//! | copy on write | two roots, two or three sectors for each sector of the table, content |
//! | only append | start, log |
//!
//! A disk may have sectors of 4096 bytes inside and call them eight of 512. Then a write that was
//! cut off can damage the seven beside it, which the disks of the tests never do. The two roots lie
//! so far apart that not both can be hit, and blocks of 4096 bytes begin where such a sector does.
//! Nothing else is kept apart: sectors of the table lie side by side, also both places of the same
//! one, a new group lies beside the confirmed one before it, and the start sector beside sector 0.
const std = @import("std");

pub const sector_size = 512;
pub const Sector = [sector_size]u8;

/// A file has at most this many blocks, so that its entry names all of them.
pub const file_blocks = 14;
/// So many files can be changed as one.
pub const files_at_once = 2;
/// So many sectors of the table fit into one sector that names them all.
pub const most_table_sectors = 60;
pub const most_files = most_table_sectors * entries_in_sector;
pub const entries_in_sector = sector_size / @sizeOf(Entry);
/// In sectors, from sector 0 to the first root, from there to the second and to the table.
pub const root_distance = 8;

/// Every group has the number after the one before it; the log goes on at the next multiple of 2^32 at
/// each start. No store comes up to here: a higher number on the disk is damage.
pub const most_number = 1 << 62;

/// `_sum`: a checksum takes the place of the flush before the step that makes a change count.
pub const Way = enum(u8) {
    in_place,
    in_place_sum,
    new_place,
    new_place_sum,
    journal,
    journal_sum,
    journal_entries,
    journal_entries_sum,
    copy_on_write,
    copy_on_write_sum,
    append,
    /// Copy on write where also everything stays that the older of the two roots leads to.
    both_roots,
    both_roots_sum,
    /// Journal for the entries, but new content goes over the old one and not to free blocks.
    journal_entries_over,

    /// How many places on the disk each sector of the table has. A new one never goes where a root
    /// that has to stay whole leads to.
    pub fn tableCopies(way: Way) u32 {
        return switch (way) {
            .in_place, .in_place_sum, .new_place => 1,
            .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => 1,
            .new_place_sum, .copy_on_write, .copy_on_write_sum => 2,
            .both_roots, .both_roots_sum => 3,
            .append => 0,
        };
    }

    pub fn keepsBoth(way: Way) bool {
        return way == .both_roots or way == .both_roots_sum;
    }

    /// The entries hold a checksum for each block, and every read compares it.
    pub fn hasSums(way: Way) bool {
        return switch (way) {
            .in_place_sum, .new_place_sum, .journal_entries_sum, .copy_on_write_sum, .both_roots_sum, .append => true,
            // The checksum of the journal is over the group; at its place the content has none.
            .journal_sum => false,
            .in_place, .new_place, .journal, .journal_entries, .copy_on_write, .both_roots, .journal_entries_over => false,
        };
    }
};

pub const Shape = struct {
    way: Way,
    /// Sectors of a block: 1, 2, 4 or 8.
    block_sectors: u32 = 8,
    files: u32,
    /// Blocks for the content of files. For `append` the length of the log.
    blocks: u32,
    /// Sectors of the journal, for the ways that have one.
    journal: u32 = 0,
    /// Different for each store that is made, so that nothing of an earlier one is taken for a
    /// part of this one.
    id: u64,

    pub fn blockSize(shape: Shape) u32 {
        return shape.block_sectors * sector_size;
    }

    pub fn check(shape: Shape) error{BadShape}!void {
        switch (shape.block_sectors) {
            1, 2, 4, 8 => {},
            else => return error.BadShape,
        }
        if (shape.files == 0 or shape.files > most_files) return error.BadShape;
        if (shape.blocks == 0 or shape.blocks > 1 << 24 or shape.journal > 1 << 24) return error.BadShape;
        // The smallest group: a change of one sector of the table, its header, and the end.
        if (hasJournal(shape.way) and shape.journal < 8) return error.BadShape;
    }

    pub fn tableSectors(shape: Shape) u32 {
        return std.math.divCeil(u32, shape.files, entries_in_sector) catch unreachable;
    }

    pub fn places(shape: Shape) Places {
        const table = shape.tableSectors() * shape.way.tableCopies();
        var places_: Places = switch (shape.way) {
            .in_place, .in_place_sum, .new_place, .new_place_sum => .{ .table = 1, .content = 1 + table },
            .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => .{
                .start = 1,
                .ring = 2,
                .ring_sectors = shape.journal,
                .table = 2 + shape.journal,
                .content = 2 + shape.journal + table,
            },
            .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum => .{
                .start = root_distance,
                .table = 3 * root_distance,
                .content = 3 * root_distance + table,
            },
            .append => .{ .start = 1, .ring = 2, .ring_sectors = shape.blocks * shape.block_sectors, .content = 2 },
        };
        // A block does not cross the border of what a disk with sectors of 4096 bytes writes whole.
        if (shape.way != .append) places_.content = std.mem.alignForward(u32, places_.content, shape.block_sectors);
        places_.end = places_.content + shape.blocks * shape.block_sectors;
        return places_;
    }
};

pub fn hasJournal(way: Way) bool {
    return switch (way) {
        .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => true,
        else => false,
    };
}

pub const Places = struct {
    /// The sector that says where the journal or the log begins, or the first root.
    start: u32 = 0,
    /// Journal or log. After its last sector comes its first one.
    ring: u32 = 0,
    ring_sectors: u32 = 0,
    table: u32 = 0,
    content: u32 = 0,
    end: u32 = 0,
};

/// Written in the order of x86.
pub const Super = extern struct {
    magic: u64 = right_magic,
    id: u64,
    way: u32,
    block_sectors: u32,
    files: u32,
    blocks: u32,
    journal: u32,
    sum: u32 = 0,

    pub const right_magic = 0x5c1de2f7a3b84e96;
};

pub const Block = extern struct {
    /// Number of the block, or for `append` its first sector counted from the start of the log.
    place: u32 = 0,
    sum: u32 = 0,
};

/// A file. All zeros: there has never been one.
pub const Entry = extern struct {
    /// The group in which it was written.
    number: u64 = 0,
    size: u32 = 0,
    state: u32 = gone,
    blocks: [file_blocks]Block = @splat(.{}),

    pub const gone = 0;
    pub const there = 1;
    /// Only in memory: what the disk has in place of this entry cannot be one.
    pub const damaged = 2;

    pub fn count(entry: *const Entry, block_size: u32) u32 {
        return if (entry.state == there) blocksFor(entry.size, block_size) else 0;
    }
};

pub fn blocksFor(size: u32, block_size: u32) u32 {
    return std.math.divCeil(u32, size, block_size) catch unreachable;
}

comptime {
    if (@sizeOf(Entry) != 128) @compileError("an entry has to end where a sector ends");
}

/// CRC-32C. Finds every change of up to 32 bits in a row; of all others one in 2^32 gets through.
pub const Sum = std.hash.crc.Generic(u32, .{
    .polynomial = 0x1edc6f41,
    .initial = 0xffffffff,
    .reflect_input = true,
    .reflect_output = true,
    .xor_output = 0xffffffff,
});
