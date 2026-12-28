// SPDX-License-Identifier: GPL-2.0-or-later
//! A few files with numbers in place of names, on a disk that may lose its power at any time.
//!
//! `Disk` is a type with these functions, all lengths in whole sectors:
//!     sectors(d) u64
//!     read(d, sector: u64, into: []align(4) u8) !void
//!                       returns when the data is there
//!     write(d, sector: u64, from: []align(4) const u8) !void
//!                       `from` does not change before the next wait
//!     wait(d) !void     every write given so far has ended, or one of them has failed
//!     flush(d) !void    makes safe what had ended when it was sent
//! `from` and `into` are always parts of the memory that `format` or `open` got, and begin at a
//! multiple of 512 bytes in it.
//!
//! After an error of the disk in a change or a confirmation the store takes no more changes: nobody
//! knows what is on the disk before it is opened again.
//!
//! A change is all or nothing for its files as far as the way allows it, and is there for `read`
//! at once. It is there after a cut only when `confirm` has returned.
//!
//! `lost` after `open`: the journal or the log is damaged, and something that was confirmed is not
//! there any more. A cut never leads to it. What shows it is what was written after the part that is
//! missing. It does not see
//! - that the last confirmation is missing, which looks like a change that was cut off,
//! - wrong content in a journal without a checksum,
//! - any damage outside of the journal and the log.
const std = @import("std");
const can_leave_out = @import("options").can_leave_out;
const layout = @import("layout.zig");
const ring = @import("ring.zig");
const in_place = @import("in_place.zig");
const new_place = @import("new_place.zig");
const journal = @import("journal.zig");
const copy_on_write = @import("copy_on_write.zig");
const append = @import("append.zig");

pub const sector_size = layout.sector_size;
pub const file_blocks = layout.file_blocks;
pub const files_at_once = layout.files_at_once;
pub const most_files = layout.most_files;
pub const Way = layout.Way;
pub const hasJournal = layout.hasJournal;
pub const Shape = layout.Shape;
const Block = layout.Block;
const Entry = layout.Entry;
const Sector = layout.Sector;
const Sum = layout.Sum;

/// For the tests that make checksums right again on disks that no store has written.
pub const on_disk = struct {
    pub const Super = layout.Super;
    pub const Entry = layout.Entry;
    pub const Header = journal.Header;
    pub const Record = append.Record;
    pub const JournalStart = journal.Start;
    pub const LogStart = append.Start;
    pub const Root = copy_on_write.Root;
    pub const Sum = layout.Sum;
};

pub const Change = struct {
    file: u32,
    what: union(enum) {
        /// The whole content. Makes the file if it is not there.
        replace: []const u8,
        /// From `at` on, which is at most the size: there are no holes.
        write: struct { at: u32, content: []const u8 },
        remove,
    },
};

/// The flushes by what has to be safe after them. `last`: the change itself, `confirm` returns.
pub const Flush = enum { content, group, last, home, start, erased };

/// For the tests: what is not done although the way asks for it.
pub const LeftOut = struct {
    flush: Flush,
    what: enum { flush, wait },
    /// How often it was left out: nothing is shown by a flush that never came.
    count: *u64,
};

/// Bytes of memory that `format` and `open` need for a store of this shape.
pub fn memoryNeeded(shape: Shape) usize {
    var divider: Divider = .{ .memory = null };
    _ = Parts.take(&divider, shape);
    return divider.used;
}

/// Sectors that a disk needs for a store of this shape.
pub fn sectorsNeeded(shape: Shape) u64 {
    return shape.places().end;
}

const Divider = struct {
    memory: ?[]align(8) u8,
    used: usize = 0,

    fn take(d: *Divider, comptime T: type, count: usize) []T {
        const from = d.used;
        d.used = std.mem.alignForward(usize, from + count * @sizeOf(T), 8);
        const memory = d.memory orelse return &.{};
        const bytes: []align(8) u8 = @alignCast(memory[from..][0 .. count * @sizeOf(T)]);
        return @ptrCast(bytes);
    }
};

const State = enum(u8) {
    free,
    used,
    /// Not needed any more, but what is safe on the disk still names it.
    leaving,
    /// Only the older of two roots still leads to it.
    left,
};

