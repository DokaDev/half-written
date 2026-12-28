// SPDX-License-Identifier: GPL-2.0-or-later
//! Disks that no cut can leave. Whatever is on them, `open`, `read`, `change` and `confirm` return a
//! result or an error: they do not panic, do not run forever, and do not touch a sector outside of
//! the store. Whether the files are right is not asked here.
//!
//! Each disk is a finished store in which one to four things were done: two sectors exchanged, a
//! sector taken from an earlier time, filled with random bytes, or one field changed. On every
//! second disk all checksums are made right again, or hardly anything would get past them.
const std = @import("std");
const store = @import("store");
const Way = store.Way;
const on_disk = store.on_disk;
const Entry = on_disk.Entry;
const Sum = on_disk.Sum;
const sector_size = store.sector_size;
const Bytes = []align(8) u8;

/// The store tells an unreadable sector from other errors, but there is none here.
const Error = error{ Unreadable, Outside, Endless };

const Disk = struct {
    bytes: Bytes,
    /// Sectors before this one were asked for.
    end: u64 = 0,
    calls: u32 = 0,
    wrong: ?Error = null,

    /// For four changes, or for one `open`. The most that a store has needed is in `Result`.
    const most_calls = 2000;

    fn place(d: *Disk, sector: u64, length: usize) Error![]u8 {
        d.calls += 1;
        if (d.calls > most_calls) d.wrong = error.Endless;
        const count = length / sector_size;
        if (sector > d.sectors() or count > d.sectors() - sector) d.wrong = error.Outside;
        if (d.wrong) |wrong| return wrong;
        d.end = @max(d.end, sector + count);
        return d.bytes[@intCast(sector * sector_size)..][0..length];
    }

    pub fn sectors(d: *const Disk) u64 {
        return d.bytes.len / sector_size;
    }

    pub fn read(d: *Disk, sector: u64, into: []align(4) u8) Error!void {
        @memcpy(into, try d.place(sector, into.len));
    }

    pub fn write(d: *Disk, sector: u64, from: []align(4) const u8) Error!void {
        @memcpy(try d.place(sector, from.len), from);
    }

    pub fn wait(d: *Disk) Error!void {
        _ = try d.place(0, 0);
    }

    pub fn flush(d: *Disk) Error!void {
        _ = try d.place(0, 0);
    }

    pub fn nextStretch(_: *const Disk, _: u32, count: u32, _: u64, _: *Store, _: anytype) Store.Stretch {
        return .{ .count = count };
    }
};

const Store = store.Store(Disk);

pub const Result = struct {
    disks: u64 = 0,
    opened: u64 = 0,
    changed: u64 = 0,
    refused: u64 = 0,
    read: u64 = 0,
    unreadable: u64 = 0,
    most_calls: u32 = 0,
};

/// Small, so that a change of one sector often hits something, and the ring goes round often.
fn shapeOf(way: Way, block_sectors: u32) store.Shape {
    return .{ .way = way, .block_sectors = block_sectors, .files = 10, .blocks = if (way == .append) 90 else 24, .journal = 24 * block_sectors, .id = 7 };
}

const files_used = 4;
const times = 24;

pub fn run(gpa: std.mem.Allocator, way: Way, seed: u64, disks: u32) !Result {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var result: Result = .{};
    for ([_]u32{ 1, 2 }) |block_sectors| {
        const shape = shapeOf(way, block_sectors);
        // Another shape in sector 0 can need more.
        const memory = try arena.alignedAlloc(u8, .@"8", 4 * store.memoryNeeded(shape));
        const buffer = try arena.alloc(u8, store.files_at_once * store.file_blocks * shape.blockSize());
        const earlier = try pastOf(arena, random, shape, memory, buffer);
        const bytes = try arena.alignedAlloc(u8, .@"8", earlier[0].len);
        for (0..disks / 2) |_| {
            @memcpy(bytes, earlier[times / 2 + random.uintLessThan(usize, times / 2)]);
            for (0..1 + random.uintLessThan(u32, 4)) |_| spoil(random, shape, bytes, earlier);
            if (random.boolean()) mend(bytes, shape);
            var disk: Disk = .{ .bytes = bytes };
            use(&disk, random, memory, buffer, &result) catch |err| if (disk.wrong == null) switch (err) {
                error.OutOfRange, error.WrongSize => return err,
                else => {},
            };
            if (disk.wrong) |wrong| return wrong;
            result.disks += 1;
        }
    }
    return result;
}

