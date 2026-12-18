//! {{name}}: a cube you move with the arrow keys or WASD, on a ground lit by a sun and a lamp.
//!
//!   zig build run                          play
//!   zig build run -- --editor              open the scene editor (Debug builds)
//!   zig build run -- --headless --frames=60   run 60 ticks without a window
const std = @import("std");
const builtin = @import("builtin");
const e = @import("enginex");

const ecs = e.ecs;
const gfx = e.gfx;
const m = e.math;
const scene = e.scene;
const text = e.text;
const r3d = e.r3d;
const c3 = r3d.camera3d;
const Transform3D = e.transform.Transform3D;

/// A cube the player moves. Components named in `types` can be written in scene files and edited.
pub const Mover = struct {
    /// Metres per second.
    speed: f32 = 5,
};

const types = r3d.components.scene_components ++ .{Mover};

const scene_name = "scenes/main.scene";
const embedded_scene: [:0]const u8 = @embedFile("scenes/main.scene");

var registry: scene.Registry = undefined;
var registry_ready = false;

fn sharedRegistry() *scene.Registry {
    if (!registry_ready) {
        registry = scene.Registry.init(types);
        registry_ready = true;
    }
    return &registry;
}

/// Where the player pushes: `x` to the right, `z` towards the camera, each from -1 to 1.
pub const Move = struct { x: f32 = 0, z: f32 = 0 };

/// The world, and what it takes to build it from scene text. The editor calls `create` again with
/// the text it edited.
pub const Game = struct {
    gpa: std.mem.Allocator,
    world: ecs.World,
    prefabs: scene.Prefabs,
    disk: scene.DiskSource,
    embedded: scene.EmbeddedSource,
    layered: scene.LayeredSource,
    loaded: scene.LoadResult,

    pub fn create(gpa: std.mem.Allocator, scene_text: ?[:0]const u8) !*Game {
        e.sokol.time.setup();
        const g = try gpa.create(Game);
        errdefer gpa.destroy(g);
        g.gpa = gpa;
        g.world = try ecs.World.init(gpa, .{ .threads = 0 });
        errdefer g.world.deinit();
        g.disk = .{ .root = e.fileio.project_dir };
        g.embedded = .{ .files = &.{} };
        g.layered = .{ .first = g.disk.source(), .second = g.embedded.source() };
        g.prefabs = scene.Prefabs.init(gpa, sharedRegistry(), g.layered.source());
        errdefer g.prefabs.deinit();
        e.transform.install3D(&g.world);
        c3.install(&g.world);
        r3d.install(&g.world);

        const own: ?[:0]u8 = if (scene_text == null and builtin.mode == .debug) readSceneFile(gpa) else null;
        defer if (own) |o| gpa.free(o);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, scene_name, scene_text orelse own orelse embedded_scene, .{ .diag = &diag }) catch |err| {
            std.debug.print("{s}\n", .{diag.message()});
            return err;
        };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.loaded.deinit();
        g.prefabs.deinit();
        g.world.deinit();
        g.gpa.destroy(g);
    }

    /// One tick of `dt` seconds: the player moves every cube, then the world updates.
    pub fn step(g: *Game, dt: f32, move: Move) void {
        var it = g.world.query(.{ *Transform3D, Mover }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform3D), ch.slice(Mover)) |*t, mv| {
                const len = @sqrt(move.x * move.x + move.z * move.z);
                if (len == 0) continue;
                const k = mv.speed * dt / @max(len, 1);
                t.pos.x += move.x * k;
                t.pos.z += move.z * k;
            }
        }
        g.world.update(dt);
    }

    /// Records the frame: the 3D renderer takes the meshes and lights from the world.
    pub fn draw(g: *Game, alpha: f32) void {
        const view = c3.viewForRender(&g.world, alpha);
        r3d.beginFrame(&g.world, view, alpha);
    }
};

fn readSceneFile(gpa: std.mem.Allocator) ?[:0]u8 {
    var buf: [512]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ e.fileio.project_dir, scene_name }, 0) catch return null;
    const bytes = e.fileio.readFile(path) orelse return null;
    defer e.fileio.alloc.free(bytes);
    return scene.loader_dupeZ(gpa, bytes) catch null;
}

// ---------------------------------------------------------------------------------- the app

const Act = enum { left, right, forward, back, quit };

var map: e.input.ActionMap(Act) = .{};
var game: *Game = undefined;
var font: text.FontVar = undefined;
var font_ready = false;
var ticks: u32 = 0;
var max_frames: ?u32 = null;

