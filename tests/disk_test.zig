// SPDX-License-Identifier: GPL-2.0-or-later
//! The model of the disk against lists of operations whose results were worked out by hand.
const std = @import("std");
const Choices = @import("choices.zig").Choices;
const model = @import("disk.zig");
const Disk = model.Disk;
const testing = std.testing;
const gpa = testing.allocator;

/// One letter for each sector: what it is filled with, "." for never written, "!" for unreadable,
/// "[ab]" for one that is a in the first half and b in the second.
fn look(disk: *Disk, into: *std.ArrayList(u8)) !void {
    for (0..disk.sectors()) |sector| {
        var content: model.Sector align(4) = undefined;
        disk.read(sector, &content) catch |err| switch (err) {
            error.Unreadable => {
                try into.append(gpa, '!');
                continue;
            },
            else => return err,
        };
        const first = content[0];
        const second = content[model.sector_size - 1];
        if (first == second) try into.append(gpa, letter(first)) else try into.print(gpa, "[{c}{c}]", .{ letter(first), letter(second) });
    }
}

fn letter(byte: u8) u8 {
    return if (byte == 0) '.' else byte;
}

/// "0=a" writes the letter a to sector 0, "1=bc" writes b and c to sectors 1 and 2 at once,
/// "?2" reads sector 2, "cut" cuts the power off and on again.
fn play(disk: *Disk, operations: []const u8) !void {
    var words = std.mem.tokenizeScalar(u8, operations, ' ');
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "wait")) {
            try disk.wait();
        } else if (std.mem.eql(u8, word, "flush")) {
            try disk.flush();
        } else if (std.mem.eql(u8, word, "cut")) {
            disk.cut();
        } else if (word[0] == '?') {
            var content: model.Sector align(4) = undefined;
            disk.read(word[1] - '0', &content) catch |err| if (err != error.Unreadable) return err;
        } else {
            // The content stays what it is until the disk is gone.
            const content = try disk.gpa.alignedAlloc(u8, .@"4", (word.len - 2) * model.sector_size);
            for (word[2..], 0..) |filling, i|
                @memset(content[i * model.sector_size ..][0..model.sector_size], filling);
            try disk.write(word[0] - '0', content);
        }
    }
}

