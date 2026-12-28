// SPDX-License-Identifier: GPL-2.0-or-later
//! A disk in memory that can be cut off at any time.
//!
//! A sector has a list of versions: everything that may be found in it if the power fails now.
//! A version is given (`write`), has ended (`wait`), and is safe once a flush that was sent after
//! its end has ended. It cannot be found any more once another version of the same sector is safe
//! that was given after this one had ended. All others can, whatever their order was.
//!
//! After a cut nobody knows which version a sector has until it is read for the first time. What
//! is never read is never asked for, so one run stands for all the disks that differ only there:
//! the store cannot do anything else on them, because it knows of a disk only what it has read.
const std = @import("std");
const Choices = @import("choices.zig").Choices;

pub const sector_size = 512;
pub const Sector = [sector_size]u8;

pub const Kind = enum {
    /// All sectors up to some point are there, none after it.
    in_order,
    /// Any sector that is not safe is there or not, whole.
    usual,
    /// As `usual`, and a sector that is not safe may also be half old and half new, or unreadable,
    /// if it was written together with others. The manual says it only for a write that had not
    /// ended; here it is so until the write is safe, which leaves more disks and none less.
    no_whole_writes,
    /// The same also for a write of one sector.
    no_whole_sectors,
    /// As `usual`, but a flush makes nothing safe.
    ignores_flushes,
};

pub const Error = error{
    OutOfRange,
    /// Only after a cut on a disk without whole sectors.
    Unreadable,
    /// The power has failed: `cut` comes next.
    PowerFailed,
    /// The store has broken a rule of the interface.
    StillUnderWay,
    ChangedBeforeWait,
    OutOfMemory,
    /// See `fails_in`.
    Failed,
};

pub const Operation = union(enum) {
    write: struct { sector: u32, content: u32, count: u32 },
    wait,
    flush,
};

pub const Counts = struct {
    reads: u64 = 0,
    sectors_read: u64 = 0,
    writes: u64 = 0,
    sectors_written: u64 = 0,
    waits: u64 = 0,
    flushes: u64 = 0,
};

const none = std.math.maxInt(u32);
pub const unreadable = none - 1;
pub const not_asked = none;
/// Number of possible disks. Exact up to 2^53.
pub const Number = f64;

const Version = struct {
    /// Index into `contents`.
    content: u32,
    /// Times of this disk. 0: from before the last cut, without any order among each other.
    given: u32 = 0,
    ended: u32 = 0,
    safe: bool = true,
    /// Found by the first cut, not written after it.
    from_first: bool = false,
    may_tear: bool = false,
    /// The version of the same sector that was given before this one.
    older: u32 = none,
};

/// Contents of sectors, shared by all disks that were copied from each other.
pub const Contents = std.ArrayList(Sector);

