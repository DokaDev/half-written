// SPDX-License-Identifier: GPL-2.0-or-later
const std = @import("std");
const boot = @import("boot_info");
const clock = @import("clock.zig");
const cpu = @import("cpu.zig");
const disk_test = @import("disk_test.zig");
const exceptions = @import("exceptions.zig");
const fail = @import("fail.zig");
const Log = @import("log.zig").Log;
const memory = @import("memory.zig");
const nvme = @import("nvme.zig");
const order = @import("order.zig");
const record_test = @import("record_test.zig");
const serial = @import("serial.zig");
const store = @import("store");
const task = @import("task.zig");
const times = @import("times.zig");

pub const panic = std.debug.FullPanic(struct {
    fn panic(message: []const u8, return_address: ?usize) noreturn {
        fail.stop("{s} at={x}", .{ message, return_address orelse @returnAddress() });
    }
}.panic);

const Run = enum { start, @"page-fault", driver, unreadable, record, store, check, live, times };

export fn kernel_main(info: *const boot.BootInfo) callconv(.c) noreturn {
    exceptions.install();
    serial.init();
    // The firmware may have left the cursor in the middle of a line.
    serial.print("\nKERNEL_START\n", .{});
    if (info.magic != boot.magic or info.major != boot.major or info.total_size < @sizeOf(boot.BootInfo))
        fail.stop("boot info: magic {x} major {d} size {d}", .{ info.magic, info.major, info.total_size });

    memory.init(info);
    clock.init();

    const text = order.read() orelse fail.stop("no order", .{});
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    const run = std.meta.stringToEnum(Run, words.next() orelse "") orelse fail.stop("unknown order: {s}", .{text});
    serial.print("RUN {s}\n", .{text});
    switch (run) {
        .start => {},
        // Shows that a fault is reported and that the run counts as failed.
        .@"page-fault" => @as(*volatile u8, @ptrFromInt(0xffff_f000_0000_0000)).* = 0,
        .driver => disk_test.run(startDisk()) catch |failure| fail.stop("driver: {s}", .{@errorName(failure)}),
        .unreadable => disk_test.unreadable(startDisk(), numberOf(&words, text)) catch |failure|
            fail.stop("driver: {s}", .{@errorName(failure)}),
        .record => {
            log.start();
            startDisk().log = &log;
            record_test.run(&disk) catch |failure| fail.stop("record: {s}", .{@errorName(failure)});
            log.print();
        },
        .check => checkCuts(numberOf(&words, text), numberOf(&words, text)),
        .live => live(numberOf(&words, text), numberOf(&words, text), taskOf(&words, text)),
        .store => makeStore(taskOf(&words, text)),
        .times => takeTimes(words.next()),
    }
    serial.print("DONE {s}\n", .{text});
    cpu.exit(.success);
}

const Words = std.mem.TokenIterator(u8, .scalar);

fn numberOf(words: *Words, text: []const u8) u32 {
    return task.number(words) orelse fail.stop("unknown order: {s}", .{text});
}

fn taskOf(words: *Words, text: []const u8) task.Task {
    return task.Task.parse(words) orelse fail.stop("unknown order: {s}", .{text});
}

var disk: nvme.Disk = undefined;
var log: Log = undefined;

fn startDisk() *nvme.Disk {
    disk = nvme.start() catch |failure| fail.stop("disk: {s}", .{@errorName(failure)});
    const facts = disk.facts;
    serial.print("DISK sectors={d} version={x} transfer={d} was_enabled={}\n", .{
        disk.sectors(), facts.version, facts.largest_transfer, facts.was_enabled,
    });
    serial.print("DISK write_cache={x} enabled={} atomic={d},{d} namespace={x}:{d},{d}\n", .{
        facts.write_cache,        facts.write_cache_enabled, facts.atomic,                      facts.atomic_power_fail,
        facts.namespace_features, facts.namespace_atomic,    facts.namespace_atomic_power_fail,
    });
    return &disk;
}

var room: task.Room = undefined;

fn makeStore(what: task.Task) void {
    log.start();
    startDisk().log = &log;
    var whole: Part = .{ .whole = &disk, .first = 0, .count = disk.sectors() };
    task.make(&whole, what, &room, Watcher) catch |failure| fail.stop("store: {s}", .{@errorName(failure)});
    // The second opening is a repair and may write as well.
    _ = task.report(&whole, &room, serial);
    disk.log = null;
    log.print();
}

const Watcher = struct {
    pub fn begins(change: u32) void {
        log.add(.{ .change = change });
    }

    /// Also printed at once: this is what is known of a run that is cut off.
    pub fn confirmed(change: u32) void {
        log.add(.{ .confirmed = change });
        serial.print("CONFIRMED {d}\n", .{change});
    }
};

/// To be cut off from outside. What is known of it is what it has printed.
fn live(base: u32, rounds: u32, what: task.Task) void {
    var whole: Part = .{ .whole = startDisk(), .first = 0, .count = disk.sectors() };
    serial.print("LIVE\n", .{});
    task.live(&whole, what, base, rounds, &room, struct {
        pub fn begins(change: u32) void {
            serial.print("CHANGE {d}\n", .{change});
        }

        pub fn confirmed(change: u32) void {
            serial.print("CONFIRMED {d}\n", .{change});
        }
    }, serial) catch |failure| fail.stop("store: {s}", .{@errorName(failure)});
}

/// Of one way, or without a name of the disk alone.
fn takeTimes(name: ?[]const u8) void {
    var whole: Part = .{ .whole = startDisk(), .first = 0, .count = disk.sectors() };
    serial.print("CLOCK {d} ticks in 1 ms\n", .{clock.ticks_per_ms});
    const result = if (name) |way|
        times.ofWay(&whole, std.meta.stringToEnum(store.Way, way) orelse fail.stop("unknown way: {s}", .{way}), &room)
    else
        times.base(&disk);
    result catch |failure| fail.stop("times: {s}", .{@errorName(failure)});
}

/// Many small disks behind each other on the large one, each as a cut has left it.
fn checkCuts(count: u32, sectors: u32) void {
    const whole = startDisk();
    if (@as(u64, count) * sectors > whole.sectors()) fail.stop("the disk is too small", .{});
    for (0..count) |i| {
        serial.print("CUT {d}\n", .{i});
        var part: Part = .{ .whole = whole, .first = i * sectors, .count = sectors };
        log.start();
        disk.log = &log;
        task.check(&part, &room, serial);
        disk.log = null;
        log.print();
    }
}

const Part = struct {
    whole: *nvme.Disk,
    first: u64,
    count: u64,

    pub fn sectors(self: *const Part) u64 {
        return self.count;
    }

    pub fn read(self: *Part, sector: u64, into: []align(4) u8) !void {
        try self.whole.read(try self.place(sector, into.len), into);
    }

    pub fn write(self: *Part, sector: u64, from: []align(4) const u8) !void {
        try self.whole.write(try self.place(sector, from.len), from);
    }

    pub fn wait(self: *Part) !void {
        try self.whole.wait();
    }

    pub fn flush(self: *Part) !void {
        try self.whole.flush();
    }

    fn place(self: *const Part, sector: u64, bytes: usize) !u64 {
        if (sector > self.count or bytes / nvme.sector_size > self.count - sector) return error.OutOfRange;
        return self.first + sector;
    }
};
