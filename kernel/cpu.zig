// SPDX-License-Identifier: GPL-2.0-or-later

/// Memory operand of LIDT.
pub const TablePointer = extern struct {
    limit: u16,
    base: u64 align(2),
};

pub fn in8(port: u16) u8 {
    return asm volatile ("inb %[port], %[value]"
        : [value] "={al}" (-> u8),
        : [port] "N{dx}" (port),
    );
}

pub fn in32(port: u16) u32 {
    return asm volatile ("inl %[port], %[value]"
        : [value] "={eax}" (-> u32),
        : [port] "N{dx}" (port),
    );
}

pub fn out8(port: u16, value: u8) void {
    asm volatile ("outb %[value], %[port]"
        :
        : [value] "{al}" (value),
          [port] "N{dx}" (port),
    );
}

pub fn out16(port: u16, value: u16) void {
    asm volatile ("outw %[value], %[port]"
        :
        : [value] "{ax}" (value),
          [port] "N{dx}" (port),
    );
}

pub fn out32(port: u16, value: u32) void {
    asm volatile ("outl %[value], %[port]"
        :
        : [value] "{eax}" (value),
          [port] "N{dx}" (port),
    );
}

pub fn pause() void {
    asm volatile ("pause");
}

pub fn halt() noreturn {
    while (true) asm volatile ("cli; hlt");
}

/// Ends QEMU through isa-debug-exit. On a machine without that device the write has no
/// effect and the CPU halts.
pub fn exit(result: enum(u32) { success = 0x10, failure = 0x11 }) noreturn {
    out32(0xf4, @backingInt(result));
    halt();
}
