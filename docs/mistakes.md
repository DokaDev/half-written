# Mistakes put in

Single mistakes in a copy of the code, one at a time, to see whether the tests notice them.

## Driver

35 mistakes, 28 noticed, 7 not. The same 28 with KVM and with TCG. `make driver-mistakes` repeats it, with KVM; it takes 15 to 20 minutes.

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
