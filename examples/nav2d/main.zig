//! nav2d: example for `enginex.nav2d`, 2D navigation on a top down map.
//!
//!   zig build nav2d -- [--overlay] [--debug-draw] [--door=open|closed|cycle] [--shot=/abs/file.png] [--shot-frame=8]
//!   zig build nav2d -- --editor                            (the scene in the editor: Bake navigation, the Nav mesh overlay)
//!
//! The checks, the bench, the fuzz and the bake are in `check_main.zig`:
//!   zig build nav2d-check -- --headless --check [--workers=N] [--door=open|closed|cycle]   (cycle: open, closes at tick 120, opens at tick 600) [--expect-state=0x..]   (exits 1 on a failure)
//!   zig build -Doptimize=ReleaseFast nav2d-bench           (bake, queries, memory, path length on two maps; a tool, it writes no profiler report)
//!   zig build nav2d-check -- --fuzz=N [--fuzz-seed=S]      (random layouts through the bake)
//!   zig build nav2d-check -- --headless --nav-check        (the committed assets/nav2d.navmesh2d and its stamp are a fresh bake of the scene)
//!   zig build nav2d-nav-bake                               (writes them again)
//!   zig build test-nav2d-editor                            (the editor check of Bake navigation, see editor_check.zig)
//!
//! Keys: O closes or opens the door (the mesh is baked again), R restarts, Esc quits.
const std = @import("std");
const e = @import("enginex");
const level = @import("level.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const m = e.math;
const steering = e.steering;
const camera2d = e.camera2d;
const physics2d = e.physics2d;
const nav2d = e.nav2d;
const Vec2 = m.Vec2;
const Transform2D = physics2d.Transform2D;
const NavAgent2D = nav2d.NavAgent2D;

const Act = enum { door, restart, quit };

const target_look = 255;
const agent_colors = [_]m.Color{ m.Color.hex("5aa9ff"), m.Color.hex("ffa24a"), m.Color.hex("8be08b"), m.Color.hex("ff5a6a"), m.Color.hex("d68cff"), m.Color.hex("f2e55a") };

const Look = level.Look;

pub const DoorMode = enum { open, closed, cycle };

pub var world: *ecs.World = undefined;
var cam: ecs.Entity = undefined;
var map: e.input.ActionMap(Act) = .{};
pub var scene_source: e.scene.Source = undefined;
var in_editor = false;
var level_w: f32 = 0;
var level_h: f32 = 0;
pub var radius: f32 = 0;
pub var target_pos: Vec2 = .{};
var door_entity: ?ecs.Entity = null;
pub var door_mode: DoorMode = .open;
var close_door_on_load = false;
var overlay = false;
pub var ticks: u32 = 0;
var frames: u32 = 0;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 8;

fn levelReady() void {
    var bounds = level.fromWorld(world, e.fileio.alloc) catch @panic("oom");
    level_w = bounds.width;
    level_h = bounds.height;
    bounds.deinit(e.fileio.alloc);
    radius = if (nav2d.firstNavMesh(world)) |n| n.agent_radius else 0;
    var it = world.query(.{ Transform2D, Look }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(Look)) |t, l| {
            if (l.index == target_look) target_pos = t.pos;
        }
    }
    var agents = world.query(.{*NavAgent2D}).chunks();
    while (agents.next()) |ch| {
        for (ch.slice(NavAgent2D)) |*a| a.active = true;
    }
    door_entity = null;
    if (close_door_on_load and !in_editor) toggleDoor();
}

fn levelChanged() void {
    nav2d.rebake(world) catch |err| std.debug.print("nav2d: cannot bake the level again: {s}\n", .{@errorName(err)});
}

fn restart(ctx: *e.app.Ctx) void {
    close_door_on_load = door_entity != null;
    ctx.reloadScene();
}

pub fn toggleDoor() void {
    if (door_entity) |d| {
        world.destroy(d);
        door_entity = null;
    } else door_entity = level.spawnObstacle(world, level.door);
    levelChanged();
}

pub fn drawOverlay() void {
    const d = e.debug.of(world);
    if (overlay) _ = nav2d.drawMesh(world, d, .{ .color = m.Color.hex("2f6f9f") });
    var it = world.query(.{ Transform2D, NavAgent2D, Look }).chunks();
    var pts: [nav2d.Path.max_corners + 1]Vec2 = undefined;
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(NavAgent2D), ch.slice(Look)) |t, a, l| {
            if (!a.rt.has_path or a.rt.path.status == .none) continue;
            const all = a.rt.path.slice();
            const from = @min(a.rt.corner, all.len);
            pts[0] = t.pos;
            var n: usize = 1;
            for (all[from..]) |c| {
                pts[n] = c;
                n += 1;
            }
            const col = agent_colors[l.index % agent_colors.len];
            d.polyline2d(pts[0..n], false, .{ .color = col });
            for (pts[1..n]) |c| d.cross2d(c, 3, .{ .color = col });
        }
    }
}

