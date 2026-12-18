const std = @import("std");
const sokol = @import("sokol");
const build_jolt = @import("build_jolt.zig");

const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    gl: bool,
    /// Vulkan through sokol_gfx/sokol_app (Linux and Windows; `-Dvulkan=true` or `-Dbackend=vulkan`).
    vulkan: bool,
    /// The Vulkan C code of the engine (gpu_timer_vk.c) is compiled and linked: a native build or
    /// a linked Linux cross build, not a compile check without the Vulkan headers.
    vk_native: bool,
    /// Jolt and joltc compiled for the target, and the translated joltc.h.
    jolt: build_jolt.Built,
    entity64: bool,
    /// Compile the scene editor, Dear ImGui and the cimgui bindings into the engine (`-Deditor`).
    editor: bool,
    dep_sokol: *std.Build.Dependency,
    /// The sokol Zig bindings. Normally `dep_sokol.module("sokol")`, which also pulls in the C
    /// library; cross checks without a sysroot use the bindings alone.
    sokol_mod: *std.Build.Module,
    dep_box2d: *std.Build.Dependency,
    /// dcimgui (Dear ImGui docking branch with C bindings); null when the editor is compiled out.
    dep_cimgui: ?*std.Build.Dependency,
    tp_c: *std.Build.Step.TranslateC,
    shader_steps: []const *std.Build.Step,
};

const Backend = enum { default, gl, vulkan };

const Example = struct { exe: *std.Build.Step.Compile, engine_mod: *std.Build.Module };

/// ECS chunk size in KiB (-Dchunk-kib). Set once in `build`, read by every engine module.
var chunk_kib: u32 = 256;

/// `enginex.math.det` is the deterministic implementation (`-Ddet-math`, default true); false makes it the builtins.
var det_math: bool = true;

/// The sokol-shdc binary of the machine that runs the build, for shader hot reload in editor
/// builds. Set once in `build`.
var shdc_binary: ?std.Build.LazyPath = null;
var shader_folder: ?std.Build.LazyPath = null;

/// The folder of the sokol-shdc package that holds the host build of the tool, and its file name.
fn shdcSubPath(b: *std.Build) []const u8 {
    const h = b.graph.host.result;
    const dir: []const u8 = switch (h.os.tag) {
        .macos => if (h.cpu.arch == .aarch64) "osx_arm64" else "osx",
        .linux => if (h.cpu.arch == .aarch64) "linux_arm64" else "linux",
        .windows => "win32",
        else => "linux",
    };
    return b.fmt("bin/{s}/sokol-shdc{s}", .{ dir, if (h.os.tag == .windows) ".exe" else "" });
}

