// SPDX-License-Identifier: GPL-2.0-or-later
//! An NVMe disk with one pair of queues, polled, without interrupts. Numbers of sections and figures:
//! NVMe 1.4c.
const std = @import("std");
const clock = @import("clock.zig");
const cpu = @import("cpu.zig");
const Log = @import("log.zig").Log;
const memory = @import("memory.zig");
const pci = @import("pci.zig");
const queue = @import("queue.zig");

const Command = queue.Command;
const Queue = queue.Queue;
const Register = queue.Register;
const page_size = memory.page_size;

pub const sector_size = 512;

pub const Error = error{
    /// The length is not a multiple of a sector, the address not one of 4 (figure 106: bits 1:0 of the
    /// first address are 0), or the memory is not part of the kernel.
    BadBuffer,
    /// Behind the last sector.
    OutOfRange,
    /// The disk has ended the command with another error. The status is in `last_status`.
    CommandFailed,
    /// A completion for a command that is not under way.
    UnexpectedCompletion,
    Timeout,
    /// After one of the two above nobody knows what the disk still writes to. Nothing is sent any more.
    Stopped,
};

const register_pages = 2;
/// The standard names no limit for a command. The slowest one is a flush, for which the host may have to
/// write to a disk that others use too.
const command_limit_ms = 10_000;

const one_list = page_size / @sizeOf(u64);

var admin_memory: queue.Memory = undefined;
var io_memory: queue.Memory = undefined;
/// The page list of each command, by identifier.
var lists: [queue.most_under_way][one_list]u64 align(page_size) = undefined;
var identity: [page_size]u8 align(page_size) = undefined;

pub const Facts = struct {
    /// The firmware had left the disk running.
    was_enabled: bool,
    version: u32,
    /// Bytes of one command.
    largest_transfer: u64,
    /// Bit 0: there is a volatile write cache.
    write_cache: u8,
    write_cache_enabled: bool,
    /// All of them blocks - 1: in normal use, and if the power fails; of the controller, then of the
    /// namespace, whose values count only if bit 1 of `namespace_features` is set.
    atomic: u16,
    atomic_power_fail: u16,
    namespace_features: u8,
    namespace_atomic: u16,
    namespace_atomic_power_fail: u16,
};

const Use = union(enum) {
    /// Nobody asks for the end of this one alone.
    write,
    /// Somebody waits for it.
    asked,
    ended: u15,
};

pub const Disk = struct {
    admin: Queue,
    io: Queue,
    size: u64 = 0,
    facts: Facts,
    uses: [queue.most_under_way]Use = @splat(.write),
    /// Of the first write that failed since the last wait.
    write_error: ?Error = null,
    last_status: u15 = 0,
    stopped: bool = false,
    log: ?*Log = null,
    /// By identifier: the number in the log. None for a read.
    numbers: [queue.most_under_way]?u32 = @splat(null),

    pub fn sectors(self: *const Disk) u64 {
        return self.size;
    }

    /// Returns when the data is there. The disk gives no order between this and a write that is still
    /// under way.
    pub fn read(self: *Disk, sector: u64, into: []u8) Error!void {
        try checkBuffer(into);
        var done: usize = 0;
        while (done < into.len) {
            const piece = into[done..][0..@min(into.len - done, self.facts.largest_transfer)];
            const id = try self.place();
            try self.finish(id, try transfer(id, .read, sector +| done / sector_size, piece));
            done += piece.len;
        }
    }

    /// Gives the data to the disk. It must not change before the next `wait`, which also reports the
    /// errors.
    pub fn write(self: *Disk, sector: u64, from: []const u8) Error!void {
        try self.give(sector, from, false);
    }

    /// The same with the bit that asks the disk to report the end only when the data is there to stay
    /// (FUA, 6.15). Only for the comparison with the record: the disk of QEMU does not look at it.
    pub fn writeThrough(self: *Disk, sector: u64, from: []const u8) Error!void {
        try self.give(sector, from, true);
    }

    fn give(self: *Disk, sector: u64, from: []const u8, through: bool) Error!void {
        try checkBuffer(from);
        var done: usize = 0;
        while (done < from.len) {
            const piece = from[done..][0..@min(from.len - done, self.facts.largest_transfer)];
            const start_sector = sector +| done / sector_size;
            const id = try self.place();
            var command = try transfer(id, .write, start_sector, piece);
            if (through) command.words[2] |= 1 << 30;
            if (self.log) |log| self.numbers[id] = log.write(start_sector, piece, through);
            self.uses[id] = .write;
            self.io.submit(id, command);
            done += piece.len;
        }
    }

    /// Returns when every write given so far has ended.
    pub fn wait(self: *Disk) Error!void {
        while (!self.io.isEmpty()) try self.next();
        if (self.log) |log| log.add(.wait);
        defer self.write_error = null;
        if (self.write_error) |failure| return failure;
    }

    /// Covers only writes that had ended when it was sent (6.8). Whoever wants to be sure of a write calls
    /// `wait` before.
    pub fn flush(self: *Disk) Error!void {
        const id = try self.place();
        if (self.log) |log| self.numbers[id] = log.flush();
        try self.finish(id, .{ .opcode = 0x00, .namespace = 1 });
    }

    /// A free identifier. Waits for the end of any command if there is none.
    fn place(self: *Disk) Error!u16 {
        if (self.stopped) return error.Stopped;
        while (true) {
            if (self.io.freeId()) |id| return id;
            try self.next();
        }
    }

    fn finish(self: *Disk, id: u16, command: Command) Error!void {
        self.uses[id] = .asked;
        self.io.submit(id, command);
        while (self.uses[id] == .asked) try self.next();
        try self.check(self.uses[id].ended);
    }

    /// Waits for the end of any command.
    fn next(self: *Disk) Error!void {
        if (self.stopped) return error.Stopped;
        const ended = waitFor(&self.io, command_limit_ms) catch |failure| {
            self.stopped = true;
            return failure;
        };
        if (self.numbers[ended.id]) |number| self.log.?.add(.{ .end = number });
        self.numbers[ended.id] = null;
        switch (self.uses[ended.id]) {
            .asked => self.uses[ended.id] = .{ .ended = ended.status },
            .write => self.check(ended.status) catch |failure| {
                if (self.write_error == null) self.write_error = failure;
            },
            .ended => unreachable, // the queue has checked that it was under way
        }
    }

    fn check(self: *Disk, status: u15) Error!void {
        // Bits 14:11 say only whether another try makes sense and where to find more.
        const code = status & 0x7ff;
        if (code == 0) return;
        self.last_status = status;
        return if (code == 0x080) error.OutOfRange else error.CommandFailed;
    }
};

