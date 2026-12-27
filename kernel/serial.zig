// SPDX-License-Identifier: GPL-2.0-or-later
//! COM1, 115200 8N1, polled, output only.
const std = @import("std");
const cpu = @import("cpu.zig");

const base = 0x3f8;
const data = base + 0; // divisor low byte while DLAB is set
const interrupt_enable = base + 1; // divisor high byte while DLAB is set
const fifo_control = base + 2;
const line_control = base + 3;
const modem_control = base + 4;
const line_status = base + 5;

const can_send: u8 = 1 << 5;

/// A full 16-byte FIFO takes 1.4 ms to drain and a port read about 1 us, so a working port
/// never comes near this. A port that does is treated as gone.
const patience = 200_000;

var present = false;

pub fn init() void {
    cpu.out8(interrupt_enable, 0);
    cpu.out8(line_control, 0x80); // DLAB
    cpu.out8(data, 1); // 115200 baud
    cpu.out8(interrupt_enable, 0);
    cpu.out8(line_control, 0x03); // 8N1
    cpu.out8(fifo_control, 0x07); // on, and empty
    cpu.out8(modem_control, 0x03); // DTR and RTS
    present = true;
}

/// At most one line of 256 characters; the rest is cut.
pub fn print(comptime format: []const u8, args: anytype) void {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    writer.print(format, args) catch {
        buffer[buffer.len - 1] = '\n';
    };
    for (writer.buffered()) |byte| {
        if (byte == '\n') send('\r');
        send(byte);
    }
}

fn send(byte: u8) void {
    if (!present) return;
    for (0..patience) |_| {
        if (cpu.in8(line_status) & can_send != 0) return cpu.out8(data, byte);
        cpu.pause();
    }
    present = false;
}
