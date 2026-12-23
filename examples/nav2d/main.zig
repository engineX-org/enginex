//! nav2d: example for `enginex.nav2d`, 2D navigation on a top down map.
//!
//!   zig build nav2d -- [--overlay] [--debug-draw] [--shot=/abs/file.png] [--shot-frame=8]
//!   zig build nav2d -- --headless --check [--workers=N] [--door=open|closed|cycle]   (cycle: open, closes at tick 120, opens at tick 600) [--expect-state=0x..]   (exits 1 on a failure)
//!   zig build -Doptimize=ReleaseFast nav2d -- --bench      (bake, queries, memory, path length on two maps; a tool, it writes no profiler report)
//!   zig build nav2d -- --fuzz=N [--fuzz-seed=S]            (random layouts through the bake)
//!   zig build nav2d -- --headless --nav-check              (the committed assets/nav2d.navmesh2d and its stamp are a fresh bake of the scene)
//!   zig build nav2d -- --headless --nav-bake               (writes them again)
//!   zig build nav2d -- --editor [--editor-nav-check]       (the scene in the editor: Bake navigation, the Nav mesh overlay; see editor_check.zig)
//!
//! Keys: O closes or opens the door (the mesh is baked again), R restarts, Esc quits.
const std = @import("std");
const e = @import("enginex");
const level = @import("level.zig");
const bench = @import("bench.zig");
const editor_check = @import("editor_check.zig");

const ecs = e.ecs;
const gfx = e.gfx;
const m = e.math;
const steering = e.steering;
const camera = e.camera;
const physics = e.physics;
const nav2d = e.nav2d;
const Vec2 = m.Vec2;
const Transform2D = physics.Transform2D;
const NavAgent2D = nav2d.NavAgent2D;

const Act = enum { door, restart, quit };

const target_look = 255;
const agent_colors = [_]m.Color{ m.Color.hex("5aa9ff"), m.Color.hex("ffa24a"), m.Color.hex("8be08b"), m.Color.hex("ff5a6a"), m.Color.hex("d68cff"), m.Color.hex("f2e55a") };

const Look = level.Look;

const DoorMode = enum { open, closed, cycle };

var world: ecs.World = undefined;
var cam: ecs.Entity = undefined;
var map: e.input.ActionMap(Act) = .{};
var loaded: level.Loaded = undefined;
var scene_source: e.scene.Source = undefined;
var in_editor = false;
var level_w: f32 = 0;
var level_h: f32 = 0;
var radius: f32 = 0;
var target_pos: Vec2 = .{};
var editor_nav: editor_check.Check = .{};
var door_entity: ?ecs.Entity = null;
var door_mode: DoorMode = .open;
var threads_arg: ?u32 = null;
var overlay = false;
var debug_arg = false;
var checking = false;
var ticks: u32 = 0;
var frames: u32 = 0;
var hash: m.det.StateHash = .{};
var min_clearance: f32 = std.math.inf(f32);
var min_at: Vec2 = .{};
var min_tick: u32 = 0;
var shot_path: ?[:0]const u8 = null;
var shot_frame: u32 = 8;
var expect_state: ?u64 = null;

fn build(scene_text: ?[:0]const u8) !void {
    const gpa = e.fileio.alloc;
    world = try ecs.World.init(gpa, .{ .threads = threads_arg });
    errdefer world.deinit();
    physics.install(&world, .{ .layers = level.L.Matrix.none(), .gravity = Vec2{} });
    camera.install(&world, .{});
    cam = world.spawn(.{ Transform2D{}, camera.Camera2D{} });
    nav2d.install(&world, .{ .debug_draw = debug_arg });
    nav2d.bakeFrom(&world, level.Layer);
    steering.install(&world, .{ .seed = 1 });
    try loaded.init(&world, scene_source, scene_text);
    errdefer loaded.deinit();

    var bounds = try level.fromWorld(&world, gpa);
    level_w = bounds.width;
    level_h = bounds.height;
    bounds.deinit(gpa);
    radius = if (nav2d.firstNavMesh(&world)) |n| n.agent_radius else 0;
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
}

fn teardown() void {
    loaded.deinit();
    world.deinit();
}

