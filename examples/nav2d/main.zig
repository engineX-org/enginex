//! nav2d: example for `enginex.nav2d`, 2D navigation on a top down map.
//!
//!   zig build nav2d -- [--overlay] [--debug-draw] [--shot=/abs/file.png] [--shot-frame=8]
//!   zig build nav2d -- --headless --check [--workers=N] [--door=open|closed|cycle]   (cycle: open, closes at tick 120, opens at tick 600) [--expect-state=0x..]   (exits 1 on a failure)
//!   zig build -Doptimize=ReleaseFast nav2d -- --bench      (bake, queries, memory, path length on two maps)
//!   zig build nav2d -- --fuzz=N [--fuzz-seed=S]            (random layouts through the bake)
//!
//! Keys: O closes or opens the door (the mesh is baked again), R restarts, Esc quits.
const std = @import("std");
const e = @import("enginex");
const level = @import("level.zig");
const bench = @import("bench.zig");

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

const radius: f32 = 9;
const target_pos = Vec2{ .x = 1180, .y = 590 };
const starts = [_]Vec2{
    .{ .x = 60, .y = 60 },
    .{ .x = 60, .y = 360 },
    .{ .x = 1200, .y = 60 },
    .{ .x = 60, .y = 660 },
    .{ .x = 700, .y = 60 },
    .{ .x = 300, .y = 360 },
};
const agent_colors = [_]m.Color{ m.Color.hex("5aa9ff"), m.Color.hex("ffa24a"), m.Color.hex("8be08b"), m.Color.hex("ff5a6a"), m.Color.hex("d68cff"), m.Color.hex("f2e55a") };

pub const Look = struct { index: u8 = 0 };

const DoorMode = enum { open, closed, cycle };

var world: ecs.World = undefined;
var cam: ecs.Entity = undefined;
var map: e.input.ActionMap(Act) = .{};
var lvl: level.Level = undefined;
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

fn build() !void {
    const gpa = e.fileio.alloc;
    world = try ecs.World.init(gpa, .{ .threads = threads_arg });
    physics.install(&world, .{ .layers = level.L.Matrix.none(), .gravity = Vec2{} });
    camera.install(&world, .{});
    cam = world.spawn(.{ Transform2D{}, camera.Camera2D{} });
    lvl = level.testMap(gpa);
    level.spawnAll(&world, &lvl);
    nav2d.install(&world, .{ .debug_draw = debug_arg });
    nav2d.bakeFrom(&world, level.Layer);
    _ = world.spawn(.{nav2d.NavMesh2D{ .agent_radius = radius }});
    steering.install(&world, .{ .seed = 1 });
    if (door_mode == .closed) door_entity = level.spawnObstacle(&world, level.door);
    spawnAgents();
}

fn teardown() void {
    world.deinit();
    lvl.deinit(e.fileio.alloc);
}

fn spawnAgents() void {
    const target = world.spawn(.{ Transform2D{ .pos = target_pos }, Look{ .index = 255 } });
    for (starts, 0..) |s, i| {
        var na: NavAgent2D = .{ .stopping_distance = 28, .corner_reach = 1, .speed = 110 };
        na.setTargetEntity(target);
        _ = world.spawn(.{
            Transform2D{ .pos = s },
            steering.Agent{ .radius = radius, .max_speed = 110, .max_acceleration = 600, .time_horizon = 1.5, .max_neighbors = 8 },
            na,
            Look{ .index = @intCast(i) },
        });
    }
}

fn toggleDoor() void {
    if (door_entity) |d| {
        world.destroy(d);
        door_entity = null;
    } else door_entity = level.spawnObstacle(&world, level.door);
}

fn clearAgents() void {
    var doomed: std.ArrayList(ecs.Entity) = .empty;
    defer doomed.deinit(e.fileio.alloc);
    var it = world.query(.{Look}).chunks();
    while (it.next()) |ch| doomed.appendSlice(e.fileio.alloc, ch.entities()) catch @panic("oom");
    for (doomed.items) |d| world.destroy(d);
}

fn init(_: *anyopaque) void {
    map.bind(.door, &.{.{ .key = .O }});
    map.bind(.restart, &.{.{ .key = .R }});
    map.bind(.quit, &.{.{ .key = .ESCAPE }});
}

