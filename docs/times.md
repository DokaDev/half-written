# Times

How long changes and starts take in the kernel, on the NVMe disk of QEMU with KVM. All numbers are ms.

- Reads, writes and flushes go past the memory of the host to its disk. The file behind the disk was written once before, so that no time contains the search for free space.
- Each number is the median of 101 rounds. For the changes one round before them is not counted. A new start of the machine for each way, nothing else of this work running.
- All of it was done three times, the second table twice. One number: the runs differ by less than a tenth, and it is the middle one. Several numbers: the runs in their order.
- `tools/times.sh kvm` repeats it in 10 to 11 minutes and leaves all lines in `build/times.txt`, with the lowest, the highest and the quarters.

## The disk without a store

|  | median | lowest quarter ends at | highest quarter begins at |
|---|---|---|---|
| write 512 | 0.29, 0.27, 0.30 | 0.24 | 0.33 |
| flush after a write of 512 | 8.3 | 8.2 | 8.4 |
| write 4096 | 0.27, 0.29, 0.31 | 0.24 | 0.34 |
| flush after a write of 4096 | 8.3 | 8.2 | 8.4 |
| write 57344 | 0.32, 0.36, 0.30 | 0.26 | 0.41 |
| flush after a write of 57344 | 8.3 | 8.2 | 8.4 |
| flush after nothing | 0.05, 0.03, 0.05 | 0.03 | 0.06 |

In this table the quarters are the lowest and the highest of the three runs.

What a flush takes does not depend on how much was written before it, but on where. In runs two and three:

| Writes of 512 bytes and one flush | median of each run |
|---|---|
| 1 at a new place | 8.4, 8.4 |
| 1 at the same place | 8.3, 8.3 |
| 2 side by side | 8.3, 8.4 |
| 4 side by side | 8.4, 8.4 |
| 2 new places, 64 KiB apart | 16.7, 16.7 |
| 2 new places, 8 MiB apart | 8.4, 16.7 |
| 1 new place and 1 the same, 64 KiB apart or more | 16.7, 8.3 |
| 1 new place and 1 the same, 8 MiB apart | 8.4, 16.7 |

- Writes side by side, up to four of them: a median of 8.3 or 8.4 in both runs, for the flush and the writes together.
- Two places apart from each other: 8.3 or twice as much, and for the same places it can change from one run to the next. Two shorter tries before gave the same picture.
- A disk with 7200 turns a minute needs 8.33 for one turn. So this may be waiting for one turn or two. That is a guess: the host is a virtual machine itself, and what is below its disk is not known.

## Changes

64 files, all written before. Blocks of 4096 bytes, the journal and the log 4096 sectors or more. The content of one file after the other is replaced, and after 1, 8 or 64 of them comes one confirmation. The time is that of all of them together with the confirmation. How often each way writes and flushes for it: [counts.md](counts.md).

Files of 100 bytes:

| Way | 1 for one | 8 for one | 64 for one |
|---|---|---|---|
| in place | 16.6, 9.0, 16.7 | 16.7, 14.4, 16.8 | 16.7, 16.7, 25.0 |
| in place, checksum | 16.6, 16.7, 8.4 | 16.8, 16.8, 8.5 | 16.7, 25.0, 16.7 |
| new place | 16.7 | 16.7 | 25.0, 25.0, 33.3 |
| new place, checksum | 16.7, 16.7, 8.4 | 16.7, 16.8, 8.5 | 23.9, 30.3, 32.1 |
| journal for everything | 16.7 | 16.9 | 26.3 |
| journal for everything, checksum | 8.4 | 8.5 | 18.0 |
| journal for the entries | 16.7 | 16.7 | 33.3 |
| journal for the entries, content over the old | 16.7 | 16.7 | 33.3 |
| journal for the entries, checksum | 8.4 | 8.5 | 26.1 |
| copy on write | 25.0, 16.7, 16.7 | 25.0, 16.7, 16.7 | 25.0 |
| copy on write, checksum | 16.7, 25.0, 16.7 | 16.8, 25.0, 16.8 | 24.0, 31.2, 30.8 |
| copy on write, both roots kept | 25.0 | 24.9 | 25.1, 27.7, 33.3 |
| copy on write, both roots kept, checksum | 16.7 | 16.8 | 26.7 |
| only append | 8.3 | 8.5 | 18.0 |