fn levelChanged() void {
    nav2d.rebake(&world) catch |err| std.debug.print("nav2d: cannot bake the level again: {s}\n", .{@errorName(err)});
}

fn restart() void {
    const closed = door_entity != null;
    teardown();
    build(null) catch @panic("nav2d: the scene does not load any more");
    if (closed) toggleDoor();
}

fn toggleDoor() void {
    if (door_entity) |d| {
        world.destroy(d);
        door_entity = null;
    } else door_entity = level.spawnObstacle(&world, level.door);
    levelChanged();
}

fn drawOverlay() void {
    const d = e.debug.of(&world);
    if (overlay) _ = nav2d.drawMesh(&world, d, .{ .color = m.Color.hex("2f6f9f") });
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

fn obstaclesNow(out: *std.ArrayList(nav2d.Obstacle)) void {
    nav2d.geometry.collectStatic(&world, level.Layer, e.fileio.alloc, out) catch @panic("oom");
}

fn pathClearance(obstacles: []const nav2d.Obstacle, p: *const nav2d.Path) f32 {
    var worst: f32 = std.math.inf(f32);
    var i: usize = 1;
    while (i < p.len) : (i += 1) {
        const a = p.corners[i - 1];
        const b = p.corners[i];
        const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(a.dist(b) / 4))));
        for (0..steps + 1) |k| {
            const at = a.lerp(b, @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(steps)));
            worst = @min(worst, nav2d.geometry.minSdf(obstacles, at));
        }
    }
    return worst;
}

fn tickWorld(dt: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.door)) toggleDoor();
    if (map.justPressed(.restart) and !in_editor) restart();
    if (door_mode == .cycle and (ticks == 120 or ticks == 600)) toggleDoor();
    world.update(dt);
    ticks += 1;
    if (!checking) drawOverlay();
    if (checking) {
        var obstacles: std.ArrayList(nav2d.Obstacle) = .empty;
        defer obstacles.deinit(e.fileio.alloc);
        obstaclesNow(&obstacles);
        var it = world.query(.{ Transform2D, NavAgent2D }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(Transform2D), ch.slice(NavAgent2D)) |t, a| {
                hash.update(t.pos);
                if (!a.rt.has_path or a.rt.path.status == .none) continue;
                const c = pathClearance(obstacles.items, &a.rt.path);
                if (c < min_clearance) {
                    min_clearance = c;
                    min_at = t.pos;
                    min_tick = ticks;
                }
            }
        }
        if (ticks == 1500) finishCheck();
    }
}

fn finishCheck() void {
    var arrived: u32 = 0;
    var total: u32 = 0;
    var it = world.query(.{ Transform2D, NavAgent2D, steering.Agent }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(NavAgent2D), ch.slice(steering.Agent)) |t, a, s| {
            total += 1;
            if (a.state == .arrived and t.pos.dist(target_pos) < 60) {
                arrived += 1;
            } else {
                std.debug.print("  not arrived: ({d:.1}, {d:.1}), {d:.1} from the target, state {s}, wants {d:.0} px/s, moves at {d:.0} px/s\n", .{ t.pos.x, t.pos.y, t.pos.dist(target_pos), @tagName(a.state), a.desired_velocity.length(), s.rt.out.length() });
            }
        }
    }
    std.debug.print("  closest path to a wall seen by the agent at ({d:.1}, {d:.1}), tick {d}\n", .{ min_at.x, min_at.y, min_tick });
    const state = hash.final();
    const clear = min_clearance >= radius - 0.1;
    const ok = arrived == total and clear and (expect_state == null or expect_state.? == state);
    std.debug.print("nav2d: door={s} ticks={d} arrived={d}/{d} path_clearance={d:.2} (radius {d:.0}) rebakes={d} state=0x{x:0>16} {s}\n", .{ @tagName(door_mode), ticks, arrived, total, min_clearance, radius, nav2d.rebakeCount(&world), state, if (ok) "ok" else "FAILED" });
    e.app.requestQuit(if (ok) 0 else 1);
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