/// One tick of the game without the debug drawing: the check runs it too.
pub fn step(ctx: *e.app.Ctx, dt: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.door)) toggleDoor();
    if (map.justPressed(.restart) and !in_editor) restart(ctx);
    if (door_mode == .cycle and (ticks == 120 or ticks == 600)) toggleDoor();
    world.update(dt);
    ticks += 1;
}

fn outline(o: *const level.Obstacle, buf: []Vec2) []Vec2 {
    switch (o.shape) {
        .box => |h| {
            const cs = [4]Vec2{ .{ .x = -h.x, .y = -h.y }, .{ .x = h.x, .y = -h.y }, .{ .x = h.x, .y = h.y }, .{ .x = -h.x, .y = h.y } };
            for (cs, 0..) |c, i| buf[i] = o.toWorld(c);
            return buf[0..4];
        },
        .circle => |r| {
            for (0..24) |i| buf[i] = o.pos.add(Vec2.fromAngle(@as(f32, @floatFromInt(i)) * (m.TAU / 24.0)).scale(r));
            return buf[0..24];
        },
        .capsule => |cp| {
            const a = o.toWorld(cp.a);
            const b = o.toWorld(cp.b);
            const dir = b.sub(a);
            const base: f32 = if (dir.length() > 0) dir.angle() else 0;
            var n: usize = 0;
            for (0..13) |i| {
                buf[n] = b.add(Vec2.fromAngle(base - m.PI * 0.5 + @as(f32, @floatFromInt(i)) * (m.PI / 12.0)).scale(cp.radius));
                n += 1;
            }
            for (0..13) |i| {
                buf[n] = a.add(Vec2.fromAngle(base + m.PI * 0.5 + @as(f32, @floatFromInt(i)) * (m.PI / 12.0)).scale(cp.radius));
                n += 1;
            }
            return buf[0..n];
        },
    }
}

fn renderWorld() void {
    frames += 1;
    const zoom = @min(gfx.view_w / level_w, gfx.view_h / level_h) * 0.97;
    const c2 = world.get(camera2d.Camera2D, cam).?;
    if (c2.zoom != zoom) {
        c2.zoom = zoom;
        world.get(Transform2D, cam).?.pos = .{ .x = level_w * 0.5, .y = level_h * 0.5 };
        camera2d.snap(world);
    }

    const cv = gfx.layer("world");
    cv.rect(m.Rect.r(0, 0, level_w, level_h), m.Color.hex("10172a"));
    var buf: [64]Vec2 = undefined;
    var oit = world.query(.{ Transform2D, physics2d.Body2D, level.Collider2D }).chunks();
    while (oit.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(level.Collider2D)) |t, c| {
            const o = level.Obstacle.init(t.pos, t.rot, c.shape);
            cv.polygon(outline(&o, &buf), m.Color.hex("55607a"), null, 0);
        }
    }
    cv.circle(target_pos, 6, m.Color.hex("ffffff"));
    var it = world.query(.{ Transform2D, steering.SteerAgent, Look }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(steering.SteerAgent), ch.slice(Look)) |t, a, l| {
            cv.circle(t.pos, a.radius, agent_colors[l.index % agent_colors.len]);
        }
    }
    if (shot_path) |p| {
        if (frames == shot_frame) gfx.requestScreenshot(p);
        if (frames == shot_frame + 8) e.app.requestQuit(0);
    }
}

pub const Game = struct {
    pub const Flags = struct {
        overlay: bool = false,
        debug_draw: bool = false,
        door: DoorMode = .open,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 8,
    };

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "Navigation in 2D";
    }

    pub const components = level.scene_types;

    pub fn install(ctx: *e.app.Ctx, flags: Flags) void {
        const w = ctx.world;
        physics2d.install(w, .{ .layers = level.L.Matrix.none(), .gravity = Vec2{} });
        camera2d.install(w, .{});
        cam = w.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
        nav2d.install(w, .{ .debug_draw = flags.debug_draw });
        nav2d.bakeFrom(w, level.Layer);
        steering.install(w, .{ .seed = 1 });
    }

    pub fn sceneLoaded(_: *Game, _: *e.app.Ctx) void {
        levelReady();
    }

    pub fn init(_: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        world = ctx.world;
        scene_source = ctx.source;
        in_editor = ctx.mode == .editor;
        overlay = flags.overlay;
        door_mode = flags.door;
        close_door_on_load = flags.door == .closed;
        shot_path = flags.shot;
        shot_frame = flags.shot_frame;
        map.bind(.door, &.{.{ .key = .O }});
        map.bind(.restart, &.{.{ .key = .R }});
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn tick(_: *Game, ctx: *e.app.Ctx, dt: f32) void {
        step(ctx, dt);
        drawOverlay();
    }

    pub fn render(_: *Game, _: *e.app.Ctx, _: f32) void {
        renderWorld();
    }
};

pub const options: e.app.Options = .{
    .name = "nav2d",
    .scene = level.scene_path,
    .world_update = .game,
    .graph = "nav2d.zon",
    .files = @import("game_files").files,
    .audio = false,
    .width = 1600,
    .height = 900,
    .editor = .{ .new_entity_components = &.{"Transform2D"}, .grid = 20 },
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, options);
}
