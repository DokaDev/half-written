# In the machine

The same store in the kernel, on the NVMe disk of QEMU.

## Disks made from the record

QEMU records what the kernel writes and flushes while it goes through a list of changes. From that record disks are made as a cut would have left them, by the rules of the [usual disk](plan.md#what-the-disk-promises). The kernel opens each one, reads all files, makes one more change and starts again. An ordinary program with the same store does the same with a copy, and at the end the files, every write, wait and flush, and what is left on the disk are compared. Reads are not.

With KVM, all 14 ways, three lists, blocks of 512 and of 4096 bytes: 84 runs, 49317 disks, 1014786 operations, and no difference. For each run the number of disks, what was not right of them ("noticed" or handed out as if it were right), and in brackets at how many of the places all possible disks were made. At the others it is a sample.

| Way | 512, single | 512, shared | 512, rounds | 4096, single | 4096, shared | 4096, rounds |
|---|---|---|---|---|---|---|
| in place | 286: 168 wrong (43/47) | 549: 418 wrong (13/32) | 691: 519 wrong (69/87) | 850: 552 wrong (18/47) | 826: 597 wrong (5/32) | 930: 655 wrong (25/87) |
| in place, checksum | 286: 175 noticed, 3 wrong (43/47) | 549: 418 noticed, 8 wrong (13/32) | 696: 514 noticed, 18 wrong (69/87) | 851: 615 noticed (18/47) | 826: 606 noticed, 2 wrong (5/32) | 937: 728 noticed, 13 wrong (25/87) |
| new place | 149: 2 wrong (59/60) | 237: 4 wrong (19/24) | 340: 10 wrong (88/92) | 590: 2 wrong (41/60) | 384: 4 wrong (12/24) | 922: 10 wrong (63/92) |
| new place, checksum | 243: 10 wrong (45/47) | 337: 28 wrong (11/21) | 595: 61 wrong (60/74) | 882: 13 wrong (16/47) | 525: 18 wrong (4/21) | 748: 31 wrong (24/74) |
| journal for everything | 1001: 0 (82/111) | 770: 0 (19/46) | 1490: 0 (122/168) | 467: 0 (49/112) | 483: 0 (13/46) | 338: 0 (70/164) |
| journal for everything, checksum | 1207: 0 (59/98) | 837: 0 (13/43) | 1836: 0 (92/150) | 523: 0 (25/99) | 522: 0 (7/43) | 372: 0 (32/145) |
| journal for the entries | 436: 0 (94/101) | 375: 0 (23/34) | 770: 0 (118/135) | 340: 0 (54/101) | 291: 0 (16/34) | 533: 0 (68/144) |
| journal for the entries, content over the old | 439: 141 wrong (92/99) | 371: 194 wrong (25/36) | 758: 461 wrong (125/142) | 319: 125 wrong (57/99) | 319: 161 wrong (16/36) | 309: 164 wrong (65/151) |
| journal for the entries, checksum | 617: 0 (74/88) | 446: 0 (17/31) | 1031: 0 (90/117) | 401: 0 (30/88) | 333: 0 (10/31) | 307: 0 (28/126) |
| copy on write | 260: 0 (71/73) | 344: 0 (17/27) | 592: 0 (96/110) | 909: 0 (42/73) | 519: 0 (10/27) | 774: 0 (60/110) |
| copy on write, checksum | 400: 0 (55/60) | 414: 0 (11/24) | 817: 0 (70/92) | 604: 0 (18/60) | 604: 0 (4/24) | 960: 0 (26/92) |
| copy on write, both roots kept | 260: 0 (71/73) | 342: 0 (17/27) | 604: 0 (101/115) | 872: 0 (43/73) | 524: 0 (10/27) | 861: 0 (58/115) |
| copy on write, both roots kept, checksum | 400: 0 (55/60) | 412: 0 (11/24) | 818: 0 (75/97) | 593: 0 (19/60) | 609: 0 (4/24) | 1059: 0 (23/97) |
| only append | 229: 0 (33/35) | 297: 0 (10/18) | 417: 0 (53/59) | 394: 0 (19/31) | 358: 0 (7/18) | 601: 0 (37/55) |

- The ways that are always right in the [model](cuts.md) are so here too, on every disk.
- What the wrong ones are was looked at in four runs. New place, two runs: only two files that belong together, one of them old. Their entries are in different sectors. In place with a checksum, one run: the same, each file fits its own checksum. Content over the old, one run of 761 disks: 356 with old and new content mixed, 82 with content that no change ever wrote, 25 with one of two files old. Never content of another file.
- The next change worked on every disk and was there after another start.
- Another run can give slightly different numbers. A guess: the disk of QEMU does not always end the writes in the same order.

With TCG, the list "single" and blocks of 512 bytes: 14 runs, 6210 disks, 169255 operations, no difference either.

| Way | 512, single |
|---|---|
| in place | 286: 168 wrong (43/47) |
| in place, checksum | 286: 175 noticed, 3 wrong (43/47) |
| new place | 149: 2 wrong (59/60) |
| new place, checksum | 243: 10 wrong (45/47) |
| journal for everything | 1001: 0 (82/111) |
| journal for everything, checksum | 1210: 0 (59/98) |
| journal for the entries | 436: 0 (94/101) |
| journal for the entries, content over the old | 439: 141 wrong (92/99) |
| journal for the entries, checksum | 612: 0 (74/88) |
| copy on write | 260: 0 (71/73) |
| copy on write, checksum | 399: 0 (55/60) |
| copy on write, both roots kept | 260: 0 (71/73) |
| copy on write, both roots kept, checksum | 400: 0 (55/60) |
| only append | 229: 0 (33/35) |

## QEMU ended in the middle

The kernel makes the changes of a [list](cuts.md) again and again, and QEMU is ended from outside with SIGKILL. The next start repairs the store, reads all files and goes on with the changes, until the next cut. What each file may be is worked out from the list and not asked from the store. Where the cut fell is read from the record that QEMU keeps of all writes and flushes.

Blocks of 512 bytes: one cut after each of the first 70 entries of the record, with TCG 25, in random order. That was the aim: 58 to 63 of the 70 fell exactly there, with TCG 18 to 22 of the 25. Blocks of 4096 bytes: 40 cuts at random moments. The disk was slowed down to 50 writes a second for the first and 200 for the second, so that cuts fall between writes that belong together.

|  | block | list | Way | looked at | right | wrong, not noticed | one of two files old | cut before a change | between or in writes | before the end of a flush | in the start |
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

- Wrong only where cuts can make it wrong: over the old content, and with new blocks for two files that belong together. All of these cuts fell between or in writes.
- The files were looked at fewer times than there were cuts. The next cut can come before they are read, and a cut before the first change or while the store is made is not counted.
- No write was there only in part. Seven whole ones were on the disk and not in the record: QEMU writes first the disk and then the record.
- In no run did the store say that something confirmed is missing.

What this does not show: whether the flushes are needed. What QEMU has written stays with the host when only QEMU ends, flushed or not. For that see the [cuts in the model](cuts.md#one-flush-left-out). The numbers are no rates either, because the disk was slowed down on purpose.