/// The same store after each of its changes.
fn pastOf(arena: std.mem.Allocator, random: std.Random, shape: store.Shape, memory: Bytes, buffer: []u8) ![times]Bytes {
    var disk: Disk = .{ .bytes = try arena.alignedAlloc(u8, .@"8", @intCast(store.sectorsNeeded(shape) * sector_size)) };
    @memset(disk.bytes, 0);
    try store.format(&disk, shape, memory);
    var s: Store = try .open(&disk, memory);
    var past: [times]Bytes = undefined;
    for (&past) |*time| {
        disk.calls = 0;
        // Without the second one all groups would have one change.
        for (0..1 + random.uintLessThan(u32, 2)) |_| change(&s, random, buffer) catch |err| switch (err) {
            error.Full, error.TooLarge, error.NoSuchFile => {},
            else => return err,
        };
        if (random.uintLessThan(u8, 4) > 0) try s.confirm();
        time.* = try arena.alignedAlloc(u8, .@"8", disk.bytes.len);
        @memcpy(time.*, disk.bytes);
    }
    return past;
}

fn change(s: *Store, random: std.Random, buffer: []u8) !void {
    var list: [store.files_at_once]store.Change = undefined;
    const count = random.intRangeAtMost(usize, 1, list.len);
    const first = random.uintLessThan(u32, files_used);
    const most = buffer.len / list.len;
    for (list[0..count], 0..) |*one, i| {
        const file = (first + @as(u32, @intCast(i))) % files_used;
        const size = try s.size(file) orelse 0;
        if (size > most) return error.WrongSize;
        // Mostly small ones, so that not all of them fail because the disk is full.
        const at = random.uintAtMost(u32, size);
        const length = random.uintAtMost(usize, @min(most - at, if (random.boolean()) most else 700));
        const content = buffer[i * most ..][0..length];
        random.bytes(content);
        one.* = .{ .file = file, .what = switch (random.uintLessThan(u8, 6)) {
            0 => .remove,
            1, 2 => .{ .write = .{ .at = at, .content = content } },
            else => .{ .replace = content },
        } };
    }
    try s.change(list[0..count]);
}

fn use(disk: *Disk, random: std.Random, memory: Bytes, buffer: []u8, result: *Result) !void {
    for (0..2) |_| {
        disk.calls = 0;
        @memset(memory, 0xaa);
        var s: Store = try .open(disk, memory);
        result.opened += 1;
        for (0..2) |_| {
            for (0..s.shape.files) |file| {
                const size = s.size(@intCast(file)) catch null orelse continue;
                if (size > store.file_blocks * s.shape.blockSize()) return error.WrongSize;
                // A changed shape has other sizes.
                const wanted = buffer[0..@min(size, buffer.len)];
                if (s.read(@intCast(file), 0, wanted)) |_| result.read += 1 else |_| result.unreadable += 1;
            }
            if (disk.end > s.places.end) return error.OutOfRange;
            result.most_calls = @max(result.most_calls, disk.calls);
            disk.calls = 0;
            for (0..4) |_| {
                if (change(&s, random, buffer)) |_| result.changed += 1 else |err| {
                    if (err == error.WrongSize) return err;
                    result.refused += 1;
                }
                if (random.boolean()) s.confirm() catch {};
            }
        }
    }
}

fn sectorOf(bytes: Bytes, sector: usize) *align(8) [sector_size]u8 {
    return @alignCast(bytes[sector * sector_size ..][0..sector_size]);
}

/// A sector for the next thing that is done, mostly one that says where something is.
fn choose(random: std.Random, shape: store.Shape, bytes: Bytes) usize {
    const places = shape.places();
    const by_ring = places.ring_sectors > 0;
    switch (random.uintLessThan(u8, 8)) {
        0 => return 0,
        1 => return places.start,
        2 => return if (by_ring) places.start else places.start * 2,
        3 => return random.uintLessThan(usize, bytes.len / sector_size),
        4 => {},
        else => if (by_ring) {
            // The first one from here on that begins a record or belongs to a group.
            const from = random.uintLessThan(usize, places.ring_sectors);
            for (from..from + places.ring_sectors) |i| {
                const sector = places.ring + i % places.ring_sectors;
                const magic = std.mem.bytesToValue(u64, sectorOf(bytes, sector)[0..8]);
                if (magic == on_disk.Header.right_magic or magic == on_disk.Record.right_magic) return sector;
            }
        },
    }
    if (shape.way == .append) return 0;
    return random.intRangeLessThan(usize, places.table, places.content);
}

fn spoil(random: std.Random, shape: store.Shape, bytes: Bytes, earlier: [times]Bytes) void {
    const at = choose(random, shape, bytes);
    const sector = sectorOf(bytes, at);
    switch (random.uintLessThan(u8, 8)) {
        0 => std.mem.swap([sector_size]u8, sector, sectorOf(bytes, choose(random, shape, bytes))),
        1 => sector.* = sectorOf(earlier[random.uintLessThan(usize, times)], at).*,
        2 => random.bytes(sector),
        else => {
            // Everything but the runs, the entries and the places of a table is in the first 48 bytes.
            const among: usize = if (random.boolean()) 48 else sector_size;
            if (random.boolean()) {
                const fields: *[sector_size / 4]u32 = @ptrCast(sector);
                spoilField(u32, random, &fields[random.uintLessThan(usize, among / 4)], shape);
            } else {
                const fields: *[sector_size / 8]u64 = @ptrCast(sector);
                spoilField(u64, random, &fields[random.uintLessThan(usize, among / 8)], shape);
            }
        },
    }
}

