// SPDX-License-Identifier: GPL-2.0-or-later
//! What the ways have in common, without any cut: limits, full disks, changes of nothing, and what
//! happens when the disk reports an error.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const Choices = @import("choices.zig").Choices;
const model = @import("disk.zig");
const Disk = model.Disk;
const Store = store.Store(Disk);
const Shape = store.Shape;
const Way = store.Way;
const testing = std.testing;

const ways = std.enums.values(Way);

/// A disk with a store on it, and the memory for it.
const Bench = struct {
    arena: std.heap.ArenaAllocator,
    disk: Disk,
    memory: []align(8) u8,

    fn init(bench: *Bench, shape: Shape) !void {
        bench.arena = .init(testing.allocator);
        errdefer bench.arena.deinit();
        const gpa = bench.arena.allocator();
        const contents = try gpa.create(model.Contents);
        contents.* = .empty;
        bench.disk = try .init(gpa, .usual, @intCast(store.sectorsNeeded(shape)), contents);
        bench.memory = try gpa.alignedAlloc(u8, .@"8", store.memoryNeeded(shape));
        try store.format(&bench.disk, shape, bench.memory);
    }

    fn deinit(bench: *Bench) void {
        bench.arena.deinit();
    }

    fn open(bench: *Bench) !Store {
        return .open(&bench.disk, bench.memory);
    }

    /// Without a cut, so that nothing is open. The memory holds nothing of the store before.
    fn openAgain(bench: *Bench) !Store {
        try bench.disk.wait();
        @memset(bench.memory, 0xaa);
        const s = try bench.open();
        try testing.expect(!s.lost);
        return s;
    }
};

fn shapeOf(way: Way) Shape {
    // The log needs room to move what is still in use.
    return .{ .way = way, .block_sectors = 1, .files = 8, .blocks = if (way == .append) 160 else 60, .journal = 64, .id = 7 };
}

fn replace(file: u32, content: []const u8) store.Change {
    return .{ .file = file, .what = .{ .replace = content } };
}

fn write(file: u32, at: u32, content: []const u8) store.Change {
    return .{ .file = file, .what = .{ .write = .{ .at = at, .content = content } } };
}

fn expectFile(s: *Store, file: u32, content: ?[]const u8) !void {
    const size = try s.size(file);
    const want = content orelse return testing.expectEqual(null, size);
    try testing.expectEqual(want.len, size.?);
    var buffer: [store.file_blocks * 8 * 512 + 1]u8 = undefined;
    // More is asked for than there is.
    try testing.expectEqual(want.len, try s.read(file, 0, buffer[0 .. want.len + 1]));
    try testing.expectEqualSlices(u8, want, buffer[0..want.len]);
}

test "random changes give what an array gives" {
    for (ways) |way| for ([_]u32{ 1, 4 }) |block_sectors| {
        errdefer std.debug.print("{t}, blocks of {d} sectors\n", .{ way, block_sectors });
        var shape = shapeOf(way);
        shape.block_sectors = block_sectors;
        shape.journal *= block_sectors;
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        const block_size = shape.blockSize();
        const most = 5 * block_size;

        const gpa = bench.arena.allocator();
        var files: [8]?[]u8 = @splat(null);
        const memory = try gpa.alloc([5 * 4 * 512]u8, files.len);
        const content = try gpa.alloc(u8, most);
        var prng: std.Random.DefaultPrng = .init(@backingInt(way));
        const random = prng.random();
        var s = try bench.open();
        for (1..400) |version| {
            const file = random.uintLessThan(u32, files.len);
            const old: []u8 = files[file] orelse memory[file][0..0];
            const at = if (random.boolean()) 0 else random.uintAtMost(u32, @intCast(old.len));
            const length = random.uintAtMost(u32, most - at);
            changes.fill(content[0..length], file, @intCast(version), at);
            switch (random.uintLessThan(u8, 8)) {
                0 => if (files[file] == null) {
                    try testing.expectError(error.NoSuchFile, s.change(&.{.{ .file = file, .what = .remove }}));
                } else {
                    try s.change(&.{.{ .file = file, .what = .remove }});
                    files[file] = null;
                },
                1...4 => if (files[file] == null) {
                    try testing.expectError(error.NoSuchFile, s.change(&.{write(file, at, content[0..length])}));
                } else {
                    try s.change(&.{write(file, at, content[0..length])});
                    @memcpy(memory[file][at..][0..length], content[0..length]);
                    files[file] = memory[file][0..@max(old.len, at + length)];
                },
                else => {
                    try s.change(&.{replace(file, content[0..length])});
                    @memcpy(memory[file][0..length], content[0..length]);
                    files[file] = memory[file][0..length];
                },
            }
            if (random.uintLessThan(u8, 3) == 0) try s.confirm();
            if (random.uintLessThan(u8, 16) == 0) {
                try s.confirm();
                s = try bench.openAgain();
            }
            for (files, 0..) |want, i| try expectFile(&s, @intCast(i), want);
        }
    };
}

