//! {{name}}: a box you move with the arrow keys or WASD, under a lamp.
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
const camera = e.camera;
const Transform2D = e.transform.Transform2D;

/// A box the player moves. Components named in `types` can be written in scene files and edited.
pub const Box = struct {
    size: m.Vec2 = .{ .x = 64, .y = 64 },
    color: m.Color = .{ .r = 0.91, .g = 0.77, .b = 0.28, .a = 1 },
    /// World units per second.
    speed: f32 = 260,
};

/// A point light of the lit world.
pub const Lamp = struct {
    color: m.Color = .{ .r = 1, .g = 0.89, .b = 0.69, .a = 1 },
    energy: f32 = 1.2,
    radius: f32 = 380,
};

const types = .{ Transform2D, camera.Camera2D, Box, Lamp };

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

/// Where the player pushes, each axis from -1 to 1.
pub const Move = struct { x: f32 = 0, y: f32 = 0 };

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
        camera.install(&g.world, .{});

        const own: ?[:0]u8 = if (scene_text == null and builtin.mode == .debug) readSceneFile(gpa) else null;
        defer if (own) |o| gpa.free(o);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, scene_name, scene_text orelse own orelse embedded_scene, .{ .diag = &diag }) catch |err| {
            std.debug.print("{s}\n", .{diag.message()});
            return err;
        };
        camera.snap(&g.world);
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.loaded.deinit();
        g.prefabs.deinit();
        g.world.deinit();
        g.gpa.destroy(g);
    }

    /// One tick of `dt` seconds: the player moves every box, then the world updates.
    pub fn step(g: *Game, dt: f32, move: Move) void {
        var it = g.world.query(.{ *Transform2D, Box }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(Box)) |*t, b| {
                const v = m.v2(move.x, move.y);
                const len = v.length();
                if (len == 0) continue;
                t.pos = t.pos.add(v.scale(b.speed * dt / @max(len, 1)));
            }
        }
        g.world.update(dt);
    }

    /// Draws the world into the layers of the render graph.
    pub fn draw(g: *Game, alpha: f32) void {
        _ = camera.viewForRender(&g.world, alpha);
        const cv = gfx.layer("world");
        cv.lit = true;
        var bq = g.world.query(.{ Transform2D, Box }).chunks();
        while (bq.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(Box)) |t, b| {
                cv.rect(.{ .pos = t.pos.sub(b.size.scale(0.5)), .size = b.size }, b.color);
            }
        }
        var lq = g.world.query(.{ Transform2D, Lamp }).chunks();
        while (lq.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(Lamp)) |t, l| {
                gfx.lights.append(e.fileio.alloc, .{ .pos = t.pos, .color = l.color, .energy = l.energy, .radius = l.radius }) catch {};
            }
        }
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

const Act = enum { left, right, up, down, quit };

var map: e.input.ActionMap(Act) = .{};
var game: *Game = undefined;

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
var font: text.FontVar = undefined;
var ticks: u32 = 0;
var max_frames: ?u32 = null;

fn init(_: *anyopaque) void {
    map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.bind(.up, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
    map.bind(.down, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
    font = .{ .font = text.loadFont("fonts/Cinzel.ttf") };
    text.finish();
}

fn shutdown(_: *anyopaque) void {}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    ticks += 1;
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    game.step(dt, .{ .x = map.axis(.left, .right), .y = map.axis(.up, .down) });
    if (max_frames) |n| if (ticks >= n) e.app.requestQuit(0);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    game.draw(alpha);
    const style: text.Style = .{ .font = &font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    _ = text.drawLine(gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD move the box", null);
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
    game = try Game.create(e.fileio.alloc, null);
    defer game.destroy();

    var dummy: u8 = 0;
    const app_game: e.app.Game = .{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown };
    const config: e.app.Config = .{
        .title = "{{name}}",
        .app_name = "{{name}}",
        .audio = false,
        .headless = headless,
        .lockstep = hasFlag(args, "lockstep"),
        .render_graph = .{
            .name = "render.zon",
            .embedded = @embedFile("render.zon"),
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

test "the box moves at its speed and the lamp and camera load with the scene" {
    var g = try Game.create(std.testing.allocator, embedded_scene);
    defer g.destroy();
    var q = g.world.query(.{ Transform2D, Box }).chunks();
    const ch = q.next().?;
    const start = ch.slice(Transform2D)[0].pos;
    for (0..60) |_| g.step(1.0 / 60.0, .{ .x = 1 });
    const moved = ch.slice(Transform2D)[0].pos.sub(start);
    try std.testing.expectApproxEqAbs(ch.slice(Box)[0].speed, moved.x, 1);
    try std.testing.expectEqual(@as(f32, 0), moved.y);
    try std.testing.expectEqual(@as(usize, 1), g.world.query(.{Lamp}).count());
    try std.testing.expectEqual(@as(usize, 1), g.world.query(.{camera.Camera2D}).count());
}
