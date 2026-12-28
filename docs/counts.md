# What each way writes and reads

Counted on a disk that is only memory, so these are numbers of calls and sectors and not times. Blocks of 4096 bytes, sectors of 512. `make cuts WHAT=counts` prints them.

## A change

64 files, 6400 changes, each one replaces a file by one of the same size. The averages for one change, if each is confirmed by itself, or 8 or 64 of them together. Emptying the journal and moving records in the log are in it.

A file of 100 bytes, which is one block:

| Way | writes, 1 for one | writes, 8 for one | writes, 64 for one | sectors, 1 for one | sectors, 8 for one | sectors, 64 for one | flushes, 1 for one | flushes, 8 for one | flushes, 64 for one |
|---|---|---|---|---|---|---|---|---|---|
| in place | 2 | 2 | 2 | 9 | 9 | 9 | 1 | 0.12 | 0.02 |
| in place, checksum | 2 | 2 | 2 | 9 | 9 | 9 | 1 | 0.12 | 0.02 |
| new place | 2 | 1.25 | 1.25 | 9 | 8.25 | 8.25 | 2 | 0.25 | 0.03 |
| new place, checksum | 2 | 1.25 | 1.25 | 9 | 8.25 | 8.25 | 1 | 0.12 | 0.02 |
| journal for everything | 4.23 | 1.57 | 1.23 | 13.49 | 10.75 | 10.44 | 2.01 | 0.26 | 0.04 |
| journal for everything, checksum | 4.23 | 1.57 | 1.23 | 13.49 | 10.75 | 10.44 | 1.01 | 0.13 | 0.02 |
| journal for the entries | 4.01 | 1.38 | 1.05 | 11.01 | 8.5 | 8.28 | 2 | 0.25 | 0.03 |
| journal for the entries, content over the old | 4.01 | 1.38 | 1.05 | 11.01 | 8.5 | 8.28 | 2 | 0.25 | 0.03 |
| journal for the entries, checksum | 4.01 | 1.38 | 1.05 | 11.01 | 8.5 | 8.28 | 1 | 0.12 | 0.02 |
| copy on write | 3 | 1.38 | 1.27 | 10 | 8.38 | 8.27 | 2 | 0.25 | 0.03 |
| copy on write, checksum | 3 | 1.38 | 1.27 | 10 | 8.38 | 8.27 | 1 | 0.12 | 0.02 |
| copy on write, both roots kept | 3 | 1.38 | 1.27 | 10 | 8.38 | 8.27 | 2 | 0.25 | 0.03 |
| copy on write, both roots kept, checksum | 3 | 1.38 | 1.27 | 10 | 8.38 | 8.27 | 1 | 0.12 | 0.02 |
| only append | 1 | 1 | 1 | 9 | 9 | 9 | 1 | 0.13 | 0.02 |

A file of 57344 bytes, 14 blocks:

| Way | writes, 1 for one | writes, 8 for one | writes, 64 for one | sectors, 1 for one | sectors, 8 for one | sectors, 64 for one | flushes, 1 for one | flushes, 8 for one | flushes, 64 for one |
|---|---|---|---|---|---|---|---|---|---|
| in place | 2 | 2 | 2 | 113 | 113 | 113 | 1 | 0.12 | 0.02 |
| in place, checksum | 2 | 2 | 2 | 113 | 113 | 113 | 1 | 0.12 | 0.02 |
| new place | 2 | 1.25 | 1.25 | 113 | 112.25 | 112.25 | 2 | 0.25 | 0.03 |
| new place, checksum | 2 | 1.25 | 1.25 | 113 | 112.25 | 112.25 | 1 | 0.12 | 0.02 |
| journal for everything | 18.34 | 15.81 | 15.48 | 228.39 | 226.01 | 225.79 | 2.06 | 0.36 | 0.14 |
| journal for everything, checksum | 18.34 | 15.81 | 15.48 | 228.39 | 226.01 | 225.79 | 1.06 | 0.21 | 0.1 |
| journal for the entries | 4.01 | 1.38 | 1.05 | 115.01 | 112.5 | 112.28 | 2 | 0.25 | 0.03 |
| journal for the entries, content over the old | 4.01 | 1.38 | 1.05 | 115.01 | 112.5 | 112.28 | 2 | 0.25 | 0.03 |
| journal for the entries, checksum | 4.01 | 1.38 | 1.05 | 115.01 | 112.5 | 112.28 | 1 | 0.12 | 0.02 |
| copy on write | 3 | 1.38 | 1.27 | 114 | 112.38 | 112.27 | 2 | 0.25 | 0.03 |
| copy on write, checksum | 3 | 1.38 | 1.27 | 114 | 112.38 | 112.27 | 1 | 0.12 | 0.02 |
| copy on write, both roots kept | 3 | 1.38 | 1.28 | 114 | 112.38 | 112.28 | 2 | 0.25 | 0.05 |
| copy on write, both roots kept, checksum | 3 | 1.38 | 1.28 | 114 | 112.38 | 112.28 | 1 | 0.12 | 0.02 |
| only append | 1.05 | 1.05 | 1.05 | 113.04 | 113.04 | 113.04 | 1.09 | 0.21 | 0.1 |

