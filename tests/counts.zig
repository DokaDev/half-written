// SPDX-License-Identifier: GPL-2.0-or-later
//! What each way costs: writes, sectors, flushes and reads of changes and of the repair, and the
//! space that files cannot have. Counted on a disk that is only memory. Blocks have 4096 bytes.
const std = @import("std");
const store = @import("store");
const Way = store.Way;
const testing = std.testing;
const sector_size = store.sector_size;

const Counts = struct {
    writes: u64 = 0,
    written: u64 = 0,
    waits: u64 = 0,
    flushes: u64 = 0,
    reads: u64 = 0,
    read: u64 = 0,
};

/// None of them happens. The store tells an unreadable sector from other errors.
const Error = error{ Unreadable, Failed };

/// A disk that counts what it is asked for.
const Disk = struct {
    bytes: []u8,
    counts: Counts = .{},
    /// Tells the store that there is nothing to be found where it only looks for damage.
    without_looking: bool = false,

    pub fn nextStretch(d: *const Disk, _: u32, count: u32, _: u64, _: *Store, _: anytype) Store.Stretch {
        return .{ .count = count, .matters = !d.without_looking };
    }

    pub fn sectors(d: *const Disk) u64 {
        return d.bytes.len / sector_size;
    }

    pub fn read(d: *Disk, sector: u64, into: []align(4) u8) Error!void {
        @memcpy(into, d.bytes[sector * sector_size ..][0..into.len]);
        d.counts.reads += 1;
        d.counts.read += into.len / sector_size;
    }

    pub fn write(d: *Disk, sector: u64, from: []align(4) const u8) Error!void {
        @memcpy(d.bytes[sector * sector_size ..][0..from.len], from);
        d.counts.writes += 1;
        d.counts.written += from.len / sector_size;
    }

    pub fn wait(d: *Disk) Error!void {
        d.counts.waits += 1;
    }

    pub fn flush(d: *Disk) Error!void {
        d.counts.flushes += 1;
    }
};

const Store = store.Store(Disk);
const block_size = 4096;
const large = store.file_blocks * block_size;

/// A store with files 0 to `files` of `size` bytes.
const Filled = struct {
    gpa: std.mem.Allocator,
    disk: *Disk,
    memory: []align(8) u8,
    s: Store,
    content: []u8,

    fn init(gpa: std.mem.Allocator, shape: store.Shape, files: u32, size: u32) !Filled {
        const disk = try gpa.create(Disk);
        errdefer gpa.destroy(disk);
        disk.* = .{ .bytes = try gpa.alloc(u8, store.sectorsNeeded(shape) * sector_size) };
        errdefer gpa.free(disk.bytes);
        @memset(disk.bytes, 0);
        const memory = try gpa.alignedAlloc(u8, .@"8", store.memoryNeeded(shape));
        errdefer gpa.free(memory);
        const content = try gpa.alloc(u8, large);
        errdefer gpa.free(content);
        @memset(content, 0x5a);
        try store.format(disk, shape, memory);
        var filled: Filled = .{ .gpa = gpa, .disk = disk, .memory = memory, .s = try .open(disk, memory), .content = content };
        for (0..files) |file| try filled.replace(@intCast(file), size);
        return filled;
    }

    fn deinit(f: *Filled) void {
        f.gpa.free(f.content);
        f.gpa.free(f.memory);
        f.gpa.free(f.disk.bytes);
        f.gpa.destroy(f.disk);
    }

    fn give(f: *Filled, file: u32, size: u32) !void {
        try f.s.change(&.{.{ .file = file, .what = .{ .replace = f.content[0..size] } }});
    }

    fn replace(f: *Filled, file: u32, size: u32) !void {
        try f.give(file, size);
        try f.s.confirm();
    }
};

/// A journal of 2 MiB. Without one there are more blocks, so that all disks have the same size.
fn shapeFor(way: Way, files: u32, blocks: u32) store.Shape {
    const journal = 4096;
    return .{
        .way = way,
        .block_sectors = 8,
        .files = files,
        .blocks = if (store.hasJournal(way)) blocks else blocks + journal / 8,
        .journal = journal,
        .id = 1,
    };
}

/// So many changes that emptying the journal and moving in the log are in the average as often as
/// they come.
const all_changes = 6400;

fn changesOf(gpa: std.mem.Allocator, way: Way, size: u32, together: u32) !Counts {
    var filled: Filled = try .init(gpa, shapeFor(way, 64, 2048), 64, size);
    defer filled.deinit();
    filled.disk.counts = .{};
    for (0..all_changes) |n| {
        try filled.give(@intCast(n % 64), size);
        if ((n + 1) % together == 0) try filled.s.confirm();
    }
    return filled.disk.counts;
}

