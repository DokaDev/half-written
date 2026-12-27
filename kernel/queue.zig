// SPDX-License-Identifier: GPL-2.0-or-later
//! A submission queue and its completion queue, in memory that the disk reads and writes too.
//! Numbers of sections and figures: NVMe 1.4c.
const std = @import("std");
const memory = @import("memory.zig");

/// Entries of each of the two queues. One less can be under way: a full queue would look like an empty
/// one (4.1.2).
pub const depth = 64;
pub const most_under_way = depth - 1;

/// Figure 105, for commands that describe their data by page lists.
pub const Command = extern struct {
    opcode: u8,
    flags: u8 = 0,
    id: u16 = 0,
    namespace: u32 = 0,
    reserved: u64 = 0,
    metadata: u64 = 0,
    data_1: u64 = 0,
    data_2: u64 = 0,
    words: [6]u32 = @splat(0),
};

/// Figure 123.
const Completion = extern struct {
    result: u32,
    reserved: u32,
    submission_head: u16,
    submission_queue: u16,
    /// Bits 15:0 identifier, 16 phase, 31:17 status.
    last: u32,
};

comptime {
    if (@sizeOf(Command) != 64 or @sizeOf(Completion) != 16) @compileError("layout of a queue entry");
}

pub const Memory = struct {
    commands: [depth]Command align(memory.page_size),
    completions: [depth]Completion align(memory.page_size),
};

pub const Ended = struct {
    id: u16,
    /// 0 is success. Bits 7:0 code, 10:8 type (figure 127).
    status: u15,
    result: u32,
};

pub const Queue = struct {
    number: u16,
    memory: *Memory,
    tail_doorbell: Register,
    head_doorbell: Register,
    tail: u16 = 0,
    head: u16 = 0,
    /// What the phase bit of the next completion is, if it is there.
    phase: u1 = 1,
    /// By identifier.
    under_way: [most_under_way]bool = @splat(false),

    /// Before the disk is told about the memory. All phase bits start as 0, so nothing looks new.
    pub fn init(number: u16, place: *Memory, registers: usize, stride: usize) Queue {
        place.* = std.mem.zeroes(Memory);
        const doorbells = registers + 0x1000 + 2 * @as(usize, number) * stride;
        return .{
            .number = number,
            .memory = place,
            .tail_doorbell = .{ .address = doorbells },
            .head_doorbell = .{ .address = doorbells + stride },
        };
    }

    pub fn freeId(self: *const Queue) ?u16 {
        const index = std.mem.findScalar(bool, &self.under_way, false) orelse return null;
        return @intCast(index);
    }

    /// `id` is a free one. Whatever the command points to has been written before.
    pub fn submit(self: *Queue, id: u16, command: Command) void {
        std.debug.assert(!self.under_way[id]);
        self.under_way[id] = true;
        // This entry is free: the disk takes entries in their order, and a command that has ended was
        // taken. So the entries not yet taken are at most as many as the commands under way, which are
        // fewer than the entries, and all of them lie directly before the tail.
        const entry = &self.memory.commands[self.tail];
        entry.* = command;
        entry.id = id;
        self.tail = (self.tail + 1) % depth;
        // The disk reads the entry, the page list and the data as soon as it sees the new tail. All of
        // them were written before: `write` keeps the compiler from moving a store past it, and the CPU
        // lets no store to uncacheable memory overtake an earlier store.
        self.tail_doorbell.write(self.tail);
    }

    /// The next command that has ended, null if there is none yet.
    pub fn poll(self: *Queue) error{UnexpectedCompletion}!?Ended {
        const entry = &self.memory.completions[self.head];
        // The disk writes the phase bit last (4.6). So it is read first, together with the identifier and
        // the status: acquire, or the compiler could read the rest of the entry, or the data of a read,
        // earlier. The CPU keeps loads in order.
        const last = @atomicLoad(u32, &entry.last, .acquire);
        if (last >> 16 & 1 != self.phase) return null;
        const ended: Ended = .{ .id = @truncate(last), .status = @truncate(last >> 17), .result = entry.result };
        const queue = entry.submission_queue;

        self.head += 1;
        if (self.head == depth) {
            self.head = 0;
            self.phase ^= 1;
        }
        // The disk may write to the entry again as soon as it sees the new head. The entry has been read
        // by then: neither the compiler nor the CPU moves a load behind this store.
        self.head_doorbell.write(self.head);

        if (queue != self.number or ended.id >= most_under_way or !self.under_way[ended.id])
            return error.UnexpectedCompletion;
        self.under_way[ended.id] = false;
        return ended;
    }

    pub fn isEmpty(self: *const Queue) bool {
        return std.mem.findScalar(bool, &self.under_way, true) == null;
    }
};

/// A register of 32 bits in uncacheable memory. The CPU does such accesses in the order of the program and
/// each of them once. Written in assembler with memory as a clobber, so that the compiler neither splits
/// nor drops one, nor moves another access to memory across it.
pub const Register = struct {
    address: usize,

    pub fn read(self: Register) u32 {
        return asm volatile ("movl (%[address]), %[value]"
            : [value] "=r" (-> u32),
            : [address] "r" (self.address),
            : .{ .memory = true });
    }

    pub fn write(self: Register, value: u32) void {
        asm volatile ("movl %[value], (%[address])"
            :
            : [value] "r" (value),
              [address] "r" (self.address),
            : .{ .memory = true });
    }
};
