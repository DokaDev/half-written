// SPDX-License-Identifier: GPL-2.0-or-later
//! In place, with and without a checksum.
//!
//! The table of files, then the blocks. A file keeps its blocks: new content goes over the old one,
//! then the entry over the old entry, nothing in between. A block that is not needed any more is
//! free at once. With a checksum the entry has one for each block, and nobody can repair what does
//! not fit, but it is noticed when it is read.
const Entry = @import("layout.zig").Entry;

pub fn open(s: anytype) !void {
    try s.readTable();
    s.countBlocks();
}

pub fn makeRoom(s: anytype, pieces: anytype) !void {
    var needed: u32 = 0;
    for (pieces) |*piece| needed += piece.end -| s.parts.table[piece.file].count(s.shape.blockSize());
    if (needed > s.free) return error.Full;
}

pub fn change(s: anytype, pieces: anytype) !void {
    const block_size = s.shape.blockSize();
    for (pieces) |*piece| {
        const old: Entry = s.parts.table[piece.file];
        const old_count = old.count(block_size);
        for (piece.first..piece.end) |i| {
            if (i < old_count) piece.new.blocks[i].place = old.blocks[i].place else s.allocate(piece, @intCast(i));
        }
        try s.giveContent(piece);
        const new_count = piece.new.count(block_size);
        if (new_count < old_count) for (old.blocks[new_count..old_count]) |block| s.release(block, .free);
        s.setEntry(piece);
    }
    try s.giveTable();
}

pub fn confirm(s: anytype) !void {
    try s.flush(.last);
}
