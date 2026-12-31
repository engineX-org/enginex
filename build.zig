const build_zon = @import("build.zig.zon");
const game_build = @import("enginex-build/game.zig");
const log = @import("src/log.zig");
const std = @import("std");

pub const Profile = game_build.Profile;
pub const GameOptions = game_build.GameOptions;
pub const Backend = game_build.Backend;
pub const Game = game_build.Game;
pub const Enginex = game_build.Enginex;

pub fn create(b: *std.Build) *Enginex {
    const engine = b.dependencyFromBuildZig(@This(), .{});
    return game_build.Enginex.create(.{ .b = b, .engine_build = engine.builder });
}

const build_docs = @import("enginex-build/docs.zig");
const build_examples = @import("enginex-build/examples.zig");
const build_test = @import("enginex-build/test.zig");
const examples = build_examples.examples;
const addExample = build_examples.addExample;
const addCheck = build_examples.addCheck;

/// Builds the checks of an example (`check_main.zig`) and adds the step that runs them with the arguments after `--`.
fn addChecks(eng: *Enginex, ex: build_examples.Example, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) Game {
    const g = addCheck(.{ .eng = eng, .ex = ex, .target = target, .optimize = optimize });
    eng.b.step(eng.b.fmt("{s}-check", .{ex.name}), eng.b.fmt("Run the checks, benches and probes of {s}: zig build {s}-check -- <flags>", .{ ex.name, ex.name })).dependOn(g.run_step);
    return g;
}

fn addLintBuild(b: *std.Build, step_name: []const u8) *std.Build.Step {
    const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", step_name });
    run.setCwd(b.path("lint"));
    run.addArg("--");
    run.addPassthruArgs();
    run.has_side_effects = true;
    return &run.step;
}

