// SPDX-License-Identifier: GPL-2.0-or-later
//! Limits in time, and times. The time stamp counter is compared once with the old timer, whose frequency is known.
const cpu = @import("cpu.zig");
const fail = @import("fail.zig");

const timer_hz = 1_193_182;
const timer_channel_2 = 0x42;
const timer_mode = 0x43;
const gate_port = 0x61;

const sample_ms = 10;

pub var ticks_per_ms: u64 = 0;

pub fn init() void {
    const count: u16 = timer_hz * sample_ms / 1000;
    cpu.out8(gate_port, (cpu.in8(gate_port) & 0xfd) | 1); // counts, speaker off
    cpu.out8(timer_mode, 0b10_11_000_0); // channel 2, both bytes, one shot
    cpu.out8(timer_channel_2, @truncate(count));
    cpu.out8(timer_channel_2, count >> 8);
    const begin = now();
    var reads: u32 = 0;
    while (cpu.in8(gate_port) & 0x20 == 0) {
        reads += 1;
        // A port read takes more than 10 ns anywhere, 10 ms are over long before this.
        if (reads == 100_000_000) fail.stop("the timer does not run", .{});
    }
    ticks_per_ms = (now() - begin) / sample_ms;
    if (ticks_per_ms == 0) fail.stop("the time stamp counter does not run", .{});
}

pub const Deadline = struct {
    end: u64,

    pub fn after(ms: u64) Deadline {
        return .{ .end = now() + ms * ticks_per_ms };
    }

    pub fn passed(self: Deadline) bool {
        return now() > self.end;
    }
};

pub fn nanoseconds(ticks: u64) u64 {
    return ticks * 1_000_000 / ticks_per_ms;
}

/// The CPU may read the counter a few instructions early or late, which is nothing against the time of a
/// command to the disk.
pub fn now() u64 {
    var low: u32 = undefined;
    var high: u32 = undefined;
    asm volatile ("rdtsc"
        : [low] "={eax}" (low),
          [high] "={edx}" (high),
    );
    return @as(u64, high) << 32 | low;
}
