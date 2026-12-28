// SPDX-License-Identifier: GPL-2.0-or-later
//! Everything was written and confirmed, and long after that one sector has changed or cannot be
//! read. Each sector of the store, one at a time: one bit of each 8 bytes of it, and unreadable.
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

    fn count(counts: *Counts, found: cuts.Leaf) void {
        counts.all += 1;
        counts.by_verdict[@backingInt(found.verdict)] += 1;
        counts.by_reason[@backingInt(found.reason)] += 1;
    }

    fn print(counts: *const Counts, out: *std.Io.Writer) !void {
        try out.print("disks {d} |", .{counts.all});
        for (std.enums.values(Verdict), counts.by_verdict) |verdict, n| if (n > 0) try out.print(" {t} {d}", .{ verdict, n });
        try out.writeAll(" |");
        for (std.enums.values(history.Reason)[1..], counts.by_reason[1..]) |reason, n| if (n > 0) try out.print(" {t} {d}", .{ reason, n });
        try out.writeAll("\n");
    }
};

const Part = enum { @"sector 0", start, ring, table, content };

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
    var counts: std.EnumArray(Part, [2]Counts) = .initFill(@splat(.{}));
    for (lists) |list| {
        var cutter: cuts.Cutter = try .init(gpa, .{ .shape = shape, .steps = list.steps });
        defer cutter.deinit();
        const end = cutter.operations.items.len;
        var whole = try cutter.everything(end);
        defer whole.deinit();
        for (0..whole.sectors()) |sector| {
            const part = partOf(shape.places(), @intCast(sector)) orelse continue;
            const old = whole.contentOf(@intCast(sector));
            for (0..65) |word| {
                const content: u32 = if (word == 64) model.unreadable else content: {
                    var bytes = cutter.contents.items[old];
                    bytes[word * 8 + word % 8] ^= @as(u8, 1) << @intCast(word / 8);
                    try cutter.contents.append(gpa, bytes);
                    break :content @intCast(cutter.contents.items.len - 1);
                };
                const found = try cutter.damaged(&whole, end, @intCast(sector), content);
                counts.getPtr(part)[@intFromBool(word == 64)].count(found);
            }
        }
    }
    for (std.enums.values(Part)) |part| for ([_][]const u8{ "changed", "unreadable" }, counts.get(part)) |what, found| {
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
