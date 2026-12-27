/* SPDX-License-Identifier: GPL-2.0-or-later */
ENTRY(_start)

PHDRS
{
    code     PT_LOAD FLAGS(5); /* read, execute */
    constant PT_LOAD FLAGS(4); /* read */
    variable PT_LOAD FLAGS(6); /* read, write */
    stack    PT_LOAD FLAGS(6);
}

SECTIONS
{
    . = 0xffffffff80000000;
    .text : { *(.text.entry) *(.text .text.*) } :code

    . = ALIGN(4096);
    .rodata : { *(.rodata .rodata.*) *(.data.rel.ro .data.rel.ro.*) *(.got .got.plt) } :constant

    . = ALIGN(4096);
    .data : { *(.data .data.*) } :variable
    .bss : { *(.bss .bss.*) *(COMMON) } :variable

    /* The loader maps no gaps. This one is the page below the stack: running over its end
       is a fault, not another value of a variable. */
    . = ALIGN(4096) + 4096;
    .stack (NOLOAD) : { *(.stack) } :stack

    /DISCARD/ : { *(.eh_frame .eh_frame.*) *(.note .note.*) }
}
