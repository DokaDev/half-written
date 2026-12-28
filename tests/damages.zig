// SPDX-License-Identifier: GPL-2.0-or-later
//! Everything was written and confirmed, and long after that one sector has changed or cannot be
//! read. Each sector of the store, one at a time: one bit of each 8 bytes of it, and unreadable.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const Choices = @import("choices.zig").Choices;
const model = @import("disk.zig");
const history = @import("history.zig");
const cuts = @import("cuts.zig");
const Disk = model.Disk;
const Verdict = history.Verdict;

const Counts = struct {
    all: u64 = 0,
    by_verdict: [cuts.verdicts]u64 = @splat(0),
    by_reason: [cuts.reasons]u64 = @splat(0),
};

const Part = enum { @"sector 0", start, ring, table, content };

fn partOf(places: anytype, sector: u32) Part {
    if (sector == 0) return .@"sector 0";
    if (places.ring_sectors > 0 and sector >= places.ring and sector < places.ring + places.ring_sectors) return .ring;
    if (places.start > 0 and sector >= places.start and sector < @max(places.start + 1, places.table)) return .start;
    return if (sector >= places.content) .content else .table;
}

pub fn run(gpa: std.mem.Allocator, out: *std.Io.Writer, shape: store.Shape, lists: []const changes.List) !void {
    var counts: std.EnumArray(Part, [2]Counts) = .initFill(@splat(.{}));
    for (lists) |list| {
        var cutter: cuts.Cutter = try .init(gpa, .{ .shape = shape, .steps = list.steps });
        defer cutter.deinit();
        const count: u32 = @intCast(cutter.before.sectors());
        var whole: Disk = try .init(gpa, .usual, count, cutter.contents);
        defer whole.deinit();
        try whole.copy(&cutter.before);
        for (cutter.operations.items) |operation| try whole.repeat(operation);
        whole.cut();
        var start: Disk = try .init(gpa, .usual, count, cutter.contents);
        defer start.deinit();
        try start.copy(&whole);
        if (start.possible() != 1) return error.NotAllConfirmed;
        for (0..count) |sector| {
            const old = start.contentOf(@intCast(sector));
            for (0..65) |word| {
                const content: u32 = if (word == 64) model.unreadable else content: {
                    var bytes = cutter.contents.items[old];
                    bytes[word * 8 + word % 8] ^= @as(u8, 1) << @intCast(word / 8);
                    try cutter.contents.append(gpa, bytes);
                    break :content @intCast(cutter.contents.items.len - 1);
                };
                const found = try cutter.damaged(&start, @intCast(sector), content);
                const count_ = &counts.getPtr(partOf(shape.places(), @intCast(sector)))[@intFromBool(word == 64)];
                count_.all += 1;
                count_.by_verdict[@backingInt(found.verdict)] += 1;
                count_.by_reason[@backingInt(found.reason)] += 1;
            }
        }
    }
    for (std.enums.values(Part)) |part| for ([_][]const u8{ "changed", "unreadable" }, counts.get(part)) |what, found| {
        if (found.all == 0) continue;
        try out.print("{t} {t} {s}: disks {d} |", .{ shape.way, part, what, found.all });
        for (std.enums.values(Verdict), found.by_verdict) |verdict, n| if (n > 0) try out.print(" {t} {d}", .{ verdict, n });
        try out.writeAll(" |");
        for (std.enums.values(history.Reason)[1..], found.by_reason[1..]) |reason, n| if (n > 0) try out.print(" {t} {d}", .{ reason, n });
        try out.writeAll("\n");
    };
    try out.flush();
}
