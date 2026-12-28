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

const linted_dirs = [_][]const u8{ "src", "examples", "checks", "tools", "enginex-build", "lint", "docs/tutorials" };
const disable_paths = linted_dirs ++ [_][]const u8{"build.zig"};

pub fn build(b: *std.Build) void {
    const zlinter_module = b.dependencyFromBuildZig(zlinter, .{
        .tracy = false,
        .@"tracy-callstack" = false,
        .@"tracy-allocation" = false,
        .@"tracy-callstack-depth" = @as(u32, 10),
    }).module("zlinter");
    const lint = b.step("lint", "Lint the Zig source of the engine");
    lint.dependOn(lintStep(b, null));

    const disables = b.addExecutable(.{
        .name = "unused_disables",
        .root_module = b.createModule(.{ .root_source_file = b.path("unused_disables.zig"), .target = b.graph.host, .optimize = .Debug }),
    });
    const mirror = b.addRunArtifact(disables);
    mirror.addArg("mirror");
    mirror.addDirectoryArg(b.path(".."));
    const mirror_dir = mirror.addOutputDirectoryArg("mirror");
    mirror.addArgs(&disable_paths);
    mirror.has_side_effects = true;
    const without_disables = lintStep(b, mirror_dir);
    const without_disables_run = without_disables.cast(std.Build.Step.Run).?;
    var at: usize = 0;
    while (at < without_disables_run.argv.items.len) {
        if (without_disables_run.argv.items[at] == .passthru) _ = without_disables_run.argv.orderedRemove(at) else at += 1;
    }
    without_disables_run.addArgs(&.{ "--format", "json", "--exit-zero" });
    const report = without_disables_run.captureStdOut(.{});
    const check = b.addRunArtifact(disables);
    check.addArg("check");
    check.addDirectoryArg(b.path(".."));
    check.addFileArg(report);
    check.addArgs(&disable_paths);
    check.has_side_effects = true;
    lint.dependOn(&check.step);

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("rules/tests.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = &.{
            .{ .name = "zlinter", .module = zlinter_module },
        },
    }) });
    const test_step = b.step("test", "Run the table tests of the lint rules");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    const disables_tests = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("unused_disables.zig"), .target = b.graph.host, .optimize = .Debug }) });
    test_step.dependOn(&b.addRunArtifact(disables_tests).step);
}

fn addKitRule(b: *std.Build, builder: anytype, comptime id: []const u8, config: anytype) void {
    const files = b.addWriteFiles();
    _ = files.addCopyFile(b.path("rules/rule_kit.zig"), "rule_kit.zig");
    const rule = files.addCopyFile(b.path("rules/" ++ id ++ ".zig"), "rule.zig");
    builder.addCustomRule(id, rule, config);
}

fn lintStep(b: *std.Build, mirror: ?std.Build.LazyPath) *std.Build.Step {
    var builder = zlinter.builder(b, .{});

    inline for (example_rules) |id| addKitRule(b, &builder, id, .{ .severity = .off });
    addKitRule(b, &builder, "no_debug_print", .{});
    addKitRule(b, &builder, "init_returns_value", .{});
    addKitRule(b, &builder, "create_returns_pointer", .{});
    addKitRule(b, &builder, "no_if_in_if_condition", .{});
    addKitRule(b, &builder, "options_as_one_struct", .{});
    addKitRule(b, &builder, "no_tuple_types", .{});

    builder.addRule(.{ .builtin = .no_todo }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_orelse_unreachable }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_literal_only_bool_expression }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .switch_case_ordering }, .{ .else_is_last = .@"error" });
    builder.addRule(.{ .builtin = .no_comment_out_code }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_literal_args }, .{ .detect_bool_literal = .@"error" });
    builder.addRule(.{ .builtin = .file_naming }, .{});

    builder.addRule(.{ .builtin = .no_swallow_error }, .{ .detect_catch_unreachable = .@"error", .detect_empty_catch = .@"error", .detect_empty_else = .@"error", .detect_else_unreachable = .@"error" });
    builder.addRule(.{ .builtin = .no_unsafe_undefined }, .{ .return_value = .@"error", .break_value = .@"error", .const_value = .@"error", .optional_value = .@"error", .pointer_value = .@"error", .enum_or_union_value = .@"error", .primitive_scalar_value = .@"error" });
    builder.addRule(.{ .builtin = .require_exhaustive_enum_switch }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .require_braces }, .{ .if_statement = .{ .@"error" = .multi_line_only }, .for_statement = .{ .@"error" = .multi_line_only }, .catch_statement = .{ .@"error" = .multi_line_only } });
    builder.addRule(.{ .builtin = .no_hidden_allocations }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_redundant_comptime }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_empty_block }, .{});
    builder.addRule(.{ .builtin = .no_deprecated }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_global_vars }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .max_positional_args }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .import_ordering }, .{ .severity = .@"error", .group_by_visibility = true });
    builder.addRule(.{ .builtin = .function_naming }, .{});
    builder.addRule(.{ .builtin = .declaration_naming }, .{
        .decl_name_min_len = .off,
        .decl_name_max_len = .{ .@"error" = .{ .len = 30 } },
        .decl_that_is_namespace = .off,
    });
    builder.addRule(.{ .builtin = .field_naming }, .{
        .enum_field_min_len = .off,
        .struct_field_min_len = .off,
        .union_field_min_len = .off,
        .error_field_min_len = .off,
    });
    builder.addRule(.{ .builtin = .build_zig_zon }, .{});

    if (mirror) |dir| {
        builder.addPaths(.{ .include_dirs = &.{dir} });
        const shadow = builder.build();
        shadow.cast(std.Build.Step.Run).?.has_side_effects = true;
        return shadow;
    }
    var dirs: [linted_dirs.len]std.Build.LazyPath = undefined;
    for (linted_dirs, 0..) |dir, i| dirs[i] = b.path(b.fmt("../{s}", .{dir}));
    builder.addPaths(.{
        .include_dirs = &dirs,
        .include_files = &.{ b.path("../build.zig"), b.path("../build.zig.zon") },
        .exclude_files = &.{
            b.path("../tools/enginex/templates/common/build.zig.zon"),
            b.path("../docs/tutorials/post-effect/build.zig.zon"),
            b.path("build.zig.zon"),
        },
    });
    const step = builder.build();
    step.cast(std.Build.Step.Run).?.has_side_effects = true;
    return step;
}
