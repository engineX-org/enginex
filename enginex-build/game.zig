//! Everything the engine module needs comes in through `build_options`: the project profile, the
//! graphics backend, the editor, the profiler, the ECS widths, the shader compiler and the folders
//! of the game. The engine's shaders are compiled with sokol-shdc into the build cache and reach
//! the engine as modules; nothing is written into a source folder.
const build_jolt = @import("jolt.zig");
const build_meshopt = @import("meshopt.zig");
const build_recast = @import("recast.zig");
const game_files = @import("files.zig");
const smaa_scan = @import("smaa_scan.zig");
const sokol = @import("sokol");
const std = @import("std");
const sysroot_glibc_scan = @import("sysroot_glibc.zig");

const Build = std.Build;

/// What the project is made of. `2d` leaves out the 3D renderer, 3D physics, Jolt and cgltf.
/// `3d` has everything, the 2D half included (a 3D world with a 2D HUD, or a mix).
pub const Profile = enum {
    @"2d",
    @"3d",

    pub fn has3d(p: Profile) bool {
        return p != .@"2d";
    }
};

pub const profile_missing =
    "GameOptions.profile is required. Set one of:\n" ++
    "  .profile = .@\"2d\"  the 2D canvas and Box2D; no 3D renderer, Jolt, Recast, meshoptimizer, cgltf or FSR2\n" ++
    "  .profile = .@\"3d\"  everything, the 2D half included; builds Jolt, Recast, meshoptimizer, cgltf and FSR2";

/// The graphics backend a game draws with, named for its API.
pub const Backend = enum {
    vulkan,
    gl,
    metal,
    d3d11,

    /// What a build without `-Dbackend` uses: Metal on macOS, Direct3D 11 on Windows, Vulkan on Linux.
    pub fn platformDefault(os: std.Target.Os.Tag) Backend {
        return switch (os) {
            .macos => .metal,
            .windows => .d3d11,
            .linux => .vulkan,
            // zlinter-disable-next-line require_exhaustive_enum_switch - std.Target.Os.Tag has about 40 tags and only three have a graphics backend
            else => std.process.fatal("no graphics backend for {s}", .{@tagName(os)}),
        };
    }

    /// The backends a target can build: Linux has Vulkan and OpenGL 4.3, Windows has Direct3D 11 and
    /// a Vulkan compile check, macOS has Metal.
    pub fn supported(b: Backend, os: std.Target.Os.Tag) bool {
        return switch (b) {
            .vulkan => os == .linux or os == .windows,
            .gl => os == .linux,
            .metal => os == .macos,
            .d3d11 => os == .windows,
        };
    }
};

/// What the engine module is built with.
pub const EngineOptions = struct {
    target: Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    profile: Profile,
    /// The folder with the game's runtime assets. The engine finds it from the executable.
    assets: ?Build.LazyPath = null,
    /// The folder the editor reads and writes scenes in, and the folder whose data files `game_files` holds.
    /// null: the game has no project folder and `game_files` is empty. A shipping build does not know it
    /// (see `shipping`).
    project_dir: ?Build.LazyPath = null,
    /// false uses the sokol Zig bindings alone, without its C library and the system libraries.
    link: bool = true,
    /// Overrides of `-Dprofiler` and `-Deditor`.
    profiler: ?bool = null,
    editor: ?bool = null,
    smaa: ?bool = null,
    debug_draw: ?bool = null,
    /// null makes an optimized build without the editor a shipping build (see `isShipping`). false
    /// keeps the paths of the build machine in an optimized build, for runs from the source tree
    /// such as benchmarks; true leaves them out in any build.
    shipping: ?bool = null,
    /// Overrides `-Dbackend`. null uses the option, then the platform's default.
    backend: ?Backend = null,
    /// The game's root source file. An editor build reads the doc comments of the struct fields in it and
    /// in the files it imports, and shows them as tooltips in the Inspector.
    game_root: ?Build.LazyPath = null,
    /// The name of the build step that runs the game. The editor's Rebuild and restart runs it to
    /// build the game again. null: the editor has no such command.
    run_step: ?[]const u8 = null,
};

/// A folder of frame images that the build packs into one atlas: `sheetpack` (`enginex-build/sheetpack.zig`) writes
/// `.enginex/<name>.png` and `.enginex/<name>.atlas` in the project folder, which a `.anim2d` sheet names as its
/// `.atlas` (`sprite_anim.zig`). The files are generated, so a project lists `.enginex/` in its `.gitignore`.
/// The build installs them with the assets for runs from `zig-out`.
pub const SheetSource = struct {
    name: []const u8,
    /// The folder of `.png` frames, relative to the project folder.
    frames: []const u8,
    /// A JSON file of anchors (frame name to `[x, y]` pixels from the frame's top left), relative to the project
    /// folder. A frame without an anchor is anchored at the middle of its bottom edge.
    anchors: ?[]const u8 = null,
};

