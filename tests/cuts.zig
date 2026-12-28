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
    /// So many steps are made before the first cut. The last of them confirms.
    already: usize = 0,
    then: enum {
        /// Fills what is free with a new file and starts once more.
        next_change,
        /// Makes the change again that was lost, with the same bytes, or the next one of the list,
        /// and cuts the power in it at every place too.
        same_again,
        /// Makes a new file of a few bytes, so that what was cut off is longer than what is written
        /// over it, and cuts the power in that at every place too.
        shorter,
    } = .next_change,
    /// Only the places just before a flush, and the end. What can be on the disk at an earlier
    /// place can be there at the next one of these as well, because only a flush takes anything
    /// away, and there it is wrong too, because no less is confirmed.
    before_flush: bool = false,
    /// The second cut also before each write, and not only before a flush: to see that the same
    /// holds for it.
    cut_everywhere: bool = false,
};

/// So small that the journal and the log begin again at their first sector in the list "rounds".
pub fn shape(way: store.Way) store.Shape {
    return smaller(way, 0);
}

/// Where a new group or record comes to lie over an old one depends on the size, and with it what
/// can go wrong there.
pub fn sizes(way: store.Way) u32 {
    return if (way == .append or store.hasJournal(way)) 4 else 1;
}

pub fn smaller(way: store.Way, by: u32) store.Shape {
    return .{
        .way = way,
        .block_sectors = 1,
        .files = 8,
        // With the last one the record that is moved last is still needed.
        .blocks = if (way == .append) ([_]u32{ 80, 79, 78, 67 })[by] else 40,
        .journal = if (way == .journal or way == .journal_sum) 48 - by else 12 - by,
        .id = 1,
    };
}

