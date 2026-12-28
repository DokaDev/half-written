# In the machine

The same store in the kernel, on the NVMe disk of QEMU.

## QEMU ended in the middle

The kernel makes the changes of a [list](cuts.md) again and again, and QEMU is ended from outside with SIGKILL. The next start repairs the store, reads all files and goes on with the changes, until the next cut. What each file may be is worked out from the list and not asked from the store. Where the cut fell is read from the record that QEMU keeps of all writes and flushes.

Blocks of 512 bytes: one cut after each of the first 70 entries of the record, with TCG 25, in random order. Blocks of 4096 bytes: 40 cuts at random moments. The disk was slowed down to 50 writes a second for the first and 200 for the second, so that cuts fall between writes that belong together.

|  | block | list | Way | looked at | right | wrong, not noticed | one of two files old | cut before a change | between writes | before the end of a flush | in the start |
|---|---|---|---|---|---|---|---|---|---|---|---|
| KVM | 512 | single | in place | 69 | 57 | 12 | 0 | 29 | 27 | 13 | 0 |
| KVM | 512 | single | new place | 70 | 70 | 0 | 0 | 19 | 27 | 24 | 0 |
| KVM | 512 | single | journal for everything | 56 | 56 | 0 | 0 | 11 | 35 | 10 | 0 |
| KVM | 512 | single | journal for the entries | 65 | 65 | 0 | 0 | 13 | 40 | 11 | 1 |
| KVM | 512 | single | copy on write | 70 | 70 | 0 | 0 | 17 | 31 | 22 | 0 |
| KVM | 512 | single | only append | 68 | 68 | 0 | 0 | 22 | 17 | 29 | 0 |
| KVM | 4096 | shared | in place | 40 | 23 | 16 | 1 | 4 | 36 | 0 | 0 |
| KVM | 4096 | shared | new place | 40 | 38 | 0 | 2 | 9 | 31 | 0 | 0 |
| KVM | 4096 | shared | journal for everything | 35 | 35 | 0 | 0 | 0 | 33 | 1 | 1 |
| KVM | 4096 | shared | journal for the entries | 39 | 39 | 0 | 0 | 5 | 33 | 1 | 0 |
| KVM | 4096 | shared | copy on write | 40 | 40 | 0 | 0 | 4 | 36 | 0 | 0 |
| KVM | 4096 | shared | only append | 39 | 39 | 0 | 0 | 9 | 23 | 4 | 3 |
| TCG | 512 | single | in place | 22 | 18 | 4 | 0 | 7 | 9 | 6 | 0 |
| TCG | 512 | single | new place | 25 | 25 | 0 | 0 | 3 | 14 | 8 | 0 |
| TCG | 512 | single | journal for everything | 21 | 21 | 0 | 0 | 4 | 12 | 5 | 0 |
| TCG | 512 | single | journal for the entries | 21 | 21 | 0 | 0 | 3 | 15 | 3 | 0 |
| TCG | 512 | single | copy on write | 24 | 24 | 0 | 0 | 6 | 12 | 6 | 0 |
| TCG | 512 | single | only append | 22 | 22 | 0 | 0 | 12 | 3 | 6 | 1 |

- Wrong only where cuts can make it wrong: over the old content, and with new blocks for two files that belong together. All of these cuts fell between writes.
- The files were looked at fewer times than there were cuts, because the next cut can come before they are read.
- No write was there only in part.
- In no run did the store say that something confirmed is missing.

What this does not show: whether the flushes are needed. What QEMU has written stays with the host when only QEMU ends, flushed or not. For that see the [cuts in the model](cuts.md#one-flush-left-out). The numbers are no rates either, because the disk was slowed down on purpose.