/// The memory of the caller. First everything that goes to the disk, in whole sectors.
const Parts = struct {
    /// A sector for a header, and `work` behind it, so that both can be written as one.
    record: []u8,
    /// The new blocks of a change.
    work: []u8,
    /// One block, for reading.
    spare: []u8,
    other: []align(8) Sector,
    table: []Entry,
    /// Sectors of the table that are not on the disk yet as they are here.
    changed: []bool,
    blocks: []State,
    /// Journal for everything: where in the journal the newest content of a block is, from 1. 0: it
    /// is at its place.
    moved: []u32,
    /// Journals: sectors of the table that are in the journal but not at their place.
    not_home: []bool,
    /// Which of its places a sector of the table has: the one that counts for a new place with a
    /// checksum, the one that the older root leads to where both roots are kept.
    copies: []u8,

    fn take(d: *Divider, shape: Shape) Parts {
        const table_sectors = shape.tableSectors();
        const record = d.take(u8, sector_size + layout.files_at_once * layout.file_blocks * shape.blockSize());
        const with_content = shape.way == .journal or shape.way == .journal_sum;
        return .{
            .record = record,
            .work = if (d.memory == null) record else record[sector_size..],
            .spare = d.take(u8, shape.blockSize()),
            .other = @alignCast(d.take(Sector, 2)),
            .table = d.take(Entry, table_sectors * layout.entries_in_sector),
            .changed = d.take(bool, table_sectors),
            .blocks = d.take(State, if (shape.way == .append) 0 else shape.blocks),
            .moved = d.take(u32, if (with_content) shape.blocks else 0),
            .not_home = d.take(bool, if (layout.hasJournal(shape.way)) table_sectors else 0),
            .copies = d.take(u8, if (shape.way == .new_place_sum or shape.way.keepsBoth()) table_sectors else 0),
        };
    }
};

/// What a change makes of one file.
pub const Piece = struct {
    file: u32,
    /// Its blocks from `first` to before `end` are to be given a place.
    new: Entry,
    first: u32 = 0,
    end: u32 = 0,
    /// The content of these blocks, part of `work`.
    content: []u8 = &.{},
};

pub fn format(disk: anytype, shape: Shape, memory: []align(8) u8) !void {
    try shape.check();
    const places = shape.places();
    if (places.end > disk.sectors()) return error.DiskTooSmall;
    if (memory.len < memoryNeeded(shape)) return error.MemoryTooSmall;
    var divider: Divider = .{ .memory = memory };
    const parts: Parts = .take(&divider, shape);
    try disk.wait();

    // Without sector 0 there is no store: that one goes first and comes back last.
    const first = &parts.other[0];
    @memset(parts.work, 0);
    @memset(first, 0);
    try disk.write(0, first);
    try disk.wait();
    try disk.flush();
    var sector = places.table;
    const table_end = if (shape.way == .append) sector else places.content;
    while (sector < table_end) {
        const count = @min(table_end - sector, parts.work.len / sector_size);
        try disk.write(sector, @alignCast(parts.work[0 .. count * sector_size]));
        try disk.wait();
        sector += count;
    }
    switch (shape.way) {
        .in_place, .in_place_sum, .new_place, .new_place_sum => {},
        .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => try journal.format(disk, shape, first),
        .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum => try copy_on_write.format(disk, shape, first),
        .append => try append.format(disk, shape, first),
    }
    try disk.wait();
    try disk.flush();

    @memset(first, 0);
    const super: *layout.Super = @ptrCast(first);
    super.* = .{
        .id = shape.id,
        .way = @backingInt(shape.way),
        .block_sectors = shape.block_sectors,
        .files = shape.files,
        .blocks = shape.blocks,
        .journal = shape.journal,
    };
    super.sum = Sum.hash(std.mem.asBytes(super));
    try disk.write(0, first);
    try disk.wait();
    try disk.flush();
}

