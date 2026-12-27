# Disk rules: what a driver has to do, and what a disk promises about data

Sources, retrieved 2026-12-27. Nothing here was tried on a machine.

| Short | Source |
|---|---|
| NVMe | [NVM Express Base Specification 1.4c](https://nvmexpress.org/wp-content/uploads/NVM-Express-1_4c-2021.06.28-Ratified.pdf), 2021-06-28. One document for registers, admin commands and read, write, flush. The disk of QEMU says it follows 1.4 |
| Base 2.4 | [NVM Express Base Specification 2.4](https://nvmexpress.org/wp-content/uploads/NVM-Express-Base-Specification-Revision-2.4-Ratified-2026.07.31.pdf), 2026-07-31, the newest one |
| NVM 1.3 | [NVM Command Set Specification 1.3](https://nvmexpress.org/wp-content/uploads/NVM-Express-NVM-Command-Set-Specification-Revision-1.3-Ratified-2026.07.31.pdf), 2026-07-31, goes with Base 2.4 |
| QEMU | [QEMU 10.0.13](https://github.com/qemu/qemu/tree/98f88efe8f07067667b8d9b1a5ce9551d34036c1), the commit of the tag |

`§` is a section number. "Conclusion:" marks what is not a statement of a source.

## NVMe: what a small polled driver needs

One admin queue, one pair of queues for reading and writing, no interrupts. All section and figure numbers of this part: NVMe 1.4c, unless another source is named.

### Finding it

- PCI class 01h, subclass 08h, interface 02h (figure 15). QEMU: 1B36h:0010h, [ctrl.c L8718-L8729](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8718-L8729).
- The registers are behind BAR0 and BAR1 together, one address of 64 bits (§3). QEMU: 16 KiB with the default values, MSI-X table included, [ctrl.c L8613-L8643](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8613-L8643) (the size is a conclusion from the formula).
- PCI command register: bit 1 (memory space) and bit 2 (bus master) have to be 1, otherwise the registers do not answer or the disk cannot read the queues (§2.1.2, figure 12). Bit 10 switches the interrupt pin off.
- The memory has to be mapped so that accesses stay in order, uncacheable for example. Access with the width of the register, or 32 bits aligned. Anything else is undefined (§3).

### Registers

§3.1, figure 68.

| Offset | Bits | Name | What a driver does with it |
|---|---|---|---|
| 00h | 64 | `CAP` | bits 15:0 `MQES`: largest queue minus 1. 16 `CQR`: queues have to be contiguous. 31:24 `TO`: limit for a change of `RDY`, in units of 500 ms. 35:32 `DSTRD`: distance of the doorbells. 37: command set for reading and writing is there. 51:48, 55:52: smallest and largest page, 2^(12 + n) |
| 08h | 32 | `VS` | version, 00010400h for 1.4 |
| 0Ch | 32 | `INTMS` | writing ones masks interrupts. Not allowed when MSI-X is on |
| 14h | 32 | `CC` | bit 0 `EN`; 6:4 `CSS` = 0; 10:7 `MPS` = 0 for pages of 4 KiB; 13:11 `AMS` = 0; 15:14 `SHN`; 19:16 `IOSQES` = 6; 23:20 `IOCQES` = 4 |
| 1Ch | 32 | `CSTS` | bit 0 `RDY`; 1 `CFS`: fatal error; 3:2 `SHST`: 0 normal, 1 shutting down, 2 done |
| 24h | 32 | `AQA` | entries of the admin queues minus 1: 11:0 submission, 27:16 completion. 0 is not allowed |
| 28h | 64 | `ASQ` | physical address of the admin submission queue, aligned to a page |
| 30h | 64 | `ACQ` | the same for the admin completion queue |
| 1000h + 2q × (4 << `DSTRD`) | 32 | tail doorbell | of submission queue q; q = 0 is the admin queue |
| 1000h + (2q + 1) × (4 << `DSTRD`) | 32 | head doorbell | of completion queue q |

Doorbells are written, never read (§3.1.25, §3.1.26).

### Reset and start

§7.6.1 gives the order, §3.1.5 and §3.1.6 the conditions.

1. If `CC.EN` is 1: wait until `RDY` is 1 (clearing `EN` while `RDY` is 0 is undefined), then write `EN` = 0. The firmware may have left the disk running. (That case is a conclusion.)
2. Wait until `RDY` is 0. Limit: `CAP.TO` × 500 ms.
3. Fill the memory of both admin queues with zeros. The phase bits of the completion queue have to be 0 before `EN` becomes 1 (figure 125).
4. Write `AQA`, `ASQ`, `ACQ`. Only while `EN` is 0.
5. Write `CC` with `CSS`, `MPS`, `AMS` = 0, `IOSQES` = 6, `IOCQES` = 4 and `EN` = 1. `MPS`, `CSS` and `AMS` may only change while `EN` is 0.
6. Wait until `RDY` is 1. Limit: `CAP.TO` × 500 ms. `CFS` = 1 ends the waiting: the disk has failed. The admin queue must not be used before `RDY` is 1.
7. Identify controller, identify namespace.
8. Create the completion queue, then the submission queue.

- A reset by `EN` = 0 removes all queues but the admin queue. `AQA`, `ASQ` and `ACQ` keep their values (§7.3.2).
- After a power failure the start may take longer. `TO` is the value for the worst case (figure 69).
- Figure 79 says "`CAP.TO` seconds", figure 69 gives units of 500 ms. Figure 69 defines the field. (Conclusion.)
- Base 2.4 §3.5.4: a disk that sets `CAP.CRMS` has a longer limit in `CRTO` (68h). `CAP.TO` is its lower byte only up to FFh. A disk that follows 1.4 does not have it.
- No limit in time was found for a command. The driver has to choose one.
- QEMU does step 5 and step 6 in one: `RDY` or `CFS` is set when the write to `CC` returns, [ctrl.c L7906-L7938](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L7906-L7938). What it checks: [ctrl.c L7748-L7804](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L7748-L7804). `TO` is 15 (7.5 s), `MQES` 2047, `CQR` 1, `DSTRD` 0, pages of 4 to 64 KiB: [ctrl.c L8945-L8955](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8945-L8955), [ctrl.c L9150](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L9150).

### Queues

§4.1, §7.2.

- An entry of a submission queue has 64 bytes, one of a completion queue 16.
- A queue with n entries holds n - 1. Empty: head = tail. Full: head = tail + 1, modulo n (§4.1.1, §4.1.2).
- To send: write the entry at the tail, advance the tail, write the new tail to the doorbell. One write of the doorbell can hand over several entries.
- Conclusion for x86-64: a store to normal memory and a later one to uncacheable memory reach the device in that order. The compiler may still move them, so both have to be marked.
- An entry that was sent must not change until it has been consumed. That is reported by the field `SQHD` of any completion of that queue: all entries before it are free again (figure 124). It says nothing about whether those commands have ended.
- Commands end in any order. The identifier in the completion says which one (§7.2.1). Identifiers of commands under way have to differ. FFFFh is not to be used.
- The completion queue has to have room, otherwise the disk stops (§4.1). Conclusion: with as many entries as the submission queue it cannot run full.

Create the queues, admin commands, §5.3, §5.4. Memory contiguous, aligned to a page, the completion queue filled with zeros:

| | Opcode | `PRP1` | `CDW10` | `CDW11` |
|---|---|---|---|---|
| completion queue | 05h | address | entries - 1 in 31:16, number of the queue in 15:0 | bit 0 = 1: contiguous. Bit 1 = 0: no interrupts. 31:16 = 0 |
| submission queue | 01h | address | the same | bit 0 = 1. 31:16: number of its completion queue |

- The numbers start at 1. At least one pair is always there (figure 287), so the first one can be created without asking for the number (conclusion). §7.6.1 step 8 recommends to ask, with Set Features 07h.
- QEMU refuses the completion queue if `IOSQES` and `IOCQES` are not 6 and 4, and both queues if they are not contiguous: [ctrl.c L5635-L5663](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L5635-L5663), [ctrl.c L4936-L4955](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L4936-L4955).
- The admin completion queue always belongs to interrupt vector 0 (figure 83). A driver that only polls masks it in `INTMS` or with bit 10 of the PCI command register.

### An entry of the submission queue

Figures 105, 106. All other bytes 0.

| Bytes | Field |
|---|---|
| 0 to 3 | bits 7:0 opcode; 9:8 = 0; 15:14 = 0: page lists; 31:16 identifier |
| 4 to 7 | namespace |
| 24 to 31 | `PRP1` |
| 32 to 39 | `PRP2` |
| 40 to 63 | `CDW10` to `CDW15` |

### An entry of the completion queue

§4.6, figures 123 to 127.

| Bytes | Field |
|---|---|
| 0 to 3 | result of some commands |
| 8 to 11 | bits 15:0 `SQHD`; 31:16 number of the submission queue |
| 12 to 15 | bits 15:0 identifier; bit 16 phase; 24:17 status code; 27:25 type of the status; 31 "do not try again" |

- The entry at the head is new if its phase bit has the expected value: 1 in the first pass through the queue, 0 in the second, and so on. The expected value flips when the head goes back to 0.
- The disk writes the phase bit last (§4.6). Conclusion: read bytes 12 to 15 first, the rest after them.
- After reading: advance the head, write it to the head doorbell. Several entries can be handed back with one write.
- Bits 31:17 all 0: the command succeeded. Anything else is an error.

Errors that matter here, figures 128 to 133:

| Type | Code | |
|---|---|---|
| 0 | 02h | a field of the command is wrong, also: transfer too large |
| 0 | 04h | error while moving the data |
| 0 | 05h | aborted because of the announced loss of power |
| 0 | 0Bh | wrong namespace |
| 0 | 13h | offset in the page list not allowed |
| 0 | 80h | sector behind the end |
| 0 | 82h | namespace not ready yet |
| 2 | 80h | the data could not be written |
| 2 | 81h | the data could not be read |

QEMU reports every failed write of the host as 2/80h, a failed read as 2/81h, a failed flush as 2/80h: [ctrl.c L2162-L2181](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L2162-L2181), [ctrl.c L3530-L3533](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L3530-L3533).

### Identify

Admin command 06h, 4096 bytes to `PRP1`, §5.15. `CDW10` = 1: controller, namespace field 0. `CDW10` = 0: the namespace named in bytes 4 to 7. `CDW10` = 2: list of the active namespaces above the given one.

Controller, figure 251:

| Bytes | Name | |
|---|---|---|
| 77 | `MDTS` | largest transfer: 2^n × the smallest page of `CAP`. 0: no limit |
| 91:88 | `RTD3E` | how long a shutdown takes, in µs. 0: not said |
| 512, 513 | `SQES`, `CQES` | sizes of the entries, bits 3:0 are 6 and 4 |
| 519:516 | `NN` | largest number of a namespace |
| 525 | `VWC` | bit 0: there is a volatile write cache. 2:1 = 3: a flush with namespace FFFFFFFFh is for all |
| 527:526 | `AWUN` | blocks - 1 that are written as a whole as seen by other commands |
| 529:528 | `AWUPF` | blocks - 1 that are written as a whole also if the power fails |

Namespace, figures 249, 250:

| Bytes | Name | |
|---|---|---|
| 7:0 | `NSZE` | size in logical blocks. All zeros in the answer: this namespace is not there |
| 24 | `NSFEAT` | bit 1: `NAWUN` and `NAWUPF` count in place of the values of the controller |
| 26 | `FLBAS` | bits 3:0: the format in use |
| 35:34, 37:36 | `NAWUN`, `NAWUPF` | as above, for this namespace. 0: the value of the controller |
| 41:40, 43:42, 45:44 | `NABSN`, `NABO`, `NABSPF` | borders that such a write must not cross: distance in normal use, first one, distance for the power failure. 0: none |
| 128 + 4 × format | `LBAF` | bits 23:16: size of a block as a power of two, 9 = 512, 12 = 4096. 15:0: bytes of metadata, have to be 0 here |

QEMU without further options:

| | Value | |
|---|---|---|
| namespace | number 1 with `drive=` at the controller; `NN` is 256 all the same | [ctrl.c L8919](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8919) |
| block | 512 bytes, or `logical_block_size` | [ns.c L100-L156](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ns.c#L100-L156) |
| `MDTS` | 7: 512 KiB | [ctrl.c L9130](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L9130) |
| `VWC` | 7: write cache, flush for all allowed. Fixed, also with `write-cache=off` | [ctrl.c L8932](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8932) |
| `AWUN`, `AWUPF` | 0, 0: one block. Options `atomic.awun`, `atomic.awupf` | [ctrl.c L9153-L9155](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L9153-L9155), [ctrl.c L8548-L8568](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8548-L8568) |
| `NAWUN`, `NAWUPF`, borders | never set | not found in `hw/nvme` |

### Page lists

§4.3, figure 106. All addresses are physical. p is the page size of `CC.MPS`, here 4096.

- `PRP1`: address of the data. It may lie in the middle of a page, but bits 1:0 have to be 0.
- The first page takes p - (offset of `PRP1` in its page) bytes. What is left after it decides about `PRP2`:

| Left | `PRP2` |
|---|---|
| nothing | reserved, 0 |
| up to p bytes | address of the second page, offset 0 |
| more than p bytes | address of a list of 64-bit addresses, one for each further page, each with offset 0 |

- The list itself is aligned to 8 bytes and may start in the middle of a page.
- If the list does not fit up to the end of its page, its last entry there is the address of the next page of the list. Conclusion: a list that starts at a page takes 512 entries, 2 MiB; with an `MDTS` of 512 KiB one page for each command is enough and chaining never happens.
- A data buffer that is not aligned to 4 bytes cannot be given to the disk. It has to be copied, or refused.
- QEMU: [ctrl.c L887-L982](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L887-L982). An offset where none is allowed gives 0/13h. Bits 1:0 of `PRP1` are not checked there.

### Read, write, flush

Figure 350, §6.8, §6.9, §6.15.

| | Opcode | `CDW10`, `CDW11` | `CDW12` | `PRP1`, `PRP2` |
|---|---|---|---|---|
| flush | 00h | 0 | 0 | 0 |
| write | 01h | first block, 64 bits | 15:0 blocks - 1; bit 30 `FUA`; bit 31 = 0 | data |
| read | 02h | first block, 64 bits | the same | data |

- The namespace has to be set in all three.
- A transfer above `MDTS` is refused with 0/02h. The driver has to cut it into several commands. Each of them is then a write of its own for everything that is said below about whole writes.
- **A flush covers the commands that had ended before it was sent** (§6.8). A flush that is sent while writes are under way does not have to wait for them. So: read the completions of all writes, then send the flush, then read its completion.
- What a completed write is worth without a flush: see the next part.

### Shutdown

§7.6.2, figure 78, figure 79.

1. Send nothing more, wait for what is under way.
2. Remove the submission queue (admin 00h), then the completion queue (admin 04h), number in `CDW10`.
3. `CC.SHN` = 1, `EN` stays 1. Wait until `CSTS.SHST` is 2. Limit: `RTD3E`, or at least 1 s if that is 0.

Afterwards the power can go. To use the disk again: reset by `EN` = 0 and the whole start.

QEMU does a flush at step 3 and reports the end at once: [ctrl.c L7911-L7915](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L7911-L7915), [ns.c L691-L694](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ns.c#L691-L694).

### Where QEMU is more patient than a disk

Conclusions from its source; mistakes that do not show there:

- `RDY` changes at once, so a missing wait is not noticed.
- Doorbells: a tail beyond the end of the queue is ignored without an answer, [ctrl.c L8243-L8258](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L8243-L8258).
- `PRP1` that is not aligned to 4 bytes is accepted.
- A flush needs no write to have ended in order to succeed. The block layer below decides what it covers, see the part on QEMU.
- A reset waits for the writes that are under way, [ctrl.c L7652-L7671](https://github.com/qemu/qemu/blob/98f88efe8f07067667b8d9b1a5ce9551d34036c1/hw/nvme/ctrl.c#L7652-L7671). A real disk may drop them.

## NVMe: what is promised about data

### What a completed write is worth

After a write has completed, reads that are sent later return its data. The exception (1.4c §6.4.2, NVM 1.3 §2.1.4.3.2) needs all of these together:

- the disk has a volatile write cache,
- the cache is on,
- the write did not set `FUA`,
- no flush of the same namespace has completed since,
- the power went without the shutdown procedure, normal or abrupt, having been completed.

Then a read "may return older data". How old is not said. NVM 1.3 speaks only of reads that return data at all, so an error is possible as well.

- `VWC` bit 0 in the answer to Identify says whether there is a volatile cache. A cache whose content reaches the medium when the power fails does not count as volatile and is not reported there (§5.21.1.6). So a disk with capacitors may say that it has none.
- The cache is on or off by feature 06h, bit 0 (§5.21.1.6, figure 285). Without a volatile cache setting it is refused. Base 2.4 §5.2.30.1.4 adds what off means: what a command has written is on the medium when it ends.
- Base 2.4 has a bit for one namespace that says there is no volatile cache for it (`VWCNP`).

### Flush

§6.8, in Base 2.4 §7.2.

- It puts on the medium what was written by the commands of the namespace that had **completed before the flush was submitted**.
- Commands that had been sent and had not ended are not covered. The disk may write out more, and does not say so.
- With no volatile cache, or with the cache off, it succeeds and does nothing.
- It is one command among others: it does not hold back commands that are sent after it.

Conclusion: a write that is sent after a flush, but before the flush has completed, can reach the medium before everything that the flush covers. So the sector that makes a change count has to wait for the completion of the flush, not only be sent after it.

### FUA

- Write (figure 406): data and metadata are on the medium before the completion is reported. This holds for this command only. The text says that there is no implied order with other commands.
- Read (figure 376): the blocks are first written out if they are in the cache, then read from the medium.

Conclusion: `FUA` replaces the flush after the closing sector, not the flush before it.

### Order

- Apart from fused commands each command stands alone. The disk does not look whether two commands touch the same blocks. If an order is needed, the host makes it (§6.3, NVM 1.3 §2.1.2).
- Commands of one queue may be taken and may end in any order (§4.13).

Conclusion: two writes to the same block that are under way together leave either of the two. After a cut the order of the writes that are not safe says nothing, not even for writes that were sent one after the other and had both completed.

### A write that is cut off

§6.4.2 and figure 251, NVM 1.3 §2.1.4.3.

| The write | Reads after the failure |
|---|---|
| has at most `AWUPF` blocks (`NAWUPF` if the namespace names one) and does not cross a boundary | all old or all new, for the whole write |
| is longer, or crosses a boundary | "no guarantee" about the data in its range |

- `AWUPF` counts from 0: 0 means one block. It is allowed to be 0, and then only a write of a single block is promised to be whole.
- The boundaries come from `NABSPF` and `NABO` of the namespace (§6.4.3). 0 means there are none.
- The definition of a torn write speaks of some blocks with old and some with new content. This describes the case, it is not a promise for a longer write.
- `AWUN` is something else: it says what other commands see while all goes well, and has nothing to do with a failure (§6.4.1). It may be larger than `AWUPF`.
- `MDTS` is something else again. A write as long as `MDTS` allows is one command and still not whole.
- NVM 1.3 §2.1.4.5 has a mode in which each part of a write between two boundaries is whole for itself.
- The metadata of a block is written together with the block (§4.5).

Not said in the text:

- What a cut does to blocks beside the ones being written. Measurements of flash chips show that it can do something (below).
- Whether a write of several blocks that had completed and is then lost from the cache is lost as a whole. The rule above is about writes that are interrupted. Conclusion: count on each block for itself.
- How a block that has become unreadable is told. The read then ends with an error, for example 2/81h (unrecovered read error, figure 133). Conclusion: an error when reading after a cut is one more thing that a repair has to be able to meet.

### Shutdown and reset

- Shutdown notification (§7.6.2, Base 2.4 §3.6.1): the host says that the power will go. When `SHST` is 2, the power may go: what had completed is kept, without a flush. 01b is the normal way, 10b the abrupt one for the case that there is little time. Without it, only flush and `FUA` count.
- Reset by `EN` = 0: writes whose completion has been posted are not lost by it (figure 78). Nothing is said for those that were under way.
- Base 2.4 §8.2.6 describes a signal by which the machine tells the disk that the power is failing. It is optional and not in 1.4c.

### What a read after a cut may return

Conclusion from all of the above, for one block and with a disk that keeps to the text:

| Last writes to the block | Possible |
|---|---|
| completed, then a flush sent and completed; or completed with `FUA` | this write |
| completed, no flush after it | this write or an older one, back to the last one that is safe |
| not completed, one block | this write, or what would be there without it |
| not completed, part of a longer write than `AWUPF` | anything, or an error; in practice old or new for each block |
