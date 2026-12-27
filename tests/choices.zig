// SPDX-License-Identifier: GPL-2.0-or-later
//! Whatever is open while a disk is cut and read again is asked for here, one question after the
//! other. Going through all answers is going through all that can happen: a run is repeated with
//! the same answers up to the last question that has another answer left.
const std = @import("std");

/// More questions than this in one run are an error of the test, not of the store.
const most_questions = 4096;

pub const Mode = union(enum) {
    /// Every answer to every question.
    all,
    /// Every way to answer at most `most` questions differently from "nothing of it was written"
    /// (`oldest`) or "all of it was written" (`newest`).
    few: struct { from: enum { oldest, newest }, most: u32 },
    /// Answers from a fixed seed.
    random: struct { seed: u64, runs: u32 },
};

pub const Choices = struct {
    mode: Mode,
    /// Answers of this run, and for each question the highest one that is allowed.
    answers: [most_questions]u16 = undefined,
    highest: [most_questions]u16 = undefined,
    asked: u32 = 0,
    /// Answers that are repeated from the last run.
    known: u32 = 0,
    different: u32 = 0,
    prng: std.Random.DefaultPrng = undefined,
    /// In 256: how often a random run takes the newest content of a sector.
    newest_in_256: u32 = 0,
    run: u32 = 0,

    pub fn init(mode: Mode) Choices {
        var choices: Choices = .{ .mode = mode };
        choices.begin();
        return choices;
    }

    fn begin(c: *Choices) void {
        c.asked = 0;
        c.different = 0;
        if (c.mode != .random) return;
        c.prng = .init(c.mode.random.seed *% 0x9e3779b97f4a7c15 +% c.run);
        // Nearly nothing, half and nearly all are the interesting ones, but not the only ones.
        c.newest_in_256 = ([_]u32{ 16, 64, 128, 192, 240 })[c.run % 5];
    }

    /// Which of the `count` contents a sector has, from 0 for the oldest.
    pub fn content(c: *Choices, count: u32) u32 {
        switch (c.mode) {
            .all => return c.answer(count - 1),
            .few => |few| {
                const answered = c.answer(if (c.different == few.most) 0 else count - 1);
                c.different += @intFromBool(answered != 0);
                return if (few.from == .oldest) answered else count - 1 - answered;
            },
            .random => {
                const random = c.prng.random();
                if (random.uintLessThan(u32, 256) < c.newest_in_256) return count - 1;
                return random.uintLessThan(u32, count - 1);
            },
        }
    }

    /// Whether the power fails at this place too.
    pub fn cutHere(c: *Choices) bool {
        return switch (c.mode) {
            .all, .few => c.answer(1) == 1,
            .random => c.prng.random().uintLessThan(u32, 3) == 0,
        };
    }

    fn answer(c: *Choices, highest: u32) u32 {
        const n = c.asked;
        if (n == most_questions) @panic("too many questions in one run");
        c.asked += 1;
        if (n >= c.known) {
            c.answers[n] = 0;
            c.highest[n] = @intCast(highest);
        } else if (c.highest[n] != highest) {
            @panic("the same answers led to another question");
        }
        return c.answers[n];
    }

    /// Prepares the next run. False if there is none.
    pub fn next(c: *Choices) bool {
        c.run += 1;
        if (c.mode == .random) {
            c.begin();
            return c.run < c.mode.random.runs;
        }
        var n = c.asked;
        while (n > 0) {
            n -= 1;
            if (c.answers[n] == c.highest[n]) continue;
            c.answers[n] += 1;
            c.known = n + 1;
            c.begin();
            return true;
        }
        return false;
    }
};

const testing = std.testing;

fn collect(mode: Mode, into: []u8) ![]u8 {
    var choices: Choices = .init(mode);
    var length: usize = 0;
    while (true) {
        for (0..3) |_| {
            into[length] = '0' + @as(u8, @intCast(choices.content(2)));
            length += 1;
        }
        into[length] = ' ';
        length += 1;
        if (!choices.next()) return into[0 .. length - 1];
    }
}

test "all answers, each once" {
    var text: [64]u8 = undefined;
    try testing.expectEqualStrings("000 001 010 011 100 101 110 111", try collect(.all, &text));
}

test "at most a few answers differ" {
    var text: [64]u8 = undefined;
    try testing.expectEqualStrings("000 001 010 100", try collect(.{ .few = .{ .from = .oldest, .most = 1 } }, &text));
    try testing.expectEqualStrings("111 110 101 011", try collect(.{ .few = .{ .from = .newest, .most = 1 } }, &text));
    try testing.expectEqualStrings("000 001 010 011 100 101 110", try collect(.{ .few = .{ .from = .oldest, .most = 2 } }, &text));
}

test "the same seed gives the same answers" {
    var one: [64]u8 = undefined;
    var two: [64]u8 = undefined;
    const mode: Mode = .{ .random = .{ .seed = 7, .runs = 16 } };
    try testing.expectEqualStrings(try collect(mode, &one), try collect(mode, &two));
}

test "a question may depend on the answer before it" {
    var choices: Choices = .init(.all);
    var runs: u32 = 0;
    while (true) {
        if (choices.cutHere()) _ = choices.content(5);
        runs += 1;
        if (!choices.next()) break;
    }
    try testing.expectEqual(6, runs);
}
