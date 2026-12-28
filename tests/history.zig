// SPDX-License-Identifier: GPL-2.0-or-later
//! What the files were at each moment, worked out from the list of changes alone, and whether what
//! a store returns is one of these. Nothing here comes from the store but its public functions.
const std = @import("std");
const changes = @import("changes");

pub const files = changes.files + 1;
/// For changes after the end of the list.
pub const spare_file = changes.files;

pub const State = struct {
    /// First and last change after which the file was like this.
    since: u32,
    until: u32,
    /// Null: there is no such file.
    content: ?[]const u8,
};

const Pair = struct { change: u32, one: u32, other: u32 };

pub const History = struct {
    states: [files]std.ArrayList(State),
    pairs: std.ArrayList(Pair) = .empty,
    /// Number of the last change.
    last: u32 = 0,

    /// Everything is taken from the arena.
    pub fn init(arena: std.mem.Allocator, steps: []const changes.Step) !History {
        var history: History = .{ .states = @splat(.empty) };
        for (&history.states) |*states| try states.append(arena, .{ .since = 0, .until = std.math.maxInt(u32), .content = null });
        for (steps) |step| {
            if (step != .change) continue;
            history.last += 1;
            for (step.change) |op| try history.add(arena, op);
            if (step.change.len == 2)
                try history.pairs.append(arena, .{ .change = history.last, .one = step.change[0].file, .other = step.change[1].file });
        }
        return history;
    }

    fn add(history: *History, arena: std.mem.Allocator, op: changes.Op) !void {
        const states = &history.states[op.file];
        const before = &states.items[states.items.len - 1];
        const old = before.content orelse "";
        const content: ?[]const u8 = switch (op.what) {
            .remove => null,
            .replace, .write => made: {
                const kept = if (op.what == .replace) "" else old;
                const new = try arena.alloc(u8, @max(kept.len, op.at + op.length));
                @memcpy(new[0..kept.len], kept);
                changes.fill(new[op.at..][0..op.length], op.file, history.last, op.at);
                break :made new;
            },
        };
        before.until = history.last - 1;
        try states.append(arena, .{ .since = history.last, .until = std.math.maxInt(u32), .content = content });
    }
};

/// From the best to the worst.
pub const Verdict = enum {
    right,
    /// A part cannot be read, or its checksum does not fit, and the store says so.
    noticed,
    /// The store does not open.
    nothing_readable,
    older_than_confirmed,
    not_noticed,
};

pub const Reason = enum {
    none,
    damaged,
    nothing_readable,
    older,
    /// Not at all as it ever was, although each part is from this file.
    versions_mixed,
    size_wrong,
    other_file,
    never_written,
    /// Files that were changed as one are from before and after it.
    apart,
    /// After the repair: the next change fails, is not there after another start, or does something
    /// to another file.
    next_fails,
    next_lost,
    next_spoils,
    /// A repair that was cut and done again leads to other files than one that was not cut.
    repair_differs,
};

pub const Found = struct {
    verdict: Verdict = .right,
    reason: Reason = .none,
    /// Set if all files are as they were at one and the same moment: the last such one. The plan
    /// asks this only of those that belong together.
    moment: ?u32 = null,
    /// For each file the states it may be in, a bit for each. 0: damaged.
    states: [files]u64 = @splat(0),

    fn worse(found: *Found, verdict: Verdict, reason: Reason) void {
        if (@backingInt(verdict) <= @backingInt(found.verdict)) return;
        found.verdict = verdict;
        found.reason = reason;
    }
};

/// Reads all files. `begun`: the last change that was begun, `confirmed`: the last one that was
/// confirmed. Stops at the first thing that is wrong without the store having noticed.
pub fn look(history: *const History, store: anytype, begun: u32, confirmed: u32, buffer: []u8) !Found {
    var found: Found = .{};
    for (&history.states, 0..) |*all, i| {
        const file: u32 = @intCast(i);
        var may: u64 = 0;
        for (all.items, 0..) |state, n| {
            if (state.since <= begun) may |= @as(u64, 1) << @intCast(n);
        }
        const reason = try readFile(all.items, &may, store, file, buffer);
        if (reason == .damaged) {
            found.worse(.noticed, .damaged);
            continue;
        }
        found.states[i] = may;
        if (may == 0) {
            found.worse(.not_noticed, reason);
            return found;
        }
        if (!any(all.items, may, confirmed, begun)) found.worse(.older_than_confirmed, .older);
    }
    for (history.pairs.items) |pair| {
        if (pair.change > begun or pair.change <= confirmed) continue;
        const one, const other = .{ found.states[pair.one], found.states[pair.other] };
        if (one == 0 or other == 0) continue;
        const states_one, const states_other = .{ history.states[pair.one].items, history.states[pair.other].items };
        const all = std.math.maxInt(u32);
        const after = any(states_one, one, pair.change, all) and any(states_other, other, pair.change, all);
        const before = any(states_one, one, 0, pair.change - 1) and any(states_other, other, 0, pair.change - 1);
        if (!after and !before) found.worse(.not_noticed, .apart);
    }
    for (confirmed..begun + 1) |moment| {
        for (&history.states, found.states) |*all, may| {
            if (may != 0 and !any(all.items, may, @intCast(moment), @intCast(moment))) break;
        } else found.moment = @intCast(moment);
    }
    return found;
}

