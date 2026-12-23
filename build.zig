//! engineX. A game's build.zig calls `enginex.addGame`; the rest of this file builds the examples
//! with that same helper and holds the engine's own test, check and benchmark steps.
const std = @import("std");
const game_build = @import("build_game.zig");
const hero3d_pins = @import("examples/hero3d/pins.zig");
const checks3d_manifest = @import("checks/3d/manifest.zig");

pub const Profile = game_build.Profile;
pub const GameOptions = game_build.GameOptions;
pub const Game = game_build.Game;

/// Adds a game that depends on engineX. Call it from the build.zig of the game after
/// `zig fetch --save` of the engine package.
pub fn addGame(b: *std.Build, o: GameOptions) Game {
    const engine = b.dependencyFromBuildZig(@This(), .{});
    return game_build.addGame(b, engine.builder, o);
}

const Example = struct {
    name: []const u8,
    dir: []const u8,
    profile: Profile,
    assets: bool = true,
    assets_dir: ?[]const u8 = null,
    root: ?[]const u8 = null,
    sheets: []const game_build.SheetSource = &.{},
};

const examples = struct {
    const courier: Example = .{ .name = "courier", .dir = "courier", .profile = .@"2d", .sheets = &.{
        .{ .name = "hero", .frames = "assets/art/hero/anim", .anchors = "assets/art/hero/anim/anchors.json" },
        .{ .name = "rebel", .frames = "assets/art/enemy/rebel", .anchors = "assets/art/enemy/rebel/anchors.json" },
        .{ .name = "trooper", .frames = "assets/art/enemy/trooper", .anchors = "assets/art/enemy/trooper/anchors.json" },
        .{ .name = "mite", .frames = "assets/art/enemy/mite", .anchors = "assets/art/enemy/mite/anchors.json" },
    } };
    const boids: Example = .{ .name = "boids", .dir = "boids", .profile = .@"2d" };
    const steering2d: Example = .{ .name = "steering2d", .dir = "steering2d", .profile = .@"2d", .assets = false };
    const nav2d: Example = .{ .name = "nav2d", .dir = "nav2d", .profile = .@"2d" };
    const hero3d: Example = .{ .name = "hero3d", .dir = "hero3d", .profile = .@"3d" };
    const checks3d: Example = .{ .name = "checks3d", .dir = "checks3d", .root = "checks/3d", .assets_dir = "examples/hero3d/assets", .profile = .@"3d" };
    const anim3d: Example = .{ .name = "anim3d", .dir = "anim3d", .profile = .@"3d" };
    const physics3d: Example = .{ .name = "physics3d", .dir = "physics3d", .profile = .@"3d", .assets = false };
    const split_demo: Example = .{ .name = "split-demo", .dir = "split_demo", .profile = .@"2d", .assets = false };
    const lights2d: Example = .{ .name = "lights2d", .dir = "lights2d", .profile = .@"2d", .assets = false };
    const mesh2d: Example = .{ .name = "mesh2d", .dir = "mesh2d", .profile = .@"2d", .assets = false };
    const culling2d: Example = .{ .name = "culling2d", .dir = "culling2d", .profile = .@"2d", .assets = false };
    const particles2d: Example = .{ .name = "particles2d", .dir = "particles2d", .profile = .@"2d", .assets = false };
    const sprite2d: Example = .{ .name = "sprite2d", .dir = "sprite2d", .profile = .@"2d" };
    const skel2d: Example = .{ .name = "skel2d", .dir = "skel2d", .profile = .@"2d" };
};

fn addGeneratedCheck(b: *std.Build, compile: *std.Build.Step.Compile, runs: []const *std.Build.Step) *std.Build.Step {
    const check = &b.addWriteFiles().step;
    const files = &b.addWriteFiles().step;
    for (compile.root_module.getGraph().modules) |mod| {
        if (mod.root_source_file) |lp| lp.addStepDependencies(files);
    }
    for (runs) |run| {
        if (!reaches(b.allocator, &.{ &compile.step, files }, run)) {
            check.dependOn(&b.addFail(b.fmt("{s} does not wait for {s}, which makes a file it embeds", .{ compile.step.name, run.name })).step);
        }
    }
    return check;
}

fn reaches(a: std.mem.Allocator, from: []const *std.Build.Step, to: *std.Build.Step) bool {
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    var todo: std.ArrayList(*std.Build.Step) = .empty;
    todo.appendSlice(a, from) catch @panic("oom");
    while (todo.pop()) |s| {
        if (s == to) return true;
        if ((seen.getOrPut(a, s) catch @panic("oom")).found_existing) continue;
        todo.appendSlice(a, s.dependencies.items) catch @panic("oom");
    }
    return false;
}

/// One example through the same helper a user's game calls. The repository root is the working
/// directory of every run, and the source folder of the example is its project folder.
fn addExample(b: *std.Build, ex: Example, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, over: struct {
    name: ?[]const u8 = null,
    profiler: ?bool = null,
    shipping: bool = false,
}) Game {
    return game_build.addGame(b, b, .{
        .name = over.name orelse ex.name,
        .root_source_file = b.path(b.fmt("{s}/main.zig", .{ex.root orelse b.fmt("examples/{s}", .{ex.dir})})),
        .target = target,
        .optimize = optimize,
        .profile = ex.profile,
        .assets = if (ex.assets) b.path(ex.assets_dir orelse b.fmt("examples/{s}/assets", .{ex.dir})) else null,
        .project_dir = b.path(ex.root orelse b.fmt("examples/{s}", .{ex.dir})),
        .standard_steps = false,
        .profiler = over.profiler,
        .shipping = over.shipping,
        .sheets = ex.sheets,
    });
}

/// With `-Doffscreen`, every lockstep run of a check draws with no window. Runs of the editor
/// (`--editor`) and real-time runs (no `--lockstep`) keep their window.
fn offscreenChecks(b: *std.Build) void {
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    for (b.top_level_steps.values()) |tls| offscreenVisit(b, &tls.step, &seen);
}

fn offscreenVisit(b: *std.Build, step: *std.Build.Step, seen: *std.AutoHashMapUnmanaged(*std.Build.Step, void)) void {
    if ((seen.getOrPut(b.allocator, step) catch @panic("oom")).found_existing) return;
    if (step.cast(std.Build.Step.Run)) |r| {
        var lockstep = false;
        var editor = false;
        for (r.argv.items) |a| switch (a) {
            .bytes => |s| {
                if (std.mem.eql(u8, s, "--lockstep")) lockstep = true;
                if (std.mem.eql(u8, s, "--editor")) editor = true;
            },
            else => {},
        };
        if (lockstep and !editor) r.addArg("--offscreen");
    }
    for (step.dependencies.items) |d| offscreenVisit(b, d, seen);
}

fn forbiddenPaths(b: *std.Build) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "/Users/", "/home/", "/nix/store/", ".zig-cache" }) |text| {
        list.append(b.allocator, b.fmt("--forbid={s}", .{text})) catch @panic("oom");
    }
    if (b.root.root_dir.path) |root| list.append(b.allocator, b.fmt("--forbid={s}", .{root})) catch @panic("oom");
    if (b.graph.environ_map.get("HOME")) |home| {
        if (home.len > 3) list.append(b.allocator, b.fmt("--forbid={s}", .{home})) catch @panic("oom");
    }
    return list.items;
}

/// A run of the path scanner over a build output; the step fails and prints the paths it found. An
/// object file is scanned without its debug information: the C code of the dependencies carries it
/// even in a stripped module, and the linker that makes the executable drops it.
fn addPathScan(b: *std.Build, scan: *std.Build.Step.Compile, artifact: *std.Build.Step.Compile) *std.Build.Step {
    const run = b.addRunArtifact(scan);
    run.addArgs(forbiddenPaths(b));
    if (artifact.kind == .obj) run.addArg("--ignore-debug");
    run.addArtifactArg(artifact);
    run.expectExitCode(0);
    return &run.step;
}