- One change by itself: two flushes, or one with a checksum, with only append, and in place. In place needs no second one because it is not right after a cut anyway.
- With 8 or more together the flushes are shared, and every way needs between one and two writes for a small file.
- Only the journal for everything writes the content twice. For large files that is twice as many sectors, and the journal has to be emptied often: with 64 of them for one confirmation about four of five flushes are for that.
- Only append moves what is still needed out of the way. That takes reads and a few more flushes, and it depends on how full the log is.

## The next start

60 files of 100 bytes. After changes that were each confirmed by itself the store was opened again, at many places of the way around the journal. The fewest and the most sectors:

| Way | journal or log | sectors read | without looking for damage | sectors written | flushes |
|---|---|---|---|---|---|
| in place | - | 16 | - | 0 | 0 |
| in place, checksum | - | 16 | - | 0 | 0 |
| new place | - | 16 | - | 0 | 0 |
| new place, checksum | - | 39 | - | 0 | 0 |
| journal for everything | 256 | 289 to 331 | 93 to 303 | 46 to 172 | 2 |
|  | 1024 | 1045 to 1297 | 33 to 1293 | 10 to 766 | 2 |
|  | 4096 | 4120 to 5137 | 48 to 5133 | 19 to 3070 | 2 |
| journal for everything, checksum | 256 | 334 to 502 | 138 to 474 | 46 to 172 | 2 |
|  | 1024 | 1054 to 2062 | 42 to 2058 | 10 to 766 | 2 |
|  | 4096 | 4138 to 8206 | 66 to 8202 | 19 to 3070 | 2 |
| journal for the entries | 256 | 276 to 444 | 23 to 443 | 2 to 86 | 2 |
|  | 1024 | 1046 to 1724 | 28 to 1723 | 3 to 342 | 2 |
|  | 4096 | 4124 to 6840 | 43 to 6833 | 6 to 1364 | 2 |
| journal for the entries, content over the old | 256 | 276 to 444 | 23 to 443 | 2 to 86 | 2 |
|  | 1024 | 1046 to 1724 | 28 to 1723 | 3 to 342 | 2 |
|  | 4096 | 4124 to 6840 | 43 to 6833 | 6 to 1364 | 2 |
| journal for the entries, checksum | 256 | 286 to 1294 | 33 to 1293 | 2 to 86 | 2 |
|  | 1024 | 1066 to 5134 | 48 to 5133 | 3 to 342 | 2 |
|  | 4096 | 4174 to 20470 | 93 to 20463 | 6 to 1364 | 2 |
| copy on write | - | 18 | - | 0 | 0 |
| copy on write, checksum | - | 26 | - | 0 | 0 |
| copy on write, both roots kept | - | 19 | - | 0 | 0 |
| copy on write, both roots kept, checksum | - | 27 | - | 0 | 0 |
| only append | 1216 | 1219 | 552 to 993 | 1 | 1 |
|  | 1984 | 1987 | 552 to 1749 | 1 | 1 |
|  | 5056 | 5059 | 552 to 4827 | 1 | 1 |

- Without a journal or a log only the table is read, and nothing is written.
- To find out whether something is missing, all of the journal or the log is read, however little is in it. That is the difference between the two columns: with little in a journal of 4096 sectors nearly everything, with a full one next to nothing.
- The most that is written comes with a full journal: its content has to go to its place. That grows with the journal and not with the number of files: with 15, 60 and 240 files nearly the same.

## Space

The disk has 8192 sectors for content and journal together. Files of 57344 bytes, as many as fit so that each can still be replaced by one of the same size:

| Way | disk | not for content | content that can still be replaced |
|---|---|---|---|
| in place | 8224 | 32 | 8176 |
| in place, checksum | 8224 | 32 | 8176 |
| new place | 8224 | 32 | 8064 |
| new place, checksum | 8256 | 64 | 8064 |
| journal for everything | 8224 | 4128 | 4032 |
| journal for everything, checksum | 8224 | 4128 | 4032 |
| journal for the entries | 8224 | 4128 | 3920 |
| journal for the entries, content over the old | 8224 | 4128 | 4032 |
| journal for the entries, checksum | 8224 | 4128 | 3920 |
| copy on write | 8280 | 88 | 8064 |
| copy on write, checksum | 8280 | 88 | 8064 |
| copy on write, both roots kept | 8312 | 120 | 8064 |
| copy on write, both roots kept, checksum | 8312 | 120 | 8064 |
| only append | 8194 | 2 | 6832 |

- New blocks for each change: at least one file more has to fit than there are.
- Only append needs free space in the log, or it moves the same records again and again.
