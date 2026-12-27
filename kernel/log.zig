// SPDX-License-Identifier: GPL-2.0-or-later
//! What the driver has sent, and when it has collected the end of it. QEMU records only in which order
//! writes and flushes have ended, so whether a flush was sent too early is seen here and not there.
//! Kept in memory and printed at the end: a line for each command would give the ones before it time to
//! end.
const std = @import("std");
const serial = @import("serial.zig");

pub const Event = union(enum) {
    write: struct { number: u32, sector: u64, sectors: u32, crc: u32, through: bool },
    flush: u32,
    end: u32,
    /// A wait has returned.
    wait,
    /// Of the list of changes: this one begins, all up to this one are confirmed.
    change: u32,
    confirmed: u32,
};

pub const Log = struct {
    events: [16 * 1024]Event,
    count: usize,
    /// Of the next command.
    number: u32,

    pub fn start(self: *Log) void {
        self.count = 0;
        self.number = 0;
    }

    /// Returns the number of the command.
    pub fn write(self: *Log, sector: u64, data: []const u8, through: bool) u32 {
        self.add(.{ .write = .{
            .number = self.number,
            .sector = sector,
            .sectors = @intCast(data.len / 512),
            .crc = std.hash.Crc32.hash(data),
            .through = through,
        } });
        defer self.number += 1;
        return self.number;
    }

    pub fn flush(self: *Log) u32 {
        self.add(.{ .flush = self.number });
        defer self.number += 1;
        return self.number;
    }

    pub fn add(self: *Log, event: Event) void {
        self.events[self.count] = event;
        self.count += 1;
    }

    pub fn print(self: *const Log) void {
        for (self.events[0..self.count]) |event| switch (event) {
            .write => |w| serial.print("LOG {d} write {d} {d} {x:0>8}{s}\n", .{
                w.number, w.sector, w.sectors, w.crc, if (w.through) " through" else "",
            }),
            .flush => |number| serial.print("LOG {d} flush\n", .{number}),
            .end => |number| serial.print("LOG {d} end\n", .{number}),
            .wait => serial.print("LOG wait\n", .{}),
            .change => |number| serial.print("LOG change {d}\n", .{number}),
            .confirmed => |number| serial.print("LOG confirmed {d}\n", .{number}),
        };
    }
};
