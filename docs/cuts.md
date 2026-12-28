# What is left after a cut

The store makes a list of changes on the [model of a disk](plan.md#what-the-disk-promises), and the power fails at every place of it: after each write and after each flush. For each place all disks are tried that are possible then. The store is opened, which repairs it, all files are read and compared with the history of the changes, one more change is made, and the store is opened again. `make cuts` prints the first tables, `make cuts WHAT=repair`, `again`, `left-out` and `damages` the others, and `counts` what each way writes and reads.

The numbers are numbers of possible disks. They do not say how often such a disk comes. Above ten million they are rounded. Where there were too many to try, some were chosen: the oldest and the newest content everywhere, all that differ from these in one or two sectors, and 300 random ones. These places are marked.

8 files, blocks of 512 bytes, a journal of 48 sectors (for the entries 12), a log of 80. Three lists of changes:

- single: each change is confirmed before the next one
- shared: several changes share one confirmation
- rounds: so long that the journal and the log begin again at their first sector

"Checksum" means: in place of all flushes of a change but the last one, see [plan.md](plan.md#ways-to-write).

"Wrong" is content that the file never had at one moment, that belongs to another file, or two files changed together of which only one is new, and the store hands it out as if it were right. "Damage noticed": the store says that it cannot give the file. "Too old": right, but from before the last confirmation.

## Disks that keep their promises

A sector that is not safe is there or not, whatever the order was:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 1470: 930 wrong | 37588: 36692 wrong | 4723: 4032 wrong |
| in place, checksum | 1470: 4 wrong, 946 damage noticed | 37588: 344 wrong, 36497 damage noticed | 4723: 168 wrong, 3922 damage noticed |
| new place | 353: 3 wrong | 3229: 6 wrong | 803: 15 wrong |
| new place, checksum | 742: 12 wrong | 16140: 924 wrong | 2945: 202 wrong |
| journal for everything | 10619: 0 | 375965: 0 | 35177: 0 |
| journal for everything, checksum | 20036: 0 | 916628: 0 | 61811: 0 |
| journal for the entries | 466: 0 | 3250: 0 | 924: 0 |
| journal for the entries, checksum | 3228: 0 | 59916: 0 | 10134: 0 |
| copy on write | 781: 0 | 16149: 0 | 2999: 0 |
| copy on write, checksum | 1574: 0 | 33548: 0 | 6161: 0 |
| only append | 1470: 0 | 72936: 0 | 2205: 0 |

- With both journals, copy on write and only append all files were as they had been at one and the same moment, also files that do not belong together.
- New place: a single file is always whole. All that is wrong are pairs of which one half is there, when the entries of the two are in different sectors. With both entries in one sector it does not happen.
- In place with a checksum: what is wrong are pairs too, each file fits its checksum. Fewer disks are right than without one: if a file is replaced by one of the same size, the old entry with all of the new content is the new file. With a checksum it counts as damaged.

The same, and sectors that were written together with others may also be mixed or unreadable as long as they are not safe:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 574986: 352027 wrong, 55100 damage noticed | 2.8e7: 2.6e7 wrong, 1544593 damage noticed | 712672: 576330 wrong, 71907 damage noticed |
| in place, checksum | 574986: 4 wrong, 407206 damage noticed | 1.8e7: 19479 wrong, 1.8e7 damage noticed (1 places only in part) | 712672: 2800 wrong, 645979 damage noticed |
| new place | 85352: 3 wrong | 5.1e7: 6 wrong | 143423: 15 wrong |
| new place, checksum | 242815: 12 wrong | 3.4e8: 1796280 wrong | 628631: 6546 wrong |
| journal for everything | 6.9e7: 0 | 1.6e12: 0 | 1.4e8: 0 |
| journal for everything, checksum | 1.5e8: 0 | 1.6e12: 0 (1 places only in part) | 3.5e8: 0 |
| journal for the entries | 85507: 0 | 5.1e7: 0 | 137334: 0 |
| journal for the entries, checksum | 1188753: 0 | 7.5e9: 0 | 8432901: 0 |
| copy on write | 242854: 0 | 3.4e8: 0 | 628685: 0 |
| copy on write, checksum | 557795: 0 | 7.4e8: 0 | 1381295: 0 |
| only append | 9929793: 0 | 6.1e10: 0 | 1.1e7: 0 |

If the writes stay in their order and only the end is missing, as when the machine stops and the disk does not:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 176: 45 wrong | 308: 79 wrong | 388: 186 wrong |
| in place, checksum | 176: 53 damage noticed | 308: 99 damage noticed | 388: 4 wrong, 182 damage noticed |
| new place | 135: 2 wrong | 131: 4 wrong | 240: 10 wrong |
| new place, checksum | 158: 2 wrong | 169: 4 wrong | 309: 10 wrong |
| journal for everything | 366: 0 | 229: 0 | 764: 0 |
| journal for everything, checksum | 426: 0 | 268: 0 | 870: 0 |
| journal for the entries | 232: 0 | 145: 0 | 390: 0 |
| journal for the entries, checksum | 332: 0 | 219: 0 | 573: 0 |
| copy on write | 197: 0 | 178: 0 | 363: 0 |
| copy on write, checksum | 231: 0 | 204: 0 | 427: 0 |
| only append | 101: 0 | 165: 0 | 199: 0 |

## Disks that promise less

Also a sector that was written alone may be mixed or unreadable:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 1081434: 563019 wrong, 87669 damage noticed, 168332 does not open | 1.1e8: 7.1e7 wrong, 4421539 damage noticed, 3.2e7 does not open | 5569354: 3444456 wrong, 461031 damage noticed, 1493165 does not open |
| in place, checksum | 1081434: 26 wrong, 650941 damage noticed, 168332 does not open | 2170214: 9151 wrong, 1502564 damage noticed, 400539 does not open (6 places only in part) | 5569354: 49070 wrong, 3878741 damage noticed, 1493165 does not open |
| new place | 86162: 10 wrong, 22 does not open | 5.1e7: 20 wrong, 21 does not open | 205082: 50 wrong, 63 does not open |
| new place, checksum | 486469: 354 wrong, 8 damage noticed, 127 too old | 1.5e9: 8748710 wrong, 10 damage noticed, 2.9e8 too old | 3997124: 60004 wrong, 18 damage noticed, 44 too old |
| journal for everything | 3.2e8: 1 does not open | 4.0e12: 0 | 1.0e9: 3 does not open |
| journal for everything, checksum | 1.5e9: 1 does not open | 4.0e12: 0 (1 places only in part) | 3.8e9: 3 does not open |
| journal for the entries | 86701: 3 does not open | 5.1e7: 0 | 190143: 5 does not open |
| journal for the entries, checksum | 1.2e7: 3 does not open | 3.7e10: 0 | 8.6e7: 5 does not open |
| copy on write | 486547: 0 | 1.5e9: 0 | 3997232: 0 |
| copy on write, checksum | 2485394: 0 | 7.6e9: 0 | 2.0e7: 0 |
| only append | 9929799: 0 | 1.5e11: 0 | 1.1e7: 4 does not open |

Only copy on write is right everywhere, because it has two roots and needs only one. The journals and the log have one start sector. If that one is torn, the store does not open.

A flush keeps nothing. Here most places could be tried only in part, so the table says only what was seen at all:

| Way | older than confirmed | damage noticed | does not open | wrong and not noticed |
|---|---|---|---|---|
| in place | yes | - | - | yes |
| in place, checksum | yes | yes | - | yes |
| new place | yes | - | - | yes |
| new place, checksum | yes | yes | - | yes |
| journal for everything | yes | yes | - | yes |
| journal for everything, checksum | yes | - | - | yes |
| journal for the entries | yes | - | - | yes |
| journal for the entries, checksum | yes | yes | - | yes |
| copy on write | yes | - | - | yes |
| copy on write, checksum | yes | yes | yes | - |
| only append | yes | - | - | - |

Only append reads a log up to the first record that does not fit, and finds an old state. Copy on write with a checksum has nothing older than its two roots, and if neither leads to something whole, the store does not open. All others gave wrong content without a word.

## Cut again

The power fails once more at every place of the repair, or twice; or the change that was lost is made again with the same content and cut at every place too. Runs, not disks, for both kinds of disks that keep their promises, all three lists:

| Way | cut once in the repair | twice | the same change again |
|---|---|---|---|
| in place | 19654 of 20414 | 8343 of 9240 | 15632 of 17116 |
| in place, checksum | 19340 of 19736 | 28860 of 29454 | 68871 of 70306 |
| new place | 64 of 484 | 96 of 726 | 52 of 856 |
| new place, checksum | 1006 of 7248 | 2208 of 19738 | 6290 of 32696 |
| journal for everything | 0 of 3512 | 0 of 12987 | 0 of 14369 |
| journal for everything, checksum | 0 of 56883 | 0 of 125904 | 0 of 55712 |
| journal for the entries | 0 of 1916 | 0 of 7052 | 0 of 2452 |
| journal for the entries, checksum | 0 of 10860 | 0 of 40212 | 0 of 38407 |
| copy on write | 0 of 420 | 0 of 630 | 0 of 804 |
| copy on write, checksum | 0 of 2554 | 0 of 5514 | 0 of 6681 |
| only append | 0 of 12720 | 0 of 41340 | 0 of 53456 |

The wrong ones of "new place" are pairs again. A repair that was cut and begun again always led to the same files as one that was not cut.

## One flush left out

Wrong, too old or noticed, of all; "usual" disks, all three lists, four sizes of the journal and the log. A star: some places only in part.

| Way | Flush left out | changes | cut in the repair | the same change again | only its wait left out: changes |
|---|---|---|---|---|---|
| in place | the last one, before "confirmed" | 6.0e10 of 6.0e10* | 11052 of 11076* | 5667 of 5688* | 287512 of 290491 |
| in place, checksum | the last one, before "confirmed" | 2.8e7 of 2.8e7* | 4938 of 5036* | 1958 of 5725* | 288052 of 290491 |
| new place | after the content | 10161 of 19827 | 338 of 482 | 334 of 538 | 621 of 5579 |
| new place | the last one, before "confirmed" | 4392 of 8857 | 216 of 292 | 147 of 220 | 4436 of 8933 |
| new place, checksum | the last one, before "confirmed" | 1.1e8 of 1.1e8* | 8839 of 9075* | 2074 of 4398* | 284198 of 305561 |
| new place, checksum | after erasing what does not count | 1138 of 19827 | 161 of 916 | 248 of 1995 | 1138 of 19827 |
| journal for everything | before the closing sector | 8779 of 1880118* | 43055 of 54418* | 30093 of 50677* | 2795 of 1714394 |
| journal for everything | the last one, before "confirmed" | 1588940 of 3273246 | 652 of 3164 | 810 of 3220 | 1589064 of 3273498 |
| journal for everything | after copying to its place | 30192 of 1736488 | 66796 of 70015 | 395 of 5549 | 96 of 1676408 |
| journal for everything | after the start sector | 338 of 1689324 | 70 of 3523 | 64 of 9038 | 338 of 1689368 |
| journal for everything, checksum | the last one, before "confirmed" | 2.9e18 of 2.9e18 | 31066 of 33606* | 21029 of 21829 | 4.0e8 of 4.0e8 |
| journal for everything, checksum | after copying to its place | 30192 of 4035914 | 107112 of 116828* | 395 of 25581 | 96 of 3975834 |
| journal for everything, checksum | after the start sector | 768 of 4006958 | 120 of 9123 | 205 of 52134 | 768 of 4007002 |
| journal for the entries | after the content | 0 of 124568 | 0 of 3264 | 0 of 3448 | 0 of 27368 |
| journal for the entries | before the closing sector | 189 of 19496 | 945 of 4427 | 1058 of 5042 | 189 of 20184 |
| journal for the entries | the last one, before "confirmed" | 14151 of 32714 | 1150 of 3739 | 836 of 3070 | 14239 of 32898 |
| journal for the entries | after copying to its place | 96 of 18696 | 2257 of 5433 | 96 of 4824 | 96 of 18834 |
| journal for the entries | after the start sector | 0 of 19214 | 0 of 2960 | 0 of 5484 | 0 of 19306 |
| journal for the entries, checksum | the last one, before "confirmed" | 9.3e9 of 9.4e9* | 59400 of 63310* | 57630 of 59812* | 1.7e7 of 1.8e7 |
| journal for the entries, checksum | after copying to its place | 96 of 291724 | 4815 of 10755 | 186 of 10253 | 96 of 291862 |
| journal for the entries, checksum | after the start sector | 24 of 304212 | 24 of 6115 | 128 of 18130 | 24 of 304304 |
| copy on write | after the content | 10353 of 41283 | 502 of 654 | 587 of 814 | 689 of 22227 |
| copy on write | the last one, before "confirmed" | 18433 of 38373 | 322 of 416 | 204 of 294 | 18464 of 38435 |
| copy on write, checksum | the last one, before "confirmed" | 3.5e9 of 3.5e9* | 7775 of 7892* | 3111 of 4870* | 1228130 of 1269963 |
| copy on write, checksum | after erasing what does not count | 0 of 41283 | 0 of 601 | 19 of 1498 | 0 of 41283 |
| only append | the last one, before "confirmed" | 1.5e16 of 1.5e16 | 2612 of 2960 | 962 of 1213 | 847804 of 3122670 |
| only append | after copying to its place | 28 of 307352 | 48 of 3612 | 56 of 4963 | 0 of 307126 |
| only append | after the start sector | 0 of 308928 | 0 of 2880 | 440 of 11192 | 0 of 308972 |

- For "new place" the pairs of the first table are in all numbers: 24 disks without a checksum, 1138 with one.
- Journal for the entries: the flush after the content can go. The one before the closing sector covers the content as well. So two are enough where [plan.md](plan.md#ways-to-write) has three, and [ext4](existing-systems.md) does it so too: one flush before the commit block.
- Its flush after the start sector shows nothing either, but only as long as the first one is there. Without both, 80 of 130144 disks are wrong.
- After erasing: what does not count and is not erased fits again if the same content is written once more. Only the last kind of cut finds this, and the same is true for the start sector of the log.
- A flush without waiting for the writes before it is as wrong as no flush, only less often. One place shows nothing: the log, after copying.

## One damaged sector

Everything was written and confirmed, and later one sector has changed (one bit in one of its 64 words) or cannot be read. Each sector of the store, one at a time:

| Way | Sector | tried | no effect | noticed | does not open | older state | wrong and not noticed |
|---|---|---|---|---|---|---|---|
| in place | changed | 8256 | 6798 | 23 | 15 | 0 | 1420 |
|  | unreadable | 129 | 90 | 30 | 9 | 0 | 0 |
| in place, checksum | changed | 8256 | 6278 | 1952 | 15 | 0 | 11 |
|  | unreadable | 129 | 90 | 30 | 9 | 0 | 0 |
| new place | changed | 8256 | 6798 | 23 | 15 | 0 | 1420 |
|  | unreadable | 129 | 90 | 30 | 9 | 0 | 0 |
| new place, checksum | changed | 8640 | 6646 | 1433 | 15 | 537 | 9 |
|  | unreadable | 135 | 96 | 23 | 3 | 13 | 0 |
| journal for everything | changed | 17664 | 15996 | 23 | 21 | 204 | 1420 |
|  | unreadable | 276 | 161 | 11 | 63 | 41 | 0 |
| journal for everything, checksum | changed | 17664 | 11609 | 0 | 21 | 5555 | 479 |
|  | unreadable | 276 | 161 | 11 | 6 | 98 | 0 |
| journal for the entries | changed | 10752 | 9213 | 23 | 21 | 47 | 1448 |
|  | unreadable | 168 | 104 | 30 | 18 | 10 | 6 |
| journal for the entries, checksum | changed | 10752 | 7496 | 1408 | 21 | 1827 | 0 |
|  | unreadable | 168 | 104 | 22 | 6 | 36 | 0 |
| copy on write | changed | 9024 | 7557 | 23 | 15 | 9 | 1420 |
|  | unreadable | 141 | 99 | 30 | 9 | 3 | 0 |
| copy on write, checksum | changed | 9024 | 6513 | 1408 | 271 | 832 | 0 |
|  | unreadable | 141 | 99 | 22 | 7 | 13 | 0 |
| only append | changed | 15744 | 8590 | 0 | 21 | 7133 | 0 |
|  | unreadable | 246 | 113 | 0 | 6 | 127 | 0 |

- Never wrong without a word: only append, copy on write with a checksum, journal for the entries with a checksum.
- In place and new place with a checksum: a wrong size of the file, because the entry has no checksum of its own.
- The checksum of the journal for everything is for what is in the journal. After the content was copied to its place nothing protects it.
- An unreadable sector in the journal for the entries, without a checksum: groups before it count, those after it do not, and the blocks of the older entries belong to other files by then.
- With a checksum a damaged sector in the journal or the log looks like a cut. The store goes back to an older state and says nothing.

## Not tried

- Two damaged sectors at once.
- A flush left out on other disks than the usual one.
- More than four sizes of the journal and the log, more than one size of block in this part.
