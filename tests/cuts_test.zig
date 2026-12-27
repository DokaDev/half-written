// SPDX-License-Identifier: GPL-2.0-or-later
//! The cuts that are quick enough for every run of the tests.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const history = @import("history.zig");
const model = @import("disk.zig");
const testing = std.testing;

/// So small that the journal and the log begin again at their first sector in the list "rounds".
pub fn shape(way: store.Way) store.Shape {
    return .{ .way = way, .block_sectors = 1, .files = 8, .blocks = if (way == .append) 80 else 40, .journal = 48, .id = 1 };
}

/// So few sectors for each confirmation that every single disk can be tried.
const few = [_]changes.Step{
    .{ .change = &.{.{ .file = 0, .what = .replace, .length = 1000 }} },
    .confirm,
    .{ .change = &.{.{ .file = 0, .what = .write, .at = 500, .length = 50 }} },
    .confirm,
    .{ .change = &.{.{ .file = 4, .what = .replace, .length = 512 }} },
    .{ .change = &.{.{ .file = 0, .what = .remove }} },
    .confirm,
    .{ .change = &.{ .{ .file = 0, .what = .replace, .length = 300 }, .{ .file = 5, .what = .replace, .length = 100 } } },
    .confirm,
};

test "asking only for what is read finds the same as trying every disk" {
    for (std.enums.values(store.Way)) |way| {
        for ([_]model.Kind{ .in_order, .usual, .no_whole_writes, .no_whole_sectors }) |kind| {
            // Up to 80000 disks at one place: these two are enough to see that it is counted right.
            if (kind == .no_whole_sectors and way != .in_place and way != .new_place_sum) continue;
            var plan: cuts.Plan = .{ .shape = shape(way), .steps = &few, .kind = kind };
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

test "what each way promises" {
    for (std.enums.values(store.Way)) |way| {
        for ([_]model.Kind{ .in_order, .usual }) |kind| for (changes.lists(512)) |list| {
            const totals = try cuts.run(testing.allocator, .{ .shape = shape(way), .steps = list.steps, .kind = kind });
            errdefer std.debug.print("{t} {t} {s}\n{any}\n", .{ way, kind, list.name, totals });
            try testing.expectEqual(0, totals.sampled_places);
            try testing.expect(totals.of(.right) > 0);
            const apart = totals.by_reason[@backingInt(history.Reason.apart)];
            switch (way) {
                // The checks can fail.
                .in_place => try testing.expect(totals.of(.not_noticed) > apart),
                .in_place_sum => {
                    try testing.expect(totals.of(.noticed) > 0);
                    try testing.expectEqual(totals.wrong(), totals.of(.noticed) + apart);
                },
                // Two files whose entries are in different sectors.
                .new_place, .new_place_sum => {
                    try testing.expect(apart > 0);
                    try testing.expectEqual(apart, totals.wrong());
                },
                else => {
                    try testing.expectEqual(0, totals.wrong());
                    try testing.expectEqual(0, totals.different_moments);
                },
            }
        };
    }
}
