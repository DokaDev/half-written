// SPDX-License-Identifier: GPL-2.0-or-later
//! How long changes, confirmations and a start take on the disk of the machine. The shapes and the changes
//! are those of tests/counts.zig, which counts what each of them asks of the disk.
const std = @import("std");
const store = @import("store");
const clock = @import("clock.zig");
const memory = @import("memory.zig");
const nvme = @import("nvme.zig");
const serial = @import("serial.zig");
const task = @import("task.zig");

const large = store.file_blocks * block_size;
const block_size = 4096;
const rounds = 101;

var content: [large]u8 align(memory.page_size) = @splat(0x5a);
var ticks: [rounds]u64 = undefined;

/// The disk without a store: what every time below is made of.
pub fn base(disk: *nvme.Disk) !void {
    for ([_]usize{ store.sector_size, block_size, large }) |size| {
        var flushes: [rounds]u64 = undefined;
        for (&ticks, &flushes, 0..) |*write, *flush, i| {
            const begin = clock.now();
            // Always at a multiple of 4096 and not twice at the same place.
            try disk.write(i * (large / store.sector_size), content[0..size]);
            try disk.wait();
            const written = clock.now();
            try disk.flush();
            write.* = written - begin;
            flush.* = clock.now() - written;
        }
        print("write {d}", .{size}, &ticks);
        print("flush after a write of {d}", .{size}, &flushes);
    }
    for (&ticks) |*flush| {
        const begin = clock.now();
        try disk.flush();
        flush.* = clock.now() - begin;
    }
    print("flush after nothing", .{}, &ticks);

    // Whether it matters for the flush where the writes before it went.
    const far = 8 << 20 >> 9;
    try oneFlush(disk, "1 at a new place", 1, struct {
        fn places(i: u64) [1]u64 {
            return .{i * 8};
        }
    }.places);
    try oneFlush(disk, "1 at the same place", 1, struct {
        fn places(_: u64) [1]u64 {
            return .{0};
        }
    }.places);
    try oneFlush(disk, "2 side by side", 2, struct {
        fn places(i: u64) [2]u64 {
            return .{ i * 8, i * 8 + 1 };
        }
    }.places);
    try oneFlush(disk, "4 side by side", 4, struct {
        fn places(i: u64) [4]u64 {
            return .{ i * 8, i * 8 + 1, i * 8 + 2, i * 8 + 3 };
        }
    }.places);
    try oneFlush(disk, "2 new places, 64 KiB apart", 2, struct {
        fn places(i: u64) [2]u64 {
            return .{ i * 8, i * 8 + 128 };
        }
    }.places);
    try oneFlush(disk, "2 new places, 8 MiB apart", 2, struct {
        fn places(i: u64) [2]u64 {
            return .{ i * 8, far + i * 8 };
        }
    }.places);
    try oneFlush(disk, "1 new place and 1 the same, 64 KiB apart or more", 2, struct {
        fn places(i: u64) [2]u64 {
            return .{ 128 + i * 8, 0 };
        }
    }.places);
    try oneFlush(disk, "1 new place and 1 the same, 8 MiB apart", 2, struct {
        fn places(i: u64) [2]u64 {
            return .{ far + i * 8, 0 };
        }
    }.places);
}

/// Writes of 512 bytes, all under way at once, and one flush.
fn oneFlush(disk: *nvme.Disk, comptime name: []const u8, comptime count: usize, comptime places: fn (u64) [count]u64) !void {
    for (&ticks, 0..) |*time, i| {
        const begin = clock.now();
        for (places(i)) |sector| try disk.write(sector, content[0..store.sector_size]);
        try disk.wait();
        try disk.flush();
        time.* = clock.now() - begin;
    }
    print("one flush for writes of 512: " ++ name, .{}, &ticks);
}

pub fn ofWay(disk: anytype, way: store.Way, room: *task.Room) !void {
    for ([_]u32{ 100, large }) |size| for ([_]u32{ 1, 8, 64 }) |together| {
        const files = 64;
        var s = try filled(disk, shapeFor(way, files, 2048, 4096), size, room);
        var file: u32 = 0;
        // One round more, which is not counted: the first one still ends what the filling has left.
        for (0..rounds + 1) |round| {
            const begin = clock.now();
            for (0..together) |_| {
                try s.change(&.{.{ .file = file, .what = .{ .replace = content[0..size] } }});
                file = (file + 1) % files;
            }
            try s.confirm();
            if (round > 0) ticks[round - 1] = clock.now() - begin;
        }
        try mustHave(&s, files, size);
        print("{t} replace {d} bytes, {d} for one confirm", .{ way, size, together }, &ticks);
    };

    const by_journal = store.hasJournal(way) or way == .append;
    for ([_]u32{ 256, 1024, 4096 }) |ring| {
        if (!by_journal and ring != 256) continue;
        const files = 60;
        var shape = shapeFor(way, files, 512, ring);
        if (way == .append) shape.blocks = 2 * files + ring / 8;
        var s = try filled(disk, shape, 100, room);
        for (&ticks, 0..) |*start, i| {
            // So that there is something to repair, at another place of the journal each time.
            try s.change(&.{.{ .file = @intCast(i % files), .what = .{ .replace = content[0..100] } }});
            try s.confirm();
            const begin = clock.now();
            s = try .open(disk, &room.store);
            start.* = clock.now() - begin;
        }
        try mustHave(&s, files, 100);
        if (by_journal)
            print("{t} start with {d} files, journal or log of {d} sectors", .{
                way, files, if (way == .append) shape.blocks * shape.block_sectors else shape.journal,
            }, &ticks)
        else
            print("{t} start with {d} files", .{ way, files }, &ticks);
    }
}

fn shapeFor(way: store.Way, files: u32, blocks: u32, journal: u32) store.Shape {
    const has_journal = store.hasJournal(way);
    return .{
        .way = way,
        .block_sectors = block_size / store.sector_size,
        .files = files,
        .blocks = if (has_journal) blocks else blocks + 512,
        .journal = if (has_journal) journal else 0,
        .id = 1,
    };
}

fn filled(disk: anytype, shape: store.Shape, size: u32, room: *task.Room) !store.Store(@TypeOf(disk.*)) {
    if (store.memoryNeeded(shape) > room.store.len) return error.TooLittleMemory;
    try store.format(disk, shape, &room.store);
    var s = try store.Store(@TypeOf(disk.*)).open(disk, &room.store);
    for (0..shape.files) |file| {
        try s.change(&.{.{ .file = @intCast(file), .what = .{ .replace = content[0..size] } }});
        try s.confirm();
    }
    return s;
}

/// A time of something that was not done would look good.
fn mustHave(s: anytype, files: u32, size: u32) !void {
    for (0..files) |file| if (try s.size(@intCast(file)) != size) return error.WrongSize;
}

/// In microseconds. A quarter of the rounds was faster than the second number, a quarter slower than the
/// fourth.
fn print(comptime name: []const u8, arguments: anytype, times: *[rounds]u64) void {
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    serial.print("TIME " ++ name ++ ":", arguments);
    for ([_][]const u8{ "lowest", "quarter", "median", "three quarters", "highest" }, 0..) |label, i| {
        const ns = clock.nanoseconds(times[i * (rounds - 1) / 4]);
        serial.print(" {s} {d}.{d:0>2}", .{ label, ns / 1000, ns % 1000 / 10 });
    }
    serial.print("\n", .{});
}