/// `results` are all the disks that can be there after the operations and a cut, sorted.
fn expectAfterCut(kind: model.Kind, sectors: u32, operations: []const u8, results: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var found: std.ArrayList([]const u8) = .empty;
    var possible: model.Number = 0;
    var choices: Choices = .init(.all);
    while (true) {
        var contents: model.Contents = .empty;
        var disk: Disk = try .init(arena.allocator(), kind, sectors, &contents);
        disk.choices = &choices;
        disk.strict = false;
        try play(&disk, operations);
        disk.cut();
        if (choices.run == 0) possible = disk.possible();
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        try look(&disk, &text);
        try found.append(arena.allocator(), try arena.allocator().dupe(u8, text.items));
        if (!choices.next()) break;
    }
    std.mem.sort([]const u8, found.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    errdefer for (found.items) |one| std.debug.print("found {s}\n", .{one});
    try testing.expectEqual(results.len, found.items.len);
    for (results, found.items) |want, got| try testing.expectEqualStrings(want, got);
    // The disk in order asks once for the whole cut, before anything is counted.
    if (kind != .in_order and std.mem.indexOf(u8, operations, "cut") == null)
        try testing.expectEqual(@as(f64, @floatFromInt(results.len)), possible);
}

test "usual: any sector that is not safe is there or not" {
    try expectAfterCut(.usual, 2, "", &.{".."});
    try expectAfterCut(.usual, 2, "0=a", &.{ "..", "a." });
    try expectAfterCut(.usual, 2, "0=a 1=b", &.{ "..", ".b", "a.", "ab" });
    // One write of two sectors is not one thing.
    try expectAfterCut(.usual, 2, "0=ab", &.{ "..", ".b", "a.", "ab" });
    // Having ended is not being safe.
    try expectAfterCut(.usual, 2, "0=a wait 1=b wait", &.{ "..", ".b", "a.", "ab" });
}

test "usual: a flush covers what had ended" {
    try expectAfterCut(.usual, 2, "0=ab wait flush", &.{"ab"});
    try expectAfterCut(.usual, 2, "0=a wait flush 1=b", &.{ "a.", "ab" });
    try expectAfterCut(.usual, 2, "0=a wait flush 1=b wait flush", &.{"ab"});
}

test "usual: a flush without a wait covers nothing that was only given" {
    try expectAfterCut(.usual, 2, "0=a flush", &.{ "..", "a." });
    try expectAfterCut(.usual, 2, "0=a wait 1=b flush", &.{ "a.", "ab" });
    // The wait comes too late for the flush before it, the next flush covers it.
    try expectAfterCut(.usual, 1, "0=a flush wait", &.{ ".", "a" });
    try expectAfterCut(.usual, 1, "0=a flush wait flush", &.{"a"});
}

test "usual: two writes to the same sector can leave the older one" {
    try expectAfterCut(.usual, 1, "0=a wait 0=b wait", &.{ ".", "a", "b" });
    try expectAfterCut(.usual, 1, "0=a wait flush 0=b wait", &.{ "a", "b" });
    try expectAfterCut(.usual, 1, "0=a wait 0=b wait flush", &.{"b"});
    // The flush was sent when the second one had not ended: the first is safe, no more.
    try expectAfterCut(.usual, 1, "0=a wait 0=b flush", &.{ "a", "b" });
    // Both under way at the same time have no order, not even after a flush.
    try expectAfterCut(.usual, 1, "0=a 0=b wait flush", &.{ "a", "b" });
    try expectAfterCut(.usual, 1, "0=a 0=b wait flush 0=c wait flush", &.{"c"});
    try expectAfterCut(.usual, 1, "0=a wait 0=b 0=c wait flush", &.{ "b", "c" });
}

test "usual: the same bytes are the same disk" {
    try expectAfterCut(.usual, 2, "0=a wait 0=a wait 1=b", &.{ "..", ".b", "a.", "ab" });
    try expectAfterCut(.usual, 1, "0=a wait flush 0=a", &.{"a"});
}

test "in order: everything up to some point" {
    try expectAfterCut(.in_order, 3, "0=a 1=b 2=c", &.{ "...", "a..", "ab.", "abc" });
    try expectAfterCut(.in_order, 3, "2=c 0=ab", &.{ "...", "..c", "a.c", "abc" });
    try expectAfterCut(.in_order, 2, "0=a wait 0=b 1=c", &.{ "..", "a.", "b.", "bc" });
    try expectAfterCut(.in_order, 2, "0=a wait flush 1=b", &.{ "a.", "ab" });
    try expectAfterCut(.in_order, 2, "0=a wait flush", &.{"a."});
}

test "no whole sectors: old, new, half of each, or nothing to read" {
    try expectAfterCut(.no_whole_sectors, 1, "0=a", &.{ "!", ".", "[.a]", "[a.]", "a" });
    try expectAfterCut(.no_whole_sectors, 1, "0=a wait flush", &.{"a"});
    try expectAfterCut(.no_whole_sectors, 2, "0=a wait flush 1=b", &.{ "a!", "a.", "a[.b]", "a[b.]", "ab" });
    // Halves of any two that can be there.
    try expectAfterCut(.no_whole_sectors, 1, "0=a wait 0=b", &.{ "!", ".", "[.a]", "[.b]", "[a.]", "[ab]", "[b.]", "[ba]", "a", "b" });
}

test "no whole writes: the same, but only where several sectors were one write" {
    try expectAfterCut(.no_whole_writes, 2, "0=a 1=b", &.{ "..", ".b", "a.", "ab" });
    try expectAfterCut(.no_whole_writes, 2, "0=a wait flush 0=bc wait flush 1=d", &.{ "bc", "bd" });
    try expectAfterCut(.no_whole_writes, 2, "0=xy wait flush 0=ay wait", &.{ "!y", "[ax]y", "[xa]y", "ay", "xy" });
}

test "ignores flushes: nothing is ever safe" {
    try expectAfterCut(.ignores_flushes, 2, "0=a wait flush 1=b wait flush", &.{ "..", ".b", "a.", "ab" });
    try expectAfterCut(.ignores_flushes, 1, "0=a wait flush 0=b wait flush", &.{ ".", "a", "b" });
}

test "a second cut" {
    // What the first one has left is safe, whether anybody has looked at it or not.
    try expectAfterCut(.usual, 2, "0=a cut 1=b", &.{ "..", ".b", "a.", "ab" });
    // Seen as old, it stays old; seen as new, it stays new.
    try expectAfterCut(.usual, 1, "0=a cut ?0", &.{ ".", "a" });
    // Written over: one of three.
    try expectAfterCut(.usual, 1, "0=a cut 0=b", &.{ ".", "a", "b" });
    // Looked at first, then written over: two of them each time.
    try expectAfterCut(.usual, 1, "0=a cut ?0 0=b", &.{ ".", "a", "b", "b" });
    try expectAfterCut(.usual, 1, "0=a cut 0=b wait flush", &.{"b"});
}

test "what nobody reads is not asked for" {
    var contents: model.Contents = .empty;
    defer contents.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var choices: Choices = .init(.all);
    var runs: u32 = 0;
    var covered: model.Number = 0;
    while (true) {
        var disk: Disk = try .init(arena.allocator(), .usual, 8, &contents);
        contents = .empty;
        disk.contents = &contents;
        try contents.append(arena.allocator(), @splat(0));
        disk.choices = &choices;
        try play(&disk, "0=abcdefgh");
        disk.cut();
        try testing.expectEqual(256, disk.possible());
        try play(&disk, "?3");
        covered += disk.possible();
        runs += 1;
        contents = .empty;
        if (!choices.next()) break;
    }
    try testing.expectEqual(2, runs);
    try testing.expectEqual(256, covered);
}

test "a read returns what was written last" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var contents: model.Contents = .empty;
    var disk: Disk = try .init(arena.allocator(), .usual, 3, &contents);
    try play(&disk, "0=ab wait 1=c wait flush 0=d wait");
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try look(&disk, &text);
    try testing.expectEqualStrings("dc.", text.items);
}

