//! Headless mode runs the same ticks with no window, audio or GPU, as fast as possible.
//! Offscreen mode runs lockstep frames on the GPU with no window and no display server.
const sokol = @import("sokol");
const sapp = sokol.app;
const Assets = @import("Assets.zig");
const debug = @import("debug.zig");
const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const m = @import("math.zig");
const profiler = @import("profiler.zig");
const runner = @import("runner.zig");
const startup = @import("startup.zig");

pub const runGame = runner.runGame;
pub const Harness = runner.Harness;
pub const Options = runner.Options;
pub const EditorTweaks = runner.EditorTweaks;
pub const Ctx = runner.Ctx;
pub const Mode = runner.Mode;
pub const StdFlags = runner.StdFlags;
pub const RenderHook = runner.RenderHook;

pub const tick_seconds: f64 = 1.0 / 60.0;

/// Run `warmup + frames` frames, write the profiler report to `out_path` and quit with code 0.
pub const Bench = struct {
    frames: u32,
    warmup: u32 = 60,
    out_path: []const u8,
};

pub const Config = struct {
    title: [:0]const u8 = "engineX",
    /// Names the per-user data folder (settings).
    app_name: []const u8 = "Game",
    width: i32 = 1600,
    height: i32 = 900,
    /// A window of `width` x `height` points on a high-DPI display is `dpi_scale` times larger in
    /// pixels. false asks for one pixel per point (a 3D app that sizes its own framebuffer).
    high_dpi: bool = true,
    headless: bool = false,
    /// Render on the GPU with no window and no display server: the engine makes the device itself
    /// (Metal on macOS, Vulkan on Linux), draws every frame into an image of `shot_size` (default
    /// `width` x `height`), and screenshots read that image. The run is lockstep, takes no input and
    /// plays no sound. The editor runs this way when a script or the editor check drives it, or when
    /// `ends_itself` is set: the image stands in for a window of `width` x `height` points. A build or a
    /// run that cannot do it (OpenGL, Direct3D 11, an editor session that nothing would end) prints why
    /// and opens a window instead.
    offscreen: bool = false,
    /// Set when the run ends with no input, at its last `--shot-frames` screenshot. An editor session
    /// then runs offscreen without a script, and neither reads nor writes the user's panel layout.
    ends_itself: bool = false,
    audio: bool = true,
    bench: ?Bench = null,
    /// Deterministic frames for screenshot runs: every rendered frame runs exactly one tick, the
    /// wall clock is ignored, the render alpha is 1 and the profiler clock advances by one tick
    /// per frame. Two runs with the same seed and inputs draw the same images. On Linux it sets
    /// `AMD_DEBUG=nooptvariant` unless `AMD_DEBUG` is set: radeonsi on GL otherwise swaps in an optimized
    /// shader when a background compile finishes, and that shader rounds some pixels a step apart.
    lockstep: bool = false,
    /// Draw every frame offscreen at this many pixels instead of into the window (`Gfx.setFixedSize`),
    /// so screenshots do not depend on the display. For screenshot runs; the window shows that image scaled to fit.
    shot_size: ?m.Size = null,
    /// false asks the platform not to wait for vblank: Metal turns off display sync, Vulkan presents in
    /// immediate mode when the driver offers it, Direct3D 11 presents without waiting on Windows 10 and
    /// later, and GL on Linux asks for swap interval 0 and sets Mesa's `vblank_mode=0`.
    vsync: bool = true,
    /// macOS Metal only, with `vsync = false`: render frames continuously instead of once per display
    /// refresh (sokol_app's display link cannot run faster than the display). For benchmarks.
    unthrottled: bool = false,
    /// Print how long the app took from `run` to its first rendered frame (startup measurements).
    report_startup: bool = false,
    /// Present one empty frame (the render graph's clear colours) before the first tick, so a game
    /// that loads its assets in the first ticks shows a window with content instead of a grey one.
    loading_frame: bool = false,
    /// Most physics ticks run before a frame is drawn. When the game falls further behind, the
    /// rest of the backlog is dropped, so a sim that costs more than a frame slows down instead of
    /// spiralling. null keeps up with the wall clock (only frames over 0.25 s are clipped).
    max_ticks_per_frame: ?u32 = null,
    /// The render graph: the embedded text and, in Debug builds, a file to load and watch.
    render_graph: gfx.GraphSource,
};

