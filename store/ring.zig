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
    try s.get(s.places.ring + position, into[0..first]);
    if (first < into.len) try s.get(s.places.ring, into[first..]);
}

/// The highest number that `numberIn` finds in the sectors from `offset` after the tail on, all
/// around to the tail, or `limit` if none is above it.
///
/// Where the groups or records that count end, a repair cannot see whether the next one was cut off
/// or is damaged. But what was written after a confirmation says that everything before it was
/// safe. So a number from there that is too high shows damage. If nothing came after the last
/// confirmation there is no such number, and nobody can know.
pub fn highest(s: anytype, offset: u32, limit: u64, numberIn: anytype) !u64 {
    var found = limit;
    var done = offset;
    while (done < s.places.ring_sectors) {
        const position = after(s, s.ring.tail, done);
        const most: u32 = @intCast(s.parts.work.len / sector_size);
        const stretch = s.nextStretch(s.places.ring + position, @min(s.places.ring_sectors - @max(done, position), most), found, numberIn);
        const count = stretch.count;
        done += count;
        if (!stretch.matters) continue;
        const bytes = s.parts.work[0 .. count * sector_size];
        if (try readIfThere(s, position, bytes)) {
            for (0..count) |i| found = @max(found, numberIn(s, @alignCast(bytes[i * sector_size ..][0..sector_size])));
        } else for (0..count) |i| {
            const one = bytes[0..sector_size];
            if (try readIfThere(s, position + @as(u32, @intCast(i)), one)) found = @max(found, numberIn(s, @alignCast(one)));
        }
    }
    return found;
}

/// False: the disk says that it cannot read it.
pub fn readIfThere(s: anytype, position: u32, into: []u8) !bool {
    read(s, position, into) catch |err| return if (err == error.Unreadable) false else err;
    return true;
}
