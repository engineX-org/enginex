const std = @import("std");
const zlinter = @import("zlinter");

const example_rules = [_][]const u8{
    "example_app_run",
    "example_flag_parser",
    "example_embed_file",
    "example_scene_source",
    "example_fx",
    "example_plain_tween",
    "example_real_time_clock",
    "example_parallax_layer",
    "example_pixel_pivot",
    "example_scene_order",
    "example_threads_zero",
    "example_getenv",
    "example_deferred_font",
    "example_audio_slot",
    "example_manual_draw",
};

const linted_dirs = [_][]const u8{ "src", "examples", "checks", "tools", "enginex-build", "lint" };

pub fn build(b: *std.Build) void {
    const zlinter_module = b.dependencyFromBuildZig(zlinter, .{
        .tracy = false,
        .@"tracy-callstack" = false,
        .@"tracy-allocation" = false,
        .@"tracy-callstack-depth" = @as(u32, 10),
    }).module("zlinter");
    const lint = b.step("lint", "Lint the Zig source of the engine");
    lint.dependOn(lintStep(b));

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("rules/tests.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = &.{
            .{ .name = "zlinter", .module = zlinter_module },
        },
    }) });
    b.step("test", "Run the table tests of the lint rules").dependOn(&b.addRunArtifact(tests).step);
}

fn addKitRule(b: *std.Build, builder: anytype, comptime id: []const u8, config: anytype) void {
    const files = b.addWriteFiles();
    _ = files.addCopyFile(b.path("rules/rule_kit.zig"), "rule_kit.zig");
    const rule = files.addCopyFile(b.path("rules/" ++ id ++ ".zig"), "rule.zig");
    builder.addCustomRule(id, rule, config);
}

fn lintStep(b: *std.Build) *std.Build.Step {
    var builder = zlinter.builder(b, .{});

    inline for (example_rules) |id| addKitRule(b, &builder, id, .{ .severity = .off });
    addKitRule(b, &builder, "no_debug_print", .{});
    addKitRule(b, &builder, "init_returns_value", .{});
    addKitRule(b, &builder, "create_returns_pointer", .{ .severity = .off });

    builder.addRule(.{ .builtin = .no_todo }, .{});
    builder.addRule(.{ .builtin = .no_orelse_unreachable }, .{});
    builder.addRule(.{ .builtin = .no_literal_only_bool_expression }, .{});

    var dirs: [linted_dirs.len]std.Build.LazyPath = undefined;
    for (linted_dirs, 0..) |dir, i| dirs[i] = b.path(b.fmt("../{s}", .{dir}));
    builder.addPaths(.{
        .include_dirs = &dirs,
        .include_files = &.{b.path("../build.zig")},
        .exclude_files = &.{b.path("../tools/enginex/templates/common/build.zig.zon")},
    });
    const step = builder.build();
    step.cast(std.Build.Step.Run).?.has_side_effects = true;
    return step;
}
