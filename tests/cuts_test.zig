// SPDX-License-Identifier: GPL-2.0-or-later
//! The cuts that are quick enough for every run of the tests.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const model = @import("disk.zig");
const testing = std.testing;

const small: store.Shape = .{ .way = .in_place, .block_sectors = 1, .files = 8, .blocks = 24, .journal = 32, .id = 1 };

/// So few sectors for each confirmation that every single disk can be tried.
const few = [_]changes.Step{
    .{ .change = &.{.{ .file = 0, .what = .replace, .length = 1000 }} },
    .confirm,
    .{ .change = &.{.{ .file = 0, .what = .write, .at = 500, .length = 50 }} },
    .{ .change = &.{.{ .file = 4, .what = .replace, .length = 512 }} },
    .confirm,
    .{ .change = &.{.{ .file = 4, .what = .remove }} },
    .{ .change = &.{.{ .file = 1, .what = .replace, .length = 3 }} },
    .confirm,
    .{ .change = &.{ .{ .file = 0, .what = .replace, .length = 300 }, .{ .file = 5, .what = .replace, .length = 600 } } },
    .confirm,
};

test "asking only for what is read finds the same as trying every disk" {
    for ([_]store.Way{ .in_place, .in_place_sum }) |way| {
        for ([_]model.Kind{ .in_order, .usual, .no_whole_writes, .no_whole_sectors }) |kind| {
            var plan: cuts.Plan = .{ .shape = small, .steps = &few, .kind = kind };
            plan.shape.way = way;
            const asked = try cuts.run(testing.allocator, plan);
            plan.ask_all = true;
            const all = try cuts.run(testing.allocator, plan);
            errdefer std.debug.print("{t} {t}\n{any}\n{any}\n", .{ way, kind, asked, all });
            try testing.expectEqual(0, all.sampled_places);
            try testing.expectEqual(all.disks, @as(f64, @floatFromInt(all.runs)));
            try testing.expectEqual(all.disks, asked.disks);
            try testing.expectEqual(all.by_verdict, asked.by_verdict);
            try testing.expectEqual(all.by_reason, asked.by_reason);
            try testing.expectEqual(all.different_moments, asked.different_moments);
            try testing.expect(asked.runs <= all.runs);
        }
    }
}
