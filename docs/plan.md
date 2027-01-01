# Plan

## Parts

- **Store**: a few files in blocks on a disk, written in one of the ways below. It touches no hardware. All it knows of a disk is: read, write, wait for the writes that were given to it, flush. The same code runs in the kernel and as an ordinary program.
- **Model of a disk**: memory that remembers every version of every sector since the last flush, and can be cut at any time.
- **Kernel**: the loader and the machine of [uefi-elf-loader](https://github.com/DokaDev/uefi-elf-loader) as a submodule, a driver for an NVMe disk, and the store on it. The disk with the store is not the one the machine starts from.

The files have numbers in place of names. The size of a file and the place of its blocks are in its entry, all entries have the same size and none crosses the border of a sector.

## What the disk promises

| Disk | After a cut |
|---|---|
| in order | all writes up to some point, nothing after it |
| usual | a write is safe once a flush that was sent after its end has ended. Of all others any sector may be there or not, whatever the order was. One sector is old or new, never mixed |
| no whole writes | as usual, but the sectors of a longer write that had not ended may be mixed, or give an error when read |
| no whole sectors | any sector that is not safe may be mixed or unreadable, also after a write of its own |
| ignores flushes | as usual, but a flush keeps nothing |
| damages | one sector that was safe has changed, cannot be read, or has the content of the one beside it |

"Usual" and "no whole writes" are what the ways of writing are made for. The first is what one sees if only the machine is stopped and not the disk. The last three promise less than NVMe does and are there to see what breaks. Disks that ignored flushes or damaged old data have been [measured](disk-rules.md#real-disks).

NVMe promises "old or new" only for a write of as many blocks as the disk names, one with the disk of QEMU. What is left of a longer write that was cut off is not said, "each sector old or new" is only the usual reading. So the sector that makes a change count is always a write of its own.

What a disk promises and how it is driven: [disk-rules.md](disk-rules.md).

## Ways to write

| Way | A change is | It counts when |
|---|---|---|
| in place | the blocks of the file, then its entry | nobody can say |
| in place with a checksum | the same, and the checksum of the content in the entry | the checksum fits |
| new place | new blocks, flush, then the entry that names them | the sector with the entry is written |
| journal for everything | blocks and entries into a journal, flush, a sector that closes the group, flush, later to their places | the closing sector is written |
| journal for the entries | new content to its place, only the entries into the journal, flush, a sector that closes the group, flush | the closing sector is written |
| the same, content over the old | where the file had blocks already, the new content goes over them | the closing sector is written |
| copy on write | new blocks, new blocks for all that leads to them, flush, then one of two root sectors in turn | the root sector is written |
| only append | content and entry at the end of one long log, the latest one counts | its checksum fits |

Where a flush could be replaced by a checksum over what was to be flushed, both forms exist. In the journal for the entries this means a checksum over the content too: one over the journal alone does not say whether the content is there. Where the journal or the log has a checksum, its start sector has one as well.

Two rules that are easy to forget, both found in [other systems](existing-systems.md):

- Before the space of a journal is used again, what was copied from it to its place has to be flushed.
- A block that has become free is not used before the change that freed it is confirmed. With two roots the older one then leads to blocks that are written over; one change later it does not. Both forms are tried.

A journal or a log that ends too early looks like a cut. To tell damage from it, the rest is read as well. A group is begun only after the one before it is safe, so a sector with a higher number than the missing group has means that this group was confirmed and is damaged. In the log several records can be under way at once, so each one says which was the last safe one when it was written.

## Changes

- Replace a file by a shorter, an equal and a longer one, write into the middle of it, append to it, make one, remove one.
- Two files that belong together: what is taken from one is added to the other.
- After a removal the next file gets the blocks that have become free.
- One change for each flush at the end, and several changes that share one.

Every block of content says which file, which version and which position it belongs to. So for every byte that is found it is known where it came from.

## What counts as right

After the cut and the repair at the next start:

1. Each file is as it was at one moment of its history, as a whole. The size fits the content.
2. That moment is not before the last change that was confirmed.
3. Files that belong together are from the same moment.
4. A file that was not changed is unchanged.
5. Nothing of another file or of a removed one is in it.
6. The next change works, and what it writes is there after another start.
7. If the repair itself is cut at any place, the next one leads to the same files.

What comes out is sorted: right, older than confirmed, wrong and noticed, wrong and not noticed, nothing readable at all. For the ways that cannot do better, wrong is the expected result. It is counted, not hidden.

## Where the power is cut

- **Model**: at every place between two writes. A sector that is not safe has as many possible contents as it was written since the last flush, and the one before. All combinations of these over all sectors, if there are few enough; otherwise all that differ in at most a few sectors from "nothing of it" and from "all of it", and random ones from fixed seeds. The number of cuts and the number of possible ones are printed. "All" is said only where it was all.
- **Repair**: the same cuts once more in the writes of the repair.
- **After the repair**: one more change, shorter than the one that was cut, and cut as well. What is left of the old end of a journal or a log must not join what is new.
- **Short sequences**: all sequences of two and of three changes from a small set, in place of a list that somebody thought of.
- **Machine, afterwards**: QEMU records the writes and flushes of the driver. They have to be the ones the model has seen. The record shows a write that ended while a flush was running before that flush, although the flush does not cover it, so the driver also writes down itself what it sent and when it collected the end of it. From the record a disk is made for each cut, the kernel starts with it, repairs, and reports the files. The result has to be the one of the model.
- **Machine, really**: QEMU is ended from outside at any moment, and the kernel starts again with what is there. What QEMU has written stays with the host, so this cuts between writes, or inside one that is longer than a page.

## Left out on purpose

- Each flush of each way, one at a time: at how many cuts is the result wrong, and what is wrong?
- Each wait before a flush: the flush does not cover a write that has not ended.
- The checksum, the number of the version, the order of the two last steps.
- A flush that the disk ignores.
- Each sector in use, one at a time, changed, unreadable or misplaced after everything had been written: is wrong content handed out?
- Disks that no cut and no single damage can leave: does the store give a result or an error for each, and does it end?
- Mistakes are put into the store and into the driver, one at a time, to see whether the checks notice.

## Measurements

| What | How |
|---|---|
| writes, bytes and flushes for one change | counted in the model, for a small and a large file, for one change and for several that share a flush |
| reads and writes of the repair | counted, against the size of the journal or the log and against the number of files |
| space that is not available for files | counted |
| time for a change in the machine | the driver on the disk of QEMU, with the time of a write and of a flush alone beside it |

The times say something about QEMU and the disk below it, not about disks in general. The counts do not depend on that.