/// A cut in the repair, once more in the one after it, and in the next change.
pub const nested = [_]struct { u32, @FieldType(Plan, "then") }{ .{ 2, .next_change }, .{ 0, .same_again }, .{ 0, .shorter } };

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

    fn count(totals: *Totals, leaf: Leaf, weight: f64) void {
        totals.disks += weight;
        totals.by_verdict[@backingInt(leaf.verdict)] += weight;
        totals.by_reason[@backingInt(leaf.reason)] += weight;
        if (leaf.verdict == .right and !leaf.one_moment) totals.different_moments += weight;
    }

    pub fn add(totals: *Totals, other: *const Totals) void {
        inline for (@typeInfo(Totals).@"struct".field_names) |name| {
            if (@typeInfo(@FieldType(Totals, name)) == .array) {
                for (&@field(totals, name), @field(other, name)) |*to, from| to.* += from;
            } else @field(totals, name) += @field(other, name);
        }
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

pub const Leaf = struct {
    verdict: Verdict,
    reason: Reason,
    one_moment: bool = true,
    /// The store has said that something is missing. What is wrong counts as noticed then.
    lost: bool = false,
};

const none = model.not_asked;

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
    first: Mark = .{ .begun = 0, .confirmed = 0 },
    end: Mark = .{ .begun = 0, .confirmed = 0 },
    memory: []align(8) u8,
    content: []u8,
    buffer: []u8,
    is_damaged: bool = false,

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
            .content = try arena.allocator().alloc(u8, store.files_at_once * store.file_blocks * block_size),
            .buffer = try arena.allocator().alloc(u8, block_size),
        };
        cutter.arena = arena;
        errdefer {
            cutter.before.deinit();
            cutter.operations.deinit(gpa);
            cutter.marks.deinit(gpa);
        }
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
        const s: Store = try .openWithout(disk, c.memory, c.plan.left_out);
        const keeps_promises = !c.is_damaged and c.plan.left_out == null and c.plan.kind != .ignores_flushes;
        return if (s.lost and keeps_promises) error.FalseAlarm else s;
    }

    fn judged(found: *const history_.Found, s: *const Store) Leaf {
        return .{
            .verdict = if (s.lost and found.verdict != .right) .noticed else found.verdict,
            .reason = found.reason,
            .one_moment = found.moment != null,
            .lost = s.lost,
        };
    }

    /// Makes the changes, without any cut.
    fn record(c: *Cutter) !void {
        try store.format(&c.before, c.plan.shape, c.memory);
        var s = try c.openStore(&c.before);
        for (c.plan.steps[0..c.plan.already]) |step| try c.make(&s, step);
        c.first = c.end;
        // What is left out counts from the first change on, and so does a disk that forgets.
        try c.before.wait();
        try c.before.flush();
        c.before.kind = c.plan.kind;

        var disk: Disk = try .init(c.gpa, c.plan.kind, @intCast(c.before.sectors()), c.contents);
        defer disk.deinit();
        try disk.copy(&c.before);
        s.disk = &disk;
        disk.log = &c.operations;
        disk.strict = c.plan.left_out == null;
        for (c.plan.steps[c.plan.already..]) |step| try c.make(&s, step);
    }

    fn make(c: *Cutter, s: *Store, step: changes.Step) !void {
        switch (step) {
            .change => |ops| {
                c.end.begun += 1;
                try changes.makeChange(s, ops, c.end.begun, c.content);
            },
            .confirm => try s.confirm(),
        }
        try c.marks.appendNTimes(c.gpa, c.end, c.operations.items.len - c.marks.items.len);
        if (step == .confirm) c.end.confirmed = c.end.begun;
    }

    /// Goes through all places.
    pub fn all(c: *Cutter) !Totals {
        var totals: Totals = .{};
        const count: u32 = @intCast(c.before.sectors());
        var disk: Disk = try .init(c.gpa, c.plan.kind, count, c.contents);
        defer disk.deinit();
        try disk.copy(&c.before);
        if (!c.plan.before_flush) try c.place(&disk, 0, &totals);
        for (c.operations.items, 1..) |operation, n| {
            disk.strict = false;
            try disk.repeat(operation);
            if (c.plan.before_flush) {
                if (n < c.operations.items.len and c.operations.items[n] != .flush) continue;
            } else {
                // Nothing new can be on the disk after a wait, only more can be confirmed.
                if (operation == .wait and c.markAt(n).confirmed == c.markAt(n - 1).confirmed) continue;
            }
            try c.place(&disk, n, &totals);
        }
        return totals;
    }

    /// Between the first `n` operations and the rest.
    fn markAt(c: *const Cutter, n: usize) Mark {
        return .{
            .begun = if (n == 0) c.first.begun else c.marks.items[n - 1].begun,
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
            if (!c.isNested() and @abs(here.disks - possible) > possible * 1e-9) return error.CountIsWrong;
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

    /// The power fails more than once: then the runs are counted, not the disks. Each still stands
    /// for all disks that differ only where nobody has looked.
    fn isNested(c: *const Cutter) bool {
        return c.plan.cuts_in_repair > 0 or c.plan.then != .next_change;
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
        disk.cut_everywhere = c.plan.cut_everywhere;
        if (c.plan.cuts_in_repair > 0) disk.decided = try c.gpa.alloc(u32, start.sectors());
        defer if (disk.decided) |decided| c.gpa.free(decided);
        while (true) {
            c.contents.shrinkRetainingCapacity(contents);
            try disk.copy(start);
            if (disk.decided) |decided| @memset(decided, none);
            const found = try c.leaf(&disk, start, mark);
            totals.count(found, if (mode == .all and !c.isNested()) disk.stands_for else 1);
            totals.runs += 1;
            if (!choices.next()) return totals;
            if (totals.runs == c.plan.most_runs) return null;
        }
    }

    /// One cut: what is found after it.
    fn leaf(c: *Cutter, disk: *Disk, start: *const Disk, mark: Mark) !Leaf {
        if (c.plan.kind == .in_order) disk.cut();
        if (c.plan.ask_all) for (0..disk.sectors()) |sector| disk.ask(@intCast(sector));
        disk.cuts_left = c.plan.cuts_in_repair;
        var s = while (true) {
            if (c.repair(disk)) |s| break s else |err| switch (err) {
                error.PowerFailed => disk.cut(),
                error.OutOfMemory, error.StillUnderWay, error.ChangedBeforeWait, error.OutOfRange, error.FalseAlarm => return err,
                else => return .{ .verdict = .nothing_readable, .reason = .nothing_readable },
            }
        };
        const was_cut_again = disk.cuts_left < c.plan.cuts_in_repair;
        disk.cuts_left = 0;
        const found = try history_.look(&c.history, &s, mark.begun, mark.confirmed, c.buffer);
        const leaf_ = judged(&found, &s);
        if (@backingInt(found.verdict) > @backingInt(Verdict.noticed)) return leaf_;
        const files = if (was_cut_again) try history_.digest(&s, c.buffer) else 0;
        const reason = switch (c.plan.then) {
            .next_change => try c.nextChange(disk, &s, &found.states),
            .shorter => try c.shorter(disk, &s, &found.states),
            .same_again => return if (found.moment) |moment| c.sameAgain(disk, &s, moment) else leaf_,
        };
        if (reason) |wrong| return .{ .verdict = .not_noticed, .reason = wrong };
        if (was_cut_again and !try c.sameWithoutCut(disk, start, files)) return .{ .verdict = .not_noticed, .reason = .repair_differs };
        return leaf_;
    }

    /// The first repair once more on the same disk, this time to its end. Where nobody has looked,
    /// the oldest and then the newest content.
    fn sameWithoutCut(c: *Cutter, cut: *const Disk, start: *const Disk, files: u64) !bool {
        var disk: Disk = try .init(c.gpa, c.plan.kind, @intCast(start.sectors()), c.contents);
        defer disk.deinit();
        inline for (.{ .oldest, .newest }) |from| {
            try disk.copy(start);
            for (cut.decided.?, 0..) |content, sector| if (content != none) disk.decide(@intCast(sector), content);
            var choices: Choices = .init(.{ .few = .{ .from = from, .most = 0 } });
            disk.choices = &choices;
            disk.strict = cut.strict;
            var s = c.openStore(&disk) catch return false;
            if (try history_.digest(&s, c.buffer) != files) return false;
        }
        return true;
    }

    fn sameAgain(c: *Cutter, disk: *Disk, s: *Store, moment: u32) !Leaf {
        if (moment == c.history.last) return .{ .verdict = .right, .reason = .none };
        const version = moment + 1;
        var number: u32 = 0;
        const ops = for (c.plan.steps) |step| {
            if (step != .change) continue;
            number += 1;
            if (number == version) break step.change;
        } else unreachable;
        disk.cuts_left = 1;
        var confirmed = moment;
        if (c.changeAndConfirm(s, ops, version)) {
            confirmed = version;
        } else |err| if (err != error.PowerFailed) return .{ .verdict = .not_noticed, .reason = .next_fails };
        disk.cuts_left = 0;
        disk.cut();
        var again = c.openStore(disk) catch return .{ .verdict = .nothing_readable, .reason = .nothing_readable };
        const found = try history_.look(&c.history, &again, version, confirmed, c.buffer);
        return judged(&found, &again);
    }

    fn shorter(c: *Cutter, disk: *Disk, s: *Store, states: *const [history_.files]u64) !?Reason {
        const file = history_.spare_file;
        var content: [40]u8 = undefined;
        disk.cuts_left = 1;
        var confirmed = false;
        const ops = [_]changes.Op{.{ .file = file, .what = .replace, .length = content.len }};
        if (c.changeAndConfirm(s, &ops, c.history.last + 1)) {
            confirmed = true;
        } else |err| switch (err) {
            error.PowerFailed => {},
            error.Full => return null,
            else => return .next_fails,
        }
        disk.cuts_left = 0;
        disk.cut();
        var again = c.openStore(disk) catch return .next_fails;
        if (!try history_.stillThere(&c.history, &again, states, c.buffer)) return .next_spoils;
        changes.fill(&content, file, c.history.last + 1, 0);
        const size = again.size(file) catch return .next_spoils;
        if (size != null and size.? == content.len) {
            const got = again.read(file, 0, c.buffer) catch return .next_spoils;
            if (std.mem.eql(u8, c.buffer[0..got], &content)) return null;
        }
        if (confirmed) return .next_lost;
        // The list "rounds" has written this file too.
        return if (try history_.oneOf(&c.history, &again, file, states[file], c.buffer)) null else .versions_mixed;
    }

    fn changeAndConfirm(c: *Cutter, s: *Store, ops: []const changes.Op, version: u32) !void {
        try changes.makeChange(s, ops, version, c.content);
        try s.confirm();
    }

    /// The disk after the first `n` operations, with everything on it that it was given.
    pub fn everything(c: *Cutter, n: usize) !Disk {
        var disk: Disk = try .init(c.gpa, .usual, @intCast(c.before.sectors()), c.contents);
        errdefer disk.deinit();
        try disk.copy(&c.before);
        disk.strict = false;
        for (c.operations.items[0..n]) |operation| try disk.repeat(operation);
        disk.cut();
        var choices: Choices = .init(.{ .few = .{ .from = .newest, .most = 0 } });
        disk.choices = &choices;
        for (0..disk.sectors()) |sector| disk.ask(@intCast(sector));
        disk.choices = null;
        return disk;
    }

    /// What becomes of the files if one sector of this disk, from `everything`, has another content.
    pub fn damaged(c: *Cutter, whole: *const Disk, n: usize, sector: u32, content: u32) !Leaf {
        const contents = c.contents.items.len;
        defer c.contents.shrinkRetainingCapacity(contents);
        var disk: Disk = try .init(c.gpa, .usual, @intCast(whole.sectors()), c.contents);
        defer disk.deinit();
        try disk.copy(whole);
        disk.decide(sector, content);
        c.is_damaged = true;
        return c.leaf(&disk, whole, c.markAt(n));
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
            var length: usize = store.file_blocks * c.buffer.len;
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