/// What the scene editor needs from this game (`editor.Host.from`): the world, the scene it was
/// loaded from and how to build it again from edited text.
const EditorHost = struct {
    pub fn editorWorld(_: *EditorHost) *ecs.World {
        return &game.world;
    }

    pub fn editorScene(_: *EditorHost) e.editor.SceneRefs {
        return .{ .prefabs = &game.prefabs, .loaded = &game.loaded };
    }

    pub fn editorReload(_: *EditorHost, bytes: []const u8) void {
        const copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        defer e.fileio.alloc.free(copy);
        game.destroy();
        game = Game.create(e.fileio.alloc, copy) catch @panic("the editor handed over a scene that does not load");
    }
};

fn init(_: *anyopaque) void {
    map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.bind(.forward, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
    map.bind(.back, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
}

fn shutdown(_: *anyopaque) void {
    r3d.render.shutdown();
}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    ticks += 1;
    // The HUD font is baked once the first frame is on screen.
    if (!font_ready and ticks == 4) {
        font = .{ .font = text.loadFontUpTo("fonts/Cinzel.ttf", 126) };
        text.finish();
        font_ready = true;
    }
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    game.step(dt, .{ .x = map.axis(.left, .right), .z = map.axis(.forward, .back) });
    if (max_frames) |n| if (ticks >= n) e.app.requestQuit(0);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    game.draw(alpha);
    if (!gfx.headless and font_ready) {
        const style: text.Style = .{ .font = &font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the cube", null);
    }
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    if (argValue(args, "assets")) |a| e.fileio.setAssetRoot(a) else if (!e.fileio.useDefaultAssetRoot()) {
        std.debug.print("{{name}}: cannot find the assets folder (pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    if (argValue(args, "frames")) |n| max_frames = std.fmt.parseInt(u32, n, 10) catch null;
    const headless = hasFlag(args, "headless");
    gfx.headless = headless;
    game = try Game.create(e.fileio.alloc, null);
    defer game.destroy();
    if (headless) {
        // Models load and the first view exists before anything is drawn.
        game.world.update(0);
        c3.snap(&game.world);
    }

    var dummy: u8 = 0;
    const app_game: e.app.Game = .{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown };
    const config: e.app.Config = .{
        .title = "{{name}}",
        .app_name = "{{name}}",
        .audio = false,
        .headless = headless,
        .lockstep = hasFlag(args, "lockstep"),
        .loading_frame = true,
        .high_dpi = false,
        .render_graph = .{
            .name = "render.zon",
            .embedded = @embedFile("render.zon"),
            .materials = &.{
                .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
                .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
                .{ .name = "materials/ssao.material", .text = @embedFile("materials/ssao.material") },
                .{ .name = "materials/ssao_blur.material", .text = @embedFile("materials/ssao_blur.material") },
            },
            .path = argValue(args, "graph") orelse e.fileio.project_dir ++ "/render.zon",
        },
    };
    if (comptime e.build_options.editor) {
        if (hasFlag(args, "editor")) {
            var host: EditorHost = .{};
            std.process.exit(e.editor.run(app_game, config, .{
                .host = e.editor.Host.from(EditorHost, &host),
                .scene_path = scene_name,
                .source_dir = e.fileio.project_dir,
                .new_entity_components = &.{"Transform3D"},
                .grid = 1,
                .asset_exists = e.fileio.assetExists,
            }));
        }
    } else if (hasFlag(args, "editor")) {
        std.debug.print("{{name}}: this build has no editor (build with -Deditor=true)\n", .{});
        std.process.exit(2);
    }
    std.process.exit(e.app.run(app_game, config));
}

// ---------------------------------------------------------------------------------- tests

test "the cube moves at its speed and the scene has a sun, a lamp and a camera" {
    const was_headless = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was_headless;
    var g = try Game.create(std.testing.allocator, embedded_scene);
    defer g.destroy();
    var q = g.world.query(.{ Transform3D, Mover }).chunks();
    const ch = q.next().?;
    const start = ch.slice(Transform3D)[0].pos;
    for (0..60) |_| g.step(1.0 / 60.0, .{ .x = 1 });
    const moved = ch.slice(Transform3D)[0].pos;
    try std.testing.expectApproxEqAbs(ch.slice(Mover)[0].speed, moved.x - start.x, 0.05);
    try std.testing.expectEqual(start.z, moved.z);
    try std.testing.expectEqual(@as(usize, 1), g.world.query(.{r3d.DirectionalLight}).count());
    try std.testing.expectEqual(@as(usize, 1), g.world.query(.{r3d.PointLight}).count());
    try std.testing.expectEqual(@as(usize, 1), g.world.query(.{r3d.Camera3D}).count());
    try std.testing.expectEqual(@as(usize, 1), g.world.query(.{r3d.Environment}).count());
}
