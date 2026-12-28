# Mistakes put in

Single mistakes in a copy of the code, one at a time, to see whether the tests notice them.

## Driver

35 mistakes, 28 noticed, 7 not. The same 28 with KVM and with TCG, one whole run of each. `make driver-mistakes` repeats it, with KVM; it takes 15 to 20 minutes.

Four runs of the kernel can notice one:

- driver: its own tests, writing and reading in all sizes and places, errors made on purpose
- unreadable: one sector that QEMU fails to read
- record: all commands compared with what QEMU [recorded](plan.md)
- store: a journal on the disk, compared in the same way

The table is from TCG. An empty field: the run was not made because it was not expected to notice, or it noticed nothing.

| Mistake | driver | unreadable | record | store |
|---|---|---|---|---|
| flush: does not wait for its end |  |  | x | x |
| flush: never sent, says done |  |  | x | x |
| flush: for namespace 0 | x |  | x | x |
| wait: returns after one end |  |  | x | x |
| wait: does nothing | x |  | x | x |
| read: returns before its end | x |  |  | x |
| completion: phase bit not looked at | x |  | x | x |
| completion: neither phase bit nor identifier looked at | x |  | x | x |
| completion: phase never changes | x |  | x | x |
| completion: head never told | x |  | x | x |
| command: tail told before the entry is written | x |  | x |  |
| page list: the second page where the list belongs | x |  | x |  |
| page list: pages counted from the start of the data, not of its page | x |  |  |  |
| page list: one entry short | x |  | x |  |
| page list: a list where the second page is enough | x |  | x |  |
| page list: one for all commands |  |  | x |  |
| status: ignored | x | x |  |  |
| status: only the lower 8 bits looked at |  | x |  |  |
| status: unreadable sector as another error |  | x |  |  |
| status: error of a write not kept | x |  |  |  |
| status: error of a write not reported | x |  |  |  |
| status: error of a write reported again and again | x |  |  |  |
| queue: disk told one entry too many | x |  | x | x |
| queue: disk told one entry too few | x |  | x | x |
| sector: one too many | x |  | x | x |
| sector: upper half of the number left out | x |  |  |  |
| length: too long a command is sent | x |  |  |  |
| length: limit of the disk not looked at | x |  |  |  |

- A flush that does not wait for its end is seen by no test that only reads back what was written. All of it is there, the power has not failed. The comparison with the record sees it by a rule of its own. With this rule switched off only the cuts made from the record show it: of 883 disks after a cut 844 are right.
- The upper half of the sector number was seen by nothing at first. The driver wrote to sector 0 in place of sector 2^32, and no test had asked for a sector that far away.

Not noticed:

| Mistake | Why |
|---|---|
| completion: head told before the entry is read | with at most 63 under way the disk comes back to this entry only after commands that are sent later |
| queue: as many under way as it has entries | QEMU takes a command from the queue almost at once, so it is hardly ever full. With tcg the driver's tests notice it in some runs |
| write through: another bit | QEMU looks at neither of them |
| start: does not wait for the end of the reset | QEMU does all of it before the write to the register returns |
| start: does not wait until the disk is ready | QEMU does all of it before the write to the register returns |
| order: the compiler may move accesses across a register | this compiler makes the same code from it |
| order: completion read without acquire | the CPU keeps loads in order, and no run has shown that the compiler had moved one |

So the waits at the start and the order of the accesses rest on reading the specification and not on a test. A real disk may take its time after a reset, the one of QEMU does not.


## Store

171 mistakes, 157 noticed, 13 not, 1 does not end. `make store-mistakes` repeats it; it takes about 40 minutes with five processors.

|  | put in | noticed | not noticed | does not end |
|---|---|---|---|---|
| the store | 144 | 131 | 12 | 1 |
| the program that cuts, and the model of the disk | 27 | 26 | 1 | 0 |

Which tests notice the most, and how many mistakes are noticed by one test alone:

