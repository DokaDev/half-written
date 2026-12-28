// SPDX-License-Identifier: GPL-2.0-or-later
//! Tries of the driver on an empty disk of at least 4 MiB. Every sector gets a pattern of its own number
//! and of the round, so data in the wrong place or from an earlier round does not look right.
const std = @import("std");
const memory = @import("memory.zig");
const nvme = @import("nvme.zig");
const queue = @import("queue.zig");
const serial = @import("serial.zig");

const Disk = nvme.Disk;
const sector_size = nvme.sector_size;
const page = memory.page_size;
const guard = 0xa5;

/// One more than the largest transfer of QEMU, with room for an offset and for what must stay untouched on
/// both sides.
const most_sectors = 1024 + 1;
const room = most_sectors * sector_size + 3 * page;
var source: [room]u8 align(page) = undefined;
var target: [room]u8 align(page) = undefined;

pub fn run(disk: *Disk) !void {
    var round: u32 = 1;
    try allOffsets(disk, &round);
    try allLengths(disk, &round);
    try atTheEnd(disk, &round);
    try badBuffers(disk);
    try manyAtOnce(disk, &round);
    try errorAmongMany(disk, &round);
    try nothingComes(disk);
}

/// Every offset in a page that the disk allows, with lengths that end before, at and behind the borders of
/// one, two and three pages.
fn allOffsets(disk: *Disk, round: *u32) !void {
    for ([_]usize{ 1, 7, 8, 9, 15, 16, 17, 24 }) |sectors| {
        if (sectors > largest(disk)) continue;
        for (0..page / 4) |i| {
            const offset = i * 4;
            try roundTrip(disk, round, i % 100, sectors, offset, page - 4 - offset);
        }
    }
    try disk.flush();
    serial.print("TRY every offset in a page, 8 lengths: ok\n", .{});
}

/// In sectors, as far as there is room for it.
fn largest(disk: *const Disk) usize {
    return @min(disk.facts.largest_transfer / sector_size, most_sectors);
}

fn allLengths(disk: *Disk, round: *u32) !void {
    const most = largest(disk);
    var sectors: usize = 1;
    var tried: usize = 0;
    while (sectors <= most) : (tried += 1) {
        const offset = sectors * 516 % page;
        try roundTrip(disk, round, sectors, sectors, offset, sectors * 1028 % page);
        sectors += if (sectors < 140 or sectors + 20 >= most) 1 else 7;
    }
    serial.print("TRY {d} lengths from 1 to {d} sectors: ok\n", .{ tried, most });
    if (most == most_sectors) return;

    // One more is refused, and nothing of it is sent.
    const long = (most + 1) * sector_size;
    round.* += 1;
    fill(source[0..long], 0, round.*);
    try mustFail(error.TooLong, disk.write(0, source[0..long]));
    try mustFail(error.TooLong, disk.read(0, target[0..long]));
    if (countUnderWay(disk) != 0) return error.SomethingSent;
    try disk.read(0, target[0..sector_size]);
    if (std.mem.eql(u8, target[0..sector_size], source[0..sector_size])) return error.SomethingWritten;
    try roundTrip(disk, round, 0, most, 0, 0);
    serial.print("TRY {d} sectors, one too many: refused\n", .{most + 1});
}

/// Writes, reads to another offset, and looks at the sector before and behind and at the memory around.
fn roundTrip(disk: *Disk, round: *u32, sector: u64, sectors: usize, from: usize, to: usize) !void {
    const length = sectors * sector_size;
    var edges: [2][sector_size]u8 align(4) = undefined;
    const has_before = sector > 0;
    if (has_before) try disk.read(sector - 1, &edges[0]);
    try disk.read(sector + sectors, &edges[1]);

    round.* += 1;
    const written: []align(4) u8 = @alignCast(source[from..][0..length]);
    fill(written, sector, round.*);
    try disk.write(sector, written);
    try disk.wait();

    // Two pages of guard behind are enough: a list that is one page too long shows in the first.
    const end = to + length;
    @memset(target[0..to], guard);
    @memset(target[end..][0..page], guard);
    @memset(target[to..end], 0);
    try disk.read(sector, @alignCast(target[to..end]));
    try expect(target[to..end], sector, round.*);
    if (!std.mem.allEqual(u8, target[0..to], guard) or !std.mem.allEqual(u8, target[end..][0..page], guard))
        return error.MemoryAroundChanged;

    var now: [sector_size]u8 align(4) = undefined;
    if (has_before) {
        try disk.read(sector - 1, &now);
        if (!std.mem.eql(u8, &now, &edges[0])) return error.SectorBeforeChanged;
    }
    try disk.read(sector + sectors, &now);
    if (!std.mem.eql(u8, &now, &edges[1])) return error.SectorBehindChanged;
}

fn atTheEnd(disk: *Disk, round: *u32) !void {
    const end = disk.sectors();
    round.* += 1;
    for ([_]u64{ 1, 8, 9 }) |sectors| {
        const data = source[0 .. sectors * sector_size];
        fill(data, end - sectors, round.*);
        try disk.write(end - sectors, data);
        try disk.wait();
        try disk.read(end - sectors, target[0..data.len]);
        try expect(target[0..data.len], end - sectors, round.*);
    }
    const Case = struct { sector: u64, sectors: usize };
    for ([_]Case{
        .{ .sector = end, .sectors = 1 },
        .{ .sector = end - 1, .sectors = 2 },
        .{ .sector = std.math.maxInt(u64), .sectors = 1 },
        // Sector 0, if only the lower half of the number arrived.
        .{ .sector = 1 << 32, .sectors = 1 },
    }) |case| {
        const data = source[0 .. case.sectors * sector_size];
        try mustFail(error.OutOfRange, disk.read(case.sector, target[0..data.len]));
        try disk.write(case.sector, data);
        try mustFail(error.OutOfRange, disk.wait());
        // The error has been reported and is gone, and the last sectors are as they were.
        try disk.wait();
        try disk.read(end - 9, target[0 .. 9 * sector_size]);
        try expect(target[0 .. 9 * sector_size], end - 9, round.*);
    }
    serial.print("TRY the last sector, and behind it: ok\n", .{});
}

