# How existing systems write

What file systems and databases do so that a change is there as a whole or not at all, read from their source and their own documents. Nothing here was tried on a machine. "Conclusion:" marks what is not said by a source.

| System | Commit or version | Date | Read |
|---|---|---|---|
| ext4 with jbd2, XFS, Btrfs, F2FS, FAT, NTFS (the ntfs3 driver) | Linux [a79543c10b20](https://github.com/torvalds/linux/tree/a79543c10b2022bbe6bc557a4c2f945f3b959e9e) | 2026-12-24 | `fs/`, `Documentation/filesystems`, `Documentation/admin-guide` |
| ZFS | OpenZFS [b06cc7211aae](https://github.com/openzfs/zfs/tree/b06cc7211aae71f061ffdc783aa9240445f6d87e) | 2026-12-26 | labels and uberblocks, intent log, manual pages |
| UFS with soft updates | FreeBSD [b91a84b5506a](https://github.com/freebsd/freebsd-src/tree/b91a84b5506af94195531bb224fcda2ac6256111) | 2026-12-27 | `sys/ufs`, `fsck_ffs`, `ffs(4)` |
| littlefs | [6cb4e86540ec](https://github.com/littlefs-project/littlefs/tree/6cb4e86540eca0d9ba62500a298385c9d863c8be) | 2026-03-24 | design, format, source, test runner |
| SQLite | [8a76202d64b8](https://github.com/sqlite/sqlite/tree/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0) (3.56.0) | 2026-12-27 | pager, log, crash test; the documents on sqlite.org as of 2026-12-27 |
| LMDB | [ba47717cc877](https://github.com/LMDB/lmdb/tree/ba47717cc87753f86f24135c17bfaaa82d5daf53) | 2026-10-20 | `mdb.c`, `lmdb.h` |
| LevelDB | [29465588d3df](https://github.com/google/leveldb/tree/29465588d3dfdc80fba5e198037582b8fdb5dd60) | 2026-11-12 | log, recovery, files |
| RocksDB | [7391ca875249](https://github.com/facebook/rocksdb/tree/7391ca87524918220c9a87b459305d7459c5408f) | 2026-12-27 | log, options, opening |
| PostgreSQL | [9a96fa1fb5bb](https://github.com/postgres/postgres/tree/9a96fa1fb5bb237355a81ae9580365c4193bb0fe) | 2026-12-27 | `access/transam`, manual |

Left out: ext2, bcachefs, HAMMER, APFS, ReFS and exFAT; NTFS as its owner writes it (closed, only the Linux driver was read); InnoDB; the fast commits of ext4; journals on a device of their own; everything that needs more than one disk.

## Summary

"Flush" is a flush of the cache of the disk, "FUA" a write that is only finished when it is safe.

### What counts, and how it is recognised

| System | Has to be written whole | A change counts when | Half-written is noticed by | Old is told from new by |
|---|---|---|---|---|
| ext4 | the sector with the head of the commit block; with checksums nothing | the commit block is there and fits | checksums, if switched on; otherwise only by the missing commit block | sequence number in each journal block |
| XFS | nothing: a broken record at the end is dropped | the record of the log is there up to its commit | a number in every sector, then a checksum of the record | the same number: how often the log has gone round |
| Btrfs | the 4 KiB super block | the super block is written | checksum in each block | generation, also stored in the parent |
| ZFS | nothing: a broken uberblock is passed over | an uberblock is written | checksum, stored in the parent | highest transaction number among those that fit |
| F2FS | nothing: the checkpoint before is still there | the last block of the checkpoint is written | checksum and the same version in the first and the last block | higher version of two checkpoints |
| UFS soft updates | one sector with an inode or an entry of a directory (conclusion) | the pointer to it is written | not at all | not at all; in its journal by number and time of mounting |
| FAT | - | - | not at all; a mark says "was not unmounted" | not at all |
| NTFS | a record of several sectors; it is noticed if it is not | not read | a number at the end of each sector | the same number |
| littlefs | nothing: the end of a commit is checked | the checksum behind the entries fits | checksum | revision number of the two blocks |
| SQLite, rollback journal | the change of the journal from valid to not valid | the journal is deleted, cut to nothing or its header is overwritten | checksum with a random start in each page record | the random start |
| SQLite, log | nothing | the frame with the commit mark fits | checksum over everything from the start of the log | two random numbers, and the checksum that goes on |
| LMDB | the 100 bytes or so of a root | the root is written | not at all for the root | higher number of two roots |
| LevelDB | nothing | the record of the log fits | checksum and length | a new file for each log |
| RocksDB | nothing | the same | the same | the number of the log in each record, if files are used again |
| PostgreSQL | the control file, 512 bytes | the commit record of the log fits | checksum of the record | address in each page of the log, address of the record before |

### Order and flushes

| System | Order for one confirmed change |
|---|---|
| ext4, `data=ordered` | content to its place, wait; journal blocks, wait; commit block with a flush before it and FUA |
| ext4, `journal_async_commit` | the commit block does not wait for the journal blocks; one flush at the end |
| XFS | the records of the log, with a flush before and FUA where needed |
| Btrfs | all blocks of the trees to new places, wait; flush; first super block with FUA; its copies without |
| ZFS | all blocks; flush; two of four labels, flush; uberblocks, flush; the other two labels, flush |
| F2FS, checkpoint | everything but the last block, wait; flush; last block with a flush before it and FUA |
| F2FS, fsync | content, then the node blocks with a mark, wait; flush |
| UFS soft updates | each block waits until the ones it depends on are written; a flush only for the journal and only if switched on |
| FAT | none; fsync writes the file and the table, then one flush |
| littlefs | content, sync; entries and checksum, sync |
| SQLite, rollback journal | old pages into the journal, fsync; their number into its header, fsync; pages to their places, fsync; the journal goes |
| SQLite, log | frames, fsync; at a checkpoint: fsync of the log, pages to their places, fsync, only then the log starts anew |
| LMDB | pages, fdatasync; root through a file that is opened for synchronous writing |
| LevelDB, RocksDB | record to the end of the log, fsync if the caller wants it |
| PostgreSQL | the log up to the commit record, fsync; pages later; at a checkpoint: pages, fsync, checkpoint record, fsync, control file |

### Repair

No source gives measured times, apart from "minutes" and "seconds" for UFS.

| System | What it does | What the time depends on |
|---|---|---|
| ext4 | three passes over the journal: find the end, collect what must not be repeated, copy | the used part of the journal |
| XFS | finds the head by the numbers, checks the last records, repeats, overwrites what is behind the head | the used part of the log |
| Btrfs, ZFS | nothing for the last full state; repeats the small log of fsync | that log |
| F2FS | takes the newer of two checkpoints, then follows the chain of nodes with an fsync mark | the nodes since the checkpoint |
| UFS soft updates | without the journal the whole disk is searched for blocks that belong to nobody, also in the background; with it only what it names | size of the disk; or of the journal |
| FAT | nothing; another program compares the table with the directories | size of the table and the tree |
| littlefs | nothing at the start; the first allocation looks for blocks without a parent | number of directories, squared, only if there is something to look for |
| SQLite, LevelDB, RocksDB, PostgreSQL | copies from the journal or the log | the log since the last checkpoint |
| LMDB | nothing | - |

### What a program gets

| System | write | fsync | rename onto a file |
|---|---|---|---|
| ext4, `data=ordered` | the entries about every 5 seconds, new content before them; content that is written over may be mixed (conclusion) | file and its entry | one of the two names; the content is written out first even without fsync (`auto_da_alloc`) |
| ext4, `data=writeback` | the same, but files written shortly before may have wrong content | file and its entry | the same |
| XFS, Btrfs, F2FS | not looked up in detail | file and its entry; F2FS is weaker than the others by default | not looked up |
| ZFS | about 5 seconds may be lost, always a whole state | all operations on the file so far | part of a whole state |
| UFS soft updates | not looked up in detail | no flush of the disk found | not looked up |
| FAT | no promise found | file and table | no promise found |
| littlefs | nothing until sync or close | the whole file changes at once | whole, also between directories |

## What the tables show

These are conclusions, not statements of the sources.

- There is always one small thing at the end. The systems differ in whether it has to be written whole (Btrfs, LMDB, the control file of PostgreSQL) or may be broken because an older one is still there (ZFS, F2FS, littlefs) or because its checksum ends the log (SQLite log, LevelDB, PostgreSQL log).
- LMDB has two roots and still needs a whole write: a root has no checksum, and the higher number wins. With a checksum in the root the two roots would do what those of F2FS do.
- A number in each sector notices a sector that is missing. It does not notice wrong content. XFS has both.
- After a repair the old end of the log is still on the disk. Every log has something against it: the next number skips one (ext4), the end is overwritten (XFS), the checksum goes on from record to record (SQLite log), each record names the one before (PostgreSQL), a new file (LevelDB), a number for each file (RocksDB). Without that, a second cut could join new records to old ones.
- A journal needs one more flush than its description usually shows: before its space is used again, what was copied to its place has to be safe. The sources of [ext4](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/checkpoint.c#L341-L348), [SQLite](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/wal.c#L89-L93) and [soft updates](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/ffs_softdep.c#L3611-L3616) say so.
- A block that has become free is not used again at once. ext4 waits until the commit is over, LMDB until neither root leads to it, ZFS for two transaction groups more.
- The checksum in the parent (ZFS) or the generation in the parent (Btrfs) finds a write that the disk has lost. A checksum beside the content does not: the old block with its old checksum fits.
- Copy on write alone is slow for a single fsync, because everything up to the root is written. Btrfs, ZFS and F2FS each have a small log beside it.

## Worth trying here

All of this is conclusion. 1, 2, 3, 6, 10 and 11 are in [plan.md](plan.md) or in the tests, the others are open.

| | What | From | What it would show |
|---|---|---|---|
| 1 | cut, repair, make another change, cut again; with a repair that leaves the old end of the journal as it is, and with one of the remedies | ext4, XFS, SQLite; littlefs tests it | whether old records join new ones. The repair that is cut itself does not show it, since nothing new is written there |
| 2 | leave out the flush before the space of the journal is used again | ext4, SQLite | a change that was confirmed and then half forgotten |
| 3 | use freed blocks at once, after the flush, or one change later | ext4, LMDB, ZFS | for two roots in turn: the older root leads to overwritten blocks, which only matters if the newer one is broken |
| 4 | a journal for the old content: old blocks into the journal, flush, change in place, flush, make the journal not valid | SQLite | the opposite of the journals in the plan. Three flushes, but the last write is one sector and files stay where they are |
| 5 | a number in every sector of a journal in place of the checksum | XFS, NTFS | as good as the checksum on the usual disk, not on one without whole sectors; no content has to be read for it |
| 6 | version and checksum of the content in the entry, for all ways and not only in place | ZFS, Btrfs | on the disk that ignores flushes: "wrong and noticed" in place of "wrong and not noticed" |
| 7 | more than two roots, in a ring | ZFS, Btrfs | on the disk that ignores flushes: how far back a whole state is found, against the blocks that must stay unused for it |
| 8 | at the first bad record: stop, or look whether good ones follow | XFS, RocksDB | a cut end is normal, a gap in the middle is a broken disk; whether the two can be told apart |
| 9 | the first change of a block after a checkpoint goes into the journal as a whole, later ones only as the bytes that differ | PostgreSQL | bytes for a write into the middle |
| 10 | a write or flush that returns an error | the study of fsync below | whether a change is confirmed that is not there |
| 11 | all sequences of two and three changes, with the same few files | CrashMonkey and ACE | most known errors of file systems needed no more than three |

For the form "journal for the entries" with a checksum in place of flushes: the checksum of the journal alone replaces only the flush between the journal and its closing sector. The flush between content and journal is replaced only if the checksum covers the content too. OptFS says that the two savings [do not combine](https://research.cs.wisc.edu/adsl/Publications/optfs-sosp13.pdf) otherwise (section 2).

## ext4

- A transaction in the journal is a descriptor, the blocks, and a commit block. Without a commit block that fits it is dropped: [journal.rst L73-L76](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/filesystems/ext4/journal.rst#L73-L76).
- What the modes promise: [ordered and writeback](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/admin-guide/ext4.rst#L397-L412), [journal](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/admin-guide/ext4.rst#L416-L423). `data=journal` is marked for removal. A transaction is closed [every 5 seconds](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/admin-guide/ext4.rst#L186-L197); content can be older.
- The commit writes the blocks, [waits for the content](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/commit.c#L764-L770), [for the journal](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/commit.c#L833-L893), and then [sends the commit block](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/commit.c#L904-L909), [with a flush before it and FUA](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/commit.c#L151-L153). With `journal_async_commit` it is [sent earlier](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/commit.c#L811-L816).
- Checksums in the journal exist only with the feature for checksums of the metadata or with the [options for it](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/admin-guide/ext4.rst#L149-L158): [super.c L4225-L4259](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/ext4/super.c#L4225-L4259).
- Repair: [three passes](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L306-L310). A block with [another sequence number](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L692-L696) than the expected one ends the journal. If a checksum does not fit, the time in the commit block decides: [older than the one before means a leftover](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L863-L872), otherwise it is an error.
- A commit block of which only the first part is there is accepted, since nothing follows in it: [recovery.c L449-L468](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L449-L468), [recovery.c L856-L861](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L856-L861). Conclusion: that is the case of a block larger than a sector.
- After the repair the numbering [goes on one higher](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L318-L320), so that old commit blocks do not fit. Then everything is [flushed](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/recovery.c#L338-L343).
- Space of the journal is given back only [after a flush](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/jbd2/checkpoint.c#L341-L356) of the file system.
- Freed blocks can be used again [when the commit is over](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/ext4/mballoc.c#L4019-L4034).
- A block that was in the journal, was freed and now holds content of a file must not be overwritten by the repair. [Revocation blocks](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/filesystems/ext4/journal.rst#L521-L526) say which ones.
- fsync: [fsync.c L128-L176](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/ext4/fsync.c#L128-L176). A rename onto a file [starts the writing of the new content](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/ext4/namei.c#L3716-L3717); what `auto_da_alloc` is for: [ext4.rst L318-L329](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/admin-guide/ext4.rst#L318-L329).

## XFS

- Before a record of the log is written, the first four bytes of every 512 bytes are [replaced by the number of the round](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/xfs/xfs_log.c#L1478-L1500) and kept in the header. The head is where the number falls.
- [Flush before and FUA](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/xfs/xfs_log.c#L1682-L1690) are set for each record as needed.
- At most [8 records](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/xfs/libxfs/xfs_log_format.h#L25) are written at the same time. A checksum that does not fit within the last 8 is [taken as cut off](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/xfs/xfs_log_recover.c#L1004-L1016) and the head goes back. The source says itself that this is a rule and not a proof. Further back it is an error.
- What is behind the head is [overwritten with empty records of the round before](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/xfs/xfs_log_recover.c#L1585-L1600). The reason given is a second crash soon after the first.
- fsync [forces the log](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/xfs/xfs_file.c#L95-L127) and sends a flush of its own only if the log had nothing to write.

## Btrfs

- [Flush of all disks](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L4221-L4230), then the super blocks. Only the [first one has FUA](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L3990-L3996), the others may be older for a short time.
- The super block is [4 KiB with a checksum](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L3957-L3960). When mounting, [only the first one is read](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L3456-L3489); if its checksum does not fit, mounting fails. Conclusion: 4 KiB have to be written whole on a disk with sectors of 512 bytes. The copies do not help the mount itself.
- A block of a tree is checked for its [own address](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L381-L387), its [checksum](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L401-L415) and the [generation the parent expects](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/disk-io.c#L423-L430).
- fsync writes a small tree of its own and [a super block that points to it](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/tree-log.c#L3562-L3564). In some cases of removed or renamed entries it [has to write everything](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/btrfs/tree-log.c#L3289-L3299).

## ZFS

- The order and what is there after a cut at each step is written in the source: [flush](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L2288-L2299), [even labels](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L2303-L2311), [uberblocks](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L2330-L2344), [odd labels](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L2357-L2366). The same function can be called again after a failure and goes on.
- Each label has a [ring of 128 KiB](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/include/sys/vdev_impl.h#L475-L492) of uberblocks of 1 to 8 KiB, so 128 to 16 of them. The place is the [transaction number modulo their number](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L1914-L1916).
- At the start all are read. Of those [without an error](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L1655-L1670) the one with the [highest number](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L1603-L1613) is taken, then the latest time.
- A remark in the source counts on [a disk that does not write a sector whole](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/vdev_label.c#L1900-L1912) although it has to, and therefore takes another place in one special case.
- Freed blocks stay unused for [two more transaction groups](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/include/sys/metaslab_impl.h#L289-L296), so that one can go back that far.
- fsync writes to the [intent log](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/zil.c#L42-L79), a chain of blocks for each file system. Each block names the place of the next one before that is written. The end is where the [checksum with the next number](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/zil.c#L267-L275) does not fit. The chain starts with [two random numbers](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/module/zfs/zil.c#L209-L220).
- A transaction group is closed at least [every 5 seconds](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/man/man4/zfs.4#L2697-L2699).
- Without the flushes the manual says [corruption of the pool](https://github.com/openzfs/zfs/blob/b06cc7211aae71f061ffdc783aa9240445f6d87e/man/man4/zfs.4#L2226-L2229) if the disk has a cache.

## F2FS

- [Two checkpoints in turn](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/filesystems/f2fs.rst#L634-L641). The tables they point to exist twice as well.
- Writing: everything, [wait, flush](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/checkpoint.c#L1870-L1881), then the [last block](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/checkpoint.c#L1884-L1886), again [with a flush](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/checkpoint.c#L1701-L1702) and [FUA](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/data.c#L720-L725).
- Reading: a checkpoint is valid if its first and its last block [have fitting checksums and the same version](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/checkpoint.c#L1177-L1202). Of two valid ones the [newer is taken](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/checkpoint.c#L1238-L1246). Conclusion: what lies between the two blocks is not checked here; the flush before the last block takes care of it.
- fsync writes the blocks that lead to the content with a mark, waits and [flushes](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/file.c#L457-L468). At the start they are followed as long as they carry the [version and checksum of the checkpoint](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/node.h#L328-L342) before them. For its atomic writes the wait and the flush are left out, because [a broken chain ends the search](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/f2fs/file.c#L449-L456).
- By default fsync is [lighter than in ext4, XFS and Btrfs](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/filesystems/f2fs.rst#L267-L275); `strict` makes it equal.

## UFS with soft updates

- There is no commit. A block is written with the parts that must not be there yet [taken back in the copy](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/softdep.h#L43-L56), and again later without that.
- What can be wrong after a cut, if nothing else fails: [inodes that belong to nobody, link counts that are too high, errors in the map of free blocks, wrong sums](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sbin/fsck_ffs/fsck_ffs.8#L60-L79). With soft updates the check can run [in the background](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sbin/fsck_ffs/fsck_ffs.8#L224-L233).
- An additional journal brings the check [from minutes to seconds](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/share/man/man4/ffs.4#L110-L116).
- In the journal every sector of a segment has a header. A segment is there if [number and time of mounting are the same in all of them](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sbin/fsck_ffs/suj.c#L2345-L2360). Segments [after a gap in the numbers are dropped](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sbin/fsck_ffs/suj.c#L2075-L2095).
- The header has a [field for a checksum](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/fs.h#L828-L835). It is [written as 0](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/ffs_softdep.c#L3410-L3414), and `fsck_ffs` does not look at it.
- The [flush between the journal and the blocks](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/ffs_softdep.c#L3611-L3631) exists, but its [switch is off](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/ffs_softdep.c#L1245) by default. No other flush was found in `sys/ufs`, only one write of new inodes that [asks for its place in the order](https://github.com/freebsd/freebsd-src/blob/b91a84b5506af94195531bb224fcda2ac6256111/sys/ufs/ffs/ffs_alloc.c#L2215-L2225). Conclusion: on a disk with a cache the order that soft updates keep is only the order of the ends of the writes, which the disk does not have to keep.

## FAT

- No order between content, table and directory was found. The second copy of the table is [marked for writing together with the first](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/fat/fatent.c#L380-L412).
- A mark in the first sector is [set while it is mounted](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/fat/inode.c#L778-L793). If it is found set, the driver [only says](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/fat/inode.c#L761-L769) that a check should be run.
- fsync writes the file, the table, then [one flush](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/fat/file.c#L191-L206).

## NTFS

- A record is longer than a sector. Before writing, the last two bytes of each sector are [replaced by a number](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/ntfs3/fsntfs.c#L134-L167) that is raised each time, and kept in the header. After reading [all have to be the same](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/fs/ntfs3/fsntfs.c#L197-L207).
- The Linux driver repeats a journal it finds but [does not keep a full one itself](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/filesystems/ntfs3.rst#L135-L138).

## littlefs

- Made for flash without a controller: blocks are erased as a whole and then written piece by piece.
- Entries are in pairs of blocks. A change is [added at the end with one checksum](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/DESIGN.md#L357-L385) for all its entries. If the block is full, what is still valid goes into the other one, with a [higher revision](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/DESIGN.md#L417-L421). Until its checksum is there the old block counts.
- The content is [synced before the entries](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/lfs.c#L3443-L3449).
- Whether the space behind a commit was already touched cannot be seen from the last checksum. So a commit can hold a [checksum of the erased space behind it](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/SPEC.md#L203-L231). If that no longer fits, somebody has begun to write there, and nothing more is added.
- After writing, the commit is [read back and checked](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/lfs.c#L1780-L1796).
- Remove and rename are [whole or not there](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/README.md#L112-L114), the content of a file counts only at sync or close.
- The search for blocks without a parent happens [at the first allocation after the start](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/DESIGN.md#L1807-L1815), and only if a flag says that it is needed.
- Moving between two directories takes two commits. The first also writes [a note that a move is going on](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/DESIGN.md#L1920-L1922), the second takes it away. Conclusion: this is a journal of one entry for a change in two places.

## SQLite

- A sector is taken as something that [may be half-written, but from one end to the other](https://www.sqlite.org/atomiccommit.html) (section 2). Bytes beside the written ones are taken as safe since 3.7.9: [powersafe overwrite](https://www.sqlite.org/psow.html). The size of a sector is [4096 if nothing else is known](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/os.h#L49-L54).
- Rollback journal: [the steps](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/pager.c#L4393-L4401). The number of records is written only after the records are safe, because a file may become longer before its new content is there. The rule that every subset of the unsynced changes of the journal must lead to the old state is [written down in the source](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/pager.c#L82-L85).
- An old header behind the end of the new journal could be taken as its continuation. It is [looked for and overwritten](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/pager.c#L4426-L4447).
- The checksum of a record takes only [every 200th byte](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/pager.c#L2294-L2311), with a [random start](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/pager.c#L1553).
- The change counts when the journal [is gone, empty or its header is zero](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/pager.c#L2071-L2091).
- Log: a frame is valid if [the two random numbers and the checksum over all frames so far](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/wal.c#L59-L68) fit. After a checkpoint the [random numbers change](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/wal.c#L95-L98).
- The new header of a log that starts again is [synced by itself](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/wal.c#L4236-L4246). The comment names a report of a broken store as the reason.
- With `synchronous=NORMAL` the log is synced only around a checkpoint. The documents say that [the last changes may be lost and the store stays whole](https://www.sqlite.org/pragma.html) (`PRAGMA synchronous`).

## LMDB

- Change number N writes [root N mod 2](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L1366-L1369). All pages are [written and synced first](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L4614-L4622), then the [root](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L4953-L4972) through a file that is [opened for synchronous writing](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L5354).
- At the start the root with the [higher number](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L4771-L4784) is taken. Magic number and version of the format are checked, nothing else. The checksums of pages that can be switched on are not used for the root.
- The study ALICE lists as a weak point that this write of 106 bytes [must be whole](https://www.usenix.org/system/files/conference/osdi14/osdi14-paper-pillai.pdf) (section 4).
- Change N uses only pages that were freed by [change N - 2 or before](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L2649-L2666) and that [no reader needs](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/mdb.c#L2812-L2821). Conclusion: so both roots stay whole.
- Without the second sync [the last change may be lost](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/lmdb.h#L640-L647). Without both the store [may be broken](https://github.com/LMDB/lmdb/blob/ba47717cc87753f86f24135c17bfaaa82d5daf53/libraries/liblmdb/lmdb.h#L648-L657), unless the file system keeps the order.

## LevelDB and RocksDB

- The log consists of [blocks of 32 KiB](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/doc/log_format.md#L3-L14) with records of checksum, length and type. After an error the reader can go on at the next block.
- A record that is cut off at the end of the file is [no error](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/db/log_reader.cc#L229-L232). If a checksum does not fit, the [rest of the block is dropped](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/db/log_reader.cc#L247-L255), since the length may be wrong too.
- By default LevelDB [leaves out bad records and goes on](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/db/db_impl.cc#L417-L422). RocksDB has [four rules](https://github.com/facebook/rocksdb/blob/7391ca87524918220c9a87b459305d7459c5408f/include/rocksdb/options.h#L420-L457): only a cut end is allowed; nothing is allowed; stop at the first error (default); leave out what is bad.
- A file that is used again holds old records behind the new ones. RocksDB writes [the number of the log](https://github.com/facebook/rocksdb/blob/7391ca87524918220c9a87b459305d7459c5408f/db/log_format.h#L59-L61) into each record and takes [another number](https://github.com/facebook/rocksdb/blob/7391ca87524918220c9a87b459305d7459c5408f/db/log_reader.cc#L607-L612) as the end. Together with the first two rules this is [switched off](https://github.com/facebook/rocksdb/blob/7391ca87524918220c9a87b459305d7459c5408f/db/db_impl/db_impl_open.cc#L109-L125); for the first one because the end of the new records and an error in the middle look the same. The same place names an earlier error that left a hole in the recovered data.
- After a failed fsync LevelDB [refuses all further changes](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/db/db_impl.cc#L1248-L1253), because nobody knows whether the record is there.
- The file that names the current list of files is [written beside, synced and renamed](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/db/filename.cc#L131-L134). The directory is [synced before the list](https://github.com/google/leveldb/blob/29465588d3dfdc80fba5e198037582b8fdb5dd60/util/env_posix.cc#L336-L343); after the rename it is not.

## PostgreSQL

- A page has 8 KiB. That [some of its 512-byte sectors are new and others old](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/doc/src/sgml/wal.sgml#L167-L181) is expected. The first change of a page after a checkpoint therefore puts [the whole page into the log](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/doc/src/sgml/config.sgml#L3606-L3621).
- Without that, a record that says only what has changed cannot repair a mixed page.
- Files of the log are used again. A page of the log holds its address, and [another address means old content](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/access/transam/xlogreader.c#L1422-L1427). A record holds the address of the one before, against [old records that begin at a sector](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/access/transam/xlogreader.c#L1277-L1282).
- Where the repair starts is in the control file. It has to be [written whole](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/include/catalog/pg_control.h#L285-L290) and is kept below 512 bytes, with a checksum.
- A checkpoint [writes and syncs the pages](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/access/transam/xlog.c#L8058), then [its record in the log](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/access/transam/xlog.c#L8093-L8097), then the [control file](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/access/transam/xlog.c#L8182). Old files of the log are [given back after that](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/access/transam/xlog.c#L8242-L8243).
- After a failed fsync of a data file the server [stops and starts with the repair](https://github.com/postgres/postgres/blob/9a96fa1fb5bb237355a81ae9580365c4193bb0fe/src/backend/storage/file/fd.c#L3969-L3990): a second fsync could report success for something that is lost.

## How others test

| Method | Records | Cuts | What may be missing after a cut | Not covered |
|---|---|---|---|---|
| dm-log-writes with replay | writes to the disk | after any entry; usual: at each flush, FUA or mark | nothing: the entries up to the cut are all there | any other subset; mixed sectors |
| CrashMonkey and ACE, as in the paper | writes to the disk | after each fsync, fdatasync or sync | nothing | the middle of an operation, other orders, full disks, long sequences |
| CrashMonkey, random mode in the source | the same | random | random writes or sectors since the last flush | see below |
| ALICE | calls to the system | between all steps | what a model of the file system allows, also blocks of garbage | not complete, says the paper; the work and the check are written by hand |
| Torturing Databases | blocks sent to the disk | after each block | nothing, in the way they chose the cuts: the stream ends | other orders, mixed blocks: left out on purpose |
| SQLite, own test | writes to files | at an fsync | each write is there, not there, or garbage, by chance | repeating all cases |
| littlefs, own test | programs and erases | each one, also several cuts in a row | nothing, or the first write since the last sync | more than this one |

- dm-log-writes logs a write [when the flush after it ends](https://github.com/torvalds/linux/blob/a79543c10b2022bbe6bc557a4c2f945f3b959e9e/Documentation/admin-guide/device-mapper/log-writes.rst#L19-L30), so that a missing wait or flush becomes visible. The [replay](https://github.com/kdave/xfstests/blob/71641219a506ac62bfa231592394265ca812670e/src/log-writes/replay-log.c#L48-L73) can call a check at chosen entries. One of the tests looks at the file system [after each FUA](https://github.com/kdave/xfstests/blob/71641219a506ac62bfa231592394265ca812670e/tests/generic/482#L7-L9).
- [CrashMonkey and ACE](https://www.usenix.org/system/files/osdi18-mohan.pdf) (OSDI 2018): of 26 known errors of five years 24 needed no more than three operations on an empty file system, mostly with names used twice or writes that overlap. So short sequences were tried one after the other, 3.37 million of them on 65 machines in 48 hours: of one and two operations on ext4, XFS, F2FS and Btrfs, of three with only a part of the operations and only on F2FS and Btrfs (section 6). 24 of the 26 were found again, and 10 new ones, none of them in ext4 or XFS. That the journal itself works was assumed.
- The random mode in its source takes [some sectors of the last part away](https://github.com/utsaslab/crashmonkey/blob/27ca57f8cf2760d5d4855e03b8d01f8e5de1628c/code/permuter/RandomPermuter.cpp#L123-L222), with a fixed seed. If a sector was written twice since the last flush, [only the last version is kept](https://github.com/utsaslab/crashmonkey/blob/27ca57f8cf2760d5d4855e03b8d01f8e5de1628c/code/permuter/Permuter.cpp#L428-L436). Conclusion: "the older of two versions together with a later write elsewhere" never comes up there.
- [ALICE](https://www.usenix.org/system/files/conference/osdi14/osdi14-paper-pillai.pdf) (OSDI 2014): 60 weak points in 11 programs. 10 of 11 count on some write being whole, 7 of 11 have trouble if the order of calls is not kept. States that are equal are checked only once.
- [Torturing Databases](https://www.usenix.org/system/files/conference/osdi14/osdi14-paper-zheng_mai.pdf) (OSDI 2014): all 8 databases showed errors, 7 of them lost confirmed changes. One error came up in only 0.05 % of the cuts. Five patterns say where a cut is likely to hurt, among them a place that is written again and again, a jump to a far place, the first block of a longer write, and a change from one file to another. Trying those first was about 20 times faster with nearly the same result.
- SQLite: [what may happen to each write](https://github.com/sqlite/sqlite/blob/8a76202d64b84b0fb2a4f28b7b7e228b3fd328a0/src/test6.c#L46-L79).
- littlefs: after each cut the test starts again on what is left and [is cut again](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/runners/test_runner.c#L1728-L1785), up to a chosen depth. One mode [takes back the first write](https://github.com/littlefs-project/littlefs/blob/6cb4e86540eca0d9ba62500a298385c9d863c8be/bd/lfs_emubd.c#L219-L226) since the last sync and keeps the later ones.
- [fsync failures](https://www.usenix.org/system/files/atc20-rebello.pdf) (ATC 2020): not a power cut but a write that fails. ext4, XFS and Btrfs mark the pages as written after a failed fsync, so a second one reports success. None of Redis, LMDB, LevelDB, SQLite and PostgreSQL handled all cases.
- [Model-based failure analysis](https://research.cs.wisc.edu/adsl/Publications/iron-sosp05.pdf) (SOSP 2005) is where the checksum in place of the wait before the commit block was proposed, as "transactional checksum" (section 6).

### Compared with the plan

Conclusions:

- None of these goes through all subsets of sectors. The model in the plan does, but only for short sequences. Where there are too many cuts, the patterns of Torturing Databases are a better order than chance: the sector that closes a group, sectors that are written again, the first sector of a longer write.
- With two versions of a sector since the last flush there are three contents and not two. The number of possible disks is the product over all sectors.
- Equal disks need to be checked only once.
- The cut after the repair and after another change is only in the test of littlefs.

## Not found

- Measured times of the repair in the sources that were read.
- A statement of any of the file systems on what happens if the disk ignores flushes, other than the warnings of ZFS.
- What FAT promises after a cut. The documentation of the driver does not say anything about it.
- Tests by others in which the repair itself is cut at every write, apart from littlefs.
