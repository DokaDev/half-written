#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Puts single mistakes into a copy of the driver and sees whether the runs of tools/boot.sh notice.

tools/mistakes.py kvm|tcg [part of a name ...]

Runs on the host. The copy is build/mistakes/, it is made anew at the start and removed at the end, also if the
script is stopped. First comes the driver without a mistake, which has to pass all runs.
A line of the result: mistake, then what each run has said, or "NOT NOTICED". Mistakes that no run is expected
to notice have the reason with them. Fails if another one is not noticed.
"""
import collections
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
COPY = ROOT / "build/mistakes"

RUNS = {
    "driver": "driver",
    "unreadable": "unreadable 300",
    "record": "record",
    "store": "store journal 1 40 48 shared",
}

DISK = "kernel/nvme.zig"
QUEUE = "kernel/queue.zig"

UNDER_WAY = "        if (queue != self.number or ended.id >= most_under_way or !self.under_way[ended.id])\n"
PHASE = "        if (last >> 16 & 1 != self.phase) return null;\n"
FLUSH = "        try self.finish(id, .{ .opcode = 0x00, .namespace = 1 });\n"
LIST = "    const list = memory.physical(@intFromPtr(&lists[id]), page_size).?;\n" \
       "    const pages = describe(address, data.len, &lists[id], list);\n"
AT_ONCE = "QEMU does all of it before the write to the register returns"

# (file, name, [(text as it is, text with the mistake), ...], the runs that notice it or why none does). Each
# text has to be there exactly once. One of the runs is enough.
MISTAKES = [
    (DISK, "flush: does not wait for its end", [
        (FLUSH, "        self.uses[id] = .write;\n        self.io.submit(id, .{ .opcode = 0x00, .namespace = 1 });\n")],
     ("record", "store")),
    (DISK, "flush: never sent, says done", [
        ("        const id = try self.place();\n        if (self.log) |log| self.numbers[id] = log.flush();\n" + FLUSH,
         "        if (self.log) |log| log.add(.{ .end = log.flush() });\n")],
     ("record", "store")),
    (DISK, "flush: for namespace 0", [(FLUSH, FLUSH.replace("namespace = 1", "namespace = 0"))],
     ("driver", "record", "store")),
    (DISK, "wait: returns after one end", [
        ("while (!self.io.isEmpty()) try self.next();", "if (!self.io.isEmpty()) try self.next();")],
     ("record", "store")),
    (DISK, "wait: does nothing", [("        while (!self.io.isEmpty()) try self.next();\n", "")],
     ("driver", "record", "store")),
    (DISK, "read: returns before its end", [
        ("        try self.finish(id, transfer(id, .read, sector, into));",
         "        self.uses[id] = .write;\n        self.io.submit(id, transfer(id, .read, sector, into));")],
     ("driver", "store")),
    (QUEUE, "completion: phase bit not looked at", [(PHASE, "")], ("driver", "record", "store")),
    (QUEUE, "completion: neither phase bit nor identifier looked at", [
        (PHASE, ""),
        (UNDER_WAY + "            return error.UnexpectedCompletion;\n", UNDER_WAY + "            return null;\n")],
     ("driver", "record", "store")),
    (QUEUE, "completion: phase never changes", [("            self.phase ^= 1;\n", "")],
     ("driver", "record", "store")),
    (QUEUE, "completion: head never told", [("        self.head_doorbell.write(self.head);\n", "")],
     ("driver", "record", "store")),
    (QUEUE, "completion: head told before the entry is read", [
        ("        const ended: Ended = .{", "        self.head_doorbell.write((self.head + 1) % depth);\n        const ended: Ended = .{"),
        ("        self.head_doorbell.write(self.head);\n", "")],
     "with at most 63 under way the disk comes back to this entry only after commands that are sent later"),
    (QUEUE, "command: tail told before the entry is written", [
        ("        const entry = &self.memory.commands[self.tail];\n",
         "        const entry = &self.memory.commands[self.tail];\n        self.tail_doorbell.write((self.tail + 1) % depth);\n"),
        ("        self.tail_doorbell.write(self.tail);\n", "")],
     ("driver", "record", "store")),
    (DISK, "page list: the second page where the list belongs", [
        ("return .{ address, list_address };", "_ = list_address;\n    return .{ address, second };")],
     ("driver", "record")),
    (DISK, "page list: pages counted from the start of the data, not of its page", [
        ("const second = address + first;", "const second = address + page_size;")],
     ("driver",)),
    (DISK, "page list: one entry short", [("for (list[0..count], 0..)", "for (list[0 .. count - 1], 0..)")],
     ("driver", "record")),
    (DISK, "page list: a list where the second page is enough", [
        ("if (length - first <= page_size) return", "if (length - first < page_size) return")],
     ("driver", "record")),
    (DISK, "page list: one for all commands", [(LIST, "    _ = id;\n" + LIST.replace("lists[id]", "lists[0]"))],
     ("record",)),
    (DISK, "status: ignored", [("        if (code == 0) return;\n", "        if (code != 0x7ff) return;\n")],
     ("driver", "unreadable")),
    (DISK, "status: only the lower 8 bits looked at", [("status & 0x7ff;", "status & 0xff;")], ("unreadable",)),
    (DISK, "status: unreadable sector as another error", [("            0x281 => error.Unreadable,\n", "")],
     ("unreadable",)),
    (DISK, "status: error of a write not kept", [
        ("                self.write_error = failure;\n", "                _ = &failure;\n")],
     ("driver",)),
    (DISK, "status: error of a write not reported", [
        ("        if (self.write_error) |failure| return failure;\n", "")],
     ("driver",)),
    (DISK, "status: error of a write reported again and again", [("        defer self.write_error = null;\n", "")],
     ("driver",)),
    (QUEUE, "queue: as many under way as it has entries", [
        ("pub const most_under_way = depth - 1;", "pub const most_under_way = depth;")],
     "QEMU takes a command from the queue almost at once, so it is hardly ever full. With tcg the driver's tests "
     "notice it in some runs"),
    (DISK, "queue: disk told one entry too many", [
        ("const size_and_number = (queue.depth - 1) << 16 | 1;", "const size_and_number = queue.depth << 16 | 1;")],
     ("driver", "record", "store")),
    (DISK, "queue: disk told one entry too few", [
        ("const size_and_number = (queue.depth - 1) << 16 | 1;", "const size_and_number = (queue.depth - 2) << 16 | 1;")],
     ("driver", "record", "store")),
    (DISK, "sector: one too many", [("@intCast(data.len / sector_size - 1)", "@intCast(data.len / sector_size)")],
     ("driver", "record", "store")),
    (DISK, "sector: upper half of the number left out", [("@truncate(sector >> 32), @intCast(data", "0, @intCast(data")],
     ("driver",)),
    (DISK, "length: too long a command is sent", [
        ("        if (buffer.len > self.facts.largest_transfer) return error.TooLong;\n", "        _ = self;\n")],
     ("driver",)),
    (DISK, "length: limit of the disk not looked at", [
        ("    if (transfer_shift != 0 and transfer_shift < 9)\n"
         "        facts.largest_transfer = @as(u64, page_size) << @intCast(transfer_shift);\n", "    _ = transfer_shift;\n")],
     ("driver",)),
    (DISK, "write through: another bit", [("command.words[2] |= 1 << 30", "command.words[2] |= 1 << 29")],
     "QEMU looks at neither of them"),
    (DISK, "start: does not wait for the end of the reset", [
        ("    try waitReady(status, false, reset_limit_ms);\n", "")], AT_ONCE),
    (DISK, "start: does not wait until the disk is ready", [
        ("    configuration.write(cc_sizes | cc_enable);\n    try waitReady(status, true, reset_limit_ms);\n",
         "    configuration.write(cc_sizes | cc_enable);\n")], AT_ONCE),
    (QUEUE, "order: the compiler may move accesses across a register", [
        ('              [address] "r" (self.address),\n            : .{ .memory = true });',
         '              [address] "r" (self.address),\n            );'),
        ('            : [address] "r" (self.address),\n            : .{ .memory = true });',
         '            : [address] "r" (self.address),\n            );')],
     "this compiler makes the same code from it"),
    (QUEUE, "order: completion read without acquire", [(".acquire)", ".monotonic)")],
     "the CPU keeps loads in order, and no run has shown that the compiler had moved one"),
]

stopping = False


def stop(number, _):
    global stopping
    if not stopping:
        stopping = True
        sys.exit(128 + number)


def call(command):
    """Status and output. If this script is stopped meanwhile, everything that was started is ended first."""
    process = subprocess.Popen(command, cwd=COPY, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, start_new_session=True)
    try:
        output = process.communicate()[0]
    except BaseException:
        end(process)
        raise
    return process.returncode, output.decode("utf-8", "replace").replace("\r", "")


def end(process):
    for number, seconds in (signal.SIGTERM, 20), (signal.SIGKILL, 5):
        limit = time.monotonic() + seconds
        while time.monotonic() < limit:
            try:
                os.killpg(process.pid, number)
            except ProcessLookupError:
                return
            process.poll()
            time.sleep(0.2)


def build():
    status, output = call(["./dev", "tools/build.sh"])
    if status:
        sys.exit(f"does not build:\n{output[-2000:]}")


def notice(accel, run):
    """What the run says against the driver, None if nothing."""
    status, output = call(["tools/boot.sh", accel, "256", RUNS[run]])
    if status == 0:
        return None
    said = re.findall(r"^(?:PANIC .*|record\.py: .*|boot\.sh: the machine ended with status 124.*)$", output, re.M)
    if not said:
        sys.exit(f"{run} failed, but not because of the driver:\n{output[-2000:]}")
    return said[0]


def main(accel, *wanted):
    chosen = [m for m in MISTAKES if not wanted or any(part in m[1] for part in wanted)]
    if not chosen:
        sys.exit("no mistake with this text")
    for number in signal.SIGINT, signal.SIGTERM, signal.SIGHUP:
        signal.signal(number, stop)
    shutil.rmtree(COPY, ignore_errors=True)
    try:
        COPY.mkdir(parents=True)
        leave_out = shutil.ignore_patterns(".git", ".zig-cache", "zig-out", "build", "__pycache__")
        for part in "container", "uefi-elf-loader", "kernel", "store", "tests", "tools":
            shutil.copytree(ROOT / part, COPY / part, symlinks=True, ignore=leave_out)
        for part in "dev", "build.zig", "build.zig.zon":
            shutil.copy2(ROOT / part, COPY / part)
        sources = {file: (COPY / file).read_text() for file in (DISK, QUEUE)}
        wrong_text = [f"{name}: a text is there {sources[file].count(right)} times"
                      for file, name, pairs, _ in MISTAKES for right, _ in pairs if sources[file].count(right) != 1]
        if wrong_text:
            sys.exit("\n".join(wrong_text))

        build()
        for run in RUNS:
            if said := notice(accel, run):
                sys.exit(f"without a mistake: {run}: {said}")
        print("without a mistake: ok", flush=True)

        count = collections.Counter()
        for file, name, pairs, expected in chosen:
            text = sources[file]
            for right, wrong in pairs:
                text = text.replace(right, wrong)
            (COPY / file).write_text(text)
            build()
            reason = expected if isinstance(expected, str) else None
            says = [f"{run}: {said}" for run in (RUNS if reason else expected) if (said := notice(accel, run))]
            (COPY / file).write_text(sources[file])
            if reason:
                count["noticed after all" if says else "not noticed, with a reason"] += 1
                print(f"{name}: {'NOTICED AFTER ALL by ' + '; '.join(says) + ', but' if says else 'not noticed:'} {reason}",
                      flush=True)
            else:
                count["noticed" if says else "NOT NOTICED"] += 1
                print(f"{name}: {'; '.join(says) or 'NOT NOTICED'}", flush=True)
        print(f"{len(chosen)} put in: " + ", ".join(f"{n} {what}" for what, n in count.items()))
        return count["NOT NOTICED"] > 0
    finally:
        shutil.rmtree(COPY, ignore_errors=True)


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in ("kvm", "tcg"):
        sys.exit(__doc__)
    sys.exit(main(*sys.argv[1:]))
