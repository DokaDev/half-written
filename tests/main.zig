// SPDX-License-Identifier: GPL-2.0-or-later
//! Cuts and counts, one line for each result: see `usage`.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const counts = @import("counts.zig");
const damages = @import("damages.zig");
const model = @import("disk.zig");
const nonsense = @import("nonsense.zig");
const sequences = @import("sequences.zig");

const usage =
    \\cuts <what> [way]
    \\  changes    cut at every place of the changes, all disks
    \\  repair     and once more, then twice more, in the repair
    \\  again      and once more in the same change, made again after the repair
    \\  shorter    and once more in a shorter change made after the repair
    \\  sequences  all sequences of two and of three changes from a small set
    \\  left-out   one flush or one wait left out, with all of the above
    \\             With more than one cut in a run, the runs are counted and not the disks.
    \\  counts     writes, sectors, flushes and reads of changes and of the start, and space
    \\  damages    each sector changed or unreadable after everything was written
    \\  nonsense   disks that no cut can leave: the store must not panic or run forever
    \\
;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    const out = &file.interface;
    const what = std.meta.stringToEnum(What, if (args.len > 1) args[1] else "") orelse {
        try out.writeAll(usage);
        return out.flush();
    };
    const wanted = if (args.len > 2) args[2] else "";
    for (std.enums.values(store.Way)) |way| {
        if (wanted.len > 0 and !std.mem.eql(u8, wanted, @tagName(way))) continue;
        switch (what) {
            .changes => for (changes.lists(512)) |list| for (std.enums.values(model.Kind)) |kind| {
                try out.print("{t} {s} {t}: ", .{ way, list.name, kind });
                try print(out, &try cuts.run(init.gpa, .{ .shape = cuts.shape(way), .steps = list.steps, .kind = kind }));
            },
            .repair => for (changes.lists(512)) |list| for ([_]model.Kind{ .usual, .no_whole_writes }) |kind| for (1..3) |times| {
                try out.print("{t} {s} {t} cut {d} times in the repair: ", .{ way, list.name, kind, times });
                try print(out, &try cuts.run(init.gpa, .{
                    .shape = cuts.shape(way),
                    .steps = list.steps,
                    .kind = kind,
                    .cuts_in_repair = @intCast(times),
                    .before_flush = true,
                }));
            },
            .again => for (changes.lists(512)) |list| for ([_]model.Kind{ .usual, .no_whole_writes }) |kind| {
                try out.print("{t} {s} {t} same change again: ", .{ way, list.name, kind });
                try print(out, &try cuts.run(init.gpa, .{
                    .shape = cuts.shape(way),
                    .steps = list.steps,
                    .kind = kind,
                    .then = .same_again,
                    .before_flush = true,
                }));
            },
            .shorter => for (changes.lists(512)) |list| for ([_]model.Kind{ .usual, .no_whole_writes }) |kind| {
                try out.print("{t} {s} {t} shorter change after it: ", .{ way, list.name, kind });
                try print(out, &try cuts.run(init.gpa, .{
                    .shape = cuts.shape(way),
                    .steps = list.steps,
                    .kind = kind,
                    .then = .shorter,
                    .before_flush = true,
                }));
            },
            .sequences => for ([_]model.Kind{ .usual, .no_whole_writes }) |kind| for (2..4) |length| {
                const result = try sequences.run(init.gpa, .{
                    .shape = sequences.shape(way),
                    .steps = &.{},
                    .kind = kind,
                    .most_runs = 2_000,
                }, @intCast(length));
                try out.print("{t} {t}, all {d} sequences of {d} changes: ", .{ way, kind, result.sequences, length });
                try print(out, &result.totals);
            },
            .@"left-out" => try leftOut(init.gpa, out, way),
            .counts => try counts.run(init.gpa, out, way),
            .damages => try damages.run(init.gpa, out, cuts.shape(way), changes.lists(512)),
            .nonsense => {
                const result = try nonsense.run(init.gpa, way, 2, 200_000);
                try out.print("{t} nonsense: disks {d} | opened {d} changes made {d} refused {d} files read {d} not read {d} | most calls of the disk {d}\n", .{ way, result.disks, result.opened, result.changed, result.refused, result.read, result.unreadable, result.most_calls });
                try out.flush();
            },
        }
    }
    try out.flush();
}

const What = enum { changes, repair, again, shorter, sequences, @"left-out", damages, counts, nonsense };

fn leftOut(gpa: std.mem.Allocator, out: *std.Io.Writer, way: store.Way) !void {
    for (std.enums.values(store.Flush)) |flush| for ([_]@FieldType(store.LeftOut, "what"){ .flush, .wait }) |what| {
        for ([_][]const u8{ "changes", "cut in the repair", "same change again", "shorter change after it" }, 0..) |name, n| {
            var count: u64 = 0;
            var totals: cuts.Totals = .{};
            for (changes.lists(512)) |list| for (0..cuts.sizes(way)) |by| totals.add(&try cuts.run(gpa, .{
                .shape = cuts.smaller(way, @intCast(by)),
                .steps = list.steps,
                .left_out = .{ .flush = flush, .what = what, .count = &count },
                .cuts_in_repair = if (n == 1) 1 else 0,
                .then = if (n == 2) .same_again else if (n == 3) .shorter else .next_change,
                .before_flush = n > 0,
                .most_runs = 5_000,
            }));
            if (count == 0) continue;
            try out.print("{t} without {t} \"{t}\", {s}: left out {d} times, ", .{ way, what, flush, name, count });
            try print(out, &totals);
        }
    };
}

fn print(out: *std.Io.Writer, totals: *const cuts.Totals) !void {
    try out.print("places {d} disks {d} runs {d}", .{ totals.places, totals.disks, totals.runs });
    if (totals.sampled_places > 0) try out.print(" sampled places {d} of disks {e:.1}", .{ totals.sampled_places, totals.sampled_disks });
    try out.writeAll(" |");
    for (std.enums.values(@import("history.zig").Verdict)) |v| {
        const i = @backingInt(v);
        if (totals.by_verdict[i] > 0) try out.print(" {t} {d}", .{ v, totals.by_verdict[i] });
        if (totals.sampled[i] > 0) try out.print(" {t} {d} (sample)", .{ v, totals.sampled[i] });
    }
    try out.writeAll(" |");
    for (std.enums.values(@import("history.zig").Reason)) |r| {
        const i = @backingInt(r);
        if (r != .none and totals.by_reason[i] + totals.sampled_reasons[i] > 0) try out.print(" {t} {d}", .{ r, totals.by_reason[i] + totals.sampled_reasons[i] });
    }
    if (totals.different_moments > 0) try out.print(" | right but not of one moment {d}", .{totals.different_moments});
    try out.writeAll("\n");
    try out.flush();
}
