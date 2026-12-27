// SPDX-License-Identifier: GPL-2.0-or-later
//! Addresses for the disk and for its registers.
//! There is no allocator: whatever the disk reads or writes is a variable of the kernel. The loader puts
//! the whole image, stack included, into one contiguous piece of physical memory.
const boot = @import("boot_info");
const fail = @import("fail.zig");

pub const page_size = boot.page_size;

var image_virtual: u64 = 0;
var image_physical: u64 = 0;
var image_size: u64 = 0;
var direct_map: u64 = 0;

pub fn init(info: *const boot.BootInfo) void {
    image_virtual = info.kernel_virt_base;
    image_physical = info.kernel_phys_base;
    image_size = info.kernel_size;
    direct_map = info.hhdm_offset;
}

/// Null if not all of it lies in the image.
pub fn physical(address: usize, length: usize) ?u64 {
    const offset = address -% image_virtual;
    if (offset >= image_size or length > image_size - offset) return null;
    return image_physical + offset;
}

const Table = [512]u64;
var tables: [3]Table align(page_size) = @splat(@splat(0));

/// Entry 510 of the top table. The image is behind entry 511.
const window: u64 = 0xffff_ff00_0000_0000;

const present = 1 << 0;
const writable = 1 << 1;
/// Together they select entry 3 of the PAT.
const write_through = 1 << 3;
const cache_disable = 1 << 4;
const no_execute = 1 << 63;

/// Maps the registers of a device so that every access reaches it, once and in the order of the
/// program. The direct map does not hold them. Works once: there is one device.
pub fn mapRegisters(address: u64, comptime pages: usize) usize {
    if (address % page_size != 0) fail.stop("registers at {x}", .{address});
    // The boot information does not promise what this entry says. After a reset it is 0, uncacheable.
    const pat = readMsr(0x277);
    if (pat >> 24 & 7 != 0) fail.stop("PAT is {x}, its entry 3 is not uncacheable", .{pat});

    const top: *Table = @ptrFromInt(direct_map + (readCr3() & 0x000f_ffff_ffff_f000));
    const slot = &top[window >> 39 & 511];
    if (slot.* != 0) fail.stop("the place for the registers is taken: {x}", .{slot.*});
    for (tables[2][0..pages], 0..) |*entry, i|
        entry.* = address + i * page_size | present | writable | write_through | cache_disable | no_execute;
    tables[1][0] = physicalTable(2) | present | writable;
    tables[0][0] = physicalTable(1) | present | writable;
    // Last, when everything below is in place: from here on the CPU may walk the new tables.
    // An entry that was not present is not in the TLB, so there is nothing to throw away.
    @atomicStore(u64, slot, physicalTable(0) | present | writable, .release);
    return window;
}

fn physicalTable(index: usize) u64 {
    return physical(@intFromPtr(&tables[index]), @sizeOf(Table)).?;
}

fn readMsr(number: u32) u64 {
    var low: u32 = undefined;
    var high: u32 = undefined;
    asm volatile ("rdmsr"
        : [low] "={eax}" (low),
          [high] "={edx}" (high),
        : [number] "{ecx}" (number),
    );
    return @as(u64, high) << 32 | low;
}

fn readCr3() u64 {
    return asm volatile ("mov %%cr3, %[value]"
        : [value] "=r" (-> u64),
    );
}
