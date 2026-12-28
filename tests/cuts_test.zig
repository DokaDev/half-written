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
            const apart = totals.by_reason[@backingInt(history.Reason.apart)];
            try testing.expectEqual(if (way == .new_place or way == .new_place_sum) apart else 0, totals.wrong());
        };
    };
}

test "all sequences of two changes" {
    for (std.enums.values(store.Way)) |way| {
        const result = try sequences.run(testing.allocator, .{ .shape = sequences.shape(way), .steps = &.{}, .before_flush = true }, 2);
        const totals = &result.totals;
        errdefer std.debug.print("{t}\n{any}\n", .{ way, totals.* });
        try testing.expectEqual(0, totals.sampled_places);
        const apart = totals.by_reason[@backingInt(history.Reason.apart)];
        switch (way) {
            .in_place => try testing.expect(totals.of(.not_noticed) > apart),
            .in_place_sum => try testing.expectEqual(totals.wrong(), totals.of(.noticed) + apart),
            .new_place, .new_place_sum => {
                try testing.expect(apart > 0);
                try testing.expectEqual(apart, totals.wrong());
            },
            else => try testing.expectEqual(0, totals.wrong()),
        }
    }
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
