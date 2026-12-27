// SPDX-License-Identifier: GPL-2.0-or-later
//! Makes the changes of a list once, writes down what the disk was told, and then cuts the power at
//! every place of it: after each write and after each flush, with everything that can be on the
//! disk then. Each time the store is opened again, all files are read, and the next change is made.
//!
//! "Everything" costs little because one run stands for all disks that differ only in sectors that
//! nobody has read: see tests/disk.zig. `ask_all` goes without this and must find the same.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const Choices = @import("choices.zig").Choices;
const Mode = @import("choices.zig").Mode;
const model = @import("disk.zig");
const history_ = @import("history.zig");
const Disk = model.Disk;
const History = history_.History;
const Verdict = history_.Verdict;
const Reason = history_.Reason;
const Store = store.Store(Disk);

pub const verdicts = @typeInfo(Verdict).@"enum".field_names.len;
pub const reasons = @typeInfo(Reason).@"enum".field_names.len;

pub const Plan = struct {
    shape: store.Shape,
    steps: []const changes.Step,
    kind: model.Kind = .usual,
    left_out: ?store.LeftOut = null,
    /// How often the power may fail once more during the repair.
    cuts_in_repair: u32 = 0,
    /// More runs than this at one place: a sample in place of all.
    most_runs: u32 = 20_000,
    random_runs: u32 = 300,
    /// Looks at every sector right after the cut, so that each run stands for one disk.
    ask_all: bool = false,
    next_change: bool = true,
};

pub const Totals = struct {
    /// Places where all possible disks were tried, and how many these were.
    places: u64 = 0,
    disks: f64 = 0,
    by_verdict: [verdicts]f64 = @splat(0),
    by_reason: [reasons]f64 = @splat(0),
    different_moments: f64 = 0,
    /// Places where only some were tried.
    sampled_places: u64 = 0,
    sampled_disks: f64 = 0,
    sampled: [verdicts]f64 = @splat(0),
    sampled_reasons: [reasons]f64 = @splat(0),
    runs: u64 = 0,
    most_unsafe: u32 = 0,

    fn count(totals: *Totals, leaf: Leaf, weight: f64) void {
        totals.disks += weight;
        totals.by_verdict[@backingInt(leaf.verdict)] += weight;
        totals.by_reason[@backingInt(leaf.reason)] += weight;
        if (leaf.verdict == .right and !leaf.one_moment) totals.different_moments += weight;
    }

    fn add(totals: *Totals, other: *const Totals) void {
        totals.disks += other.disks;
        totals.different_moments += other.different_moments;
        totals.runs += other.runs;
        for (&totals.by_verdict, other.by_verdict) |*to, from| to.* += from;
        for (&totals.by_reason, other.by_reason) |*to, from| to.* += from;
    }

    pub fn of(totals: *const Totals, verdict: Verdict) f64 {
        return totals.by_verdict[@backingInt(verdict)] + totals.sampled[@backingInt(verdict)];
    }

    /// All that is not right, sampled or not.
    pub fn wrong(totals: *const Totals) f64 {
        var sum: f64 = 0;
        for (1..verdicts) |v| sum += totals.of(@fromBackingInt(@as(u3, @intCast(v))));
        return sum;
    }
};

const Leaf = struct { verdict: Verdict, reason: Reason, one_moment: bool = true };

const Mark = struct { begun: u32, confirmed: u32 };

pub fn run(gpa: std.mem.Allocator, plan: Plan) !Totals {
    var cutter: Cutter = try .init(gpa, plan);
    defer cutter.deinit();
    return cutter.all();
}

