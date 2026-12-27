// SPDX-License-Identifier: GPL-2.0-or-later
const cpu = @import("cpu.zig");
const serial = @import("serial.zig");

var stopping = false;

/// The end for everything that makes going on pointless.
pub fn stop(comptime format: []const u8, args: anytype) noreturn {
    // A second failure while reporting the first one.
    if (stopping) cpu.exit(.failure);
    stopping = true;
    // The line before may be unfinished.
    serial.print("\nPANIC " ++ format ++ "\n", args);
    cpu.exit(.failure);
}