test "a change of nothing" {
    for (ways) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var bench: Bench = undefined;
        try bench.init(shapeOf(way));
        defer bench.deinit();
        var s = try bench.open();
        const before = bench.disk.counts;
        try s.confirm();
        try s.change(&.{});
        try s.confirm();
        try testing.expectError(error.NoSuchFile, s.change(&.{write(0, 0, "")}));
        try testing.expectEqual(before, bench.disk.counts);

        // An empty file is a file.
        try s.change(&.{replace(0, "")});
        try s.confirm();
        try expectFile(&s, 0, "");
        const with_file = bench.disk.counts;
        try s.change(&.{write(0, 0, "")});
        try s.confirm();
        try testing.expectEqual(with_file, bench.disk.counts);

        s = try bench.openAgain();
        try expectFile(&s, 0, "");
        try expectFile(&s, 1, null);
        try testing.expectError(error.NoSuchFile, s.read(1, 0, bench.memory[0..0]));
        try testing.expectError(error.OutOfRange, s.read(0, 1, bench.memory[0..0]));
        try s.change(&.{write(0, 0, "a")});
        try s.change(&.{replace(1, "b")});
        try s.change(&.{replace(1, "")});
        try s.confirm();
        s = try bench.openAgain();
        try expectFile(&s, 0, "a");
        try expectFile(&s, 1, "");
    }
}

test "what cannot be done changes nothing" {
    for (ways) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var bench: Bench = undefined;
        try bench.init(shapeOf(way));
        defer bench.deinit();
        var s = try bench.open();
        const large: [store.file_blocks * 512 + 1]u8 = @splat('x');
        try s.change(&.{replace(0, "old")});
        try s.confirm();
        const before = bench.disk.counts;
        try testing.expectError(error.TooLarge, s.change(&.{replace(1, &large)}));
        try testing.expectError(error.TooLarge, s.change(&.{ replace(1, "new"), write(0, 3, large[2..]) }));
        try testing.expectError(error.OutOfRange, s.change(&.{ replace(1, "new"), write(0, 4, "y") }));
        try testing.expectError(error.NoSuchFile, s.change(&.{ replace(1, "new"), write(2, 0, "y") }));
        try testing.expectError(error.NoSuchFile, s.change(&.{replace(8, "new")}));
        try testing.expectError(error.NoSuchFile, s.change(&.{replace(std.math.maxInt(u32), "new")}));
        try testing.expectError(error.SameFile, s.change(&.{ replace(1, "new"), replace(1, "y") }));
        try testing.expectError(error.TooMany, s.change(&.{ replace(1, "new"), replace(2, "y"), replace(3, "z") }));
        try s.confirm();
        try testing.expectEqual(before, bench.disk.counts);
        try expectFile(&s, 0, "old");
        for (1..8) |file| try expectFile(&s, @intCast(file), null);
        // The largest that is allowed.
        try s.change(&.{replace(1, large[1..])});
        try s.confirm();
        s = try bench.openAgain();
        try expectFile(&s, 1, large[1..]);
    }
}