pub const Disk = struct {
    gpa: std.mem.Allocator,
    kind: Kind,
    contents: *Contents,
    newest: []u32,
    versions: std.ArrayList(Version) = .empty,
    time: u32 = 0,
    /// Versions before these have ended, or are safe.
    first_under_way: u32 = 0,
    first_unsafe: u32 = 0,
    counts: Counts = .{},
    log: ?*std.ArrayList(Operation) = null,
    choices: ?*Choices = null,
    /// How many more times the power may fail, each time just before a flush. The contents that
    /// are possible at an earlier place are possible there as well: only a flush takes any away.
    cuts_left: u32 = 0,
    /// Also before each write. To see that this adds nothing.
    cut_everywhere: bool = false,
    /// If asked for: which content a sector had after the first cut, or `not_asked`.
    decided: ?[]u32 = null,
    /// Off for a store that leaves out a wait on purpose.
    strict: bool = true,
    /// After so many more operations one fails, without having done anything. If it is a write, the
    /// next wait says so.
    fails_in: ?u32 = null,
    write_failed: bool = false,
    was_cut: bool = false,
    /// After the first cut: how many of the possible disks this one still stands for.
    stands_for: Number = 1,
    given: std.ArrayList(struct { from: []const u8, content: u32 }) = .empty,
    /// No version in the list is out of use, so a copy is a plain copy.
    tidy: bool = true,

    /// `contents` is empty or belongs to other disks as well; its first sector is zeros.
    pub fn init(gpa: std.mem.Allocator, kind: Kind, count: u32, contents: *Contents) !Disk {
        if (contents.items.len == 0) try contents.append(gpa, @splat(0));
        var disk: Disk = .{ .gpa = gpa, .kind = kind, .contents = contents, .newest = try gpa.alloc(u32, count) };
        try disk.versions.ensureTotalCapacity(gpa, count);
        for (disk.newest, 0..) |*newest, i| {
            newest.* = @intCast(i);
            disk.versions.appendAssumeCapacity(.{ .content = 0 });
        }
        disk.first_under_way = count;
        disk.first_unsafe = count;
        return disk;
    }

    pub fn deinit(d: *Disk) void {
        d.gpa.free(d.newest);
        d.versions.deinit(d.gpa);
        d.given.deinit(d.gpa);
    }

    /// Becomes the same as `other`, without the versions that cannot be found any more.
    pub fn copy(d: *Disk, other: *const Disk) !void {
        std.debug.assert(d.contents == other.contents and d.newest.len == other.newest.len);
        d.kind = other.kind;
        d.time = other.time;
        d.was_cut = other.was_cut;
        d.stands_for = other.stands_for;
        d.write_failed = other.write_failed;
        d.versions.clearRetainingCapacity();
        d.given.clearRetainingCapacity();
        d.tidy = true;
        if (other.tidy) {
            try d.versions.appendSlice(d.gpa, other.versions.items);
            @memcpy(d.newest, other.newest);
            d.first_under_way = other.first_under_way;
            d.first_unsafe = other.first_unsafe;
            return;
        }
        const place = try d.gpa.alloc(u32, other.versions.items.len);
        defer d.gpa.free(place);
        @memset(place, none);
        for (other.newest) |newest| {
            var v = newest;
            while (v != none) : (v = other.versions.items[v].older) place[v] = 0;
        }
        // Later ones stay behind earlier ones: the order in the list is the order in time.
        for (place, other.versions.items) |*new, version| {
            if (new.* == none) continue;
            new.* = @intCast(d.versions.items.len);
            try d.versions.append(d.gpa, version);
        }
        for (d.versions.items) |*version| {
            if (version.older != none) version.older = place[version.older];
        }
        for (d.newest, other.newest) |*to, from| to.* = place[from];
        const all_safe = other.first_unsafe == other.versions.items.len;
        d.first_under_way = if (all_safe) @intCast(d.versions.items.len) else 0;
        d.first_unsafe = d.first_under_way;
    }

    pub fn sectors(d: *const Disk) u64 {
        return d.newest.len;
    }

    fn range(d: *const Disk, sector: u64, bytes: usize) Error!u32 {
        if (bytes == 0 or bytes % sector_size != 0) return error.OutOfRange;
        if (sector > d.newest.len or bytes / sector_size > d.newest.len - sector) return error.OutOfRange;
        return @intCast(sector);
    }

    pub fn read(d: *Disk, sector: u64, into: []align(4) u8) Error!void {
        const first = try d.range(sector, into.len);
        try d.fail();
        d.counts.reads += 1;
        d.counts.sectors_read += into.len / sector_size;
        for (0..into.len / sector_size) |i| {
            const content = try d.find(first + @as(u32, @intCast(i)));
            if (content == unreadable) return error.Unreadable;
            @memcpy(into[i * sector_size ..][0..sector_size], &d.contents.items[content]);
        }
    }

    /// The content that a read returns now.
    fn find(d: *Disk, sector: u32) Error!u32 {
        const newest = d.versions.items[d.newest[sector]];
        if (d.strict and newest.ended == none) return error.StillUnderWay;
        if (!d.isOpen(sector)) return newest.content;
        // The first look at this sector after a cut: from now on it is this one.
        d.tidy = false;
        const whole = d.length(sector);
        const count = whole + d.extra(sector);
        const chosen = d.choices.?.content(count);
        const first = d.countFromFirst(sector);
        if (first == whole)
            d.stands_for /= @floatFromInt(count)
        else if (chosen < first)
            d.stands_for /= @floatFromInt(first);
        if (chosen < whole) {
            d.newest[sector] = d.at(sector, chosen);
        } else {
            const content = if (chosen == whole) unreadable else mixed: {
                // The first half from one version, the second from another one.
                const pair = chosen - whole - 1;
                const one = pair / (whole - 1);
                const other = pair % (whole - 1);
                break :mixed try d.mix(d.contentAt(sector, one), d.contentAt(sector, other + @intFromBool(other >= one)));
            };
            d.versions.items[d.newest[sector]].content = content;
        }
        const version = &d.versions.items[d.newest[sector]];
        version.older = none;
        if (d.decided) |decided| if (version.from_first) {
            decided[sector] = version.content;
        };
        return version.content;
    }

    /// The store looks through these sectors only for a number above `limit`. Those that have none
    /// in any of the contents that are possible need not be decided, and are not read. Without this
    /// nearly every disk would need a run of its own, because a repair looks at all of the journal.
    pub fn nextStretch(d: *const Disk, first: u32, count: u32, limit: u64, s: anytype, numberIn: anytype) @TypeOf(s.*).Stretch {
        for (first..first + count) |sector| {
            if (d.isOpen(@intCast(sector))) break;
        } else return .{ .count = count };
        var without: u32 = 0;
        while (without < count and !d.mayBeAbove(first + without, limit, s, numberIn)) without += 1;
        return if (without > 0) .{ .count = without, .matters = false } else .{ .count = 1 };
    }

    /// Nobody has looked at it since a cut that left more than one content possible.
    fn isOpen(d: *const Disk, sector: u32) bool {
        const newest = d.versions.items[d.newest[sector]];
        return newest.older != none and newest.given == 0;
    }

    fn mayBeAbove(d: *const Disk, sector: u32, limit: u64, s: anytype, numberIn: anytype) bool {
        const whole = if (d.isOpen(sector)) d.length(sector) else 1;
        const mixed = whole > 1 and d.extra(sector) > 0;
        // The first half of one and the second half of another, or of the same.
        for (0..whole) |one| for (0..whole) |other| {
            if (one != other and !mixed) continue;
            const from, const to = if (whole > 1)
                .{ d.contentAt(sector, @intCast(one)), d.contentAt(sector, @intCast(other)) }
            else
                .{ d.contentOf(sector), d.contentOf(sector) };
            if (from == unreadable or to == unreadable) continue;
            var bytes: Sector align(8) = d.contents.items[from];
            bytes[sector_size / 2 ..].* = d.contents.items[to][sector_size / 2 ..].*;
            if (numberIn(s, &bytes) > limit) return true;
        };
        return false;
    }

    /// Contents a sector may have beside the whole versions of it.
    fn extra(d: *const Disk, sector: u32) u32 {
        const newest = d.versions.items[d.newest[sector]];
        if (newest.older == none) return 0;
        var v = d.newest[sector];
        const whole = d.length(sector);
        while (v != none) : (v = d.versions.items[v].older) if (d.versions.items[v].may_tear) return 1 + whole * (whole - 1);
        return 0;
    }

    fn mix(d: *Disk, first: u32, second: u32) !u32 {
        // An old half may come from a sector that was already unreadable after an earlier cut.
        if (first == unreadable or second == unreadable) return unreadable;
        var content = d.contents.items[first];
        content[sector_size / 2 ..].* = d.contents.items[second][sector_size / 2 ..].*;
        try d.contents.append(d.gpa, content);
        return @intCast(d.contents.items.len - 1);
    }

    fn length(d: *const Disk, sector: u32) u32 {
        var count: u32 = 0;
        var v = d.newest[sector];
        while (v != none) : (v = d.versions.items[v].older) count += 1;
        return count;
    }

    fn countFromFirst(d: *const Disk, sector: u32) u32 {
        var count: u32 = 0;
        var v = d.newest[sector];
        while (v != none) : (v = d.versions.items[v].older) count += @intFromBool(d.versions.items[v].from_first);
        return count;
    }

    /// The version with this number, from 0 for the oldest.
    fn at(d: *const Disk, sector: u32, number: u32) u32 {
        var v = d.newest[sector];
        for (0..d.length(sector) - 1 - number) |_| v = d.versions.items[v].older;
        return v;
    }

    fn contentAt(d: *const Disk, sector: u32, number: u32) u32 {
        return d.versions.items[d.at(sector, number)].content;
    }

    pub fn write(d: *Disk, sector: u64, from: []align(4) const u8) Error!void {
        const first = try d.range(sector, from.len);
        d.fail() catch {
            d.write_failed = true;
            return;
        };
        if (d.cut_everywhere) try d.maybeFail();
        const content: u32 = @intCast(d.contents.items.len);
        for (0..from.len / sector_size) |i|
            try d.contents.append(d.gpa, from[i * sector_size ..][0..sector_size].*);
        if (d.strict) try d.given.append(d.gpa, .{ .from = from, .content = content });
        try d.repeat(.{ .write = .{ .sector = first, .content = content, .count = @intCast(from.len / sector_size) } });
    }

    pub fn wait(d: *Disk) Error!void {
        try d.fail();
        for (d.given.items) |given| {
            for (0..given.from.len / sector_size) |i| {
                if (!std.mem.eql(u8, given.from[i * sector_size ..][0..sector_size], &d.contents.items[given.content + i]))
                    return error.ChangedBeforeWait;
            }
        }
        d.given.clearRetainingCapacity();
        try d.repeat(.wait);
        if (!d.write_failed) return;
        d.write_failed = false;
        return error.Failed;
    }

    pub fn flush(d: *Disk) Error!void {
        try d.fail();
        try d.maybeFail();
        try d.repeat(.flush);
    }

    fn fail(d: *Disk) Error!void {
        const left = d.fails_in orelse return;
        d.fails_in = if (left == 0) null else left - 1;
        if (left == 0) return error.Failed;
    }

    pub fn maybeFail(d: *Disk) Error!void {
        if (d.cuts_left == 0 or !d.choices.?.cutHere()) return;
        d.cuts_left -= 1;
        return error.PowerFailed;
    }

    /// Carries out an operation, also one from the list of another disk with the same contents.
    pub fn repeat(d: *Disk, operation: Operation) Error!void {
        if (d.log) |log| try log.append(d.gpa, operation);
        d.tidy = false;
        d.time += 1;
        const all = &d.versions;
        switch (operation) {
            .write => |write_| {
                d.counts.writes += 1;
                d.counts.sectors_written += write_.count;
                for (0..write_.count) |i| {
                    const newest = &d.newest[write_.sector + i];
                    if (d.strict and all.items[newest.*].ended == none) return error.StillUnderWay;
                    try all.append(d.gpa, .{
                        .content = write_.content + @as(u32, @intCast(i)),
                        .given = d.time,
                        .ended = none,
                        .safe = false,
                        .may_tear = d.kind == .no_whole_sectors or d.kind == .no_whole_writes and write_.count > 1,
                        .older = newest.*,
                    });
                    newest.* = @intCast(all.items.len - 1);
                }
            },
            .wait => {
                d.counts.waits += 1;
                for (all.items[d.first_under_way..]) |*version| {
                    if (version.ended == none) version.ended = d.time;
                }
                d.first_under_way = @intCast(all.items.len);
            },
            .flush => {
                d.counts.flushes += 1;
                if (d.kind == .ignores_flushes) return;
                const first = d.first_unsafe;
                for (all.items[first..]) |*version| {
                    if (version.ended == none) continue;
                    version.safe = true;
                    version.may_tear = false;
                }
                for (d.newest) |newest| {
                    if (newest >= first and all.items[newest].older != none) d.forget(newest);
                }
                d.first_unsafe = d.first_under_way;
            },
        }
    }

    /// Takes out what cannot be found any more because a later version is safe.
    fn forget(d: *Disk, newest: u32) void {
        const all = d.versions.items;
        var safe_since: u32 = 0;
        var v = newest;
        while (v != none) : (v = all[v].older) {
            if (all[v].safe) safe_since = @max(safe_since, all[v].given);
        }
        // The newest one stays in any case: nothing was given after it.
        v = newest;
        while (all[v].older != none) {
            const older = all[v].older;
            if (all[older].ended < safe_since) all[v].older = all[older].older else v = older;
        }
    }

    /// The power fails, and comes back.
    pub fn cut(d: *Disk) void {
        const all = d.versions.items;
        d.tidy = false;
        if (d.kind == .in_order) {
            const unsafe = d.unsafeCount();
            // A disk where nothing is open has nothing to ask.
            var left = if (unsafe == 0) 0 else d.choices.?.content(unsafe + 1);
            for (all) |*version| {
                if (version.safe) continue;
                if (left == 0) version.content = none else left -= 1;
            }
            for (d.newest) |*newest| {
                while (all[newest.*].content == none) newest.* = all[newest.*].older;
                all[newest.*].older = none;
            }
        }
        for (d.newest) |newest| d.withoutDoubles(newest);
        for (all) |*version| {
            version.given = 0;
            version.ended = 0;
            version.safe = true;
            if (!d.was_cut) version.from_first = true;
        }
        d.was_cut = true;
        d.time = 0;
        d.first_under_way = @intCast(all.len);
        d.first_unsafe = @intCast(all.len);
        d.given.clearRetainingCapacity();
        d.write_failed = false;
    }

    /// Two versions with the same bytes are the same disk.
    fn withoutDoubles(d: *Disk, newest: u32) void {
        const all = d.versions.items;
        var v = newest;
        while (v != none) : (v = all[v].older) {
            var before = v;
            while (all[before].older != none) {
                const older = all[before].older;
                if (d.same(all[v].content, all[older].content))
                    all[before].older = all[older].older
                else
                    before = older;
            }
        }
    }

    fn same(d: *const Disk, one: u32, other: u32) bool {
        if (one == other) return true;
        if (one == unreadable or other == unreadable) return false;
        return std.mem.eql(u8, &d.contents.items[one], &d.contents.items[other]);
    }

    /// Of a sector where nothing is open.
    pub fn contentOf(d: *const Disk, sector: u32) u32 {
        return d.versions.items[d.newest[sector]].content;
    }

    /// After a cut: makes a sector have this content.
    pub fn decide(d: *Disk, sector: u32, content: u32) void {
        d.tidy = false;
        const version = &d.versions.items[d.newest[sector]];
        version.content = content;
        version.older = none;
    }

    /// Decides now what this sector has.
    pub fn ask(d: *Disk, sector: u32) void {
        _ = d.find(sector) catch {};
    }

    pub fn unsafeCount(d: *const Disk) u32 {
        var count: u32 = 0;
        for (d.versions.items) |version| count += @intFromBool(!version.safe);
        return count;
    }

    /// After a cut: how many different disks there can be, as far as nobody has looked yet.
    pub fn possible(d: *const Disk) Number {
        var number: Number = 1;
        for (d.newest, 0..) |newest, sector| {
            if (d.versions.items[newest].older == none) continue;
            number *= @floatFromInt(d.length(@intCast(sector)) + d.extra(@intCast(sector)));
        }
        return number;
    }
};