fn badBuffers(disk: *Disk) !void {
    for ([_][]align(4) u8{ target[0..0], target[0..511], target[0..513] }) |buffer| {
        try mustFail(error.BadBuffer, disk.read(0, buffer));
        try mustFail(error.BadBuffer, disk.write(0, buffer));
    }
    const outside: [*]align(4) u8 = @ptrFromInt(0xffff_8000_0000_0000);
    try mustFail(error.BadBuffer, disk.read(0, outside[0..512]));
    try disk.wait();
    serial.print("TRY buffers that no list can describe: ok\n", .{});
}

/// Far more writes than the queue holds, without a wait. Every round goes several times through both
/// queues.
fn manyAtOnce(disk: *Disk, round: *u32) !void {
    const writes = most_sectors / 2 - 1;
    const rounds = 8;
    var most: usize = 0;
    for (0..rounds) |_| {
        round.* += 1;
        const data = source[4..][0 .. 2 * writes * sector_size];
        fill(data, 100, round.*);
        for (0..writes) |i| {
            // Not in the order of the sectors.
            const at = i * 389 % writes * 2;
            try disk.write(100 + at, @alignCast(data[at * sector_size ..][0 .. 2 * sector_size]));
            most = @max(most, countUnderWay(disk));
        }
        try disk.wait();
        try disk.flush();
        try readAll(disk, 100, target[0..data.len]);
        try expect(target[0..data.len], 100, round.*);
    }
    comptime std.debug.assert(std.math.gcd(389, writes) == 1 and writes > 4 * queue.depth);
    // Otherwise the queue was never full, and this would say nothing about a full one.
    if (most != queue.most_under_way) return error.QueueNeverFull;
    serial.print("TRY {d} times {d} writes at once, {d} under way: ok\n", .{ rounds, writes, most });
}

fn readAll(disk: *Disk, sector: u64, into: []align(4) u8) !void {
    const most: usize = @intCast(disk.facts.largest_transfer);
    var done: usize = 0;
    while (done < into.len) : (done += most)
        try disk.read(sector + done / sector_size, @alignCast(into[done..@min(done + most, into.len)]));
}

fn countUnderWay(disk: *const Disk) usize {
    return std.mem.countScalar(bool, &disk.io.under_way, true);
}

/// One write among many fails. The next wait says so, and the others are there.
fn errorAmongMany(disk: *Disk, round: *u32) !void {
    round.* += 1;
    const writes = 200;
    const data = source[0 .. writes * sector_size];
    fill(data, 0, round.*);
    for (0..writes) |i| {
        if (i == writes / 2) try disk.write(disk.sectors(), data[0..sector_size]);
        try disk.write(i, @alignCast(data[i * sector_size ..][0..sector_size]));
    }
    try mustFail(error.OutOfRange, disk.wait());
    try disk.wait();
    try readAll(disk, 0, target[0..data.len]);
    try expect(target[0..data.len], 0, round.*);
    serial.print("TRY one error among {d} writes: ok\n", .{writes});
}

fn nothingComes(disk: *Disk) !void {
    try mustFail(error.Timeout, nvme.waitFor(&disk.io, 20));
    serial.print("TRY waiting for what was never sent: ok\n", .{});
}

/// The disk of QEMU has been told to fail when this sector is read, see tools/qemu.sh.
pub fn unreadable(disk: *Disk, sector: u64) !void {
    for (0..2) |_| {
        try mustFail(error.Unreadable, disk.read(sector, target[0..sector_size]));
        try mustFail(error.Unreadable, disk.read(sector - 1, target[0 .. 3 * sector_size]));
        try disk.read(sector - 1, target[0..sector_size]);
        try disk.read(sector + 1, target[0..sector_size]);
    }
    serial.print("TRY an unreadable sector: ok\n", .{});
}

fn mustFail(expected: anyerror, result: anytype) !void {
    if (result) |_| return error.NoError else |failure| if (failure != expected) return failure;
}

fn fill(data: []u8, sector: u64, round: u32) void {
    const words: []u32 = @ptrCast(@alignCast(data));
    for (words, 0..) |*word, i| word.* = pattern(sector, i, round);
}

fn expect(data: []const u8, sector: u64, round: u32) !void {
    const words: []const u32 = @ptrCast(@alignCast(data));
    for (words, 0..) |word, i| if (word != pattern(sector, i, round)) {
        serial.print("sector {d} byte {d}: {x}, not {x}\n", .{
            sector + i * 4 / sector_size, i * 4 % sector_size, word, pattern(sector, i, round),
        });
        return error.WrongData;
    };
}

fn pattern(sector: u64, word: usize, round: u32) u32 {
    const place: u32 = @truncate(sector * (sector_size / 4) + word);
    return (place ^ round << 20) *% 0x9e37_79b1;
}