/// What the app loop and the game share during one run. The runner owns it and a game reaches it as `ctx.run`.
pub const Run = struct {
    /// Scales the tick delta but not the tick rate.
    time_scale: f32 = 1.0,
    quit_requested: bool = false,
    exit_code: u8 = 0,
    frame_count: u64 = 0,
    /// What the worlds of this run name in `World.init` to be drawn by it.
    link: ecs.RunLink,
    debug: debug.Shapes = .{},
    gfx: *gfx.Gfx,
    assets: *Assets,
    app_name: []const u8 = "Game",
    startup: startup.Table = .{},
    /// What the profiler measured in this run: the recent frames, the totals and the F3 overlay.
    profiler: *profiler.Stats,

    /// Ends the run after this tick or frame with `code` as the exit code of the process.
    pub fn requestQuit(run: *Run, code: u8) void {
        run.exit_code = code;
        run.quit_requested = true;
        if (!run.gfx.headless and !run.gfx.offscreen) sapp.requestQuit();
    }

    /// Hides the pointer and reports raw movement (mouse look). Does nothing in headless and offscreen runs.
    pub fn lockMouse(run: *Run, on: bool) void {
        if (!run.gfx.headless and !run.gfx.offscreen) sapp.lockMouse(on);
    }

    pub fn setFullscreen(run: *Run, on: bool) void {
        if (run.gfx.headless or run.gfx.offscreen or on == sapp.isFullscreen()) return;
        sapp.toggleFullscreen();
    }
};

test "a game cannot start the frame loop itself" {
    comptime {
        const std = @import("std");
        std.debug.assert(@hasDecl(@This(), "runGame"));
        std.debug.assert(!@hasDecl(@This(), "run"));
        std.debug.assert(!@hasDecl(@This(), "Game"));
        std.debug.assert(!@hasDecl(@This(), "embeddedFile"));
        std.debug.assert(!@hasDecl(@This(), "embeddedMaterials"));
    }
}

test "the mode is the one the run has: --offscreen on a backend that needs a window is play" {
    const on: StdFlags = .{ .offscreen = true, .lockstep = true };
    try @import("std").testing.expectEqual(Mode.offscreen, on.mode(.{ .backend_can_offscreen = true }));
    try @import("std").testing.expectEqual(Mode.play, on.mode(.{ .backend_can_offscreen = false }));
    try @import("std").testing.expectEqual(Mode.play, (StdFlags{}).mode(.{ .backend_can_offscreen = true }));
    try @import("std").testing.expectEqual(Mode.headless, (StdFlags{ .offscreen = true, .headless = true }).mode(.{ .backend_can_offscreen = true }));
    try @import("std").testing.expectEqual(Mode.editor, (StdFlags{ .offscreen = true, .editor = true }).mode(.{ .backend_can_offscreen = true }));
}

test "a game whose flag picks the scene loads the one it asks for" {
    const std = @import("std");
    const Pick = struct {
        pub const Flags = struct { which: ?[:0]const u8 = null };
        pub fn sceneName(_: *Ctx, f: Flags) ?[]const u8 {
            const which = f.which orelse return null;
            return if (std.mem.eql(u8, which, "b")) "scenes/b.scene" else "scenes/a.scene";
        }
    };
    const files = [_]@import("scene/scene.zig").EmbeddedFile{
        .{ .path = "scenes/a.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{} } } }" },
        .{ .path = "scenes/b.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{} }, .{ .id = 2, .name = \"two\", .components = .{} } } }" },
    };
    const opts: Options = .{ .name = "pick-test", .scene = "scenes/a.scene", .files = &files, .assets = false, .audio = false };
    const gpa = std.testing.allocator;
    const cases = [_]struct { which: ?[:0]const u8, entities: usize }{ .{ .which = null, .entities = 1 }, .{ .which = "a", .entities = 1 }, .{ .which = "b", .entities = 2 } };
    for (cases) |c| {
        var h = try Harness(Pick).initFlags(gpa, opts, 0, .{ .which = c.which });
        defer h.deinit();
        try std.testing.expectEqual(c.entities, h.ctx.world.entityCount());
    }
}

test "a render graph names an effect the game gave in its options" {
    const std = @import("std");
    const Bare = struct {};
    const graph =
        \\.{
        \\    .layers = .{.{ .name = "world" }},
        \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }, .{ .name = "graded" } },
        \\    .passes = .{
        \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "grade", .kind = .{ .fullscreen = .{ .effect = "mine", .inputs = .{.{ .slot = "src", .target = "scene" }}, .target = "graded" } } },
        \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "post", .inputs = .{.{ .slot = "screen", .target = "graded" }} } } },
        \\    },
        \\}
    ;
    const mine: gfx.EffectDesc = .{ .name = "mine", .kind = .fullscreen, .textures = &.{.{ .name = "src", .view = 0 }}, .blocks = &.{} };
    var h = try Harness(Bare).init(std.testing.allocator, .{ .name = "effects-test", .assets = false, .audio = false, .effects = &.{mine} });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "effects.zon", .embedded = graph }));
    try std.testing.expect(h.ctx.gfx.passEnabled("grade").?);
}
