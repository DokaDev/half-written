// SPDX-License-Identifier: GPL-2.0-or-later
const std = @import("std");
const builtin = @import("builtin");

const required_zig = "0.17.1";

comptime {
    // Every minor release changes the language, and minimum_zig_version is only advice.
    if (!std.mem.eql(u8, builtin.zig_version_string, required_zig))
        @compileError("this needs exactly Zig " ++ required_zig ++ "; ./dev provides it");
}

pub fn build(b: *std.Build) void {
    const repository = b.dependency("crash_safe_writes", .{});
    const x86 = std.Target.x86;
    const module = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = b.resolveTargetQuery(.{
            .cpu_arch = .x86_64,
            .os_tag = .freestanding,
            .abi = .none,
            .cpu_model = .{ .explicit = &x86.cpu.x86_64 },
            // The handoff promises nothing about the SSE and x87 state.
            .cpu_features_sub = x86.featureSet(&.{ .x87, .mmx, .sse, .sse2 }),
            .cpu_features_add = x86.featureSet(&.{.soft_float}),
        }),
        // Keeps the checks: a wrong index or an overflow ends in a message with a reason.
        .optimize = .safe,
        .single_threaded = true,
        .code_model = .kernel,
        .pic = false,
        .red_zone = false,
        .stack_check = false,
        .stack_protector = false,
        .unwind_tables = .none,
        .imports = &.{
            .{ .name = "boot_info", .module = b.createModule(.{
                .root_source_file = b.dependency("uefi_elf_loader", .{}).path("common/boot_info.zig"),
            }) },
            .{ .name = "store", .module = repository.module("store") },
            .{ .name = "changes", .module = repository.module("changes") },
        },
    });
    module.addAssemblyFile(b.path("entry.S"));

    const kernel = b.addExecutable(.{
        .name = "kernel.elf",
        .root_module = module,
        .use_llvm = true,
        .use_lld = true,
    });
    kernel.pie = false;
    kernel.entry = .{ .symbol_name = "_start" };
    kernel.link_z_max_page_size = 4096;
    kernel.setLinkerScript(b.path("linker.ld"));
    b.installArtifact(kernel);

    // The same store and the same code around it on this machine, with a disk in memory.
    b.installArtifact(b.addExecutable(.{ .name = "model", .root_module = b.createModule(.{
        .root_source_file = b.path("model.zig"),
        .target = b.graph.host,
        .optimize = .safe,
        .imports = &.{
            .{ .name = "store", .module = repository.module("store") },
            .{ .name = "changes", .module = repository.module("changes") },
            .{ .name = "disk", .module = b.createModule(.{ .root_source_file = repository.path("tests/disk.zig") }) },
            .{ .name = "history", .module = b.createModule(.{
                .root_source_file = repository.path("tests/history.zig"),
                .imports = &.{.{ .name = "changes", .module = repository.module("changes") }},
            }) },
        },
    }) }));
}