pub const Cutter = struct {
    arena: std.heap.ArenaAllocator,
    gpa: std.mem.Allocator,
    plan: Plan,
    history: History,
    contents: *model.Contents,
    /// The disk as it was before the first change, and what it was told after that.
    before: Disk,
    operations: std.ArrayList(model.Operation) = .empty,
    marks: std.ArrayList(Mark) = .empty,
    end: Mark = .{ .begun = 0, .confirmed = 0 },
    memory: []align(8) u8,
    content: []u8,
    buffer: []u8,

    pub fn init(gpa: std.mem.Allocator, plan: Plan) !Cutter {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const contents = try arena.allocator().create(model.Contents);
        contents.* = .empty;
        errdefer contents.deinit(gpa);
        const block_size = plan.shape.blockSize();
        var cutter: Cutter = .{
            .arena = undefined,
            .gpa = gpa,
            .plan = plan,
            .history = try .init(arena.allocator(), plan.steps),
            .contents = contents,
            .before = try .init(gpa, .usual, @intCast(store.sectorsNeeded(plan.shape)), contents),
            .memory = try arena.allocator().alignedAlloc(u8, .@"8", store.memoryNeeded(plan.shape)),
            .content = try arena.allocator().alloc(u8, store.file_blocks * block_size),
            .buffer = try arena.allocator().alloc(u8, block_size),
        };
        cutter.arena = arena;
        errdefer cutter.deinit();
        try cutter.record();
        return cutter;
    }

    pub fn deinit(c: *Cutter) void {
        c.before.deinit();
        c.contents.deinit(c.gpa);
        c.operations.deinit(c.gpa);
        c.marks.deinit(c.gpa);
        c.arena.deinit();
    }

    fn openStore(c: *Cutter, disk: *Disk) !Store {
        return .openWithout(disk, c.memory, c.plan.left_out);
    }

    /// Makes the changes, without any cut.
    fn record(c: *Cutter) !void {
        try store.format(&c.before, c.plan.shape, c.memory);
        _ = try Store.open(&c.before, c.memory);
        // What is left out counts from the first change on, and so does a disk that forgets.
        try c.before.wait();
        try c.before.flush();
        c.before.kind = c.plan.kind;

        var disk: Disk = try .init(c.gpa, c.plan.kind, @intCast(c.before.sectors()), c.contents);
        defer disk.deinit();
        try disk.copy(&c.before);
        var s = try c.openStore(&disk);
        disk.log = &c.operations;
        disk.strict = c.plan.left_out == null;
        for (c.plan.steps) |step| {
            switch (step) {
                .change => |ops| {
                    c.end.begun += 1;
                    try makeChange(&s, ops, c.end.begun, c.content);
                },
                .confirm => try s.confirm(),
            }
            try c.marks.appendNTimes(c.gpa, c.end, c.operations.items.len - c.marks.items.len);
            if (step == .confirm) c.end.confirmed = c.end.begun;
        }
    }

    /// Goes through all places.
    pub fn all(c: *Cutter) !Totals {
        var totals: Totals = .{};
        const count: u32 = @intCast(c.before.sectors());
        var disk: Disk = try .init(c.gpa, c.plan.kind, count, c.contents);
        defer disk.deinit();
        try disk.copy(&c.before);
        try c.place(&disk, 0, &totals);
        for (c.operations.items, 1..) |operation, n| {
            disk.strict = false;
            try disk.repeat(operation);
            // Nothing new can be on the disk after a wait, only more can be confirmed.
            if (operation == .wait and std.meta.eql(c.markAt(n), c.markAt(n - 1))) continue;
            try c.place(&disk, n, &totals);
        }
        return totals;
    }

    /// Between the first `n` operations and the rest.
    fn markAt(c: *const Cutter, n: usize) Mark {
        return .{
            .begun = if (n == 0) 0 else c.marks.items[n - 1].begun,
            .confirmed = if (n == c.marks.items.len) c.end.confirmed else c.marks.items[n].confirmed,
        };
    }

    fn place(c: *Cutter, now: *const Disk, n: usize, totals: *Totals) !void {
        const count: u32 = @intCast(now.sectors());
        var after: Disk = try .init(c.gpa, c.plan.kind, count, c.contents);
        defer after.deinit();
        var start: Disk = try .init(c.gpa, c.plan.kind, count, c.contents);
        defer start.deinit();
        try after.copy(now);
        const possible = if (c.plan.kind == .in_order) @as(f64, @floatFromInt(after.unsafeCount() + 1)) else possible: {
            after.cut();
            break :possible after.possible();
        };
        after.stands_for = if (c.plan.kind == .in_order) 1 else possible;
        try start.copy(&after);

        const mark = c.markAt(n);
        if (try c.runs(&start, mark, .all)) |here| {
            totals.add(&here);
            totals.places += 1;
            // Each possible disk was counted once and only once.
            if (c.plan.cuts_in_repair == 0 and @abs(here.disks - possible) > possible * 1e-9) return error.CountIsWrong;
            return;
        }
        totals.sampled_places += 1;
        totals.sampled_disks += possible;
        for ([_]Mode{
            .{ .few = .{ .from = .oldest, .most = 1 } },
            .{ .few = .{ .from = .newest, .most = 1 } },
            .{ .few = .{ .from = .oldest, .most = 2 } },
            .{ .few = .{ .from = .newest, .most = 2 } },
            .{ .random = .{ .seed = n, .runs = c.plan.random_runs } },
        }) |mode| {
            const some = try c.runs(&start, mark, mode) orelse continue;
            for (&totals.sampled, some.by_verdict) |*to, from| to.* += from;
            for (&totals.sampled_reasons, some.by_reason) |*to, from| to.* += from;
            totals.runs += some.runs;
        }
    }

    /// Null: more than allowed.
    fn runs(c: *Cutter, start: *const Disk, mark: Mark, mode: Mode) !?Totals {
        var totals: Totals = .{};
        const contents = c.contents.items.len;
        defer c.contents.shrinkRetainingCapacity(contents);
        var disk: Disk = try .init(c.gpa, c.plan.kind, @intCast(start.sectors()), c.contents);
        defer disk.deinit();
        var choices: Choices = .init(mode);
        disk.choices = &choices;
        disk.strict = c.plan.left_out == null;
        while (true) {
            c.contents.shrinkRetainingCapacity(contents);
            try disk.copy(start);
            const found = try c.leaf(&disk, mark);
            totals.count(found, if (mode == .all) disk.stands_for else 1);
            totals.runs += 1;
            if (!choices.next()) return totals;
            if (totals.runs == c.plan.most_runs) return null;
        }
    }

    /// One cut: what is found after it.
    fn leaf(c: *Cutter, disk: *Disk, mark: Mark) !Leaf {
        if (c.plan.kind == .in_order) disk.cut();
        if (c.plan.ask_all) for (0..disk.sectors()) |sector| disk.ask(@intCast(sector));
        disk.cuts_left = c.plan.cuts_in_repair;
        var s = while (true) {
            if (c.repair(disk)) |s| break s else |err| switch (err) {
                error.PowerFailed => disk.cut(),
                error.OutOfMemory, error.StillUnderWay, error.ChangedBeforeWait, error.OutOfRange => return err,
                else => return .{ .verdict = .nothing_readable, .reason = .nothing_readable },
            }
        };
        disk.cuts_left = 0;
        const found = try history_.look(&c.history, &s, mark.begun, mark.confirmed, c.buffer);
        var leaf_: Leaf = .{ .verdict = found.verdict, .reason = found.reason, .one_moment = found.one_moment };
        if (!c.plan.next_change or @backingInt(found.verdict) > @backingInt(Verdict.noticed)) return leaf_;
        if (try c.nextChange(disk, &s, &found.states)) |reason| leaf_ = .{ .verdict = .not_noticed, .reason = reason };
        return leaf_;
    }

    fn repair(c: *Cutter, disk: *Disk) !Store {
        const s = try c.openStore(disk);
        try disk.maybeFail();
        return s;
    }

    /// Fills what is free with a new file, so that a block that is wrongly taken for free is
    /// written over, and starts once more. Null: as it should be.
    fn nextChange(c: *Cutter, disk: *Disk, s: *Store, states: *const [history_.files]u64) !?Reason {
        const file = history_.spare_file;
        const version = c.history.last + 1;
        const content = content: {
            var length: usize = c.content.len;
            while (length > 0) : (length -= c.buffer.len) {
                const content = c.content[0..length];
                changes.fill(content, file, version, 0);
                s.change(&.{.{ .file = file, .what = .{ .replace = content } }}) catch |err| switch (err) {
                    error.Full, error.TooLarge => continue,
                    else => return .next_fails,
                };
                break :content content;
            }
            return .next_fails;
        };
        s.confirm() catch return .next_fails;
        if (!try history_.stillThere(&c.history, s, states, c.buffer)) return .next_spoils;
        // Where a confirmed change is not safe, that was counted already when it was one of the list.
        if (c.plan.kind != .ignores_flushes and c.plan.left_out == null) disk.cut();
        var again = c.openStore(disk) catch return .next_fails;
        if (!try history_.stillThere(&c.history, &again, states, c.buffer)) return .next_spoils;
        const size = again.size(file) catch return .next_lost;
        if (size == null or size.? != content.len) return .next_lost;
        var at: u32 = 0;
        while (at < content.len) : (at += @intCast(c.buffer.len)) {
            _ = again.read(file, at, c.buffer) catch return .next_lost;
            if (!std.mem.eql(u8, c.buffer, content[at..][0..c.buffer.len])) return .next_lost;
        }
        return null;
    }
};

pub fn makeChange(s: anytype, ops: []const changes.Op, version: u32, buffer: []u8) !void {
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
