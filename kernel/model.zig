// SPDX-License-Identifier: GPL-2.0-or-later
//! An ordinary program that does with the model of a disk what the kernel does with its disk:
//!     model make WAY BLOCK_SECTORS BLOCKS JOURNAL LIST
//! prints everything the disk was told, in the words of the log of the driver, and then the files.
//!     model size WAY BLOCK_SECTORS BLOCKS JOURNAL LIST
//! prints how many sectors the store takes.
//!     model check IMAGE LIST_OF_CUTS SECTORS WAY BLOCK_SECTORS BLOCKS JOURNAL LIST
//! goes through many disks of SECTORS behind each other in IMAGE, does with each what the kernel does with
//! the order "check", and leaves in IMAGE what the kernel has to leave on its disk. A line of the list
//! says for one disk which was the last change that had begun, and which the last that was confirmed. The
//! lines with VERDICT are not in the output of the kernel: whether the files are what they may be then.
const std = @import("std");
const history = @import("history");
const store = @import("store");
const model = @import("disk");
const task = @import("task.zig");

const Io = std.Io;
var room: task.Room = undefined;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [4096]u8 = undefined;
    var file: Io.File.Writer = .init(.stdout(), init.io, &buffer);
    const out: Out = .{ .writer = &file.interface };
    const text = try std.mem.join(init.arena.allocator(), " ", args[1..]);
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    const what = words.next() orelse "";
    if (std.mem.eql(u8, what, "make")) {
        try make(init.gpa, task.Task.parse(&words) orelse return error.UnknownTask, out);
    } else if (std.mem.eql(u8, what, "size")) {
        const shape = (task.Task.parse(&words) orelse return error.UnknownTask).shape;
        out.print("{d}\n", .{store.sectorsNeeded(shape)});
    } else if (std.mem.eql(u8, what, "check")) {
        try check(init, words.next().?, words.next().?, task.number(&words).?, &words, out);
    } else return error.UnknownCommand;
    try file.interface.flush();
}

const Out = struct {
    writer: *Io.Writer,

    pub fn print(out: Out, comptime format: []const u8, args: anytype) void {
        out.writer.print(format, args) catch @panic("cannot write to the output");
    }
};

fn make(gpa: std.mem.Allocator, what: task.Task, out: Out) !void {
    var contents: model.Contents = .empty;
    defer contents.deinit(gpa);
    // As large as the one of the machine.
    var disk: model.Disk = try .init(gpa, .usual, 8192, &contents);
    defer disk.deinit();
    var operations: std.ArrayList(model.Operation) = .empty;
    defer operations.deinit(gpa);
    disk.log = &operations;
    var watcher: Watcher = .{ .operations = &operations, .contents = &contents, .out = out };
    try task.make(&disk, what, &room, &watcher);
    watcher.printNew();
    disk.log = null;
    _ = task.report(&disk, &room, out);
}

fn check(init: std.process.Init, image: []const u8, list: []const u8, sectors: usize, words: *std.mem.TokenIterator(u8, .scalar), out: Out) !void {
    const arena = init.arena.allocator();
    const cwd = Io.Dir.cwd();
    const bytes = try cwd.readFileAlloc(init.io, image, arena, .limited(1 << 28));
    const steps = (task.Task.parse(words) orelse return error.UnknownTask).steps;
    const all: history.History = try .init(arena, steps);
    var lines = std.mem.tokenizeScalar(u8, try cwd.readFileAlloc(init.io, list, arena, .limited(1 << 24)), '\n');
    const copy = try arena.alloc(u8, sectors * store.sector_size);
    var i: usize = 0;
    while (lines.next()) |line| : (i += 1) {
        var marks = std.mem.tokenizeScalar(u8, line, ' ');
        const begun = task.number(&marks) orelse return error.BadList;
        const confirmed = task.number(&marks) orelse return error.BadList;
        out.print("CUT {d}\n", .{i});
        var disk: Memory = .{ .bytes = bytes[i * copy.len ..][0..copy.len] };

        @memcpy(copy, disk.bytes);
        var other: Memory = .{ .bytes = copy };
        if (store.Store(Memory).open(&other, &room.store)) |opened| {
            var s = opened;
            var buffer: [512]u8 = undefined;
            const found = try history.look(&all, &s, begun, confirmed, &buffer);
            out.print("VERDICT {t} {t}\n", .{ found.verdict, found.reason });
        } else |_| out.print("VERDICT nothing_readable nothing_readable\n", .{});

        task.check(&disk, &room, out);
    }
    try cwd.writeFile(init.io, .{ .sub_path = image, .data = bytes });
}

/// A disk that keeps everything at once.
const Memory = struct {
    bytes: []u8,

    /// The second one never comes, but the check of the files knows of it.
    const Error = error{ OutOfRange, Unreadable };

    pub fn sectors(self: *const Memory) u64 {
        return self.bytes.len / store.sector_size;
    }

    pub fn read(self: *Memory, sector: u64, into: []u8) Error!void {
        @memcpy(into, try self.place(sector, into.len));
    }

    pub fn write(self: *Memory, sector: u64, from: []const u8) Error!void {
        @memcpy(try self.place(sector, from.len), from);
    }

    pub fn wait(_: *Memory) Error!void {}

    pub fn flush(_: *Memory) Error!void {}

    fn place(self: *Memory, sector: u64, length: usize) Error![]u8 {
        if (sector > self.sectors() or length > self.bytes.len - sector * store.sector_size) return error.OutOfRange;
        return self.bytes[sector * store.sector_size ..][0..length];
    }
};

const Watcher = struct {
    operations: *const std.ArrayList(model.Operation),
    contents: *const model.Contents,
    out: Out,
    printed: usize = 0,

    pub fn begins(self: *Watcher, change: u32) void {
        self.printNew();
        self.out.print("change {d}\n", .{change});
    }

    pub fn confirmed(self: *Watcher, change: u32) void {
        self.printNew();
        self.out.print("confirmed {d}\n", .{change});
    }

    fn printNew(self: *Watcher) void {
        for (self.operations.items[self.printed..]) |operation| switch (operation) {
            .write => |w| {
                const data = std.mem.sliceAsBytes(self.contents.items[w.content..][0..w.count]);
                self.out.print("write {d} {d} {x:0>8}\n", .{ w.sector, w.count, std.hash.Crc32.hash(data) });
            },
            .wait => self.out.print("wait\n", .{}),
            .flush => self.out.print("flush\n", .{}),
        };
        self.printed = self.operations.items.len;
    }
};