Files of 57344 bytes:

| Way | 1 for one | 8 for one | 64 for one |
|---|---|---|---|
| in place | 10.3, 8.6, 8.7 | 18.6 | 50.0, 49.9, 56.9 |
| in place, checksum | 8.6, 8.7, 15.6 | 18.6 | 58.3 |
| new place | 13.9, 16.5, 16.6 | 16.7 | 58.3, 58.3, 66.6 |
| new place, checksum | 8.9 | 18.6 | 64.9, 64.0, 56.9 |
| journal for everything | 16.9 | 18.7 | 530 |
| journal for everything, checksum | 8.6 | 11.7, 10.5, 11.4 | 507 |
| journal for the entries | 16.7, 16.7, 24.1 | 24.9 | 58.4 |
| journal for the entries, content over the old | 16.7 | 24.9 | 58.4, 58.6, 66.5 |
| journal for the entries, checksum | 8.6, 16.7, 8.7 | 18.7 | 60.9 |
| copy on write | 16.8 | 25.0 | 58.2 |
| copy on write, checksum | 16.7 | 21.5 | 65.5 |
| copy on write, both roots kept | 24.9, 16.8, 24.9 | 25.0 | 66.6, 74.9, 74.9 |
| copy on write, both roots kept, checksum | 16.7 | 19.2, 20.9, 21.4 | 70.3 |
| only append | 8.6 | 11.6 | 117 |

- 8 small changes for one confirmation take as long as one.
- With one flush for each confirmation, 8.3 is the lowest median. Only append and the two journals with a checksum had it for one small change in all three runs.
- In place, and new place with a checksum, need one flush too, but write to two places apart from each other. They took 8.4 to 16.7. Copy on write with a checksum writes to three places for one flush and took 16.7 to 25.0. So between ways with the same number of flushes a single run can show a difference that the next one does not.
- Not explained: the journal for the entries with a checksum also writes to two places, the content to its own and the entries to the journal. For small files it took 8.3 to 8.4 all the same, for one large file 16.7 in one of the runs.
- Two flushes, small files: 16.7 with the journals and with new place, 16.7 to 25.0 with copy on write.
- 64 large files for one confirmation are 3.5 MiB, more than fits into the journal. The journal for everything is emptied several times on the way and writes all content twice, in about 990 commands instead of about 70. It takes 530 against 58. That the commands are the reason was not tried by itself.

## Starts

60 files of 100 bytes. One change was confirmed just before each start, so that a journal has something to copy to its place.

| Way | journal or log, in sectors | ms |
|---|---|---|
| in place | - | 0.47, 0.59, 0.52 |
| in place, checksum | - | 0.51 |
| new place | - | 0.49, 0.48, 0.56 |
| new place, checksum | - | 5.1 |
| journal for everything | 256 | 24.7 |
|  | 1024 | 23.1 |
|  | 4096 | 29.5, 22.0, 22.8 |
| journal for everything, checksum | 256 | 24.7 |
|  | 1024 | 23.0 |
|  | 4096 | 29.1 |
| journal for the entries | 256 | 16.3 |
|  | 1024 | 16.0, 14.6, 14.6 |
|  | 4096 | 15.8 |
| journal for the entries, content over the old | 256 | 17.6 |
|  | 1024 | 15.8 |
|  | 4096 | 15.8 |
| journal for the entries, checksum | 256 | 15.5 |
|  | 1024 | 13.8 |
|  | 4096 | 13.8 |
| copy on write | - | 3.2 |
| copy on write, checksum | - | 3.4 |
| copy on write, both roots kept | - | 3.3 |
| copy on write, both roots kept, checksum | - | 3.7 |
| only append | 1216 | 32.1, 37.9, 38.0 |
|  | 1984 | 54.1 |
|  | 5056 | 85.2 |

- Without a journal or log there is nothing to repair and only the table to read. New place with a checksum has two places for each sector of the table, and also reads the content that the last entries point to.
- A journal is copied to its place with two flushes. How much of the time they take was not measured.
- Only append reads its whole log.
