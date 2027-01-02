//! The test steps of this repository: `test`, every `test-*` step, and the `check-*` steps that
//! build something and fail on a wrong result.
const build_examples = @import("examples.zig");
const checks3d_manifest = @import("../checks/3d/manifest.zig");
const game_build = @import("game.zig");
const hero3d_pins = @import("../examples/hero3d/pins.zig");
const log = @import("../src/log.zig");
const std = @import("std");

const Profile = game_build.Profile;
const Example = build_examples.Example;
const examples = build_examples.examples;
const addExample = build_examples.addExample;
const addCheck = build_examples.addCheck;

/// A step that fails when a 2D engine for Linux, built with `backend` (null: from `-Dbackend`), links
/// other system libraries than `want` needs: `vulkan` and no `GL` for Vulkan, `GL` and no `vulkan`
/// for GL.
fn addBackendLinkCheck(eng: *game_build.Enginex, t: std.Build.ResolvedTarget, optimize: std.lang.Optimize, backend: ?game_build.Backend, want: game_build.Backend) *std.Build.Step {
    const b = eng.b;
    const mod = eng.addEngine(.{ .target = t, .optimize = optimize, .profile = .@"2d", .backend = backend, .smaa = false });
    var vulkan = false;
    var gl = false;
    for (game_build.systemLibs(b, mod)) |name| {
        if (std.mem.eql(u8, name, "vulkan")) vulkan = true;
        if (std.mem.eql(u8, name, "GL")) gl = true;
    }
    const ok = switch (want) {
        .vulkan => vulkan and !gl,
        .gl => gl and !vulkan,
        .metal, .d3d11 => false,
    };
    if (ok) return &b.addWriteFiles().step;
    return &b.addFail(b.fmt("a Linux build for the {s} backend links vulkan={} and GL={}", .{ @tagName(want), vulkan, gl })).step;
}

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

const rendered_exceptions = [_]struct { step: []const u8, reason: []const u8 }{
    .{ .step = "test-init", .reason = "builds two generated games from a release archive before it renders anything" },
};

fn rendersRun(step: *std.Build.Step) bool {
    const r = step.cast(std.Build.Step.Run) orelse return false;
    for (r.argv.items) |arg| switch (arg) {
        .bytes => |bytes| if (std.mem.eql(u8, bytes, "--lockstep") or std.mem.eql(u8, bytes, "--editor")) return true,
        else => {},
    };
    return false;
}

fn requireRenderedChecksInTestRendered(b: *std.Build, test_rendered: *std.Build.Step) void {
    var covered: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    var todo: std.ArrayList(*std.Build.Step) = .empty;
    todo.append(b.allocator, test_rendered) catch @panic("oom");
    while (todo.pop()) |s| {
        if ((covered.getOrPut(b.allocator, s) catch @panic("oom")).found_existing) continue;
        todo.appendSlice(b.allocator, s.dependencies.items) catch @panic("oom");
    }
    var top_level: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    for (b.top_level_steps.values()) |tls| top_level.put(b.allocator, &tls.step, {}) catch @panic("oom");

    var missing: std.ArrayList(u8) = .empty;
    top: for (b.top_level_steps.values()) |tls| {
        for (rendered_exceptions) |ex| {
            if (std.mem.eql(u8, ex.step, tls.step.name)) continue :top;
        }
        var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
        todo.clearRetainingCapacity();
        todo.appendSlice(b.allocator, tls.step.dependencies.items) catch @panic("oom");
        while (todo.pop()) |s| {
            if (top_level.contains(s) or (seen.getOrPut(b.allocator, s) catch @panic("oom")).found_existing) continue;
            if (rendersRun(s) and !covered.contains(s)) {
                missing.print(b.allocator, " {s}", .{tls.step.name}) catch @panic("oom");
                continue :top;
            }
            todo.appendSlice(b.allocator, s.dependencies.items) catch @panic("oom");
        }
    }
    if (missing.items.len > 0) std.process.fatal("these steps run a rendered check that test-rendered does not run:{s}\nadd each to test-rendered, or to rendered_exceptions in enginex-build/test.zig with the reason", .{missing.items});
}

/// With `-Doffscreen`, every lockstep run of a check and every run of the editor (`--editor`, which a
/// script or the editor check drives in a check) draws with no window. The other real-time runs
/// (no `--lockstep`) keep their window.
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
        if (lockstep or editor) r.addArg("--offscreen");
    }
    for (step.dependencies.items) |d| offscreenVisit(b, d, seen);
}

/// With `-Dverbosity=info` or `debug`, every run step (games, test binaries and scripts) gets `ENGINEX_VERBOSITY`,
/// unless the step sets it itself because it needs a level.
fn verbosityChecks(b: *std.Build, level: log.Level) void {
    if (level == .@"error") return;
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    for (b.top_level_steps.values()) |tls| verbosityVisit(b, &tls.step, &seen, level);
}

fn verbosityVisit(b: *std.Build, step: *std.Build.Step, seen: *std.AutoHashMapUnmanaged(*std.Build.Step, void), level: log.Level) void {
    if ((seen.getOrPut(b.allocator, step) catch @panic("oom")).found_existing) return;
    if (step.cast(std.Build.Step.Run)) |r| {
        const set = if (r.environ_map) |m| m.get(log.env_name) != null else false;
        if (!set) r.setEnvironmentVariable(log.env_name, @tagName(level));
    }
    for (step.dependencies.items) |d| verbosityVisit(b, d, seen, level);
}

fn addChecks3dRuns(b: *std.Build, o: struct {
    exe: *std.Build.Step.Compile,
    check: checks3d_manifest.Check,
    cwd: std.Build.LazyPath,
    verbosity: log.Level,
    into: []const *std.Build.Step,
}) void {
    var prev: ?*std.Build.Step = null;
    for (o.check.runs) |run| {
        const r = b.addRunArtifact(o.exe);
        r.setCwd(o.cwd);
        r.addArgs(&.{ b.fmt("--check={s}", .{o.check.name}), b.fmt("--run={s}", .{run.name}) });
        r.addArg(if (o.check.kind == .editor) "--editor" else "--lockstep");
        r.addArgs(o.check.args);
        r.has_side_effects = true;
        r.expectExitCode(if (run.fails) 1 else 0);
        if (run.fails) {
            r.setEnvironmentVariable(log.env_name, "debug");
            if (o.verbosity != .debug) r.expectStdErrMatch("XFAIL");
        }
        if (prev) |p| r.step.dependOn(p);
        prev = &r.step;
        for (o.into) |s| s.dependOn(&r.step);
    }
}

fn limitWindowedRunsToOneAtATime(b: *std.Build) void {
    const total = std.process.totalSystemMemory() catch return;
    const exclusive_rss_claim = std.mem.alignForward(u64, total / 2 + 1, 256);
    var seen: std.AutoHashMapUnmanaged(*std.Build.Step, void) = .empty;
    for (b.top_level_steps.values()) |tls| serializeVisit(b, &tls.step, &seen, exclusive_rss_claim);
}