/// The counts of a start: the fewest and the most reads of all that come after one change each,
/// and the writes and flushes of the one with the most.
fn repairOf(gpa: std.mem.Allocator, shape: store.Shape, without_looking: bool) ![2]Counts {
    var filled: Filled = try .init(gpa, shape, shape.files, 100);
    defer filled.deinit();
    var copy: Disk = .{ .bytes = try gpa.alloc(u8, filled.disk.bytes.len), .without_looking = without_looking };
    defer gpa.free(copy.bytes);
    const memory = try gpa.alignedAlloc(u8, .@"8", filled.memory.len);
    defer gpa.free(memory);
    var fewest: Counts = .{ .read = std.math.maxInt(u64) };
    var most: Counts = .{};
    // Once around in the largest journal with the smallest groups.
    for (0..1500) |n| {
        try filled.replace(@intCast(n % shape.files), 100);
        // Each store is looked at in steps that have no common factor with a round of anything.
        if (n % 7 != 0) continue;
        @memcpy(copy.bytes, filled.disk.bytes);
        copy.counts = .{};
        _ = try Store.open(&copy, memory);
        if (copy.counts.read < fewest.read) fewest = copy.counts;
        if (copy.counts.read > most.read) most = copy.counts;
    }
    return .{ fewest, most };
}

/// How many large files fit so that each can still be replaced by one of the same size.
fn mostFiles(gpa: std.mem.Allocator, shape: store.Shape) !u32 {
    var files: u32 = 1;
    while (true) : (files += 1) {
        var filled = Filled.init(gpa, shape, files, large) catch |err| switch (err) {
            error.Full => return files - 1,
            else => return err,
        };
        defer filled.deinit();
        for (0..2 * files) |n| filled.replace(@intCast(n % files), large) catch |err| switch (err) {
            error.Full => return files - 1,
            else => return err,
        };
    }
}

pub fn run(gpa: std.mem.Allocator, out: *std.Io.Writer, way: Way) !void {
    for ([_]u32{ 100, large }) |size| for ([_]u32{ 1, 8, 64 }) |together| {
        const c = try changesOf(gpa, way, size, together);
        try out.print("{t} replace {d} bytes, {d} for one confirm: for {d} changes writes {d} sectors {d} waits {d} flushes {d} reads {d}\n", .{ way, size, together, all_changes, c.writes, c.written, c.waits, c.flushes, c.reads });
        try out.flush();
    };
    const by_journal = store.hasJournal(way) or way == .append;
    for ([_]u32{ 15, 60, 240 }) |files| for ([_]u32{ 256, 1024, 4096 }) |ring| {
        if (!by_journal and ring != 256) continue;
        var shape = shapeFor(way, files, 512);
        shape.journal = ring;
        // The live content has to fit, so the log is that much larger.
        if (way == .append) shape.blocks = 2 * files + ring / 8;
        for ([_]bool{ false, true }) |without_looking| {
            if (without_looking and !by_journal) continue;
            const c = try repairOf(gpa, shape, without_looking);
            try out.print("{t} start with {d} files", .{ way, files });
            if (by_journal) try out.print(", {s} of {d} sectors", .{ if (way == .append) "log" else "journal", if (way == .append) shape.blocks * 8 else ring });
            for ([_][]const u8{ "fewest", "most" }, c) |name, n| try out.print(" | {s}: reads {d} sectors {d} writes {d} sectors {d} flushes {d}", .{ name, n.reads, n.read, n.writes, n.written, n.flushes });
            if (without_looking) try out.writeAll(" | if it does not look for damage");
            try out.writeAll("\n");
            try out.flush();
        }
    };
    const shape = shapeFor(way, 120, 512);
    const sectors = store.sectorsNeeded(shape);
    const files = try mostFiles(gpa, shape);
    try out.print("{t} space: disk {d} sectors, outside of the content {d}, content that can still be replaced {d}\n", .{ way, sectors, sectors - @as(u64, shape.blocks) * 8, files * store.file_blocks * 8 });
    try out.flush();
}

test "flushes and writes of one change" {
    for (std.enums.values(Way)) |way| {
        var filled: Filled = try .init(testing.allocator, shapeFor(way, 15, 64), 4, 100);
        defer filled.deinit();
        filled.disk.counts = .{};
        try filled.replace(1, 100);
        const c = filled.disk.counts;
        errdefer std.debug.print("{t} {any}\n", .{ way, c });
        try testing.expectEqual(@as(u64, switch (way) {
            .in_place, .in_place_sum, .new_place_sum, .journal_sum, .journal_entries_sum, .copy_on_write_sum, .both_roots_sum, .append => 1,
            .new_place, .journal, .journal_entries, .journal_entries_over, .copy_on_write, .both_roots => 2,
        }), c.flushes);
        // The content is one block, and the rest are single sectors.
        try testing.expect(c.written >= 8 + 1 and c.written <= 8 + 8 + 4);
    }
}
