const std = @import("std");
const sokol = @import("sokol");

const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    gl: bool,
    jolt: bool,
    entity64: bool,
    dep_sokol: *std.Build.Dependency,
    dep_box2d: *std.Build.Dependency,
    tp_c: *std.Build.Step.TranslateC,
    shader_steps: []const *std.Build.Step,
};

const Courier = struct { exe: *std.Build.Step.Compile, engine_mod: *std.Build.Module };

fn createEngineModule(b: *std.Build, o: Options, profile: bool, entity64: bool) *std.Build.Module {
    const build_options = b.addOptions();
    build_options.addOption(bool, "gl", o.gl);
    build_options.addOption(bool, "jolt", o.jolt);
    build_options.addOption(bool, "profile", profile);
    build_options.addOption(bool, "entity64", entity64);

    const engine_mod = b.createModule(.{
        .root_source_file = b.path("src/engine/engine.zig"),
        .target = o.target,
        .optimize = o.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "sokol", .module = o.dep_sokol.module("sokol") },
            .{ .name = "box2d", .module = o.dep_box2d.module("box2d") },
            .{ .name = "build_options", .module = build_options.createModule() },
            .{ .name = "cdeps", .module = o.tp_c.createModule() },
        },
    });
    engine_mod.addIncludePath(b.path("third_party"));
    engine_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    engine_mod.addIncludePath(b.path("src/engine/gamepad"));
    engine_mod.addIncludePath(b.path("src/engine/profiler"));
    if (o.target.result.os.tag == .macos) {
        engine_mod.addCSourceFile(.{ .file = b.path("src/engine/gamepad/gamepad_macos.m"), .flags = &.{"-fobjc-arc"} });
        engine_mod.addCSourceFile(.{ .file = b.path("src/engine/profiler/gpu_timer_macos.m"), .flags = &.{"-fobjc-arc"} });
        engine_mod.linkFramework("GameController", .{});
        engine_mod.linkFramework("Foundation", .{});
        engine_mod.linkFramework("Metal", .{});
    } else {
        engine_mod.addCSourceFile(.{ .file = b.path("src/engine/gamepad/gamepad_none.c"), .flags = &.{} });
        engine_mod.addCSourceFile(.{ .file = b.path("src/engine/profiler/gpu_timer_none.c"), .flags = &.{} });
    }
    if (o.gl and o.target.result.os.tag == .macos) engine_mod.linkFramework("OpenGL", .{});
    return engine_mod;
}