fn renderWorld(alpha: f32) void {
    frames += 1;
    const zoom = @min(gfx.view_w / level_w, gfx.view_h / level_h) * 0.97;
    const c2 = world.get(camera.Camera2D, cam).?;
    if (c2.zoom != zoom) {
        c2.zoom = zoom;
        world.get(Transform2D, cam).?.pos = .{ .x = level_w * 0.5, .y = level_h * 0.5 };
        camera.snap(&world);
    }
    _ = camera.viewForRender(&world, alpha);

    const cv = gfx.layer("world");
    cv.rect(m.Rect.r(0, 0, level_w, level_h), m.Color.hex("10172a"));
    var buf: [64]Vec2 = undefined;
    var oit = world.query(.{ Transform2D, physics.Body2D, level.Collider2D }).chunks();
    while (oit.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(level.Collider2D)) |t, c| {
            const o = level.Obstacle.init(t.pos, t.rot, c.shape);
            cv.polygon(outline(&o, &buf), m.Color.hex("55607a"), null, 0);
        }
    }
    cv.circle(target_pos, 6, m.Color.hex("ffffff"));
    var it = world.query(.{ Transform2D, steering.Agent, Look }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(steering.Agent), ch.slice(Look)) |t, a, l| {
            cv.circle(t.pos, a.radius, agent_colors[l.index % agent_colors.len]);
        }
    }
    if (shot_path) |p| {
        if (frames == shot_frame) gfx.requestScreenshot(p);
        if (frames == shot_frame + 8) e.app.requestQuit(0);
    }
}

const Game = struct {
    pub const Flags = struct {
        overlay: bool = false,
        debug_draw: bool = false,
        check: bool = false,
        door: DoorMode = .open,
        workers: ?u32 = null,
        shot: ?[:0]const u8 = null,
        shot_frame: u32 = 8,
        expect_state: ?[:0]const u8 = null,
        fuzz: ?u32 = null,
        fuzz_seed: u64 = 1,
        fuzz_explain: ?[:0]const u8 = null,
        nav_check: bool = false,
        nav_bake: bool = false,
        editor_nav_check: bool = false,
        editor_nav_shots: ?[:0]const u8 = null,
    };

    pub fn tool(ctx: *e.app.Ctx, flags: Flags) ?u8 {
        if (flags.fuzz) |n| {
            const rep = nav2d.fuzz.run(e.fileio.alloc, flags.fuzz_seed, n);
            if (rep.failure) |f| {
                nav2d.fuzz.describe(e.fileio.alloc, rep.failed_seed.?);
                std.debug.print("nav2d fuzz: seed {d} failed with {s}\n", .{ rep.failed_seed.?, @errorName(f) });
            }
            std.debug.print("nav2d fuzz: {d} cases, {d} triangles, {d} crossings, {d} points, {d} paths ({d} not compared: the reference squeezes through a closed passage), worst length ratio {d:.4} (seed {d}, from ({d:.3}, {d:.3}) to ({d:.3}, {d:.3})): {s}\n", .{ rep.cases, rep.triangles, rep.splits, rep.points, rep.paths, rep.squeezes, rep.max_ratio, rep.max_seed, rep.max_pair[0].x, rep.max_pair[0].y, rep.max_pair[1].x, rep.max_pair[1].y, if (rep.failure == null) "ok" else "FAILED" });
            return if (rep.failure == null) 0 else 1;
        }
        if (flags.fuzz_explain) |v| {
            var it = std.mem.splitScalar(u8, v, ',');
            var vals: [5]f32 = undefined;
            for (&vals) |*x| x.* = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
            nav2d.fuzz.describe(e.fileio.alloc, @intFromFloat(vals[0]));
            nav2d.fuzz.explain(e.fileio.alloc, @intFromFloat(vals[0]), .{ .x = vals[1], .y = vals[2] }, .{ .x = vals[3], .y = vals[4] }) catch return 1;
            return 0;
        }
        if (ctx.flags.bench != null) {
            bench.run(e.fileio.alloc, ctx.source) catch return 1;
            return 0;
        }
        if (flags.nav_check or flags.nav_bake) {
            if (ctx.flags.assets) |a| e.fileio.setAssetRoot(a) else _ = e.fileio.useDefaultAssetRoot();
            return bakedFile(ctx.source, flags.nav_bake);
        }
        return null;
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "Navigation in 2D";
        cfg.lockstep = cfg.lockstep or flags.check;
    }

    pub fn init(_: *Game, ctx: *e.app.Ctx, flags: Flags) !void {
        scene_source = ctx.source;
        in_editor = ctx.mode == .editor;
        checking = flags.check;
        overlay = flags.overlay;
        debug_arg = flags.debug_draw;
        door_mode = flags.door;
        threads_arg = flags.workers;
        shot_path = flags.shot;
        shot_frame = flags.shot_frame;
        if (flags.expect_state) |v| {
            expect_state = std.fmt.parseInt(u64, std.mem.trimStart(u8, v, "0x"), 16) catch {
                std.debug.print("nav2d: --expect-state needs a hex number\n", .{});
                std.process.exit(2);
            };
        }
        try build(null);
        if (door_mode == .closed and !in_editor) toggleDoor();
        map.bind(.door, &.{.{ .key = .O }});
        map.bind(.restart, &.{.{ .key = .R }});
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
    }

    pub fn deinit(_: *Game) void {
        teardown();
    }

    pub fn tick(_: *Game, _: *e.app.Ctx, dt: f32) void {
        tickWorld(dt);
    }

    pub fn render(_: *Game, _: *e.app.Ctx, alpha: f32) void {
        renderWorld(alpha);
    }

    pub fn configureEditor(_: *Game, o: *e.editor.Options, flags: Flags) void {
        o.scene_path = level.scene_path;
        o.grid = 20;
        if (!flags.editor_nav_check) return;
        if (flags.editor_nav_shots) |dir| editor_nav.dir = dir;
        editor_nav.source = &scene_source;
        o.script = editor_nav.hook();
    }

    pub fn editorWorld(_: *Game) *ecs.World {
        return &world;
    }

    pub fn editorScene(_: *Game) e.editor.SceneRefs {
        return .{ .prefabs = &loaded.prefabs, .loaded = &loaded.result };
    }

    pub fn editorReload(_: *Game, bytes: []const u8) void {
        const copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        defer e.fileio.alloc.free(copy);
        teardown();
        build(copy) catch @panic("the editor handed over a scene that does not load");
    }
};

