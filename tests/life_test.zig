// SPDX-License-Identifier: GPL-2.0-or-later
//! One store through many cuts, one after the other, on a disk that has hardly any room left.
//! tests/cuts.zig tries everything at a place, but always from a store that was never cut before;
//! here the cuts are random ones, but each comes on top of what all earlier ones have left.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const Choices = @import("choices.zig").Choices;
const model = @import("disk.zig");
const Disk = model.Disk;
const Store = store.Store(Disk);
const testing = std.testing;

const files = 8;
const most = 4 * 512;

/// What a file may be: as it was when it was confirmed last, and after each change since then.
const Moment = struct { number: u32, content: ?[]const u8 };

const Life = struct {
    arena: std.mem.Allocator,
    disk: *Disk,
    memory: []align(8) u8,
    random: std.Random,
    /// For each change since the last confirmation, and before them the confirmed state.
    moments: std.ArrayList([files]?[]const u8) = .empty,
    /// Changes of two files, by the index of the moment after them.
    pairs: std.ArrayList(struct { usize, u32, u32 }) = .empty,
    number: u32 = 0,
    confirmations: u32 = 0,
    opened: u32 = 0,

    fn untilCut(life: *Life) !noreturn {
        var s: Store = try .open(life.disk, life.memory);
        life.opened += 1;
        // A cut is not damage.
        try testing.expect(!s.lost);
        try life.check(&s);
        // Each cut comes after a few hundred calls of the disk. A store that refuses every change makes none.
        for (0..10_000) |_| {
            try life.change(&s);
            if (life.random.uintLessThan(u8, 3) != 0) continue;
            try s.confirm();
            life.confirmed();
            life.confirmations += 1;
        }
        return error.NothingCanBeChanged;
    }

    fn change(life: *Life, s: *Store) !void {
        const now = life.moments.items[life.moments.items.len - 1];
        life.number += 1;
        const first = life.random.uintLessThan(u32, files);
        const two = life.random.uintLessThan(u8, 4) == 0;
        var list: [2]store.Change = undefined;
        var after = now;
        for (list[0..if (two) 2 else 1], 0..) |*one, i| {
            const file = (first + @as(u32, @intCast(i)) * 3) % files;
            const old = now[file];
            const action = life.random.uintLessThan(u8, 8);
            if (old != null and action == 0) {
                one.* = .{ .file = file, .what = .remove };
                after[file] = null;
            } else if (old != null and action < 4) {
                const at = life.random.uintAtMost(u32, @intCast(old.?.len));
                const length = life.random.uintAtMost(u32, @min(most - at, 700));
                const new = try life.arena.alloc(u8, @max(old.?.len, at + length));
                @memcpy(new[0..old.?.len], old.?);
                changes.fill(new[at..][0..length], file, life.number, at);
                one.* = .{ .file = file, .what = .{ .write = .{ .at = at, .content = new[at..][0..length] } } };
                after[file] = new;
            } else {
                const new = try life.arena.alloc(u8, life.random.uintAtMost(u32, most));
                changes.fill(new, file, life.number, 0);
                one.* = .{ .file = file, .what = .{ .replace = new } };
                after[file] = new;
            }
        }
        // Before the call: a cut may come when all of it is on the disk.
        try life.moments.append(life.arena, after);
        if (two) try life.pairs.append(life.arena, .{ life.moments.items.len - 1, first, (first + 3) % files });
        s.change(list[0..if (two) 2 else 1]) catch |err| {
            if (err != error.Full and err != error.TooLarge) return err;
            _ = life.moments.pop();
            if (two) _ = life.pairs.pop();
        };
    }

    fn confirmed(life: *Life) void {
        life.moments.items[0] = life.moments.items[life.moments.items.len - 1];
        life.moments.shrinkRetainingCapacity(1);
        life.pairs.clearRetainingCapacity();
    }

    /// Compares after a cut, and goes on from what is there.
    fn check(life: *Life, s: *Store) !void {
        var found: [files]?[]const u8 = undefined;
        for (&found, 0..) |*content, file| {
            const size = try s.size(@intCast(file)) orelse {
                content.* = null;
                continue;
            };
            const bytes = try life.arena.alloc(u8, size);
            try testing.expectEqual(size, try s.read(@intCast(file), 0, bytes));
            content.* = bytes;
        }
        for (found, 0..) |content, file| {
            for (life.moments.items) |moment| {
                if (same(content, moment[file])) break;
            } else return error.NeverLikeThis;
        }
        switch (s.shape.way) {
            .new_place, .new_place_sum => {},
            else => {
                // All files change as one, whether they belong together or not.
                for (life.moments.items) |*moment| {
                    for (moment, found) |was, is| {
                        if (!same(was, is)) break;
                    } else break;
                } else return error.NotOneMoment;
            },
        }
        life.moments.items[0] = found;
        life.moments.shrinkRetainingCapacity(1);
        life.pairs.clearRetainingCapacity();
    }

    fn same(one: ?[]const u8, other: ?[]const u8) bool {
        if (one == null or other == null) return one == null and other == null;
        return std.mem.eql(u8, one.?, other.?);
    }
};