/// One engine module plus the game executable. Built twice: the real one, and a profile=false
/// copy that only has to compile (`zig build check-noprofile`).
fn addCourier(b: *std.Build, o: Options, profile: bool, name: []const u8) Courier {
    const engine_mod = createEngineModule(b, o, profile, o.entity64);

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = o.target,
        .optimize = o.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const exe = b.addExecutable(.{ .name = name, .root_module = exe_mod });
    for (o.shader_steps) |s| exe.step.dependOn(s);
    return .{ .exe = exe, .engine_mod = engine_mod };
}

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const opt_gl = b.option(bool, "gl", "Use the OpenGL backend instead of Metal/D3D11") orelse false;
    const opt_jolt = b.option(bool, "jolt", "Compile the Jolt 3D physics backend (not wired yet)") orelse false;
    const opt_profile = b.option(bool, "profile", "Compile the profiler, F3 overlay and --bench (default true)") orelse true;

    const opt_entity64 = b.option(bool, "entity64", "ECS entity handles are 64-bit (32+32) instead of 32-bit (20+12)") orelse false;

    const dep_sokol = b.dependency("sokol", .{ .target = target, .optimize = optimize, .gl = opt_gl });
    const dep_box2d = b.dependency("box2d", .{ .target = target, .optimize = optimize });

    // Shaders: one annotated GLSL file per effect, cross-compiled by sokol-shdc.
    const shdc_dep = dep_sokol.builder.dependency("shdc", .{});
    const shader_names = [_][]const u8{ "sprite", "composite", "light", "fog", "post", "bloom" };
    const shader_steps = try b.allocator.alloc(*std.Build.Step, shader_names.len);
    for (shader_names, 0..) |name, i| {
        shader_steps[i] = try sokol.shdc.createSourceFile(b, .{
            .shdc_dep = shdc_dep,
            .input = b.fmt("src/engine/shaders/{s}.glsl", .{name}),
            .output = b.fmt("src/engine/shaders/{s}.glsl.zig", .{name}),
            .slang = .{ .glsl410 = true, .glsl300es = true, .metal_macos = true, .hlsl5 = true, .wgsl = true },
            .reflection = true,
        });
    }

    const tp_c = b.addTranslateC(.{
        .root_source_file = b.path("third_party/third_party.h"),
        .target = target,
        .optimize = optimize,
    });
    tp_c.addIncludePath(b.path("third_party"));

    const opts = Options{
        .target = target,
        .optimize = optimize,
        .gl = opt_gl,
        .jolt = opt_jolt,
        .entity64 = opt_entity64,
        .dep_sokol = dep_sokol,
        .dep_box2d = dep_box2d,
        .tp_c = tp_c,
        .shader_steps = shader_steps,
    };
    const courier = addCourier(b, opts, opt_profile, "courier");
    const exe = courier.exe;
    b.installArtifact(exe);

    const compare_mod = b.createModule(.{
        .root_source_file = b.path("tools/bench_compare.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const compare = b.addExecutable(.{ .name = "bench-compare", .root_module = compare_mod });
    b.installArtifact(compare);

    const run = b.addRunArtifact(exe);
    run.setCwd(b.path("."));
    run.addPassthruArgs();
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Run Courier").dependOn(&run.step);

    // Headless benchmark: autopilot plays Chapter I, the profiler writes zig-out/bench/headless.json.
    // Pick the build mode with -Doptimize=ReleaseFast.
    const bench = b.addRunArtifact(exe);
    bench.setCwd(b.path("."));
    bench.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--bench=zig-out/bench/headless.json", "--frames=4000", "--warmup=0" });
    bench.has_side_effects = true;
    bench.expectExitCode(0);
    b.step("bench", "Headless benchmark report in zig-out/bench/headless.json").dependOn(&bench.step);

    // ECS benchmark: zig build -Doptimize=ReleaseFast ecs-bench, report in zig-out/bench/ecs.json.
    const ecs_bench_mod = b.createModule(.{
        .root_source_file = b.path("src/ecs_bench.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "engine", .module = courier.engine_mod }},
    });
    const ecs_bench = b.addExecutable(.{ .name = "ecs-bench", .root_module = ecs_bench_mod });
    for (shader_steps) |s| ecs_bench.step.dependOn(s);
    b.installArtifact(ecs_bench);
    const ecs_bench_run = b.addRunArtifact(ecs_bench);
    ecs_bench_run.setCwd(b.path("."));
    ecs_bench_run.addArgs(&.{"zig-out/bench/ecs.json"});
    ecs_bench_run.has_side_effects = true;
    ecs_bench_run.expectExitCode(0);
    b.step("ecs-bench", "ECS benchmark report in zig-out/bench/ecs.json").dependOn(&ecs_bench_run.step);

    // Compile the ECS tests (without running them) for other operating systems and CPUs.
    const check_cross = b.step("check-cross", "Compile the ECS tests for Windows and Linux targets");
    for ([_][]const u8{ "x86_64-windows-gnu", "x86_64-linux-gnu", "aarch64-linux-gnu" }) |triple| {
        const query = std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable;
        const t = b.resolveTargetQuery(query);
        const bo = b.addOptions();
        bo.addOption(bool, "gl", false);
        bo.addOption(bool, "jolt", false);
        bo.addOption(bool, "profile", true);
        bo.addOption(bool, "entity64", opt_entity64);
        const cross_mod = b.createModule(.{
            .root_source_file = b.path("src/engine/ecs_check.zig"),
            .target = t,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "sokol", .module = b.createModule(.{
                    .root_source_file = b.path("src/engine/ecs_check_sokol.zig"),
                    .target = t,
                    .optimize = optimize,
                }) },
                .{ .name = "build_options", .module = bo.createModule() },
            },
        });
        const cross_test = b.addTest(.{ .root_module = cross_mod });
        check_cross.dependOn(&cross_test.step);
    }

    // The profile=false build must keep compiling.
    const noprof = addCourier(b, opts, false, "courier_noprofile");
    const check_noprofile = b.step("check-noprofile", "Compile the game with -Dprofile=false");
    check_noprofile.dependOn(&noprof.exe.step);

    // Regression tier: the autopilot plays Chapter I headless and exits non-zero on a stuck step.
    const test_step = b.step("test", "Headless autopilot and mechanics probes, plus engine unit tests");
    const unit = b.addTest(.{ .root_module = courier.engine_mod });
    test_step.dependOn(&b.addRunArtifact(unit).step);

    // The ECS tests also run with the other entity width, so both configurations stay green.
    const other_width = createEngineModule(b, opts, opt_profile, !opt_entity64);
    const unit_other = b.addTest(.{ .root_module = other_width, .filters = &.{"ecs:"} });
    test_step.dependOn(&b.addRunArtifact(unit_other).step);
    const test_ecs = b.step("test-ecs", "Only the ECS tests, with both entity widths");
    test_ecs.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = courier.engine_mod, .filters = &.{"ecs:"} })).step);
    test_ecs.dependOn(&b.addRunArtifact(unit_other).step);
    test_step.dependOn(check_noprofile);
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

    // Bench output must be valid, and a report compared with itself must show no regression.
    if (opt_profile) {
        const test_bench = b.addRunArtifact(exe);
        test_bench.setCwd(b.path("."));
        test_bench.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--bench=zig-out/bench/test.json", "--frames=600", "--warmup=60" });
        test_bench.has_side_effects = true;
        test_bench.expectExitCode(0);
        const validate = b.addRunArtifact(compare);
        validate.setCwd(b.path("."));
        validate.addArgs(&.{ "--validate", "zig-out/bench/test.json" });
        validate.has_side_effects = true;
        validate.expectExitCode(0);
        validate.step.dependOn(&test_bench.step);
        const same = b.addRunArtifact(compare);
        same.setCwd(b.path("."));
        same.addArgs(&.{ "zig-out/bench/test.json", "zig-out/bench/test.json" });
        same.has_side_effects = true;
        same.expectExitCode(0);
        same.step.dependOn(&validate.step);
        test_step.dependOn(&same.step);
    }
}
