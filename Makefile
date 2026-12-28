# SPDX-License-Identifier: GPL-2.0-or-later
.PHONY: check test cuts boot clean

# Everything except the boot.
check:
	./dev sh -c 'zig fmt --check build.zig kernel store tests && zig build test --summary all && tools/build.sh'

test:
	./dev zig build test --summary all

# The power cut at every place: changes, repair, again, shorter, sequences, left-out. Also damages and counts. "changes" takes some minutes.
WHAT ?= changes
cuts:
	./dev zig build cuts -- $(WHAT)

# In QEMU with the loader of first-light. Needs /dev/kvm; tools/boot.sh tcg does not.
boot:
	tools/boot.sh kvm

clean:
	rm -rf build zig-out .zig-cache kernel/.zig-cache
