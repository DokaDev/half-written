# half-written

Research notes: what is left on a disk if the power fails while a file is being written, x86_64.
The same changes of the same files, written in several ways, and the power cut at every place.

2026-12-27: started. Nothing is tried yet.

## Questions

- What does a disk promise about a write that was cut off, about the order of writes, and from when on is a write there to stay?
- A file is overwritten in place and the power fails. What can be in it afterwards, and does anybody notice?
- Which ways of writing leave either the old file or the new one after every cut? What about a change of two files that belong together?
- Which of the flushes are needed? What goes wrong if one of them is left out?
- A checksum in place of a flush: what does it catch, and what not?
- What if the power fails again while the store is being repaired?
- Can a file show what belonged to another one, or to one that was removed?
- What does each way take: writes, bytes, flushes, reads at the next start?
- What is left if the disk does not keep its promises?

Not looked at: directories and rights, disks that wear out or lose old data, several disks, several writers at once, encryption.

## Known before the start

- From the notes of [first-light](https://github.com/DokaDev/first-light): after the loader has left the firmware there is no driver for a disk. The direct map holds memory only, so the kernel has to map the registers of a device itself.
- The NVMe disk of QEMU 10.0.13 reports a write cache and promises that one logical block is written whole. The bit that asks for a write to go past the cache (`FUA`) is defined in its [header](https://github.com/qemu/qemu/blob/v10.0.13/include/block/nvme.h#L741) and used nowhere in the [device](https://github.com/qemu/qemu/blob/v10.0.13/hw/nvme/ctrl.c).
- QEMU can write down every write and every flush that reaches a disk, in their order and with their data ([blklogwrites](https://github.com/qemu/qemu/blob/v10.0.13/block/blklogwrites.c)).

What is to be tried and how: [plan.md](docs/plan.md).

GPL-2.0-or-later.
