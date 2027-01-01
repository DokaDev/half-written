#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the loader of uefi-elf-loader, the kernel and the image the machine starts from, build/boot.img.
# Runs inside the toolchain container.
set -eu
cd "$(dirname "$0")/.."
(cd uefi-elf-loader && zig build loader)
(cd kernel && zig build --prefix ../build/kernel)
uefi-elf-loader/tools/mkimage.sh build/boot.img uefi-elf-loader/zig-out/bin/BOOTX64.efi build/kernel/bin/kernel.elf
