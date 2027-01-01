# crash-safe-writes

Research notes: what is left on a disk if the power fails while a file is being written, x86_64.
The same changes of the same files, written in several ways, and the power cut at every place.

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

Not looked at: directories and rights, disks that wear out, several disks, several writers at once, encryption.

## Known before the start

- From the notes of [uefi-elf-loader](https://github.com/DokaDev/uefi-elf-loader): after the loader has left the firmware there is no driver for a disk. The direct map holds memory only, so the kernel has to map the registers of a device itself.
- The NVMe disk of QEMU 10.0.13 reports a write cache and promises that one logical block is written whole. The bit that asks for a write to go past the cache (`FUA`) is defined in its [header](https://github.com/qemu/qemu/blob/v10.0.13/include/block/nvme.h#L741) and used nowhere in the [device](https://github.com/qemu/qemu/blob/v10.0.13/hw/nvme/ctrl.c).
- QEMU can write down every write and every flush that reaches a disk, in their order and with their data ([blklogwrites](https://github.com/qemu/qemu/blob/v10.0.13/block/blklogwrites.c)).

- What disks promise, and what was measured of real ones: [disk-rules.md](docs/disk-rules.md). How 14 existing systems write: [existing-systems.md](docs/existing-systems.md).

What is to be tried and how: [plan.md](docs/plan.md).

## From trying

On a model of a disk, with the power cut after every write and every flush, and every disk covered that is possible then, at some places a sample of them. All tables: [cuts.md](docs/cuts.md). What each way writes, reads and flushes: [counts.md](docs/counts.md).

- Over the old content: of 36150 possible disks after cuts in a list of changes that share their flushes, 35358 have wrong content and nobody notices. With a checksum 35148 are noticed, and 344 are still wrong: two files that belong together, one old and one new.
- New blocks first and then the entry: every single file is old or new. Two files are not, if their entries are in different sectors.
- Content of another file, or of a removed one (the two are not told apart): in place on 1735 of the 36150 disks. All other ways never gave any on a disk that keeps its promises.
- A journal with new blocks for the content, copy on write and only append: right on every disk tried that keeps its promises, also if the repair is cut, once or twice, and in all 1844 sequences of three changes from a small set.
- Copy on write has two roots, but if the newer one is lost later, the older one leads to blocks that were written over: on 82 of 586 disks wrong content that is not noticed. If those blocks are kept for one more change, on none of 596.
- Within a change a checksum can take the place of every flush but the last one. After that flush "confirmed" is said, and without it what was confirmed is lost.
- Journal for the entries: content, entries, one flush, the closing sector, one flush. A third one between content and entries changed nothing. If the content goes over the old blocks instead of new ones, a list with only new files, appending and removing came out right. A file that is written over can be half new, and nobody notices.
- Some flushes of the repair are needed only if the same content is written again after a cut. A list with new content in each change does not find that.
- A disk that ignores flushes: only append and copy on write with a checksum gave old files or none, but never wrong ones. Copy on write often did not open. The journal for the entries with a checksum lost the next change on some of the chosen disks. In place and new place with a checksum gave one of two files old. All others gave wrong content that is not noticed.
- One damaged sector later on: without checksums it is handed out. Only append, copy on write and the journal for the entries, each with a checksum, never did that. The journal for everything did with 490 of 17940 changed sectors, because its checksum does not cover what was copied to its place.
- If the damaged sector is in the journal or the log, the store goes back to an older state. A cut leaves nothing confirmed behind the place where the journal ends, damage does, so the store can say that something is missing. Only if the last confirmation itself is damaged it looks like a cut. Copy on write goes back to its older root and does not say so.
- A checksum in the start sector of a journal: none of the 195 changes tried in it leads to an older state any more. The price is that the store does not open after changes that would have done no harm either, and there is only one start sector.
- Disks with nonsense on them, 200000 for each way: the store gives a result or an error for all. The first run stopped in ten of the 14 ways.
- One small change by itself is two flushes with a journal or copy on write, one with a checksum in place of the first. 8 changes for one confirmation need as many as one. To find out at the start whether something is missing, this store has to read the whole journal.

In the kernel, on the NVMe disk of QEMU:

- The store sends the disk the same writes, waits and flushes as on the model, compared one by one with the record of QEMU.
- From that record disks were made as a cut would have left them, and the kernel started on them: all 14 ways, 49317 disks with KVM and 6210 with TCG. It finds, does and leaves the same as an ordinary program on all of them. The nine ways that are always right in the model are right here on every disk.
- QEMU ended with SIGKILL in the middle of the changes, six ways, files looked at 766 times after it: over the old content 33 of 131 are not right, with new blocks 2 of 135, both times one of two files that belong together. The two journals, copy on write and only append: right all 500 times. This does not show whether the flushes are needed, because the host keeps what QEMU has written. Both in [machine.md](docs/machine.md).
- Single mistakes put into a copy of the code, one at a time ([mistakes.md](docs/mistakes.md)). In the driver 35: 28 are noticed, 7 are not, most of them because the disk of QEMU shows no difference. In the store and the program that cuts 171: 157 are noticed, 13 are not and have a reason, 1 does not come to an end.

## Measurements

KVM on an AMD CPU, in a virtual machine that runs in another one. Reads, writes and flushes go to the disk of the host. Medians of three runs, in ms, lowest to highest: all numbers, the other four ways and how they were taken are in [times.md](docs/times.md).

| Way | one file of 100 bytes | 8 of them, one confirmation | one file of 57344 bytes | start |
|---|---|---|---|---|
| only append | 8.3 to 8.4 | 8.5 | 8.6 | 32 to 86, grows with the log |
| journal for everything, checksum | 8.4 | 8.5 | 8.6 | 22 to 30 |
| journal for the entries, checksum | 8.3 to 8.4 | 8.5 | 8.6 to 16.7 | 14 to 16 |
| journal for everything | 16.7 | 16.8 to 16.9 | 16.9 | 22 to 30 |
| journal for the entries | 16.7 | 16.7 | 16.7 to 24.1 | 15 to 16 |
| copy on write, checksum | 16.7 to 25.0 | 16.8 to 25.0 | 16.7 to 16.9 | 3.4 to 3.5 |
| copy on write | 16.7 to 25.0 | 16.7 to 25.0 | 16.7 to 17.3 | 3.1 to 3.3 |
| new place, checksum: not safe for two files | 8.4 to 16.7 | 8.5 to 16.8 | 8.6 to 9.4 | 5.1 to 5.5 |
| new place: not safe for two files | 16.7 | 16.7 | 13.9 to 16.6 | 0.5 to 0.6 |
| in place: not safe | 9.0 to 16.7 | 14.4 to 16.8 | 8.6 to 10.3 | 0.5 to 0.6 |

- A write takes 0.3, a flush after it 8.3 and more. So the flushes make the time, and the size of a file hardly matters up to 57344 bytes.
- One flush takes 8.3 if everything before it went to one place, and often twice as much, with three places up to three times, if they are apart from each other. That can change from run to run. Only append and the journal for everything with a checksum write one confirmation to one place, and had the same in all runs.
- To write in place is not faster here than a journal with a checksum.
- The ways that are fastest for a change need the longest start: a journal has to be copied to its place, a log to be read.

## Open

- A real disk whose power is cut. All that is said about real disks here is from reading.
- Whether the flushes are enough and needed on such a disk. The kernel shows only that it sends the ones that were tried in the model.
- What the disk below the host is, and why one flush for two places takes sometimes 8.3 and sometimes 16.7. The times of an SSD may put the ways in another order.
- Damage to the last confirmation looks like a cut. A second place that says how far it went was not tried, nor a second start sector.
- A disk with sectors of 512 bytes outside and 4096 inside, where a cut write can also harm the sectors beside it. The model does not have that.
- At many places there were too many possible disks to cover all of them. The tables say where it is a sample.
- One loop in the store has no limit of its own. No disk was found with which it does not end, also not among 200000 with nonsense for each way.
- The waits at the start of the driver and the order of its accesses rest on the specification only.
- The driver asks the disk whether a command has ended. With an interrupt the CPU could do something else in these 8 ms.

## To repeat

Needs podman, make, python3 and the submodule: `git submodule update --init`. The first start of the container needs the network, the runs in QEMU need `/dev/kvm` or `tcg` in place of `kvm`.

| Command | What |
|---|---|
| `make check` | the tests, and builds the kernel |
| `make cuts WHAT=changes` | the cuts in the model. Also `repair`, `again`, `shorter`, `sequences`, `left-out`, `damages`, `nonsense`, `counts` |
| `make boot` | the kernel with the tries of its driver; `tools/boot.sh` lists the other runs at its head |
| `tools/ways.sh kvm` | all ways in the kernel, on disks made from the record |
| `./dev tools/kill.py` | QEMU ended in the middle; the first lines of the file say how |
| `tools/times.sh kvm` | the times, 10 to 11 minutes with nothing else running |
| `make store-mistakes`, `make driver-mistakes` | the mistakes |

GPL-2.0-or-later.