| Test | noticed | alone |
|---|---|---|
| what each way promises | 78 |  |
| cuts in the repair and in the change after it | 71 | 3 |
| all sequences of two changes | 70 |  |
| many cuts, one after the other | 62 | 4 |
| random changes give what an array gives | 41 |  |
| whatever is on the disk, there is a result or an error | 33 | 16 |
| content over the old one: right as long as nothing that counts is written over | 30 |  |
| a full disk | 29 | 1 |
| one of two roots cannot be read | 24 | 2 |
| after an error of the disk nothing more is written | 23 | 2 |
| a journal that fills up in the middle of a group | 21 | 2 |
| the checks can fail | 19 | 3 |
| a sector that has changed | 18 | 4 |
| asking only for what is read finds the same as trying every disk | 14 |  |
| places that are left out show nothing else | 14 |  |
| a cut while a store is made | 12 | 3 |
| a new store in the place of an older one | 12 | 2 |
| a file that needs all blocks | 11 | 1 |
| a change of nothing | 11 |  |
| what cannot be done changes nothing | 10 |  |
| the older root after a start | 9 | 2 |
| no whole writes: the same, but only where several sectors were one write | 9 |  |
| no whole sectors: old, new, half of each, or nothing to read | 7 |  |
| an end where the next group would begin | 6 | 1 |
| one bit in the start sector | 6 | 2 |
| usual: a flush without a wait covers nothing that was only given | 6 |  |
| usual: two writes to the same sector can leave the older one | 6 |  |
| usual: the same bytes are the same disk | 5 |  |
| usual: a flush covers what had ended | 4 |  |
| in order: everything up to some point | 4 |  |
| a second cut | 4 |  |
| a copy goes its own way | 3 |  |
| rules of the interface that a store must not break | 3 | 3 |
| shapes that are none | 2 |  |
| flushes and writes of one change | 2 |  |
| a read returns what was written last | 1 |  |
| operations are counted and written down | 1 |  |
| an error of a write comes with the next wait | 1 |  |
| usual: any sector that is not safe is there or not | 1 |  |
| ignores flushes: nothing is ever safe | 1 |  |
| what nobody reads is not asked for | 1 |  |

Where a test stops the program, the ones after it have not run. So these are the least numbers.

Not noticed:

| Where | Mistake | Why |
|---|---|---|
| store/store | table: a changed sector is given only once | it is given once more with every later group: more writes, the same content |
| store/store | nonsense: number of an entry not looked at | both places of a sector of the table then have the same highest number, and the older one can be taken: only wrong files, and only after this damage |
| store/copy_on_write | start: checksum of the root not compared | it is one sector, and that is old or new as a whole on the disks of these tests |
| store/copy_on_write | start: root of another store counts | a new store writes over both roots and flushes that: only a disk that ignores it could give one back |
| store/journal | a freed block is still looked for in the journal | its old content is brought home too: one write more, and nobody reads a free block |
| store/journal | repair: everything twice | the same content goes to the same places, and nothing reads them in between |
| store/journal | nonsense: a group may be longer than the journal | its end is then looked for behind the journal and not found; only more is read, on a large disk very much more |
| store/journal | nonsense: tail outside of the journal | places are counted all around the journal, so it leads to a place where no group is found: an older state, and nobody asks for that where the start sector has no checksum |
| store/append | moving: checksum of the block not looked at | the checksum is moved along with the content, so whoever reads the file still finds it |
| store/append | damage: records that were found at the start are not safe | until the next confirmation a damaged log is taken for one that was cut off |
| store/layout | both roots in the same 4096 bytes | on the disks of these tests a cut hits only the sectors that are being written |
| store/append | record: goes on over what is in use | the numbers go up from one record to the next, so the chain ends before the first one comes again |
| tests/cuts | a false alarm is not one | there is none, and a store that gives one is noticed by the lives too |

Does not end: full disk: nothing to confirm, so the older root stays. It goes round in the store without asking the disk for anything, so no test can stop it. Left alone for 200 seconds of processor time; without the mistake the longest of these tests takes 16.

In the first run 7 were not noticed and had no reason. For them tests were added or extended: the older root after a new start, a full log, a store that refuses every change, and three checks of the program that cuts which nothing had looked at. One new test then noticed a mistake for a wrong reason, a number written into the test. It was corrected and run against all 171 again, and the three mistakes with another result were run again with all tests.

Noticed, with the number of tests, and the name if it is only one:

