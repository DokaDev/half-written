// SPDX-License-Identifier: GPL-2.0-or-later
//! New content goes to free blocks: the same for a new place, the journal for the entries and copy
//! on write. A block that is not needed any more is given out again only after the confirmation:
//! until then a cut leads back to an entry that names it. That holds too for the way that writes
//! over the old blocks of a file as far as it has any.
const Entry = @import("layout.zig").Entry;

/// How many blocks the file keeps, though they get new content.
fn keptBlocks(s: anytype, piece: anytype) u32 {
    if (s.shape.way != .journal_entries_over) return 0;
    return s.parts.table[piece.file].count(s.shape.blockSize());
}

pub fn makeRoom(s: anytype, pieces: anytype) !void {
    var needed: u32 = 0;
    for (pieces) |*piece| needed += piece.end -| @max(piece.first, keptBlocks(s, piece));
    if (needed > s.free + s.leaving + s.left) return error.Full;
    while (needed > s.free) {
        // For the blocks that the older root leads to there has to be another one, even if there is
        // nothing new in it.
        s.open_group = true;
        try s.confirm();
    }
}

pub fn change(s: anytype, pieces: anytype) !void {
    const block_size = s.shape.blockSize();
    for (pieces) |*piece| {
        const old: Entry = s.parts.table[piece.file];
        const over = keptBlocks(s, piece);
        for (piece.first..piece.end) |i| {
            if (i < over) piece.new.blocks[i].place = old.blocks[i].place else s.allocate(piece, @intCast(i));
        }
        try s.giveContent(piece);
        const count = piece.new.count(block_size);
        for (old.blocks[0..old.count(block_size)], 0..) |block, i| {
            const kept = i < count and (i < over or i < piece.first or i >= piece.end);
            if (!kept) s.release(block, .leaving);
        }
        s.setEntry(piece);
    }
}