fn serializeVisit(b: *std.Build, step: *std.Build.Step, seen: *std.AutoHashMapUnmanaged(*std.Build.Step, void), claim: u64) void {
    if ((seen.getOrPut(b.allocator, step) catch @panic("oom")).found_existing) return;
    if (step.cast(std.Build.Step.Run)) |r| {
        var windowed = r.argv.items.len > 0 and switch (r.argv.items[0]) {
            .artifact => |a| a.artifact.kind == .exe,
            else => false,
        };
        for (r.argv.items) |a| switch (a) {
            .bytes => |s| if (std.mem.eql(u8, s, "--headless") or std.mem.eql(u8, s, "--offscreen")) {
                windowed = false;
            },
            else => {},
        };
        if (windowed) step.max_rss = claim;
    }
    for (step.dependencies.items) |d| serializeVisit(b, d, seen, claim);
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

/// What the steps need from `build.zig`: the options it read, the engine and every example it built.
pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    eng: *game_build.Enginex,
    editor: bool,
    offscreen: bool,
    verbosity: log.Level,
    engine_opts: game_build.EngineOptions,
    engine: *std.Build.Module,
    courier: game_build.Game,
    courier_check: game_build.Game,
    boids: game_build.Game,
    nav2d: game_build.Game,
    nav2d_check: game_build.Game,
    steering2d: game_build.Game,
    steering2d_check: game_build.Game,
    physics3d: game_build.Game,
    lights2d: game_build.Game,
    lights2d_check: game_build.Game,
    mesh2d: game_build.Game,
    mesh2d_check: game_build.Game,
    sprite2d: game_build.Game,
    sprite2d_check: game_build.Game,
    skel2d: game_build.Game,
    skel2d_check: game_build.Game,
    tiles2d: game_build.Game,
    tiles2d_check: game_build.Game,
    hud: game_build.Game,
    hud_check: game_build.Game,
    culling2d: game_build.Game,
    culling2d_check: game_build.Game,
    particles2d: game_build.Game,
    particles2d_check: game_build.Game,
    split_demo: game_build.Game,
    hero3d: game_build.Game,
    checks3d: game_build.Game,
    anim3d: game_build.Game,
    bench_compare: *std.Build.Step.Compile,
    cli: *std.Build.Step.Compile,
};

