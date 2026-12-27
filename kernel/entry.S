// SPDX-License-Identifier: GPL-2.0-or-later
.intel_syntax noprefix

.section .text.entry, "ax", @progbits
.global _start
_start:
    // RDI holds the address of the boot information and stays the first argument.
    lea rsp, [rip + stack_top]
    xor ebp, ebp
    call kernel_main
    ud2

// Exceptions. Every stub has the same size, so the address of number n is
// exception_stubs + 16 * n. The CPU pushes an error code for some vectors only.
.macro exception vector, has_error_code=0
    .balign 16
    .if \has_error_code == 0
    push 0
    .endif
    push \vector
    jmp exception_common
.endm

.balign 16
.global exception_stubs
exception_stubs:
    exception 0
    exception 1
    exception 2
    exception 3
    exception 4
    exception 5
    exception 6
    exception 7
    exception 8, 1
    exception 9
    exception 10, 1
    exception 11, 1
    exception 12, 1
    exception 13, 1
    exception 14, 1
    exception 15
    exception 16
    exception 17, 1
    exception 18
    exception 19
    exception 20
    exception 21, 1
    exception 22
    exception 23
    exception 24
    exception 25
    exception 26
    exception 27
    exception 28
    exception 29, 1
    exception 30, 1
    exception 31
    .balign 16

exception_common:
    mov rdi, [rsp]                  // vector
    mov rsi, [rsp + 8]              // error code
    mov rdx, [rsp + 16]             // rip
    mov rcx, cr2
    cld
    and rsp, -16
    call exception_panic
    ud2

.section .stack, "aw", @nobits
.balign 16
    .skip 64 * 1024
stack_top:
