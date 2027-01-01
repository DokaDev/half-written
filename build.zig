// SPDX-License-Identifier: GPL-2.0-or-later
const std = @import("std");
const builtin = @import("builtin");

const required_zig = "0.17.1";

comptime {
    // Every minor release of Zig changes the language, and minimum_zig_version is only advice.
    if (!std.mem.eql(u8, builtin.zig_version_string, required_zig))
        @compileError("crash-safe-writes needs exactly Zig " ++ required_zig ++ ", this is " ++
            builtin.zig_version_string ++ "; ./dev provides the right one");
}

pub fn build(b: *std.Build) void {
    // For the kernel. Neither module needs an operating system.
    const store = b.addModule("store", .{ .root_source_file = b.path("store/store.zig") });
    addStore(b, store, false);
    _ = b.addModule("changes", .{ .root_source_file = b.path("tests/changes.zig"), .imports = &.{.{ .name = "store", .module = store }} });

    // Three programs, because they run at the same time.
    const test_step = b.step("test", "Run the tests on this machine");
    for ([_][2][]const u8{
        .{ "test-store", "tests/tests.zig" },
        .{ "test-cuts", "tests/cuts_test.zig" },
        .{ "test-nonsense", "tests/nonsense.zig" },
    }) |program| {
        const tests = b.addTest(.{ .name = program[0], .root_module = testModule(b, program[1], .debug) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }

    // Checks stay on: a store that is about to write outside its memory has to stop.
    const cuts = b.addExecutable(.{ .name = "cuts", .root_module = testModule(b, "tests/main.zig", .safe) });
    const run = b.addRunArtifact(cuts);
    run.addPassthruArgs();
    b.step("cuts", "Cut the power at every place: zig build cuts -- changes").dependOn(&run.step);
    b.step("install-cuts", "Build only zig-out/bin/cuts").dependOn(&b.addInstallArtifact(cuts, .{}).step);
}

fn testModule(b: *std.Build, root: []const u8, optimize: std.lang.Optimize) *std.Build.Module {
    const store = b.createModule(.{ .root_source_file = b.path("store/store.zig") });
    addStore(b, store, true);
    return b.createModule(.{
        .root_source_file = b.path(root),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "store", .module = store },
            .{ .name = "changes", .module = b.createModule(.{
                .root_source_file = b.path("tests/changes.zig"),
                .imports = &.{.{ .name = "store", .module = store }},
            }) },
        },
    });
}

/// `can_leave_out`: one flush or wait can be left out, for the tests only.
fn addStore(b: *std.Build, module: *std.Build.Module, can_leave_out: bool) void {
    const options = b.addOptions();
    options.addOption(bool, "can_leave_out", can_leave_out);
    module.addOptions("options", options);
}
