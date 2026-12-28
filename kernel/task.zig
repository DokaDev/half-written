// SPDX-License-Identifier: GPL-2.0-or-later
//! What is done with a store, by the kernel on its disk and by an ordinary program on the model of one:
//! the same code, so that the two can be compared.
const std = @import("std");
const changes = @import("changes");
const store = @import("store");

/// Of the list of changes and one more.
pub const files = changes.files + 1;

pub const Task = struct {
    shape: store.Shape,
    steps: []const changes.Step,

    /// "WAY BLOCK_SECTORS BLOCKS JOURNAL LIST", as in "in_place 1 40 48 single".
    pub fn parse(words: *std.mem.TokenIterator(u8, .scalar)) ?Task {
        const way = std.meta.stringToEnum(store.Way, words.next() orelse return null) orelse return null;
        const block_sectors = number(words) orelse return null;
        const shape: store.Shape = .{
            .way = way,
            .block_sectors = block_sectors,
            .files = files,
            .blocks = number(words) orelse return null,
            .journal = number(words) orelse return null,
            .id = 1,
        };
        const name = words.next() orelse return null;
        const lists = switch (block_sectors) {
            1 => changes.lists(512),
            8 => changes.lists(4096),
            else => return null,
        };
        for (lists) |list| if (std.mem.eql(u8, list.name, name)) return .{ .shape = shape, .steps = list.steps };
        return null;
    }
};

pub fn number(words: *std.mem.TokenIterator(u8, .scalar)) ?u32 {
    return std.fmt.parseInt(u32, words.next() orelse return null, 10) catch null;
}

/// Memory for one store and for the content of one change.
pub const Room = struct {
    store: [1 << 20]u8 align(4096),
    content: [store.files_at_once * store.file_blocks * 4096]u8,
};

/// Makes a store and then all changes of the list.
pub fn make(disk: anytype, task: Task, room: *Room, watcher: anytype) !void {
    try store.format(disk, task.shape, &room.store);
    try makeChanges(disk, task.steps, 1, 0, room, watcher);
}

/// One life of the machine, up to the cut: the first one makes the store, a later one finds and repairs it
/// and reads the files. Then come the changes of the list, `rounds` times. The number of the first change
/// is `base` + 1: a content never has the number of an earlier one.
pub fn live(disk: anytype, task: Task, base: u32, rounds: u32, room: *Room, watcher: anytype, out: anytype) !void {
    if (base == 0) try store.format(disk, task.shape, &room.store);
    if (!report(disk, room, out)) return error.NoStore;
    out.print("OPENED\n", .{});
    try makeChanges(disk, task.steps, rounds, base, room, watcher);
}

/// `watcher` hears of each change before anything of it is written, and of each confirmation when it has
/// returned.
fn makeChanges(disk: anytype, steps: []const changes.Step, rounds: u32, base: u32, room: *Room, watcher: anytype) !void {
    var s = try store.Store(@TypeOf(disk.*)).open(disk, &room.store);
    var count = base;
    for (0..rounds) |_| for (steps) |step| switch (step) {
        .change => |ops| {
            count += 1;
            watcher.begins(count);
            try makeChange(&s, ops, count, &room.content);
        },
        .confirm => {
            try s.confirm();
            watcher.confirmed(count);
        },
    };
}

fn makeChange(s: anytype, ops: []const changes.Op, version: u32, buffer: []u8) !void {
    var list: [store.files_at_once]store.Change = undefined;
    var used: usize = 0;
    for (ops, list[0..ops.len]) |op, *change| {
        const content = buffer[used..][0..op.length];
        used += op.length;
        changes.fill(content, op.file, version, op.at);
        change.* = .{ .file = op.file, .what = switch (op.what) {
            .replace => .{ .replace = content },
            .write => .{ .write = .{ .at = op.at, .content = content } },
            .remove => .remove,
        } };
    }
    try s.change(list[0..ops.len]);
}

/// What a start after a cut finds, whether the next change works, and what the start after that finds.
pub fn check(disk: anytype, room: *Room, out: anytype) void {
    if (!report(disk, room, out)) return;
    next(disk, room) catch |failure| out.print("NEXT {s}\n", .{@errorName(failure)});
    _ = report(disk, room, out);
}

/// The file that is in no list, with a version that is in none.
fn next(disk: anytype, room: *Room) !void {
    var s = try store.Store(@TypeOf(disk.*)).open(disk, &room.store);
    try makeChange(&s, &.{.{ .file = files - 1, .what = .replace, .length = 700 }}, 1000, &room.content);
    try s.confirm();
}

/// Opens the store, which repairs it, and reads every file. False if there is no store.
pub fn report(disk: anytype, room: *Room, out: anytype) bool {
    var s = store.Store(@TypeOf(disk.*)).open(disk, &room.store) catch |failure| {
        out.print("OPEN {s}\n", .{@errorName(failure)});
        return false;
    };
    for (0..files) |file| {
        const content = read(&s, @intCast(file), &room.content) catch |failure| {
            out.print("FILE {d} {s}\n", .{ file, @errorName(failure) });
            continue;
        } orelse {
            out.print("FILE {d} none\n", .{file});
            continue;
        };
        out.print("FILE {d} {d} {x:0>8}\n", .{ file, content.len, std.hash.Crc32.hash(content) });
    }
    return true;
}

fn read(s: anytype, file: u32, buffer: []u8) !?[]const u8 {
    const size = try s.size(file) orelse return null;
    const got = try s.read(file, 0, buffer[0..size]);
    return if (got == size) buffer[0..size] else error.ReadIsShort;
}