test "a full disk" {
    for (ways) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var bench: Bench = undefined;
        try bench.init(shapeOf(way));
        defer bench.deinit();
        var s = try bench.open();
        var content: [512]u8 = undefined;
        // Three times, so that what is lost by filling and emptying would show.
        var fitted: ?u32 = null;
        for (0..3) |round| {
            var size: [8]u32 = @splat(0);
            for (0..8) |file| try s.change(&.{replace(@intCast(file), "")});
            var blocks: u32 = 0;
            while (true) {
                const file = blocks % 8;
                changes.fill(&content, file, 1, size[file]);
                s.change(&.{write(file, size[file], &content)}) catch |err| {
                    if (err != error.Full) return err;
                    break;
                };
                size[file] += 512;
                blocks += 1;
            }
            if (fitted == null) fitted = blocks;
            try testing.expectEqual(fitted.?, blocks);
            try testing.expect(blocks >= 8);
            // The disk is full, and everything is still there and can be read, also later.
            if (round == 1) try s.confirm();
            if (round == 1) s = try bench.openAgain();
            var whole: [8][store.file_blocks * 512]u8 = undefined;
            for (&whole, size, 0..) |*bytes, length, file| changes.fill(bytes[0..length], @intCast(file), 1, 0);
            for ([_]bool{ true, false }) |again| for (0..8) |file| {
                try expectFile(&s, @intCast(file), whole[file][0..size[file]]);
                if (!again) continue;
                // Two files once more as they are: refused if there is no room for both of each. Looking
                // for room has to end.
                const other = (file + 1) % 8;
                bench.disk.fails_in = 10_000;
                s.change(&.{ replace(@intCast(file), whole[file][0..size[file]]), replace(@intCast(other), whole[other][0..size[other]]) }) catch |err|
                    if (err != error.Full) return err;
                bench.disk.fails_in = null;
            };
            // A file can always be removed, and then there is room for another change.
            try s.change(&.{.{ .file = 3, .what = .remove }});
            try s.confirm();
            try s.change(&.{replace(5, "small")});
            for ([_]u32{ 0, 1, 2, 4, 5, 6, 7 }) |file| try s.change(&.{.{ .file = file, .what = .remove }});
            try s.confirm();
        }
    }
}

test "a file that needs all blocks" {
    for (ways) |way| {
        if (way == .append) continue;
        errdefer std.debug.print("{t}\n", .{way});
        var shape = shapeOf(way);
        shape.blocks = 5;
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        var content: [6 * 512]u8 = undefined;
        changes.fill(&content, 0, 1, 0);
        try testing.expectError(error.Full, s.change(&.{replace(0, &content)}));
        try s.change(&.{replace(0, content[0 .. 5 * 512])});
        try s.confirm();
        try testing.expectError(error.Full, s.change(&.{replace(1, "x")}));
        // The same file once more: only where its own blocks can be written over.
        changes.fill(&content, 0, 2, 0);
        const again = s.change(&.{replace(0, content[0 .. 5 * 512])});
        switch (way) {
            .in_place, .in_place_sum, .journal, .journal_sum, .journal_entries_over => try again,
            else => {
                try testing.expectError(error.Full, again);
                changes.fill(&content, 0, 1, 0);
            },
        }
        try s.confirm();
        s = try bench.openAgain();
        try expectFile(&s, 0, content[0 .. 5 * 512]);
        try expectFile(&s, 1, null);
        try s.change(&.{.{ .file = 0, .what = .remove }});
        try s.confirm();
        try s.change(&.{replace(1, content[0 .. 5 * 512])});
        try s.confirm();
        s = try bench.openAgain();
        try expectFile(&s, 1, content[0 .. 5 * 512]);
    }
}

test "shapes that are none" {
    var bench: Bench = undefined;
    try bench.init(shapeOf(.in_place));
    defer bench.deinit();
    const good = shapeOf(.in_place);
    for ([_]struct { []const u8, u32 }{
        .{ "block_sectors", 0 }, .{ "block_sectors", 3 },            .{ "block_sectors", 16 },
        .{ "files", 0 },         .{ "files", store.most_files + 1 }, .{ "blocks", 0 },
        .{ "blocks", 1 << 30 },
    }) |wrong| {
        var shape = good;
        inline for (.{ "block_sectors", "files", "blocks" }) |name| {
            if (std.mem.eql(u8, wrong[0], name)) @field(shape, name) = wrong[1];
        }
        try testing.expectError(error.BadShape, store.format(&bench.disk, shape, bench.memory));
    }
    var larger = good;
    larger.blocks += 1;
    try testing.expectError(error.DiskTooSmall, store.format(&bench.disk, larger, bench.memory));
    try testing.expectError(error.MemoryTooSmall, store.format(&bench.disk, good, bench.memory[0 .. bench.memory.len - 8]));
    try testing.expectError(error.MemoryTooSmall, Store.open(&bench.disk, bench.memory[0 .. bench.memory.len - 8]));
    try testing.expectError(error.MemoryTooSmall, Store.open(&bench.disk, bench.memory[0..0]));
    _ = try bench.open();

    // A sector 0 that is not one.
    var sector: model.Sector align(8) = undefined;
    try bench.disk.read(0, &sector);
    for (0..40) |at| {
        sector[at] ^= 0x10;
        try bench.disk.write(0, &sector);
        try bench.disk.wait();
        try testing.expectError(error.NoStore, bench.open());
        sector[at] ^= 0x10;
    }
}

