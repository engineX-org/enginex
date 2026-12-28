const std = @import("std");

/// Adds the steps. Call it last: the pages list every option and top-level step the build has declared.
/// `game_options` is how many of the options come first and are the ones a game's build declares too.
pub fn add(o: struct { b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, engine: *std.Build.Module, cli: *std.Build.Module, game_options: usize }) void {
    const b = o.b;
    const gen = b.step("docs-gen", "Write the generated guide pages (build options, engine tests, components, command line) into docs/src");
    const check = b.step("docs-check", "Fail, naming the page, when a generated guide page in docs/src differs from what docs-gen writes");

    const options = b.addOptions();
    const opts = b.available_options_map;
    var types: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList([]const u8) = .empty;
    var descriptions: std.ArrayList([]const u8) = .empty;
    for (opts.values()) |v| {
        types.append(b.allocator, @tagName(v.type_id)) catch @panic("oom");
        values.append(b.allocator, if (v.enum_options) |e| std.mem.join(b.allocator, ", ", e) catch @panic("oom") else "") catch @panic("oom");
        descriptions.append(b.allocator, v.description) catch @panic("oom");
    }
    options.addOption([]const []const u8, "option_names", opts.keys());
    options.addOption([]const []const u8, "option_types", types.items);
    options.addOption([]const []const u8, "option_values", values.items);
    options.addOption([]const []const u8, "option_descriptions", descriptions.items);
    options.addOption(usize, "game_options", o.game_options);
    var step_descriptions: std.ArrayList([]const u8) = .empty;
    for (b.top_level_steps.values()) |s| step_descriptions.append(b.allocator, s.description) catch @panic("oom");
    options.addOption([]const []const u8, "step_names", b.top_level_steps.keys());
    options.addOption([]const []const u8, "step_descriptions", step_descriptions.items);

    const mod = b.createModule(.{
        .root_source_file = b.path("tools/docs_gen/main.zig"),
        .target = o.target,
        .optimize = o.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "enginex", .module = o.engine },
            .{ .name = "enginex_cli", .module = o.cli },
            .{ .name = "build_info", .module = options.createModule() },
        },
    });
    const exe = b.addExecutable(.{ .name = "docs-gen", .root_module = mod });
    const tests = b.addRunArtifact(b.addTest(.{ .name = "docs-gen-test", .root_module = mod }));
    tests.setCwd(b.path("."));
    tests.has_side_effects = true;
    check.dependOn(&tests.step);
    for ([_]struct { *std.Build.Step, []const u8 }{ .{ gen, "write" }, .{ check, "check" } }) |s| {
        const run = b.addRunArtifact(exe);
        run.setCwd(b.path("."));
        run.addArgs(&.{ s[1], "docs/src" });
        run.has_side_effects = true;
        run.expectExitCode(0);
        s[0].dependOn(&run.step);
    }
}