test "many cuts, one after the other" {
    for (std.enums.values(store.Way)) |way| {
        if (way == .in_place or way == .in_place_sum or way == .journal_entries_over) continue;
        for (0..6) |seed| {
            errdefer std.debug.print("{t}, seed {d}\n", .{ way, seed });
            // The least that lets a few files live: everything has to be used again all the time.
            const blocks: u32 = if (way == .append) 70 + 5 * @as(u32, @intCast(seed)) else 16;
            const shape: store.Shape = .{ .way = way, .block_sectors = 1, .files = files, .blocks = blocks, .journal = 14 + @as(u32, @intCast(seed)), .id = 3 };
            try live(shape, if (seed % 2 == 0) .usual else .no_whole_writes, seed);
        }
    }
}

fn live(shape: store.Shape, kind: model.Kind, seed: u64) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var contents: model.Contents = .empty;
    var disk: Disk = try .init(gpa, kind, @intCast(store.sectorsNeeded(shape)), &contents);
    var choices: Choices = .init(.{ .random = .{ .seed = seed, .runs = std.math.maxInt(u32) } });
    disk.choices = &choices;
    const memory = try gpa.alignedAlloc(u8, .@"8", store.memoryNeeded(shape));
    try store.format(&disk, shape, memory);
    var life: Life = .{ .arena = gpa, .disk = &disk, .memory = memory, .random = random };
    try life.moments.append(gpa, @splat(null));

    // Counted with the reads, and the log is read as a whole at each start. A start that takes more would
    // never come to its end.
    const far: u32 = if (shape.way == .append) 500 else 200;
    for (0..300) |_| {
        // Mostly in the changes, sometimes in the repair, sometimes in a repair after that.
        disk.fails_in = random.uintLessThan(u32, if (random.boolean()) far / 5 else far);
        life.untilCut() catch |err| if (err != error.Failed) return err;
        // Another part of the random disks for each cut.
        _ = choices.next();
        disk.fails_in = null;
        disk.cut();
        // Everything that is still open is decided by looking at it, or stays open.
        if (contents.items.len > 20_000) try tidy(gpa, &disk, &contents);
    }
    // Neither the disk was too full to do anything, nor were all cuts at the same place.
    try testing.expect(life.confirmations > 50 and life.opened > 100);
    try testing.expect(life.opened < 295);
}

/// Forgets the contents that no version has any more.
fn tidy(gpa: std.mem.Allocator, disk: *Disk, contents: *model.Contents) !void {
    var new: Disk = try .init(gpa, disk.kind, @intCast(disk.sectors()), contents);
    try new.copy(disk);
    var kept: model.Contents = .empty;
    try kept.append(gpa, @splat(0));
    for (new.versions.items) |*version| {
        if (version.content >= contents.items.len) continue;
        try kept.append(gpa, contents.items[version.content]);
        version.content = @intCast(kept.items.len - 1);
    }
    contents.* = kept;
    new.choices = disk.choices;
    new.kind = disk.kind;
    disk.* = new;
}
