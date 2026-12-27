// SPDX-License-Identifier: GPL-2.0-or-later
//! Cuts and counts, one line for each result: see `usage`.
const std = @import("std");
const store = @import("store");
const changes = @import("changes");
const cuts = @import("cuts.zig");
const model = @import("disk.zig");

const usage =
    \\cuts changes [way]     cut at every place of the changes, usual disk
    \\
;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    const out = &file.interface;
    const what = if (args.len > 1) args[1] else "";
    const wanted = if (args.len > 2) args[2] else "";
    if (std.mem.eql(u8, what, "changes")) {
        for (std.enums.values(store.Way)) |way| {
            if (wanted.len > 0 and !std.mem.eql(u8, wanted, @tagName(way))) continue;
            if (way != .in_place and way != .in_place_sum) continue;
            for (changes.lists(512)) |list| {
                for (std.enums.values(model.Kind)) |kind| {
                    const plan: cuts.Plan = .{ .shape = small(way), .steps = list.steps, .kind = kind };
                    try print(out, way, list.name, kind, &try cuts.run(init.gpa, plan));
                }
            }
        }
    } else {
        try out.writeAll(usage);
    }
    try out.flush();
}

pub fn small(way: store.Way) store.Shape {
    return .{ .way = way, .block_sectors = 1, .files = 8, .blocks = 40, .journal = 48, .id = 1 };
}

fn print(out: *std.Io.Writer, way: store.Way, list: []const u8, kind: model.Kind, totals: *const cuts.Totals) !void {
    try out.print("{t} {s} {t}: places {d} disks {d} runs {d}", .{ way, list, kind, totals.places, totals.disks, totals.runs });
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