fn bakedFile(source: e.scene.Source, write: bool) u8 {
    const gpa = e.fileio.alloc;
    var fresh: level.Fresh = undefined;
    fresh.init(source, null) catch return 1;
    defer fresh.deinit();
    var mesh = nav2d.bakeLevel(&fresh.world, gpa) catch |err| {
        std.debug.print("nav2d: the scene does not bake: {s}\n", .{@errorName(err)});
        return 1;
    };
    defer mesh.deinit();
    const blob = mesh.save(gpa) catch return 1;
    defer gpa.free(blob);
    const stamp = nav2d.sourceHash(&fresh.world).?;
    if (write) {
        var pb: [1024]u8 = undefined;
        const path = e.fileio.assetPath(&pb, level.mesh_asset);
        nav2d.save(path, blob) catch return 1;
        nav2d.saveStamp(path, stamp) catch return 1;
        std.debug.print("nav2d: baked {d} triangles, {d} bytes to {s}\n", .{ mesh.tris.len, blob.len, path });
        return 0;
    }
    const committed = e.fileio.readAsset(level.mesh_asset) orelse {
        std.debug.print("nav2d: nav check FAILED: {s} is missing (zig build nav2d-nav-bake)\n", .{level.mesh_asset});
        return 1;
    };
    defer gpa.free(committed);
    const same = std.mem.eql(u8, committed, blob);
    const stamped = nav2d.readStamp(level.mesh_asset);
    const ok = same and stamped != null and stamped.? == stamp;
    std.debug.print("nav2d: nav check: {s} has {d} bytes, a fresh bake of the scene {d} ({s}); its stamp is {?x}, the scene hashes to {x} {s}\n", .{ level.mesh_asset, committed.len, blob.len, if (same) "the same bytes" else "other bytes", stamped, stamp, if (ok) "ok" else "FAILED (zig build nav2d-nav-bake)" });
    return if (ok) 0 else 1;
}

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "nav2d",
        .graph = "nav2d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