test "a copy goes its own way" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var contents: model.Contents = .empty;
    var one: Disk = try .init(arena.allocator(), .usual, 2, &contents);
    var other: Disk = try .init(arena.allocator(), .usual, 2, &contents);
    try play(&one, "0=a wait 0=b wait flush 0=c wait");
    try other.copy(&one);
    try play(&one, "flush");
    one.cut();
    other.cut();
    try testing.expectEqual(1, one.possible());
    try testing.expectEqual(2, other.possible());
}

test "operations are counted and written down" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var contents: model.Contents = .empty;
    var disk: Disk = try .init(arena.allocator(), .usual, 4, &contents);
    var log: std.ArrayList(model.Operation) = .empty;
    disk.log = &log;
    try play(&disk, "1=abc wait flush 0=d wait ?1 ?2");
    try testing.expectEqual(
        model.Counts{ .reads = 2, .sectors_read = 2, .writes = 2, .sectors_written = 4, .waits = 2, .flushes = 1 },
        disk.counts,
    );
    try testing.expectEqual(5, log.items.len);
    try testing.expectEqual(1, log.items[0].write.sector);
    try testing.expectEqual(3, log.items[0].write.count);
    try testing.expect(log.items[1] == .wait and log.items[2] == .flush and log.items[4] == .wait);
    try testing.expectEqual(0, log.items[3].write.sector);

    // The list on another disk leaves the same there.
    var second: Disk = try .init(arena.allocator(), .usual, 4, &contents);
    for (log.items) |operation| try second.repeat(operation);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try look(&second, &text);
    try testing.expectEqualStrings("dabc", text.items);
}

test "an error of a write comes with the next wait" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var contents: model.Contents = .empty;
    var disk: Disk = try .init(arena.allocator(), .usual, 1, &contents);
    disk.fails_in = 0;
    try play(&disk, "0=a");
    try testing.expectError(error.Failed, disk.wait());
    try play(&disk, "wait flush");
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try look(&disk, &text);
    try testing.expectEqualStrings(".", text.items);
}

test "rules of the interface that a store must not break" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var contents: model.Contents = .empty;
    var disk: Disk = try .init(arena.allocator(), .usual, 4, &contents);
    var buffer: [2 * model.sector_size]u8 align(4) = @splat('a');

    try testing.expectError(error.OutOfRange, disk.write(3, &buffer));
    try testing.expectError(error.OutOfRange, disk.read(4, buffer[0..model.sector_size]));
    try testing.expectError(error.OutOfRange, disk.read(std.math.maxInt(u64), &buffer));
    try testing.expectError(error.OutOfRange, disk.write(0, buffer[0..100]));
    try testing.expectError(error.OutOfRange, disk.write(0, buffer[0..0]));

    try disk.write(0, &buffer);
    try testing.expectError(error.StillUnderWay, disk.write(1, buffer[0..model.sector_size]));
    try testing.expectError(error.StillUnderWay, disk.read(0, buffer[0..model.sector_size]));
    buffer[700] = 'b';
    try testing.expectError(error.ChangedBeforeWait, disk.wait());
    buffer[700] = 'a';
    try disk.wait();
    buffer[700] = 'b';
    try disk.wait();
}
