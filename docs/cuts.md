# What is left after a cut

The store makes a list of changes on the [model of a disk](plan.md#what-the-disk-promises), and the power fails at every place of it: after each write and after each flush. For each place all disks are covered that are possible then. One run of the store stands for all disks that differ only in sectors it has not read, so there are far fewer runs than disks. On a short list this found the same as trying each disk by itself. The store is opened, which repairs it, all files are read and compared with the history of the changes, one more change is made, and the store is opened again. `make cuts` prints the first tables, `make cuts WHAT=repair`, `again`, `shorter`, `sequences`, `left-out`, `damages` and `nonsense` the others. What each way writes and reads: [counts.md](counts.md).

The numbers are numbers of possible disks. They do not say how often such a disk comes. Above ten million they are rounded. Where one place needed more than 20000 runs (for the short sequences 2000, with a flush left out 5000), some disks were chosen: the oldest and the newest content everywhere, all that differ from these in one or two sectors, and 300 random ones. These places are marked.

8 files, blocks of 512 bytes, a journal of 48 sectors (for the entries 12), a log of 80. Three lists of changes:

- single: each change is confirmed before the next one
- shared: several changes share one confirmation
- rounds: so long that the journal and the log begin again at their first sector

"Both roots kept": copy on write, and also what the older root leads to is not written over until one more change is confirmed.

"Checksum" means: in place of all flushes of a change but the last one, see [plan.md](plan.md#ways-to-write).

"Wrong" is content that the file never had at one moment, that belongs to another file, or two files changed together of which only one is new, and the store hands it out as if it were right. Also counted there: the change made after the cut fails, is lost or spoils another file. "Damage noticed": the store says that it cannot give the file. "Too old": right, but from before the last confirmation.

## Disks that keep their promises

A sector that is not safe is there or not, whatever the order was:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 1358: 864 wrong | 36150: 35358 wrong | 4551: 3921 wrong |
| in place, checksum | 1358: 4 wrong, 880 damage noticed | 36150: 344 wrong, 35148 damage noticed | 4551: 168 wrong, 3811 damage noticed |
| new place | 313: 3 wrong | 3009: 6 wrong | 733: 15 wrong |
| new place, checksum | 702: 12 wrong | 15920: 924 wrong | 2875: 202 wrong |
| journal for everything | 10475: 0 | 374613: 0 | 34973: 0 |
| journal for everything, checksum | 19892: 0 | 915276: 0 | 61607: 0 |
| journal for the entries | 1563: 0 | 24889: 0 | 4529: 0 |
| journal for the entries, content over the old | 1563: 295 wrong | 11587: 10045 wrong | 4469: 2907 wrong |
| journal for the entries, checksum | 3188: 0 | 59696: 0 | 10072: 0 |
| copy on write | 741: 0 | 15929: 0 | 2929: 0 |
| copy on write, checksum | 1534: 0 | 33328: 0 | 6091: 0 |
| copy on write, both roots kept | 745: 0 | 15929: 0 | 2963: 0 |
| copy on write, both roots kept, checksum | 1538: 0 | 33328: 0 | 6125: 0 |
| only append | 1326: 0 | 70262: 0 | 2001: 0 |

- With both journals, copy on write and only append all files were as they had been at one and the same moment, also files that do not belong together.
- Journal for the entries, content over the old: a file that is written over can be partly new, although its entry is right. In a list that only makes files, appends and removes, nothing was wrong. [ext4](existing-systems.md) writes in this order if nothing else is asked for.
- New place: a single file is always whole. All that is wrong are pairs of which one half is there, when the entries of the two are in different sectors. With both entries in one sector it does not happen.
- In place with a checksum: what is wrong are pairs too, each file fits its checksum. Fewer disks are right than without one: if a file is replaced by one of the same size, the old entry with all of the new content is the new file. With a checksum it counts as damaged.

The same, and sectors that were written together with others may also be mixed or unreadable as long as they are not safe:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 565361: 346708 wrong, 54071 damage noticed | 1.1e8: 1.1e8 wrong, 3408166 damage noticed | 702945: 570937 wrong, 70866 damage noticed |
| in place, checksum | 565361: 4 wrong, 400858 damage noticed | 1530513: 105 wrong, 1370873 damage noticed (4 places only in part) | 702945: 2800 wrong, 639544 damage noticed |
| new place | 82102: 3 wrong | 5.1e7: 6 wrong | 139396: 15 wrong |
| new place, checksum | 239565: 12 wrong | 3.4e8: 1796280 wrong | 624604: 6546 wrong |
| journal for everything | 6.9e7: 0 | 1.6e12: 0 | 1.4e8: 0 |
| journal for everything, checksum | 1.5e8: 0 | 1.6e12: 0 (1 places only in part) | 3.5e8: 0 |
| journal for the entries | 554910: 0 | 2.6e9: 0 | 3071828: 0 |
| journal for the entries, content over the old | 556056: 2972 wrong, 1219 damage noticed | 1.7e8: 1.5e8 wrong, 1.3e7 damage noticed | 1450637: 451868 wrong, 140396 damage noticed |
| journal for the entries, checksum | 1185503: 0 | 7.5e9: 0 | 8428999: 0 |
| copy on write | 239604: 0 | 3.4e8: 0 | 624658: 0 |
| copy on write, checksum | 554545: 0 | 7.4e8: 0 | 1377268: 0 |
| copy on write, both roots kept | 240034: 0 | 3.4e8: 0 | 575675: 0 |
| copy on write, both roots kept, checksum | 555359: 0 | 7.4e8: 0 | 1272401: 0 |
| only append | 9851043: 0 | 6.1e10: 0 | 1.0e7: 0 |

If the writes stay in their order and only the end is missing, as when the machine stops and the disk does not:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 163: 45 wrong | 247: 64 wrong | 357: 176 wrong |
| in place, checksum | 163: 53 damage noticed | 247: 81 damage noticed | 357: 4 wrong, 172 damage noticed |
| new place | 125: 2 wrong | 96: 4 wrong | 216: 10 wrong |
| new place, checksum | 148: 2 wrong | 134: 4 wrong | 285: 10 wrong |
| journal for everything | 353: 0 | 182: 0 | 733: 0 |
| journal for everything, checksum | 413: 0 | 221: 0 | 839: 0 |
| journal for the entries | 275: 0 | 155: 0 | 470: 0 |
| journal for the entries, content over the old | 272: 77 wrong | 163: 81 wrong | 490: 271 wrong |
| journal for the entries, checksum | 322: 0 | 184: 0 | 553: 0 |
| copy on write | 187: 0 | 143: 0 | 339: 0 |
| copy on write, checksum | 221: 0 | 169: 0 | 403: 0 |
| copy on write, both roots kept | 188: 0 | 143: 0 | 356: 0 |
| copy on write, both roots kept, checksum | 222: 0 | 169: 0 | 420: 0 |
| only append | 88: 0 | 104: 0 | 168: 0 |

## Disks that promise less

Also a sector that was written alone may be mixed or unreadable:

| Way | single | shared | rounds |
|---|---|---|---|
| in place | 2168309: 1305440 wrong, 201674 damage noticed, 165082 does not open | 5687534: 4068371 wrong, 466283 damage noticed, 647619 does not open (5 places only in part) | 8980329: 6170174 wrong, 747153 damage noticed, 1877135 does not open |
| in place, checksum | 2168309: 26 wrong, 1507367 damage noticed, 165082 does not open | 4625034: 22966 wrong, 3624409 damage noticed, 485170 does not open (6 places only in part) | 4292829: 26222 wrong, 3550573 damage noticed, 564787 does not open (2 places only in part) |
| new place | 82912: 10 wrong, 22 does not open | 5.1e7: 20 wrong, 21 does not open | 201052: 50 wrong, 63 does not open |
| new place, checksum | 483219: 354 wrong, 8 damage noticed, 127 too old | 1.5e9: 8748710 wrong, 10 damage noticed, 2.9e8 too old | 3993094: 60004 wrong, 18 damage noticed, 44 too old |
| journal for everything | 3.2e8: 1 does not open | 4.0e12: 0 | 1.0e9: 3 does not open |
| journal for everything, checksum | 1.5e9: 1 does not open | 4.0e12: 0 (1 places only in part) | 3.8e9: 3 does not open |
| journal for the entries | 2479158: 3 does not open | 6.4e9: 0 | 1.5e7: 5 does not open |
| journal for the entries, content over the old | 2479248: 31259 wrong, 12591 damage noticed, 3 does not open | 4.1e8: 3.8e8 wrong, 3.2e7 damage noticed | 1.5e7: 1.0e7 wrong, 2474588 damage noticed, 5 does not open |
| journal for the entries, checksum | 1.2e7: 3 does not open | 3.7e10: 0 | 8.6e7: 5 does not open |
| copy on write | 483297: 0 | 1.5e9: 0 | 3993202: 0 |
| copy on write, checksum | 2482144: 0 | 7.6e9: 0 | 2.0e7: 0 |
| copy on write, both roots kept | 483397: 0 | 1.5e9: 0 | 3994007: 0 |
| copy on write, both roots kept, checksum | 2482244: 0 | 7.6e9: 0 | 2.0e7: 0 |
| only append | 9851049: 0 | 1.5e11: 0 | 1.0e7: 4 does not open |

Only copy on write is right everywhere, because it has two roots and needs only one. The journals and the log have one start sector. If that one is torn, the store does not open.

A flush keeps nothing. Here nearly half of the places could be tried only in part, so the table says only what was seen at all:

| Way | older than confirmed | damage noticed | does not open | wrong and not noticed |
|---|---|---|---|---|
| in place | yes | - | - | yes |
| in place, checksum | yes | yes | - | yes |
| new place | yes | - | - | yes |
| new place, checksum | yes | yes | - | yes |
| journal for everything | yes | yes | - | yes |
| journal for everything, checksum | yes | yes | - | yes |
| journal for the entries | yes | yes | - | yes |
| journal for the entries, content over the old | yes | yes | - | yes |
| journal for the entries, checksum | yes | yes | - | yes |
| copy on write | yes | - | - | yes |
| copy on write, checksum | yes | yes | yes | - |
| copy on write, both roots kept | yes | - | - | yes |
| copy on write, both roots kept, checksum | yes | yes | yes | - |
| only append | yes | yes | - | - |

Only append reads a log up to the first record that does not fit, finds an old state, and says that something is missing if there is a later record behind it. Copy on write with a checksum has nothing older than its two roots, and if neither leads to something whole, the store does not open. The journal for the entries with a checksum gave no wrong content, but in 125 of the chosen disks the next change was confirmed and then gone. In place and new place with a checksum: every file whole, but one of two that belong together old. The ways without a checksum, but for only append, and the journal for everything with one gave wrong content that nobody notices, also content of other files.

## Cut again

The power fails once more in the repair, or twice; or the change that was lost is made again with the same content; or a new file of 40 bytes is made. These changes are cut too. The first cut is just before a flush or at the end, the second just before a flush: what can be on the disk at another place can be there at the next one of these too, because only a flush takes anything away. Runs, not disks, for both kinds of disks that keep their promises, all three lists. The first number is all that is not right, also what is noticed or too old. With a star: some places only in part.

| Way | cut once in the repair | twice | the same change again | a shorter change after it |
|---|---|---|---|---|
| in place | 5910 of 6516* | 8715 of 9624* | 16225 of 17718* | 5572 of 6509* |
| in place, checksum | 20132 of 20536* | 30048 of 30654* | 69879 of 71322* | 43909 of 44519* |
| new place | 64 of 484 | 96 of 726 | 52 of 856 | 32 of 872 |
| new place, checksum | 1006 of 7248 | 2208 of 19738 | 6290 of 32696 | 270 of 9603 |
| journal for everything | 0 of 3512 | 0 of 12987 | 0 of 16238 | 0 of 21121 |
| journal for everything, checksum | 0 of 56883* | 0 of 125904* | 0 of 57024* | 0 of 110647* |
| journal for the entries | 0 of 1588 | 0 of 5854 | 0 of 1742 | 0 of 1874 |
| journal for the entries, content over the old | 3486 of 5174 | 12842 of 19054 | 9934 of 11950 | 3392 of 5466 |
| journal for the entries, checksum | 0 of 11015 | 0 of 40801 | 0 of 38968 | 0 of 25663 |
| copy on write | 0 of 420 | 0 of 630 | 0 of 804 | 0 of 840 |
| copy on write, checksum | 0 of 2554 | 0 of 5514 | 0 of 6681 | 0 of 5268 |
| copy on write, both roots kept | 0 of 420 | 0 of 630 | 0 of 804 | 0 of 840 |
| copy on write, both roots kept, checksum | 0 of 2420 | 0 of 5214 | 0 of 6766 | 0 of 4842 |
| only append | 0 of 12720 | 0 of 41340 | 0 of 53456* | 0 of 58719 |

The wrong ones of "new place" are pairs again. Where the result was right or noticed, a repair that was cut and begun again led to the same files as one that was not cut.

## All short sequences

No list that somebody thought of: eight kinds of change (a longer file, a shorter one, the middle, the end, remove, another file, two files with entries in one sector, in two sectors), each one confirmed by itself or with the next one. That makes 122 sequences of two changes and 1844 of three. The journal and the log are so small that they are full within these.

| Way | two changes | three changes | two, mixed sectors | three, mixed sectors |
|---|---|---|---|---|
| in place | 7980: 5766 wrong, 1 too old | 307765: 245855 wrong, 103 too old | 43450: 33861 wrong, 5561 damage noticed, 1 too old | 2175472: 1839016 wrong, 185132 damage noticed, 204 too old |
| in place, checksum | 8109: 475 wrong, 5926 damage noticed | 322783: 22685 wrong, 255119 damage noticed | 44169: 1798 wrong, 39665 damage noticed | 2290654: 133564 wrong, 2061832 damage noticed |
| new place | 2984: 93 wrong | 98538: 2079 wrong | 55910: 93 wrong | 1.2e7: 2079 wrong |
| new place, checksum | 6375: 448 wrong | 251172: 20200 wrong | 156279: 1920 wrong | 3.4e7: 575112 wrong |
| journal for everything | 38884: 0 | 1698180: 0 | 3.5e7: 0 | 9.3e9: 0 |
| journal for everything, checksum | 83999: 0 | 3654653: 0 | 9.0e7: 0 | 8.2e9: 0 (248 places only in part) |
| journal for the entries | 12822: 0 | 478114: 0 | 417906: 0 | 9.6e7: 0 |
| journal for the entries, content over the old | 10955: 6731 wrong | 313036: 207949 wrong | 102526: 76648 wrong, 13535 damage noticed | 4649275: 3743998 wrong, 441389 damage noticed |
| journal for the entries, checksum | 26161: 0 | 1006536: 0 | 953125: 0 | 2.3e8: 0 |
| copy on write | 6924: 0 | 262236: 0 | 156828: 0 | 3.4e7: 0 |
| copy on write, checksum | 13319: 0 | 524608: 0 | 351419: 0 | 7.6e7: 0 |
| copy on write, both roots kept | 6886: 0 | 261354: 0 | 159115: 0 | 3.4e7: 0 |
| copy on write, both roots kept, checksum | 13281: 0 | 523790: 0 | 356862: 0 | 7.7e7: 0 |
| only append | 5583: 0 | 359600: 0 | 2524614: 0 | 3.4e9: 0 (3 places only in part) |

What is wrong for "new place" are pairs again.

## One flush left out

Wrong, too old or noticed, of all; "usual" disks, all three lists, four sizes of the journal and the log. A star: some places only in part.

| Way | Flush left out | changes | cut in the repair | the same change again | a shorter change after it | only its wait left out: changes |
|---|---|---|---|---|---|---|
| journal for the entries, content over the old | before the closing sector | 126681 of 159880 | 7191 of 10435 | 7001 of 10413 | 3855 of 6853 | 62509 of 88728 |
| journal for the entries, content over the old | the last one, before "confirmed" | 106126 of 123532 | 3984 of 6262 | 2640 of 4261 | 1811 of 3365 | 106129 of 123540 |
| journal for the entries, content over the old | after copying to its place | 52687 of 70056 | 4607 of 7128 | 2614 of 5464 | 1404 of 4452 | 52687 of 70194 |
| journal for the entries, content over the old | after the start sector | 56574 of 75208 | 3578 of 6304 | 5170 of 10263 | 2356 of 7557 | 56574 of 75288 |
| in place | the last one, before "confirmed" | 5.3e10 of 5.3e10* | 11052 of 11076* | 5667 of 5688* | 5685 of 5703* | 260942 of 263577 |
| in place, checksum | the last one, before "confirmed" | 2.8e7 of 2.8e7* | 4938 of 5036* | 1958 of 5725* | 6095 of 6169* | 261434 of 263577 |
| new place | after the content | 10161 of 19497 | 338 of 482 | 334 of 538 | 274 of 490 | 621 of 5249 |
| new place | the last one, before "confirmed" | 4050 of 8173 | 216 of 292 | 147 of 220 | 146 of 222 | 4050 of 8173 |
| new place, checksum | the last one, before "confirmed" | 9.6e7 of 9.8e7* | 8839 of 9075* | 2074 of 4398* | 4787 of 4934* | 271056 of 291967 |
| new place, checksum | after erasing what does not count | 1138 of 19497 | 161 of 916 | 248 of 1995 | 59 of 1850 | 1138 of 19497 |
| journal for everything | before the closing sector | 8787 of 1873350* | 43095 of 54418* | 30277 of 50757* | 17462 of 33159* | 2803 of 1707626 |
| journal for everything | the last one, before "confirmed" | 1583388 of 3260926 | 1834 of 4346 | 1062 of 3472 | 1140 of 4106 | 1583388 of 3260930 |
| journal for everything | after copying to its place | 30192 of 1729720 | 66796 of 70015 | 395 of 5549 | 395 of 6443 | 96 of 1669640 |
| journal for everything | after the start sector | 274 of 1682492 | 96 of 3677 | 72 of 10228 | 72 of 11298 | 274 of 1682524 |
| journal for everything, checksum | the last one, before "confirmed" | 3.9e14 of 3.9e14* | 58770 of 63640* | 22039 of 23592* | 21404 of 22963* | 3.9e8 of 4.0e8 |
| journal for everything, checksum | after copying to its place | 30192 of 4029146 | 107112 of 116828* | 395 of 25581 | 395 of 18089 | 96 of 3969066 |
| journal for everything, checksum | after the start sector | 384 of 4000126 | 24 of 9321 | 208 of 65753* | 6 of 51846 | 384 of 4000158 |
| journal for the entries | before the closing sector | 40373 of 290290 | 3985 of 6829 | 3948 of 6665 | 2546 of 5165 | 2836 of 142466 |
| journal for the entries | the last one, before "confirmed" | 106703 of 229980 | 2055 of 3996 | 895 of 2164 | 929 of 2244 | 106703 of 229988 |
| journal for the entries | after copying to its place | 96 of 123410 | 2236 of 4852 | 96 of 3354 | 96 of 3494 | 96 of 123548 |
| journal for the entries | after the start sector | 80 of 128822 | 32 of 2784 | 14 of 5268 | 16 of 5480 | 80 of 128902 |
| journal for the entries, checksum | the last one, before "confirmed" | 6.2e9 of 6.2e9* | 66329 of 71433* | 69069 of 73028* | 60648 of 62317* | 1.7e7 of 1.7e7 |
| journal for the entries, checksum | after copying to its place | 96 of 290446 | 4969 of 10993 | 186 of 10269 | 156 of 9529 | 96 of 290584 |
| journal for the entries, checksum | after the start sector | 40 of 302890 | 48 of 6325 | 163 of 21064 | 68 of 19942 | 40 of 302970 |
| copy on write | after the content | 10353 of 40953 | 502 of 654 | 587 of 814 | 426 of 681 | 689 of 21897 |
| copy on write | the last one, before "confirmed" | 18183 of 37793 | 322 of 416 | 204 of 294 | 208 of 302 | 18183 of 37793 |
| copy on write, checksum | the last one, before "confirmed" | 3.5e9 of 3.5e9* | 7775 of 7892* | 3111 of 4870* | 5588 of 5662* | 1201383 of 1242855 |
| copy on write, checksum | after erasing what does not count | 0 of 40953 | 0 of 601 | 19 of 1498 | 0 of 1540 | 0 of 40953 |
| only append | the last one, before "confirmed" | 5.3e12 of 5.3e12* | 22371 of 22919* | 11895 of 12311* | 11761 of 12092* | 755970 of 2950258 |
| only append | after copying to its place | 35 of 295048 | 60 of 3760 | 70 of 5123 | 48 of 4631 | 7 of 294789 |
| only append | after the start sector | 0 of 296554 | 0 of 3027 | 437 of 11470 | 0 of 9190 | 0 of 296594 |
| copy on write, both roots kept | after the content | 10353 of 40991 | 438 of 590 | 535 of 764 | 392 of 647 | 689 of 21935 |
| copy on write, both roots kept | the last one, before "confirmed" | 18232 of 37869 | 114 of 188 | 91 of 162 | 94 of 168 | 18232 of 37869 |
| copy on write, both roots kept, checksum | the last one, before "confirmed" | 1.7e10 of 1.7e10* | 6256 of 6501* | 2463 of 3945* | 4337 of 4469* | 1202009 of 1243519 |
| copy on write, both roots kept, checksum | after erasing what does not count | 0 of 40991 | 0 of 601 | 16 of 1643 | 0 of 1491 | 0 of 40991 |

- For "new place" the pairs of the first table are in all numbers: 24 disks without a checksum, 1138 with one.
- Journal for the entries had one more flush at first, between the content and the entries. Without it nothing was wrong on 124568 disks, because the one before the closing sector covers the content as well. So it was taken out. Since then the one after the start sector is needed, which had shown nothing before.
- After erasing: what does not count and is not erased fits again if the same content is written once more. Only the same change made again finds this, and the same is true for the start sector of the log.
- A flush without waiting for the writes before it is as wrong as no flush, only less often. For the log, after copying, this shows only with logs of a certain length: the last record that is moved has to be one that is still needed. With 80, 79 and 78 sectors it never was, with 67 it is.

## One damaged sector

Everything was written and confirmed, and later one sector has changed (one bit in one of its 64 words, or all bits), cannot be read, or is misplaced (it has the content of the sector beside it). Each sector of the store, one at a time:

| Way | Sector | tried | no effect | noticed | does not open | older state | wrong and not noticed |
|---|---|---|---|---|---|---|---|
| in place | changed | 8385 | 6888 | 29 | 18 | 0 | 1450 |
|  | unreadable | 129 | 90 | 30 | 9 | 0 | 0 |
|  | misplaced | 240 | 176 | 0 | 0 | 0 | 64 |
| in place, checksum | changed | 8385 | 6368 | 1988 | 18 | 0 | 11 |
|  | unreadable | 129 | 90 | 30 | 9 | 0 | 0 |
|  | misplaced | 240 | 176 | 58 | 0 | 0 | 6 |
| new place | changed | 8385 | 6888 | 29 | 18 | 0 | 1450 |
|  | unreadable | 129 | 90 | 30 | 9 | 0 | 0 |
|  | misplaced | 240 | 177 | 0 | 0 | 0 | 63 |
| new place, checksum | changed | 8775 | 6742 | 1456 | 18 | 550 | 9 |
|  | unreadable | 135 | 96 | 23 | 3 | 13 | 0 |
|  | misplaced | 252 | 184 | 42 | 0 | 17 | 9 |
| journal for everything | changed | 17940 | 16189 | 211 | 27 | 63 | 1450 |
|  | unreadable | 276 | 161 | 42 | 63 | 10 | 0 |
|  | misplaced | 522 | 371 | 62 | 0 | 28 | 61 |
| journal for everything, checksum | changed | 17940 | 11587 | 4465 | 213 | 1185 | 490 |
|  | unreadable | 276 | 161 | 88 | 6 | 21 | 0 |
|  | misplaced | 522 | 308 | 151 | 0 | 42 | 21 |
| journal for the entries | changed | 10920 | 9323 | 84 | 27 | 35 | 1451 |
|  | unreadable | 168 | 104 | 40 | 18 | 6 | 0 |
|  | misplaced | 306 | 210 | 18 | 0 | 18 | 60 |
| journal for the entries, content over the old | changed | 10920 | 9323 | 84 | 27 | 12 | 1474 |
|  | unreadable | 168 | 104 | 40 | 18 | 2 | 4 |
|  | misplaced | 306 | 209 | 18 | 0 | 11 | 68 |
| journal for the entries, checksum | changed | 10920 | 7417 | 2300 | 213 | 990 | 0 |
|  | unreadable | 168 | 104 | 40 | 6 | 18 | 0 |
|  | misplaced | 306 | 198 | 75 | 0 | 33 | 0 |
| copy on write | changed | 9165 | 7656 | 29 | 18 | 12 | 1450 |
|  | unreadable | 141 | 99 | 30 | 9 | 3 | 0 |
|  | misplaced | 252 | 186 | 0 | 0 | 5 | 61 |
| copy on write, checksum | changed | 9165 | 6612 | 1430 | 278 | 845 | 0 |
|  | unreadable | 141 | 99 | 22 | 7 | 13 | 0 |
|  | misplaced | 252 | 186 | 42 | 7 | 17 | 0 |
| copy on write, both roots kept | changed | 9555 | 8046 | 29 | 18 | 12 | 1450 |
|  | unreadable | 147 | 105 | 30 | 9 | 3 | 0 |
|  | misplaced | 264 | 197 | 0 | 0 | 7 | 60 |
| copy on write, both roots kept, checksum | changed | 9555 | 7002 | 1430 | 278 | 845 | 0 |
|  | unreadable | 147 | 105 | 22 | 7 | 13 | 0 |
|  | misplaced | 264 | 197 | 42 | 8 | 17 | 0 |
| only append | changed | 15990 | 8482 | 6594 | 213 | 701 | 0 |
|  | unreadable | 246 | 113 | 114 | 6 | 13 | 0 |
|  | misplaced | 474 | 224 | 224 | 0 | 26 | 0 |

- Never wrong and not noticed: only append, copy on write with a checksum, journal for the entries with a checksum.
- In place and new place with a checksum: a wrong size of the file, because the entry has no checksum of its own, and an entry that belongs to another file.
- The checksum of the journal for everything is for what is in the journal. After the content was copied to its place nothing protects it.
- If the journal or the log is damaged, what was written after a later confirmation is still behind the damage. A cut never leaves that, so the store says that something is missing. It is counted as noticed, although the files are in an older state.
- Not said: that the last confirmation itself is damaged, which looks like a cut. Copy on write and new place with a checksum take the older root or the older sector of the table then, and do not say so either.
- Where the journal or the log has a checksum, the start sector has one too, and with each of the 195 changes tried in it the store does not open. Without one, of 195 changes 9 keep it from opening, and 3 lead to an older state or to wrong content that is not noticed. The other 183 do no harm, but with a checksum the store does not open for these either.

## Whatever is on the disk

Disks that no cut can leave: a finished store in which one to four things were done. Two sectors were exchanged, a sector was taken from an earlier time or filled with random bytes, or one number was changed. On every second disk the checksums were made right again. Not asked was whether the files are right, only that each call gives a result or an error, ends, and touches nothing outside of the store. 200000 disks for each way, each one opened twice:

| Way | opened, of 400000 | changes made | refused | files read | not read | most calls of the disk for one opening or four changes |
|---|---|---|---|---|---|---|
| in place | 252088 | 1307016 | 709688 | 1339759 | 1260 | 69 |
| in place, checksum | 252258 | 1292031 | 726033 | 1322659 | 77471 | 62 |
| new place | 252940 | 1227265 | 796255 | 1430736 | 1446 | 61 |
| new place, checksum | 251904 | 1298798 | 716434 | 1399354 | 40075 | 57 |
| journal for everything | 264126 | 1500649 | 612359 | 1541459 | 198 | 202 |
| journal for everything, checksum | 225368 | 1244508 | 558436 | 1280790 | 109 | 187 |
| journal for the entries | 264200 | 1323564 | 790036 | 1373466 | 96 | 131 |
| journal for the entries, content over the old | 263030 | 1451862 | 652378 | 1403959 | 112 | 136 |
| journal for the entries, checksum | 225328 | 1128129 | 674495 | 1079908 | 119305 | 213 |
| copy on write | 326159 | 1638107 | 971165 | 1851093 | 0 | 67 |
| copy on write, checksum | 244339 | 1232706 | 722006 | 1305163 | 25579 | 69 |
| copy on write, both roots kept | 325969 | 1651856 | 955896 | 1921039 | 0 | 82 |
| copy on write, both roots kept, checksum | 274092 | 1409139 | 783597 | 1540934 | 20526 | 72 |
| only append | 197260 | 1120787 | 457293 | 1089811 | 444 | 124 |

- With none of them the store stops or fails to come to an end.
- At first ten of the 14 ways stopped: at numbers near the end of 64 bits, and at places in a record that were not compared with the size of the store.

## The start sector or a root lost

At every place of the three lists everything written so far is on the disk, and the start sector of the journal or the log, or one of the two roots, cannot be read:

| Way | disks | right | older state | does not open | damage noticed | wrong and not noticed |
|---|---|---|---|---|---|---|
| journal for everything | 403 | 0 | 0 | 403 | 0 | 0 |
| journal for everything, checksum | 335 | 0 | 0 | 335 | 0 | 0 |
| journal for the entries | 380 | 0 | 0 | 380 | 0 | 0 |
| journal for the entries, content over the old | 387 | 0 | 0 | 387 | 0 | 0 |
| journal for the entries, checksum | 310 | 0 | 0 | 310 | 0 | 0 |
| copy on write | 586 | 391 | 88 | 25 | 0 | 82 |
| copy on write, checksum | 450 | 293 | 66 | 67 | 24 | 0 |
| copy on write, both roots kept | 596 | 366 | 205 | 25 | 0 | 0 |
| copy on write, both roots kept, checksum | 460 | 298 | 143 | 19 | 0 | 0 |
| only append | 158 | 0 | 0 | 158 | 0 | 0 |

- With one start sector nothing opens.
- Two roots are not enough by themselves. If the newer one is lost, the older one leads to blocks that were written over since.
- If its blocks are kept for one more change, the older root is a whole older state. That costs a third place for each sector of the table, and a block that has become free can be used one confirmation later.

## Not tried

- Two damaged sectors at once, except for whether the store stops.
- A flush left out on other disks than the usual one.
- More than four sizes of the journal and the log, more than one size of block in this part.
