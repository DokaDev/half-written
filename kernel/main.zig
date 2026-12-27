// SPDX-License-Identifier: GPL-2.0-or-later
const std = @import("std");
const boot = @import("boot_info");
const cpu = @import("cpu.zig");
const exceptions = @import("exceptions.zig");
const fail = @import("fail.zig");
const order = @import("order.zig");
const serial = @import("serial.zig");

pub const panic = std.debug.FullPanic(struct {
    fn panic(message: []const u8, return_address: ?usize) noreturn {
        fail.stop("{s} at={x}", .{ message, return_address orelse @returnAddress() });
    }
}.panic);

const Run = enum { start, @"page-fault" };

export fn kernel_main(info: *const boot.BootInfo) callconv(.c) noreturn {
    exceptions.install();
    serial.init();
    // The firmware may have left the cursor in the middle of a line.
    serial.print("\nKERNEL_START\n", .{});
    if (info.magic != boot.magic or info.major != boot.major or info.total_size < @sizeOf(boot.BootInfo))
        fail.stop("boot info: magic {x} major {d} size {d}", .{ info.magic, info.major, info.total_size });

    const text = order.read() orelse fail.stop("no order", .{});
    const run = std.meta.stringToEnum(Run, text) orelse fail.stop("unknown order: {s}", .{text});
    serial.print("RUN {s}\n", .{text});
    switch (run) {
        .start => {},
        // Shows that a fault is reported and that the run counts as failed.
        .@"page-fault" => @as(*volatile u8, @ptrFromInt(0xffff_f000_0000_0000)).* = 0,
    }
    serial.print("DONE {s}\n", .{text});
    cpu.exit(.success);
}