| Where | Mistake | Tests |
|---|---|---|
| store/store | flush: sent before the writes have ended | 10 |
| store/store | memory used again before the writes have ended | 10 |
| store/store | read before the writes have ended | 3 |
| store/store | open: does not wait for the writes of a broken store | after an error of the disk nothing more is written |
| store/store | checksum: not compared | 6 |
| store/store | checksum: over all but the last sector of a block | 18 |
| store/store | a block whose checksum is wrong counts as there | 4 |
| store/store | blocks of a group: only the first entry is compared | 4 |
| store/store | group: same number for the next one | 7 |
| store/store | entry: keeps the number of the older group | 5 |
| store/store | start: numbers begin again at 1 | 6 |
| store/store | start: blocks in use taken for free | 10 |
| store/store | start: entries are not checked | 2 |
| store/store | table: only the first changed sector is given | 4 |
| store/store | write: old content of the first block is lost | 7 |
| store/store | write: old content of the last block is lost | 5 |
| store/store | write: a block after the last old one is read | 8 |
| store/store | content: neighbours that are none in one write | 10 |
| store/store | change after an error of the disk | after an error of the disk nothing more is written |
| store/store | new store: other sectors written while the older one still counts | a cut while a store is made |
| store/store | new store: no flush after the older one is erased | a cut while a store is made |
| store/store | new store: no flush before sector 0 | a cut while a store is made |
| store/store | new store: table not erased | 2 |
| store/store | sector 0: checksum not compared | 2 |
| store/free_blocks | old blocks are free at once | 6 |
| store/free_blocks | old blocks are never free again | 9 |
| store/free_blocks | blocks that stay are freed too | 6 |
| store/free_blocks | full disk: no look at how many are free | whatever is on the disk, there is a result or an error |
| store/free_blocks | full disk: refused although confirming would help | 3 |
| store/free_blocks | full disk: refused although confirming twice would help | a journal that fills up in the middle of a group |
| store/free_blocks | full disk: not confirmed before the old blocks are used | 3 |
| store/free_blocks | over the old ones: these are free as well | 6 |
| store/free_blocks | over the old ones: counted as if all were new | a file that needs all blocks |
| store/in_place | blocks behind a shorter file stay in use | 2 |
| store/in_place | full disk: one block too late | 3 |
| store/new_place | entries before the content | 5 |
| store/new_place | entries always at the same place | 5 |
| store/new_place | start: the older entries count | 4 |
| store/new_place | start: the content is not compared | 4 |
| store/new_place | start: entries without their content are not erased | 2 |
| store/new_place | start: the second place is read as the first | 10 |
| store/copy_on_write | root before the table and the content | 5 |
| store/copy_on_write | nonsense: number of a root not looked at | whatever is on the disk, there is a result or an error |
| store/copy_on_write | nonsense: a root may lead anywhere | whatever is on the disk, there is a result or an error |
| store/store | nonsense: a number that is too high is counted on | whatever is on the disk, there is a result or an error |
| store/store | nonsense: size of an entry not looked at | whatever is on the disk, there is a result or an error |
| store/store | nonsense: places of an entry not looked at | 2 |
| store/store | nonsense: a block that two files have is given back twice | whatever is on the disk, there is a result or an error |
| store/copy_on_write | no flush before the root | 6 |
| store/copy_on_write | table written over in place | 6 |
| store/copy_on_write | root always at the same place | 7 |
| store/copy_on_write | start: the older root counts | 6 |
| store/copy_on_write | start: checksum of the table not compared | 6 |
| store/copy_on_write | start: the content is not compared | 4 |
| store/copy_on_write | start: a root without its table is not erased | cuts in the repair and in the change after it |
| store/copy_on_write | both roots: table written over where the older root leads to | 2 |
| store/copy_on_write | both roots: place in the older root not kept up to date | one of two roots cannot be read |
| store/copy_on_write | both roots: after a start nothing is known of the older one | the older root after a start |
| store/copy_on_write | both roots: after a start the blocks of the older one are free | the older root after a start |
| store/store | both roots: blocks of the older one are free at once | one of two roots cannot be read |
| store/store | both roots: blocks of the older one counted as free too early | 2 |
| store/ring | what goes over the end is not written at the start | 7 |
| store/ring | what goes over the end is written behind it | 8 |
| store/ring | what goes over the end is not read at the start | 7 |
| store/ring | goes round one sector too early | 7 |
| store/ring | goes round one sector too late | 18 |
| store/ring | distance over the end one too small | 3 |
| store/journal | end before the group | 6 |
| store/journal | no flush before the end | 8 |
| store/journal | emptied: no flush after what was copied to its place | 5 |
| store/journal | full: one sector too late | 5 |
| store/journal | full: room for the end is not counted | 6 |
| store/journal | full: the open group is not counted | many cuts, one after the other |
| store/journal | full: emptied in the middle of a group | 4 |
| store/journal | a change larger than the journal | a journal that fills up in the middle of a group |
| store/journal | full disk: no look at how many blocks are free | 3 |
| store/journal | emptied: start sector before the content is home | 5 |
| store/journal | emptied: entries are not brought home | 5 |
| store/journal | emptied: content is not brought home | 7 |
| store/journal | emptied: start sector not written | 14 |
| store/journal | emptied: start sector with the number of the group before | 14 |
| store/journal | newest content of a block one sector off | 8 |
| store/journal | repair: only the first record | 5 |
| store/journal | repair: last group left out | 6 |
| store/journal | repair: in the other order, oldest group last | 6 |
| store/journal | repair: no flush before the start sector | 2 |
| store/journal | repair: number of the discarded group used again | cuts in the repair and in the change after it |
| store/journal | repair: a group without its end counts | 7 |
| store/journal | repair: number of the group not compared | 6 |
| store/journal | repair: journal of another store counts | a new store in the place of an older one |
| store/journal | damage: group of another store counts as a later one | a new store in the place of an older one |
| store/journal | repair: length at the end not compared | 2 |
| store/journal | nonsense: an end alone is a group | an end where the next group would begin |
| store/journal | nonsense: number in the start sector not looked at | whatever is on the disk, there is a result or an error |
| store/journal | nonsense: more runs than there can be | whatever is on the disk, there is a result or an error |
| store/journal | nonsense: a run may begin before the table | whatever is on the disk, there is a result or an error |
| store/journal | nonsense: a run may go over the end of the store | whatever is on the disk, there is a result or an error |
| store/journal | start sector: checksum not compared | one bit in the start sector |
| store/journal | damage: a journal that was cut off counts as damaged | 18 |
| store/journal | damage: not said | a sector that has changed |
| store/journal | damage: numbers after the missing group used again | a sector that has changed |
| store/journal | damage: a number that is too high counts too | whatever is on the disk, there is a result or an error |
| store/journal | checksum: not compared | 7 |
| store/journal | checksum: last sector of a record not in it | 10 |
| store/journal | checksum: content of the entries not compared | 4 |
| store/journal | checksum: content compared for every group, not only the last | 7 |
| store/append | needed room: what always has to stay free is not | 2 |
| store/append | full: not noticed | a full disk |
| store/append | full: after the change nothing can be changed any more | many cuts, one after the other |
| store/append | moving: stops when the room for it is in use | 2 |
| store/append | moving: start sector before the moved records | 3 |
| store/append | moving: start sector not written | 5 |
| store/append | moving: last block of a record forgotten | many cuts, one after the other |
| store/append | moving: entry without blocks in the record forgotten | many cuts, one after the other |
| store/append | nonsense: entries of a record not looked at | whatever is on the disk, there is a result or an error |
| store/append | nonsense: a file with too high a number | whatever is on the disk, there is a result or an error |
| store/append | nonsense: more files than a record has | whatever is on the disk, there is a result or an error |
| store/append | start sector: checksum not compared | one bit in the start sector |
| store/append | nonsense: tail outside of the log | whatever is on the disk, there is a result or an error |
| store/append | nonsense: a record may be longer than any | whatever is on the disk, there is a result or an error |
| store/append | damage: a log that was cut off counts as damaged | 6 |
| store/append | damage: a log without any damage counts as damaged | 14 |
| store/append | damage: not said | a sector that has changed |
| store/ring | damage: not all around to the tail | 3 |
| store/ring | damage: beside an unreadable sector nothing is read | 2 |
| store/append | record: number of the one before not compared | 6 |
| store/append | record: lowest number not compared | cuts in the repair and in the change after it |
| store/append | record: numbers used again after a start | 3 |
| store/append | record: checksum of the header not compared | a sector that has changed |
| store/append | record: content not compared | 4 |
| store/append | record: log of another store counts | 2 |
| tests/disk | wait does nothing | 34 |
| tests/disk | flush covers what is still under way | 2 |
| tests/disk | error of a write never comes | 4 |
| tests/disk | flush covers nothing | 16 |
| tests/disk | an older content stays possible after a flush | 15 |
| tests/disk | a content is forgotten although a later one is not safe | 2 |
| tests/disk | only the newest content is possible | 15 |
| tests/disk | in order: never everything | 3 |
| tests/disk | in order: never nothing | 3 |
| tests/disk | torn: never unreadable | 2 |
| tests/disk | torn: halves of the same content | 2 |
| tests/disk | torn: only with the oldest version | 2 |
| tests/disk | torn: only writes of one sector | 2 |
| tests/disk | the same bytes counted as two contents | 2 |
| tests/disk | write to a sector that is still being written | rules of the interface that a store must not break |
| tests/disk | read of a sector that is still being written | rules of the interface that a store must not break |
| tests/disk | memory changed before the wait | rules of the interface that a store must not break |
| tests/disk | counts too many disks after a second cut | 6 |
| tests/history | files that belong together are not compared | 2 |
| tests/history | older than confirmed is right | the checks can fail |
| tests/history | content is not compared | 3 |
| tests/history | a file that cannot be read is right | 2 |
| tests/cuts | a place counts more disks than it has | 6 |
| tests/cuts | shorter change: what it wrote is not compared | the checks can fail |
| tests/cuts | no cut in the repair | the checks can fail |
| tests/cuts | places just after a flush in place of before it | 2 |