test "after an error of the disk nothing more is written" {
    for (ways) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        // The operation with this number fails, and none after it.
        for (0..20) |fails| {
            var bench: Bench = undefined;
            try bench.init(shapeOf(way));
            defer bench.deinit();
            var s = try bench.open();
            try s.change(&.{replace(0, "old")});
            try s.confirm();
            bench.disk.fails_in = @intCast(fails);
            const result = both: {
                s.change(&.{replace(0, "new")}) catch |err| break :both err;
                s.confirm() catch |err| break :both err;
            };
            if (bench.disk.fails_in != null) {
                // There were less operations than that.
                try result;
                break;
            }
            try testing.expectError(error.Failed, result);
            const before = bench.disk.counts;
            try testing.expectError(error.Broken, s.change(&.{replace(1, "x")}));
            try testing.expectError(error.Broken, s.confirm());
            try testing.expectEqual(before, bench.disk.counts);
            // Writes that were given before the error are still under way, from this same memory.
            s = try bench.open();
            // Nobody knows which one, but it has to work again.
            try testing.expect(try s.size(0) == 3 or way == .in_place or way == .in_place_sum);
            try s.change(&.{replace(0, "newer")});
            try s.confirm();
            s = try bench.openAgain();
            try expectFile(&s, 0, "newer");
        } else return error.NeverSucceeded;
    }
}

test "a journal that fills up in the middle of a group" {
    for (ways) |way| {
        if (!store.hasJournal(way)) continue;
        errdefer std.debug.print("{t}\n", .{way});
        var shape = shapeOf(way);
        shape.files = 40;
        shape.journal = 14;
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        var content: [40][512]u8 = undefined;
        for (0..3) |round| {
            // Each of these is small enough, all of them together are not.
            for (&content, 0..) |*one, file| {
                changes.fill(one, @intCast(file), @intCast(1 + round), 0);
                try s.change(&.{replace(@intCast(file), one)});
                for (content[0 .. file + 1], 0..) |*earlier, i| try expectFile(&s, @intCast(i), earlier);
            }
            try s.confirm();
            s = try bench.openAgain();
            for (&content, 0..) |*one, file| try expectFile(&s, @intCast(file), one);
        }
        // A change that needs more than the whole journal.
        if (way == .journal or way == .journal_sum) {
            var large: [11 * 512]u8 = undefined;
            changes.fill(&large, 0, 9, 0);
            try testing.expectError(error.TooLarge, s.change(&.{replace(0, large[0 .. 11 * 512])}));
            try expectFile(&s, 0, &content[0]);
            try s.change(&.{replace(0, large[0 .. 10 * 512])});
            try s.confirm();
            s = try bench.openAgain();
            try expectFile(&s, 0, large[0 .. 10 * 512]);
        }
    }
}

test "a new store in the place of an older one" {
    for (ways) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var shape = shapeOf(way);
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        var content: [700]u8 = undefined;
        for (0..12) |n| {
            changes.fill(&content, @intCast(n % 5), @intCast(1 + n), 0);
            try s.change(&.{replace(@intCast(n % 5), &content)});
            try s.confirm();
        }
        shape.id += 1;
        try store.format(&bench.disk, shape, bench.memory);
        // Each start uses other numbers, and none of them may find anything of the older store.
        for (0..14) |_| {
            s = try bench.openAgain();
            for (0..8) |file| try expectFile(&s, @intCast(file), null);
        }
        try s.change(&.{replace(2, "new")});
        try s.confirm();
        for (0..14) |_| {
            s = try bench.openAgain();
            for (0..8) |file| try expectFile(&s, @intCast(file), if (file == 2) "new" else null);
        }
    }
}

