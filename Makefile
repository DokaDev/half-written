# SPDX-License-Identifier: GPL-2.0-or-later
.PHONY: check test cuts boot store-mistakes driver-mistakes clean

# Everything except the boot.
check:
	./dev sh -c 'zig fmt --check build.zig kernel store tests && zig build test --summary all && tools/build.sh'

test:
	./dev zig build test --summary all

# The power cut at every place: changes, repair, again, shorter, sequences, left-out.
# Also damages, nonsense and counts. "changes" takes some minutes.
WHAT ?= changes
cuts:
	./dev zig build cuts -- $(WHAT)

# In QEMU with the loader of uefi-elf-loader. Needs /dev/kvm; tools/boot.sh tcg does not.
boot:
	tools/boot.sh kvm

# Mistakes in the store and in the program that cuts, one at a time in a copy: which tests notice them. About 40 minutes with five processors.
store-mistakes:
	./dev tests/mistakes.py

# Mistakes in the driver, one at a time in a copy: which of its runs notice them. 15 to 20 minutes.
driver-mistakes:
	tools/mistakes.py kvm

clean:
	rm -rf build zig-out .zig-cache kernel/.zig-cache
