//! The headless check of nav2d (`--check`): every agent reaches the target around the walls, no path
//! comes closer to a wall than the agent's radius, and the positions of all ticks hash to `--expect-state`.
const std = @import("std");
const e = @import("enginex");
const log = e.log;
const level = @import("level.zig");
const game = @import("main.zig");

const m = e.math;
const steering = e.steering;
const physics2d = e.physics2d;
const nav2d = e.nav2d;
const Vec2 = m.Vec2;
const Transform2D = physics2d.Transform2D;
const NavAgent2D = nav2d.NavAgent2D;

var hash: m.det.StateHash = .{};
var min_clearance: f32 = std.math.inf(f32);
var min_at: Vec2 = .{};
var min_tick: u32 = 0;
var expect_state: ?u64 = null;

/// `--expect-state=0x..`: the state hash the run must end with.
pub fn expect(text: ?[:0]const u8) void {
    const v = text orelse return;
    expect_state = std.fmt.parseInt(u64, std.mem.trimStart(u8, v, "0x"), 16) catch {
        log.err("nav2d: --expect-state needs a hex number\n", .{});
        std.process.exit(2);
    };
}

fn obstaclesNow(out: *std.ArrayList(nav2d.Obstacle)) void {
    nav2d.geometry.collectStatic(game.world, level.Layer, e.fileio.alloc, out) catch @panic("oom");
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

/// Called after every tick of the game.
pub fn tick() void {
    const world = game.world;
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
                min_tick = game.ticks;
            }
        }
    }
    if (game.ticks == 1500) finish();
}

fn finish() void {
    const world = game.world;
    var arrived: u32 = 0;
    var total: u32 = 0;
    var it = world.query(.{ Transform2D, NavAgent2D, steering.SteerAgent }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(NavAgent2D), ch.slice(steering.SteerAgent)) |t, a, s| {
            total += 1;
            if (a.state == .arrived and t.pos.dist(game.target_pos) < 60) {
                arrived += 1;
            } else {
                log.err("  not arrived: ({d:.1}, {d:.1}), {d:.1} from the target, state {s}, wants {d:.0} px/s, moves at {d:.0} px/s\n", .{ t.pos.x, t.pos.y, t.pos.dist(game.target_pos), @tagName(a.state), a.desired_velocity.length(), s.rt.out.length() });
            }
        }
    }
    const state = hash.final();
    const clear = min_clearance >= game.radius - 0.1;
    log.result(clear, "  closest path to a wall seen by the agent at ({d:.1}, {d:.1}), tick {d}, clearance {d:.2} (needs {d:.2})\n", .{ min_at.x, min_at.y, min_tick, min_clearance, game.radius - 0.1 });
    if (expect_state) |want_state| if (want_state != state) log.err("nav2d: FAIL the state is 0x{x:0>16}, the run expects 0x{x:0>16}\n", .{ state, want_state });
    const ok = arrived == total and clear and (expect_state == null or expect_state.? == state);
    log.result(ok, "nav2d: door={s} ticks={d} arrived={d}/{d} path_clearance={d:.2} (radius {d:.0}) rebakes={d} state=0x{x:0>16} {s}\n", .{ @tagName(game.door_mode), game.ticks, arrived, total, min_clearance, game.radius, nav2d.rebakeCount(world), state, if (ok) "ok" else "FAILED" });
    e.app.requestQuit(if (ok) 0 else 1);
}