fn shutdown(_: *anyopaque) void {}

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

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    map.update();
    if (map.justPressed(.quit)) e.app.requestQuit(0);
    if (map.justPressed(.door)) toggleDoor();
    if (map.justPressed(.restart)) {
        clearAgents();
        spawnAgents();
    }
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

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    frames += 1;
    const zoom = @min(gfx.view_w / lvl.width, gfx.view_h / lvl.height) * 0.97;
    const c2 = world.get(camera.Camera2D, cam).?;
    if (c2.zoom != zoom) {
        c2.zoom = zoom;
        world.get(Transform2D, cam).?.pos = .{ .x = lvl.width * 0.5, .y = lvl.height * 0.5 };
        camera.snap(&world);
    }
    _ = camera.viewForRender(&world, alpha);

    const cv = gfx.layer("world");
    cv.rect(m.Rect.r(0, 0, lvl.width, lvl.height), m.Color.hex("10172a"));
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
    if (argValue(args, "fuzz")) |n| {
        const first: u64 = if (argValue(args, "fuzz-seed")) |v| (std.fmt.parseInt(u64, v, 10) catch 1) else 1;
        const rep = nav2d.fuzz.run(e.fileio.alloc, first, std.fmt.parseInt(u32, n, 10) catch 1000);
        if (rep.failure) |f| {
            nav2d.fuzz.describe(e.fileio.alloc, rep.failed_seed.?);
            std.debug.print("nav2d fuzz: seed {d} failed with {s}\n", .{ rep.failed_seed.?, @errorName(f) });
        }
        std.debug.print("nav2d fuzz: {d} cases, {d} triangles, {d} crossings, {d} points, {d} paths ({d} not compared: the reference squeezes through a closed passage), worst length ratio {d:.4} (seed {d}, from ({d:.3}, {d:.3}) to ({d:.3}, {d:.3})): {s}\n", .{ rep.cases, rep.triangles, rep.splits, rep.points, rep.paths, rep.squeezes, rep.max_ratio, rep.max_seed, rep.max_pair[0].x, rep.max_pair[0].y, rep.max_pair[1].x, rep.max_pair[1].y, if (rep.failure == null) "ok" else "FAILED" });
        std.process.exit(if (rep.failure == null) 0 else 1);
    }
    if (argValue(args, "fuzz-explain")) |v| {
        var it = std.mem.splitScalar(u8, v, ',');
        var vals: [5]f32 = undefined;
        for (&vals) |*x| x.* = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
        nav2d.fuzz.describe(e.fileio.alloc, @intFromFloat(vals[0]));
        try nav2d.fuzz.explain(e.fileio.alloc, @intFromFloat(vals[0]), .{ .x = vals[1], .y = vals[2] }, .{ .x = vals[3], .y = vals[4] });
        std.process.exit(0);
    }
    if (hasFlag(args, "bench")) return bench.run(e.fileio.alloc);
    const headless = hasFlag(args, "headless");
    checking = hasFlag(args, "check");
    overlay = hasFlag(args, "overlay");
    debug_arg = hasFlag(args, "debug-draw");
    if (argValue(args, "door")) |v| door_mode = std.meta.stringToEnum(DoorMode, v) orelse .open;
    threads_arg = if (argValue(args, "workers")) |w| (std.fmt.parseInt(u32, w, 10) catch null) else null;
    shot_path = argValue(args, "shot");
    if (argValue(args, "shot-frame")) |v| shot_frame = std.fmt.parseInt(u32, v, 10) catch shot_frame;
    if (argValue(args, "expect-state")) |v| expect_state = std.fmt.parseInt(u64, std.mem.trimStart(u8, v, "0x"), 16) catch null;
    try build();
    defer teardown();

    var dummy: u8 = 0;
    const app_game: e.app.Game = .{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown };
    const config: e.app.Config = .{
        .title = "Navigation in 2D",
        .app_name = "Nav2D",
        .audio = false,
        .headless = headless,
        .lockstep = hasFlag(args, "lockstep") or checking,
        .render_graph = .{
            .name = "nav2d.zon",
            .embedded = @embedFile("nav2d.zon"),
            .path = e.fileio.projectFile("/nav2d.zon"),
        },
    };
    std.process.exit(e.app.run(app_game, config));
}
