// SPDX-License-Identifier: GPL-2.0-or-later
//! Everything was written and confirmed, and long after that one sector has changed or cannot be
//! read. Each sector of the store, one at a time: one bit of each 8 bytes of it, all bits, the
//! content of a sector beside it, and unreadable.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const model = @import("disk.zig");
const history = @import("history.zig");
const cuts = @import("cuts.zig");
const Disk = model.Disk;
const Verdict = history.Verdict;

pub const Counts = struct {
    all: u64 = 0,
    by_verdict: [cuts.verdicts]u64 = @splat(0),
    by_reason: [cuts.reasons]u64 = @splat(0),
    /// The store has said that something is missing, although all files are right.
    needless: u64 = 0,

    fn count(counts: *Counts, found: cuts.Leaf) void {
        counts.all += 1;
        counts.by_verdict[@backingInt(found.verdict)] += 1;
        counts.by_reason[@backingInt(found.reason)] += 1;
        counts.needless += @intFromBool(found.lost and found.verdict == .right);
    }

    fn print(counts: *const Counts, out: *std.Io.Writer) !void {
        try out.print("disks {d} |", .{counts.all});
        for (std.enums.values(Verdict), counts.by_verdict) |verdict, n| if (n > 0) try out.print(" {t} {d}", .{ verdict, n });
        try out.writeAll(" |");
        for (std.enums.values(history.Reason)[1..], counts.by_reason[1..]) |reason, n| if (n > 0) try out.print(" {t} {d}", .{ reason, n });
        if (counts.needless > 0) try out.print(" | right, but the store says that something is missing {d}", .{counts.needless});
        try out.writeAll("\n");
    }
};

const Part = enum { @"sector 0", start, ring, table, content };

const whats = [_][]const u8{ "changed", "unreadable", "misplaced" };

/// Null: nothing is ever written there.
fn partOf(places: anytype, sector: u32) ?Part {
    if (sector == 0) return .@"sector 0";
    if (places.ring_sectors > 0 and sector >= places.ring and sector < places.ring + places.ring_sectors) return .ring;
    if (sector >= places.content) return .content;
    if (places.table > 0 and sector >= places.table) return .table;
    // The start sector, or two roots.
    return if (sector % @max(places.start, 1) == 0) .start else null;
}

pub fn run(gpa: std.mem.Allocator, out: *std.Io.Writer, shape: store.Shape, lists: []const changes.List) !void {
    var counts: std.EnumArray(Part, [whats.len]Counts) = .initFill(@splat(.{}));
    for (lists) |list| {
        var cutter: cuts.Cutter = try .init(gpa, .{ .shape = shape, .steps = list.steps });
        defer cutter.deinit();
        const end = cutter.operations.items.len;
        var whole = try cutter.everything(end);
        defer whole.deinit();
        for (0..whole.sectors()) |sector| {
            const part = partOf(shape.places(), @intCast(sector)) orelse continue;
            const old = whole.contentOf(@intCast(sector));
            // One bit in each word, then all bits.
            for (0..65) |word| {
                var bytes = cutter.contents.items[old];
                if (word < 64) {
                    bytes[word * 8 + word % 8] ^= @as(u8, 1) << @intCast(word / 8);
                } else for (&bytes) |*byte| {
                    byte.* = ~byte.*;
                }
                try cutter.contents.append(gpa, bytes);
                counts.getPtr(part)[0].count(try cutter.damaged(&whole, end, @intCast(sector), @intCast(cutter.contents.items.len - 1)));
            }
            counts.getPtr(part)[1].count(try cutter.damaged(&whole, end, @intCast(sector), model.unreadable));
            // What belongs into the sector beside it, on both sides.
            for ([_]usize{ sector -% 1, sector + 1 }) |other| {
                if (other >= whole.sectors() or partOf(shape.places(), @intCast(other)) != part) continue;
                counts.getPtr(part)[2].count(try cutter.damaged(&whole, end, @intCast(sector), whole.contentOf(@intCast(other))));
            }
        }
    }
    for (std.enums.values(Part)) |part| for (whats, counts.get(part)) |what, found| {
        if (found.all == 0) continue;
        try out.print("{t} {t} {s}: ", .{ shape.way, part, what });
        try found.print(out);
    };
    if (shape.places().start > 0) {
        try out.print("{t} start unreadable at every place: ", .{shape.way});
        try (try startLost(gpa, shape, lists)).print(out);
    }
    try out.flush();
}

/// The start sector or one of the two roots cannot be read, in the middle of the changes too.
pub fn startLost(gpa: std.mem.Allocator, shape: store.Shape, lists: []const changes.List) !Counts {
    var counts: Counts = .{};
    for (lists) |list| {
        var cutter: cuts.Cutter = try .init(gpa, .{ .shape = shape, .steps = list.steps });
        defer cutter.deinit();
        for (0..cutter.operations.items.len + 1) |n| {
            var whole = try cutter.everything(n);
            defer whole.deinit();
            for (0..whole.sectors()) |sector| {
                if (partOf(shape.places(), @intCast(sector)) != .start) continue;
                counts.count(try cutter.damaged(&whole, n, @intCast(sector), model.unreadable));
            }
        }
    }
    return counts;
}