fn checkBuffer(buffer: []const u8) Error!void {
    if (buffer.len % sector_size != 0 or @intFromPtr(buffer.ptr) % 4 != 0) return error.BadBuffer;
    if (buffer.len != 0 and memory.physical(@intFromPtr(buffer.ptr), buffer.len) == null) return error.BadBuffer;
}

pub fn waitFor(from: *Queue, limit_ms: u64) error{ Timeout, UnexpectedCompletion }!queue.Ended {
    const deadline: clock.Deadline = .after(limit_ms);
    while (true) {
        // The time is looked at first: the machine may have stood still between the two.
        const late = deadline.passed();
        if (try from.poll()) |ended| return ended;
        if (late) return error.Timeout;
        cpu.pause();
    }
}

/// Figure 350. Writes the page list of this identifier, which is free, so the disk does not read it.
fn transfer(id: u16, kind: enum(u8) { write = 0x01, read = 0x02 }, sector: u64, data: []const u8) Error!Command {
    const address = memory.physical(@intFromPtr(data.ptr), data.len) orelse return error.BadBuffer;
    const list = memory.physical(@intFromPtr(&lists[id]), page_size).?;
    const pages = describe(address, data.len, &lists[id], list);
    return .{
        .opcode = @backingInt(kind),
        .namespace = 1,
        .data_1 = pages[0],
        .data_2 = pages[1],
        .words = .{ @truncate(sector), @truncate(sector >> 32), @intCast(data.len / sector_size - 1), 0, 0, 0 },
    };
}

/// The two addresses of a command (4.3): the data itself up to the end of its page; then nothing, the
/// second page, or a list of all further pages.
fn describe(address: u64, length: u64, list: *[one_list]u64, list_address: u64) [2]u64 {
    const first = page_size - address % page_size;
    if (length <= first) return .{ address, 0 };
    const second = address + first;
    if (length - first <= page_size) return .{ address, second };
    const count = std.math.divCeil(u64, length - first, page_size) catch unreachable;
    for (list[0..count], 0..) |*entry, i| entry.* = second + i * page_size;
    return .{ address, list_address };
}

const class_nvme = 0x010802;

const cc_enable = 1 << 0;
/// Entries of 2^6 and 2^4 bytes, pages of 4 KiB, commands for reading and writing.
const cc_sizes = 6 << 16 | 4 << 20;
const status_ready = 1 << 0;
const status_failed = 1 << 1;

