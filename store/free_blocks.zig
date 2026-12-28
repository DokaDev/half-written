// SPDX-License-Identifier: GPL-2.0-or-later
//! New content goes to free blocks: the same for a new place, the journal for the entries and copy
//! on write. A block that is not needed any more is given out again only after the confirmation:
//! until then a cut leads back to an entry that names it.
const Entry = @import("layout.zig").Entry;

pub fn makeRoom(s: anytype, pieces: anytype) !void {
    var needed: u32 = 0;
    for (pieces) |*piece| needed += piece.end - piece.first;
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
        for (piece.first..piece.end) |i| s.allocate(piece, @intCast(i));
        try s.giveContent(piece);
        const count = piece.new.count(block_size);
        for (old.blocks[0..old.count(block_size)], 0..) |block, i| {
            const kept = i < count and (i < piece.first or i >= piece.end);
            if (!kept) s.release(block, .leaving);
        }
        s.setEntry(piece);
    }
}
