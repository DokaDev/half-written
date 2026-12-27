// SPDX-License-Identifier: GPL-2.0-or-later
//! The sectors of the journal or of the log, where the first one comes after the last one.
const sector_size = @import("layout.zig").sector_size;

pub const Ring = struct {
    /// First sector in use, first free one, and how many are in use: with both at the same place
    /// it is empty or full.
    tail: u32 = 0,
    head: u32 = 0,
    used: u32 = 0,
};

pub fn after(s: anytype, position: u32, sectors: u32) u32 {
    return @intCast((@as(u64, position) + sectors) % s.places.ring_sectors);
}

/// Sectors from `from` on to `to`.
pub fn distance(s: anytype, from: u32, to: u32) u32 {
    return if (to >= from) to - from else s.places.ring_sectors - from + to;
}

pub fn give(s: anytype, position: u32, bytes: []const u8) !void {
    const first = @min(bytes.len, @as(usize, s.places.ring_sectors - position) * sector_size);
    try s.give(s.places.ring + position, bytes[0..first]);
    if (first < bytes.len) try s.give(s.places.ring, bytes[first..]);
}

pub fn read(s: anytype, position: u32, into: []u8) !void {
    const first = @min(into.len, @as(usize, s.places.ring_sectors - position) * sector_size);
    try s.disk.read(s.places.ring + position, into[0..first]);
    if (first < into.len) try s.disk.read(s.places.ring, into[first..]);
}

/// False: the disk says that it cannot read it.
pub fn readIfThere(s: anytype, position: u32, into: []u8) !bool {
    read(s, position, into) catch |err| return if (err == error.Unreadable) false else err;
    return true;
}
