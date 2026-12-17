const std = @import("std");
const sokol = @import("sokol");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const opt_gl = b.option(bool, "gl", "Use the OpenGL backend instead of Metal/D3D11 (enables screenshots)") orelse false;
    const opt_jolt = b.option(bool, "jolt", "Compile the Jolt 3D physics backend (not wired yet)") orelse false;

    const dep_sokol = b.dependency("sokol", .{ .target = target, .optimize = optimize, .gl = opt_gl });
    const dep_box2d = b.dependency("box2d", .{ .target = target, .optimize = optimize });

    // Shaders: one annotated GLSL file per effect, cross-compiled by sokol-shdc.
    const shdc_dep = dep_sokol.builder.dependency("shdc", .{});
    const shader_names = [_][]const u8{ "sprite", "composite", "light", "fog", "post", "bloom" };
    var shader_steps: [shader_names.len]*std.Build.Step = undefined;
    for (shader_names, 0..) |name, i| {
        shader_steps[i] = try sokol.shdc.createSourceFile(b, .{
            .shdc_dep = shdc_dep,
            .input = b.fmt("src/engine/shaders/{s}.glsl", .{name}),
            .output = b.fmt("src/engine/shaders/{s}.glsl.zig", .{name}),
            .slang = .{ .glsl410 = true, .glsl300es = true, .metal_macos = true, .hlsl5 = true, .wgsl = true },
            .reflection = true,
        });
    }

    const build_options = b.addOptions();
    build_options.addOption(bool, "gl", opt_gl);
    build_options.addOption(bool, "jolt", opt_jolt);

    const tp_c = b.addTranslateC(.{
        .root_source_file = b.path("third_party/third_party.h"),
        .target = target,
        .optimize = optimize,
    });
    tp_c.addIncludePath(b.path("third_party"));

    const engine_mod = b.createModule(.{
        .root_source_file = b.path("src/engine/engine.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "sokol", .module = dep_sokol.module("sokol") },
            .{ .name = "box2d", .module = dep_box2d.module("box2d") },
            .{ .name = "build_options", .module = build_options.createModule() },
            .{ .name = "cdeps", .module = tp_c.createModule() },
        },
    });
    engine_mod.addIncludePath(b.path("third_party"));
    engine_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    engine_mod.addIncludePath(b.path("src/engine/gamepad"));
    if (target.result.os.tag == .macos) {
        engine_mod.addCSourceFile(.{ .file = b.path("src/engine/gamepad/gamepad_macos.m"), .flags = &.{"-fobjc-arc"} });
        engine_mod.linkFramework("GameController", .{});
        engine_mod.linkFramework("Foundation", .{});
    } else {
        engine_mod.addCSourceFile(.{ .file = b.path("src/engine/gamepad/gamepad_none.c"), .flags = &.{} });
    }
    if (opt_gl and target.result.os.tag == .macos) engine_mod.linkFramework("OpenGL", .{});

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const exe = b.addExecutable(.{ .name = "courier", .root_module = exe_mod });
    for (shader_steps) |s| exe.step.dependOn(s);
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.setCwd(b.path("."));
    run.addPassthruArgs();
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Run Courier").dependOn(&run.step);

    // Regression tier: the autopilot plays Chapter I headless and exits non-zero on a stuck step.
    const test_step = b.step("test", "Headless autopilot and mechanics probes, plus engine unit tests");
    const unit = b.addTest(.{ .root_module = engine_mod });
    test_step.dependOn(&b.addRunArtifact(unit).step);
    for ([_][]const []const u8{
        &.{ "--headless", "--autopilot=full" },
        &.{ "--headless", "--autopilot=full", "--sloppy" },
        &.{ "--headless", "--probe=mech_probe" },
        &.{ "--headless", "--probe=jump_probe" },
    }) |args| {
        const r = b.addRunArtifact(exe);
        r.setCwd(b.path("."));
        r.addArgs(args);
        r.expectExitCode(0);
        test_step.dependOn(&r.step);
    }
}