/// Where a comparison could be wrong by one, and what no store would write.
fn spoilField(comptime T: type, random: std.Random, field: *T, shape: store.Shape) void {
    const places = shape.places();
    field.* = switch (random.uintLessThan(u8, 12)) {
        0 => std.math.maxInt(T) - random.uintLessThan(T, 3),
        1 => field.* +% 1,
        2 => field.* -% 1,
        3 => field.* ^ @as(T, 1) << random.int(std.math.Log2Int(T)),
        4 => shape.blocks,
        5 => places.ring_sectors,
        6 => places.end - random.uintLessThan(u32, 3),
        7 => random.int(T),
        8, 9 => random.uintLessThan(u32, 4),
        else => random.uintLessThan(u32, 40),
    };
}

/// Makes the checksums right for what is there now.
fn mend(bytes: Bytes, shape: store.Shape) void {
    const places = shape.places();
    const Super = on_disk.Super;
    const super: *Super = @ptrCast(sectorOf(bytes, 0));
    super.sum = 0;
    super.sum = Sum.hash(std.mem.asBytes(super));
    switch (shape.way) {
        .journal_sum, .journal_entries_sum => mendStart(on_disk.JournalStart, sectorOf(bytes, places.start)),
        .append => mendStart(on_disk.LogStart, sectorOf(bytes, places.start)),
        else => {},
    }
    const ring: Ring = .{ .bytes = bytes[places.ring * sector_size ..][0 .. places.ring_sectors * sector_size] };

    if (shape.way == .append) for (0..places.ring_sectors) |i| {
        const record: *on_disk.Record = @ptrCast(sectorOf(@alignCast(ring.bytes), i));
        if (record.magic != on_disk.Record.right_magic) continue;
        for (&record.entries) |*entry| for (blocksOf(entry, shape)) |*block| {
            if (block.place < places.ring_sectors) block.sum = ring.hash(block.place, shape.block_sectors);
        };
        record.sum = record.sumOf();
    } else if (shape.way.hasSums()) for (places.start + 1..places.content) |i| {
        if (std.mem.bytesToValue(u64, sectorOf(bytes, i)[0..8]) == on_disk.Header.right_magic) continue;
        const entries: *[sector_size / @sizeOf(Entry)]Entry = @ptrCast(sectorOf(bytes, i));
        for (entries) |*entry| for (blocksOf(entry, shape)) |*block| {
            if (block.place >= shape.blocks) continue;
            block.sum = Sum.hash(bytes[(places.content + block.place * shape.block_sectors) * sector_size ..][0..shape.blockSize()]);
        };
    };

    if (shape.way == .journal_sum or shape.way == .journal_entries_sum) for (0..places.ring_sectors) |i| {
        const header: *on_disk.Header = @ptrCast(sectorOf(@alignCast(ring.bytes), i));
        if (header.magic != on_disk.Header.right_magic or header.kind != .sectors) continue;
        var sectors: u32 = 1;
        for (header.runs[0..@min(header.count, header.runs.len)]) |run_| sectors +|= run_.sectors;
        if (sectors > places.ring_sectors) continue;
        header.sum = 0;
        header.sum = ring.hash(@intCast(i), sectors);
    };

    if (shape.way.hasSums() and shape.way.tableCopies() > 1 and shape.way != .new_place_sum) for (0..2) |which| {
        const root: *on_disk.Root = @ptrCast(sectorOf(bytes, places.start * (1 + which)));
        for (root.table[0..shape.tableSectors()]) |*block| {
            if (block.place < places.content - places.table) block.sum = Sum.hash(sectorOf(bytes, places.table + block.place));
        }
        root.sum = root.sumOf();
    };
}

fn mendStart(comptime Start: type, sector: *align(8) [sector_size]u8) void {
    const start: *Start = @ptrCast(sector);
    start.sum = start.sumOf();
}

fn blocksOf(entry: *Entry, shape: store.Shape) []@TypeOf(@as(Entry, undefined).blocks[0]) {
    return entry.blocks[0..@min(entry.count(shape.blockSize()), entry.blocks.len)];
}

const Ring = struct {
    bytes: []u8,

    fn hash(ring: *const Ring, from: u32, sectors: u32) u32 {
        var sum: Sum = .init();
        for (from..from + sectors) |i| sum.update(ring.bytes[i * sector_size % ring.bytes.len ..][0..sector_size]);
        return sum.final();
    }
};

test "whatever is on the disk, there is a result or an error" {
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        // So many show a mistake in any of the comparisons that keep nonsense out, see mistakes.py.
        const result = try run(std.testing.allocator, way, 1, if (way == .append or store.hasJournal(way)) 4000 else 2000);
        // Some of each, or nothing was tried.
        for ([_]u64{ result.opened, 2 * result.disks - result.opened, result.changed, result.refused, result.read }) |count| {
            try std.testing.expect(count > 0);
        }
    }
}
