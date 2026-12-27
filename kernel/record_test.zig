// SPDX-License-Identifier: GPL-2.0-or-later
//! Writes and flushes for a comparison of what the driver has sent with what QEMU has recorded.
const std = @import("std");
const memory = @import("memory.zig");
const nvme = @import("nvme.zig");
const serial = @import("serial.zig");

const Disk = nvme.Disk;
const sector_size = nvme.sector_size;

/// The disk in areas, so that writes that are under way together do not touch the same sector.
const area_sectors = 128;
const areas = 60;
var data: [areas][area_sectors * sector_size]u8 align(memory.page_size) = undefined;

pub fn run(disk: *Disk) !void {
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    try part(disk, "one after another, a flush at the end");
    for (0..20) |i| {
        try give(disk, random, i, 1 + i % 9, .plain);
        try disk.wait();
    }
    try disk.flush();

    try part(disk, "together, wait, flush");
    for (0..areas) |i| try give(disk, random, i, 1 + i % 9, .plain);
    try disk.wait();
    try disk.flush();

    try part(disk, "two flushes with nothing before them");
    try disk.flush();
    try disk.flush();

    try part(disk, "through the cache, then a plain one, no flush in between");
    try give(disk, random, 0, 3, .through);
    try disk.wait();
    try give(disk, random, 1, 3, .plain);
    try disk.wait();
    try disk.flush();

    try part(disk, "flush while writes are under way");
    for (0..20) |_| {
        for (0..areas) |i| try give(disk, random, i, if (i % 2 == 0) 1 else area_sectors, .plain);
        try disk.flush();
        try disk.wait();
    }
    try disk.flush();

    try part(disk, "one sector many times, together");
    for (0..20) |_| {
        for (0..areas) |i| {
            random.bytes(data[i][0..sector_size]);
            try disk.write(7, data[i][0..sector_size]);
        }
        try disk.wait();
        try disk.flush();
    }

    try part(disk, "at random");
    var busy: [areas]bool = @splat(false);
    for (0..1500) |_| {
        const area = random.uintLessThan(usize, areas);
        // Its memory must not change before the wait, and its sectors have no order without one.
        const again = busy[area];
        if (again or random.uintLessThan(u32, 8) == 0) {
            try disk.wait();
            busy = @splat(false);
            if (random.boolean()) try disk.flush();
        }
        try give(disk, random, area, random.intRangeAtMost(usize, 1, 16), .plain);
        busy[area] = true;
    }
    try disk.wait();
}

fn part(disk: *Disk, name: []const u8) !void {
    serial.print("PART from {d}: {s}\n", .{ disk.log.?.number, name });
}

fn give(disk: *Disk, random: std.Random, area: usize, sectors: usize, how: enum { plain, through }) !void {
    const place = data[area][0 .. sectors * sector_size];
    random.bytes(place);
    const sector = area * area_sectors;
    switch (how) {
        .plain => try disk.write(sector, place),
        .through => try disk.writeThrough(sector, place),
    }
}
