# SPDX-License-Identifier: GPL-2.0-or-later
.PHONY: check boot clean

# Everything except the boot.
check:
	./dev sh -c 'zig fmt --check kernel && tools/build.sh'

# In QEMU with the loader of first-light. Needs /dev/kvm; tools/boot.sh tcg does not.
boot:
	tools/boot.sh kvm

clean:
	rm -rf build kernel/.zig-cache
