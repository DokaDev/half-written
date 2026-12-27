// SPDX-License-Identifier: GPL-2.0-or-later
//! An ordinary program that does with the model of a disk what the kernel does with its disk:
//!     model make WAY BLOCK_SECTORS BLOCKS JOURNAL LIST
//! prints everything the disk was told, in the words of the log of the driver, and then the files.
const std = @import("std");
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
    try task.report(&disk, &room, out);
}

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
