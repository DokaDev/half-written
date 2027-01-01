// SPDX-License-Identifier: GPL-2.0-or-later
//! What this start of the kernel is to do. QEMU hands it over as a file of its firmware
//! configuration device, so the kernel is not built again and the disk holds nothing but the
//! store. A machine without that device gives no order, and without one no disk is touched.
const std = @import("std");
const cpu = @import("cpu.zig");

const select_port = 0x510;
const data_port = 0x511;
const key_signature = 0x0000;
const key_directory = 0x0019;
const file_name = "opt/crash-safe-writes/order";

var storage: [128]u8 = undefined;

pub fn read() ?[]const u8 {
    select(key_signature);
    var signature: [4]u8 = undefined;
    for (&signature) |*byte| byte.* = cpu.in8(data_port);
    if (!std.mem.eql(u8, &signature, "QEMU")) return null;

    select(key_directory);
    const files = readBig(u32);
    var found: ?struct { size: u32, key: u16 } = null;
    for (0..files) |_| {
        const size = readBig(u32);
        const key = readBig(u16);
        _ = readBig(u16);
        var name: [56]u8 = undefined;
        for (&name) |*byte| byte.* = cpu.in8(data_port);
        if (std.mem.eql(u8, std.mem.sliceTo(&name, 0), file_name)) found = .{ .size = size, .key = key };
    }
    const file = found orelse return null;
    if (file.size > storage.len) return null;
    select(file.key);
    for (storage[0..file.size]) |*byte| byte.* = cpu.in8(data_port);
    return storage[0..file.size];
}

fn select(key: u16) void {
    cpu.out16(select_port, key);
}

fn readBig(comptime T: type) T {
    var value: T = 0;
    for (0..@sizeOf(T)) |_| value = value << 8 | cpu.in8(data_port);
    return value;
}