/// Whether one of the states was there at some time from `from` to `to`.
fn any(states: []const State, may: u64, from: u32, to: u32) bool {
    for (states, 0..) |state, n| {
        if (may >> @intCast(n) & 1 == 1 and state.since <= to and state.until >= from) return true;
    }
    return false;
}

/// Takes out of `may` what the file is not. The answer counts if nothing is left, or if it is
/// `damaged`.
fn readFile(states: []const State, may: *u64, store: anytype, file: u32, buffer: []u8) !Reason {
    const size = store.size(file) catch return .damaged;
    keep(states, may, struct {
        fn fits(content: ?[]const u8, length: ?u32) bool {
            return if (content) |bytes| length != null and length.? == bytes.len else length == null;
        }
    }.fits, size);
    if (may.* == 0) return .size_wrong;
    const length = size orelse return .none;
    var at: u32 = 0;
    while (at < length) {
        const asked = buffer[0..@min(buffer.len, length - at)];
        const got = store.read(file, at, asked) catch |err| switch (err) {
            error.Damaged, error.Unreadable => return .damaged,
            else => return err,
        };
        if (got != asked.len) return error.ReadIsShort;
        keep(states, may, struct {
            fn fits(content: ?[]const u8, part: struct { u32, []const u8 }) bool {
                return std.mem.eql(u8, content.?[part[0]..][0..part[1].len], part[1]);
            }
        }.fits, .{ at, asked });
        if (may.* == 0) return whatIsIt(asked, file);
        at += @intCast(got);
    }
    return .none;
}

fn keep(states: []const State, may: *u64, fits: anytype, argument: anytype) void {
    for (states, 0..) |state, n| {
        const bit = @as(u64, 1) << @intCast(n);
        if (may.* & bit != 0 and !fits(state.content, argument)) may.* &= ~bit;
    }
}

/// `bytes` start at a multiple of 8 in the file.
fn whatIsIt(bytes: []const u8, file: u32) Reason {
    var words = std.mem.window(u8, bytes, 8, 8);
    var reason: Reason = .versions_mixed;
    while (words.next()) |word| {
        if (word.len < 8) break;
        const from = changes.origin(word[0..8]) orelse {
            reason = .never_written;
            continue;
        };
        if (from.file != file) return .other_file;
    }
    return reason;
}

/// A number for all files as the store returns them.
pub fn digest(store: anytype, buffer: []u8) !u64 {
    var hash: std.hash.Wyhash = .init(0);
    for (0..files) |i| {
        const file: u32 = @intCast(i);
        const size = store.size(file) catch {
            hash.update("damaged");
            continue;
        };
        const length: u32 = size orelse std.math.maxInt(u32);
        hash.update(std.mem.asBytes(&length));
        var at: u32 = 0;
        while (at < size orelse 0) {
            const got = store.read(file, at, buffer) catch |err| switch (err) {
                error.Damaged, error.Unreadable => {
                    hash.update("damaged");
                    break;
                },
                else => return err,
            };
            hash.update(buffer[0..got]);
            at += @intCast(got);
        }
    }
    return hash.final();
}

/// Whether every file that was in one of `states` is still like that.
pub fn stillThere(history: *const History, store: anytype, states: *const [files]u64, buffer: []u8) !bool {
    for (states, 0..) |was, i| {
        if (was == 0 or i == spare_file) continue;
        if (!try oneOf(history, store, @intCast(i), was, buffer)) return false;
    }
    return true;
}

/// Whether the file has one of these contents.
pub fn oneOf(history: *const History, store: anytype, file: u32, states: u64, buffer: []u8) !bool {
    var may = states;
    return try readFile(history.states[file].items, &may, store, file, buffer) != .damaged and may != 0;
}
