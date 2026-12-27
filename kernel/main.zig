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
const task = @import("task.zig");

pub const panic = std.debug.FullPanic(struct {
    fn panic(message: []const u8, return_address: ?usize) noreturn {
        fail.stop("{s} at={x}", .{ message, return_address orelse @returnAddress() });
    }
}.panic);

const Run = enum { start, @"page-fault", driver, record, store };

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
        .record => {
            log.start();
            startDisk().log = &log;
            record_test.run(&disk) catch |failure| fail.stop("record: {s}", .{@errorName(failure)});
            log.print();
        },
        .store => makeStore(task.Task.parse(&words) orelse fail.stop("unknown order: {s}", .{text})),
    }
    serial.print("DONE {s}\n", .{text});
    cpu.exit(.success);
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
    task.make(&disk, what, &room, Watcher) catch |failure| fail.stop("store: {s}", .{@errorName(failure)});
    disk.log = null;
    task.report(&disk, &room, serial) catch |failure| fail.stop("report: {s}", .{@errorName(failure)});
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
