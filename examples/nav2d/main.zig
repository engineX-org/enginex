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
const e = @import("enginex");
const level = @import("level.zig");
const std = @import("std");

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

fn outline(o: *const level.Obstacle, buf: []Vec2) []Vec2 {
    switch (o.shape) {
        .box => |h| {
            const cs = [4]Vec2{ .{ .x = -h.x, .y = -h.y }, .{ .x = h.x, .y = -h.y }, .{ .x = h.x, .y = h.y }, .{ .x = -h.x, .y = h.y } };
            for (cs, 0..) |c, i| buf[i] = o.toWorld(c);
            return buf[0..4];
        },
        .circle => |r| {
            for (0..24) |i| buf[i] = o.pos.add(Vec2.fromAngle(@as(f32, @floatFromInt(i)) * (m.tau / 24.0)).scale(r));
            return buf[0..24];
        },
        .capsule => |cp| {
            const a = o.toWorld(cp.a);
            const b = o.toWorld(cp.b);
            const dir = b.sub(a);
            const base: f32 = if (dir.length() > 0) dir.angle() else 0;
            var n: usize = 0;
            for (0..13) |i| {
                buf[n] = b.add(Vec2.fromAngle(base - m.pi * 0.5 + @as(f32, @floatFromInt(i)) * (m.pi / 12.0)).scale(cp.radius));
                n += 1;
            }
            for (0..13) |i| {
                buf[n] = a.add(Vec2.fromAngle(base + m.pi * 0.5 + @as(f32, @floatFromInt(i)) * (m.pi / 12.0)).scale(cp.radius));
                n += 1;
            }
            return buf[0..n];
        },
    }
}

pub const Game = struct {
    world: *ecs.World,
    cam: ecs.Entity,
    map: e.input.ActionMap(Act),
    scene_source: e.scene.Source,
    in_editor: bool,
    level_w: f32,
    level_h: f32,
    radius: f32,
    target_pos: Vec2,
    door_entity: ?ecs.Entity,
    door_mode: DoorMode,
    close_door_on_load: bool,
    overlay: bool,
    ticks: u32,
    frames: u32,
    shot_path: ?[:0]const u8,
    shot_frame: u32,
    gpa: std.mem.Allocator,
    run: *e.app.Run,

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
        _ = w.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
        nav2d.install(w, .{ .debug_draw = flags.debug_draw });
        nav2d.bakeFrom(w, level.Layer);
        steering.install(w, .{ .seed = 1 });
    }

    pub fn sceneLoaded(g: *Game, _: *e.app.Ctx) void {
        var cams = g.world.query(.{camera2d.Camera2D}).chunks();
        g.cam = cams.next().?.entities()[0];
        g.levelReady();
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{
            .run = o.ctx.run,
            .world = o.ctx.world,
            .cam = undefined,
            .map = .{},
            .scene_source = o.ctx.source,
            .in_editor = o.ctx.mode == .editor,
            .level_w = 0,
            .level_h = 0,
            .radius = 0,
            .target_pos = .{},
            .door_entity = null,
            .door_mode = o.flags.door,
            .close_door_on_load = o.flags.door == .closed,
            .overlay = o.flags.overlay,
            .ticks = 0,
            .frames = 0,
            .shot_path = o.flags.shot,
            .shot_frame = o.flags.shot_frame,
            .gpa = o.gpa,
        };
        g.map.bind(.door, &.{.{ .key = .O }});
        g.map.bind(.restart, &.{.{ .key = .R }});
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.step(ctx, dt);
        g.drawOverlay();
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        g.renderWorld(gx);
    }

    fn levelReady(g: *Game) void {
        var bounds = level.fromWorld(g.world, e.fileio.alloc) catch @panic("oom");
        g.level_w = bounds.width;
        g.level_h = bounds.height;
        bounds.deinit(e.fileio.alloc);
        g.radius = if (nav2d.firstNavMesh(g.world)) |n| n.agent_radius else 0;
        var it = g.world.query(.{ Transform2D, Look }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(Look)) |t, l| {
                if (l.index == target_look) g.target_pos = t.pos;
            }
        }
        var agents = g.world.query(.{*NavAgent2D}).chunks();
        while (agents.next()) |ch| {
            for (ch.slice(NavAgent2D)) |*a| a.active = true;
        }
        g.door_entity = null;
        if (g.close_door_on_load and !g.in_editor) g.toggleDoor();
    }

    fn levelChanged(g: *Game) void {
        nav2d.rebake(g.world) catch |err| e.log.err("nav2d: cannot bake the level again: {s}\n", .{@errorName(err)});
    }

    fn restart(g: *Game, ctx: *e.app.Ctx) void {
        g.close_door_on_load = g.door_entity != null;
        ctx.reloadScene();
    }

    pub fn toggleDoor(g: *Game) void {
        if (g.door_entity) |d| {
            g.world.destroy(d);
            g.door_entity = null;
        } else g.door_entity = level.spawnObstacle(g.world, level.door);
        g.levelChanged();
    }

    pub fn drawOverlay(g: *Game) void {
        const d = e.debug.of(g.world);
        if (g.overlay) _ = nav2d.drawMesh(g.world, d, .{ .color = m.Color.hex("2f6f9f") });
        var it = g.world.query(.{ Transform2D, NavAgent2D, Look }).chunks();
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
                d.polyline2d(.{ .pts = pts[0..n], .closed = false, .s = .{ .color = col } });
                for (pts[1..n]) |c| d.cross2d(c, 3, .{ .color = col });
            }
        }
    }

    pub fn step(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) g.run.requestQuit(0);
        if (g.map.justPressed(.door)) g.toggleDoor();
        if (g.map.justPressed(.restart) and !g.in_editor) g.restart(ctx);
        if (g.door_mode == .cycle and (g.ticks == 120 or g.ticks == 600)) g.toggleDoor();
        g.world.update(dt);
        g.ticks += 1;
    }

    fn renderWorld(g: *Game, gx: *gfx.Gfx) void {
        g.frames += 1;
        const zoom = @min(gx.view_w / g.level_w, gx.view_h / g.level_h) * 0.97;
        const c2 = g.world.get(camera2d.Camera2D, g.cam).?;
        if (c2.zoom != zoom) {
            c2.zoom = zoom;
            g.world.get(Transform2D, g.cam).?.pos = .{ .x = g.level_w * 0.5, .y = g.level_h * 0.5 };
            camera2d.snap(g.world);
        }

        const cv = gx.layer("world");
        cv.rect(m.Rect.r(0, 0, g.level_w, g.level_h), m.Color.hex("10172a"));
        var buf: [64]Vec2 = undefined;
        var oit = g.world.query(.{ Transform2D, physics2d.Body2D, level.Collider2D }).chunks();
        while (oit.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(level.Collider2D)) |t, c| {
                const o = level.Obstacle.init(t.pos, t.rot, c.shape);
                cv.polygon(outline(&o, &buf), m.Color.hex("55607a"), null, 0);
            }
        }
        cv.circle(g.target_pos, 6, m.Color.hex("ffffff"));
        var it = g.world.query(.{ Transform2D, steering.SteerAgent, Look }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(steering.SteerAgent), ch.slice(Look)) |t, a, l| {
                cv.circle(t.pos, a.radius, agent_colors[l.index % agent_colors.len]);
            }
        }
        if (g.shot_path) |p| {
            if (g.frames == g.shot_frame) gx.requestScreenshot(p);
            if (g.frames == g.shot_frame + 8) g.run.requestQuit(0);
        }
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