pub fn start() !Disk {
    const device = try pci.find(class_nvme);
    const address = device.registers() orelse return error.NoRegisters;
    device.enable();
    const base = memory.mapRegisters(address, register_pages);
    const capabilities = @as(u64, (Register{ .address = base + 4 }).read()) << 32 |
        (Register{ .address = base }).read();
    const configuration: Register = .{ .address = base + 0x14 };
    const status: Register = .{ .address = base + 0x1c };

    const entries = (capabilities & 0xffff) + 1;
    const reset_limit_ms = @max(1, capabilities >> 24 & 0xff) * 500;
    const stride = @as(usize, 4) << @intCast(capabilities >> 32 & 0xf);
    const has_commands = capabilities >> 37 & 1 != 0;
    const smallest_page = capabilities >> 48 & 0xf;
    if (entries < queue.depth or !has_commands or smallest_page != 0) return error.NotSupported;
    // The last doorbell is the head of queue 1.
    if (0x1000 + 4 * stride > register_pages * page_size) return error.NotSupported;

    // Reset (7.6.1). Disabling while the disk is still becoming ready is undefined (3.1.5).
    const was_enabled = configuration.read() & cc_enable != 0;
    if (was_enabled) {
        try waitReady(status, true, reset_limit_ms);
        configuration.write(configuration.read() & ~@as(u32, cc_enable));
    }
    try waitReady(status, false, reset_limit_ms);

    // From here to `enable` the disk reads neither the memory nor these registers.
    const admin: Queue = .init(0, &admin_memory, base, stride);
    const commands = physicalOf(&admin_memory.commands);
    const completions = physicalOf(&admin_memory.completions);
    (Register{ .address = base + 0x24 }).write((queue.depth - 1) << 16 | (queue.depth - 1));
    for ([_]u64{ commands, completions }, [_]usize{ 0x28, 0x30 }) |place, offset| {
        (Register{ .address = base + offset }).write(@truncate(place));
        (Register{ .address = base + offset + 4 }).write(@truncate(place >> 32));
    }
    // The write that lets the disk read all of the above comes after it, see `Register`. The memory of the
    // queue was cleared before it for the same reason.
    configuration.write(cc_sizes | cc_enable);
    try waitReady(status, true, reset_limit_ms);

    var disk: Disk = .{ .admin = admin, .io = undefined, .facts = undefined };
    disk.facts.was_enabled = was_enabled;
    disk.facts.version = (Register{ .address = base + 0x08 }).read();
    try identify(&disk);

    // The completion queue comes first, the submission queue names it (5.3, 5.4).
    disk.io = .init(1, &io_memory, base, stride);
    const size_and_number = (queue.depth - 1) << 16 | 1;
    const contiguous = 1;
    _ = try administer(&disk, .{
        .opcode = 0x05,
        .data_1 = physicalOf(&io_memory.completions),
        .words = .{ size_and_number, contiguous, 0, 0, 0, 0 },
    });
    _ = try administer(&disk, .{
        .opcode = 0x01,
        .data_1 = physicalOf(&io_memory.commands),
        .words = .{ size_and_number, 1 << 16 | contiguous, 0, 0, 0, 0 },
    });
    return disk;
}

fn waitReady(status: Register, wanted: bool, limit_ms: u64) error{ Timeout, DiskFailed }!void {
    const deadline: clock.Deadline = .after(limit_ms);
    while (true) {
        const late = deadline.passed();
        const value = status.read();
        if ((value & status_ready != 0) == wanted) return;
        // Before a reset it may be this that the reset is to end.
        if (wanted and value & status_failed != 0) return error.DiskFailed;
        if (late) return error.Timeout;
        cpu.pause();
    }
}

/// 5.15, figures 249 and 251.
fn identify(disk: *Disk) !void {
    const facts = &disk.facts;
    const place = physicalOf(&identity);
    _ = try administer(disk, .{ .opcode = 0x06, .data_1 = place, .words = .{ 1, 0, 0, 0, 0, 0 } });
    const transfer_shift = identity[77];
    // One page list has to be enough, wherever in a page the data starts.
    facts.largest_transfer = one_list * page_size;
    if (transfer_shift != 0 and transfer_shift < 9)
        facts.largest_transfer = @as(u64, page_size) << @intCast(transfer_shift);
    facts.write_cache = identity[525];
    facts.atomic = readLittle(u16, 526);
    facts.atomic_power_fail = readLittle(u16, 528);

    identity = @splat(0);
    _ = try administer(disk, .{ .opcode = 0x06, .namespace = 1, .data_1 = place });
    disk.size = readLittle(u64, 0);
    if (disk.size == 0) return error.NoNamespace;
    const format = readLittle(u32, 128 + 4 * @as(usize, identity[26] & 0xf));
    if (format >> 16 & 0xff != std.math.log2_int(u32, sector_size) or format & 0xffff != 0)
        return error.SectorSize;
    facts.namespace_features = identity[24];
    facts.namespace_atomic = readLittle(u16, 34);
    facts.namespace_atomic_power_fail = readLittle(u16, 36);

    // Get Features, volatile write cache (5.21.1.6). Only a disk with such a cache has it.
    facts.write_cache_enabled = facts.write_cache & 1 != 0 and
        try administer(disk, .{ .opcode = 0x0a, .words = .{ 0x06, 0, 0, 0, 0, 0 } }) & 1 != 0;
}

fn readLittle(comptime T: type, offset: usize) T {
    return std.mem.readInt(T, identity[offset..][0..@sizeOf(T)], .little);
}

/// One command at a time. Returns its result.
fn administer(disk: *Disk, command: Command) !u32 {
    disk.admin.submit(0, command);
    const ended = try waitFor(&disk.admin, command_limit_ms);
    try disk.check(ended.status);
    return ended.result;
}

fn physicalOf(pointer: anytype) u64 {
    return memory.physical(@intFromPtr(pointer), @sizeOf(@typeInfo(@TypeOf(pointer)).pointer.child)).?;
}