pub fn build(b: *std.Build) !void {
    // As a dependency the package only offers `addGame`.
    if (b.pkg_hash.len != 0) return;

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const flags = game_build.readFlags(b);
    const opt_editor = flags.editor orelse (optimize == .debug);
    const offscreen_backend = target.result.os.tag == .macos or (target.result.os.tag == .linux and flags.vulkan);
    const opt_offscreen = b.option(bool, "offscreen", "Run the lockstep rendered checks with no window or display (default: on with Metal and Vulkan, off with OpenGL and Direct3D 11)") orelse offscreen_backend;

    // The engine with everything in it: its unit tests run here.
    const engine_opts: game_build.EngineOptions = .{ .target = target, .optimize = optimize, .profile = .@"3d", .smaa = true };
    const engine_mod = game_build.addEngine(b, b, engine_opts);

    const courier = addExample(b, examples.courier, target, optimize, .{});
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

    b.step("courier", "Run the Courier example").dependOn(courier.run_step);
    b.step("run", "Same as `courier`").dependOn(courier.run_step);

    // Headless benchmark: autopilot plays Chapter I, the profiler writes zig-out/bench/headless.json.
    // Pick the build mode with -Doptimize=ReleaseFast.
    const bench = b.addRunArtifact(exe);
    bench.setCwd(b.path("."));
    bench.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--bench=zig-out/bench/headless.json", "--frames=4000", "--warmup=0" });
    bench.has_side_effects = true;
    bench.expectExitCode(0);
    b.step("bench", "Headless benchmark report in zig-out/bench/headless.json").dependOn(&bench.step);

    // ECS benchmark (tools/ecs_bench.zig): zig build -Doptimize=ReleaseFast ecs-bench, report in zig-out/bench/ecs.json.
    const ecs_bench = game_build.addGame(b, b, .{
        .name = "ecs-bench",
        .root_source_file = b.path("tools/ecs_bench.zig"),
        .target = target,
        .optimize = optimize,
        .profile = .@"2d",
        .smaa = false,
        .standard_steps = false,
    });
    b.installArtifact(ecs_bench.exe);
    const ecs_bench_run = b.addRunArtifact(ecs_bench.exe);
    ecs_bench_run.setCwd(b.path("."));
    ecs_bench_run.addArgs(&.{"zig-out/bench/ecs.json"});
    ecs_bench_run.has_side_effects = true;
    ecs_bench_run.expectExitCode(0);
    b.step("ecs-bench", "ECS benchmark report in zig-out/bench/ecs.json").dependOn(&ecs_bench_run.step);

    // Manual check of two render graph outputs (examples/split_demo, a window with a split view).
    const split_demo = addExample(b, examples.split_demo, target, optimize, .{});
    b.installArtifact(split_demo.exe);
    b.step("split-demo", "Open a window with two render graph outputs").dependOn(split_demo.run_step);

    const path_scan = b.addExecutable(.{ .name = "release-paths-scan", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/release_paths_scan.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
        .link_libc = true,
    }) });
    const pixel_probe_mod = b.createModule(.{
        .root_source_file = b.path("tools/pixel_probe.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
        .link_libc = true,
    });
    pixel_probe_mod.addIncludePath(b.path("third_party"));
    pixel_probe_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    const pixel_probe = b.addExecutable(.{ .name = "pixel-probe", .root_module = pixel_probe_mod });
    const scan_cross = optimize != .debug and !(flags.editor orelse false);

    // Compile the whole engine, the games and the engine unit tests for other operating systems
    // and CPUs, without running them. Windows links fully. Linux stops at objects because
    // linking needs the X11, GL, Xcursor and ALSA libraries of a Linux sysroot.
    const check_cross = b.step("check-cross", "Compile engine, games and tests for Windows and Linux targets");
    for ([_][]const u8{ "x86_64-windows-gnu", "x86_64-linux-gnu", "aarch64-linux-gnu" }) |triple| {
        const query = std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable;
        const t = b.resolveTargetQuery(query);
        // A Vulkan build has no Vulkan loader to link on Windows here (the headers and import
        // library come from the Vulkan SDK) and COFF cannot stop at objects, so Windows is left
        // out of the Vulkan check: its Zig code is the Linux Vulkan code, and `check-cross-c`
        // compiles sokol's Vulkan C for Windows.
        if (flags.vulkan and t.result.os.tag == .windows) continue;
        const linux = t.result.os.tag == .linux;
        const checked = [_]Example{ examples.courier, examples.boids, examples.steering2d, examples.nav2d, examples.hero3d, examples.checks3d, examples.anim3d, examples.physics3d, examples.lights2d, examples.mesh2d, examples.culling2d, examples.particles2d, examples.sprite2d, examples.skel2d };
        for (checked) |ex| {
            const name = b.fmt("{s}_{s}", .{ ex.name, triple });
            const opts: game_build.GameOptions = .{
                .name = name,
                .root_source_file = b.path(b.fmt("{s}/main.zig", .{ex.root orelse b.fmt("examples/{s}", .{ex.dir})})),
                .target = t,
                .optimize = optimize,
                .profile = ex.profile,
                .standard_steps = false,
                .project_dir = b.path(ex.root orelse b.fmt("examples/{s}", .{ex.dir})),
                .sheets = ex.sheets,
            };
            if (linux) {
                const made = game_build.addGameObject(b, b, opts);
                const obj = made.obj;
                check_cross.dependOn(&obj.step);
                check_cross.dependOn(addGeneratedCheck(b, obj, made.sheet_runs));
                if (scan_cross) check_cross.dependOn(addPathScan(b, path_scan, obj));
            } else {
                const made = game_build.addGame(b, b, opts);
                const win = made.exe;
                check_cross.dependOn(&win.step);
                check_cross.dependOn(addGeneratedCheck(b, win, made.sheet_runs));
                if (scan_cross) check_cross.dependOn(addPathScan(b, path_scan, win));
            }
        }
        // The engine's unit tests, with every profile.
        for ([_]Profile{ .@"2d", .@"3d" }) |profile| {
            const eo: game_build.EngineOptions = .{ .target = t, .optimize = optimize, .profile = profile, .link = !linux, .smaa = profile == .@"3d" };
            const tst = b.addTest(.{
                .root_module = game_build.addEngine(b, b, eo),
                .name = b.fmt("enginex_test_{s}_{s}", .{ @tagName(profile), triple }),
                .emit_object = linux,
            });
            check_cross.dependOn(&tst.step);
        }
    }

    // Linking for Linux: courier, ecs-bench and the engine unit tests as ELF files. Needs
    // -Dtarget=<arch>-linux-gnu and -Dlinux-sysroot; `nix run .#check-linux` does both.
    const linux_link = b.step("linux-link", "Link courier, ecs-bench and the unit tests (use with -Dtarget=*-linux-gnu and -Dlinux-sysroot)");
    linux_link.dependOn(b.getInstallStep());
    const unit_install = b.addInstallArtifact(b.addTest(.{ .root_module = engine_mod, .name = "enginex-test" }), .{});
    linux_link.dependOn(&unit_install.step);

    // The C half of the Linux check: sokol's C sources need the X11, Xi, Xcursor, GL and
    // PulseAudio headers of a Linux sysroot, so this step only passes on a host that has them.
    const check_cross_c = b.step("check-cross-c", "Compile sokol's C sources for Linux (needs X11, GL, PulseAudio headers)");
    // With -Dbackend=vulkan the sources are built for SOKOL_VULKAN, and the Windows one is checked
    // too when the Vulkan headers are on the search path (they are plain C headers).
    const cross_c_triples = if (flags.vulkan)
        &[_][]const u8{ "x86_64-linux-gnu", "aarch64-linux-gnu", "x86_64-windows-gnu" }
    else
        &[_][]const u8{ "x86_64-linux-gnu", "aarch64-linux-gnu" };
    for (cross_c_triples) |triple| {
        const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable);
        const dep = b.dependency("sokol", .{ .target = t, .optimize = optimize, .vulkan = flags.vulkan, .dont_link_system_libs = true, .with_sokol_imgui = opt_editor });
        if (opt_editor) dep.artifact("sokol_clib").root_module.addIncludePath(b.dependency("cimgui", .{ .target = t, .optimize = optimize }).path("src-docking"));
        check_cross_c.dependOn(&dep.artifact("sokol_clib").step);
    }

    // The profile=false build must keep compiling.
    const noprof = addExample(b, examples.courier, target, optimize, .{ .name = "courier_noprofile", .profiler = false });
    const check_noprofile = b.step("check-noprofile", "Compile the game with -Dprofiler=false");
    check_noprofile.dependOn(&noprof.exe.step);

    // Regression tier: the autopilot plays Chapter I headless and exits non-zero on a stuck step.
    const test_step = b.step("test", "Headless autopilot and mechanics probes, plus engine unit tests");
    const unit = b.addTest(.{ .root_module = engine_mod });
    test_step.dependOn(&b.addRunArtifact(unit).step);

    const sheetpack_test_mod = b.createModule(.{ .root_source_file = b.path("tools/sheetpack.zig"), .target = b.graph.host, .optimize = .ReleaseSafe, .link_libc = true });
    sheetpack_test_mod.addIncludePath(b.path("third_party"));
    sheetpack_test_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = sheetpack_test_mod })).step);

    const unit_smaa_scan = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("build_smaa_scan.zig"), .target = target, .optimize = optimize }) });
    test_step.dependOn(&b.addRunArtifact(unit_smaa_scan).step);
    const test_ecs = b.step("test-ecs", "Only the ECS tests");
    test_ecs.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"ecs:"} })).step);

    // The 2D profile leaves out the 3D renderer, 3D physics, Jolt and cgltf; its tests must pass without them.
    var two_d_opts = engine_opts;
    two_d_opts.profile = .@"2d";
    two_d_opts.smaa = false;
    const engine_2d = game_build.addEngine(b, b, two_d_opts);
    const with_3d = game_build.threeDParts(b, engine_mod);
    for ([_][]const u8{ "jolt", "recast", "meshopt", "joltc", "cgltf", "nav_shim", "shd_fsr2_accumulate" }) |want| {
        for (with_3d) |have| {
            if (std.mem.eql(u8, have, want)) break;
        } else std.process.fatal("the 3D engine shows no {s}: threeDParts no longer sees the 3D parts", .{want});
    }
    for ([_]*std.Build.Module{ engine_2d, courier.engine }) |m| {
        const left = game_build.threeDParts(b, m);
        if (left.len != 0) std.process.fatal("a 2D profile engine has 3D parts: {s}", .{left[0]});
    }
    const unit_2d = b.addTest(.{ .root_module = engine_2d, .name = "enginex_test_2d" });
    const test_2d = b.step("test-2d", "The engine unit tests built with the 2D profile");
    const run_2d = b.addRunArtifact(unit_2d);
    test_2d.dependOn(&run_2d.step);
    test_step.dependOn(test_2d);
    const builtin_twice = b.addObject(.{ .name = "builtin_twice", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/builtin_twice.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "enginex", .module = engine_2d }},
    }) });
    builtin_twice.expect_errors = .{ .contains = "scene: Transform2D is a built-in component that enginex registers for every game; remove it from the game's components" };
    test_2d.dependOn(&builtin_twice.step);
    var two_d_smaa_opts = two_d_opts;
    two_d_smaa_opts.smaa = true;
    const unit_2d_smaa = b.addTest(.{ .root_module = game_build.addEngine(b, b, two_d_smaa_opts), .name = "enginex_test_2d_smaa" });
    const run_2d_smaa = b.addRunArtifact(unit_2d_smaa);
    run_2d_smaa.step.dependOn(&run_2d.step);
    test_2d.dependOn(&run_2d_smaa.step);

    const test_gfx = b.step("test-render", "Only the render graph, material and shader reflection tests");
    const test_render_run = b.addTest(.{ .root_module = engine_mod, .filters = &.{ "reflect:", "material:", "writer:", "rendergraph", "hot:", "shdc:" } });
    test_gfx.dependOn(&b.addRunArtifact(test_render_run).step);
    const test_3d = b.step("test-3d", "Only the 3D tests (math, transforms, glTF, animation, lighting, cameras, scene)");
    const test_3d_run = b.addTest(.{ .root_module = engine_mod, .filters = &.{ "math3d", "transform3d", "gltf:", "anim:", "morph:", "cluster:", "decal:", "shadow:", "camera3d:", "render3d:", "particles:", "process:", "ik:", "retarget:" } });
    test_3d.dependOn(&b.addRunArtifact(test_3d_run).step);
    const test_ik = b.step("test-ik", "Only the IK tests (solvers on a skeleton, constraints on animated entities, foot placement on physics ground)");
    test_ik.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"ik:"} })).step);
    const test_retarget = b.step("test-retarget", "Only the retargeting tests (bone maps, name guesses, rest-pose correction, clip libraries across rigs)");
    test_retarget.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"retarget:"} })).step);
    const test_nav = b.step("test-nav", "Only the navigation tests (Recast and Detour: bake, paths, agents)");
    test_nav.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"nav:"} })).step);
    const test_steering = b.step("test-steering", "Only the steering tests (neighbour grid, ORCA avoidance, goals, a door with nav paths)");
    test_steering.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"steering:"} })).step);
    const test_det = b.step("test-det", "Only the deterministic math tests (golden tables of enginex.math.det; run on every machine you want to compare)");
    test_det.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"det:"} })).step);
    const test_editor = b.step("test-editor", "Only the editor tests (the document and its commands, no window)");
    if (opt_editor) test_editor.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"editor:"} })).step);
    const test_anim_editor = b.step("test-anim-editor", "Only the animation graph editor tests (the panel driven through its widgets, no window)");
    if (opt_editor) test_anim_editor.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"editor: the graph editor"} })).step);
    const test_skel2d_panel = b.step("test-skel2d-panel", "Only the Skeleton 2D panel tests (bones, binding and weights edited through the panel and the Scene view's tools, no window)");
    if (opt_editor) test_skel2d_panel.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"skel2d editor:"} })).step);
    const test_bonemap_editor = b.step("test-bonemap-editor", "Only the Bone Map panel tests (roles mapped through the panel, saved, baked again and previewed, no window)");
    if (opt_editor) test_bonemap_editor.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"bonemap editor:"} })).step);
    const test_scene = b.step("test-scene", "Only the scene tests (add -Doptimize=ReleaseFast for the load benchmark)");
    test_scene.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"scene:"} })).step);
    const test_gate = b.step("test-no-comments-gate", "Self-test of lint/scripts/no-comments-gate.sh (needs bash and git)");
    test_gate.dependOn(&b.addSystemCommand(&.{"lint/scripts/no-comments-gate-test.sh"}).step);
    const test_p3d = b.step("test-physics3d", "Only the 3D physics tests (Jolt)");
    test_p3d.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"physics3d:"} })).step);
    // Courier's scene file and prefabs through the scene API.
    const game_scene_test = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/courier/scene_test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{ .{ .name = "enginex", .module = courier.engine }, .{ .name = "game_files", .module = courier.module.import_table.get("game_files").? } },
    }) });
    test_step.dependOn(addGeneratedCheck(b, game_scene_test, courier.sheet_runs));
    const game_scene_run = b.addRunArtifact(game_scene_test);
    game_scene_run.setCwd(b.path("."));
    test_scene.dependOn(&game_scene_run.step);
    test_step.dependOn(&game_scene_run.step);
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

    const flag_check = b.addRunArtifact(exe);
    flag_check.setCwd(b.path("."));
    flag_check.addArgs(&.{ "--headless", "--no-such-flag" });
    flag_check.expectExitCode(2);
    flag_check.expectStdErrMatch("unknown flag --no-such-flag");
    test_step.dependOn(&flag_check.step);

    // The render graph file is in canonical form: a Save of the render graph panel reads back to the same bytes.
    const graph_check = b.addRunArtifact(exe);
    graph_check.setCwd(b.path("."));
    graph_check.addArgs(&.{"--graph-check=examples/courier/render.zon"});
    graph_check.expectExitCode(0);
    test_step.dependOn(&graph_check.step);

    // The editor's document on Courier's real scene: saving reproduces the file, edits undo, Play and Stop.
    if (opt_editor) {
        const probe = b.addSystemCommand(&.{"sh"});
        probe.addFileArg(b.path("tools/editor-cwd-test.sh"));
        probe.addArtifactArg(exe);
        probe.addArg("-");
        probe.addDirectoryArg(b.path("examples/courier"));
        probe.addArgs(&.{ ".enginex/editor-probe/scenes/chapter1.scene", "--headless", "--editor-probe" });
        probe.has_side_effects = true;
        probe.expectExitCode(0);
        test_step.dependOn(&probe.step);
        test_editor.dependOn(&probe.step);
    }

    // Bench output must be valid, and a report compared with itself must show no regression.
    if (flags.profiler) {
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

    // Soft 2D lights (examples/lights2d): a game with no art. `test-lights2d` needs a window and a GPU: it
    // measures the pictures of point and directional lights, soft shadows, normal maps and light masks, and a
    // series of frames with a light and an occluder moving.
    const lights2d = addExample(b, examples.lights2d, target, optimize, .{});
    b.installArtifact(lights2d.exe);
    b.step("lights2d", "Run the soft 2D lights example (window)").dependOn(lights2d.run_step);
    const test_lights2d = b.step("test-lights2d", "Rendered check of soft 2D lights (window and GPU)");
    {
        const r = b.addRunArtifact(lights2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_lights2d.dependOn(&r.step);
    }

    // 2D meshes (examples/mesh2d): `test-mesh2d` needs a window and a GPU. It draws test sprites and a few of
    // Courier's art files as quads, as meshes of the same rectangle, as trimmed meshes and as components, lit and
    // unlit, and compares the screenshots byte for byte.
    const mesh2d = addExample(b, examples.mesh2d, target, optimize, .{});
    b.installArtifact(mesh2d.exe);
    b.step("mesh2d", "Run the 2D mesh example (window)").dependOn(mesh2d.run_step);
    const test_mesh2d = b.step("test-mesh2d", "Rendered check of 2D meshes (window and GPU)");
    {
        const r = b.addRunArtifact(mesh2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_mesh2d.dependOn(&r.step);
    }

    const sprite2d = addExample(b, examples.sprite2d, target, optimize, .{});
    b.installArtifact(sprite2d.exe);
    b.step("sprite2d", "Run the built-in sprite and light example (window)").dependOn(sprite2d.run_step);
    const test_sprite2d = b.step("test-sprite2d", "Rendered check of the built-in sprites and lights (window and GPU)");
    {
        const r = b.addRunArtifact(sprite2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_sprite2d.dependOn(&r.step);
    }

    const skel2d = addExample(b, examples.skel2d, target, optimize, .{});
    b.installArtifact(skel2d.exe);
    b.step("skel2d", "Run the 2D skeletal animation example (window)").dependOn(skel2d.run_step);
    const test_skel2d = b.step("test-skel2d", "Only the 2D skeletal animation tests (skinning, weights, normals, graph, replay)");
    test_skel2d.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"skel2d:"} })).step);
    const test_skel2d_editor = b.step("test-skel2d-editor", "Open skel2d in the editor: the scene loads and saves, and the animation graph editor previews the hero's graph like the entity's own graph (needs a window and a GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(skel2d.exe);
        r.setCwd(b.path("."));
        r.addArg("--editor");
        r.setEnvironmentVariable("ENGINEX_EDITOR_CHECK", "1");
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_skel2d_editor.dependOn(&r.step);
    }
    const test_skel2d_render = b.step("test-skel2d-render", "Rendered check of 2D skeletal animation: golden frame, seams, flicker, normals under bones (offscreen)");
    {
        const r = b.addRunArtifact(skel2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_skel2d_render.dependOn(&r.step);
    }

    const test_mesh2d_smaa = b.step("test-mesh2d-smaa", "Rendered check of SMAA in a 2D game (window and GPU)");
    {
        const r = b.addRunArtifact(mesh2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--smaa-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_mesh2d_smaa.dependOn(&r.step);
    }

    const test_mesh2d_aa_add = b.step("test-mesh2d-aa-add", "Rendered check of Add to graph for FXAA and SMAA (window and GPU)");
    {
        const r = b.addRunArtifact(mesh2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--aa-add-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_mesh2d_aa_add.dependOn(&r.step);
    }

    // Canvas culling (examples/culling2d): `test-culling2d` needs a window and a GPU. It draws a big world through one
    // camera, a zoomed camera and two cameras side by side, with and without culling, and compares the screenshots byte
    // for byte.
    const culling2d = addExample(b, examples.culling2d, target, optimize, .{});
    b.installArtifact(culling2d.exe);
    b.step("culling2d", "Run the canvas culling example (window)").dependOn(culling2d.run_step);
    const test_culling2d = b.step("test-culling2d", "Rendered check of 2D culling (window and GPU)");
    {
        const r = b.addRunArtifact(culling2d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_culling2d.dependOn(&r.step);
    }

    // 2D particles (examples/particles2d): `test-particles2d` needs a window and a GPU. It checks bursts against the CPU
    // reference, the frame of a sprite sheet by age, blending and draw order, off-screen emitters, lights, and series of
    // frames of a fountain that starts, moves and stops. The second run takes the burst again and compares it byte for byte.
    const particles2d = addExample(b, examples.particles2d, target, optimize, .{});
    b.installArtifact(particles2d.exe);
    b.step("particles2d", "Run the 2D particles example (window)").dependOn(particles2d.run_step);
    const test_particles2d = b.step("test-particles2d", "Rendered check of 2D GPU particles (window and GPU)");
    {
        var prev_p2d: ?*std.Build.Step = null;
        for ([_][]const u8{ "--check", "--repeat" }) |flag| {
            const r = b.addRunArtifact(particles2d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--check", "--lockstep" });
            if (std.mem.eql(u8, flag, "--repeat")) r.addArg("--repeat");
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_p2d) |p| r.step.dependOn(p);
            prev_p2d = &r.step;
            test_particles2d.dependOn(&r.step);
        }
    }

    // Boids example (examples/boids): a large flocking sim on the ECS.
    //   zig build boids -- [--count=N] [--workers=N] [--shot=/abs/file.png]
    //   zig build -Doptimize=ReleaseFast boids-bench     headless table, reports in zig-out/bench/boids_*.json
    const boids = addExample(b, examples.boids, target, optimize, .{});
    b.installArtifact(boids.exe);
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
    const boids_table = b.addRunArtifact(boids.exe);
    boids_table.setCwd(b.path("."));
    boids_table.addArg("--table");
    boids_table.addArgs(boids_files.items);
    boids_table.has_side_effects = true;
    boids_table.expectExitCode(0);
    boids_table.step.dependOn(boids_prev.?);
    boids_bench.dependOn(&boids_table.step);

    const boids_grid_test = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/boids/grid.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = boids.engine }},
    }) });
    const boids_grid_run = b.addRunArtifact(boids_grid_test);
    test_step.dependOn(&boids_grid_run.step);
    b.step("test-boids", "Boids grid tests").dependOn(&boids_grid_run.step);

    const nav2d_demo = addExample(b, examples.nav2d, target, optimize, .{});
    b.installArtifact(nav2d_demo.exe);
    b.step("nav2d", "Run the 2D navigation example (window)").dependOn(nav2d_demo.run_step);
    const test_nav2d = b.step("test-nav2d", "Headless check of nav2d: every agent reaches the target around the walls with the door open, closed and cycling, 0 and 4 workers give one state, and the committed mesh is a fresh bake of the scene");
    var nav2d_prev: ?*std.Build.Step = null;
    const nav2d_runs = [_]struct { door: []const u8, state: []const u8 }{
        .{ .door = "open", .state = "0x6a77ad0cb9371940" },
        .{ .door = "closed", .state = "0xb8ae378280c20fa5" },
        .{ .door = "cycle", .state = "0xfffee207a15826a5" },
    };
    for (nav2d_runs) |run| {
        for ([_]u32{ 0, 4 }) |workers| {
            const r = b.addRunArtifact(nav2d_demo.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--headless", "--check", b.fmt("--door={s}", .{run.door}), b.fmt("--workers={d}", .{workers}), b.fmt("--expect-state={s}", .{run.state}) });
            r.expectStdErrMatch(b.fmt("ecs: {d} worker threads (--workers)", .{workers}));
            r.expectExitCode(0);
            r.has_side_effects = true;
            if (nav2d_prev) |prev| r.step.dependOn(prev);
            nav2d_prev = &r.step;
            test_nav2d.dependOn(&r.step);
        }
    }
    {
        const r = b.addRunArtifact(nav2d_demo.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--nav-check" });
        r.expectExitCode(0);
        r.has_side_effects = true;
        test_nav2d.dependOn(&r.step);
        test_step.dependOn(&r.step);
    }
    const nav2d_nav_bake = b.step("nav2d-nav-bake", "Bake nav2d's scene to examples/nav2d/assets/nav2d.navmesh2d");
    {
        const r = b.addRunArtifact(nav2d_demo.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--nav-bake" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        nav2d_nav_bake.dependOn(&r.step);
    }
    const nav2d_bench = b.step("nav2d-bench", "nav2d benchmark: bake, queries, memory and path length on two maps (use -Doptimize=ReleaseFast)");
    const nav2d_bench_run = b.addRunArtifact(nav2d_demo.exe);
    nav2d_bench_run.setCwd(b.path("."));
    nav2d_bench_run.addArg("--bench");
    nav2d_bench_run.has_side_effects = true;
    nav2d_bench.dependOn(&nav2d_bench_run.step);
    const test_nav2d_editor = b.step("test-nav2d-editor", "Editor check of 2D navigation on nav2d: bake, stale note, overlay, agent path (window and GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(nav2d_demo.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--editor", "--editor-nav-check" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_nav2d_editor.dependOn(&r.step);
    }

    //   zig build steering2d -- [--count=N] [--workers=N] [--debug-draw] [--shot=/abs/file.png]
    //   zig build test-steering2d                         headless check, 0 and 4 workers must print the same state
    const steer_demo = addExample(b, examples.steering2d, target, optimize, .{});
    b.installArtifact(steer_demo.exe);
    b.step("steering2d", "Run the steering example (window)").dependOn(steer_demo.run_step);
    const test_steer2d = b.step("test-steering2d", "Headless check of the steering example with 0 and 4 workers");
    var steer_prev: ?*std.Build.Step = null;
    for ([_][]const u8{ "--workers=0", "--workers=4" }) |workers| {
        const r = b.addRunArtifact(steer_demo.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--check", workers, "--expect-state=0x23d9d93cae7f4cce" });
        r.expectExitCode(0);
        r.has_side_effects = true;
        if (steer_prev) |prev| r.step.dependOn(prev);
        steer_prev = &r.step;
        test_steer2d.dependOn(&r.step);
    }
    test_step.dependOn(test_steer2d);
    const steer_bench = b.step("steering-bench", "Steering benchmark: agents per millisecond at 1000 and 10000 agents, 0 workers and all workers");
    var steer_bench_prev: ?*std.Build.Step = null;
    for ([_]u32{ 1000, 10000 }) |count| {
        for ([_]?u32{ 0, null }) |workers| {
            const r = b.addRunArtifact(steer_demo.exe);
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
    const p3_demo = addExample(b, examples.physics3d, target, optimize, .{});
    b.installArtifact(p3_demo.exe);
    b.step("physics3d", "Run the 3D physics example (headless trace)").dependOn(p3_demo.run_step);
    const p3_bench = b.addRunArtifact(p3_demo.exe);
    p3_bench.setCwd(b.path("."));
    p3_bench.addArg("--bench");
    p3_bench.addPassthruArgs();
    p3_bench.has_side_effects = true;
    b.step("physics3d-bench", "3D physics benchmark: 10k boxes and 100 characters, ms per step").dependOn(&p3_bench.step);
    // The demo runs in `zig build test` and must print the same trace for any worker count.
    const p3_check = b.addRunArtifact(p3_demo.exe);
    p3_check.setCwd(b.path("."));
    p3_check.addArgs(&.{ "--ticks=900", "--every=300" });
    p3_check.expectExitCode(0);
    test_step.dependOn(&p3_check.step);

    // hero3d (examples/hero3d): the 3D renderer on a small scene.
    //   zig build hero3d -- [--shot=/abs/file.png] [--lockstep] [--bench=out.json]
    //   zig build -Doptimize=ReleaseFast hero3d -- --bench=zig-out/bench/hero3d.json
    const hero3d = addExample(b, examples.hero3d, target, optimize, .{});
    b.installArtifact(hero3d.exe);
    b.step("hero3d", "Run the 3D example (window)").dependOn(hero3d.run_step);
    // Headless self check: the scene, the animation and the frame extraction, through the example.
    // The assets are examples/hero3d/assets; -Dart points the checks at another folder.
    const opt_art = b.option([]const u8, "art", "Asset folder for the hero3d steps (default examples/hero3d/assets)");
    const test_hero3d = b.step("test-hero3d", "Scene, editor ids, navigation, selftest and autopilot determinism of the 3D example");
    const hero3d_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/hero3d/test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = hero3d.engine }},
    }) });
    const hero3d_tests_run = b.addRunArtifact(hero3d_tests);
    hero3d_tests_run.setCwd(b.path("."));
    test_step.dependOn(&hero3d_tests_run.step);
    test_hero3d.dependOn(&hero3d_tests_run.step);

    const test_hero3d_anim = b.step("test-hero3d-anim", "Headless check of tweens and timelines on a hero3d world");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--anim-check" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_step.dependOn(&r.step);
        test_hero3d.dependOn(&r.step);
        test_hero3d_anim.dependOn(&r.step);
    }

    const test_hero3d_animgraph = b.step("test-hero3d-animgraph", "Headless check of an animation graph on a hero3d world");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--animgraph-check" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_step.dependOn(&r.step);
        test_hero3d.dependOn(&r.step);
        test_hero3d_animgraph.dependOn(&r.step);
    }

    const test_hero3d_animlod = b.step("test-hero3d-animlod", "Headless check of the animation level of detail on a crowd of the hero");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--animlod-check" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_step.dependOn(&r.step);
        test_hero3d.dependOn(&r.step);
        test_hero3d_animlod.dependOn(&r.step);
    }

    const test_hero3d_attach = b.step("test-hero3d-attach", "Headless check of entities attached to joints on a hero3d world");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--attach-check" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_step.dependOn(&r.step);
        test_hero3d.dependOn(&r.step);
        test_hero3d_attach.dependOn(&r.step);
    }

    // Needs a window and a GPU.
    const test_hero3d_editor_nav = b.step("test-hero3d-editor-nav", "Editor check of navigation on hero3d: bake, overlay, agent path (window and GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--editor", "--editor-nav-check" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_editor_nav.dependOn(&r.step);
    }

    const hero3d_nav_bake = b.step("hero3d-nav-bake", "Bake hero3d's level to examples/hero3d/assets/hero3d.navmesh");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--nav-bake" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        hero3d_nav_bake.dependOn(&r.step);
    }

    const checks3d = addExample(b, examples.checks3d, target, optimize, .{});
    b.installArtifact(checks3d.exe);
    b.step("checks3d", "Run one rendered 3D check: zig build checks3d -- --check=<name> (window and GPU)").dependOn(checks3d.run_step);
    const test_checks3d = b.step("test-checks3d", "Every rendered check of checks/3d (window and GPU)");
    const test_checks3d_editor = b.step("test-checks3d-editor", "The editor checks of checks/3d (window and GPU)");
    for (checks3d_manifest.checks) |c| {
        const step = b.step(b.fmt("test-checks3d-{s}", .{c.name}), c.about);
        const r = b.addRunArtifact(checks3d.exe);
        r.setCwd(b.path("."));
        r.addArg(b.fmt("--check={s}", .{c.name}));
        r.addArg(if (c.kind == .editor) "--editor" else "--lockstep");
        r.has_side_effects = true;
        r.expectExitCode(0);
        step.dependOn(&r.step);
        (if (c.kind == .editor) test_checks3d_editor else test_checks3d).dependOn(&r.step);
    }
    const opt_check = b.option([]const u8, "check", "The checks3d entry that bench-checks3d runs");
    const bench_checks3d = b.step("bench-checks3d", "Benchmark one checks3d entry: -Dcheck=<name>, an entry of checks/3d/manifest.zig with .bench = true");
    var bench_found = false;
    for (checks3d_manifest.checks) |c| {
        if (!c.bench or opt_check == null or !std.mem.eql(u8, c.name, opt_check.?)) continue;
        const r = b.addRunArtifact(checks3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ b.fmt("--check={s}", .{c.name}), b.fmt("--bench=zig-out/bench/{s}.json", .{c.name}) });
        r.has_side_effects = true;
        r.expectExitCode(0);
        bench_checks3d.dependOn(&r.step);
        bench_found = true;
    }
    if (!bench_found) bench_checks3d.dependOn(&b.addFail(if (opt_check) |name| b.fmt("checks/3d/manifest.zig has no bench entry named {s}", .{name}) else "pass -Dcheck=<name>").step);
    const checks3d_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("checks/3d/test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = checks3d.engine }},
    }) });
    const checks3d_tests_run = b.addRunArtifact(checks3d_tests);
    checks3d_tests_run.setCwd(b.path("."));
    test_step.dependOn(&checks3d_tests_run.step);
    b.step("test-checks3d-scenes", "Every checks3d scene loads and is in canonical form").dependOn(&checks3d_tests_run.step);

    // anim3d (examples/anim3d): a rigged character driven by an animation graph.
    //   zig build anim3d -- [--shot=/abs/file.png] [--shot-tick=<n>] [--demo] [--editor]
    const anim3d = addExample(b, examples.anim3d, target, optimize, .{});
    b.installArtifact(anim3d.exe);
    b.step("anim3d", "Run the animation graph example (window)").dependOn(anim3d.run_step);
    const test_anim3d = b.step("test-anim3d", "Headless check of anim3d: scripted keyboard and gamepad input, graph states and blend weights (no window or GPU)");
    test_anim3d.dependOn(anim3d.test_step);
    test_step.dependOn(anim3d.test_step);
    const anim3d_flags = b.addRunArtifact(anim3d.exe);
    anim3d_flags.setCwd(b.path("."));
    anim3d_flags.addArgs(&.{ "--headless", "--demo", "--frames=30" });
    anim3d_flags.expectExitCode(0);
    test_anim3d.dependOn(&anim3d_flags.step);
    const test_anim3d_editor = b.step("test-anim3d-editor", "Open anim3d in the editor: the scene loads, the Scene view draws the character, the IK overlay of the selection and the bone map markers of the human, a save round-trips (needs a window and a GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(anim3d.exe);
        r.setCwd(b.path("."));
        r.addArg("--editor");
        r.setEnvironmentVariable("ENGINEX_EDITOR_CHECK", "1");
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_anim3d_editor.dependOn(&r.step);
    }

    // Needs a window and a GPU.
    const test_anim3d_face = b.step("test-anim3d-face", "Rendered check of the face targets of anim3d's human character (window and GPU)");
    {
        const r = b.addRunArtifact(anim3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--face-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_anim3d_face.dependOn(&r.step);
    }

    const test_anim3d_retarget = b.step("test-anim3d-retarget", "Rendered check of a walk retargeted from the UE character to the MakeHuman character (offscreen or window)");
    {
        const r = b.addRunArtifact(anim3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--retarget-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_anim3d_retarget.dependOn(&r.step);
    }

    const test_flags = b.step("test-flags", "Every example rejects an unknown flag with exit code 2");
    for ([_]*std.Build.Step.Compile{ split_demo.exe, lights2d.exe, mesh2d.exe, sprite2d.exe, culling2d.exe, particles2d.exe, boids.exe, steer_demo.exe, nav2d_demo.exe, skel2d.exe, hero3d.exe, checks3d.exe, anim3d.exe }) |example_exe| {
        const r = b.addRunArtifact(example_exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--no-such-flag" });
        r.expectExitCode(2);
        r.expectStdErrMatch("unknown flag --no-such-flag");
        test_flags.dependOn(&r.step);
    }
    test_step.dependOn(test_flags);

    // Needs a window and a GPU, so it is not part of `test`: point light shadows darken the ground in
    // screenshots taken with them on and off.
    const test_courier_render = b.step("test-courier-render", "Courier's per-tick state hashes with every frame drawn offscreen equal the headless ones (window and GPU)");
    {
        const headless = b.addRunArtifact(courier.exe);
        headless.setCwd(b.path("."));
        headless.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--tick-hash=zig-out/courier-hash-headless.txt" });
        headless.has_side_effects = true;
        headless.expectExitCode(0);
        const drawn = b.addRunArtifact(courier.exe);
        drawn.setCwd(b.path("."));
        drawn.addArgs(&.{ "--autopilot=full", "--seed=1", "--lockstep", "--offscreen", "--tick-hash=zig-out/courier-hash-drawn.txt" });
        drawn.has_side_effects = true;
        drawn.expectExitCode(0);
        drawn.step.dependOn(&headless.step);
        const same = b.addSystemCommand(&.{ "cmp", "zig-out/courier-hash-headless.txt", "zig-out/courier-hash-drawn.txt" });
        same.setCwd(b.path("."));
        same.has_side_effects = true;
        same.expectExitCode(0);
        same.step.dependOn(&drawn.step);
        test_courier_render.dependOn(&same.step);
    }
    const test_hero3d_render = b.step("test-hero3d-render", "Rendered check of point light shadows (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--point-shadow-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_render.dependOn(&r.step);

        const live = b.addRunArtifact(hero3d.exe);
        live.setCwd(b.path("."));
        live.addArgs(&.{ "--run-frames=120", "--no-vsync" });
        if (opt_art) |dir| live.addArg(b.fmt("--assets={s}", .{dir}));
        live.has_side_effects = true;
        live.expectExitCode(0);
        live.step.dependOn(&r.step);
        if (!opt_offscreen) test_hero3d_render.dependOn(&live.step);
        b.step("test-hero3d-live", "Check of the loading frame and a real-time run of hero3d (window and GPU)").dependOn(&live.step);
    }

    // Needs a window and a GPU, so it is not part of `test`: the sun's cascaded shadows and a spot light's shadow
    // darken the ground in screenshots taken with them on and off.
    const test_hero3d_shadow = b.step("test-hero3d-shadow", "Rendered check of sun and spot light shadows (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--shadow-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_shadow.dependOn(&r.step);
    }

    const test_hero3d_shadow_bias = b.step("test-hero3d-shadow-bias", "Rendered check of shadow bias in metres (offscreen by default)");
    {
        const runs = [_][]const []const u8{
            &.{ "--shadow-bias-check", "--lockstep" },
            &.{ "--shadow-bias-check", "--lockstep", "--graph=examples/hero3d/hero3d_shadow_small.zon", "--sun-atlas=2048" },
        };
        var prev: ?*std.Build.Step = null;
        for (runs) |args| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(args);
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev) |p| r.step.dependOn(p);
            prev = &r.step;
            test_hero3d_shadow_bias.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU, so it is not part of `test`: a camera path past a wall, with cuts and a fast turn, shot with
    // occlusion culling off and on; every frame with it on equals the frame with it off.
    const test_hero3d_occlusion = b.step("test-hero3d-occlusion", "Rendered check of occlusion culling (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--occlusion-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_occlusion.dependOn(&r.step);
    }

    // Needs a window and a GPU, so it is not part of `test`: a cube and a pillar's shadow fade out over a draw distance and a shadow
    // distance as the camera backs away, with no pop in a frame series, with and without temporal antialiasing.
    const test_hero3d_distance = b.step("test-hero3d-distance", "Rendered check of draw and shadow distances (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--distance-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_distance.dependOn(&r.step);
    }

    // Needs a window and a GPU, so it is not part of `test`: a prop far from the camera has fewer triangles, and a camera backing
    // away through the thresholds between its levels sees no pop in a frame series, with and without temporal antialiasing.
    const test_hero3d_lod = b.step("test-hero3d-lod", "Rendered check of mesh levels of detail (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--lod-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_lod.dependOn(&r.step);
    }

    const test_hero3d_skin256 = b.step("test-hero3d-skin256", "Rendered check of a skin with 256 joints (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--skin256-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_skin256.dependOn(&r.step);
    }

    const test_hero3d_influence8 = b.step("test-hero3d-influence8", "Rendered check of vertices weighted to 8 joints (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--influence8-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_influence8.dependOn(&r.step);
    }

    // Needs a window and a GPU.
    const test_hero3d_morph = b.step("test-hero3d-morph", "Rendered check of morph targets (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--morph-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_morph.dependOn(&r.step);
    }

    // Needs a window and a GPU: the sky, the ambient light from it and the reflections of it show in
    // screenshots taken with the environment on and off.
    const test_hero3d_env = b.step("test-hero3d-env", "Rendered check of the sky, ambient light and reflections (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--env-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_env.dependOn(&r.step);
    }

    // Needs a window and a GPU: a material on a builtin cube means what its parameters say (metal shows the
    // sky, matte the sun, an emissive colour glows) and a cube without a material looks as it always did.
    const test_hero3d_material = b.step("test-hero3d-material", "Rendered check of materials on the builtin meshes (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--material-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_material.dependOn(&r.step);
    }

    // Needs a window and a GPU: on a shiny floor with a fine normal map and a camera that moves a few millimetres a
    // frame, the roughness limiter cuts the frame to frame shimmer, leaves a flat plate as it was, and at amount 0
    // changes nothing.
    const test_hero3d_roughness = b.step("test-hero3d-roughness", "Rendered check of the roughness limiter (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--roughness-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_roughness.dependOn(&r.step);
    }

    // Needs a window and a GPU: ambient occlusion darkens the foot of a wall and not open floor, and
    // fog moves a far block towards its colour and leaves a near one.
    const test_hero3d_fx = b.step("test-hero3d-fx", "Rendered check of ambient occlusion and fog (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--fx-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_fx.dependOn(&r.step);
    }

    // Needs a window and a GPU too: MSAA and FXAA soften the silhouette of a block, and the editor's
    // target preview follows the FXAA switch even when no view panel is visible.
    const test_hero3d_aa = b.step("test-hero3d-aa", "Rendered checks of MSAA and FXAA and of the editor preview (window and GPU)");
    {
        var prev_aa: ?*std.Build.Step = null;
        const cases = [_][]const []const u8{
            &.{ "--aa-check", "--lockstep" },
            &.{ "--editor", "--editor-aa-check" },
            &.{ "--editor", "--editor-aa-check", "--editor-aa-focus=Game" },
        };
        for (cases) |args| {
            if (std.mem.eql(u8, args[0], "--editor") and !opt_editor) continue;
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(args);
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_aa) |p| r.step.dependOn(p);
            prev_aa = &r.step;
            test_hero3d_aa.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: temporal antialiasing softens a silhouette and leaves no ghost of a
    // block that moved, and the render scale keeps the window's size and softens at 1.5.
    const test_hero3d_taa = b.step("test-hero3d-taa", "Rendered check of temporal antialiasing and the render scale (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--taa-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_taa.dependOn(&r.step);
        // The sharpening of the temporal pass cannot push a bright rim past its bound.
        const sharpen = b.addRunArtifact(hero3d.exe);
        sharpen.setCwd(b.path("."));
        sharpen.addArgs(&.{ "--taa-sharpen-check", "--lockstep" });
        if (opt_art) |dir| sharpen.addArg(b.fmt("--assets={s}", .{dir}));
        sharpen.has_side_effects = true;
        sharpen.expectExitCode(0);
        sharpen.step.dependOn(&r.step);
        test_hero3d_taa.dependOn(&sharpen.step);
        const motion = b.addRunArtifact(hero3d.exe);
        motion.setCwd(b.path("."));
        motion.addArgs(&.{ "--taa-motion-check", "--lockstep" });
        if (opt_art) |dir| motion.addArg(b.fmt("--assets={s}", .{dir}));
        motion.has_side_effects = true;
        motion.expectExitCode(0);
        motion.step.dependOn(&sharpen.step);
        test_hero3d_taa.dependOn(&motion.step);
        if (opt_editor) {
            const scene_view = b.addRunArtifact(hero3d.exe);
            scene_view.setCwd(b.path("."));
            scene_view.addArgs(&.{ "--editor", "--editor-taa-check" });
            if (opt_art) |dir| scene_view.addArg(b.fmt("--assets={s}", .{dir}));
            scene_view.has_side_effects = true;
            scene_view.expectExitCode(0);
            scene_view.step.dependOn(&motion.step);
            test_hero3d_taa.dependOn(&scene_view.step);
        }
    }

    const test_hero3d_fsr2 = b.step("test-hero3d-fsr2", "Rendered check of FSR2 upscaling (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--fsr2-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_fsr2.dependOn(&r.step);
    }

    // Needs a window and a GPU: SMAA smooths a silhouette, keeps more of a grille and of a texture than
    // FXAA does, and with the pass off copies its input. The first run takes the shots without SMAA and
    // with FXAA on the default graph, the second takes SMAA's and compares.
    const test_hero3d_smaa = b.step("test-hero3d-smaa", "Rendered check of SMAA (window and GPU)");
    {
        var prev_smaa: ?*std.Build.Step = null;
        for ([_][]const u8{ "--smaa-ref", "--smaa-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_smaa) |p| r.step.dependOn(p);
            prev_smaa = &r.step;
            test_hero3d_smaa.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: one process switches the default graph through every antialiasing and
    // upscaling mode with the runtime settings, and the shots after "off" equal the native shot.
    const test_hero3d_quality = b.step("test-hero3d-quality", "Rendered check of the antialiasing and upscaling settings (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--quality-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_quality.dependOn(&r.step);
    }

    const test_hero3d_volfog = b.step("test-hero3d-volfog", "Rendered check of volumetric fog (window and GPU)");
    {
        var prev_volfog: ?*std.Build.Step = null;
        for ([_][]const u8{ "--volfog-ref", "--volfog-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_volfog) |p| r.step.dependOn(p);
            prev_volfog = &r.step;
            test_hero3d_volfog.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: with the reflections off, or the stage off, the picture is the one of the graph
    // without the stage to the byte; a mirror floor shows the colour of the cube above it where the cube's image
    // lies and nowhere else; a rough floor, a cube out of view and a sky of the cube's colour leave the floor
    // as the environment alone draws it; a still camera gives a still picture, with and without TAA; and a reset of the
    // history leaves no ghost. The first run takes the reference shot with the default graph, the second
    // compares against it.
    const test_hero3d_ssr = b.step("test-hero3d-ssr", "Rendered check of screen space reflections (window and GPU)");
    {
        var prev_ssr: ?*std.Build.Step = null;
        for ([_][]const u8{ "--ssr-ref", "--ssr-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_ssr) |p| r.step.dependOn(p);
            prev_ssr = &r.step;
            test_hero3d_ssr.dependOn(&r.step);
        }
    }

    const test_hero3d_ssr_turn = b.step("test-hero3d-ssr-turn", "Rendered check of reflections that travel across the screen (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--ssr-turn-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_ssr_turn.dependOn(&r.step);
    }

    // Needs a window and a GPU: with the indirect light off, or the stage off, the picture is the one of the graph
    // without the stage to the byte; a white floor takes the red of a lit wall beside it, and not beyond the radius;
    // a white wall in the shade takes the light of the lit one opposite; the picture does not grow over 120 frames; an
    // open floor, a metal slab and a still camera do not change or flicker; a moving camera keeps the bounce and
    // a reset or a camera cut drops it; half size, TAA, a render scale and FSR2 show it. The first run takes the
    // reference shot with the default graph, the second compares against it.
    const test_hero3d_ssil = b.step("test-hero3d-ssil", "Rendered check of screen space indirect lighting (window and GPU)");
    {
        var prev_ssil: ?*std.Build.Step = null;
        for ([_][]const u8{ "--ssil-ref", "--ssil-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_ssil) |p| r.step.dependOn(p);
            prev_ssil = &r.step;
            test_hero3d_ssil.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: with the glow off in the Environment or the stage off the picture equals the one of the graph
    // without the stage to the byte; a surface under the threshold adds no glow and one over it does; a dot has the glow
    // it should; a 300.0 glint splashes almost nothing; a dot that moves a pixel a frame and objects that slide, without and
    // with TAA, do not flicker. The first run takes the reference shot with the default graph, the second compares.
    const test_hero3d_glow = b.step("test-hero3d-glow", "Rendered check of glow (window and GPU)");
    {
        var prev_glow: ?*std.Build.Step = null;
        for ([_][]const u8{ "--glow-ref", "--glow-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_glow) |p| r.step.dependOn(p);
            prev_glow = &r.step;
            test_hero3d_glow.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: with the stage off, or a camera with the default exposure, the picture equals the one of the
    // graph without the stage to the byte; a camera multiplier scales the picture; each tonemap curve matches a reference;
    // auto exposure starts settled, settles both walls to the same value, falls back smoothly after a turn from a dark wall
    // to a bright one and rises smoothly on the way back, and does not change a still camera's picture. The first run
    // takes the reference shot with the default graph, the second compares.
    const test_hero3d_exposure = b.step("test-hero3d-exposure", "Rendered check of exposure, auto exposure and the tonemap curves (window and GPU)");
    {
        var prev_exposure: ?*std.Build.Step = null;
        for ([_][]const u8{ "--exposure-ref", "--exposure-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_exposure) |p| r.step.dependOn(p);
            prev_exposure = &r.step;
            test_hero3d_exposure.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: with the camera's blur off or the stage off the picture equals the one of the graph without the
    // stage to the byte; the far slab is blurred, the one in focus is not; the near slab's edge is smooth; a sharp slab and a blurred wall
    // do not bleed over each other; the shapes and the qualities blur alike; the blur holds with TAA, a render scale and FSR2; a camera
    // that slides while the focus changes, and a firefly that moves, do not flicker. The first run takes the reference shot with the default
    // graph, the second compares.
    const test_hero3d_dof = b.step("test-hero3d-dof", "Rendered check of depth of field (window and GPU)");
    {
        var prev_dof: ?*std.Build.Step = null;
        for ([_][]const u8{ "--dof-ref", "--dof-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_dof) |p| r.step.dependOn(p);
            prev_dof = &r.step;
            test_hero3d_dof.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: with no decal, an inert one, one whose cull mask the floor does not share and one past its
    // distance fade the picture equals the scene without decals to the byte; a decal changes its box and nothing outside
    // it; the albedo mix and the upper and lower fades give what they should; a normal fade keeps a wall at a right angle
    // free of paint; the normal, ORM and emission textures change what they should; a checker of one texel on a floor and a
    // wall does not flicker as the camera orbits them, and a target does not swim on its surface, without and with TAA.
    const test_hero3d_decal = b.step("test-hero3d-decal", "Rendered check of decals (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--decal-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_decal.dependOn(&r.step);
    }

    // Needs a window and a GPU: a road of props that holds more than the memory budget; the camera walks it with asset streaming
    // on. The streamed models stay under the budget, every prop within the far plane has its model, no frame is long, everything
    // is freed far from the road, and a walk back, looking the other way, shows no block that differs from the run with everything
    // loaded. The first run is that reference run (streaming off), the second is the check.
    const test_hero3d_streaming = b.step("test-hero3d-streaming", "Rendered check of asset streaming (window and GPU)");
    {
        var prev_streaming: ?*std.Build.Step = null;
        for ([_][]const u8{ "--streaming-ref", "--streaming-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep", "--no-vsync", "--res=800x450" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_streaming) |p| r.step.dependOn(p);
            prev_streaming = &r.step;
            test_hero3d_streaming.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: the occlusion view shows the map as it is (white 255 where nothing occludes); an
    // open floor and wall stay at 1; a thin pole by a wall, a small box on a big one, the joint of a wall and a floor,
    // a room corner and the foot of a box darken as much as the reference renderer darkens them, from two camera
    // pitches; a slow camera move adds no flicker to a 16 x 16 block.
    const test_hero3d_ssao = b.step("test-hero3d-ssao", "Rendered check of ambient occlusion (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--ssao-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_ssao.dependOn(&r.step);
    }

    // Needs a window and a GPU: with SDFGI off, or the stage off, the picture is the one of the graph without the
    // stage to the byte; the far wall of a closed room gets bounce light and the colour of a red wall that is out
    // of the picture; more bounce feedback gives more light; a lamp lights the floor and the partition keeps its
    // light from the far side; a cyan lamp above the picture shows in a satin floor; the picture does not pop while
    const test_hero3d_sdfgi = b.step("test-hero3d-sdfgi", "Rendered check of SDFGI (window and GPU)");
    {
        var prev_sdfgi: ?*std.Build.Step = null;
        for ([_][]const u8{ "--sdfgi-ref", "--sdfgi-check" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_sdfgi) |p| r.step.dependOn(p);
            prev_sdfgi = &r.step;
            test_hero3d_sdfgi.dependOn(&r.step);
        }
    }

    // graph, the second runs the checks and the third takes the burst again and compares it with the second's, byte for byte.
    const test_hero3d_particles = b.step("test-hero3d-particles", "Rendered check of GPU particles (window and GPU)");
    {
        var prev_particles: ?*std.Build.Step = null;
        for ([_][]const u8{ "--particles-ref", "--particles-check", "--particles-repeat" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_particles) |p| r.step.dependOn(p);
            prev_particles = &r.step;
            test_hero3d_particles.dependOn(&r.step);
        }
    }

    // Needs a window and a GPU: with no trail recording, or the stage off, the picture is the one of the graph without the stage
    // to the byte; a ribbon runs from the entity back along its recorded path, as wide and as faded as its curves say, and
    // joins no path across a pause; a fast swing is one picture at a frame every tick and every fourth tick; the ribbon of a
    // particle follows the reference's path for its lifetime; a ribbon fades out towards the ground; trails that start, move
    // and stop never change a 16 x 16 block more than their steady motion does, and leave no ghost under TAA. The first run
    // takes the reference shot with the default graph, the second runs the checks and the third takes the circle and the
    // burst again and compares them with the second's, byte for byte.
    const test_hero3d_debugdraw = b.step("test-hero3d-debugdraw", "Rendered check of debug drawing (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--debugdraw-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_debugdraw.dependOn(&r.step);
    }

    const test_hero3d_trails = b.step("test-hero3d-trails", "Rendered check of trails (window and GPU)");
    {
        var prev_trails: ?*std.Build.Step = null;
        for ([_][]const u8{ "--trails-ref", "--trails-check", "--trails-repeat" }) |flag| {
            const r = b.addRunArtifact(hero3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ flag, "--lockstep" });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev_trails) |p| r.step.dependOn(p);
            prev_trails = &r.step;
            test_hero3d_trails.dependOn(&r.step);
        }
    }

    // The `enginex` command line: `zig build init -- --2d my_game`, or `zig build install` and put
    // zig-out/bin on the PATH for `enginex init --2d my_game`.
    const cli = b.addExecutable(.{ .name = "enginex", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/enginex/main.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.installArtifact(cli);
    const init_run = b.addRunArtifact(cli);
    init_run.addArg("init");
    init_run.addPassthruArgs();
    b.step("init", "Write a new game: zig build init -- --2d <dir> | --3d <dir> [--engine-path <dir>] [--force]").dependOn(&init_run.step);

    const profile_dir = std.Build.LazyPath.cache_root.path(b, "test-init/profile_required");
    const profile_gen = b.addRunArtifact(cli);
    profile_gen.addArgs(&.{ "init", "--2d", "--force", "--engine-path" });
    profile_gen.addDirectoryArg(b.path("."));
    profile_gen.addDirectoryArg(profile_dir);
    profile_gen.has_side_effects = true;
    const profile_required = b.addSystemCommand(&.{"sh"});
    profile_required.addFileArg(b.path("tools/profile-required-test.sh"));
    profile_required.addArg(b.graph.zig_exe);
    profile_required.addDirectoryArg(profile_dir);
    profile_required.has_side_effects = true;
    profile_required.step.dependOn(&profile_gen.step);
    b.step("test-profile-required", "A game with no .profile stops with a message that names the choices").dependOn(&profile_required.step);
    test_step.dependOn(&profile_required.step);

    const test_init = b.step("test-init", "Generate a 2D and a 3D game, build, test, run them headless and check them in the editor (needs a window and a GPU)");
    var prev: ?*std.Build.Step = null;
    const InitCase = struct { dim: []const u8, name: []const u8, graph: []const u8 };
    const init_cases = [_]InitCase{
        .{ .dim = "2d", .name = "init_2d", .graph = "init_2d" },
        .{ .dim = "3d", .name = "init_3d", .graph = "init_3d" },
        .{ .dim = "2d", .name = "My-Game 2", .graph = "my_game_2" },
    };
    for (init_cases) |c| {
        const dim = c.dim;
        const name = c.name;
        const dir = std.Build.LazyPath.cache_root.path(b, b.fmt("test-init/{s}", .{name}));
        const gen = b.addRunArtifact(cli);
        gen.addArgs(&.{ "init", b.fmt("--{s}", .{dim}), "--force", "--engine-path" });
        gen.addDirectoryArg(b.path("."));
        gen.addDirectoryArg(dir);
        gen.has_side_effects = true;
        if (prev) |p| gen.step.dependOn(p);
        var last: *std.Build.Step = &gen.step;
        const budget = b.addSystemCommand(&.{"sh"});
        budget.addFileArg(b.path("tools/template-budget-test.sh"));
        budget.addArgs(&.{ "src/main.zig", "120" });
        budget.setCwd(dir);
        budget.has_side_effects = true;
        budget.step.dependOn(last);
        last = &budget.step;
        const cmds = [_][]const []const u8{
            &.{ b.graph.zig_exe, "build" },
            &.{ b.graph.zig_exe, "build", "test" },
            &.{ b.graph.zig_exe, "build", "run", "--", "--headless", "--frames=5" },
            &.{ b.fmt("./zig-out/bin/{s}", .{name}), "--headless", "--frames=5" },
        };
        for (cmds) |argv| {
            const r = b.addSystemCommand(argv);
            r.setCwd(dir);
            r.has_side_effects = true;
            r.step.dependOn(last);
            last = &r.step;
        }
        const file_check = b.addSystemCommand(&.{"sh"});
        file_check.addFileArg(b.path("tools/init-graph-test.sh"));
        file_check.addArgs(&.{ b.fmt("./zig-out/bin/{s}", .{name}), c.graph });
        file_check.setCwd(dir);
        file_check.has_side_effects = true;
        file_check.step.dependOn(last);
        last = &file_check.step;
        const runner_check = b.addSystemCommand(&.{"sh"});
        runner_check.addFileArg(b.path("tools/runner-test.sh"));
        runner_check.addArg(b.fmt("./zig-out/bin/{s}", .{name}));
        runner_check.setCwd(dir);
        runner_check.has_side_effects = true;
        runner_check.step.dependOn(last);
        last = &runner_check.step;
        const shot = b.addSystemCommand(&.{ b.fmt("./zig-out/bin/{s}", .{name}), "--lockstep", "--offscreen", "--shots=shots", "--shot-frames=1", "--res=640x360", "--scale=1" });
        shot.setCwd(dir);
        shot.has_side_effects = true;
        shot.expectExitCode(0);
        shot.step.dependOn(last);
        last = &shot.step;
        const probe = b.addRunArtifact(pixel_probe);
        probe.addArgs(&.{ dim, "shots/frame_00001.png" });
        probe.setCwd(dir);
        probe.has_side_effects = true;
        probe.expectExitCode(0);
        probe.step.dependOn(last);
        last = &probe.step;
        const editor_check = b.addSystemCommand(&.{"sh"});
        editor_check.addFileArg(b.path("tools/editor-cwd-test.sh"));
        editor_check.addArgs(&.{ b.fmt("./zig-out/bin/{s}", .{name}), "zig-out/bin", "src", ".enginex/editor-check/scene.png", "--editor" });
        editor_check.setCwd(dir);
        editor_check.setEnvironmentVariable("ENGINEX_EDITOR_CHECK", "1");
        editor_check.has_side_effects = true;
        editor_check.expectExitCode(0);
        editor_check.step.dependOn(last);
        last = &editor_check.step;
        prev = last;
    }
    test_init.dependOn(prev.?);

    const check_release = b.step("check-release-paths", "Build shipping games, scan them for paths of this machine and run copies of them from another folder");
    release: {
        if (target.query.isNative() and target.result.os.tag == .linux and target.result.abi.isGnu() and !flags.sysroot) {
            check_release.dependOn(&b.addFail("check-release-paths on Linux needs a sysroot: without one the games link natively and keep the loader and RUNPATH of the build shell. Build the sysroot with `nix build .#linux-sysroot-<arch>` and pass -Dlinux-sysroot=<dir>, with PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR=<dir>/lib/pkgconfig:<dir>/share/pkgconfig (see `nix run .#check-linux`).").step);
            break :release;
        }
        const release_games = [_]Example{ examples.courier, examples.hero3d };
        for (release_games) |ex| {
            const name = b.fmt("{s}_release", .{ex.name});
            const g = addExample(b, ex, target, .ReleaseSafe, .{ .name = name, .shipping = true });
            const scan = addPathScan(b, path_scan, g.exe);
            check_release.dependOn(scan);
            if (std.mem.eql(u8, ex.name, "courier")) {
                const run = b.addSystemCommand(&.{"sh"});
                run.addFileArg(b.path("tools/release-run.sh"));
                run.addArtifactArg(g.exe);
                run.addDirectoryArg(b.path(b.fmt("examples/{s}/assets", .{ex.dir})));
                run.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1" });
                run.has_side_effects = true;
                run.expectExitCode(0);
                run.step.dependOn(scan);
                check_release.dependOn(&run.step);
            }
        }
        for ([_][]const u8{ "x86_64-windows-gnu", "x86_64-linux-gnu", "aarch64-linux-gnu" }) |triple| {
            const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable);
            const opts: game_build.GameOptions = .{
                .name = b.fmt("courier_{s}_release", .{triple}),
                .root_source_file = b.path("examples/courier/main.zig"),
                .target = t,
                .optimize = .ReleaseSafe,
                .profile = examples.courier.profile,
                .standard_steps = false,
                .project_dir = b.path("examples/courier"),
                .sheets = examples.courier.sheets,
            };
            if (t.result.os.tag == .linux) {
                check_release.dependOn(addPathScan(b, path_scan, game_build.addGameObject(b, b, opts).obj));
            } else {
                check_release.dependOn(addPathScan(b, path_scan, game_build.addGame(b, b, opts).exe));
            }
        }
        const init_games = b.addSystemCommand(&.{"sh"});
        init_games.addFileArg(b.path("tools/release-paths-test.sh"));
        init_games.addArg(b.graph.zig_exe);
        init_games.addArtifactArg(cli);
        init_games.addDirectoryArg(b.path("."));
        init_games.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "check-release-paths"));
        init_games.addArtifactArg(path_scan);
        init_games.addFileArg(b.path("tools/release-run.sh"));
        init_games.addArgs(forbiddenPaths(b));
        init_games.has_side_effects = true;
        check_release.dependOn(&init_games.step);
    }

    const test_smaa_detect = b.step("test-smaa-detect", "Generate a 2D game, check the build leaves SMAA out, add an smaa pass to its graph, check the build takes it in (needs the network)");
    {
        const r = b.addSystemCommand(&.{"sh"});
        r.addFileArg(b.path("tools/smaa-detect-test.sh"));
        r.addArg(b.graph.zig_exe);
        r.addArtifactArg(cli);
        r.addDirectoryArg(b.path("."));
        r.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "test-smaa-detect/smaa_detect"));
        r.has_side_effects = true;
        test_smaa_detect.dependOn(&r.step);
    }

    // The portable math against the builtins, in ns per call (use -Doptimize=ReleaseFast).
    const det_bench = b.addExecutable(.{ .name = "det-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/det/bench.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });
    b.step("det-bench", "ns per call of enginex.math.det against the builtins (-Doptimize=ReleaseFast)").dependOn(&b.addRunArtifact(det_bench).step);

    // Cross-machine determinism: the same hashes on every machine and build mode. `hero3d-hash` prints
    const hero3d_hash = b.step("hero3d-hash", "Print the hero3d autopilot hash and state hash (seeds 1 and 7) to compare machines");
    const test_hero3d_pinned = b.step("test-hero3d-golden", "hero3d autopilot hashes against the values pinned in examples/hero3d/pins.zig (examples/hero3d/assets)");
    const hero3d_golden = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/hero3d/golden_test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = hero3d.engine }},
    }) });
    const golden_run = b.addRunArtifact(hero3d_golden);
    golden_run.setCwd(b.path("."));
    test_hero3d_pinned.dependOn(&golden_run.step);
    const hash_run = b.addRunArtifact(hero3d_golden);
    hash_run.setCwd(b.path("."));
    hash_run.setEnvironmentVariable("HERO3D_HASH", "1");
    hash_run.has_side_effects = true;
    hero3d_hash.dependOn(&hash_run.step);
    for (hero3d_pins.all) |pin| {
        const hash = b.fmt("0x{x:0>16}", .{pin.hash});
        const ticks = b.fmt("{d}", .{pin.ticks});
        const drawn = b.addRunArtifact(hero3d.exe);
        drawn.setCwd(b.path("."));
        drawn.addArgs(&.{ "--autopilot", b.fmt("--seed={d}", .{pin.seed}), b.fmt("--ticks={s}", .{ticks}), "--lockstep" });
        if (opt_art) |dir| drawn.addArg(b.fmt("--assets={s}", .{dir}));
        drawn.has_side_effects = true;
        drawn.expectExitCode(0);
        drawn.expectStdErrMatch(b.fmt("autopilot done ticks={s} ", .{ticks}));
        drawn.expectStdErrMatch(b.fmt("hash={s}", .{hash}));
        test_hero3d_render.dependOn(&drawn.step);
    }
    if (opt_offscreen) offscreenChecks(b);
}
