//! The game runner: `runGame(Game, init, options)` parses the standard flags, makes the world, the scene
//! registry and the scene sources, loads the scene, hosts the editor and runs the app loop, calling typed
//! callbacks of the game type. It is the only way to run a game.
//!
//! The game type `G` is any struct. Everything below is optional unless said:
//!
//!     pub const components = .{ Mover, Enemy };            // the game's own components; the engine's are
//!                                                          // `scene.builtin_components`, listing one is a compile error
//!     pub const actions = .{AddPoints};                    // the game's own rule actions, each registered with
//!                                                          // `behaviour.registerAction` before a scene loads
//!     pub const Flags = struct { demo: bool = false };     // the game's own flags: `--demo`, `--shot-tick=3`
//!     pub fn install(ctx: *Ctx[, flags: Flags]) void       // tier 1: world made, scene not loaded yet
//!     pub fn create(o: struct { gpa: Allocator, ctx: *Ctx[, flags: Flags] }) !*G // allocates the game with `o.gpa`; the scene is loaded
//!     pub fn destroy(g: *G) void                           // frees what `create` made, `g` too; required with `create`
//!     pub fn sceneLoaded(g: *G, ctx: *Ctx) void            // after start, `ctx.reloadScene`, every editor rebuild (a
//!                                                          // failed one too), a tick that changed `ctx.scenes`, and
//!                                                          // a rule's `change_scene`, once the world has updated;
//!                                                          // the runner propagates the transforms after it
//!     pub fn tick(g: *G, ctx: *Ctx, dt: f32) void          // fixed tick; the world updates after it
//!     pub fn render(g: *G, ctx: *Ctx, alpha: f32) void     // after the render hooks of the world ran: HUD, overlays
//!
//! A `G` without `create` is made as `.{}` by the runner with `ctx.gpa` and freed by it. The game is a
//! pointer from `create` on, and its address never changes.
//!
//!     pub fn tool(ctx: *Ctx[, flags: Flags]) ?u8           // before any window; a code ends the run
//!     pub fn configure(cfg: *app.Config[, flags: Flags]) void // last word on the app config
//!     pub fn wantsShots(flags: Flags) bool                 // the run takes screenshots without `--shots`
//!     pub fn graphName(ctx: *Ctx[, flags: Flags]) []const u8 // the render graph, when a flag picks it
//!     pub fn sceneName(ctx: *Ctx[, flags: Flags]) ?[]const u8 // the scene, when a flag picks it; null keeps the start scene;
//!                                                          // `--start-scene` comes before it
//!     pub fn configureEditor(o: *editor.Options[, flags: Flags]) void // scripts and scene path; runs before the game exists
//!     pub fn editorScript(g: *G) ?editor.ScriptHook        // the hook of a session `configureEditor` set to `.from_game`
//!     pub fn editorHost(g: *G) editor.Host                 // a game whose editor host is another type's
//!     pub fn editorFinalize(g: *G, ctx: *Ctx, e: ecs.Entity) editor.Rebuild   // and the other `editor*`
//!                                                                              // methods of `editor/host.zig`,
//!                                                                              // each with `ctx` after `g`
//!
//! The window, the canvas, the start scene and the bindings of the input actions are in `project.zon` in the
//! project folder (`project.zig`). The runner reads it when the game starts, so a change needs no rebuild.
//! After the game is made, each action of the file is bound in every `input.ActionMap` field of the game
//! whose enum has it. The runner updates every such field from `ctx.input` once per tick, before `tick` and
//! the systems run. A map the game holds elsewhere, in a struct it points to, is updated by its owner.
//!
//! Tier 1 (`project.zon` has a `.start_scene`): the runner owns the world and its `scene.Scenes`, `ctx.scenes`,
//! and loads the start scene into it first. The game changes, loads and unloads scene files with it between ticks.
//! `ctx.reloadScene` makes the world again and loads every file `ctx.scenes` holds, in order. An editor
//! rebuild does the same with the active tab's file from the editor's text, except that a prefab tab
//! loads only its instance, and a scene tab whose file is not held takes the place of the file the last
//! scene tab edited, or of the first file held, or loads alone when none is. Entity handles do not
//! survive a rebuild, so a game refreshes them in `sceneLoaded`. Outside edit mode (Stop) the editor
//! loads the files of its last rebuild in edit mode, the one Play made. In an editor session the tab's
//! file stays loaded: when `sceneLoaded` changed away from it, the runner loads it again in place of the
//! first file held, except in the rebuild that starts Play, which keeps what `sceneLoaded` did.
//! From `create` on, the game is the resource `G` of every world the runner makes (`World.borrowResource`), so a
//! system reaches it with `ecs.Res(G)` or `ecs.ResMut(G)`. Each `input.ActionMap(A)` field of the game is a
//! resource too, so a system takes `ecs.Res(input.ActionMap(A))`; two fields of one map type do not compile.
//! The world also has `input.Actions`, a view of every
//! `input.ActionMap` field of the game by action name, which the `OnAction` rules of `behaviour` read, and the
//! game's `input.State`, from which the buttons of `ui` read the mouse, and the run's `scene.Prefabs`, from
//! which `ecs.Commands.instantiate` makes prefabs.
//! `install` runs before `create` on the first world, so a system added there first runs in the first tick,
//! with the game there.
//!
//! Tier 2 (no `.start_scene`): the game owns its world; the runner gives flags, config, embedded files, modes
//! and editor wiring (`configureEditor` sets `scene_path`; the host is the game's `editorHost`, or its
//! `editor*` methods when it has `editorWorld`). A tier 2 host has `editorFiles(g: *G) *scene.Source`, or
//! it does not compile: the slot its `Prefabs` read ahead of its own files (`editor/host.zig`). A game
//! that reads through `ctx.source` returns `ctx.editor_files`. A tier 2 game whose systems reach it calls
//! `world.borrowResource(G, g)` on each world it makes, and `world.borrowResource(input.ActionMap(A), &g.map)`
//! for each map its systems read, and `world.borrowResource(scene.Prefabs, &prefabs)` when its systems
//! instantiate prefabs.
const app = @import("app.zig");
const Assets = @import("Assets.zig");
const audio = @import("audio.zig");
const behaviour = @import("behaviour.zig");
const build_options = @import("build_options");
const cpu = @import("platform/cpu.zig");
const data_files = @import("data_files.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const input = @import("input.zig");
const log = @import("log.zig");
const loop = @import("loop.zig");
const m = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const profile = @import("profile.zig");
const profiler = @import("profiler.zig");
const project_mod = @import("project.zig");
const report_mod = @import("report.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const transform = @import("transform.zig");
const physics3d = if (profile.has3d) @import("physics3d/physics3d.zig") else struct {};
const editor = if (build_options.editor) @import("editor/api.zig") else struct {};
const runner_editor = if (build_options.editor) @import("runner_editor.zig") else struct {};
const Editor = if (build_options.editor) @import("editor/Editor.zig") else struct {};

pub const Mode = enum { play, headless, offscreen, editor };

/// The flags every game takes. `--name=value` or `--name`; `-` and `_` are the same in a field name.
pub const StdFlags = struct {
    /// Prints the flags of the game, these and its own, and exits with code 0.
    help: bool = false,
    /// `error` (the default), `warn`, `info` or `debug`: see `log.zig`. `ENGINEX_VERBOSITY` sets it for a run that has no flag.
    verbosity: ?[:0]const u8 = null,
    /// The folder the game reads its assets from. Without it the game looks in the folder the build named,
    /// then in `assets` next to the executable and, in a shipping build, in `assets` in the working directory.
    assets: ?[:0]const u8 = null,
    /// Runs the game with no window, no GPU and no sound, as fast as the CPU allows.
    headless: bool = false,
    /// Quit after this many ticks; with `--bench` the number of measured frames.
    frames: ?u32 = null,
    /// Every rendered frame runs exactly one tick and the wall clock is ignored, so two runs with the same
    /// seed and input draw the same images.
    lockstep: bool = false,
    /// Worker threads of the world: 0 runs everything on the calling thread. Absent: `Options.workers`.
    /// A tier 1 game gets it in its world and prints `ecs: N worker threads (--workers)` at start; a tier 2
    /// game reads it from `ctx.flags` when it makes its world.
    workers: ?u32 = null,
    /// Draws on the GPU with no window and no display server, in lockstep, with no input and no sound.
    /// On a backend that cannot (OpenGL, Direct3D 11) it opens a window; `--verbosity=warn` says why.
    offscreen: bool = false,
    /// Opens the scene editor on the game. The build needs the editor (`-Deditor`, on in Debug builds).
    editor: bool = false,
    /// With `--editor`: the editor opens with the first entity of this name selected and framed in the Scene view.
    select: ?[:0]const u8 = null,
    /// The scene to start on, relative to the project folder, in place of the start scene of `project.zon`.
    /// For a game whose `project.zon` names a start scene.
    start_scene: ?[:0]const u8 = null,
    /// The render graph file to load from disk instead of the one the game names.
    graph: ?[:0]const u8 = null,
    /// The folder screenshots go into. It is made when it does not exist. Without it `ctx.shot` does nothing.
    shots: ?[:0]const u8 = null,
    /// Render frames (1 is the first) to screenshot into `shots`, as `1,30,60`; the run quits after the last.
    shot_frames: ?[:0]const u8 = null,
    /// The window size in points, as `1600x900`. It also turns off high-DPI drawing.
    res: ?[:0]const u8 = null,
    /// With `--lockstep` or `--offscreen`, and screenshots: draw at this many pixels per point. Absent: `Options.shot_scale`.
    scale: ?u32 = null,
    /// Draws one pixel per point: no high-DPI drawing, and lockstep screenshots at scale 1.
    lowdpi: bool = false,
    /// Writes a profiler report to this JSON file after `--warmup` frames and `--frames` measured frames
    /// (600 by default), then quits. The build needs the profiler.
    bench: ?[:0]const u8 = null,
    /// With `--bench`: the frames to run before measuring. Absent: 60.
    warmup: ?u32 = null,
    /// Asks the backend not to wait for the display's refresh.
    no_vsync: bool = false,
    /// With `--no-vsync` on Metal: renders frames as fast as it can instead of once per display refresh.
    unthrottled: bool = false,
    /// With `--verbosity=info`: prints how long the run took to its first presented frame, and the time of each
    /// startup phase.
    report_startup: bool = false,
    /// Prints the path of the game's executable and exits with code 0. The editor's Rebuild and restart
    /// runs the build with it to learn where the rebuilt game is.
    exe_path: bool = false,
    /// Rewrites this scene or prefab file in the canonical form the editor saves, then exits.
    scene_fmt: ?[:0]const u8 = null,
    /// Fails, naming the file, when `--scene-fmt` would change it, or when the game cannot read part of it (an unknown component or field, a missing prefab). Writes nothing.
    scene_check: ?[:0]const u8 = null,
    /// Rewrites this render graph file in canonical form, then exits.
    graph_fmt: ?[:0]const u8 = null,
    /// Fails, naming the file, when `--graph-fmt` would change it. Writes nothing.
    graph_check: ?[:0]const u8 = null,

    /// The mode a run with these flags has. `backend_can_offscreen` is `gfx.offscreenSupported()`:
    /// `--offscreen` on a backend that needs a window opens one, and the mode is `.play`.
    pub fn mode(f: StdFlags, o: struct { backend_can_offscreen: bool }) Mode {
        if (f.editor) return .editor;
        if (f.headless) return .headless;
        if (f.offscreen and loop.offscreenBlocker(.{ .backend_can = o.backend_can_offscreen }) == null) return .offscreen;
        return .play;
    }
};

pub const EditorTweaks = struct {
    new_entity_components: []const []const u8 = &.{"Transform2D"},
    grid: ?f32 = null,
    world_layer: []const u8 = "world",
};

pub const Options = struct {
    /// The name of the per-user data folder, and the window title when `project.zon` gives none.
    name: [:0]const u8,
    /// The render graph file, found in `files` and, in a build with a project folder, on disk.
    graph: []const u8 = "render.zon",
    /// The game's own shader programs, `gfx.Program.of` of a module of `Game.addShader`. A material names one by its
    /// `@program` name. A name that starts with `builtin:`, which the engine's names do, fails init with `ReservedName`,
    /// and two programs of one name with `DuplicateName`.
    shaders: []const gfx.Program = &.{},
    /// The project files compiled in: `@import("game_files").files`, made by `addGame`.
    files: []const scene.EmbeddedFile = &.{},
    /// false: the game has no assets folder, so a run without `--assets` does not look for one.
    assets: bool = true,
    /// Reads the asset files of a platform with its own file system. Null reads them below the asset folder.
    asset_io: ?fileio.AssetIo = null,
    /// A texture of a model larger than this is halved until it fits.
    max_texture_size: u32 = 2048,
    /// The side of a decal texture, a power of two.
    decal_size: u32 = 512,
    /// The most GPU buffers the run holds at once. A model that does not fit, past `render3d.assets.PoolNeed.reserve`,
    /// is reported once, with the pool and its size, and draws nothing.
    buffer_pool_size: u32 = gfx.default_buffer_pool_size,
    /// The most GPU images the run holds at once. A model that does not fit, past `render3d.assets.PoolNeed.reserve`,
    /// is reported once, with the pool and its size, and draws nothing.
    image_pool_size: u32 = gfx.default_image_pool_size,
    /// The most GPU views the run holds at once. A model that does not fit, past `render3d.assets.PoolNeed.reserve`,
    /// is reported once, with the pool and its size, and draws nothing.
    view_pool_size: u32 = gfx.default_view_pool_size,
    /// Bytes of uniforms the draws of a frame hold, the editor's Scene and Game views together. The draws whose
    /// number grows with the content and do not fit are skipped, and the first frame that overflows logs one error
    /// with the bytes they needed (see "Uniform buffer" in the render graph manual).
    uniform_buffer_size: u32 = gfx.default_uniform_buffer_size,
    audio: bool = true,
    high_dpi: bool = true,
    loading_frame: bool = false,
    /// Worker threads of the world when `--workers` is absent. null: the engine default.
    workers: ?u32 = null,
    /// `.game`: the game's `tick` calls `world.update` itself.
    world_update: enum { after_tick, game } = .after_tick,
    /// Pixels per point of a lockstep screenshot run (`--scale` overrides, `--lowdpi` makes it 1).
    shot_scale: i32 = 2,
    editor: EditorTweaks = .{},
};

pub const Ctx = struct {
    gpa: std.mem.Allocator,
    /// Tier 1 only. Its address does not change when the editor reloads the scene.
    world: *ecs.World,
    registry: *scene.Registry,
    prefabs: *scene.Prefabs,
    /// Disk (in a build with a project folder) over the embedded files. In an editor session the files
    /// the editor serves from memory come first.
    source: scene.Source,
    /// The slot `source` reads first in an editor session. A game that is its own editor host and builds
    /// its `Prefabs` from `source` returns it from `editorFiles`.
    editor_files: *scene.Source,
    /// Tier 1 only. The scene files loaded into `world`: the runner loads the start scene (or `sceneName`)
    /// first, and the game changes, loads and unloads files with it between ticks. A rebuild loads them
    /// again; the module doc says how an editor rebuild differs.
    scenes: *scene.Scenes,
    input: *input.State,
    audio: *audio.Mixer,
    gfx: *gfx.Gfx,
    assets: *Assets,
    /// What `project.zon` holds, or the defaults for a game with no file.
    project: *const project_mod.Project,
    run: *app.Run,
    mode: Mode,
    lockstep: bool,
    flags: StdFlags,
    args: []const [:0]const u8,
    reload_requested: bool = false,

    /// Tier 1: after this tick the runner makes the world again and loads again every file `scenes`
    /// holds, in order. The file the last editor rebuild or `Harness.reload` gave a text for loads from
    /// that text, not from the file. Entity handles and the `LoadResult` pointers of `scenes` do not
    /// survive; `sceneLoaded` runs after.
    pub fn reloadScene(ctx: *Ctx) void {
        ctx.reload_requested = true;
    }

    /// The canvas size of this frame in canvas units: the size of a screen-space layer such as the HUD, whose
    /// top left is 0, 0. A world layer at zoom `z` shows this size over `z` in world units.
    pub fn canvasSize(ctx: *const Ctx) m.Vec2 {
        return ctx.gfx.frame.canvas;
    }

    /// The canvas point under the mouse, in canvas units. Outside the canvas, on a bar, it is below 0 or
    /// past `canvasSize`.
    pub fn mouseCanvas(ctx: *const Ctx) m.Vec2 {
        return ctx.gfx.canvasPoint(ctx.input.mousePos());
    }

    pub fn quit(ctx: *Ctx, code: u8) void {
        ctx.run.requestQuit(code);
    }

    /// An error line, recorded in the world's `report.Reports`. A game prints it to stderr, and the editor
    /// shows it in its console. In a `Harness` it is only recorded.
    pub fn report(ctx: *Ctx, comptime fmt: []const u8, args: anytype) void {
        report_mod.add(ctx.world, fmt, args);
    }

    /// The last line `report` recorded in this world, or null.
    pub fn lastReport(ctx: *Ctx) ?[]const u8 {
        return report_mod.last(ctx.world);
    }

    /// Saves the next frame as `<shots folder>/<name>.png`. Does nothing without `--shots`.
    pub fn shot(ctx: *Ctx, name: []const u8) void {
        const dir = ctx.flags.shots orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.mem.print(&buf, "{s}/{s}.png", .{ dir, name }) catch return;
        ctx.gfx.requestScreenshot(path);
    }
};

fn tryCall(f: anytype, args: anytype) !void {
    const result = @call(.auto, f, args);
    if (@typeInfo(@TypeOf(result)) == .error_union) try result;
}

fn dashed(comptime s: []const u8) *const [s.len:0]u8 {
    const out = comptime blk: {
        var b: [s.len:0]u8 = undefined;
        for (s, 0..) |c, i| b[i] = if (c == '_') '-' else c;
        b[s.len] = 0;
        break :blk b;
    };
    return &out;
}

fn parseValue(T: type, out: *T, val: ?[]const u8) bool {
    switch (@typeInfo(T)) {
        .bool => {
            const v = val orelse {
                out.* = true;
                return true;
            };
            if (std.mem.eql(u8, v, "true") or std.mem.eql(u8, v, "1")) out.* = true else if (std.mem.eql(u8, v, "false") or std.mem.eql(u8, v, "0")) out.* = false else return false;
            return true;
        },
        .int => {
            out.* = std.fmt.parseInt(T, val orelse return false, 10) catch return false;
            return true;
        },
        .float => {
            out.* = std.fmt.parseFloat(T, val orelse return false) catch return false;
            return true;
        },
        .@"enum" => {
            out.* = std.meta.stringToEnum(T, val orelse return false) orelse return false;
            return true;
        },
        .optional => |o| {
            var inner: o.child = undefined;
            if (!parseValue(o.child, &inner, val)) return false;
            out.* = inner;
            return true;
        },
        .pointer => {
            const v = val orelse "";
            out.* = @ptrCast(v);
            return true;
        },
        else => @compileError("runner: a flag field of type " ++ @typeName(T) ++ " is not supported"),
    }
}

fn setFlag(S: type, out: *S, who: []const u8, name: []const u8, val: ?[]const u8) bool {
    const info = @typeInfo(S).@"struct";
    inline for (info.field_names, info.field_types) |fname, ft| {
        if (std.mem.eql(u8, dashed(fname), name)) {
            if (!parseValue(ft, &@field(out, fname), val)) {
                log.err("{s}: --{s} does not take the value '{s}'\n", .{ who, name, val orelse "" });
                std.process.exit(2);
            }
            return true;
        }
    }
    return false;
}

fn printNames(S: type) void {
    inline for (@typeInfo(S).@"struct".field_names) |fname| log.err(" --{s}", .{dashed(fname)});
}

fn checkClash(G: type) void {
    if (!@hasDecl(G, "Flags")) return;
    @setEvalBranchQuota(1_000_000);
    inline for (@typeInfo(G.Flags).@"struct".field_names) |gn| {
        inline for (@typeInfo(StdFlags).@"struct".field_names) |sn| {
            if (comptime std.mem.eql(u8, gn, sn)) @compileError("runner: the flag --" ++ dashed(gn) ++ " is a standard flag");
        }
    }
}

fn GameFlags(G: type) type {
    return if (@hasDecl(G, "Flags")) G.Flags else struct {};
}

fn parseArgs(G: type, who: []const u8, args: []const [:0]const u8, std_flags: *StdFlags, game_flags: *GameFlags(G)) void {
    for (args[1..]) |a| {
        const bad = !std.mem.startsWith(u8, a, "--") or a.len < 3;
        const body = if (bad) a else a[2..];
        const eq = std.mem.findScalar(u8, body, '=');
        const name = if (eq) |i| body[0..i] else body;
        const val: ?[]const u8 = if (eq) |i| body[i + 1 ..] else null;
        if (!bad and (setFlag(StdFlags, std_flags, who, name, val) or setFlag(GameFlags(G), game_flags, who, name, val))) continue;
        log.err("{s}: unknown flag {s}\nflags:", .{ who, a });
        printNames(StdFlags);
        printNames(GameFlags(G));
        log.err("\n", .{});
        std.process.exit(2);
    }
    if (std_flags.verbosity) |v| {
        log.set(log.parse(v) orelse {
            log.err("{s}: unknown verbosity {s}; the levels are {s}\n", .{ who, v, log.names });
            std.process.exit(2);
        });
    }
}

fn splitRes(who: []const u8, r: []const u8) m.Size {
    var it = std.mem.splitScalar(u8, r, 'x');
    const w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
    const h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
    if (w <= 0 or h <= 0) {
        log.err("{s}: --res needs WxH, such as --res=1600x900\n", .{who});
        std.process.exit(2);
    }
    return .{ .w = w, .h = h };
}

fn embeddedFile(files: []const scene.EmbeddedFile, name: []const u8) ?[:0]const u8 {
    for (files) |f| if (std.mem.eql(u8, f.path, name)) return f.bytes;
    return null;
}

const GraphMaterial = std.meta.Child(@FieldType(gfx.GraphSource, "materials"));

fn embeddedMaterials(gpa: std.mem.Allocator, files: []const scene.EmbeddedFile) []const GraphMaterial {
    var list: std.ArrayList(GraphMaterial) = .empty;
    for (files) |f| if (std.mem.endsWith(u8, f.path, data_files.material)) list.append(gpa, .{ .name = f.path, .text = f.bytes }) catch @panic("oom");
    return list.toOwnedSlice(gpa) catch @panic("oom");
}

fn Runner(G: type) type {
    return struct {
        const R = @This();
        const Flags = GameFlags(G);
        const tier1 = true;
        const maps = blk: {
            const info = @typeInfo(G).@"struct";
            var names: [info.field_names.len][]const u8 = undefined;
            var types: [info.field_names.len]type = undefined;
            var n: usize = 0;
            for (info.field_names, info.field_types) |name, T| {
                const is_map = @typeInfo(T) == .@"struct" and @hasDecl(T, "Action") and T == input.ActionMap(T.Action);
                if (!is_map) continue;
                for (names[0..n], types[0..n]) |other, A| {
                    if (A == T.Action) @compileError("runner: the fields ." ++ other ++ " and ." ++ name ++ " of " ++ @typeName(G) ++ " are both input.ActionMap(" ++ @typeName(A) ++ "), and a system names a map by its type, ecs.Res(input.ActionMap(A)): give each map its own action enum");
                }
                names[n] = name;
                types[n] = T.Action;
                n += 1;
            }
            break :blk .{ .names = names[0..n].*, .types = types[0..n].* };
        };
        const action_list = blk: {
            var out: []const u8 = "";
            for (action_names, 0..) |tag, i| out = out ++ (if (i > 0) ", " else "") ++ tag;
            break :blk if (out.len == 0) "none, since no field of the game type is an input.ActionMap" else out;
        };
        /// The actions of the game: the tags of the enum of each `input.ActionMap` field, in order.
        pub const action_names = blk: {
            var out: []const []const u8 = &.{};
            for (maps.types) |A| {
                for (@typeInfo(A).@"enum".field_names) |tag| out = out ++ [_][]const u8{tag};
            }
            break :blk out;
        };

        const Tab = struct {
            path: []u8 = &.{},
            text: ?[:0]u8 = null,
            prefab: bool = false,

            fn deinit(t: *Tab, gpa: std.mem.Allocator) void {
                gpa.free(t.path);
                if (t.text) |x| gpa.free(x);
                t.* = .{};
            }
        };

        gpa: std.mem.Allocator,
        opts: Options,
        project: project_mod.Project,
        project_arena: std.heap.ArenaAllocator,
        collisions_arena: std.heap.ArenaAllocator,
        ctx: Ctx,
        game_flags: Flags,
        game: *G,
        world: ecs.World,
        registry: scene.Registry,
        prefabs: scene.Prefabs,
        disk: scene.DiskSource,
        embedded: scene.EmbeddedSource,
        layered: scene.LayeredSource,
        edited: scene.LayeredSource,
        scenes: scene.Scenes,
        no_scene: scene.LoadResult,
        tab: Tab,
        scene_tab: []u8,
        play_paths: [][]u8,
        seen_generation: u64,
        input: input.State,
        action_views: [maps.names.len]input.Actions.View = undefined,
        audio: *audio.Mixer,
        run: app.Run,
        diag: scene.Diag,
        built: bool,
        checking: bool,
        echo_reports: bool,
        game_ready: bool,
        collisions_checked: bool = false,
        ticks: u32,
        frames: u32,
        max_ticks: ?u32,
        shot_list: [64]u32,
        shot_n: usize,
        materials: []const GraphMaterial,
        editor: ?*(if (build_options.editor) Editor else anyopaque),

        fn hasScene(r: *const R) bool {
            return r.project.start_scene.len != 0 or r.ctx.flags.start_scene != null;
        }

        pub fn sceneFile(r: *R) []const u8 {
            if (r.ctx.flags.start_scene) |s| return s;
            if (@hasDecl(G, "sceneName")) {
                const name = if (@hasDecl(G, "Flags")) G.sceneName(&r.ctx, r.game_flags) else G.sceneName(&r.ctx);
                if (name) |n| return n;
            }
            return r.project.start_scene;
        }

        fn create(o: struct { gpa: std.mem.Allocator, config: Options, mode: Mode, flags: StdFlags, game_flags: Flags, args: []const [:0]const u8 }) !*R {
            var project_arena: std.heap.ArenaAllocator = .init(o.gpa);
            errdefer project_arena.deinit();
            const project_disk: scene.DiskSource = .{ .root = fileio.project_dir };
            const project_embedded: scene.EmbeddedSource = .{ .files = o.config.files };
            const project_files: scene.LayeredSource = .{ .first = project_disk.source(), .second = project_embedded.source() };
            var project_diag: scene.Diag = .{};
            const project = project_mod.Project.load(.{ .gpa = o.gpa, .arena = project_arena.allocator(), .files = project_files.source(), .diag = &project_diag }) catch |err| {
                if (err == error.InvalidProject) log.err("{s}\n", .{project_diag.message()});
                return err;
            };
            inline for (if (@hasDecl(G, "actions")) G.actions else .{}) |T| behaviour.registerAction(T);
            const mixer = try audio.Mixer.create(.{ .gpa = o.gpa });
            errdefer mixer.destroy();
            const stats = try profiler.Stats.create(.{ .gpa = o.gpa });
            errdefer stats.destroy();
            const gx = try gfx.Gfx.create(.{ .gpa = o.gpa, .shaders = o.config.shaders, .headless = o.flags.headless, .view = project.view });
            errdefer gx.destroy();
            const loaded = try Assets.create(.{ .gpa = o.gpa, .io = o.config.asset_io, .max_texture_size = o.config.max_texture_size, .decal_size = o.config.decal_size });
            errdefer loaded.destroy();
            const r = try o.gpa.create(R);
            r.* = .{
                .gpa = o.gpa,
                .opts = o.config,
                .project = project,
                .project_arena = project_arena,
                .collisions_arena = .init(o.gpa),
                .ctx = undefined,
                .game_flags = o.game_flags,
                .game = undefined,
                .world = undefined,
                .registry = scene.Registry.init(scene.gameComponents(if (@hasDecl(G, "components")) G.components else .{})),
                .prefabs = undefined,
                .disk = .{ .root = fileio.project_dir },
                .embedded = .{ .files = o.config.files },
                .layered = undefined,
                .edited = undefined,
                .scenes = undefined,
                .no_scene = .{ .arena = .init(o.gpa), .entities = &.{}, .ids = &.{}, .by_id = .empty, .next_id = 1 },
                .tab = .{},
                .scene_tab = &.{},
                .play_paths = &.{},
                .seen_generation = 0,
                .input = .{},
                .audio = mixer,
                .run = .{ .link = .{ .gpa = o.gpa }, .gfx = gx, .assets = loaded, .profiler = stats },
                .diag = .{},
                .built = false,
                .checking = false,
                .echo_reports = true,
                .game_ready = false,
                .ticks = 0,
                .frames = 0,
                .max_ticks = if (o.flags.bench == null) o.flags.frames else null,
                .shot_list = undefined,
                .shot_n = 0,
                .materials = &.{},
                .editor = null,
            };
            r.run.link.editing = o.mode == .editor;
            r.run.link.debug = &r.run.debug;
            r.run.link.gfx = gx;
            r.run.link.assets = loaded;
            loaded.load_times = &r.run.startup;
            r.layered = .{ .first = r.disk.source(), .second = r.embedded.source() };
            r.edited = .{ .first = scene.Source.none, .second = r.layered.source() };
            r.scenes = scene.Scenes.init(o.gpa, &r.world, &r.prefabs);
            r.ctx = .{
                .gpa = o.gpa,
                .world = &r.world,
                .registry = &r.registry,
                .prefabs = &r.prefabs,
                .source = if (o.mode == .editor) r.edited.source() else r.layered.source(),
                .editor_files = &r.edited.first,
                .scenes = &r.scenes,
                .input = &r.input,
                .audio = mixer,
                .gfx = gx,
                .assets = loaded,
                .project = &r.project,
                .run = &r.run,
                .mode = o.mode,
                .lockstep = o.flags.lockstep,
                .flags = o.flags,
                .args = o.args,
            };
            if (o.flags.shot_frames) |list| {
                var it = std.mem.tokenizeScalar(u8, list, ',');
                while (it.next()) |n| {
                    if (r.shot_n == r.shot_list.len) break;
                    r.shot_list[r.shot_n] = std.fmt.parseInt(u32, n, 10) catch {
                        log.err("{s}: --shot-frames needs numbers like 1,30,60\n", .{o.config.name});
                        std.process.exit(2);
                    };
                    r.shot_n += 1;
                }
            }
            return r;
        }

        fn destroy(r: *R) void {
            r.scenes.deinit();
            r.no_scene.deinit();
            r.audio.destroy();
            r.run.link.deinit();
            r.run.debug.deinit();
            r.run.gfx.destroy();
            r.run.assets.destroy();
            r.run.profiler.destroy();
            r.project_arena.deinit();
            r.collisions_arena.deinit();
            r.gpa.destroy(r);
        }

        fn teardownScene(r: *R) void {
            if (!r.built) return;
            r.prefabs.deinit();
            r.scenes.deinitWorld();
            r.built = false;
        }

        fn echoStderr(_: ?*anyopaque, msg: []const u8) void {
            log.err("{s}\n", .{msg});
        }

        fn echoConsole(ctx: ?*anyopaque, msg: []const u8) void {
            if (comptime !build_options.editor) return;
            const con: *editor.console.Console = @ptrCast(@alignCast(ctx.?));
            con.lines(.err, msg);
        }

        fn installReports(r: *R) void {
            const reports = report_mod.of(&r.world);
            reports.echo = if (r.echo_reports) .{ .call = echoStderr } else null;
            if (comptime !build_options.editor) return;
            const ed = r.editor orelse return;
            if (r.echo_reports) reports.echo = .{ .ctx = &ed.console, .call = echoConsole };
        }

        fn heldPaths(r: *R) [][]u8 {
            const out = r.gpa.alloc([]u8, r.scenes.count()) catch @panic("oom");
            for (out, 0..) |*p, i| p.* = r.gpa.dupe(u8, r.scenes.pathAt(i)) catch @panic("oom");
            return out;
        }

        fn freePaths(r: *R, paths: [][]u8) void {
            for (paths) |p| r.gpa.free(p);
            r.gpa.free(paths);
        }

        fn lendGame(r: *R) void {
            r.world.borrowResource(G, r.game);
            inline for (maps.names, maps.types) |field, A| r.world.borrowResource(input.ActionMap(A), &@field(r.game, field));
            r.world.insertResource(input.Actions{ .maps = &r.action_views });
            r.world.borrowResource(input.State, &r.input);
        }

        fn buildScene(r: *R, paths: []const []const u8) !void {
            r.teardownScene();
            r.world = try ecs.World.init(.{ .gpa = r.gpa, .threads = r.ctx.flags.workers orelse r.opts.workers, .link = &r.run.link });
            errdefer r.scenes.deinitWorld();
            if (r.game_ready) r.lendGame();
            r.installReports();
            r.prefabs = scene.Prefabs.init(.{ .gpa = r.gpa, .reg = &r.registry, .source = r.ctx.source });
            r.prefabs.quiet = r.editor != null or r.checking;
            r.world.borrowResource(scene.Prefabs, &r.prefabs);
            errdefer r.prefabs.deinit();
            r.diag.reset();
            r.audio.install(&r.world);
            if (@hasDecl(G, "install")) tryCall(G.install, if (@typeInfo(@TypeOf(G.install)).@"fn".param_types.len == 2) .{ &r.ctx, r.game_flags } else .{&r.ctx}) catch |err| {
                r.diag.print("{s}: install failed: {s}", .{ r.opts.name, @errorName(err) });
                return err;
            };
            if (r.project.collisions.len > 0 and !r.collisions_checked) {
                r.collisions_checked = true;
                var colliders: usize = 0;
                const own_host = comptime @hasDecl(G, "editorHost") or @hasDecl(G, "editorWorld");
                inline for (if (@hasDecl(G, "components")) G.components else .{}) |T| {
                    if (comptime @hasDecl(T, "LayerType") and @hasDecl(T, "scene_name")) {
                        colliders += 1;
                        const want = r.project.collisionMatrix(T.LayerType) catch |err| {
                            r.diag.print("{s}: the .collisions of " ++ project_mod.file_name ++ " do not fit " ++ T.scene_name, .{r.opts.name});
                            return err;
                        };
                        const have: ?[physics2d.max_layers]u64 = if (comptime T.scene_dims == .@"2d")
                            (if (r.world.resource(physics2d.Physics2D)) |p| p.masks else null)
                        else
                            (if (r.world.resource(physics3d.Physics3D)) |p| p.masks else null);
                        if (have == null or !std.mem.eql(u64, &have.?, &want.rows)) {
                            log.err(project_mod.file_name ++ ":{d}:{d}: warning: the game does not give the .collisions of the file to the physics of " ++ T.scene_name ++ "; install it with `.layers = try ctx.project.collisionMatrix(Layer)`\n", .{ r.project.collisions[0].line, r.project.collisions[0].column });
                        }
                    }
                }
                if (colliders == 0 and !own_host) log.err(project_mod.file_name ++ ":{d}:{d}: warning: the file has .collisions, and the components of the game list no Collider2D or Collider3D to use them\n", .{ r.project.collisions[0].line, r.project.collisions[0].column });
            }
            for (paths) |name| {
                const text = if (std.mem.eql(u8, name, r.tab.path)) r.tab.text else null;
                _ = (if (text) |t|
                    r.scenes.loadBytes(name, t, .{ .diag = &r.diag })
                else
                    r.scenes.load(name, .{ .diag = &r.diag })) catch |err| {
                    if (r.diag.len == 0) r.diag.print("{s}: error: {s}", .{ name, @errorName(err) });
                    return err;
                };
            }
            r.built = true;
        }

        fn buildBare(r: *R, file: ?struct { path: []const u8, bytes: [:0]const u8 }) !void {
            r.teardownScene();
            r.world = try ecs.World.init(.{ .gpa = r.gpa, .threads = 0, .link = &r.run.link });
            errdefer r.scenes.deinitWorld();
            r.installReports();
            r.prefabs = scene.Prefabs.init(.{ .gpa = r.gpa, .reg = &r.registry, .source = r.ctx.source });
            r.prefabs.quiet = r.checking;
            r.world.borrowResource(scene.Prefabs, &r.prefabs);
            errdefer r.prefabs.deinit();
            r.diag.reset();
            if (file) |f| _ = try r.scenes.loadBytes(f.path, f.bytes, .{ .diag = &r.diag });
            r.built = true;
        }

        pub fn tabSceneOrFirst(r: *R) *scene.LoadResult {
            return r.scenes.find(r.tab.path) orelse r.scenes.first() orelse &r.no_scene;
        }

        fn sceneLoaded(r: *R, o: struct { hold_tab: bool = false }) void {
            if (@hasDecl(G, "sceneLoaded")) G.sceneLoaded(r.game, &r.ctx);
            if (o.hold_tab) r.holdTab();
            r.seen_generation = r.scenes.generation;
            transform.propagateAll(&r.world);
        }

        fn fail(r: *R) noreturn {
            log.err("{s}\n", .{r.diag.message()});
            std.process.exit(1);
        }

        fn start(r: *R) !void {
            if (r.hasScene()) {
                r.tab = .{ .path = r.gpa.dupe(u8, r.sceneFile()) catch @panic("oom") };
                r.scene_tab = r.gpa.dupe(u8, r.tab.path) catch @panic("oom");
                r.buildScene(&.{r.tab.path}) catch r.fail();
                r.play_paths = r.heldPaths();
                if (r.ctx.flags.workers != null) {
                    log.info("ecs: {d} worker threads (--workers)\n", .{r.world.workerCount()});
                } else if (r.opts.workers == null) {
                    var reason: [64]u8 = undefined;
                    log.info("ecs: {d} worker threads ({s})\n", .{ r.world.workerCount(), cpu.defaultWorkers(&reason).reason });
                }
            }
            if (@hasDecl(G, "create")) {
                r.game = if (@hasDecl(G, "Flags")) try G.create(.{ .gpa = r.gpa, .ctx = &r.ctx, .flags = r.game_flags }) else try G.create(.{ .gpa = r.gpa, .ctx = &r.ctx });
            } else {
                r.game = try r.gpa.create(G);
                r.game.* = .{};
            }
            r.game_ready = true;
            inline for (maps.names, 0..) |field, i| r.action_views[i] = @field(r.game, field).view();
            if (r.hasScene()) r.lendGame();
            for (r.project.actions) |a| {
                var bound = false;
                inline for (maps.names, maps.types) |field, A| {
                    if (std.meta.stringToEnum(A, a.name)) |tag| {
                        const map = &@field(r.game, field);
                        map.clear(tag);
                        map.bind(tag, a.sources);
                        bound = true;
                    }
                }
                if (bound) continue;
                log.err(project_mod.file_name ++ ":{d}:{d}: error: the game has no action .{s} (its actions are: " ++ action_list ++ ")\n", .{ a.line, a.column, a.name });
                return error.InvalidProject;
            }
            if (comptime build_options.editor) if (r.ctx.mode == .editor) runner_editor.bind(R, G, r);
            if (r.hasScene()) {
                r.sceneLoaded(.{ .hold_tab = r.ctx.mode == .editor });
            }
        }

        fn stop(r: *R) void {
            if (r.game_ready) {
                if (@hasDecl(G, "create")) G.destroy(r.game) else r.gpa.destroy(r.game);
            }
            r.game_ready = false;
            r.teardownScene();
            r.tab.deinit(r.gpa);
            r.gpa.free(r.scene_tab);
            r.scene_tab = &.{};
            r.freePaths(r.play_paths);
            r.play_paths = &.{};
        }

        pub fn setCollisions(r: *R, rows: []const project_mod.Collision) void {
            _ = r.collisions_arena.reset(.retain_capacity);
            const arena = r.collisions_arena.allocator();
            const copy = arena.alloc(project_mod.Collision, rows.len) catch @panic("oom");
            for (rows, copy) |row, *out| {
                const with = arena.alloc([]const u8, row.with.len) catch @panic("oom");
                for (row.with, with) |name, *w| w.* = arena.dupe(u8, name) catch @panic("oom");
                out.* = .{ .layer = arena.dupe(u8, row.layer) catch @panic("oom"), .with = with, .line = row.line, .column = row.column };
            }
            r.project.collisions = copy;
        }

        pub fn reload(r: *R, o: struct { bytes: []const u8, path: ?[]const u8 = null, prefab: bool = false, restore: bool = false, starts_play: bool = false }) void {
            const old_paths = r.heldPaths();
            defer r.freePaths(old_paths);
            const path = o.path orelse r.tab.path;
            var list: std.ArrayList([]const u8) = .empty;
            defer list.deinit(r.gpa);
            r.reloadPaths(.{ .path = path, .prefab = o.prefab, .restore = o.restore, .held = old_paths, .out = &list });
            var prev = r.tab;
            r.tab = .{ .path = r.gpa.dupe(u8, path) catch @panic("oom"), .text = scene.dupeZ(r.gpa, o.bytes) catch @panic("oom"), .prefab = o.prefab };
            r.buildScene(list.items) catch {
                var why: [4096]u8 = undefined;
                const msg = why[0..r.diag.message().len];
                @memcpy(msg, r.diag.message());
                r.tab.deinit(r.gpa);
                r.tab = prev;
                r.buildScene(old_paths) catch {
                    log.err("{s}\nthe scene that was open does not load either; leaving\n", .{msg});
                    std.process.exit(1);
                };
                r.ctx.report("{s}", .{msg});
                r.sceneLoaded(.{ .hold_tab = !o.starts_play });
                return;
            };
            if (!o.prefab) {
                r.freePaths(r.play_paths);
                r.play_paths = r.heldPaths();
                r.gpa.free(r.scene_tab);
                r.scene_tab = r.gpa.dupe(u8, path) catch @panic("oom");
            }
            prev.deinit(r.gpa);
            r.sceneLoaded(.{ .hold_tab = !o.starts_play });
        }

        fn holdTab(r: *R) void {
            r.diag.reset();
            _ = r.scenes.replaceFirst(r.tab.path, r.tab.text, .{ .diag = &r.diag }) catch |err| {
                r.ctx.report("{s}", .{if (r.diag.len > 0) r.diag.message() else @errorName(err)});
            };
        }

        fn reloadPaths(r: *R, o: struct { path: []const u8, prefab: bool, restore: bool, held: []const []u8, out: *std.ArrayList([]const u8) }) void {
            const base: []const []u8 = if (o.restore or r.tab.prefab) r.play_paths else o.held;
            const at_tab = for (base, 0..) |p, i| {
                if (std.mem.eql(u8, p, r.scene_tab)) break i;
            } else null;
            const listed = for (base) |p| {
                if (std.mem.eql(u8, p, o.path)) break true;
            } else false;
            const Rule = union(enum) { prefab_only, listed, substitute_tab: usize, substitute_main, insert_tab };
            const rule: Rule = if (o.prefab) .prefab_only else if (listed) .listed else if (at_tab) |i| .{ .substitute_tab = i } else if (base.len > 0) .substitute_main else .insert_tab;
            if (rule != .prefab_only) o.out.appendSlice(r.gpa, base) catch @panic("oom");
            switch (rule) {
                .prefab_only, .insert_tab => o.out.append(r.gpa, o.path) catch @panic("oom"),
                .listed => {},
                .substitute_tab => |i| o.out.items[i] = o.path,
                .substitute_main => o.out.items[0] = o.path,
            }
        }

        pub fn saveText(r: *R, gpa: std.mem.Allocator) ![]u8 {
            var out: std.Io.Writer.Allocating = .init(gpa);
            errdefer out.deinit();
            const tab = r.tabSceneOrFirst();
            try scene.save(&r.world, &r.prefabs, &out.writer, .{ .diag = &r.diag, .scope = tab.scope, .next_id = tab.next_id });
            return out.toOwnedSlice();
        }

        fn formatFile(r: *R, path: []const u8, check: bool) u8 {
            const who = r.opts.name;
            r.run.gfx.headless = true;
            const zpath = scene.dupeZ(r.gpa, path) catch return 1;
            defer r.gpa.free(zpath);
            const raw = fileio.readFile(zpath) orelse {
                log.err("{s}: cannot read {s}\n", .{ who, path });
                return 1;
            };
            defer fileio.alloc.free(raw);
            const bytes = scene.dupeZ(r.gpa, raw) catch return 1;
            defer r.gpa.free(bytes);
            const prefab = scene.fileKind(r.gpa, bytes) == .prefab;
            r.checking = check;
            if (r.hasScene()) {
                r.tab = .{ .path = r.gpa.dupe(u8, r.sceneFile()) catch return 1, .text = if (prefab) null else scene.dupeZ(r.gpa, bytes) catch return 1 };
                r.buildScene(if (prefab) &.{} else &.{r.tab.path}) catch |err| {
                    log.err("{s}\n", .{if (r.diag.len > 0) r.diag.message() else @errorName(err)});
                    return 1;
                };
            } else {
                r.buildBare(if (prefab) null else .{ .path = path, .bytes = bytes }) catch |err| {
                    log.err("{s}\n", .{if (r.diag.len > 0) r.diag.message() else @errorName(err)});
                    return 1;
                };
            }
            defer r.teardownScene();
            var out: std.Io.Writer.Allocating = .init(r.gpa);
            defer out.deinit();
            if (prefab) {
                var abs_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
                const rel = fileio.below(fileio.project_dir, fileio.absolute(&abs_buf, path) orelse path) orelse path;
                scene.savePrefab(&r.prefabs, rel, &out.writer, .{ .diag = &r.diag }) catch |err| {
                    log.err("{s}\n", .{if (r.diag.len > 0) r.diag.message() else @errorName(err)});
                    return 1;
                };
            } else {
                scene.save(&r.world, &r.prefabs, &out.writer, .{ .diag = &r.diag }) catch |err| {
                    log.err("{s}\n", .{if (r.diag.len > 0) r.diag.message() else @errorName(err)});
                    return 1;
                };
            }
            if (check) {
                var unread: []const []const u8 = &.{};
                if (prefab) {
                    var abs_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
                    const rel = fileio.below(fileio.project_dir, fileio.absolute(&abs_buf, path) orelse path) orelse path;
                    if (r.prefabs.get(rel, &r.diag)) |t| unread = t.problems else |_| return 1;
                } else if (r.scenes.first()) |loaded| unread = loaded.problems;
                for (unread) |line| log.err("{s}\n", .{line});
                if (unread.len > 0) return 1;
                if (std.mem.eql(u8, out.written(), raw)) return 0;
                log.err("{s}: not in canonical form (run --scene-fmt={s})\n", .{ path, path });
                return 1;
            }
            if (!fileio.writeFile(zpath, out.written())) {
                log.err("{s}: cannot write {s}\n", .{ who, path });
                return 1;
            }
            return 0;
        }

        fn cast(p: *anyopaque) *R {
            return @ptrCast(@alignCast(p));
        }

        fn appInit(p: *anyopaque) void {
            const r = cast(p);
            r.start() catch |err| {
                log.err("{s}: init failed: {s}\n", .{ r.opts.name, @errorName(err) });
                std.process.exit(1);
            };
        }

        fn appTick(p: *anyopaque, dt: f32, real_dt: f32) void {
            const r = cast(p);
            r.step(dt, real_dt);
        }

        fn step(r: *R, dt: f32, real_dt: f32) void {
            r.ticks += 1;
            if (r.game_ready) inline for (maps.names) |field| @field(r.game, field).update(&r.input);
            if (@hasDecl(G, "tick")) G.tick(r.game, &r.ctx, dt);
            if (r.hasScene() and r.scenes.generation != r.seen_generation) r.sceneLoaded(.{});
            if (r.hasScene() and r.opts.world_update == .after_tick) r.world.updateScaled(dt, real_dt);
            if (r.hasScene() and behaviour.changeScene(&r.world, .{ .scenes = &r.scenes })) r.sceneLoaded(.{});
            if (r.ctx.reload_requested) {
                r.ctx.reload_requested = false;
                if (r.hasScene()) {
                    const paths = r.heldPaths();
                    defer r.freePaths(paths);
                    r.buildScene(paths) catch r.fail();
                    r.sceneLoaded(.{});
                }
            }
            if (r.max_ticks) |n| if (r.ticks >= n) r.run.requestQuit(0);
        }

        fn appRender(p: *anyopaque, alpha: f32, _: f32) void {
            const r = cast(p);
            r.frames += 1;
            if (@hasDecl(G, "render")) G.render(r.game, &r.ctx, alpha);
            r.shots();
        }

        fn shots(r: *R) void {
            if (r.ctx.flags.shots == null or r.shot_n == 0 or r.run.gfx.headless) return;
            for (r.shot_list[0..r.shot_n]) |f| if (f == r.frames) {
                var name: [32]u8 = undefined;
                r.ctx.shot(std.mem.print(&name, "frame_{d:0>5}", .{f}) catch return);
            };
            var last: u32 = 0;
            for (r.shot_list[0..r.shot_n]) |f| last = @max(last, f);
            if (r.frames == last + 8) r.run.requestQuit(0);
        }

        fn appShutdown(p: *anyopaque) void {
            cast(p).stop();
        }

        fn appGame(r: *R) loop.Game {
            return .{ .ctx = r, .input = &r.input, .audio = r.audio, .run = &r.run, .init = appInit, .tick = appTick, .render = appRender, .shutdown = appShutdown };
        }

        fn wantsShots(r: *R) bool {
            return @hasDecl(G, "wantsShots") and G.wantsShots(r.game_flags);
        }

        fn graphFile(r: *R, flags: StdFlags) []const u8 {
            if (@hasDecl(G, "graphName")) return if (@hasDecl(G, "Flags")) G.graphName(&r.ctx, r.game_flags) else G.graphName(&r.ctx);
            _ = flags;
            return r.opts.graph;
        }

        fn config(r: *R, flags: StdFlags) app.Config {
            const o = r.opts;
            const name = o.name;
            const headless = flags.headless;
            var width = r.project.window.width;
            var height = r.project.window.height;
            const title: [:0]const u8 = if (r.project.window.title.len == 0) name else r.project_arena.allocator().dupeSentinel(u8, r.project.window.title, 0) catch @panic("oom");
            if (flags.res) |res| {
                const wh = splitRes(name, res);
                width = wh.w;
                height = wh.h;
            }
            const shot_scale: i32 = if (flags.lowdpi) 1 else if (flags.scale) |s| @intCast(s) else o.shot_scale;
            var bench: ?app.Bench = null;
            if (flags.bench) |out| {
                if (!profiler.enabled) {
                    log.err("{s}: --bench needs the profiler (build without -Dprofiler=false)\n", .{name});
                    std.process.exit(2);
                }
                bench = .{ .frames = flags.frames orelse 600, .warmup = flags.warmup orelse 60, .out_path = out };
            }
            const graph = r.graphFile(flags);
            const embedded = embeddedFile(o.files, graph) orelse "";
            r.materials = embeddedMaterials(r.gpa, o.files);
            var graph_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const path: ?[:0]const u8 = flags.graph orelse if (fileio.projectPath(&graph_buf, graph)) |p| r.gpa.dupeSentinel(u8, p, 0) catch @panic("oom") else null;
            if (embedded.len == 0 and path == null) {
                log.err("{s}: the render graph {s} is not in the embedded project files\n", .{ name, graph });
                std.process.exit(1);
            }
            var cfg: app.Config = .{
                .title = title,
                .app_name = name,
                .width = width,
                .height = height,
                .high_dpi = o.high_dpi and flags.res == null and !flags.lowdpi,
                .headless = headless,
                .offscreen = flags.offscreen,
                .ends_itself = flags.shots != null and r.shot_n > 0,
                .audio = o.audio and !headless,
                .bench = bench,
                .lockstep = flags.lockstep,
                .shot_size = if (flags.lockstep and !headless and (flags.shots != null or r.wantsShots())) .{ .w = width * shot_scale, .h = height * shot_scale } else null,
                .vsync = !flags.no_vsync,
                .unthrottled = flags.unthrottled,
                .report_startup = flags.report_startup,
                .loading_frame = o.loading_frame,
                .buffer_pool_size = o.buffer_pool_size,
                .image_pool_size = o.image_pool_size,
                .view_pool_size = o.view_pool_size,
                .uniform_buffer_size = o.uniform_buffer_size,
                .render_graph = .{ .name = graph, .embedded = embedded, .materials = r.materials, .path = path },
            };
            if (@hasDecl(G, "configure")) {
                if (@hasDecl(G, "Flags")) G.configure(&cfg, r.game_flags) else G.configure(&cfg);
            }
            return cfg;
        }
    };
}

pub fn runGame(G: type, init: std.process.Init, opts: Options) noreturn {
    comptime checkClash(G);
    const R = Runner(G);
    const gpa = fileio.alloc;
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch @panic("oom");
    var flags: StdFlags = .{};
    var game_flags: GameFlags(G) = .{};
    parseArgs(G, opts.name, args, &flags, &game_flags);
    if (flags.help) {
        log.err("{s} flags:", .{opts.name});
        printNames(StdFlags);
        printNames(GameFlags(G));
        log.err("\n", .{});
        std.process.exit(0);
    }
    if (flags.exe_path) {
        var exe_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.process.executablePath(std.Io.Threaded.global_single_threaded.io(), &exe_buf) catch |err| {
            log.err("{s}: cannot find the executable: {s}\n", .{ opts.name, @errorName(err) });
            std.process.exit(1);
        };
        log.out("{s}\n", .{exe_buf[0..n]});
        std.process.exit(0);
    }
    const mode = flags.mode(.{ .backend_can_offscreen = gfx.offscreenSupported() });
    if (mode == .offscreen) flags.lockstep = true;
    const r = R.create(.{ .gpa = gpa, .config = opts, .mode = mode, .flags = flags, .game_flags = game_flags, .args = args }) catch |err| switch (err) {
        error.InvalidProject => std.process.exit(1),
        else => @panic(@errorName(err)),
    };

    if (flags.start_scene != null and r.project.start_scene.len == 0) {
        log.err("{s}: --start-scene needs a game whose " ++ project_mod.file_name ++ " names a start scene\n", .{opts.name});
        std.process.exit(2);
    }
    if (@hasDecl(G, "tool")) {
        const code = if (@hasDecl(G, "Flags")) G.tool(&r.ctx, game_flags) else G.tool(&r.ctx);
        if (code) |c| std.process.exit(c);
    }
    if (flags.scene_fmt orelse flags.scene_check) |path| {
        if (flags.assets) |a| r.run.assets.files.setRoot(a) else _ = r.run.assets.files.useDefaultRoot();
        std.process.exit(r.formatFile(path, flags.scene_check != null));
    }
    for ([_]struct { ?[:0]const u8, bool }{ .{ flags.graph_fmt, false }, .{ flags.graph_check, true } }) |c| {
        if (c[0]) |path| std.process.exit(@import("rendergraph/host.zig").formatFile(path, c[1]));
    }
    if (flags.assets) |a| {
        if (!fileio.dirExists(a)) {
            log.err("{s}: the assets folder {s} does not exist\n", .{ opts.name, a });
            std.process.exit(2);
        }
        r.run.assets.files.setRoot(a);
    } else if (opts.assets and !r.run.assets.files.useDefaultRoot()) {
        log.err("{s}: cannot find the assets folder (pass --assets=<dir>)\n", .{opts.name});
        std.process.exit(2);
    }
    if (flags.shots) |dir| fileio.makeDir(gpa.printSentinel("{s}", .{dir}, 0) catch @panic("oom"));
    const cfg = r.config(flags);
    const game = r.appGame();
    if (flags.editor) {
        if (comptime build_options.editor) {
            var eo = runner_editor.options(R, G, r);
            if (@hasDecl(G, "configureEditor")) {
                if (@hasDecl(G, "Flags")) G.configureEditor(&eo, game_flags) else G.configureEditor(&eo);
            }
            const ed = Editor.create(.{ .gpa = gpa, .config = eo, .gfx = r.run.gfx, .assets = r.run.assets }) catch @panic("oom");
            r.editor = ed;
            const code = ed.run(game, cfg);
            ed.destroy();
            std.process.exit(code);
        } else {
            log.err("{s}: this build has no editor (build with -Deditor=true)\n", .{opts.name});
            std.process.exit(2);
        }
    }
    std.process.exit(game.start(.{ .cfg = cfg }));
}

/// The runner with no loop and no window, for tests of a game: the same world, scene and callbacks in
/// headless mode. It reads `project.zon` as a run does, from the project folder and then from `Options.files`.
/// Unless `Options.assets` is false it reads the assets the build gave the game, when they are there.
pub fn Harness(G: type) type {
    return struct {
        const Self = @This();
        const R = Runner(G);
        const maps = R.maps;

        /// The action to press: the name of an `input.ActionMap` field of the game and an action of its enum,
        /// as `.{ .controls = .jump }`.
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type built with @Union, so it reads the TitleCase type name as a constant
        pub const ActionRef = blk: {
            const Tag = @Enum(u8, .exhaustive, &maps.names, &std.simd.iota(u8, maps.names.len));
            break :blk @Union(.auto, Tag, &maps.names, &maps.types, &@splat(.{}));
        };

        pub const Target = union(enum) {
            key: input.Key,
            button: input.gamepad.Button,
            mouse: input.Mouse,
            action: ActionRef,
        };

        r: *R,
        ctx: *Ctx,
        game: *G,

        /// The world runs its systems on the calling thread.
        pub fn init(gpa: std.mem.Allocator, opts: Options) !Self {
            return initWorkers(gpa, opts, 0);
        }

        /// As `init`, with `workers` threads in the world (null: the engine default).
        pub fn initWorkers(gpa: std.mem.Allocator, opts: Options, workers: ?u32) !Self {
            return initFlags(gpa, opts, workers, .{});
        }

        /// As `initWorkers`, with the game's own flags as if they were on the command line.
        pub fn initFlags(gpa: std.mem.Allocator, opts: Options, workers: ?u32, game_flags: GameFlags(G)) !Self {
            return initStd(.{ .gpa = gpa, .config = opts, .workers = workers, .game_flags = game_flags });
        }

        /// As `init`, started on the scene file `scene` as `--start-scene` does, in place of the start
        /// scene of `project.zon`: a test of one level of a game.
        pub fn initScene(gpa: std.mem.Allocator, opts: Options, scene_path: [:0]const u8) !Self {
            return initStd(.{ .gpa = gpa, .config = opts, .workers = 0, .flags = .{ .headless = true, .start_scene = scene_path } });
        }

        fn initStd(a: struct { gpa: std.mem.Allocator, config: Options, workers: ?u32, game_flags: GameFlags(G) = .{}, flags: StdFlags = .{ .headless = true } }) !Self {
            var o = a.config;
            o.workers = a.workers;
            const r = try R.create(.{ .gpa = a.gpa, .config = o, .mode = .headless, .flags = a.flags, .game_flags = a.game_flags, .args = &.{} });
            errdefer r.destroy();
            r.echo_reports = false;
            if (o.assets and !r.run.assets.files.useDefaultRoot()) log.warn("{s}: cannot find the assets folder\n", .{o.name});
            r.start() catch |err| {
                r.stop();
                return err;
            };
            return .{ .r = r, .ctx = &r.ctx, .game = r.game };
        }

        pub fn deinit(h: *Self) void {
            h.r.stop();
            h.r.destroy();
        }

        /// Runs `n` ticks as the app loop does: input pressed since the last tick is "just pressed" for one tick.
        pub fn tick(h: *Self, n: u32) void {
            const g = h.r.appGame();
            for (0..n) |_| g.runTick();
        }

        /// Presses `t` as a device does: it is just pressed on the next tick and held until `release`. An
        /// action presses its first binding that is a key or a pad button, and fails with
        /// `NoInjectableBinding` when it has none. A pad button goes to pad 0.
        pub fn press(h: *Self, t: Target) error{NoInjectableBinding}!void {
            h.ctx.input.press(try h.control(t));
        }

        pub fn release(h: *Self, t: Target) error{NoInjectableBinding}!void {
            h.ctx.input.release(try h.control(t));
        }

        /// Presses `target`, runs `ticks` ticks, and releases it. The release shows on the next tick.
        pub fn tap(h: *Self, o: struct { target: Target, ticks: u32 = 1 }) error{NoInjectableBinding}!void {
            const c = try h.control(o.target);
            h.ctx.input.press(c);
            h.tick(o.ticks);
            h.ctx.input.release(c);
        }

        fn control(h: *Self, t: Target) error{NoInjectableBinding}!input.Control {
            return switch (t) {
                .key => |k| .{ .key = k },
                .button => |b| .{ .button = b },
                .mouse => |b| .{ .mouse = b },
                .action => |ref| switch (ref) {
                    inline else => |a, tag| @field(h.game, @tagName(tag)).control(a) orelse error.NoInjectableBinding,
                },
            };
        }

        pub fn saveScene(h: *Self, gpa: std.mem.Allocator) ![]u8 {
            return h.r.saveText(gpa);
        }

        /// Rebuilds as the editor does, with `bytes` as the text of the scene the run started on: every
        /// file `ctx.scenes` holds loads again. When the game changed or unloaded that scene, it takes
        /// the place of the first file held, or loads alone when none is.
        pub fn reload(h: *Self, bytes: []const u8) void {
            h.r.reload(.{ .bytes = bytes });
        }
    };
}
