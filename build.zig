// SPDX-License-Identifier: GPL-2.0-or-later
const std = @import("std");
const builtin = @import("builtin");

const required_zig = "0.17.1";

comptime {
    // Every minor release of Zig changes the language, and minimum_zig_version is only advice.
    if (!std.mem.eql(u8, builtin.zig_version_string, required_zig))
        @compileError("half-written needs exactly Zig " ++ required_zig ++ ", this is " ++
            builtin.zig_version_string ++ "; ./dev provides the right one");
}

pub fn build(b: *std.Build) void {
    const tests = b.addTest(.{
        .name = "test-store",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/tests.zig"),
            .target = b.graph.host,
            .optimize = .debug,
        }),
    });
    b.step("test", "Run the tests on this machine").dependOn(&b.addRunArtifact(tests).step);
}