/// Adds the test steps. Call it after every other step exists: `-Doffscreen` rewrites the runs of all of them.
pub fn add(b: *std.Build, o: Options) void {
    const target = o.target;
    const optimize = o.optimize;
    const eng = o.eng;
    const opt_editor = o.editor;
    const opt_offscreen = o.offscreen;
    const opt_verbosity = o.verbosity;
    const engine_opts = o.engine_opts;
    const engine_mod = o.engine;
    const courier = o.courier;
    const exe = o.courier_check.exe;
    const compare = o.bench_compare;
    const cli = o.cli;
    const boids = o.boids;
    const nav2d_demo = o.nav2d;
    const steer_demo = o.steering2d;
    const p3_demo = o.physics3d;
    const lights2d = o.lights2d;
    const mesh2d = o.mesh2d;
    const sprite2d = o.sprite2d;
    const skel2d = o.skel2d;
    const tiles2d = o.tiles2d;
    const hud = o.hud;
    const culling2d = o.culling2d;
    const particles2d = o.particles2d;
    const split_demo = o.split_demo;
    const hero3d = o.hero3d;
    const checks3d = o.checks3d;
    const anim3d = o.anim3d;

    const path_scan = b.addExecutable(.{ .name = "release-paths-scan", .root_module = b.createModule(.{
        .root_source_file = b.path("enginex-build/release_paths_scan.zig"),
        .target = b.graph.host,
        .optimize = .safe,
        .link_libc = true,
    }) });
    const pixel_probe_mod = b.createModule(.{
        .root_source_file = b.path("enginex-build/pixel_probe.zig"),
        .target = b.graph.host,
        .optimize = .safe,
        .link_libc = true,
    });
    pixel_probe_mod.addIncludePath(b.path("third_party"));
    pixel_probe_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    const pixel_probe = b.addExecutable(.{ .name = "pixel-probe", .root_module = pixel_probe_mod });
    const scan_cross = optimize != .debug and !(eng.editor orelse false);

    // Compile the whole engine, the games and the engine unit tests for other operating systems
    // and CPUs, without running them. Windows links fully with Direct3D 11. Linux stops at objects
    // because linking needs the X11, GL, Vulkan, Xcursor and ALSA libraries of a Linux sysroot, and
    // is built twice: with Vulkan, its default, and with GL. These checks ignore `-Dbackend`.
    const check_cross = b.step("check-cross", "Compile engine, games and tests for Windows and Linux targets, Linux with Vulkan and with GL");
    const cross_builds = [_]struct { triple: []const u8, backend: game_build.Backend }{
        .{ .triple = "x86_64-windows-gnu", .backend = .d3d11 },
        .{ .triple = "x86_64-linux-gnu", .backend = .vulkan },
        .{ .triple = "x86_64-linux-gnu", .backend = .gl },
        .{ .triple = "aarch64-linux-gnu", .backend = .vulkan },
        .{ .triple = "aarch64-linux-gnu", .backend = .gl },
    };
    for (cross_builds) |cb| {
        const triple = b.fmt("{s}_{s}", .{ cb.triple, @tagName(cb.backend) });
        const query = std.Target.Query.parse(.{ .arch_os_abi = cb.triple }) catch |err| @panic(@errorName(err));
        const t = b.resolveTargetQuery(query);
        const linux = t.result.os.tag == .linux;
        const checked = [_]Example{ examples.courier, examples.boids, examples.steering2d, examples.nav2d, examples.hero3d, examples.checks3d, examples.anim3d, examples.physics3d, examples.lights2d, examples.mesh2d, examples.culling2d, examples.particles2d, examples.sprite2d, examples.skel2d, examples.tiles2d, examples.hud };
        for (checked) |ex| {
            for ([_][]const u8{ "main.zig", "check_main.zig" }) |root_file| {
                if (!ex.check and std.mem.eql(u8, root_file, "check_main.zig")) continue;
                const name = b.fmt("{s}_{s}{s}", .{ ex.name, if (std.mem.eql(u8, root_file, "main.zig")) "" else "check_", triple });
                const opts: game_build.GameOptions = .{
                    .name = name,
                    .root_source_file = b.path(b.fmt("{s}/{s}", .{ ex.root orelse b.fmt("examples/{s}", .{ex.dir}), root_file })),
                    .target = t,
                    .optimize = optimize,
                    .backend = cb.backend,
                    .profile = ex.profile,
                    .standard_steps = false,
                    .assets = if (ex.assets) b.path(ex.assets_dir orelse b.fmt("examples/{s}/assets", .{ex.dir})) else null,
                    .project_dir = b.path(ex.root orelse b.fmt("examples/{s}", .{ex.dir})),
                    .sheets = ex.sheets,
                };
                if (linux) {
                    const made = eng.addGameObject(opts);
                    for (ex.shaders) |sh| made.module.addImport(b.fmt("shd_{s}", .{sh.name}), eng.shaderModule(.{ .engine = made.engine, .name = sh.name, .source = sh.source }));
                    const obj = made.obj;
                    check_cross.dependOn(&obj.step);
                    check_cross.dependOn(addGeneratedCheck(b, obj, made.sheet_runs));
                    if (scan_cross) check_cross.dependOn(addPathScan(b, path_scan, obj));
                } else {
                    const made = eng.addGame(opts);
                    for (ex.shaders) |sh| made.addShader(sh);
                    const win = made.exe;
                    check_cross.dependOn(&win.step);
                    check_cross.dependOn(addGeneratedCheck(b, win, made.sheet_runs));
                    if (scan_cross) check_cross.dependOn(addPathScan(b, path_scan, win));
                }
            }
        }
        // The engine's unit tests, with every profile.
        for ([_]Profile{ .@"2d", .@"3d" }) |profile| {
            const eo: game_build.EngineOptions = .{ .target = t, .optimize = optimize, .profile = profile, .link = !linux, .smaa = profile == .@"3d", .backend = cb.backend };
            const tst = b.addTest(.{
                .root_module = eng.addEngine(eo),
                .name = b.fmt("enginex_test_{s}_{s}", .{ @tagName(profile), triple }),
                .emit_object = linux,
            });
            check_cross.dependOn(&tst.step);
        }
    }

    // What a Linux build links follows the backend: Vulkan without `-Dbackend`, and `-Dbackend=gl` or
    // `-Dbackend=vulkan` as given. `check-backend` runs this for the option as the command line sets
    // it; `check-cross` adds the two backends by name.
    const check_backend = b.step("check-backend", "Check that a Linux build links Vulkan by default and GL with -Dbackend=gl");
    const linux_x64 = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = "x86_64-linux-gnu" }) catch |err| @panic(@errorName(err)));
    const want_backend = eng.backend orelse game_build.Backend.vulkan;
    check_backend.dependOn(addBackendLinkCheck(eng, linux_x64, optimize, null, want_backend));
    check_cross.dependOn(check_backend);
    for ([_]game_build.Backend{ .vulkan, .gl }) |named| {
        check_cross.dependOn(addBackendLinkCheck(eng, linux_x64, optimize, named, named));
    }

    // The C half of the Linux check: sokol's C sources need the X11, Xi, Xcursor, GL and
    // PulseAudio headers of a Linux sysroot, so this step only passes on a host that has them.
    const check_cross_c = b.step("check-cross-c", "Compile sokol's C sources for Linux (needs X11, GL, PulseAudio headers)");
    // Linux is built for Vulkan (SOKOL_VULKAN) and for GL. With -Dbackend=vulkan the Windows source is
    // built for Vulkan too, when the Vulkan headers are on the search path (they are plain C headers).
    const CrossC = struct { triple: []const u8, vulkan: bool };
    const cross_c_builds = [_]CrossC{
        .{ .triple = "x86_64-linux-gnu", .vulkan = true },
        .{ .triple = "x86_64-linux-gnu", .vulkan = false },
        .{ .triple = "aarch64-linux-gnu", .vulkan = true },
        .{ .triple = "aarch64-linux-gnu", .vulkan = false },
        .{ .triple = "x86_64-windows-gnu", .vulkan = true },
    };
    for (cross_c_builds) |cc| {
        if (std.mem.endsWith(u8, cc.triple, "windows-gnu") and eng.backend != .vulkan) continue;
        const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = cc.triple }) catch |err| @panic(@errorName(err)));
        const dep = b.dependency("sokol", .{ .target = t, .optimize = optimize, .vulkan = cc.vulkan, .dont_link_system_libs = true, .with_sokol_imgui = opt_editor });
        if (opt_editor) dep.artifact("sokol_clib").root_module.addIncludePath(b.dependency("cimgui", .{ .target = t, .optimize = optimize }).path("src-docking"));
        check_cross_c.dependOn(&dep.artifact("sokol_clib").step);
    }

    // The profile=false build must keep compiling.
    const noprof = addExample(.{ .eng = eng, .ex = examples.courier, .target = target, .optimize = optimize, .name = "courier_noprofile", .profiler = false });
    const check_noprofile = b.step("check-noprofile", "Compile the game with -Dprofiler=false");
    check_noprofile.dependOn(&noprof.exe.step);

    // Regression tier: the autopilot plays Chapter I headless and exits non-zero on a stuck step.
    const test_step = b.step("test", "Headless autopilot and mechanics probes, plus engine unit tests");
    const unit = b.addTest(.{ .root_module = engine_mod });
    test_step.dependOn(&b.addRunArtifact(unit).step);

    const sheetpack_test_mod = b.createModule(.{ .root_source_file = b.path("enginex-build/sheetpack.zig"), .target = b.graph.host, .optimize = .safe, .link_libc = true });
    sheetpack_test_mod.addIncludePath(b.path("third_party"));
    sheetpack_test_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = sheetpack_test_mod })).step);

    const unit_smaa_scan = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("enginex-build/smaa_scan.zig"), .target = target, .optimize = optimize }) });
    test_step.dependOn(&b.addRunArtifact(unit_smaa_scan).step);
    const unit_unknown_names = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("enginex-build/unknown_names.zig"), .target = target, .optimize = optimize }) });
    test_step.dependOn(&b.addRunArtifact(unit_unknown_names).step);
    const test_ecs = b.step("test-ecs", "Only the ECS tests");
    test_ecs.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"ecs:"} })).step);
    const test_ui = b.step("test-ui", "Only the UI tests (anchors, element sizes, draw order, pause, scene files)");
    test_ui.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"ui:"} })).step);
    const test_audio = b.step("test-audio", "Only the audio tests (voices, effect chains on voices and buses, AudioSource in scenes)");
    test_audio.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"audio:"} })).step);

    // The 2D profile leaves out the 3D renderer, 3D physics, Jolt and cgltf; its tests must pass without them.
    var two_d_opts = engine_opts;
    two_d_opts.profile = .@"2d";
    two_d_opts.smaa = false;
    const engine_2d = eng.addEngine(two_d_opts);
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
        .root_source_file = b.path("enginex-build/builtin_twice.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "enginex", .module = engine_2d }},
    }) });
    builtin_twice.expect_errors = .{ .contains = "scene: Transform2D is a built-in component that enginex registers for every game; remove it from the game's components" };
    test_2d.dependOn(&builtin_twice.step);
    const set_cycle = b.addExecutable(.{ .name = "set_cycle", .root_module = b.createModule(.{
        .root_source_file = b.path("enginex-build/set_cycle.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "enginex", .module = engine_2d }},
    }) });
    const set_cycle_run = b.addRunArtifact(set_cycle);
    set_cycle_run.expectExitCode(7);
    set_cycle_run.expectStdErrMatch("'physics.step' (set .physics) must run before 'camera.follow' (set .camera) and after it");
    test_2d.dependOn(&set_cycle_run.step);
    var two_d_smaa_opts = two_d_opts;
    two_d_smaa_opts.smaa = true;
    const unit_2d_smaa = b.addTest(.{ .root_module = eng.addEngine(two_d_smaa_opts), .name = "enginex_test_2d_smaa" });
    const run_2d_smaa = b.addRunArtifact(unit_2d_smaa);
    run_2d_smaa.step.dependOn(&run_2d.step);
    test_2d.dependOn(&run_2d_smaa.step);

    const test_gfx = b.step("test-render", "Only the render graph, material and shader reflection tests");
    const test_render_run = b.addTest(.{ .root_module = engine_mod, .filters = &.{ "reflect:", "material:", "writer:", "rendergraph", "hot:", "shdc:" } });
    test_gfx.dependOn(&b.addRunArtifact(test_render_run).step);
    var game_shader_opts = engine_opts;
    game_shader_opts.profile = .@"2d";
    game_shader_opts.smaa = false;
    game_shader_opts.project_dir = b.path("checks/game_shader");
    const game_shader_engine = eng.addEngine(game_shader_opts);
    const game_shader = b.addRunArtifact(b.addTest(.{ .name = "game_shader_tests", .root_module = b.createModule(.{
        .root_source_file = b.path("checks/game_shader/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "enginex", .module = game_shader_engine },
            .{ .name = "shd_tinted", .module = eng.shaderModule(.{ .engine = game_shader_engine, .name = "tinted", .source = "checks/game_shader/shaders/tinted.glsl" }) },
            .{ .name = "shd_lens", .module = eng.shaderModule(.{ .engine = game_shader_engine, .name = "lens", .source = "checks/game_shader/shaders/lens.glsl" }) },
        },
    }) }));
    test_gfx.dependOn(&game_shader.step);
    test_step.dependOn(&game_shader.step);
    var mesh_shader_opts = engine_opts;
    mesh_shader_opts.profile = .@"3d";
    mesh_shader_opts.project_dir = b.path("checks/mesh_shader");
    const mesh_shader_engine = eng.addEngine(mesh_shader_opts);
    const mesh_shader = b.addRunArtifact(b.addTest(.{ .name = "mesh_shader_tests", .root_module = b.createModule(.{
        .root_source_file = b.path("checks/mesh_shader/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "enginex", .module = mesh_shader_engine },
            .{ .name = "shd_ripple", .module = eng.shaderModule(.{ .engine = mesh_shader_engine, .name = "ripple", .source = "checks/mesh_shader/shaders/ripple.glsl" }) },
        },
    }) }));
    test_gfx.dependOn(&mesh_shader.step);
    test_step.dependOn(&mesh_shader.step);
    const ship_files = eng.addGame(.{
        .name = "ship-files",
        .root_source_file = b.path("checks/ship_files/main.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .profile = .@"2d",
        .smaa = false,
        .standard_steps = false,
        .project_dir = b.path("checks/ship_files"),
        .data_extensions = &.{".note"},
    });
    const test_ship_files = b.step("test-ship-files", "A ReleaseFast game plays the sheet and the timeline of its project folder");
    test_ship_files.dependOn(ship_files.test_step);
    test_step.dependOn(test_ship_files);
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
    const test_sheet_panel = b.step("test-sheet-panel", "Only the Sprite Sheet panel tests (a sheet made, its clips edited and previewed, and a sprite's region picked through the panel, no window)");
    if (opt_editor) test_sheet_panel.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"sheet editor:"} })).step);
    const test_bonemap_editor = b.step("test-bonemap-editor", "Only the Bone Map panel tests (roles mapped through the panel, saved, baked again and previewed, no window)");
    if (opt_editor) test_bonemap_editor.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"bonemap editor:"} })).step);
    const test_project = b.step("test-project", "Only the project settings tests (the project.zon format, a game that reads it, the Project Settings panel)");
    test_project.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"project:"} })).step);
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

    const flag_check = b.addRunArtifact(courier.exe);
    flag_check.setCwd(b.path("."));
    flag_check.addArgs(&.{ "--headless", "--no-such-flag" });
    flag_check.expectExitCode(2);
    flag_check.expectStdErrMatch("unknown flag --no-such-flag");
    test_step.dependOn(&flag_check.step);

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
    if (eng.profiler) {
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
    const test_lights2d = b.step("test-lights2d", "Rendered check of soft 2D lights (window and GPU)");
    {
        const r = b.addRunArtifact(o.lights2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_lights2d.dependOn(&r.step);
    }

    // 2D meshes (examples/mesh2d): `test-mesh2d` needs a window and a GPU. It draws test sprites and a few of
    // Courier's art files as quads, as meshes of the same rectangle, as trimmed meshes and as components, lit and
    // unlit, and compares the screenshots byte for byte.
    const test_mesh2d = b.step("test-mesh2d", "Rendered check of 2D meshes (window and GPU)");
    {
        const r = b.addRunArtifact(o.mesh2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_mesh2d.dependOn(&r.step);
    }

    const test_sprite2d = b.step("test-sprite2d", "Rendered check of the built-in sprites and lights, and of the view policy: each aspect policy in a window of another shape and integer scale in a window that is not a multiple of the base (window and GPU)");
    {
        var prev: ?*std.Build.Step = null;
        for ([_][]const u8{ "", "--view=keep", "--view=expand", "--view=keep_integer", "--view=expand_integer" }) |view| {
            const r = b.addRunArtifact(o.sprite2d_check.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--check", "--lockstep" });
            if (view.len > 0) r.addArg(view);
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev) |p| r.step.dependOn(p);
            prev = &r.step;
            test_sprite2d.dependOn(&r.step);
        }
    }

    const tiles2d_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/tiles2d/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{ .{ .name = "enginex", .module = tiles2d.engine }, .{ .name = "game_files", .module = tiles2d.module.import_table.get("game_files").? } },
    }) });
    const tiles2d_tests_run = b.addRunArtifact(tiles2d_tests);
    tiles2d_tests_run.setCwd(b.path("."));
    test_step.dependOn(&tiles2d_tests_run.step);
    const test_tiles2d = b.step("test-tiles2d", "Rendered check of tile maps: every cell shows its tile of the atlas, a zoomed view records only the cells it sees, painted cells, draw order with sprites, and the lit and plain paths (window and GPU)");
    {
        const r = b.addRunArtifact(o.tiles2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_tiles2d.dependOn(&r.step);
    }
    const test_tiles2d_editor = b.step("test-tiles2d-editor", "Editor check of the keyboard during Play on tiles2d: the running game gets the keys and no tool or keyboard focus of the editor changes, a click outside the Game view gives the keys to the editor and a click in it gives them back, and after Stop the tool keys work and G with a typed number moves the selection (window and GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(o.tiles2d_check.exe);
        r.setCwd(b.path("."));
        r.addArg("--editor");
        r.has_side_effects = true;
        r.expectExitCode(0);
        r.step.dependOn(test_tiles2d);
        test_tiles2d_editor.dependOn(&r.step);
    }

    const hud_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/hud/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{ .{ .name = "enginex", .module = hud.engine }, .{ .name = "game_files", .module = hud.module.import_table.get("game_files").? } },
    }) });
    const hud_tests_run = b.addRunArtifact(hud_tests);
    hud_tests_run.setCwd(b.path("."));
    test_step.dependOn(&hud_tests_run.step);
    const test_hud = b.step("test-hud", "Rendered check of the UI at three window sizes: with fractional and integer scale, anchored panels and a nested one cover their rectangles, labels sit in their text boxes at their alignment, an image, a nine-slice panel and a border; and a menu of buttons in the colours of their states, a row with a filling child, a grid and a wrapped label (window and GPU)");
    {
        var prev: ?*std.Build.Step = null;
        for ([_][]const u8{ "anchors", "menu" }) |scene| {
            for ([_][]const u8{ "base", "tall", "large" }) |size| {
                for ([_][]const u8{ "fractional", "integer" }) |scale| {
                    if (std.mem.eql(u8, scene, "menu") and std.mem.eql(u8, scale, "integer")) continue;
                    const r = b.addRunArtifact(o.hud_check.exe);
                    r.setCwd(b.path("."));
                    r.addArgs(&.{ "--check", "--lockstep", b.fmt("--scene={s}", .{scene}), b.fmt("--window={s}", .{size}), b.fmt("--view-scale={s}", .{scale}) });
                    r.has_side_effects = true;
                    r.expectExitCode(0);
                    if (prev) |p| r.step.dependOn(p);
                    prev = &r.step;
                    test_hud.dependOn(&r.step);
                }
            }
        }
    }

    const test_sprite2d_editor = b.step("test-sprite2d-editor", "Editor checks on sprite2d: a prefab tab over a scene of animated sprites shows one frame of each in its context preview, and the Game view frames the game and reads a click as the game's own window of the same size does, under each aspect policy, and the Unlit switch shows the Scene view of a dark lit scene at its texture colours and leaves the Game view alone (window and GPU)");
    if (opt_editor) {
        var prev = test_sprite2d;
        for ([_][]const u8{ "", "--editor-view=keep", "--editor-view=expand", "--editor-unlit" }) |view| {
            const r = b.addRunArtifact(o.sprite2d_check.exe);
            r.setCwd(b.path("."));
            r.addArg("--editor");
            if (view.len > 0) r.addArg(view);
            r.has_side_effects = true;
            r.expectExitCode(0);
            r.step.dependOn(prev);
            prev = &r.step;
            test_sprite2d_editor.dependOn(&r.step);
        }
    }

    const test_courier_editor = b.step("test-courier-editor", "Open Courier in the editor: the Scene and Game views drawn in one frame show the soft 2D shadows each shows alone, and the scripted session makes its edits and takes its pictures to the end (needs a window and a GPU)");
    if (opt_editor) {
        var prev: ?*std.Build.Step = null;
        for ([_][]const u8{ "--editor-shadow-check", "--editor-shots=zig-out/courier_editor_session" }) |session| {
            const r = b.addRunArtifact(o.courier_check.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--editor", session });
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev) |p| r.step.dependOn(p);
            prev = &r.step;
            test_courier_editor.dependOn(&r.step);
        }
    }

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
        const r = b.addRunArtifact(o.skel2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_skel2d_render.dependOn(&r.step);
    }

    const test_mesh2d_smaa = b.step("test-mesh2d-smaa", "Rendered check of SMAA in a 2D game (window and GPU)");
    {
        const r = b.addRunArtifact(o.mesh2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--smaa-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_mesh2d_smaa.dependOn(&r.step);
    }

    const test_mesh2d_aa_add = b.step("test-mesh2d-aa-add", "Rendered check of Add to graph for FXAA and SMAA (window and GPU)");
    {
        const r = b.addRunArtifact(o.mesh2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--aa-add-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_mesh2d_aa_add.dependOn(&r.step);
    }

    // Canvas culling (examples/culling2d): `test-culling2d` needs a window and a GPU. It draws a big world through one
    // camera, a zoomed camera and two cameras side by side, with and without culling, and compares the screenshots byte
    // for byte.
    const test_culling2d = b.step("test-culling2d", "Rendered check of 2D culling (window and GPU)");
    {
        const r = b.addRunArtifact(o.culling2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_culling2d.dependOn(&r.step);
    }

    // 2D particles (examples/particles2d): `test-particles2d` needs a window and a GPU. It checks bursts against the CPU
    // reference, the frame of a sprite sheet by age, blending and draw order, off-screen emitters, lights, and series of
    // frames of a fountain that starts, moves and stops. The second run takes the burst again and compares it byte for byte.
    const test_particles2d = b.step("test-particles2d", "Rendered check of 2D GPU particles (window and GPU)");
    {
        var prev_p2d: ?*std.Build.Step = null;
        for ([_][]const u8{ "--check", "--repeat" }) |flag| {
            const r = b.addRunArtifact(o.particles2d_check.exe);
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

    {
        const r = b.addRunArtifact(sprite2d.exe);
        r.setCwd(b.path("."));
        r.addArg("--scene-check=src/testdata/scenes/unread.scene");
        r.expectExitCode(1);
        r.expectStdErrMatch("src/testdata/scenes/unread.scene:8:18: error: unknown component .Gone");
        test_step.dependOn(&r.step);
    }

    const check_scenes = b.step("check-scenes", "Every .scene file under examples/ and checks/ is what --scene-fmt writes; lists the ones that are not");
    {
        const r = b.addSystemCommand(&.{"sh"});
        r.addFileArg(b.path("tools/scene-check.sh"));
        r.setCwd(b.path("."));
        for ([_]struct { []const u8, *std.Build.Step.Compile }{
            .{ "examples/courier", courier.exe },
            .{ "examples/hero3d", hero3d.exe },
            .{ "examples/anim3d", anim3d.exe },
            .{ "examples/nav2d", nav2d_demo.exe },
            .{ "examples/steering2d", steer_demo.exe },
            .{ "examples/sprite2d", sprite2d.exe },
            .{ "examples/skel2d", skel2d.exe },
            .{ "examples/tiles2d", tiles2d.exe },
            .{ "examples/hud", hud.exe },
            .{ "checks/3d", checks3d.exe },
            .{ "checks/ship_files", ship_files.exe },
        }) |pair| {
            r.addArg(pair[0]);
            r.addArtifactArg(pair[1]);
        }
        r.has_side_effects = true;
        r.expectExitCode(0);
        check_scenes.dependOn(&r.step);
        test_step.dependOn(&r.step);
    }

    const check_graphs = b.step("check-graphs", "Every render graph under examples/, checks/, docs/ and tools/ is what --graph-fmt writes; lists the ones that are not");
    {
        const r = b.addSystemCommand(&.{"sh"});
        r.addFileArg(b.path("tools/graph-check.sh"));
        r.setCwd(b.path("."));
        r.addArtifactArg(courier.exe);
        r.addArtifactArg(hero3d.exe);
        r.has_side_effects = true;
        r.expectExitCode(0);
        check_graphs.dependOn(&r.step);
        test_step.dependOn(&r.step);
    }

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

    const test_nav2d = b.step("test-nav2d", "Headless check of nav2d: every agent reaches the target around the walls with the door open, closed and cycling, 0 and 4 workers give one state, and the committed mesh is a fresh bake of the scene");
    var nav2d_prev: ?*std.Build.Step = null;
    const nav2d_runs = [_]struct { door: []const u8, state: []const u8 }{
        .{ .door = "open", .state = "0x6a77ad0cb9371940" },
        .{ .door = "closed", .state = "0xa36b726401d3e026" },
        .{ .door = "cycle", .state = "0xf3cf3f66385c12b7" },
    };
    for (nav2d_runs) |run| {
        for ([_]u32{ 0, 4 }) |workers| {
            const r = b.addRunArtifact(o.nav2d_check.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--headless", "--check", b.fmt("--door={s}", .{run.door}), b.fmt("--workers={d}", .{workers}), b.fmt("--expect-state={s}", .{run.state}) });
            r.setEnvironmentVariable(log.env_name, "info");
            r.expectStdErrMatch(b.fmt("ecs: {d} worker threads (--workers)", .{workers}));
            r.expectExitCode(0);
            r.has_side_effects = true;
            if (nav2d_prev) |prev| r.step.dependOn(prev);
            nav2d_prev = &r.step;
            test_nav2d.dependOn(&r.step);
        }
    }
    {
        const r = b.addRunArtifact(o.nav2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--nav-check" });
        r.expectExitCode(0);
        r.has_side_effects = true;
        test_nav2d.dependOn(&r.step);
        test_step.dependOn(&r.step);
    }
    const test_nav2d_editor = b.step("test-nav2d-editor", "Editor check of 2D navigation on nav2d: bake, stale note, overlay, agent path (window and GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(o.nav2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--editor", "--editor-nav-check" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_nav2d_editor.dependOn(&r.step);
    }

    //   zig build steering2d -- [--count=N] [--workers=N] [--debug-draw] [--shot=/abs/file.png]
    //   zig build test-steering2d                         headless check, 0 and 4 workers must print the same state
    const test_steer2d = b.step("test-steering2d", "Headless check of the steering example with 0 and 4 workers");
    var steer_prev: ?*std.Build.Step = null;
    for ([_][]const u8{ "--workers=0", "--workers=4" }) |workers| {
        const r = b.addRunArtifact(o.steering2d_check.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--headless", "--check", workers, "--expect-state=0x75d4c8c77bc7a0a2" });
        r.expectExitCode(0);
        r.has_side_effects = true;
        if (steer_prev) |prev| r.step.dependOn(prev);
        steer_prev = &r.step;
        test_steer2d.dependOn(&r.step);
    }
    test_step.dependOn(test_steer2d);
    // The demo runs in `zig build test` and must print the same trace for any worker count.
    const p3_check = b.addRunArtifact(p3_demo.exe);
    p3_check.setCwd(b.path("."));
    p3_check.addArgs(&.{ "--ticks=900", "--every=300" });
    p3_check.expectExitCode(0);
    test_step.dependOn(&p3_check.step);

    // Headless self check: the scene, the animation and the frame extraction, through the example.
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

    // Needs a window and a GPU.
    const test_hero3d_editor_nav = b.step("test-hero3d-editor-nav", "Editor check of hero3d: the collision grid of Project Settings, and navigation: bake, overlay, agent path (window and GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--editor", "--editor-nav-check" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_editor_nav.dependOn(&r.step);
    }

    const test_hero3d_editor_preview = b.step("test-hero3d-editor-preview", "Editor check of the camera preview on hero3d: with Preview on the Scene view shows the picture of the picked camera, which for the orbit camera is the Game view's picture, and with Preview off the editor camera's again (window and GPU)");
    if (opt_editor) {
        const r = b.addRunArtifact(hero3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--editor", "--editor-preview-check" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_editor_preview.dependOn(&r.step);
    }

    const test_checks3d = b.step("test-checks3d", "Every rendered check of checks/3d (window and GPU)");
    const test_checks3d_editor = b.step("test-checks3d-editor", "The editor checks of checks/3d (window and GPU)");
    for (checks3d_manifest.checks) |c| {
        if (c.bench != .none) continue;
        const step = b.step(b.fmt("test-checks3d-{s}", .{c.name}), c.about);
        if (c.kind == .editor and !opt_editor) continue;
        addChecks3dRuns(b, .{ .exe = checks3d.exe, .check = c, .cwd = b.path("."), .verbosity = opt_verbosity, .into = &.{ step, if (c.kind == .editor) test_checks3d_editor else test_checks3d } });
    }
    const test_determinism = b.step("test-determinism", "Two lockstep runs of each checks3d entry marked .determinism save byte-identical shots (window and GPU)");
    {
        const same_shots = b.addSystemCommand(&.{"sh"});
        same_shots.addFileArg(b.path("tools/determinism-test.sh"));
        same_shots.has_side_effects = true;
        same_shots.expectExitCode(0);
        for (0..2) |_| {
            const dir = b.addTempFiles().getDirectory();
            same_shots.addDirectoryArg(dir);
            for (checks3d_manifest.checks) |c| {
                if (c.determinism) addChecks3dRuns(b, .{ .exe = checks3d.exe, .check = c, .cwd = dir, .verbosity = opt_verbosity, .into = &.{&same_shots.step} });
            }
        }
        test_determinism.dependOn(&same_shots.step);
    }
    const opt_check = b.option([]const u8, "check", "The checks3d entry that bench-checks3d runs. Default: none, bench-checks3d fails without it");
    const bench_checks3d = b.step("bench-checks3d", "Benchmark one checks3d entry: -Dcheck=<name>, an entry of checks/3d/manifest.zig with a .bench kind");
    var bench_found = false;
    for (checks3d_manifest.checks) |c| {
        if (c.bench == .none or opt_check == null or !std.mem.eql(u8, c.name, opt_check.?)) continue;
        var prev: ?*std.Build.Step = null;
        for (c.runs) |run| {
            const r = b.addRunArtifact(checks3d.exe);
            r.setCwd(b.path("."));
            r.addArgs(&.{ b.fmt("--check={s}", .{c.name}), b.fmt("--run={s}", .{run.name}) });
            if (c.bench == .rendered) r.addArgs(&.{ b.fmt("--bench=zig-out/bench/{s}-{s}.json", .{ c.name, run.name }), "--no-vsync", "--unthrottled" });
            r.addArgs(c.args);
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev) |p| r.step.dependOn(p);
            prev = &r.step;
            bench_checks3d.dependOn(&r.step);
        }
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
    for (examples.checks3d.shaders) |sh| checks3d_tests.root_module.addImport(b.fmt("shd_{s}", .{sh.name}), eng.shaderModule(.{ .engine = checks3d.engine, .name = sh.name, .source = sh.source }));
    const checks3d_tests_run = b.addRunArtifact(checks3d_tests);
    checks3d_tests_run.setCwd(b.path("."));
    test_step.dependOn(&checks3d_tests_run.step);
    b.step("test-checks3d-scenes", "Every checks3d scene loads and is in canonical form").dependOn(&checks3d_tests_run.step);
    const checks3d_anim_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("checks/3d/anim_test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = checks3d.engine }},
    }) });
    const checks3d_anim_run = b.addRunArtifact(checks3d_anim_tests);
    checks3d_anim_run.setCwd(b.path("."));
    test_step.dependOn(&checks3d_anim_run.step);
    b.step("test-checks3d-anim", "Headless checks of tweens, timelines, animation graphs, animation level of detail and joint attachments on a plain world").dependOn(&checks3d_anim_run.step);

    // anim3d (examples/anim3d): a rigged character driven by an animation graph.
    //   zig build anim3d -- [--shot=/abs/file.png] [--shot-tick=<n>] [--demo] [--editor]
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

    const test_anim3d_retarget = b.step("test-anim3d-retarget", "Rendered check of a walk retargeted from the mannequin character to the MakeHuman character (offscreen or window)");
    {
        const r = b.addRunArtifact(anim3d.exe);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--retarget-check", "--lockstep" });
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_anim3d_retarget.dependOn(&r.step);
    }

    const test_flags = b.step("test-flags", "Every example rejects an unknown flag with exit code 2");
    for ([_]*std.Build.Step.Compile{ split_demo.exe, lights2d.exe, mesh2d.exe, sprite2d.exe, culling2d.exe, particles2d.exe, boids.exe, steer_demo.exe, nav2d_demo.exe, skel2d.exe, tiles2d.exe, hud.exe, hero3d.exe, checks3d.exe, anim3d.exe }) |example_exe| {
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
        const out_dir = b.addSystemCommand(&.{ "mkdir", "-p", "zig-out" });
        out_dir.setCwd(b.path("."));
        out_dir.has_side_effects = true;
        const headless = b.addRunArtifact(o.courier_check.exe);
        headless.step.dependOn(&out_dir.step);
        headless.setCwd(b.path("."));
        headless.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--tick-hash=zig-out/courier-hash-headless.txt" });
        headless.has_side_effects = true;
        headless.expectExitCode(0);
        const drawn = b.addRunArtifact(o.courier_check.exe);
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
    const test_hero3d_render = b.step("test-hero3d-render", "Rendered check of hero3d: the drawn run gives the pinned hashes, and a real-time run loads (window and GPU)");
    {
        const live = b.addRunArtifact(hero3d.exe);
        live.setCwd(b.path("."));
        live.addArgs(&.{ "--frames=120", "--no-vsync" });
        live.has_side_effects = true;
        live.expectExitCode(0);
        if (!opt_offscreen) test_hero3d_render.dependOn(&live.step);
        b.step("test-hero3d-live", "Check of the loading frame and a real-time run of hero3d (window and GPU)").dependOn(&live.step);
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
            r.has_side_effects = true;
            r.expectExitCode(0);
            if (prev) |p| r.step.dependOn(p);
            prev = &r.step;
            test_hero3d_shadow_bias.dependOn(&r.step);
        }
    }

    const profile_dir = std.Build.LazyPath.cache_root.path(b, "test-init/profile_required");
    const profile_gen = b.addRunArtifact(cli);
    profile_gen.addArgs(&.{ "init", "--2d", "--force", "--engine-path" });
    profile_gen.addDirectoryArg(b.path("."));
    profile_gen.addDirectoryArg(profile_dir);
    if (opt_verbosity == .@"error") _ = profile_gen.captureStdOut(.{});
    profile_gen.has_side_effects = true;
    const profile_required = b.addSystemCommand(&.{"sh"});
    profile_required.addFileArg(b.path("tools/profile-required-test.sh"));
    profile_required.addArg(b.graph.zig_exe);
    profile_required.addDirectoryArg(profile_dir);
    profile_required.has_side_effects = true;
    profile_required.step.dependOn(&profile_gen.step);
    b.step("test-profile-required", "A game with no .profile stops with a message that names the choices").dependOn(&profile_required.step);
    test_step.dependOn(&profile_required.step);

    const init_release = std.Build.LazyPath.cache_root.path(b, "test-init/release");
    const init_archive = b.addSystemCommand(&.{"sh"});
    init_archive.addFileArg(b.path("tools/engine-archive.sh"));
    init_archive.addDirectoryArg(b.path("."));
    init_archive.addDirectoryArg(init_release);
    init_archive.has_side_effects = true;

    const test_init = b.step("test-init", "Generate a 2D and a 3D game, build, test, run them headless and check them in the editor, in its window and offscreen at 1920 by 1400 (needs a window and a GPU)");
    var prev: ?*std.Build.Step = null;
    const InitCase = struct { dim: []const u8, name: []const u8, graph: []const u8, unlit: bool = false };
    const init_cases = [_]InitCase{
        .{ .dim = "2d", .name = "init_2d", .graph = "init_2d" },
        .{ .dim = "3d", .name = "init_3d", .graph = "init_3d" },
        .{ .dim = "2d", .name = "init_2d_unlit", .graph = "init_2d_unlit", .unlit = true },
        .{ .dim = "2d", .name = "My-Game 2", .graph = "my_game_2" },
    };
    const game_backend = game_build.Backend.platformDefault(b.graph.host.result.os.tag);
    for (init_cases) |c| {
        const dim = c.dim;
        const name = c.name;
        const dir = std.Build.LazyPath.cache_root.path(b, b.fmt("test-init/{s}", .{name}));
        const gen = b.addRunArtifact(cli);
        gen.addArgs(&.{ "init", b.fmt("--{s}", .{dim}) });
        if (c.unlit) gen.addArg("--unlit");
        gen.addArgs(&.{ "--force", "--release-base" });
        gen.addDirectoryArg(init_release);
        gen.addDirectoryArg(dir);
        gen.setEnvironmentVariable("ENGINEX_ZIG", b.graph.zig_exe);
        if (opt_verbosity == .@"error") _ = gen.captureStdOut(.{});
        gen.has_side_effects = true;
        gen.step.dependOn(&init_archive.step);
        if (prev) |p| gen.step.dependOn(p);
        const pin = b.addSystemCommand(&.{"sh"});
        pin.addFileArg(b.path("tools/pin-test.sh"));
        pin.addDirectoryArg(b.path("."));
        pin.setCwd(dir);
        pin.has_side_effects = true;
        pin.step.dependOn(&gen.step);
        var last: *std.Build.Step = &pin.step;
        const budget = b.addSystemCommand(&.{"sh"});
        budget.addFileArg(b.path("tools/template-budget-test.sh"));
        budget.addArgs(&.{ "src/main.zig", "130" });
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
        const project_check = b.addSystemCommand(&.{"sh"});
        project_check.addFileArg(b.path("tools/init-project-test.sh"));
        project_check.addArg(b.fmt("./zig-out/bin/{s}", .{name}));
        project_check.setCwd(dir);
        project_check.has_side_effects = true;
        project_check.step.dependOn(last);
        last = &project_check.step;
        const canonical_check = b.addSystemCommand(&.{ b.fmt("./zig-out/bin/{s}", .{name}), b.fmt("--graph-check=src/{s}.zon", .{c.graph}) });
        canonical_check.setCwd(dir);
        canonical_check.has_side_effects = true;
        canonical_check.expectExitCode(0);
        canonical_check.step.dependOn(last);
        last = &canonical_check.step;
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
        if (game_backend == .metal or game_backend == .vulkan) {
            const offscreen_shot = b.addSystemCommand(&.{ b.fmt("./zig-out/bin/{s}", .{name}), "--offscreen", "--shots=shots-offscreen", "--shot-frames=1", "--res=320x180" });
            offscreen_shot.setCwd(dir);
            offscreen_shot.has_side_effects = true;
            offscreen_shot.expectExitCode(0);
            offscreen_shot.step.dependOn(last);
            last = &offscreen_shot.step;
            const offscreen_size = b.addRunArtifact(pixel_probe);
            offscreen_size.addArgs(&.{ "640x360", "shots-offscreen/frame_00001.png" });
            offscreen_size.setCwd(dir);
            offscreen_size.has_side_effects = true;
            offscreen_size.expectExitCode(0);
            offscreen_size.step.dependOn(last);
            last = &offscreen_size.step;
        }
        const editor_check = b.addSystemCommand(&.{"sh"});
        editor_check.addFileArg(b.path("tools/editor-cwd-test.sh"));
        editor_check.addArgs(&.{ b.fmt("./zig-out/bin/{s}", .{name}), "zig-out/bin", "src", ".enginex/editor-check/scene.png", "--editor" });
        editor_check.setCwd(dir);
        editor_check.setEnvironmentVariable("ENGINEX_EDITOR_CHECK", "1");
        editor_check.has_side_effects = true;
        editor_check.expectExitCode(0);
        editor_check.step.dependOn(last);
        last = &editor_check.step;
        if (game_backend == .metal or game_backend == .vulkan) {
            const editor_check_large = b.addSystemCommand(&.{"sh"});
            editor_check_large.addFileArg(b.path("tools/editor-cwd-test.sh"));
            editor_check_large.addArgs(&.{ b.fmt("./zig-out/bin/{s}", .{name}), "zig-out/bin", "src", ".enginex/editor-check/scene.png", "--editor", "--offscreen", "--res=1920x1400" });
            editor_check_large.setCwd(dir);
            editor_check_large.setEnvironmentVariable("ENGINEX_EDITOR_CHECK", "1");
            editor_check_large.has_side_effects = true;
            editor_check_large.expectExitCode(0);
            editor_check_large.step.dependOn(last);
            last = &editor_check_large.step;
        }
        if (std.mem.eql(u8, dim, "2d") and !c.unlit) {
            const lamp_on = b.addSystemCommand(&.{ "sed", "-i.off", "s/, \\.enabled = false//", "src/scenes/main.scene" });
            lamp_on.setCwd(dir);
            lamp_on.has_side_effects = true;
            lamp_on.step.dependOn(last);
            const lamp_shot = b.addSystemCommand(&.{ b.fmt("./zig-out/bin/{s}", .{name}), "--lockstep", "--offscreen", "--shots=shots_lamp", "--shot-frames=1", "--res=640x360", "--scale=1" });
            lamp_shot.setCwd(dir);
            lamp_shot.has_side_effects = true;
            lamp_shot.expectExitCode(0);
            lamp_shot.step.dependOn(&lamp_on.step);
            const lamp_probe = b.addRunArtifact(pixel_probe);
            lamp_probe.addArgs(&.{ "2d-lamp", "shots_lamp/frame_00001.png" });
            lamp_probe.setCwd(dir);
            lamp_probe.has_side_effects = true;
            lamp_probe.expectExitCode(0);
            lamp_probe.step.dependOn(&lamp_shot.step);
            last = &lamp_probe.step;
        }
        prev = last;
    }
    test_init.dependOn(prev.?);

    const check_release = b.step("check-release-paths", "Build shipping games, scan them for paths of this machine and run copies of them from another folder");
    release: {
        if (target.query.isNative() and target.result.os.tag == .linux and target.result.abi.isGnu() and !eng.sysroot) {
            check_release.dependOn(&b.addFail("check-release-paths on Linux needs a sysroot: without one the games link natively and keep the loader and RUNPATH of the build shell. Build the sysroot with `nix build .#linux-sysroot-<arch>` and pass -Dlinux-sysroot=<dir>, with PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR=<dir>/lib/pkgconfig:<dir>/share/pkgconfig (see `nix run .#check-linux`).").step);
            break :release;
        }
        const release_games = [_]Example{ examples.courier, examples.hero3d };
        for (release_games) |ex| {
            const name = b.fmt("{s}_release", .{ex.name});
            const g = addExample(.{ .eng = eng, .ex = ex, .target = target, .optimize = .ReleaseSafe, .name = name, .shipping = true });
            const scan = addPathScan(b, path_scan, g.exe);
            check_release.dependOn(scan);
            if (std.mem.eql(u8, ex.name, "courier")) {
                // The autopilot is a check: the game above has none, so the run uses the shipping build of `check_main.zig`.
                const check_game = addCheck(.{ .eng = eng, .ex = ex, .target = target, .optimize = .ReleaseSafe, .name = b.fmt("{s}_check", .{name}), .shipping = true });
                const checked_scan = addPathScan(b, path_scan, check_game.exe);
                check_release.dependOn(checked_scan);
                const run = b.addSystemCommand(&.{"sh"});
                run.addFileArg(b.path("tools/release-run.sh"));
                run.addArtifactArg(check_game.exe);
                run.addDirectoryArg(b.path(b.fmt("examples/{s}/assets", .{ex.dir})));
                run.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1" });
                run.has_side_effects = true;
                run.expectExitCode(0);
                run.step.dependOn(checked_scan);
                check_release.dependOn(&run.step);
            }
        }
        for ([_][]const u8{ "x86_64-windows-gnu", "x86_64-linux-gnu", "aarch64-linux-gnu" }) |triple| {
            const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch |err| @panic(@errorName(err)));
            const opts: game_build.GameOptions = .{
                .name = b.fmt("courier_{s}_release", .{triple}),
                .root_source_file = b.path("examples/courier/main.zig"),
                .target = t,
                .backend = game_build.Backend.platformDefault(t.result.os.tag),
                .optimize = .safe,
                .profile = examples.courier.profile,
                .standard_steps = false,
                .project_dir = b.path("examples/courier"),
                .sheets = examples.courier.sheets,
            };
            if (t.result.os.tag == .linux) {
                check_release.dependOn(addPathScan(b, path_scan, eng.addGameObject(opts).obj));
            } else {
                check_release.dependOn(addPathScan(b, path_scan, eng.addGame(opts).exe));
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

    const package_test = b.addSystemCommand(&.{"sh"});
    package_test.addFileArg(b.path("tools/package-test.sh"));
    package_test.addArg(b.graph.zig_exe);
    package_test.addArtifactArg(cli);
    package_test.addDirectoryArg(b.path("."));
    package_test.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "test-package"));
    package_test.has_side_effects = true;
    b.step("test-package", "Generate a 2D game and build it against only the files of .paths in build.zig.zon, as a consumer of the package gets them (needs the network)").dependOn(&package_test.step);

    const install_test = b.addSystemCommand(&.{"sh"});
    install_test.addFileArg(b.path("tools/install-test.sh"));
    install_test.addArg(b.graph.zig_exe);
    install_test.addDirectoryArg(b.path("."));
    install_test.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "test-install"));
    const cli_target = cli.rootModuleTarget();
    install_test.addArg(std.zig.binNameAlloc(b.allocator, .{
        .root_name = cli.name,
        .cpu_arch = cli_target.cpu.arch,
        .os_tag = cli_target.os.tag,
        .ofmt = cli_target.ofmt,
        .abi = cli_target.abi,
        .output_mode = .Exe,
    }) catch @panic("OOM"));
    if (cli.producesPdbFile()) install_test.addArg(b.fmt("{s}.pdb", .{cli.name}));
    install_test.has_side_effects = true;
    b.step("test-install", "Install the CLI, run `enginex init`, run the game: only enginex is installed and no 3D library is built (needs the network)").dependOn(&install_test.step);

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

    // Cross-machine determinism: the same hashes on every machine and build mode. `hero3d-hash` prints
    const hero3d_hash = b.step("hero3d-hash", "Print the hero3d autopilot hash and state hash (seeds 1 and 7) to compare machines");
    const test_hero3d_pinned = b.step("test-hero3d-golden", "hero3d autopilot hashes against the values pinned in examples/hero3d/pins.zig (assets/3d)");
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
    test_step.dependOn(&golden_run.step);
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
        drawn.has_side_effects = true;
        drawn.expectExitCode(0);
        drawn.expectStdOutMatch(b.fmt("autopilot done ticks={s} ", .{ticks}));
        drawn.expectStdOutMatch(b.fmt("hash={s}", .{hash}));
        test_hero3d_render.dependOn(&drawn.step);
    }
    const test_rendered = b.step("test-rendered", "The rendered checks that CI runs on a machine with a GPU (Vulkan offscreen by default, OpenGL in windows with -Dbackend=gl)");
    for ([_]*std.Build.Step{ test_2d, test_3d, test_checks3d, test_checks3d_editor, test_hero3d_render, test_hero3d_shadow_bias, test_hero3d_editor_nav, test_hero3d_editor_preview, test_anim3d, test_anim3d_face, test_anim3d_editor, test_anim3d_retarget, test_culling2d, test_lights2d, test_mesh2d, test_mesh2d_smaa, test_mesh2d_aa_add, test_sprite2d, test_sprite2d_editor, test_tiles2d, test_tiles2d_editor, test_hud, test_particles2d, test_skel2d_render, test_skel2d_editor, test_nav2d_editor, test_courier_render, test_courier_editor, test_determinism }) |step| {
        test_rendered.dependOn(step);
    }
    requireRenderedChecksInTestRendered(b, test_rendered);
    verbosityChecks(b, opt_verbosity);
    if (opt_offscreen) offscreenChecks(b) else limitWindowedRunsToOneAtATime(b);
}
