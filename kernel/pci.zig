// SPDX-License-Identifier: GPL-2.0-or-later
//! Finds a device through the ports CF8 and CFC.
const cpu = @import("cpu.zig");

const address_port = 0xcf8;
const data_port = 0xcfc;

const command_memory = 1 << 1;
const command_master = 1 << 2;
const command_no_interrupt = 1 << 10;

pub const Device = struct {
    bus: u8,
    slot: u5,
    function: u3,

    pub fn read(self: Device, offset: u8) u32 {
        self.select(offset);
        return cpu.in32(data_port);
    }

    fn write(self: Device, offset: u8, value: u32) void {
        self.select(offset);
        cpu.out32(data_port, value);
    }

    fn select(self: Device, offset: u8) void {
        cpu.out32(address_port, 1 << 31 | @as(u32, self.bus) << 16 | @as(u32, self.slot) << 11 |
            @as(u32, self.function) << 8 | (offset & 0xfc));
    }

    /// Lets the device answer at its registers and read and write memory. Its interrupt pin stays off.
    pub fn enable(self: Device) void {
        // The upper half is the status, where a 1 clears a bit and a 0 does nothing.
        const command = self.read(0x04) & 0xffff;
        self.write(0x04, command | command_memory | command_master | command_no_interrupt);
    }

    /// Physical address of the registers behind the first two base addresses, which form one of 64
    /// bits. The firmware has chosen it. Null if there is none.
    pub fn registers(self: Device) ?u64 {
        const low = self.read(0x10);
        if (low & 0b111 != 0b100) return null; // memory, 64 bits
        const address = @as(u64, self.read(0x14)) << 32 | (low & 0xffff_fff0);
        return if (address == 0) null else address;
    }
};

/// The one device of this class, subclass and interface.
pub fn find(class: u24) error{ NotFound, MoreThanOne }!Device {
    var found: ?Device = null;
    for (0..256) |bus| for (0..32) |slot| for (0..8) |function| {
        const device: Device = .{ .bus = @intCast(bus), .slot = @intCast(slot), .function = @intCast(function) };
        if (device.read(0x00) & 0xffff == 0xffff) {
            if (function == 0) break; // nobody is there
            continue;
        }
        if (device.read(0x08) >> 8 == class) {
            if (found != null) return error.MoreThanOne;
            found = device;
        }
        const several_functions = device.read(0x0c) & 1 << 23 != 0;
        if (function == 0 and !several_functions) break;
    };
    return found orelse error.NotFound;
}
