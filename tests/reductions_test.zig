// SPDX-License-Identifier: GPL-2.0-or-later
//! What tests/cuts.zig leaves out, because it can show nothing new, against the full number.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const model = @import("disk.zig");
const testing = std.testing;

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
            // More disks than all others together.
            if (kind == .no_whole_writes and way == .journal_sum) continue;
            var plan: cuts.Plan = .{ .shape = cuts.shape(way), .steps = &few, .kind = kind };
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

test "places that are left out show nothing else" {
    for (std.enums.values(store.Way)) |way| for (0..std.enums.values(store.Flush).len + 1) |n| {
        var count: u64 = 0;
        var plan: cuts.Plan = .{ .shape = cuts.shape(way), .steps = &few };
        if (n > 0) plan.left_out = .{ .flush = std.enums.values(store.Flush)[n - 1], .what = .flush, .count = &count };
        const all = try cuts.run(testing.allocator, plan);
        if (n > 0 and count == 0) continue;
        plan.before_flush = true;
        try sameFound(plan, &all, &try cuts.run(testing.allocator, plan));

        // The second cut: only before a flush, or before each write too.
        for (cuts.nested) |more| {
            plan.cuts_in_repair = @min(more[0], 1);
            plan.then = more[1];
            plan.cut_everywhere = false;
            const some = try cuts.run(testing.allocator, plan);
            plan.cut_everywhere = true;
            try sameFound(plan, &try cuts.run(testing.allocator, plan), &some);
        }
    };
}

fn sameFound(plan: cuts.Plan, all: *const cuts.Totals, some: *const cuts.Totals) !void {
    errdefer std.debug.print("{any}\n{any}\n{any}\n", .{ plan, all.*, some.* });
    try testing.expectEqual(0, all.sampled_places);
    try testing.expectEqual(0, some.sampled_places);
    try testing.expectEqual(all.wrong() > 0, some.wrong() > 0);
    // Without a flush more is confirmed at the later place, and the same disk is wrong for another
    // reason there.
    if (plan.left_out == null) for (all.by_reason, some.by_reason) |one, other| try testing.expectEqual(one > 0, other > 0);
}