test "the older root after a start" {
    for ([_]Way{ .both_roots, .both_roots_sum }) |way| for (2..8) |before| {
        errdefer std.debug.print("{t}, {d} groups before the start\n", .{ way, before });
        var shape = shapeOf(way);
        // So few that the blocks of an older group are the next ones to be used.
        shape.blocks = 8;
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        var content: [700]u8 = undefined;
        for (1..before + 1) |version| {
            changes.fill(&content, 0, @intCast(version), 0);
            try s.change(&.{replace(0, &content)});
            try s.confirm();
        }
        s = try bench.openAgain();
        // By the numbers of their groups, wherever they are.
        var newer: ?u32 = null;
        var older: ?u32 = null;
        for (@intCast(s.places.start)..@intCast(s.places.table)) |sector| {
            const bytes: model.Sector align(8) = bench.disk.contents.items[bench.disk.contentOf(@intCast(sector))];
            const root: *const store.on_disk.Root = @ptrCast(&bytes);
            if (root.magic != store.on_disk.Root.right_magic) continue;
            if (root.number == before) newer = @intCast(sector) else older = @intCast(sector);
        }
        if (newer == null or older == null) return error.RootIsMissing;
        const was = bench.disk.contentOf(older.?);
        changes.fill(&content, 0, @intCast(before + 1), 0);
        try s.change(&.{replace(0, &content)});
        try s.confirm();
        // A cut just before the new root, and the newer one of the other two cannot be read.
        bench.disk.cut();
        bench.disk.decide(older.?, was);
        bench.disk.decide(newer.?, model.unreadable);
        s = try bench.open();
        changes.fill(&content, 0, @intCast(before - 1), 0);
        try expectFile(&s, 0, &content);
    };
}

test "a cut while a store is made" {
    for (ways) |way| for ([_]model.Kind{ .usual, .no_whole_writes }) |kind| {
        errdefer std.debug.print("{t} {t}\n", .{ way, kind });
        var shape = shapeOf(way);
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        const gpa = bench.arena.allocator();
        var s = try bench.open();
        try s.change(&.{replace(1, "old")});
        try s.confirm();
        shape.id += 1;
        bench.disk.kind = kind;
        var results: [3]u32 = @splat(0);
        var disk: Disk = try .init(gpa, kind, @intCast(bench.disk.sectors()), bench.disk.contents);
        for (0..100) |fails| {
            try disk.copy(&bench.disk);
            disk.strict = true;
            disk.fails_in = @intCast(fails);
            const result = store.format(&disk, shape, bench.memory);
            const ended = disk.fails_in != null;
            disk.fails_in = null;
            if (ended) {
                try result;
            } else try testing.expectError(error.Failed, result);
            var cut: Disk = try .init(gpa, kind, @intCast(disk.sectors()), disk.contents);
            for (0..20) |seed| {
                var choices: Choices = .init(.{ .random = .{ .seed = seed, .runs = 1 } });
                try cut.copy(&disk);
                cut.choices = &choices;
                cut.cut();
                var again = Store.open(&cut, bench.memory) catch |err| {
                    try testing.expect(!ended and (err == error.NoStore or err == error.Unreadable));
                    results[0] += 1;
                    continue;
                };
                const is_old = again.shape.id != shape.id;
                results[if (is_old) 1 else 2] += 1;
                try testing.expect(!ended or !is_old);
                for (0..8) |file| try expectFile(&again, @intCast(file), if (is_old and file == 1) "old" else null);
            }
            if (ended) break;
        } else return error.NeverEnds;
        for (results) |count| try testing.expect(count > 0);
    };
}

test "an end where the next group would begin" {
    for (ways) |way| {
        if (!store.hasJournal(way)) continue;
        errdefer std.debug.print("{t}\n", .{way});
        const shape = shapeOf(way);
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        try s.change(&.{replace(0, "content")});
        try s.confirm();
        var sector: model.Sector align(8) = @splat(0);
        const end: *store.on_disk.Header = @ptrCast(&sector);
        end.* = .{ .id = shape.id, .number = s.number, .kind = .end };
        try bench.disk.write(s.places.ring + s.ring.head, &sector);
        s = try bench.openAgain();
        try expectFile(&s, 0, "content");
        try s.change(&.{replace(0, "new")});
        try s.confirm();
        s = try bench.openAgain();
        try expectFile(&s, 0, "new");
    }
}

