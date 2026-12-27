#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the loader of first-light, the kernel and the image the machine starts from, build/boot.img.
# Runs inside the toolchain container.
set -eu
cd "$(dirname "$0")/.."
(cd first-light && zig build loader)
(cd kernel && zig build --prefix ../build/kernel)
first-light/tools/mkimage.sh build/boot.img first-light/zig-out/bin/BOOTX64.efi build/kernel/bin/kernel.elf
