// SPDX-License-Identifier: GPL-2.0-or-later
//! The cuts that are quick enough for every run of the tests.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const history = @import("history.zig");
const damages = @import("damages.zig");
const model = @import("disk.zig");
const sequences = @import("sequences.zig");
const testing = std.testing;

fn of(totals: *const cuts.Totals, reason: history.Reason) f64 {
    return totals.by_reason[@backingInt(reason)];
}

/// What is wrong when old entries lead to content that is partly new, and never that of another
/// file.
fn writtenOver(totals: *const cuts.Totals) f64 {
    return of(totals, .versions_mixed) + of(totals, .never_written) + of(totals, .apart);
}

test "what each way promises" {
    for (std.enums.values(store.Way)) |way| {
        for ([_]model.Kind{ .in_order, .usual }) |kind| {
            // What is right on every usual disk is right on these, they are some of them.
            if (kind == .in_order and way != .in_place and way != .in_place_sum) continue;
            for (changes.lists(512)) |list| for (0..if (list.goes_round) cuts.sizes(way) else 1) |by| {
                const totals = try cuts.run(testing.allocator, .{ .shape = cuts.smaller(way, @intCast(by)), .steps = list.steps, .kind = kind });
                errdefer std.debug.print("{t} {t} {s}\n{any}\n", .{ way, kind, list.name, totals });
                try testing.expectEqual(0, totals.sampled_places);
                try testing.expect(totals.of(.right) > 0);
                const apart = of(&totals, .apart);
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
                    .journal_entries_over => {
                        try testing.expect(of(&totals, .versions_mixed) > 0);
                        try testing.expectEqual(writtenOver(&totals), totals.wrong());
                    },
                    else => {
                        try testing.expectEqual(0, totals.wrong());
                        try testing.expectEqual(0, totals.different_moments);
                    },
                }
            };
        }
    }
}

test "cuts in the repair and in the change after it" {
    for (std.enums.values(store.Way)) |way| for (cuts.nested) |plan| {
        if (way == .in_place or way == .in_place_sum) continue;
        for (changes.lists(512)) |list| if (list.goes_round) {
            const totals = try cuts.run(testing.allocator, .{
                .shape = cuts.shape(way),
                .steps = list.steps,
                .cuts_in_repair = plan[0],
                .then = plan[1],
                .before_flush = true,
            });
            errdefer std.debug.print("{t} {s} {any}\n{any}\n", .{ way, list.name, plan, totals });
            try testing.expectEqual(0, totals.sampled_places);
            const apart = of(&totals, .apart);
            try testing.expectEqual(switch (way) {
                .new_place, .new_place_sum => apart,
                .journal_entries_over => writtenOver(&totals),
                else => 0,
            }, totals.wrong());
        };
    };
}

test "all sequences of two changes" {
    for (std.enums.values(store.Way)) |way| {
        const result = try sequences.run(testing.allocator, .{ .shape = sequences.shape(way), .steps = &.{}, .before_flush = true }, 2);
        const totals = &result.totals;
        errdefer std.debug.print("{t}\n{any}\n", .{ way, totals.* });
        try testing.expectEqual(0, totals.sampled_places);
        const apart = of(totals, .apart);
        switch (way) {
            .in_place => try testing.expect(totals.of(.not_noticed) > apart),
            .in_place_sum => try testing.expectEqual(totals.wrong(), totals.of(.noticed) + apart),
            .new_place, .new_place_sum => {
                try testing.expect(apart > 0);
                try testing.expectEqual(apart, totals.wrong());
            },
            .journal_entries_over => {
                try testing.expect(of(totals, .versions_mixed) > 0);
                try testing.expectEqual(writtenOver(totals), totals.wrong());
            },
            else => try testing.expectEqual(0, totals.wrong()),
        }
    }
}

test "content over the old one: right as long as nothing that counts is written over" {
    const steps = [_]changes.Step{
        .{ .change = &.{.{ .file = 0, .what = .replace, .length = 700 }} },
        .confirm,
        .{ .change = &.{.{ .file = 0, .what = .write, .at = 700, .length = 900 }} },
        .{ .change = &.{.{ .file = 5, .what = .replace, .length = 1024 }} },
        .confirm,
        .{ .change = &.{.{ .file = 0, .what = .remove }} },
        // Not into the blocks of the one that was removed: that is not confirmed yet.
        .{ .change = &.{.{ .file = 1, .what = .replace, .length = 1500 }} },
        .confirm,
        .{ .change = &.{.{ .file = 2, .what = .replace, .length = 600 }} },
        .confirm,
        .{ .change = &.{.{ .file = 5, .what = .write, .at = 500, .length = 40 }} },
        .confirm,
    };
    var plan: cuts.Plan = .{ .shape = cuts.shape(.journal_entries_over), .steps = steps[0 .. steps.len - 2] };
    const right = try cuts.run(testing.allocator, plan);
    try testing.expectEqual(0, right.wrong());
    try testing.expect(right.disks > 100);
    plan.steps = &steps;
    try testing.expect((try cuts.run(testing.allocator, plan)).wrong() > 0);
}

test "the checks can fail" {
    const steps = changes.lists(512)[0].steps;
    var count: u64 = 0;
    // Confirmed, but not flushed.
    const older = try cuts.run(testing.allocator, .{
        .shape = cuts.shape(.new_place),
        .steps = steps,
        .left_out = .{ .flush = .last, .what = .flush, .count = &count },
    });
    try testing.expect(older.of(.older_than_confirmed) > 0);

    // Only a repair that was cut can be compared with one that was not.
    const repair = try cuts.run(testing.allocator, .{
        .shape = cuts.shape(.journal_entries_sum),
        .steps = steps,
        .left_out = .{ .flush = .home, .what = .flush, .count = &count },
        .cuts_in_repair = 1,
        .before_flush = true,
    });
    try testing.expect(of(&repair, .repair_differs) > 0);

    // Nothing is wrong before the shorter change, and after it only what that has written.
    const confirmed = [_]changes.Step{ .{ .change = &.{.{ .file = 0, .what = .replace, .length = 700 }} }, .confirm };
    var plan: cuts.Plan = .{ .shape = cuts.shape(.in_place), .steps = &confirmed, .already = confirmed.len };
    try testing.expectEqual(0, (try cuts.run(testing.allocator, plan)).wrong());
    plan.then = .shorter;
    try testing.expect((try cuts.run(testing.allocator, plan)).wrong() > 0);
}

test "one of two roots cannot be read" {
    for ([_]store.Way{ .copy_on_write, .copy_on_write_sum, .both_roots, .both_roots_sum }) |way| {
        const found = try damages.startLost(testing.allocator, cuts.shape(way), changes.lists(512));
        errdefer std.debug.print("{t}\n{any}\n", .{ way, found });
        const wrong = found.by_verdict[@backingInt(history.Verdict.not_noticed)];
        const noticed = found.by_verdict[@backingInt(history.Verdict.noticed)];
        switch (way) {
            .copy_on_write => try testing.expect(wrong > 0),
            .copy_on_write_sum => {
                try testing.expect(noticed > 0);
                try testing.expectEqual(0, wrong);
            },
            else => try testing.expectEqual(0, wrong + noticed),
        }
    }
}