fn readShape(disk: anytype, memory: []align(8) u8) !Shape {
    if (memory.len < sector_size) return error.MemoryTooSmall;
    try disk.read(0, memory[0..sector_size]);
    var super = std.mem.bytesToValue(layout.Super, memory[0..@sizeOf(layout.Super)]);
    const sum = super.sum;
    super.sum = 0;
    if (super.magic != layout.Super.right_magic) return error.NoStore;
    if (sum != Sum.hash(std.mem.asBytes(&super))) return error.NoStore;
    const shape: Shape = .{
        .way = std.enums.fromInt(Way, super.way) orelse return error.NoStore,
        .block_sectors = super.block_sectors,
        .files = super.files,
        .blocks = super.blocks,
        .journal = super.journal,
        .id = super.id,
    };
    shape.check() catch return error.NoStore;
    if (shape.places().end > disk.sectors()) return error.DiskTooSmall;
    return shape;
}

pub fn Store(comptime Disk: type) type {
    return struct {
        const Self = @This();

        disk: *Disk,
        shape: Shape,
        places: layout.Places,
        parts: Parts,
        /// Number of the group that the next change belongs to.
        number: u64 = 1,
        free: u32 = 0,
        leaving: u32 = 0,
        left: u32 = 0,
        ring: ring.Ring = .{},
        /// Journals: the open group as far as it is in the journal.
        group_sectors: u32 = 0,
        /// Copy on write: the root that counts.
        root: u1 = 0,
        log: append.Log = .{},
        /// There are changes since the last confirmation.
        open_group: bool = false,
        /// Writes that may not have ended.
        under_way: bool = false,
        /// Something that was confirmed is missing, see the head of this file. The files are as they
        /// were before it, or without blocks that they had then. Said only once: the repair makes a
        /// new journal of what is left.
        lost: bool = false,
        /// The disk has failed in the middle of a change. What is on it is only known after
        /// another `open`.
        broken: bool = false,
        left_out: if (can_leave_out) ?LeftOut else void = if (can_leave_out) null else {},

        /// Finds the store on the disk and repairs what a cut has left. The way and the sizes are
        /// on the disk. The memory belongs to the store until it is not used any more.
        pub fn open(disk: *Disk, memory: []align(8) u8) !Self {
            return openWithout(disk, memory, if (can_leave_out) null else {});
        }

        pub fn openWithout(disk: *Disk, memory: []align(8) u8, left_out: @FieldType(Self, "left_out")) !Self {
            // Those of a store that is broken.
            try disk.wait();
            const shape = try readShape(disk, memory);
            if (memory.len < memoryNeeded(shape)) return error.MemoryTooSmall;
            var divider: Divider = .{ .memory = memory };
            var s: Self = .{
                .disk = disk,
                .shape = shape,
                .places = shape.places(),
                .parts = .take(&divider, shape),
                .left_out = left_out,
            };
            @memset(s.parts.changed, false);
            try switch (shape.way) {
                .in_place, .in_place_sum => in_place.open(&s),
                .new_place, .new_place_sum => new_place.open(&s),
                .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => journal.open(&s),
                .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum => copy_on_write.open(&s),
                .append => append.open(&s),
            };
            return s;
        }

        /// Null: there is no such file.
        pub fn size(s: *const Self, file: u32) error{Damaged}!?u32 {
            if (file >= s.shape.files) return null;
            const entry = &s.parts.table[file];
            return switch (entry.state) {
                Entry.gone => null,
                Entry.there => entry.size,
                else => error.Damaged,
            };
        }

        /// Returns how much was read, which is less than asked for only at the end of the file.
        pub fn read(s: *Self, file: u32, at: u32, into: []u8) !usize {
            const length = try s.size(file) orelse return error.NoSuchFile;
            if (at > length) return error.OutOfRange;
            try s.settle();
            const end = at + @min(length - at, into.len);
            const block_size = s.shape.blockSize();
            var position = at;
            while (position < end) {
                const within = position % block_size;
                const count = @min(block_size - within, end - position);
                try s.readBlock(s.parts.table[file].blocks[position / block_size], s.parts.spare);
                @memcpy(into[position - at ..][0..count], s.parts.spare[within..][0..count]);
                position += count;
            }
            return end - at;
        }

        /// Changes up to `files_at_once` different files as one. If it fails with `Full`,
        /// `TooLarge`, `NoSuchFile`, `OutOfRange`, `SameFile` or `TooMany`, nothing was changed.
        pub fn change(s: *Self, changes: []const Change) !void {
            if (s.broken) return error.Broken;
            var room: [layout.files_at_once]Piece = undefined;
            var pieces = try s.planAll(changes, &room);
            if (pieces.len == 0) return;
            try switch (s.shape.way) {
                .in_place, .in_place_sum => in_place.makeRoom(s, pieces),
                .new_place, .new_place_sum => new_place.makeRoom(s, pieces),
                .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => journal.makeRoom(s, pieces),
                .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum => copy_on_write.makeRoom(s, pieces),
                .append => append.makeRoom(s, pieces),
            };
            // Making room can move blocks and end a group.
            pieces = try s.planAll(changes, &room);
            try s.settle();
            var used: u32 = 0;
            var p: usize = 0;
            for (changes) |one| {
                if (p == pieces.len or pieces[p].file != one.file) continue;
                try s.assemble(one, &pieces[p], &used);
                p += 1;
            }

            s.open_group = true;
            errdefer s.broken = true;
            try switch (s.shape.way) {
                .in_place, .in_place_sum => in_place.change(s, pieces),
                .new_place, .new_place_sum => new_place.change(s, pieces),
                .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => journal.change(s, pieces),
                .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum => copy_on_write.change(s, pieces),
                .append => append.change(s, pieces),
            };
        }

        fn planAll(s: *Self, changes: []const Change, room: *[layout.files_at_once]Piece) ![]Piece {
            if (changes.len > room.len) return error.TooMany;
            var count: usize = 0;
            for (changes, 0..) |one, i| {
                for (changes[0..i]) |other| if (one.file == other.file) return error.SameFile;
                room[count] = try s.plan(one) orelse continue;
                count += 1;
            }
            return room[0..count];
        }

        /// Returns when all changes so far are safe.
        pub fn confirm(s: *Self) !void {
            if (s.broken) return error.Broken;
            if (!s.open_group) return;
            errdefer s.broken = true;
            try switch (s.shape.way) {
                .in_place, .in_place_sum => in_place.confirm(s),
                .new_place, .new_place_sum => new_place.confirm(s),
                .journal, .journal_sum, .journal_entries, .journal_entries_sum, .journal_entries_over => journal.confirm(s),
                .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum => copy_on_write.confirm(s),
                .append => append.confirm(s),
            };
            s.open_group = false;
            s.number += 1;
            const keep = s.shape.way.keepsBoth();
            for (s.parts.blocks) |*state| state.* = switch (state.*) {
                .free, .left => .free,
                .leaving => if (keep) .left else .free,
                .used => .used,
            };
            s.free += if (keep) s.left else s.leaving;
            s.left = if (keep) s.leaving else 0;
            s.leaving = 0;
        }

        /// Null: nothing to do.
        fn plan(s: *Self, one: Change) !?Piece {
            if (one.file >= s.shape.files) return error.NoSuchFile;
            const block_size = s.shape.blockSize();
            const most = layout.file_blocks * block_size;
            const old = &s.parts.table[one.file];
            var piece: Piece = .{ .file = one.file, .new = old.* };
            piece.new.number = s.number;
            switch (one.what) {
                .replace => |content| {
                    if (content.len > most) return error.TooLarge;
                    piece.new = .{ .number = s.number, .size = @intCast(content.len), .state = Entry.there };
                    piece.end = layout.blocksFor(piece.new.size, block_size);
                },
                .write => |write_| {
                    const length = try s.size(one.file) orelse return error.NoSuchFile;
                    if (write_.at > length) return error.OutOfRange;
                    if (write_.content.len > most - write_.at) return error.TooLarge;
                    if (write_.content.len == 0) return null;
                    const end = write_.at + @as(u32, @intCast(write_.content.len));
                    piece.new.size = @max(length, end);
                    piece.first = write_.at / block_size;
                    piece.end = layout.blocksFor(end, block_size);
                },
                .remove => {
                    if (old.state == Entry.gone) return error.NoSuchFile;
                    piece.new = .{ .number = s.number };
                },
            }
            return piece;
        }

        /// Puts the new blocks together in `work`, with what stays of the old ones and zeros after
        /// the end of the file.
        fn assemble(s: *Self, one: Change, piece: *Piece, used: *u32) !void {
            const block_size = s.shape.blockSize();
            piece.content = s.parts.work[used.*..][0 .. (piece.end - piece.first) * block_size];
            used.* += @intCast(piece.content.len);
            @memset(piece.content, 0);
            switch (one.what) {
                .replace => |content| @memcpy(piece.content[0..content.len], content),
                .write => |write_| {
                    const old = &s.parts.table[one.file];
                    const old_count = old.count(block_size);
                    const from = write_.at - piece.first * block_size;
                    const to = from + write_.content.len;
                    const last = piece.end - 1;
                    if (from != 0 and piece.first < old_count)
                        try s.readBlock(old.blocks[piece.first], piece.content[0..block_size]);
                    const last_content = piece.content[(last - piece.first) * block_size ..];
                    if (to % block_size != 0 and last < old_count and (from == 0 or last != piece.first))
                        try s.readBlock(old.blocks[last], last_content);
                    @memcpy(piece.content[from..to], write_.content);
                },
                .remove => {},
            }
        }

        pub fn readBlock(s: *Self, block: Block, into: []u8) !void {
            if (s.shape.way == .append)
                try ring.read(s, block.place, into)
            else if (s.parts.moved.len > 0 and s.parts.moved[block.place] != 0)
                try ring.read(s, s.parts.moved[block.place] - 1, into)
            else
                try s.get(s.places.content + @as(u64, block.place) * s.shape.block_sectors, into);
            if (s.shape.way.hasSums() and Sum.hash(into) != block.sum) return error.Damaged;
        }

        /// Whether the disk has the block and its checksum is right.
        pub fn fits(s: *Self, block: Block) !bool {
            s.readBlock(block, s.parts.spare) catch |err| return switch (err) {
                error.Damaged => false,
                else => if (err == error.Unreadable) false else err,
            };
            return true;
        }

        /// The same for all blocks of the entries in a sector of the table that are from this group.
        pub fn contentFits(s: *Self, sector: *align(8) const Sector, number: u64) !bool {
            for (@as(*const [layout.entries_in_sector]Entry, @ptrCast(sector))) |*entry| {
                if (entry.number != number) continue;
                if (!s.canBe(entry)) return false;
                for (entry.blocks[0..entry.count(s.shape.blockSize())]) |block| if (!try s.fits(block)) return false;
            }
            return true;
        }

        /// False: the disk says that it cannot read the sector. That is what is left of a write that
        /// was cut off, where such a write is possible.
        pub fn readIfThere(s: *Self, sector: u64, into: *Sector) !bool {
            s.get(sector, into) catch |err| return if (err == error.Unreadable) false else err;
            return true;
        }

        pub const Stretch = struct {
            count: u32,
            /// Off: whatever these sectors have, the answer is the same.
            matters: bool = true,
        };

        /// How many of these sectors `highest` in ring.zig reads next: all of them. Only the model of a
        /// disk makes it less, see tests/disk.zig.
        pub fn nextStretch(s: *Self, first: u32, count: u32, limit: u64, numberIn: anytype) Stretch {
            if (can_leave_out) return s.disk.nextStretch(first, count, limit, s, numberIn);
            return .{ .count = count };
        }

        // Whole sectors from the start of the memory, which begins at a multiple of 8.
        pub fn give(s: *Self, sector: u64, from: []const u8) !void {
            s.under_way = true;
            try s.disk.write(sector, @alignCast(from));
        }

        pub fn get(s: *Self, sector: u64, into: []u8) !void {
            try s.disk.read(sector, @alignCast(into));
        }

        /// Before anything is read, or memory used again that was given to the disk.
        pub fn settle(s: *Self) !void {
            if (!s.under_way) return;
            errdefer s.broken = true;
            try s.disk.wait();
            s.under_way = false;
        }

        pub fn flush(s: *Self, which: Flush) !void {
            if (can_leave_out) if (s.left_out) |left_out| if (left_out.flush == which) {
                left_out.count.* += 1;
                switch (left_out.what) {
                    .wait => try s.disk.flush(),
                    .flush => try s.settle(),
                }
                return;
            };
            // A flush covers only what had ended when it was sent.
            try s.settle();
            try s.disk.flush();
        }

        /// The first block that is free, for block `i` of the piece. There is one: see `makeRoom`.
        pub fn allocate(s: *Self, piece: *Piece, i: u32) void {
            const place = std.mem.findScalar(State, s.parts.blocks, .free).?;
            s.parts.blocks[place] = .used;
            s.free -= 1;
            piece.new.blocks[i].place = @intCast(place);
        }

        pub fn release(s: *Self, block: Block, state: State) void {
            // In place, after a cut, two files may have the same block.
            if (s.parts.blocks[block.place] != .used) return;
            s.parts.blocks[block.place] = state;
            if (state == .free) s.free += 1 else s.leaving += 1;
        }

        /// Gives the new blocks of a piece to the disk, neighbours as one write.
        pub fn giveContent(s: *Self, piece: *Piece) !void {
            const block_size = s.shape.blockSize();
            const blocks = piece.new.blocks[piece.first..piece.end];
            for (blocks, 0..) |*block, i| {
                block.sum = if (s.shape.way.hasSums()) Sum.hash(piece.content[i * block_size ..][0..block_size]) else 0;
            }
            var from: usize = 0;
            for (1..blocks.len + 1) |to| {
                if (to < blocks.len and blocks[to].place == blocks[to - 1].place + 1) continue;
                const sector = s.places.content + @as(u64, blocks[from].place) * s.shape.block_sectors;
                try s.give(sector, piece.content[from * block_size .. to * block_size]);
                from = to;
            }
        }

        pub fn setEntry(s: *Self, piece: *const Piece) void {
            s.parts.table[piece.file] = piece.new;
            s.parts.changed[piece.file / layout.entries_in_sector] = true;
        }

        /// Gives the changed sectors of the table to the disk. Each is a write of its own: of a
        /// longer one no disk promises that every sector is old or new.
        pub fn giveTable(s: *Self) !void {
            const bytes = std.mem.sliceAsBytes(s.parts.table);
            for (s.parts.changed, 0..) |*changed, i| {
                if (!changed.*) continue;
                try s.give(s.places.table + i, bytes[i * sector_size ..][0..sector_size]);
                changed.* = false;
            }
        }

        pub fn readTable(s: *Self) !void {
            try s.get(s.places.table, std.mem.sliceAsBytes(s.parts.table));
        }

        /// After the table is complete: which blocks are free, and the highest number.
        pub fn countBlocks(s: *Self) void {
            @memset(s.parts.blocks, .free);
            for (s.parts.table) |*entry| {
                if (entry.number <= layout.most_number) s.number = @max(s.number, entry.number + 1);
                if (!s.canBe(entry)) {
                    entry.* = .{ .state = Entry.damaged };
                    continue;
                }
                for (entry.blocks[0..entry.count(s.shape.blockSize())]) |block| s.parts.blocks[block.place] = .used;
            }
            s.free = @intCast(std.mem.countScalar(State, s.parts.blocks, .free));
        }

        /// What the entries in this older sector of the table name is not free yet.
        pub fn keepBlocks(s: *Self, sector: *align(8) const Sector) void {
            for (@as(*const [layout.entries_in_sector]Entry, @ptrCast(sector))) |*entry| {
                if (!s.canBe(entry)) continue;
                for (entry.blocks[0..entry.count(s.shape.blockSize())]) |block| {
                    if (s.parts.blocks[block.place] != .free) continue;
                    s.parts.blocks[block.place] = .left;
                    s.free -= 1;
                    s.left += 1;
                }
            }
        }

        pub fn canBe(s: *const Self, entry: *const Entry) bool {
            if (entry.number > layout.most_number) return false;
            if (entry.state == Entry.gone) return true;
            if (entry.state != Entry.there or entry.size > layout.file_blocks * s.shape.blockSize()) return false;
            for (entry.blocks[0..entry.count(s.shape.blockSize())]) |block| {
                if (block.place >= if (s.shape.way == .append) s.places.ring_sectors else s.shape.blocks) return false;
            }
            return true;
        }
    };
}