test "one bit in the start sector" {
    for ([_]Way{ .journal_sum, .journal_entries_sum, .append }) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        const shape = shapeOf(way);
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        try s.change(&.{replace(0, "content")});
        try s.confirm();
        const start = shape.places().start;
        var sector: model.Sector align(8) = undefined;
        try bench.disk.read(start, &sector);
        for (0..8 * sector.len) |bit| {
            errdefer std.debug.print("bit {d}\n", .{bit});
            sector[bit / 8] ^= @as(u8, 1) << @intCast(bit % 8);
            try bench.disk.write(start, &sector);
            try bench.disk.wait();
            try testing.expectError(error.NoStore, bench.open());
            sector[bit / 8] ^= @as(u8, 1) << @intCast(bit % 8);
        }
        try bench.disk.write(start, &sector);
        try bench.disk.wait();
        s = try bench.openAgain();
        try expectFile(&s, 0, "content");
    }
}

test "a sector that has changed" {
    for (ways) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        const all_sums = switch (way) {
            .journal_entries_sum, .copy_on_write_sum, .both_roots_sum, .append => true,
            else => false,
        };
        const shape = shapeOf(way);
        var bench: Bench = undefined;
        try bench.init(shape);
        defer bench.deinit();
        var s = try bench.open();
        var history: std.ArrayList([]const u8) = .empty;
        const gpa = bench.arena.allocator();
        for (0..14) |n| {
            const content = try gpa.alloc(u8, 300 + 100 * n);
            changes.fill(content, 0, @intCast(1 + n), 0);
            try history.append(gpa, content);
            try s.change(&.{replace(0, content)});
            try s.confirm();
        }
        bench.disk.cut();
        var prng: std.Random.DefaultPrng = .init(5);
        const random = prng.random();
        var disk: Disk = try .init(gpa, .usual, @intCast(bench.disk.sectors()), bench.disk.contents);
        var choices: Choices = .init(.{ .few = .{ .from = .newest, .most = 0 } });
        var found_lost: u32 = 0;
        for (0..bench.disk.sectors()) |sector| for (0..15) |n| {
            try disk.copy(&bench.disk);
            disk.choices = &choices;
            // One bit, all bits of a word, nothing to read, or the content of one of the next
            // sectors: so the end of a group comes to where its header was.
            const beside = (sector + if (n > 10) n - 10 else 0) % bench.disk.sectors();
            var bytes = disk.contents.items[disk.contentOf(@intCast(beside))];
            const at = random.uintLessThan(u32, 512);
            if (n < 8) bytes[at] ^= @as(u8, 1) << random.int(u3) else if (n < 10) @memset(bytes[at & ~@as(u32, 3) ..][0..4], 0xff);
            try disk.contents.append(gpa, bytes);
            disk.decide(@intCast(sector), if (n == 10) model.unreadable else @intCast(disk.contents.items.len - 1));
            // Whatever comes out, the store has to go on running.
            s = Store.open(&disk, bench.memory) catch continue;
            var buffer: [store.file_blocks * 512]u8 = undefined;
            // No file: that is how it was before the first change.
            const size = s.size(0) catch continue orelse 0;
            if (size > 0) _ = s.read(0, 0, buffer[0..size]) catch continue;
            if (!all_sums) continue;
            const missing = for (0..history.items.len) |older| {
                const content = history.items[history.items.len - 1 - older];
                if (std.mem.eql(u8, content, buffer[0..size])) break older;
            } else if (size == 0) history.items.len else return error.WrongContent;
            if (s.places.ring_sectors == 0) continue;
            // Only of the last confirmation nothing on the disk can say that it is missing.
            errdefer std.debug.print("sector {d}: {d} missing\n", .{ sector, missing });
            if (missing > 1) try testing.expect(s.lost);
            if (!s.lost) continue;
            found_lost += 1;
            // What is left behind the missing part must not come back after the next change.
            const kept = if (missing == history.items.len) null else history.items[history.items.len - 1 - missing];
            try s.change(&.{replace(1, "new")});
            try s.confirm();
            s = try Store.open(&disk, bench.memory);
            try testing.expect(!s.lost);
            try expectFile(&s, 0, kept);
            try expectFile(&s, 1, "new");
        };
        try testing.expect(found_lost > 0 or !all_sums or s.places.ring_sectors == 0);
    }
}
