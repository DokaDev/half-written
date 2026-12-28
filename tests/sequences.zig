// SPDX-License-Identifier: GPL-2.0-or-later
//! All sequences of a few changes from a small set, each change confirmed by itself or together
//! with the next one, in place of a list that somebody thought of. The journal and the log are so
//! small that they are full within these.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const model = @import("disk.zig");
const Op = changes.Op;
const Step = changes.Step;

const b = 512;

const Kind = enum { longer, shorter, middle, append, remove, other, pair, pair_apart };

/// Null: not possible with files 0 and 1 of these sizes.
fn opsOf(kind: Kind, sizes: *[2]?u32, room: *[2]Op) ?[]const Op {
    const size = sizes[0];
    room[0] = .{ .file = 0, .what = .replace, .length = 0 };
    switch (kind) {
        .longer => room[0].length = 2 * b + 30,
        .shorter => room[0].length = 40,
        .middle => room[0] = .{ .file = 0, .what = .write, .at = 20, .length = b },
        .append => room[0] = .{ .file = 0, .what = .write, .at = size orelse return null, .length = 70 },
        .remove => room[0].what = .remove,
        .other => room[0] = .{ .file = 1, .what = .replace, .length = b },
        .pair => {
            room.* = .{ .{ .file = 0, .what = .replace, .length = b + 1 }, .{ .file = 1, .what = .write, .at = sizes[1].?, .length = 30 } };
            sizes[1].? += 30;
        },
        .pair_apart => room.* = .{ .{ .file = 1, .what = .replace, .length = 60 }, .{ .file = 4, .what = .replace, .length = b } },
    }
    switch (kind) {
        .longer, .shorter, .pair => sizes[0] = room[0].length,
        .middle, .append => sizes[0] = @max(size orelse return null, room[0].at + room[0].length),
        .remove => {
            _ = size orelse return null;
            sizes[0] = null;
        },
        .other, .pair_apart => sizes[1] = room[0].length,
    }
    return room[0..if (kind == .pair or kind == .pair_apart) 2 else 1];
}

pub fn shape(way: store.Way) store.Shape {
    var small = cuts.shape(way);
    small.blocks = if (way == .append) 64 else 14;
    small.journal = if (way == .journal or way == .journal_sum) 20 else 9;
    return small;
}

pub const Result = struct { sequences: u64 = 0, totals: cuts.Totals = .{} };

/// `plan` without its steps.
pub fn run(gpa: std.mem.Allocator, plan: cuts.Plan, length: u32) !Result {
    const kinds = std.enums.values(Kind);
    var result: Result = .{};
    const count = try std.math.powi(u32, @intCast(kinds.len), length);
    for (0..count) |number| for (0..@as(u32, 1) << @intCast(length - 1)) |confirmed| {
        var ops: [4][2]Op = undefined;
        const start = [_]Op{ .{ .file = 0, .what = .replace, .length = b + 200 }, .{ .file = 1, .what = .replace, .length = b } };
        var steps: [2 + 2 * 4]Step = undefined;
        steps[0..2].* = .{ .{ .change = &start }, .confirm };
        var used: u32 = 2;
        var sizes = [2]?u32{ b + 200, b };
        var rest = number;
        const possible = for (0..length) |i| {
            steps[used] = .{ .change = opsOf(kinds[rest % kinds.len], &sizes, &ops[i]) orelse break false };
            rest /= kinds.len;
            used += 1;
            if (i == length - 1 or confirmed >> @intCast(i) & 1 == 1) {
                steps[used] = .confirm;
                used += 1;
            }
        } else true;
        if (!possible) continue;
        var one = plan;
        one.steps = steps[0..used];
        one.already = 2;
        errdefer std.debug.print("{any}\n", .{one.steps});
        result.totals.add(&try cuts.run(gpa, one));
        result.sequences += 1;
    };
    return result;
}