pub const GameOptions = struct {
    name: []const u8,
    root_source_file: Build.LazyPath,
    target: Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    /// Required: the build stops with a message that names the choices when it is null. `.@"2d"`
    /// leaves out Jolt, Recast, meshoptimizer, cgltf and FSR2, which make a first build slow.
    profile: ?Profile = null,
    /// The folder with the game's runtime assets. The build installs a copy next to the
    /// executable and tells the engine where the source folder is.
    assets: ?Build.LazyPath = null,
    /// The folder the editor reads and writes scenes in, and the folder whose data files `game_files` holds.
    /// null: the game has no project folder and `game_files` is empty.
    project_dir: ?Build.LazyPath = null,
    /// Adds the `run` and `test` steps and installs the executable and the assets. Turn it off
    /// when one build.zig has several games and names its own steps.
    standard_steps: bool = true,
    /// The name of the build step that runs the game, for the editor's Rebuild and restart, which runs
    /// `zig build` with it. null is `run` with `standard_steps`. Without `standard_steps`, name the step
    /// the build.zig adds for `Game.run_step`, or the editor has no Rebuild and restart.
    run_step: ?[]const u8 = null,
    /// Overrides of `-Dprofiler` and `-Deditor`.
    profiler: ?bool = null,
    editor: ?bool = null,
    /// Compile SMAA (the `builtin:smaa` present effect, presets 0 to 3). null scans the `.zon` files under
    /// `project_dir` and `assets` and compiles it when a render graph has a present pass of the
    /// `builtin:smaa` effect; a game with none never fetches the `smaa` package or builds its shaders and
    /// lookup textures. true and false override the scan, for a graph kept elsewhere.
    smaa: ?bool = null,
    /// Compile `enginex.debug` drawing. null follows `-Ddebug-draw`, which is on for Debug builds.
    debug_draw: ?bool = null,
    /// As `EngineOptions.shipping`.
    shipping: ?bool = null,
    /// As `EngineOptions.backend`.
    backend: ?Backend = null,
    sheets: []const SheetSource = &.{},
    /// Endings of the game's own data files, with the dot (".style"). The build embeds every project file that
    /// ends in one, as it does for the engine's (`src/data_files.zig`), so `@import("game_files").files` has it.
    data_extensions: []const []const u8 = &.{},

    fn engineOptions(o: GameOptions) EngineOptions {
        return .{
            .target = o.target,
            .optimize = o.optimize,
            .profile = o.profile orelse std.process.fatal(profile_missing, .{}),
            .assets = o.assets,
            .project_dir = o.project_dir,
            .profiler = o.profiler,
            .editor = o.editor,
            .smaa = o.smaa,
            .debug_draw = o.debug_draw,
            .shipping = o.shipping,
            .backend = o.backend,
            .game_root = o.root_source_file,
            .run_step = o.run_step orelse if (o.standard_steps) "run" else null,
        };
    }
};

pub const Game = struct {
    exe: *Build.Step.Compile,
    /// The game's root module; it imports the engine as `enginex`.
    module: *Build.Module,
    /// The engine module, built for this game's profile and flags.
    engine: *Build.Module,
    /// `exe` run in the build root with the arguments after `--`; depends on the install step.
    run: *Build.Step.Run,
    run_step: *Build.Step,
    /// Runs the tests of the game's root module.
    test_step: *Build.Step,
    /// The `sheetpack` runs of `GameOptions.sheets`. The game's compile depends on them through `game_files`.
    sheet_runs: []const *Build.Step,
    eng: *Enginex,

    pub const ShaderOptions = struct {
        /// The game imports the result as `shd_<name>`.
        name: []const u8,
        /// A sokol-shdc GLSL file (`@vs`, `@fs`, `@program`), relative to the build root.
        source: []const u8,
    };

    /// Compiles a shader of the game with sokol-shdc for every backend, into the build cache, and
    /// makes it importable by the game as `shd_<name>`.
    pub fn addShader(g: Game, o: ShaderOptions) void {
        g.module.addImport(g.eng.b.fmt("shd_{s}", .{o.name}), g.eng.shaderModule(.{ .engine = g.engine, .name = o.name, .source = o.source }));
    }
};

const Sheets = struct { update: *Build.Step, install: *Build.Step, run_steps: []const *Build.Step, outputs: []const game_files.Generated };

pub const GameObject = struct {
    obj: *Build.Step.Compile,
    sheet_runs: []const *Build.Step,
    module: *Build.Module,
    engine: *Build.Module,
};

const three_d_libs = [_][]const u8{ "jolt", "recast", "meshopt" };
const three_d_imports = [_][]const u8{ "joltc", "cgltf", "nav_shim" };

/// The 3D-only dependencies reachable from `mod`: static libraries `jolt`, `recast` and `meshopt`,
/// imports `joltc`, `cgltf`, `nav_shim` and `shd_fsr2_*`. A 2D profile engine has none.
pub fn threeDParts(b: *Build, mod: *Build.Module) []const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    var seen: std.AutoHashMapUnmanaged(*Build.Module, void) = .empty;
    collectThreeD(b.allocator, mod, &seen, &found);
    return found.items;
}

fn collectThreeD(a: std.mem.Allocator, mod: *Build.Module, seen: *std.AutoHashMapUnmanaged(*Build.Module, void), found: *std.ArrayList([]const u8)) void {
    if ((seen.getOrPut(a, mod) catch @panic("oom")).found_existing) return;
    for (mod.import_table.keys(), mod.import_table.values()) |name, dep| {
        const hit = std.mem.startsWith(u8, name, "shd_fsr2_") or for (three_d_imports) |n| {
            if (std.mem.eql(u8, name, n)) break true;
        } else false;
        if (hit) found.append(a, name) catch @panic("oom");
        collectThreeD(a, dep, seen, found);
    }
    for (mod.link_objects.items) |lo| switch (lo) {
        .other_step => |c| {
            for (three_d_libs) |n| if (std.mem.eql(u8, c.name, n)) found.append(a, c.name) catch @panic("oom");
            collectThreeD(a, c.root_module, seen, found);
        },
        else => {},
    };
}

/// The names of the system libraries that `mod` links, its static libraries included. A Linux build
/// links `vulkan` with the Vulkan backend and `GL` with the GL backend.
pub fn systemLibs(b: *Build, mod: *Build.Module) []const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    var seen: std.AutoHashMapUnmanaged(*Build.Module, void) = .empty;
    collectSystemLibs(b.allocator, mod, &seen, &found);
    return found.items;
}

fn collectSystemLibs(a: std.mem.Allocator, mod: *Build.Module, seen: *std.AutoHashMapUnmanaged(*Build.Module, void), found: *std.ArrayList([]const u8)) void {
    if ((seen.getOrPut(a, mod) catch @panic("oom")).found_existing) return;
    for (mod.import_table.values()) |dep| collectSystemLibs(a, dep, seen, found);
    for (mod.link_objects.items) |lo| switch (lo) {
        .system_lib => |s| found.append(a, s.name) catch @panic("oom"),
        .other_step => |c| collectSystemLibs(a, c.root_module, seen, found),
        else => {},
    };
}