pub fn build(b: *std.Build) !void {
    if (b.pkg_hash.len != 0) return;

    b.step("lint", "Lint the Zig source with zlinter: zig build lint -- [zlinter flags]").dependOn(addLintBuild(b, "lint"));
    b.step("test-lint-rules", "Run the table tests of the custom lint rules").dependOn(addLintBuild(b, "test"));

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const eng = game_build.Enginex.create(.{ .b = b, .engine_build = b });
    const game_options = b.available_options_map.count();
    const opt_editor = eng.editor orelse (optimize == .debug);
    const host_backend = eng.backend orelse game_build.Backend.platformDefault(target.result.os.tag);
    const offscreen_backend = host_backend == .metal or (host_backend == .vulkan and target.result.os.tag == .linux);
    const opt_offscreen = b.option(bool, "offscreen", "Run the lockstep rendered checks with no window or display. Default: true with Metal and Vulkan on Linux, false with OpenGL and Direct3D 11") orelse offscreen_backend;

    const opt_verbosity = b.option(log.Level, "verbosity", "What the runs print: error (failures and anything broken), warn, info or debug (plus every value a check measures). Default: error") orelse .@"error";

    // The engine with everything in it: its unit tests run here.
    const engine_opts: game_build.EngineOptions = .{ .target = target, .optimize = optimize, .profile = .@"3d", .smaa = true };
    const engine_mod = eng.addEngine(engine_opts);

    const courier = addExample(.{ .eng = eng, .ex = examples.courier, .target = target, .optimize = optimize });
    const courier_check = addChecks(eng, examples.courier, target, optimize);
    const install_examples = b.step("install-examples", "Build and install every example and tool into zig-out/bin (slow: Jolt, Recast, FSR2)");
    install_examples.dependOn(&b.addInstallArtifact(courier.exe, .{}).step);

    const compare_mod = b.createModule(.{
        .root_source_file = b.path("tools/bench_compare.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const compare = b.addExecutable(.{ .name = "bench-compare", .root_module = compare_mod });
    install_examples.dependOn(&b.addInstallArtifact(compare, .{}).step);

    b.step("courier", "Run the Courier example").dependOn(courier.run_step);
    b.step("run", "Same as `courier`").dependOn(courier.run_step);

    // Headless benchmark: autopilot plays Chapter I, the profiler writes zig-out/bench/headless.json.
    // Pick the build mode with -Doptimize=ReleaseFast.
    const bench = b.addRunArtifact(courier_check.exe);
    bench.setCwd(b.path("."));
    bench.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--bench=zig-out/bench/headless.json", "--frames=4000", "--warmup=0" });
    bench.has_side_effects = true;
    bench.expectExitCode(0);
    b.step("bench", "Headless benchmark report in zig-out/bench/headless.json").dependOn(&bench.step);

    // ECS benchmark (tools/ecs_bench.zig): zig build -Doptimize=ReleaseFast ecs-bench, report in zig-out/bench/ecs.json.
    const ecs_bench = eng.addGame(.{
        .name = "ecs-bench",
        .root_source_file = b.path("tools/ecs_bench.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .smaa = false,
        .standard_steps = false,
    });
    install_examples.dependOn(&b.addInstallArtifact(ecs_bench.exe, .{}).step);
    const ecs_bench_run = b.addRunArtifact(ecs_bench.exe);
    ecs_bench_run.setCwd(b.path("."));
    ecs_bench_run.addArgs(&.{"zig-out/bench/ecs.json"});
    ecs_bench_run.has_side_effects = true;
    ecs_bench_run.expectExitCode(0);
    b.step("ecs-bench", "ECS benchmark report in zig-out/bench/ecs.json").dependOn(&ecs_bench_run.step);

    const audio_bench = eng.addGame(.{
        .name = "audio-bench",
        .root_source_file = b.path("tools/audio_bench.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .smaa = false,
        .standard_steps = false,
    });
    const audio_bench_run = b.addRunArtifact(audio_bench.exe);
    audio_bench_run.setCwd(b.path("."));
    audio_bench_run.has_side_effects = true;
    b.step("audio-bench", "Time the audio mixer on Courier's sounds and music with no audio device").dependOn(&audio_bench_run.step);

    const debug_bench = eng.addGame(.{
        .name = "debug-bench",
        .root_source_file = b.path("tools/debug_bench.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .smaa = false,
        .debug_draw = true,
        .standard_steps = false,
    });
    const debug_bench_run = b.addRunArtifact(debug_bench.exe);
    debug_bench_run.setCwd(b.path("."));
    debug_bench_run.has_side_effects = true;
    b.step("debug-bench", "Time a debug drawing handle, a segment and a frame's merge").dependOn(&debug_bench_run.step);

    const profiler_bench = eng.addGame(.{
        .name = "profiler-bench",
        .root_source_file = b.path("tools/profiler_bench.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .smaa = false,
        .standard_steps = false,
    });
    const profiler_bench_run = b.addRunArtifact(profiler_bench.exe);
    profiler_bench_run.setCwd(b.path("."));
    profiler_bench_run.has_side_effects = true;
    b.step("profiler-bench", "Time a profiler zone, a counter write and a frame of bookkeeping").dependOn(&profiler_bench_run.step);

    // Gamepad probe (tools/gamepad_probe.zig): the action map's view of every connected pad, no window.
    //   zig build gamepad-probe
    const gp_probe = eng.addGame(.{
        .name = "gamepad-probe",
        .root_source_file = b.path("tools/gamepad_probe.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .smaa = false,
        .standard_steps = false,
    });
    const gp_probe_run = b.addRunArtifact(gp_probe.exe);
    gp_probe_run.setCwd(b.path("."));
    gp_probe_run.addPassthruArgs();
    gp_probe_run.has_side_effects = true;
    b.step("gamepad-probe", "Print every gamepad button, stick and trigger change as the action map sees it (no window; Ctrl-C stops)").dependOn(&gp_probe_run.step);

    // Manual check of two render graph outputs (examples/split_demo, a window with a split view).
    const split_demo = addExample(.{ .eng = eng, .ex = examples.split_demo, .target = target, .optimize = optimize });
    install_examples.dependOn(&b.addInstallArtifact(split_demo.exe, .{}).step);
    b.step("split-demo", "Open a window with two render graph outputs").dependOn(split_demo.run_step);

    // Linking for Linux: courier, ecs-bench and the engine unit tests as ELF files. Needs
    // -Dtarget=<arch>-linux-gnu and -Dlinux-sysroot; `nix run .#check-linux` does both.
    const linux_link = b.step("linux-link", "Link courier, ecs-bench and the unit tests (use with -Dtarget=*-linux-gnu and -Dlinux-sysroot)");
    linux_link.dependOn(b.getInstallStep());
    linux_link.dependOn(install_examples);
    const unit_install = b.addInstallArtifact(b.addTest(.{ .root_module = engine_mod, .name = "enginex-test" }), .{});
    linux_link.dependOn(&unit_install.step);

    const lights2d = addExample(.{ .eng = eng, .ex = examples.lights2d, .target = target, .optimize = optimize });
    const lights2d_check = addChecks(eng, examples.lights2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(lights2d.exe, .{}).step);
    b.step("lights2d", "Run the soft 2D lights example (window)").dependOn(lights2d.run_step);

    const mesh2d = addExample(.{ .eng = eng, .ex = examples.mesh2d, .target = target, .optimize = optimize });
    const mesh2d_check = addChecks(eng, examples.mesh2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(mesh2d.exe, .{}).step);
    b.step("mesh2d", "Run the 2D mesh example (window)").dependOn(mesh2d.run_step);

    const sprite2d = addExample(.{ .eng = eng, .ex = examples.sprite2d, .target = target, .optimize = optimize });
    const sprite2d_check = addChecks(eng, examples.sprite2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(sprite2d.exe, .{}).step);
    b.step("sprite2d", "Run the built-in sprite and light example (window)").dependOn(sprite2d.run_step);

    const tiles2d = addExample(.{ .eng = eng, .ex = examples.tiles2d, .target = target, .optimize = optimize });
    const tiles2d_check = addChecks(eng, examples.tiles2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(tiles2d.exe, .{}).step);
    b.step("tiles2d", "Run the tile map example (window)").dependOn(tiles2d.run_step);

    const hud = addExample(.{ .eng = eng, .ex = examples.hud, .target = target, .optimize = optimize });
    const hud_check = addChecks(eng, examples.hud, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(hud.exe, .{}).step);
    b.step("hud", "Run the UI example: a HUD of anchored panels, images and labels (window)").dependOn(hud.run_step);

    const skel2d = addExample(.{ .eng = eng, .ex = examples.skel2d, .target = target, .optimize = optimize });
    const skel2d_check = addChecks(eng, examples.skel2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(skel2d.exe, .{}).step);
    b.step("skel2d", "Run the 2D skeletal animation example (window)").dependOn(skel2d.run_step);

    const culling2d = addExample(.{ .eng = eng, .ex = examples.culling2d, .target = target, .optimize = optimize });
    const culling2d_check = addChecks(eng, examples.culling2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(culling2d.exe, .{}).step);
    b.step("culling2d", "Run the canvas culling example (window)").dependOn(culling2d.run_step);

    const particles2d = addExample(.{ .eng = eng, .ex = examples.particles2d, .target = target, .optimize = optimize });
    const particles2d_check = addChecks(eng, examples.particles2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(particles2d.exe, .{}).step);
    b.step("particles2d", "Run the 2D particles example (window)").dependOn(particles2d.run_step);

    // Boids example (examples/boids): a large flocking sim on the ECS.
    //   zig build boids -- [--count=N] [--workers=N] [--shot=/abs/file.png]
    //   zig build -Doptimize=ReleaseFast boids-bench     headless table, reports in zig-out/bench/boids_*.json
    const boids = addExample(.{ .eng = eng, .ex = examples.boids, .target = target, .optimize = optimize });
    const boids_check = addChecks(eng, examples.boids, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(boids.exe, .{}).step);
    b.step("boids", "Run the boids example (window)").dependOn(boids.run_step);
    const boids_bench = b.step("boids-bench", "Headless boids benchmark: 10k to 200k boids, 0 workers and all workers");
    var boids_files: std.ArrayList([]const u8) = .empty;
    var boids_prev: ?*std.Build.Step = null;
    for ([_]u32{ 10_000, 50_000, 100_000, 200_000 }) |count| {
        for ([_]?u32{ 0, null }) |workers| {
            const out = if (workers) |w|
                b.fmt("zig-out/bench/boids_{d}_w{d}.json", .{ count, w })
            else
                b.fmt("zig-out/bench/boids_{d}_wall.json", .{count});
            const r = b.addRunArtifact(boids.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--headless", b.fmt("--count={d}", .{count}), b.fmt("--bench={s}", .{out}), "--frames=300", "--warmup=60" });
            if (workers) |w| r.addArg(b.fmt("--workers={d}", .{w}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (boids_prev) |prev| r.step.dependOn(prev);
            boids_prev = &r.step;
            boids_files.append(b.allocator, out) catch @panic("oom");
        }
    }
    const boids_table = b.addRunArtifact(boids_check.exe);
    boids_table.setCwd(b.path("."));
    boids_table.addArg("--table");
    boids_table.addArgs(boids_files.items);
    boids_table.has_side_effects = true;
    boids_table.expectExitCode(0);
    boids_table.step.dependOn(boids_prev.?);
    boids_bench.dependOn(&boids_table.step);

    const nav2d_demo = addExample(.{ .eng = eng, .ex = examples.nav2d, .target = target, .optimize = optimize });
    const nav2d_check = addChecks(eng, examples.nav2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(nav2d_demo.exe, .{}).step);
    b.step("nav2d", "Run the 2D navigation example (window)").dependOn(nav2d_demo.run_step);
    const nav2d_nav_bake = b.step("nav2d-nav-bake", "Bake nav2d's scene to examples/nav2d/assets/nav2d.navmesh2d");
    {
        const r = b.addRunArtifact(nav2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--nav-bake" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        nav2d_nav_bake.dependOn(&r.step);
    }
    const nav2d_bench = b.step("nav2d-bench", "nav2d benchmark: bake, queries, memory and path length on two maps (use -Doptimize=ReleaseFast)");
    const nav2d_bench_run = b.addRunArtifact(nav2d_check.exe);
    nav2d_bench_run.setCwd(b.path("."));
    nav2d_bench_run.addArg("--bench");
    nav2d_bench_run.has_side_effects = true;
    nav2d_bench.dependOn(&nav2d_bench_run.step);

    //   zig build steering2d -- [--count=N] [--workers=N] [--debug-draw] [--shot=/abs/file.png]
    const steer_demo = addExample(.{ .eng = eng, .ex = examples.steering2d, .target = target, .optimize = optimize });
    const steer_check = addChecks(eng, examples.steering2d, target, optimize);
    install_examples.dependOn(&b.addInstallArtifact(steer_demo.exe, .{}).step);
    b.step("steering2d", "Run the steering example (window)").dependOn(steer_demo.run_step);
    const steer_bench = b.step("steering-bench", "Steering benchmark: agents per millisecond at 1000 and 10000 agents, 0 workers and all workers");
    var steer_bench_prev: ?*std.Build.Step = null;
    for ([_]u32{ 1000, 10000 }) |count| {
        for ([_]?u32{ 0, null }) |workers| {
            const r = b.addRunArtifact(steer_check.exe);
            r.setCwd(b.path("."));
            r.addArg(b.fmt("--bench-agents={d}", .{count}));
            if (workers) |wk| r.addArg(b.fmt("--workers={d}", .{wk}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (steer_bench_prev) |prev| r.step.dependOn(prev);
            steer_bench_prev = &r.step;
            steer_bench.dependOn(&r.step);
        }
    }

    // 3D physics example (examples/physics3d): headless trace of Jolt bodies and characters.
    //   zig build physics3d -- [--ticks=1500] [--every=60] [--workers=N]
    //   zig build -Doptimize=ReleaseFast physics3d-bench -- [--boxes=10000] [--characters=100] [--workers-list=0,3]
    const p3_demo = addExample(.{ .eng = eng, .ex = examples.physics3d, .target = target, .optimize = optimize });
    install_examples.dependOn(&b.addInstallArtifact(p3_demo.exe, .{}).step);
    b.step("physics3d", "Run the 3D physics example (headless trace)").dependOn(p3_demo.run_step);
    const p3_bench = b.addRunArtifact(p3_demo.exe);
    p3_bench.setCwd(b.path("."));
    p3_bench.addArg("--bench");
    p3_bench.addPassthruArgs();
    p3_bench.has_side_effects = true;
    b.step("physics3d-bench", "3D physics benchmark: 10k boxes and 100 characters, ms per step").dependOn(&p3_bench.step);

    // hero3d (examples/hero3d): the 3D renderer on a small scene.
    //   zig build hero3d -- [--shot=/abs/file.png] [--lockstep] [--bench=out.json]
    //   zig build -Doptimize=ReleaseFast hero3d -- --bench=zig-out/bench/hero3d.json
    const hero3d = addExample(.{ .eng = eng, .ex = examples.hero3d, .target = target, .optimize = optimize });
    install_examples.dependOn(&b.addInstallArtifact(hero3d.exe, .{}).step);
    b.step("hero3d", "Run the 3D example (window)").dependOn(hero3d.run_step);
    const hero3d_nav_bake = b.step("hero3d-nav-bake", "Bake hero3d's level to assets/3d/hero3d.navmesh");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--nav-bake" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        hero3d_nav_bake.dependOn(&r.step);
    }

    const checks3d = addExample(.{ .eng = eng, .ex = examples.checks3d, .target = target, .optimize = optimize });
    install_examples.dependOn(&b.addInstallArtifact(checks3d.exe, .{}).step);
    b.step("checks3d", "Run one rendered 3D check: zig build checks3d -- --check=<name> (window and GPU)").dependOn(checks3d.run_step);

    const anim3d = addExample(.{ .eng = eng, .ex = examples.anim3d, .target = target, .optimize = optimize });
    install_examples.dependOn(&b.addInstallArtifact(anim3d.exe, .{}).step);
    b.step("anim3d", "Run the animation graph example (window)").dependOn(anim3d.run_step);

    // The `enginex` command line: `zig build init -- --2d my_game`, or `zig build install` and put
    // zig-out/bin on the PATH for `enginex init --2d my_game`.
    const cli_options = b.addOptions();
    cli_options.addOption([]const u8, "version", build_zon.version);
    const cli = b.addExecutable(.{ .name = "enginex", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/enginex/main.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    cli.root_module.addOptions("cli_options", cli_options);
    b.installArtifact(cli);
    const init_run = b.addRunArtifact(cli);
    init_run.addArg("init");
    init_run.addPassthruArgs();
    b.step("init", "Write a new game: zig build init -- --2d <dir> | --3d <dir> [--engine-path <dir>] [--force]").dependOn(&init_run.step);

    // The portable math against the builtins, in ns per call (use -Doptimize=ReleaseFast).
    const det_bench = b.addExecutable(.{ .name = "det-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/det/bench.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "log", .module = b.createModule(.{ .root_source_file = b.path("src/log.zig") }) }},
    }) });
    b.step("det-bench", "ns per call of enginex.math.det against the builtins (-Doptimize=ReleaseFast)").dependOn(&b.addRunArtifact(det_bench).step);

    const docs = b.step("docs", "Build the API reference of the enginex module into zig-out/docs/api");
    const docs_lib = b.addLibrary(.{ .name = "enginex", .root_module = engine_mod });
    docs.dependOn(&b.addInstallDirectory(.{ .source_dir = docs_lib.getEmittedDocs(), .install_dir = .prefix, .install_subdir = "docs/api" }).step);
    docs.dependOn(&b.addInstallFile(b.path("docs/index.html"), "docs/index.html").step);

    const docs_test = b.step("docs-test", "Compile and run the guide's snippets in docs/snippets against the engine (headless), each .glsl there a module shd_<name>, and test the tutorial games in docs/tutorials and run them headless");
    b.dependOnDirectoryContents(b.path("docs/snippets"));
    var snippets = b.root.openDir(b.graph.io, "docs/snippets", .{ .iterate = true }) catch |err| std.debug.panic("docs/snippets: {t}", .{err});
    defer snippets.close(b.graph.io);
    var shader_imports: std.ArrayList(std.Build.Module.Import) = .empty;
    var shader_it = snippets.iterate();
    while (shader_it.next(b.graph.io) catch |err| std.debug.panic("docs/snippets: {t}", .{err})) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".glsl")) continue;
        const name = entry.name[0 .. entry.name.len - ".glsl".len];
        const shader = eng.shaderModule(.{ .engine = engine_mod, .name = b.graph.dupeString(name), .source = b.fmt("docs/snippets/{s}", .{entry.name}) });
        shader_imports.append(b.allocator, .{ .name = b.fmt("shd_{s}", .{name}), .module = shader }) catch @panic("oom");
    }
    var snippet_it = snippets.iterate();
    while (snippet_it.next(b.graph.io) catch |err| std.debug.panic("docs/snippets: {t}", .{err})) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig")) continue;
        const snippet_mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("docs/snippets/{s}", .{entry.name})),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "enginex", .module = engine_mod }},
        });
        for (shader_imports.items) |imp| snippet_mod.addImport(imp.name, imp.module);
        const snippet = b.addTest(.{ .name = b.fmt("docs-{s}", .{entry.name[0 .. entry.name.len - ".zig".len]}), .root_module = snippet_mod });
        docs_test.dependOn(&b.addRunArtifact(snippet).step);
    }
    const platformer = eng.addGame(.{
        .name = "platformer",
        .root_source_file = b.path("docs/tutorials/2d-platformer/src/main.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .assets = b.path("docs/tutorials/2d-platformer/assets"),
        .project_dir = b.path("docs/tutorials/2d-platformer/src"),
        .standard_steps = false,
        .run_step = "tutorial-2d-platformer",
    });
    const platformer_headless = b.addRunArtifact(platformer.exe);
    platformer_headless.setCwd(b.path("."));
    platformer_headless.addArgs(&.{ "--headless", "--frames=600" });
    platformer_headless.expectExitCode(0);
    const platformer_step1 = eng.addGame(.{
        .name = "platformer-step1",
        .root_source_file = b.path("docs/tutorials/2d-platformer/step1.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .assets = b.path("docs/tutorials/2d-platformer/assets"),
        .project_dir = b.path("docs/tutorials/2d-platformer/src"),
        .standard_steps = false,
    });
    docs_test.dependOn(platformer.test_step);
    docs_test.dependOn(&platformer_headless.step);
    docs_test.dependOn(platformer_step1.test_step);
    const platformer_step5 = eng.addGame(.{
        .name = "platformer-step5",
        .root_source_file = b.path("docs/tutorials/2d-platformer/step5.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .assets = b.path("docs/tutorials/2d-platformer/assets"),
        .project_dir = b.path("docs/tutorials/2d-platformer/src"),
        .standard_steps = false,
    });
    docs_test.dependOn(platformer_step5.test_step);
    b.step("tutorial-2d-platformer", "Run the game of the 2D platformer tutorial (docs/tutorials/2d-platformer); arguments after -- go to it").dependOn(platformer.run_step);
    var chase: ?game_build.Game = null;
    for ([_][2][]const u8{ .{ "chase", "src/main.zig" }, .{ "chase-step1", "step1.zig" }, .{ "chase-step2", "step2.zig" } }) |game| {
        const made = eng.addGame(.{
            .name = game[0],
            .root_source_file = b.path(b.fmt("docs/tutorials/3d-character/{s}", .{game[1]})),
            .target = target,
            .optimize = optimize,
            .profile = .@"3d",
            .assets = b.path("assets/3d"),
            .project_dir = b.path("docs/tutorials/3d-character/src"),
            .standard_steps = false,
            .run_step = if (chase == null) "tutorial-3d-character" else null,
        });
        docs_test.dependOn(made.test_step);
        if (chase == null) chase = made;
    }
    const chase_headless = b.addRunArtifact(chase.?.exe);
    chase_headless.setCwd(b.path("."));
    chase_headless.addArgs(&.{ "--headless", "--frames=600" });
    chase_headless.expectExitCode(0);
    docs_test.dependOn(&chase_headless.step);
    b.step("tutorial-3d-character", "Run the game of the 3D character tutorial (docs/tutorials/3d-character); arguments after -- go to it").dependOn(chase.?.run_step);
    for ([_][]const []const u8{ &.{ "test", "-Deditor=false" }, &.{ "run", "-Deditor=false", "--", "--headless", "--frames=300" } }) |args| {
        const nested = b.addSystemCommand(&.{ b.graph.zig_exe, "build" });
        nested.addArgs(args);
        nested.setCwd(b.path("docs/tutorials/post-effect"));
        nested.has_side_effects = true;
        nested.expectExitCode(0);
        docs_test.dependOn(&nested.step);
    }

    build_test.add(b, .{
        .target = target,
        .optimize = optimize,
        .eng = eng,
        .editor = opt_editor,
        .offscreen = opt_offscreen,
        .verbosity = opt_verbosity,
        .engine_opts = engine_opts,
        .engine = engine_mod,
        .courier = courier,
        .courier_check = courier_check,
        .boids = boids,
        .nav2d = nav2d_demo,
        .nav2d_check = nav2d_check,
        .steering2d = steer_demo,
        .steering2d_check = steer_check,
        .physics3d = p3_demo,
        .lights2d = lights2d,
        .lights2d_check = lights2d_check,
        .mesh2d = mesh2d,
        .mesh2d_check = mesh2d_check,
        .sprite2d = sprite2d,
        .sprite2d_check = sprite2d_check,
        .skel2d = skel2d,
        .skel2d_check = skel2d_check,
        .tiles2d = tiles2d,
        .tiles2d_check = tiles2d_check,
        .hud = hud,
        .hud_check = hud_check,
        .culling2d = culling2d,
        .culling2d_check = culling2d_check,
        .particles2d = particles2d,
        .particles2d_check = particles2d_check,
        .split_demo = split_demo,
        .hero3d = hero3d,
        .checks3d = checks3d,
        .anim3d = anim3d,
        .bench_compare = compare,
        .cli = cli,
    });
    build_docs.add(.{ .b = b, .target = target, .optimize = optimize, .engine = engine_mod, .cli = cli.root_module, .game_options = game_options, .zig_version = build_zon.minimum_zig_version });
}