fn createEngineModule(b: *std.Build, o: Options, profile: bool, entity64: bool) *std.Build.Module {
    const build_options = b.addOptions();
    build_options.addOption(bool, "gl", o.gl);
    build_options.addOption(bool, "vulkan", o.vulkan);
    build_options.addOption(bool, "vk_native", o.vulkan and o.vk_native and o.target.result.os.tag == .linux);
    build_options.addOption(bool, "profile", profile);
    build_options.addOption(bool, "entity64", entity64);
    build_options.addOption(u32, "chunk_kib", chunk_kib);
    build_options.addOption(bool, "det_math", det_math);
    build_options.addOption(bool, "editor", o.editor);
    if (o.editor) {
        build_options.addOptionPathUntracked("shdc_path", shdc_binary.?);
        build_options.addOptionPathUntracked("shader_dir", shader_folder.?);
    } else {
        build_options.addOption([]const u8, "shdc_path", "");
        build_options.addOption([]const u8, "shader_dir", "");
    }

    const engine_mod = b.createModule(.{
        .root_source_file = b.path("src/enginex.zig"),
        .target = o.target,
        .optimize = o.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "sokol", .module = o.sokol_mod },
            .{ .name = "box2d", .module = o.dep_box2d.module("box2d") },
            .{ .name = "joltc", .module = o.jolt.c },
            .{ .name = "build_options", .module = build_options.createModule() },
            .{ .name = "cdeps", .module = o.tp_c.createModule() },
        },
    });
    if (o.dep_cimgui) |ci| {
        engine_mod.addImport("cimgui", ci.module("cimgui_docking"));
        addGizmo(b, engine_mod, ci);
    }
    engine_mod.linkLibrary(o.jolt.lib);
    engine_mod.addIncludePath(b.path("third_party"));
    engine_mod.addCSourceFile(.{ .file = b.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    engine_mod.addIncludePath(b.path("src/gamepad"));
    engine_mod.addIncludePath(b.path("src/profiler"));
    if (o.target.result.os.tag == .macos) {
        engine_mod.addCSourceFile(.{ .file = b.path("src/gamepad/gamepad_macos.m"), .flags = &.{"-fobjc-arc"} });
        engine_mod.addCSourceFile(.{ .file = b.path("src/profiler/gpu_timer_macos.m"), .flags = &.{"-fobjc-arc"} });
        engine_mod.linkFramework("GameController", .{});
        engine_mod.linkFramework("Foundation", .{});
        engine_mod.linkFramework("Metal", .{});
    } else {
        const gamepad_file = if (o.target.result.os.tag == .windows) "gamepad_windows.c" else "gamepad_none.c";
        engine_mod.addCSourceFile(.{ .file = b.path(b.fmt("src/gamepad/{s}", .{gamepad_file})), .flags = &.{} });
        // OpenGL on Linux has GL_TIME_ELAPSED queries; Direct3D 11 has none yet. Vulkan on Linux
        // has timestamp queries and a swapchain readback (gpu_timer_vk.c), which need the Vulkan
        // headers, so cross checks without a sysroot (`vk_native` false) use the stub.
        const linux = o.target.result.os.tag == .linux;
        const timer_file = if (linux and o.vulkan and o.vk_native) "gpu_timer_vk.c" else if (linux and !o.vulkan) "gpu_timer_gl.c" else "gpu_timer_none.c";
        if (std.mem.eql(u8, timer_file, "gpu_timer_vk.c")) engine_mod.linkSystemLibrary("vulkan", .{});
        engine_mod.addCSourceFile(.{ .file = b.path(b.fmt("src/profiler/{s}", .{timer_file})), .flags = &.{} });
    }
    if (o.gl and o.target.result.os.tag == .macos) engine_mod.linkFramework("OpenGL", .{});
    return engine_mod;
}

/// ImGuizmo (C++, compiled against the same Dear ImGui sources as dcimgui) and the C shim the editor
/// calls it through. Editor builds only.
fn addGizmo(b: *std.Build, engine_mod: *std.Build.Module, ci: *std.Build.Dependency) void {
    const gz = b.lazyDependency("imguizmo", .{}) orelse return;
    engine_mod.link_libcpp = true;
    const flags: []const []const u8 = &.{ "-std=c++17", "-fno-sanitize=undefined" };
    engine_mod.addCSourceFile(.{ .file = gz.path("src/ImGuizmo.cpp"), .flags = flags });
    engine_mod.addCSourceFile(.{ .file = b.path("src/editor/gizmo_shim.cpp"), .flags = flags });
    for ([_]std.Build.LazyPath{ ci.path("src-docking"), gz.path("src"), b.path("src/editor") }) |inc| engine_mod.addIncludePath(inc);
}

/// One engine module plus the executable of the example whose root file is `root`. Courier is built
/// twice: the real one, and a profile=false copy that only has to compile (`zig build check-noprofile`).
fn addExample(b: *std.Build, o: Options, profile: bool, name: []const u8, root: []const u8) Example {
    const engine_mod = createEngineModule(b, o, profile, o.entity64);

    const exe_mod = b.createModule(.{
        .root_source_file = b.path(root),
        .target = o.target,
        .optimize = o.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "enginex", .module = engine_mod },
        },
    });
    const exe = b.addExecutable(.{ .name = name, .root_module = exe_mod });
    for (o.shader_steps) |s| exe.step.dependOn(s);
    return .{ .exe = exe, .engine_mod = engine_mod };
}