pub const Enginex = struct {
    b: *Build,
    engine_build: *Build,
    backend: ?Backend,
    profiler: bool,
    editor: ?bool,
    debug_draw: ?bool,
    chunk_kib: u32,
    sysroot: bool = false,
    shdc: ?*Build.Dependency = null,
    glsl_tool: ?*Build.Step.Compile = null,
    shader_out: std.StringHashMapUnmanaged(Build.LazyPath) = .empty,
    field_docs_tool: ?*Build.Step.Compile = null,
    jolt: std.AutoHashMapUnmanaged(u64, build_jolt.Built) = .empty,
    smaa_scan: std.StringHashMapUnmanaged(bool) = .empty,
    sheets: std.StringHashMapUnmanaged(Sheets) = .empty,

    pub fn addGame(eng: *Enginex, o: GameOptions) Game {
        const b = eng.b;
        const eo = o.engineOptions();
        const engine = eng.addEngine(eo);
        const mod = eng.gameModule(engine, o);
        const exe = b.addExecutable(.{ .name = o.name, .root_module = mod });
        const sheets = eng.addSheets(o);
        if (sheets) |s| exe.step.dependOn(s.update);

        const run = b.addRunArtifact(exe);
        run.setCwd(b.path("."));
        run.addPassthruArgs();
        run.step.dependOn(b.getInstallStep());

        const test_run = b.addRunArtifact(b.addTest(.{ .root_module = mod }));
        test_run.setCwd(b.path("."));

        if (o.standard_steps) {
            b.installArtifact(exe);
            if (o.assets) |dir| {
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = dir, .install_dir = .bin, .install_subdir = "assets" }).step);
            }
            if (sheets) |s| b.getInstallStep().dependOn(s.install);
            b.step("run", "Run the game; arguments after -- go to it").dependOn(&run.step);
            b.step("test", "Run the game's tests").dependOn(&test_run.step);
        }
        return .{ .exe = exe, .module = mod, .engine = engine, .run = run, .run_step = &run.step, .test_step = &test_run.step, .sheet_runs = if (sheets) |s| s.run_steps else &.{}, .eng = eng };
    }

    /// The module sokol-shdc makes of a GLSL file (`@vs`, `@fs`, `@program`, `source` relative to the build root),
    /// compiled for every backend into the build cache, as `Game.addShader` gives it to a game. `engine` is a module
    /// from `addEngine`; the shader module imports its `sokol`. It also holds the file's text (`glsl_file`, `glsl`,
    /// `glsl_included`), from which `enginex.gfx.Program.of` reflects a program of it, as for the engine's shaders.
    pub fn shaderModule(eng: *Enginex, o: struct { engine: *Build.Module, name: []const u8, source: []const u8 }) *Build.Module {
        return eng.b.createModule(.{
            .root_source_file = eng.compileShader(.{ .owner = eng.b, .input = eng.b.path(o.source), .name = o.name, .slang = slang_2d }),
            .imports = &.{.{ .name = "sokol", .module = o.engine.import_table.get("sokol").? }},
        });
    }

    fn compileShader(eng: *Enginex, o: struct { owner: *Build, input: Build.LazyPath, name: []const u8, slang: sokol.shdc.Slang }) Build.LazyPath {
        const b = o.owner;
        const tool = eng.glsl_tool orelse blk: {
            const eb = eng.engine_build;
            eng.glsl_tool = eb.addExecutable(.{ .name = "shader_glsl", .root_module = eb.createModule(.{
                .root_source_file = eb.path("enginex-build/shader_glsl.zig"),
                .target = eb.graph.host,
                .optimize = .ReleaseSafe,
                .link_libc = true,
            }) });
            break :blk eng.glsl_tool.?;
        };
        const stage = b.addRunArtifact(tool);
        stage.addArg("stage");
        stage.addFileArg(o.input);
        stage.addDirectoryArg(eng.engine_build.path("src/shaders/enginex"));
        const staged = stage.addOutputDirectoryArg(b.fmt("{s}.stage", .{o.name}));
        _ = stage.addDepFileOutputArg(b.fmt("{s}.stage.d", .{o.name}));
        const input = staged.path(b, std.Io.Dir.path.basename(o.input.getDisplayName()));
        const shdc = b.addRunFile(eng.shdc.?.path(shdcSubPath(eng.engine_build)));
        var names: std.ArrayList([]const u8) = .empty;
        inline for (@typeInfo(sokol.shdc.Slang).@"struct".field_names) |name| {
            if (@field(o.slang, name)) names.append(b.allocator, name) catch @panic("oom");
        }
        shdc.addArgs(&.{ "-l", std.mem.join(b.allocator, ":", names.items) catch @panic("oom"), "-f", "sokol_zig", "--reflection", "--no-log-cmdline", "--input" });
        shdc.addFileArg(input);
        _ = shdc.addPrefixedDepFileOutputArg("--dependency-file=", b.fmt("{s}.d", .{o.name}));
        shdc.addArg("--output");
        const generated = shdc.addOutputFileArg(b.fmt("{s}.shdc.zig", .{o.name}));

        const run = b.addRunArtifact(tool);
        run.addFileArg(generated);
        run.addFileArg(input);
        const out = run.addOutputFileArg(b.fmt("{s}.glsl.zig", .{o.name}));
        _ = run.addDepFileOutputArg(b.fmt("{s}.glsl.d", .{o.name}));
        return out;
    }

    fn addSheets(eng: *Enginex, o: GameOptions) ?Sheets {
        if (o.sheets.len == 0) return null;
        const b = eng.b;
        const engine_build = eng.engine_build;
        const project = absolute(b, o.project_dir orelse std.process.fatal("GameOptions.sheets needs GameOptions.project_dir: the packed files are written there", .{}));
        if (eng.sheets.get(project)) |known| return known;
        const root = absolute(b, b.path("."));
        const rel = if (std.mem.startsWith(u8, project, root) and project.len > root.len) project[root.len + 1 ..] else "";
        const tool_mod = engine_build.createModule(.{
            .root_source_file = engine_build.path("enginex-build/sheetpack.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .link_libc = true,
        });
        tool_mod.addIncludePath(engine_build.path("third_party"));
        tool_mod.addCSourceFile(.{ .file = engine_build.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
        const tool = engine_build.addExecutable(.{ .name = "sheetpack", .root_module = tool_mod });
        const update = b.addUpdateSourceFiles();
        const install = &b.addWriteFiles().step;
        var run_steps: std.ArrayList(*Build.Step) = .empty;
        var outputs: std.ArrayList(game_files.Generated) = .empty;
        for (o.sheets) |sh| {
            const run = b.addRunArtifact(tool);
            const out = run.addOutputDirectoryArg(sh.name);
            run.addArg(sh.name);
            run.addDirectoryArg(.{ .cwd_relative = std.Io.Dir.path.join(b.allocator, &.{ project, sh.frames }) catch @panic("oom") });
            if (sh.anchors) |a| run.addFileArg(.{ .cwd_relative = std.Io.Dir.path.join(b.allocator, &.{ project, a }) catch @panic("oom") });
            for ([_][]const u8{ "png", "atlas" }) |ext| {
                const file = b.fmt("{s}.{s}", .{ sh.name, ext });
                update.addCopyFileToSource(out.path(b, file), std.Io.Dir.path.join(b.allocator, &.{ rel, ".enginex", file }) catch @panic("oom"));
            }
            install.dependOn(&b.addInstallDirectory(.{ .source_dir = out, .install_dir = .bin, .install_subdir = "assets/.enginex" }).step);
            run_steps.append(b.allocator, &run.step) catch @panic("oom");
            outputs.append(b.allocator, .{ .name = sh.name, .dir = out }) catch @panic("oom");
        }
        const made: Sheets = .{ .update = &update.step, .install = install, .run_steps = run_steps.items, .outputs = outputs.items };
        eng.sheets.put(b.allocator, project, made) catch @panic("oom");
        return made;
    }

    pub fn addGameObject(eng: *Enginex, o: GameOptions) GameObject {
        const b = eng.b;
        var eo = o.engineOptions();
        eo.link = false;
        const engine = eng.addEngine(eo);
        const mod = eng.gameModule(engine, o);
        const sheets = eng.addSheets(o);
        return .{ .obj = b.addObject(.{ .name = o.name, .root_module = mod }), .sheet_runs = if (sheets) |s| s.run_steps else &.{}, .module = mod, .engine = engine };
    }

    fn gameModule(eng: *Enginex, engine: *Build.Module, o: GameOptions) *Build.Module {
        const b = eng.b;
        const generated: []const game_files.Generated = if (eng.addSheets(o)) |s| s.outputs else &.{};
        const editor = o.editor orelse eng.editor orelse (o.optimize == .debug);
        return b.createModule(.{
            .root_source_file = o.root_source_file,
            .target = sysrootTarget(eng, o.target, o.optimize, editor, o.shipping),
            .optimize = o.optimize,
            .link_libc = true,
            .strip = if (isShipping(o.optimize, editor, o.shipping)) true else null,
            .imports = &.{
                .{ .name = "enginex", .module = engine },
                .{ .name = "game_files", .module = game_files.addGameFiles(b, .{
                    .engine = engine,
                    .project_dir = if (o.project_dir) |p| absolute(b, p) else null,
                    .assets_dir = if (o.assets) |a| absolute(b, a) else null,
                    .generated = generated,
                    .extensions = o.data_extensions,
                }) },
            },
        });
    }

    pub fn addEngine(eng: *Enginex, o: EngineOptions) *Build.Module {
        return createEngineModule(eng.b, eng.engine_build, eng, configure(eng.b, eng, o));
    }

    pub fn create(o: struct { b: *Build, engine_build: *Build }) *Enginex {
        const b = o.b;
        const backend = b.option(Backend, "backend", "Graphics backend: metal (macOS), d3d11 (Windows), vulkan or gl (Linux). Default: metal on macOS, d3d11 on Windows, vulkan on Linux");
        const chunk_kib = b.option(u32, "chunk-kib", "ECS chunk size in KiB, a power of two from 16. Smaller saves memory on platforms that commit whole allocations. Default: 256") orelse 256;
        if (chunk_kib < 16 or !std.math.isPowerOfTwo(chunk_kib)) std.debug.panic("-Dchunk-kib must be a power of two >= 16, got {d}", .{chunk_kib});
        const s = b.allocator.create(Enginex) catch @panic("oom");
        s.* = .{
            .b = b,
            .engine_build = o.engine_build,
            .backend = backend,
            .profiler = b.option(bool, "profiler", "Compile the profiler, its F3 overlay and --bench. Default: true") orelse true,
            .editor = b.option(bool, "editor", "Compile the scene editor and Dear ImGui. Default: true for Debug builds"),
            .debug_draw = b.option(bool, "debug-draw", "Compile enginex.debug drawing. Default: true for Debug builds"),
            .chunk_kib = chunk_kib,
        };
        // Cross-linking for Linux from another host: the prefix holds lib/ and include/ of the X11,
        // GL, Vulkan and PulseAudio packages (see flake.nix). The caller must also restrict pkg-config to it
        // (`PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR=<prefix>/lib/pkgconfig:<prefix>/share/pkgconfig`),
        // because Zig runs the host pkg-config and the build script cannot change its environment.
        if (b.option([]const u8, "linux-sysroot", "Prefix with the Linux X11, GL, Vulkan and PulseAudio libraries, for cross-linking. Default: the host's libraries")) |root| {
            b.addSearchPrefix(root);
            s.sysroot = true;
            if (sysroot_glibc_scan.newestNeed(b, root)) |need| {
                if (need.version.order(sysroot_glibc) == .gt) {
                    std.process.fatal("-Dlinux-sysroot: {s} needs glibc {d}.{d}, newer than sysroot_glibc ({d}.{d}) in enginex-build/game.zig. Raise sysroot_glibc to the newest glibc the sysroot needs, as docs/src/platforms/cross-compiling.md says", .{ need.library, need.version.major, need.version.minor, sysroot_glibc.major, sysroot_glibc.minor });
                }
            }
        }
        return s;
    }
};

/// The resolved flags of one game.
const Config = struct {
    target: Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    profile: Profile,
    backend: Backend,
    link: bool,
    profiler: bool,
    editor: bool,
    debug_draw: bool,
    smaa: bool,
    assets: ?Build.LazyPath,
    project_dir: ?Build.LazyPath,
    shipping: bool,
    game_root: ?Build.LazyPath,
    run_step: ?[]const u8,
};

fn rebuildSpec(b: *Build, step: []const u8) []const u8 {
    var text: std.ArrayList(u8) = .empty;
    text.print(b.allocator, "{s}\n{s}\n{s}", .{ absolute(b, b.path(".")), b.graph.zig_exe, step }) catch @panic("oom");
    for (b.user_input_options.keys(), b.user_input_options.values()) |name, given| switch (given) {
        .flag => text.print(b.allocator, "\n-D{s}", .{name}) catch @panic("oom"),
        .scalar => |value| text.print(b.allocator, "\n-D{s}={s}", .{ name, value }) catch @panic("oom"),
        .list => |values| for (values.items) |value| text.print(b.allocator, "\n-D{s}={s}", .{ name, value }) catch @panic("oom"),
        .map, .lazy_path, .lazy_path_list => {},
    };
    return text.items;
}

/// A shipping build is optimized and has no editor. It carries no path of the build machine: the
/// project and asset folders and the shader tools are left out of `build_options`, its debug
/// information is stripped (it names the object files in the build cache), and the game finds its
/// assets next to the executable. Debug builds and builds with the editor keep the paths, which hot
/// reload and the editor need.
fn isShipping(optimize: std.lang.Optimize, editor: bool, over: ?bool) bool {
    return over orelse (optimize != .debug and !editor);
}

const sysroot_glibc: std.SemanticVersion = .{ .major = 2, .minor = 38, .patch = 0 };

fn sysrootTarget(eng: *Enginex, t: Build.ResolvedTarget, optimize: std.lang.Optimize, editor: bool, over: ?bool) Build.ResolvedTarget {
    if (!eng.sysroot or t.result.os.tag != .linux or !t.result.abi.isGnu()) return t;
    if (t.query.isNative()) {
        if (!isShipping(optimize, editor, over)) return t;
        // For a native query Zig takes the dynamic linker from the host, and NativePaths adds
        // NIX_LDFLAGS as RUNPATH, so such a binary does not start on another machine.
        return eng.b.resolveTargetQuery(.{
            .cpu_arch = t.result.cpu.arch,
            .os_tag = .linux,
            .abi = .gnu,
            .glibc_version = sysroot_glibc,
        });
    }
    if (t.query.glibc_version != null) return t;
    var q = t.query;
    q.glibc_version = sysroot_glibc;
    return eng.b.resolveTargetQuery(q);
}

fn configure(b: *Build, sh: *Enginex, o: EngineOptions) Config {
    const os = o.target.result.os.tag;
    const backend = o.backend orelse sh.backend orelse Backend.platformDefault(os);
    if (!backend.supported(os)) {
        std.process.fatal("the {s} backend is not available on {s} (its backend is {s})", .{ @tagName(backend), @tagName(os), @tagName(Backend.platformDefault(os)) });
    }
    const editor = o.editor orelse sh.editor orelse (o.optimize == .debug);
    return .{
        .target = sysrootTarget(sh, o.target, o.optimize, editor, o.shipping),
        .optimize = o.optimize,
        .profile = o.profile,
        .backend = backend,
        .link = o.link,
        .profiler = o.profiler orelse sh.profiler,
        .editor = editor,
        .shipping = isShipping(o.optimize, editor, o.shipping),
        .debug_draw = o.debug_draw orelse sh.debug_draw orelse (o.optimize == .debug),
        .smaa = o.smaa orelse scanForSmaa(b, sh, o.project_dir, o.assets),
        .assets = o.assets,
        .project_dir = o.project_dir,
        .game_root = o.game_root,
        .run_step = o.run_step,
    };
}

fn scanForSmaa(b: *Build, sh: *Enginex, project_dir: ?Build.LazyPath, assets: ?Build.LazyPath) bool {
    const project = if (project_dir) |p| absolute(b, p) else "";
    var found = project.len != 0 and scanFolder(b, sh, project);
    if (assets) |a| {
        const dir = absolute(b, a);
        const inside = project.len != 0 and std.mem.startsWith(u8, dir, project) and dir.len > project.len and dir[project.len] == std.Io.Dir.path.sep;
        if (!inside) found = scanFolder(b, sh, dir) or found;
    }
    return found;
}

fn scanFolder(b: *Build, sh: *Enginex, dir: []const u8) bool {
    if (sh.smaa_scan.get(dir)) |known| return known;
    const found = smaa_scan.dirUsesSmaa(b, dir);
    sh.smaa_scan.put(b.allocator, dir, found) catch @panic("oom");
    return found;
}

/// The absolute path of a source or dependency path: a run from another working directory (the
/// executable in zig-out/bin) still finds the files.
fn absolute(b: *Build, p: Build.LazyPath) []const u8 {
    const arena = b.allocator;
    const owner: *Build, const sub: []const u8 = switch (p) {
        .src_path => |sp| .{ sp.owner, sp.sub_path },
        .dependency => |d| .{ d.dependency.builder, d.sub_path },
        else => std.debug.panic("enginex: expected a path in the source tree or in a package", .{}),
    };
    const cwd = std.process.currentPathAlloc(b.graph.io, arena) catch @panic("cannot read the working directory");
    return std.Io.Dir.path.resolveAlloc(arena, &.{ cwd, owner.root.root_dir.path orelse ".", owner.root.sub_path, sub }) catch @panic("oom");
}

/// The folder of the sokol-shdc package that holds the host build of the tool, and its file name.
fn shdcSubPath(b: *Build) []const u8 {
    const h = b.graph.host.result;
    const dir: []const u8 = switch (h.os.tag) {
        .macos => if (h.cpu.arch == .aarch64) "osx_arm64" else "osx",
        .linux => if (h.cpu.arch == .aarch64) "linux_arm64" else "linux",
        .windows => "win32",
        // zlinter-disable-next-line require_exhaustive_enum_switch - std.Target.Os.Tag has about 40 tags and sokol-shdc ships a host build for three
        else => "linux",
    };
    return b.fmt("bin/{s}/sokol-shdc{s}", .{ dir, if (h.os.tag == .windows) ".exe" else "" });
}

const Shader = struct { name: []const u8, three_d: bool = false, compute: bool = false };

const shaders = [_]Shader{
    .{ .name = "sprite" },
    .{ .name = "composite" },
    .{ .name = "light" },
    .{ .name = "light2d" },
    .{ .name = "fog" },
    .{ .name = "post" },
    .{ .name = "bloom" },
    .{ .name = "fxaa" },
    .{ .name = "debugview" },
    .{ .name = "debugline" },
    .{ .name = "depth", .three_d = true },
    .{ .name = "pbr", .three_d = true },
    .{ .name = "tonemap", .three_d = true },
    .{ .name = "ssao", .three_d = true },
    .{ .name = "taa", .three_d = true },
    .{ .name = "resample", .three_d = true },
    .{ .name = "velocity", .three_d = true },
    .{ .name = "scene_copy", .three_d = true },
    .{ .name = "depth_resolve", .three_d = true },
    .{ .name = "ssr", .three_d = true },
    .{ .name = "ssil", .three_d = true },
    .{ .name = "glow", .three_d = true },
    .{ .name = "dof", .three_d = true },
    .{ .name = "exposure", .three_d = true },
    .{ .name = "sky", .three_d = true },
    .{ .name = "envfilter", .three_d = true },
    .{ .name = "probe", .three_d = true },
    .{ .name = "terrain", .three_d = true },
    .{ .name = "cluster", .three_d = true, .compute = true },
    .{ .name = "morph", .three_d = true, .compute = true },
    .{ .name = "skin", .three_d = true, .compute = true },
    .{ .name = "volfog", .three_d = true, .compute = true },
    .{ .name = "sdfgi", .three_d = true, .compute = true },
    .{ .name = "particles", .three_d = true },
    .{ .name = "particles_sim", .compute = true },
    .{ .name = "particles_trail", .three_d = true, .compute = true },
    .{ .name = "trails", .three_d = true },
    .{ .name = "particles2d" },
};

fn shdcDependency(sh: *Enginex, sokol_dep: *Build.Dependency) *Build.Dependency {
    return sh.shdc orelse blk: {
        sh.shdc = sokol_dep.builder.dependency("shdc", .{});
        break :blk sh.shdc.?;
    };
}

fn shaderOutput(eb: *Build, sh: *Enginex, sh_def: Shader) Build.LazyPath {
    if (sh.shader_out.get(sh_def.name)) |p| return p;
    // The 3D shaders target the desktop backends. A compute shader needs GL 4.3 (glsl430).
    // Every shader also gets SPIR-V for the Vulkan backend.
    const slang: sokol.shdc.Slang = if (sh_def.compute)
        .{ .glsl430 = true, .metal_macos = true, .hlsl5 = true, .spirv_vk = true }
    else if (sh_def.three_d)
        .{ .glsl410 = true, .metal_macos = true, .hlsl5 = true, .spirv_vk = true }
    else
        slang_2d;
    const out = sh.compileShader(.{ .owner = eb, .input = eb.path(eb.fmt("src/shaders/{s}.glsl", .{sh_def.name})), .name = sh_def.name, .slang = slang });
    sh.shader_out.put(eb.allocator, sh_def.name, out) catch @panic("oom");
    return out;
}

const slang_2d: sokol.shdc.Slang = .{ .glsl410 = true, .glsl300es = true, .metal_macos = true, .hlsl5 = true, .wgsl = true, .spirv_vk = true };

fn createEngineModule(b: *Build, eb: *Build, sh: *Enginex, c: Config) *Build.Module {
    const target = c.target;
    const optimize = c.optimize;
    const tos = target.result.os.tag;
    const has3d = c.profile.has3d();
    // The Vulkan C code of the engine (gpu_timer_vk.c) is compiled and linked: a native build or a
    // linked Linux cross build, not a compile check without the Vulkan headers.
    const vulkan = c.backend == .vulkan;
    const vk_native = vulkan and c.link and tos == .linux;

    const dep_sokol = eb.dependency("sokol", .{
        .target = target,
        .optimize = optimize,
        .vulkan = vulkan,
        .dont_link_system_libs = !c.link,
        .with_sokol_imgui = c.editor,
    });
    const sokol_mod = if (c.link) dep_sokol.module("sokol") else eb.createModule(.{
        .root_source_file = dep_sokol.path("src/sokol/sokol.zig"),
        .target = target,
        .optimize = optimize,
    });
    const dep_cimgui: ?*Build.Dependency = if (c.editor) eb.dependency("cimgui", .{ .target = target, .optimize = optimize }) else null;
    // sokol_imgui.c includes cimgui.h, so the C library of sokol needs the docking headers.
    if (dep_cimgui) |ci| dep_sokol.artifact("sokol_clib").root_module.addIncludePath(ci.path("src-docking"));

    const shdc_dep = shdcDependency(sh, dep_sokol);

    const options = b.addOptions();
    options.addOption(bool, "vulkan", vulkan);
    options.addOption(bool, "vk_native", vk_native);
    options.addOption(bool, "profiler", c.profiler);
    options.addOption(u32, "chunk_kib", sh.chunk_kib);
    options.addOption(bool, "editor", c.editor);
    options.addOption(bool, "debug_draw", c.debug_draw);
    options.addOption(bool, "dim3d", has3d);
    options.addOption(bool, "has_smaa", c.smaa);
    options.addOption([]const u8, "project_dir", if (c.shipping) "" else if (c.project_dir) |p| absolute(b, p) else "");
    options.addOption([]const u8, "game_root", if (c.shipping) "" else if (c.game_root) |p| absolute(b, p) else "");
    options.addOption([]const u8, "rebuild", if (c.shipping or c.run_step == null) "" else rebuildSpec(sh.b, c.run_step.?));
    options.addOption([]const u8, "assets_dir", if (c.assets) |a| (if (c.shipping) "" else absolute(b, a)) else "");
    if (c.editor) {
        options.addOption([]const u8, "shdc_path", absolute(b, shdc_dep.path(shdcSubPath(b))));
        options.addOption([]const u8, "shader_dir", absolute(b, eb.path("src/shaders")));
    } else {
        options.addOption([]const u8, "shdc_path", "");
        options.addOption([]const u8, "shader_dir", "");
    }

    const tp_c = b.addTranslateC(.{
        .root_source_file = eb.path("third_party/third_party.h"),
        .target = target,
        .optimize = optimize,
    });
    tp_c.addIncludePath(eb.path("third_party"));

    const mod = b.createModule(.{
        .root_source_file = eb.path("src/enginex.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = if (c.shipping) true else null,
        .imports = &.{
            .{ .name = "sokol", .module = sokol_mod },
            .{ .name = "box2d", .module = eb.dependency("box2d", .{ .target = target, .optimize = optimize }).module("box2d") },
            .{ .name = "build_options", .module = options.createModule() },
            .{ .name = "cdeps", .module = tp_c.createModule() },
            .{ .name = "shader_stage", .module = eb.createModule(.{ .root_source_file = eb.path("enginex-build/shader_stage.zig") }) },
        },
    });

    for (shaders) |s| {
        if (s.three_d and !has3d) continue;
        const sm = b.createModule(.{
            .root_source_file = shaderOutput(eb, sh, s),
            .imports = &.{.{ .name = "sokol", .module = sokol_mod }},
        });
        mod.addImport(b.fmt("shd_{s}", .{s.name}), sm);
    }

    if (has3d) addThreeD(b, eb, sh, c, mod);
    if (c.smaa) addSmaa(b, eb, sh, mod, c);
    if (c.editor) mod.addImport("field_docs", fieldDocs(b, eb, sh, c.game_root));
    if (dep_cimgui) |ci| {
        mod.addImport("cimgui", ci.module("cimgui_docking"));
        if (has3d) addGizmo(b, eb, mod, ci);
    }
    mod.addIncludePath(eb.path("third_party"));
    mod.addCSourceFile(.{ .file = eb.path("third_party/third_party.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    mod.addIncludePath(eb.path("src/gamepad"));
    mod.addIncludePath(eb.path("src/profiler"));
    if (tos == .macos) {
        mod.addCSourceFile(.{ .file = eb.path("src/gamepad/gamepad_macos.m"), .flags = &.{"-fobjc-arc"} });
        mod.addCSourceFile(.{ .file = eb.path("src/profiler/gpu_timer_macos.m"), .flags = &.{"-fobjc-arc"} });
        mod.linkFramework("GameController", .{});
        mod.linkFramework("Foundation", .{});
        mod.linkFramework("Metal", .{});
    } else {
        const gamepad_file = if (tos == .windows) "gamepad_windows.c" else if (tos == .linux) "gamepad_linux.c" else "gamepad_none.c";
        mod.addCSourceFile(.{ .file = eb.path(eb.fmt("src/gamepad/{s}", .{gamepad_file})), .flags = &.{} });
        // OpenGL on Linux has GL_TIME_ELAPSED queries; Direct3D 11 has none yet. Vulkan on Linux
        // has timestamp queries and a swapchain readback (gpu_timer_vk.c), which need the Vulkan
        // headers, so cross checks without a sysroot use the stub.
        const linux = tos == .linux;
        const timer_file = if (linux and vk_native) "gpu_timer_vk.c" else if (linux and c.backend == .gl) "gpu_timer_gl.c" else "gpu_timer_none.c";
        if (std.mem.eql(u8, timer_file, "gpu_timer_vk.c")) {
            mod.linkSystemLibrary("vulkan", .{});
            mod.addIncludePath(eb.path("src/platform"));
            mod.addCSourceFile(.{ .file = eb.path("src/platform/offscreen_vk.c"), .flags = &.{} });
        }
        mod.addCSourceFile(.{ .file = eb.path(eb.fmt("src/profiler/{s}", .{timer_file})), .flags = &.{} });
    }
    return mod;
}

fn fieldDocs(b: *Build, eb: *Build, sh: *Enginex, game_root: ?Build.LazyPath) *Build.Module {
    const tool = sh.field_docs_tool orelse blk: {
        sh.field_docs_tool = eb.addExecutable(.{ .name = "field_docs_gen", .root_module = eb.createModule(.{
            .root_source_file = eb.path("enginex-build/field_docs_gen.zig"),
            .target = eb.graph.host,
            .optimize = .ReleaseSafe,
            .link_libc = true,
        }) });
        break :blk sh.field_docs_tool.?;
    };
    const run = b.addRunArtifact(tool);
    const out = run.addOutputFileArg("field_docs.zig");
    _ = run.addDepFileOutputArg("field_docs.d");
    run.addFileArg(eb.path("src/enginex.zig"));
    if (game_root) |root| run.addFileArg(root);
    return b.createModule(.{ .root_source_file = out });
}

/// Jolt with its C wrapper, cgltf and meshoptimizer: what a 2D game leaves out.
fn addThreeD(b: *Build, eb: *Build, sh: *Enginex, c: Config, mod: *Build.Module) void {
    const key = joltKey(c);
    const jolt = sh.jolt.get(key) orelse blk: {
        const built = build_jolt.add(b, eb, .{ .target = c.target, .optimize = c.optimize });
        sh.jolt.put(eb.allocator, key, built) catch @panic("oom");
        break :blk built;
    };
    mod.addImport("joltc", jolt.c);
    mod.linkLibrary(jolt.lib);
    const gltf_c = b.addTranslateC(.{
        .root_source_file = eb.path("third_party/cgltf.h"),
        .target = c.target,
        .optimize = c.optimize,
    });
    gltf_c.addIncludePath(eb.path("third_party"));
    mod.addImport("cgltf", gltf_c.createModule());
    mod.addCSourceFile(.{ .file = eb.path("third_party/cgltf.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    mod.linkLibrary(build_meshopt.add(b, eb, .{ .target = c.target, .optimize = c.optimize }));
    addNav(b, eb, mod, c);
    addFsr2(b, eb, sh, mod);
}

fn addNav(b: *Build, eb: *Build, mod: *Build.Module, c: Config) void {
    const recast = build_recast.add(b, eb, .{ .target = c.target, .optimize = c.optimize });
    mod.linkLibrary(recast.lib);
    mod.link_libcpp = true;
    for (recast.include) |inc| mod.addIncludePath(inc);
    mod.addCSourceFile(.{ .file = eb.path("src/nav3d/shim.cpp"), .flags = build_recast.compile_flags });
    mod.addIncludePath(eb.path("src/nav3d"));
    const shim_c = b.addTranslateC(.{
        .root_source_file = eb.path("src/nav3d/shim.h"),
        .target = c.target,
        .optimize = c.optimize,
    });
    mod.addImport("nav_shim", shim_c.createModule());
}

const fsr2_passes = [_][]const u8{ "reconstruct_previous_depth", "depth_clip", "lock", "accumulate", "rcas", "compute_luminance_pyramid" };

/// AMD FidelityFX Super Resolution 2 (the `fsr2` package, MIT): its six compute shaders compiled
/// with sokol-shdc from the wrappers in the package, importable as `shd_fsr2_<pass>`. Only 3D
/// projects fetch the package.
fn addFsr2(b: *Build, eb: *Build, sh: *Enginex, mod: *Build.Module) void {
    const dep = eb.dependency("fsr2", .{});
    const sokol_mod = mod.import_table.get("sokol").?;
    for (fsr2_passes) |name| {
        const run = eb.addRunFile(sh.shdc.?.path(shdcSubPath(eb)));
        run.addArgs(&.{ "-l", "glsl430:metal_macos:hlsl5:spirv_vk", "-f", "sokol_zig", "--reflection", "--no-log-cmdline", "--input" });
        run.addFileArg(dep.path(eb.fmt("src/ffx-fsr2-api/shaders/sokol/ffx_fsr2_{s}_pass_sokol.glsl", .{name})));
        // The wrapper includes these; sokol-shdc reads them itself, so tell the cache.
        for ([_][]const u8{ "ffx_fsr2_sokol_prelude.h", "ffx_fsr2_callbacks_sokol.h" }) |inc| {
            run.addFileInput(dep.path(eb.fmt("src/ffx-fsr2-api/shaders/sokol/{s}", .{inc})));
        }
        run.addArg("--output");
        const out = run.addOutputFileArg(eb.fmt("fsr2_{s}.glsl.zig", .{name}));
        const sm = b.createModule(.{
            .root_source_file = out,
            .imports = &.{.{ .name = "sokol", .module = sokol_mod }},
        });
        mod.addImport(b.fmt("shd_fsr2_{s}", .{name}), sm);
    }
}

/// SMAA 1x (the `smaa` package, MIT): its shaders compiled with sokol-shdc from the wrapper in the
/// package as `shd_smaa`, and the area and search textures as C arrays (`smaa_area`,
/// `smaa_search`).
fn addSmaa(b: *Build, eb: *Build, sh: *Enginex, mod: *Build.Module, c: Config) void {
    const dep = eb.dependencyLazy("smaa", .{}) catch return;
    const sokol_mod = mod.import_table.get("sokol").?;
    const run = eb.addRunFile(sh.shdc.?.path(shdcSubPath(eb)));
    run.addArgs(&.{ "-l", "glsl410:metal_macos:hlsl5:spirv_vk", "-f", "sokol_zig", "--reflection", "--no-log-cmdline", "--input" });
    run.addFileArg(dep.path("sokol/smaa.glsl"));
    // The wrapper includes SMAA.hlsl; sokol-shdc reads it itself, so tell the cache.
    run.addFileInput(dep.path("SMAA.hlsl"));
    run.addArg("--output");
    const out = run.addOutputFileArg("smaa.glsl.zig");
    mod.addImport("shd_smaa", b.createModule(.{
        .root_source_file = out,
        .imports = &.{.{ .name = "sokol", .module = sokol_mod }},
    }));
    for ([_][]const u8{ "AreaTex", "SearchTex" }, [_][]const u8{ "smaa_area", "smaa_search" }) |header, name| {
        const tc = b.addTranslateC(.{
            .root_source_file = dep.path(eb.fmt("Textures/{s}.h", .{header})),
            .target = c.target,
            .optimize = c.optimize,
        });
        mod.addImport(name, tc.createModule());
    }
}

fn joltKey(c: Config) u64 {
    const t = c.target.result;
    var h = std.hash.Wyhash.init(0);
    h.update(std.mem.asBytes(&t.cpu.arch));
    h.update(std.mem.asBytes(&t.os.tag));
    h.update(std.mem.asBytes(&t.abi));
    h.update(std.mem.asBytes(&c.optimize));
    h.update(t.cpu.model.name);
    h.update(std.mem.asBytes(&t.cpu.features.ints));
    return h.final();
}

/// ImGuizmo (C++, compiled against the same Dear ImGui sources as dcimgui) and the C shim the editor
/// calls it through. Editor builds only.
fn addGizmo(b: *Build, eb: *Build, mod: *Build.Module, ci: *Build.Dependency) void {
    _ = b;
    const gz = eb.dependency("imguizmo", .{});
    mod.link_libcpp = true;
    const flags: []const []const u8 = &.{ "-std=c++17", "-fno-sanitize=undefined" };
    mod.addCSourceFile(.{ .file = gz.path("src/ImGuizmo.cpp"), .flags = flags });
    mod.addCSourceFile(.{ .file = eb.path("src/editor/gizmo_shim.cpp"), .flags = flags });
    for ([_]Build.LazyPath{ ci.path("src-docking"), gz.path("src"), eb.path("src/editor") }) |inc| mod.addIncludePath(inc);
}
