// SPDX-License-Identifier: GPL-2.0-or-later
//! The changes of docs/plan.md, the same for the model and for the machine. Needs nothing from an
//! operating system.
const std = @import("std");
const store = @import("store");

/// Files the lists below use. One more is for whoever wants to change something afterwards; the list
/// "rounds" writes it too.
pub const files = 7;

pub const Op = struct {
    file: u32,
    what: enum { replace, write, remove },
    at: u32 = 0,
    length: u32 = 0,
};

pub const Step = union(enum) {
    /// One change of one or two files.
    change: []const Op,
    confirm,
};

pub const List = struct {
    name: []const u8,
    steps: []const Step,
    /// The journal and the log begin again at their first sector.
    goes_round: bool = false,
};

/// Every 8 bytes say which file, which version of it and which position they belong to. The version
/// is the number of the change that wrote them, from 1.
pub fn fill(into: []u8, file: u32, version: u32, at: u32) void {
    for (into, at..) |*byte, position| {
        const word = wordAt(file, version, @intCast(position / 8));
        byte.* = @truncate(word >> @intCast(position % 8 * 8));
    }
}

fn wordAt(file: u32, version: u32, position: u32) u64 {
    return @as(u64, file + 1) << 56 | @as(u64, version) << 32 | position;
}

/// Makes this change, with the content of this version put together in `buffer`.
pub fn makeChange(s: anytype, ops: []const Op, version: u32, buffer: []u8) !void {
    var list: [store.files_at_once]store.Change = undefined;
    var used: usize = 0;
    for (ops, list[0..ops.len]) |op, *change| {
        const content = buffer[used..][0..op.length];
        used += op.length;
        fill(content, op.file, version, op.at);
        change.* = .{ .file = op.file, .what = switch (op.what) {
            .replace => .{ .replace = content },
            .write => .{ .write = .{ .at = op.at, .content = content } },
            .remove => .remove,
        } };
    }
    try s.change(list[0..ops.len]);
}

pub const Origin = struct { file: u32, version: u32, position: u32 };

/// What 8 bytes of a file say about themselves. Null: `fill` has not written them.
pub fn origin(bytes: *const [8]u8) ?Origin {
    const word = std.mem.readInt(u64, bytes, .little);
    const version: u32 = @intCast(word >> 32 & 0xffffff);
    if (word >> 56 == 0 or word >> 56 > files + 1 or version == 0 or @as(u32, @truncate(word)) > 1 << 24) return null;
    return .{ .file = @intCast((word >> 56) - 1), .version = version, .position = @as(u32, @truncate(word)) * 8 };
}

fn replace(file: u32, length: u32) Op {
    return .{ .file = file, .what = .replace, .length = length };
}

fn write(file: u32, at: u32, length: u32) Op {
    return .{ .file = file, .what = .write, .at = at, .length = length };
}

fn remove(file: u32) Op {
    return .{ .file = file, .what = .remove };
}

/// The lists for blocks of `b` bytes. Files 0 to 3 have their entries in the same sector.
pub fn lists(comptime b: u32) []const List {
    return comptime make(b);
}

fn make(comptime b: u32) []const List {
    const start = [_]Step{
        .{ .change = &.{replace(0, 3 * b - 37)} },
        .{ .change = &.{replace(1, 2 * b)} },
        .{ .change = &.{replace(2, b + 100)} },
        .confirm,
    };
    const single = start ++ [_]Step{
        // An equal, a shorter and a longer one.
        .{ .change = &.{replace(0, 3 * b - 37)} },
        .confirm,
        .{ .change = &.{replace(0, b + 5)} },
        .confirm,
        .{ .change = &.{replace(0, 4 * b)} },
        .confirm,
        // Into the middle, from inside one block to inside another.
        .{ .change = &.{write(0, b - 20, b + 50)} },
        .confirm,
        // Append where a block ends, and inside a block.
        .{ .change = &.{write(1, 2 * b, 70)} },
        .confirm,
        .{ .change = &.{write(1, 2 * b + 70, b)} },
        .confirm,
        .{ .change = &.{replace(3, 2 * b + 9)} },
        .confirm,
        // The file after the removal gets the blocks that have become free.
        .{ .change = &.{remove(2)} },
        .confirm,
        .{ .change = &.{replace(4, 2 * b)} },
        .confirm,
        // Two that belong together, entries in the same sector, then in two.
        .{ .change = &.{ replace(0, b + 1), write(1, 3 * b + 70, 200) } },
        .confirm,
        .{ .change = &.{ replace(4, 300), write(3, 2 * b + 9, b) } },
        .confirm,
        .{ .change = &.{replace(0, 0)} },
        .confirm,
    };
    const shared = start ++ [_]Step{
        .{ .change = &.{replace(0, 3 * b)} },
        .{ .change = &.{write(1, b / 2, b)} },
        .{ .change = &.{remove(2)} },
        .{ .change = &.{replace(4, b + 11)} },
        .{ .change = &.{ write(4, b + 11, b), replace(0, 2 * b) } },
        .confirm,
        .{ .change = &.{remove(4)} },
        .{ .change = &.{replace(5, 2 * b - 1)} },
        .{ .change = &.{write(0, 2 * b, 33)} },
        .{ .change = &.{ replace(1, b), write(5, 2 * b - 1, b + 1) } },
        .confirm,
    };
    // Long enough for a small journal or log to begin again at its first sector several times. The
    // file that is written first and never again has to be kept all the while, the one that is written
    // with it not.
    var rounds: []const Step = &[_]Step{ .{ .change = &.{ replace(6, b + 40), replace(2, 4 * b) } }, .confirm } ++ start;
    for (0..12) |round| {
        rounds = rounds ++ [_]Step{.{ .change = &.{replace(round % 3, (round * 5 % 4) * b + 90 + round)} }};
        if (round % 3 == 1) rounds = rounds ++ [_]Step{.{ .change = &.{ write(0, 8, 16), replace(5, b + round) } }};
        rounds = rounds ++ [_]Step{.confirm};
        // The entry is in another sector than that of the one before.
        if (round % 3 == 2) rounds = rounds ++ [_]Step{ .{ .change = &.{replace(7, 60 + round)} }, .confirm };
    }
    const all_rounds = rounds;
    return &.{
        .{ .name = "single", .steps = &single },
        .{ .name = "shared", .steps = &shared },
        .{ .name = "rounds", .steps = all_rounds, .goes_round = true },
    };
}

test "every byte is found again" {
    var bytes: [40]u8 = undefined;
    fill(&bytes, 6, 77, 0);
    try std.testing.expectEqual(Origin{ .file = 6, .version = 77, .position = 24 }, origin(bytes[24..32]).?);
    var part: [11]u8 = undefined;
    fill(&part, 6, 77, 13);
    try std.testing.expectEqualSlices(u8, bytes[13..24], &part);
    try std.testing.expectEqual(null, origin(&@splat(0)));
}