fn optionsFor(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    gl: bool,
    vulkan: bool,
    jolt_determinism: bool,
    entity64: bool,
    editor: bool,
    shader_steps: []const *std.Build.Step,
    sokol_c: bool,
) Options {
    const tp_c = b.addTranslateC(.{
        .root_source_file = b.path("third_party/third_party.h"),
        .target = target,
        .optimize = optimize,
    });
    tp_c.addIncludePath(b.path("third_party"));
    const dep_sokol = b.dependency("sokol", .{ .target = target, .optimize = optimize, .gl = gl, .vulkan = vulkan, .dont_link_system_libs = !sokol_c, .with_sokol_imgui = editor });
    const dep_cimgui: ?*std.Build.Dependency = if (editor) b.dependency("cimgui", .{ .target = target, .optimize = optimize }) else null;
    // sokol_imgui.c includes cimgui.h, so the C library of sokol needs the docking headers.
    if (dep_cimgui) |ci| dep_sokol.artifact("sokol_clib").root_module.addIncludePath(ci.path("src-docking"));
    return .{
        .target = target,
        .optimize = optimize,
        .gl = gl,
        .vulkan = vulkan,
        .vk_native = sokol_c,
        .jolt = build_jolt.add(b, .{ .target = target, .optimize = optimize, .cross_platform_determinism = jolt_determinism }),
        .entity64 = entity64,
        .editor = editor,
        .dep_sokol = dep_sokol,
        .sokol_mod = if (sokol_c) dep_sokol.module("sokol") else b.createModule(.{
            .root_source_file = dep_sokol.path("src/sokol/sokol.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .dep_box2d = b.dependency("box2d", .{ .target = target, .optimize = optimize }),
        .dep_cimgui = dep_cimgui,
        .tp_c = tp_c,
        .shader_steps = shader_steps,
    };
}

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // Graphics backend. Default: Metal on macOS, Direct3D 11 on Windows, OpenGL on Linux. OpenGL
    // and Vulkan are opt-in everywhere they exist; Vulkan is Linux and Windows only.
    const opt_backend = b.option(Backend, "backend", "Graphics backend: default (Metal, D3D11, GL on Linux), gl, or vulkan (Linux, Windows)") orelse .default;
    const opt_gl_flag = b.option(bool, "gl", "Same as -Dbackend=gl") orelse false;
    const opt_vk_flag = b.option(bool, "vulkan", "Same as -Dbackend=vulkan") orelse false;
    if (opt_gl_flag and opt_vk_flag) std.process.fatal("-Dgl=true and -Dvulkan=true select different backends; pick one (or use -Dbackend=gl|vulkan)", .{});
    if ((opt_gl_flag and opt_backend == .vulkan) or (opt_vk_flag and opt_backend == .gl))
        std.process.fatal("-Dbackend={s} conflicts with -D{s}=true", .{ @tagName(opt_backend), if (opt_gl_flag) "gl" else "vulkan" });
    const opt_gl = opt_gl_flag or opt_backend == .gl;
    const opt_vulkan = opt_vk_flag or opt_backend == .vulkan;
    if (opt_vulkan and target.result.os.tag == .macos)
        std.process.fatal("the Vulkan backend is not available on macOS (Metal is the macOS backend; -Dbackend=gl is the opt-in alternative)", .{});
    const opt_jolt_det = b.option(bool, "jolt-determinism", "Build Jolt for cross-platform determinism: no FMA, strict floats (default true)") orelse true;
    const opt_profile = b.option(bool, "profile", "Compile the profiler, F3 overlay and --bench (default true)") orelse true;

    // Cross-linking for Linux from another host: the prefix holds lib/ and include/ of the X11,
    // GL and PulseAudio packages (see flake.nix). The caller must also restrict pkg-config to it
    // (`PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR=<prefix>/lib/pkgconfig:<prefix>/share/pkgconfig`), because
    // Zig runs the host pkg-config and the build script cannot change its environment.
    if (b.option([]const u8, "linux-sysroot", "Prefix with the Linux X11, GL and PulseAudio libraries, for cross-linking")) |root| {
        if (target.result.os.tag == .linux) b.addSearchPrefix(root);
    }

    // The scene editor (`--editor`): Debug builds have it unless told otherwise. Shipping builds
    // compile every editor file, Dear ImGui and the cimgui bindings out.
    const opt_editor = b.option(bool, "editor", "Compile the scene editor and Dear ImGui (default: true for Debug builds)") orelse (optimize == .debug);

    const opt_entity64 = b.option(bool, "entity64", "ECS entity handles are 64-bit (32+32) instead of 32-bit (20+12)") orelse false;
    chunk_kib = b.option(u32, "chunk-kib", "ECS chunk size in KiB, a power of two from 16 (default 256; smaller saves memory on platforms that commit whole allocations)") orelse 256;
    det_math = b.option(bool, "det-math", "enginex.math.det computes sin, cos, exp, atan2 and friends in portable Zig, bit-identical on every target (default true); false uses the builtins and libm") orelse true;
    if (chunk_kib < 16 or !std.math.isPowerOfTwo(chunk_kib)) std.debug.panic("-Dchunk-kib must be a power of two >= 16, got {d}", .{chunk_kib});

    // Shaders: one annotated GLSL file per effect, cross-compiled by sokol-shdc. They do not
    // depend on the target, so every target below shares these steps.
    const dep_sokol = b.dependency("sokol", .{ .target = target, .optimize = optimize, .gl = opt_gl, .vulkan = opt_vulkan });
    const shdc_dep = dep_sokol.builder.dependency("shdc", .{});
    shdc_binary = shdc_dep.path(shdcSubPath(b));
    shader_folder = b.path("src/shaders");
    const shader_names = [_][]const u8{ "sprite", "composite", "light", "fog", "post", "bloom", "debugview", "depth", "pbr", "tonemap", "cluster" };
    const shader_steps = try b.allocator.alloc(*std.Build.Step, shader_names.len);
    for (shader_names, 0..) |name, i| {
        // The 3D shaders target the desktop backends. The light binning compute shader needs GL 4.3
        // (glsl430); on a GL context without compute the renderer bins on the CPU instead.
        // Every shader also gets SPIR-V for the opt-in Vulkan backend.
        const slang: sokol.shdc.Slang = if (std.mem.eql(u8, name, "cluster"))
            .{ .glsl430 = true, .metal_macos = true, .hlsl5 = true, .spirv_vk = true }
        else if (std.mem.eql(u8, name, "depth") or std.mem.eql(u8, name, "pbr") or std.mem.eql(u8, name, "tonemap"))
            .{ .glsl410 = true, .metal_macos = true, .hlsl5 = true, .spirv_vk = true }
        else
            .{ .glsl410 = true, .glsl300es = true, .metal_macos = true, .hlsl5 = true, .wgsl = true, .spirv_vk = true };
        shader_steps[i] = try sokol.shdc.createSourceFile(b, .{
            .shdc_dep = shdc_dep,
            .input = b.fmt("src/shaders/{s}.glsl", .{name}),
            .output = b.fmt("src/shaders/{s}.glsl.zig", .{name}),
            .slang = slang,
            .reflection = true,
        });
    }

    const opts = optionsFor(b, target, optimize, opt_gl, opt_vulkan, opt_jolt_det, opt_entity64, opt_editor, shader_steps, true);
    const courier = addExample(b, opts, opt_profile, "courier", "examples/courier/main.zig");
    const exe = courier.exe;
    const engine_mod = courier.engine_mod;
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
    b.step("courier", "Run the Courier example").dependOn(&run.step);
    b.step("run", "Same as `courier`").dependOn(&run.step);

    // Headless benchmark: autopilot plays Chapter I, the profiler writes zig-out/bench/headless.json.
    // Pick the build mode with -Doptimize=ReleaseFast.
    const bench = b.addRunArtifact(exe);
    bench.setCwd(b.path("."));
    bench.addArgs(&.{ "--headless", "--autopilot=full", "--seed=1", "--bench=zig-out/bench/headless.json", "--frames=4000", "--warmup=0" });
    bench.has_side_effects = true;
    bench.expectExitCode(0);
    b.step("bench", "Headless benchmark report in zig-out/bench/headless.json").dependOn(&bench.step);

    // ECS benchmark (tools/ecs_bench.zig): zig build -Doptimize=ReleaseFast ecs-bench, report in zig-out/bench/ecs.json.
    const ecs_bench_mod = b.createModule(.{
        .root_source_file = b.path("tools/ecs_bench.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = engine_mod }},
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

    // Manual check of two render graph outputs (examples/split_demo, a window with a split view).
    const split_mod = b.createModule(.{
        .root_source_file = b.path("examples/split_demo/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = engine_mod }},
    });
    const split_demo = b.addExecutable(.{ .name = "split-demo", .root_module = split_mod });
    for (shader_steps) |s| split_demo.step.dependOn(s);
    b.installArtifact(split_demo);
    const split_run = b.addRunArtifact(split_demo);
    split_run.setCwd(b.path("."));
    split_run.addPassthruArgs();
    b.step("split-demo", "Open a window with two render graph outputs").dependOn(&split_run.step);

    // Compile the whole engine, the game and the engine unit tests for other operating systems
    // and CPUs, without running them. Windows links fully. Linux stops at objects because
    // linking needs the X11, GL, Xcursor and ALSA libraries of a Linux sysroot.
    const check_cross = b.step("check-cross", "Compile engine, game and tests for Windows and Linux targets");
    for ([_][]const u8{ "x86_64-windows-gnu", "x86_64-linux-gnu", "aarch64-linux-gnu" }) |triple| {
        const query = std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable;
        const t = b.resolveTargetQuery(query);
        // Windows links the sokol C library. Linux checks the Zig code against the sokol bindings
        // alone; its C sources are compiled by `check-cross-c`. A Vulkan build has no Vulkan
        // loader to link on Windows here (the headers and import library come from the Vulkan SDK)
        // and COFF cannot stop at objects, so Windows is left out of the Vulkan check: its Zig code
        // is the Linux Vulkan code, and `check-cross-c` compiles sokol's Vulkan C for Windows.
        if (opt_vulkan and t.result.os.tag == .windows) continue;
        const linux = t.result.os.tag == .linux;
        const objects_only = linux;
        const co = optionsFor(b, t, optimize, false, opt_vulkan, opt_jolt_det, opt_entity64, opt_editor, shader_steps, !objects_only);
        const cc = addExample(b, co, opt_profile, b.fmt("courier_{s}", .{triple}), "examples/courier/main.zig");
        if (!objects_only) {
            check_cross.dependOn(&cc.exe.step);
            const tst = b.addTest(.{ .root_module = cc.engine_mod, .name = b.fmt("enginex_test_{s}", .{triple}) });
            check_cross.dependOn(&tst.step);
        } else {
            const game_obj = b.addObject(.{ .name = b.fmt("courier_{s}", .{triple}), .root_module = cc.exe.root_module });
            for (shader_steps) |s| game_obj.step.dependOn(s);
            check_cross.dependOn(&game_obj.step);
            const tst = b.addTest(.{ .root_module = cc.engine_mod, .name = b.fmt("enginex_test_{s}", .{triple}), .emit_object = true });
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
    // With -Dvulkan=true the sources are built for SOKOL_VULKAN, and the Windows one is checked
    // too when the Vulkan headers are on the search path (they are plain C headers).
    const cross_c_triples = if (opt_vulkan)
        &[_][]const u8{ "x86_64-linux-gnu", "aarch64-linux-gnu", "x86_64-windows-gnu" }
    else
        &[_][]const u8{ "x86_64-linux-gnu", "aarch64-linux-gnu" };
    for (cross_c_triples) |triple| {
        const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable);
        const dep = b.dependency("sokol", .{ .target = t, .optimize = optimize, .gl = false, .vulkan = opt_vulkan, .dont_link_system_libs = true, .with_sokol_imgui = opt_editor });
        if (opt_editor) dep.artifact("sokol_clib").root_module.addIncludePath(b.dependency("cimgui", .{ .target = t, .optimize = optimize }).path("src-docking"));
        check_cross_c.dependOn(&dep.artifact("sokol_clib").step);
    }

    // The profile=false build must keep compiling.
    const noprof = addExample(b, opts, false, "courier_noprofile", "examples/courier/main.zig");
    const check_noprofile = b.step("check-noprofile", "Compile the game with -Dprofile=false");
    check_noprofile.dependOn(&noprof.exe.step);

    // Regression tier: the autopilot plays Chapter I headless and exits non-zero on a stuck step.
    const test_step = b.step("test", "Headless autopilot and mechanics probes, plus engine unit tests");
    const unit = b.addTest(.{ .root_module = engine_mod });
    for (shader_steps) |s| unit.step.dependOn(s);
    test_step.dependOn(&b.addRunArtifact(unit).step);

    // The ECS tests also run with the other entity width, so both configurations stay green.
    const other_width = createEngineModule(b, opts, opt_profile, !opt_entity64);
    const unit_other = b.addTest(.{ .root_module = other_width, .filters = &.{"ecs:"} });
    test_step.dependOn(&b.addRunArtifact(unit_other).step);
    const test_ecs = b.step("test-ecs", "Only the ECS tests, with both entity widths");
    test_ecs.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"ecs:"} })).step);
    test_ecs.dependOn(&b.addRunArtifact(unit_other).step);
    const test_gfx = b.step("test-render", "Only the render graph, material and shader reflection tests");
    const test_render_run = b.addTest(.{ .root_module = engine_mod, .filters = &.{ "reflect:", "material:", "writer:", "rendergraph", "hot:", "shdc:" } });
    for (shader_steps) |s| test_render_run.step.dependOn(s);
    test_gfx.dependOn(&b.addRunArtifact(test_render_run).step);
    const test_3d = b.step("test-3d", "Only the 3D tests (math, transforms, glTF, animation, lighting, cameras, scene)");
    const test_3d_run = b.addTest(.{ .root_module = engine_mod, .filters = &.{ "math3d", "transform3d", "gltf:", "anim:", "cluster:", "shadow:", "camera3d:", "r3d:" } });
    for (shader_steps) |s| test_3d_run.step.dependOn(s);
    test_3d.dependOn(&b.addRunArtifact(test_3d_run).step);
    const test_det = b.step("test-det", "Only the deterministic math tests (golden tables of enginex.math.det; run on every machine you want to compare)");
    test_det.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"det:"} })).step);
    const test_editor = b.step("test-editor", "Only the editor tests (the document and its commands, no window)");
    if (opt_editor) test_editor.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"editor:"} })).step);
    const test_scene = b.step("test-scene","Only the scene tests (add -Doptimize=ReleaseFast for the load benchmark)");
    test_scene.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"scene:"} })).step);
    const test_p3d = b.step("test-physics3d", "Only the 3D physics tests (Jolt)");
    test_p3d.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = engine_mod, .filters = &.{"physics3d:"} })).step);
    // Courier's scene file and prefabs through the scene API. Run from the project root, which is
    // where Debug builds look for them.
    const game_scene_test = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/courier/scene_test.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = engine_mod }},
    }) });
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

    // The render graph file is in canonical form: a Save of the render graph panel reads back to the same bytes.
    const graph_check = b.addRunArtifact(exe);
    graph_check.setCwd(b.path("."));
    graph_check.addArgs(&.{"--graph-check=examples/courier/render.zon"});
    graph_check.expectExitCode(0);
    test_step.dependOn(&graph_check.step);

    // The editor's document on Courier's real scene: saving reproduces the file, edits undo, Play and Stop.
    if (opt_editor) {
        const probe = b.addRunArtifact(exe);
        probe.setCwd(b.path("."));
        probe.addArgs(&.{ "--headless", "--editor-probe" });
        probe.has_side_effects = true;
        probe.expectExitCode(0);
        test_step.dependOn(&probe.step);
        test_editor.dependOn(&probe.step);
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

    // Boids example (examples/boids): a large flocking sim on the ECS.
    //   zig build boids -- [--count=N] [--workers=N] [--shot=/abs/file.png]
    //   zig build -Doptimize=ReleaseFast boids-bench     headless table, reports in zig-out/bench/boids_*.json
    const boids_mod = b.createModule(.{
        .root_source_file = b.path("examples/boids/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = engine_mod }},
    });
    const boids = b.addExecutable(.{ .name = "boids", .root_module = boids_mod });
    for (shader_steps) |s| boids.step.dependOn(s);
    b.installArtifact(boids);
    const boids_run = b.addRunArtifact(boids);
    boids_run.setCwd(b.path("."));
    boids_run.addPassthruArgs();
    b.step("boids", "Run the boids example (window)").dependOn(&boids_run.step);

    const boids_bench = b.step("boids-bench", "Headless boids benchmark: 10k to 200k boids, 0 workers and all workers");
    var boids_files: std.ArrayList([]const u8) = .empty;
    var boids_prev: ?*std.Build.Step = null;
    for ([_]u32{ 10_000, 50_000, 100_000, 200_000 }) |count| {
        for ([_]?u32{ 0, null }) |workers| {
            const out = if (workers) |w|
                b.fmt("zig-out/bench/boids_{d}_w{d}.json", .{ count, w })
            else
                b.fmt("zig-out/bench/boids_{d}_wall.json", .{count});
            const r = b.addRunArtifact(boids);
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
    const boids_table = b.addRunArtifact(boids);
    boids_table.setCwd(b.path("."));
    boids_table.addArg("--table");
    boids_table.addArgs(boids_files.items);
    boids_table.has_side_effects = true;
    boids_table.expectExitCode(0);
    boids_table.step.dependOn(boids_prev.?);
    boids_bench.dependOn(&boids_table.step);

    // The grid has its own module and a test that needs no engine.
    const boids_grid_test = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("examples/boids/grid.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const boids_grid_run = b.addRunArtifact(boids_grid_test);
    test_step.dependOn(&boids_grid_run.step);
    b.step("test-boids", "Boids grid tests").dependOn(&boids_grid_run.step);

    // 3D physics example (examples/physics3d): headless trace of Jolt bodies and characters.
    //   zig build physics3d -- [--ticks=1500] [--every=60] [--workers=N]
    //   zig build -Doptimize=ReleaseFast physics3d-bench -- [--boxes=10000] [--characters=100] [--workers-list=0,3]
    const p3_mod = b.createModule(.{
        .root_source_file = b.path("examples/physics3d/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = engine_mod }},
    });
    const p3_demo = b.addExecutable(.{ .name = "physics3d", .root_module = p3_mod });
    for (shader_steps) |s| p3_demo.step.dependOn(s);
    b.installArtifact(p3_demo);
    const p3_run = b.addRunArtifact(p3_demo);
    p3_run.setCwd(b.path("."));
    p3_run.addPassthruArgs();
    b.step("physics3d", "Run the 3D physics example (headless trace)").dependOn(&p3_run.step);
    b.step("physics3d-demo", "Same as `physics3d`").dependOn(&p3_run.step);
    const p3_bench = b.addRunArtifact(p3_demo);
    p3_bench.setCwd(b.path("."));
    p3_bench.addArg("--bench");
    p3_bench.addPassthruArgs();
    p3_bench.has_side_effects = true;
    b.step("physics3d-bench", "3D physics benchmark: 10k boxes and 100 characters, ms per step").dependOn(&p3_bench.step);
    // The demo runs in `zig build test` and must print the same trace for any worker count.
    const p3_check = b.addRunArtifact(p3_demo);
    p3_check.setCwd(b.path("."));
    p3_check.addArgs(&.{ "--ticks=900", "--every=300" });
    p3_check.expectExitCode(0);
    test_step.dependOn(&p3_check.step);
    // hero3d (examples/hero3d): the 3D renderer on a small scene.
    //   zig build hero3d -- [--shot=/abs/file.png] [--lockstep] [--bench=out.json]
    //   zig build -Doptimize=ReleaseFast hero3d -- --bench=zig-out/bench/hero3d.json
    const hero3d_mod = b.createModule(.{
        .root_source_file = b.path("examples/hero3d/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "enginex", .module = engine_mod }},
    });
    const hero3d = b.addExecutable(.{ .name = "hero3d", .root_module = hero3d_mod });
    for (shader_steps) |s| hero3d.step.dependOn(s);
    b.installArtifact(hero3d);
    const hero3d_run = b.addRunArtifact(hero3d);
    hero3d_run.setCwd(b.path("."));
    hero3d_run.addPassthruArgs();
    b.step("hero3d", "Run the 3D example (window)").dependOn(&hero3d_run.step);
    // Headless self check: the scene, the animation and the frame extraction, through the example.
    // The assets are examples/hero3d/assets; -Dart points the checks at another folder.
    const opt_art = b.option([]const u8, "art", "Asset folder for the hero3d steps (default examples/hero3d/assets)");
    const test_hero3d = b.step("test-hero3d", "Self check, scene check and autopilot determinism of the 3D example");
    for ([_][]const []const u8{
        &.{ "--headless", "--selftest" },
        &.{"--scene-check"},
        &.{"--editor-ids"},
        &.{ "--headless", "--autopilot-check", "--seed=1", "--ticks=1500" },
        &.{ "--headless", "--autopilot-check", "--seed=7", "--ticks=900" },
    }) |args| {
        const r = b.addRunArtifact(hero3d);
        r.setCwd(b.path("."));
        r.addArgs(args);
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_step.dependOn(&r.step);
        test_hero3d.dependOn(&r.step);
    }

    // Needs a window and a GPU, so it is not part of `test`: point light shadows darken the ground in
    // screenshots taken with them on and off.
    const test_hero3d_render = b.step("test-hero3d-render", "Rendered check of point light shadows (window and GPU)");
    {
        const r = b.addRunArtifact(hero3d);
        r.setCwd(b.path("."));
        r.addArgs(&.{ "--point-shadow-check", "--lockstep" });
        if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
        r.has_side_effects = true;
        r.expectExitCode(0);
        test_hero3d_render.dependOn(&r.step);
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
    // them (run it on each machine and compare); `test-hero3d-golden` fails when they differ from the
    // values pinned here, which are for the assets in examples/hero3d/assets.
    const hero3d_hash = b.step("hero3d-hash", "Print the hero3d autopilot hash and state hash (seeds 1 and 7) to compare machines");
    const test_hero3d_pinned = b.step("test-hero3d-golden", "hero3d autopilot hashes against the values pinned in build.zig (examples/hero3d/assets)");
    for ([_]struct { seed: []const u8, ticks: []const u8, hash: []const u8, state: []const u8 }{
        .{ .seed = "1", .ticks = "1500", .hash = "0x6b55618dbef1825c", .state = "0x91918a71770a9147" },
        .{ .seed = "7", .ticks = "1500", .hash = "0x8b36d04b361fef18", .state = "0x4a70c740de8d8b1e" },
    }) |pin| {
        for ([_]bool{ false, true }) |pinned| {
            const r = b.addRunArtifact(hero3d);
            r.setCwd(b.path("."));
            r.addArgs(&.{ "--headless", "--autopilot-check", b.fmt("--seed={s}", .{pin.seed}), b.fmt("--ticks={s}", .{pin.ticks}) });
            if (opt_art) |dir| r.addArg(b.fmt("--assets={s}", .{dir}));
            if (pinned) r.addArgs(&.{ b.fmt("--expect-hash={s}", .{pin.hash}), b.fmt("--expect-state={s}", .{pin.state}) });
            r.has_side_effects = true;
            r.expectExitCode(0);
            (if (pinned) test_hero3d_pinned else hero3d_hash).dependOn(&r.step);
        }
    }

    // The example compiles for the other targets too.
    for ([_][]const u8{ "x86_64-windows-gnu", "x86_64-linux-gnu", "aarch64-linux-gnu" }) |triple| {
        const t = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable);
        if (opt_vulkan and t.result.os.tag == .windows) continue;
        const linux = t.result.os.tag == .linux;
        const co = optionsFor(b, t, optimize, false, opt_vulkan, opt_jolt_det, opt_entity64, opt_editor, shader_steps, !linux);
        const eng = createEngineModule(b, co, opt_profile, opt_entity64);
        const root = b.createModule(.{
            .root_source_file = b.path("examples/boids/main.zig"),
            .target = t,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "enginex", .module = eng }},
        });
        const name = b.fmt("boids_{s}", .{triple});
        const obj = if (linux) b.addObject(.{ .name = name, .root_module = root }) else b.addExecutable(.{ .name = name, .root_module = root });
        for (shader_steps) |s| obj.step.dependOn(s);
        check_cross.dependOn(&obj.step);

        const p3_root = b.createModule(.{
            .root_source_file = b.path("examples/physics3d/main.zig"),
            .target = t,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "enginex", .module = eng }},
        });
        const p3_name = b.fmt("physics3d_{s}", .{triple});
        const p3_obj = if (linux) b.addObject(.{ .name = p3_name, .root_module = p3_root }) else b.addExecutable(.{ .name = p3_name, .root_module = p3_root });
        for (shader_steps) |s| p3_obj.step.dependOn(s);
        check_cross.dependOn(&p3_obj.step);

        const root3 = b.createModule(.{
            .root_source_file = b.path("examples/hero3d/main.zig"),
            .target = t,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "enginex", .module = eng }},
        });
        const name3 = b.fmt("hero3d_{s}", .{triple});
        const obj3 = if (linux) b.addObject(.{ .name = name3, .root_module = root3 }) else b.addExecutable(.{ .name = name3, .root_module = root3 });
        for (shader_steps) |s| obj3.step.dependOn(s);
        check_cross.dependOn(&obj3.step);
    }
}
