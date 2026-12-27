# SPDX-License-Identifier: GPL-2.0-or-later
.PHONY: check test boot clean

# Everything except the boot.
check:
	./dev sh -c 'zig fmt --check build.zig kernel tests && zig build test --summary all && tools/build.sh'

test:
	./dev zig build test --summary all

# In QEMU with the loader of first-light. Needs /dev/kvm; tools/boot.sh tcg does not.
boot:
	tools/boot.sh kvm

clean:
	rm -rf build .zig-cache kernel/.zig-cache
