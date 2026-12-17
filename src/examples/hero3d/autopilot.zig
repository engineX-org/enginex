//! A scripted player: walks to the nearest crystals, jumps for the high ones, dashes, swings at the wolf
//! when it comes close, and prints a trace. With a seed it is fully deterministic (the seed picks which of
//! the nearest crystals comes next and when the spare jumps happen), so two runs, and runs with any
//! number of workers, must print the same trace. It drives the same `Controls` the keyboard does.
const std = @import("std");
const e = @import("engine");
const game = @import("game.zig");

const ecs = e.ecs;
const m = e.math;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;

pub const Autopilot = struct {
    rng: m.Rng,
    target: ecs.Entity = ecs.Entity.null_entity,
    retarget_in: u32 = 0,
    jump_hold: u32 = 0,
    stuck_ref: Vec3 = .{},
    stuck_t: u32 = 0,
    side: f32 = 1,
    hash: std.hash.Wyhash = std.hash.Wyhash.init(0),
    ticks: u32 = 0,
    trace: ?*std.Io.Writer = null,

    pub fn init(seed: u64) Autopilot {
        return .{ .rng = m.Rng.init(seed *% 0x9E3779B97F4A7C15 +% 17) };
    }

    fn pickTarget(ap: *Autopilot, sim: *game.Sim) void {
        const p = sim.heroPos();
        const Cand = struct { e: ecs.Entity, d: f32 };
        var best: [3]Cand = @splat(.{ .e = ecs.Entity.null_entity, .d = std.math.floatMax(f32) });
        var it = sim.world.query(.{ game.Crystal, tr.Transform3D }).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(tr.Transform3D)) |ent, t| {
                const dx = t.pos.x - p.x;
                const dz = t.pos.z - p.z;
                const d = dx * dx + dz * dz;
                var i: usize = 0;
                while (i < best.len) : (i += 1) {
                    if (d < best[i].d or (d == best[i].d and ent.toBits() < best[i].e.toBits())) {
                        var j: usize = best.len - 1;
                        while (j > i) : (j -= 1) best[j] = best[j - 1];
                        best[i] = .{ .e = ent, .d = d };
                        break;
                    }
                }
            }
        }
        // Mostly the nearest; the seed sometimes takes the second or third.
        const roll = ap.rng.below(8);
        const k: usize = if (roll < 5) 0 else if (roll < 7) 1 else 2;
        ap.target = if (!best[k].e.isNull()) best[k].e else best[0].e;
        ap.retarget_in = 90;
        ap.side = if (ap.rng.below(2) == 0) 1 else -1;
    }

    /// Fills the controls of this tick.
    pub fn step(ap: *Autopilot, sim: *game.Sim) void {
        const ctl = sim.controls();
        ctl.* = .{};
        ap.ticks += 1;
        const h = sim.heroState();
        const p = sim.heroPos();
        if (ap.retarget_in > 0) ap.retarget_in -= 1;
        if (ap.target.isNull() or !sim.world.isAlive(ap.target) or ap.retarget_in == 0) ap.pickTarget(sim);

        var dir = Vec3.zero;
        var tgt_y: f32 = 0;
        if (!ap.target.isNull() and sim.world.isAlive(ap.target)) {
            if (sim.world.get(tr.Transform3D, ap.target)) |t| {
                dir = Vec3.v(t.pos.x - p.x, 0, t.pos.z - p.z);
                tgt_y = t.pos.y;
            }
        }
        const dist = dir.length();
        dir = dir.normalized();

        // The wolf: face it and swing when it is close.
        var wolf_near = false;
        var wit = sim.world.query(.{ game.Wolf, tr.Transform3D }).chunks();
        while (wit.next()) |ch| {
            for (ch.slice(game.Wolf), ch.slice(tr.Transform3D)) |wf, wt| {
                if (wf.state == .down or wf.state == .emerge) continue;
                const d = Vec3.v(wt.pos.x - p.x, 0, wt.pos.z - p.z);
                if (d.length() < 2.0) {
                    wolf_near = true;
                    dir = d.normalized();
                    ctl.attack_pressed = ap.ticks % 20 == 0;
                }
            }
        }

        // Walk around an obstacle that holds us: a sidestep with a hop.
        if (ap.ticks % 40 == 0) {
            const moved = Vec3.v(p.x - ap.stuck_ref.x, 0, p.z - ap.stuck_ref.z).length();
            ap.stuck_t = if (moved < 0.15 and dist > 0.5 and !wolf_near) ap.stuck_t + 1 else 0;
            ap.stuck_ref = p;
        }
        if (ap.stuck_t > 0) {
            dir = dir.add(Vec3.v(-dir.z * ap.side, 0, dir.x * ap.side).scale(1.4)).normalized();
            if (ap.ticks % 40 == 1) ctl.jump_pressed = true;
            if (ap.stuck_t > 4) ap.retarget_in = 1;
        }
        ctl.move = if (dist > 0.15 or wolf_near) dir else Vec3.zero;

        // Jumps: for a crystal above the head, and a spare one now and then.
        const high = tgt_y > p.y + 0.55 and dist < 1.6;
        if ((high or ap.ticks % 170 == 100) and ap.jump_hold == 0 and h.state != .jump and h.state != .fall) {
            ctl.jump_pressed = true;
            ap.jump_hold = if (high) 22 else 12;
        }
        if (ap.jump_hold > 0) {
            ctl.jump_held = true;
            ap.jump_hold -= 1;
        }
        if (ap.ticks % 260 == 200 and ctl.move.lengthSq() > 0.5) ctl.dash_pressed = true;

        // The trace sees the state after this tick's controls are applied, so it is hashed in `after`.
    }

    /// Call after the tick: hashes the state and prints a line every second.
    pub fn after(ap: *Autopilot, sim: *game.Sim) void {
        const p = sim.heroPos();
        const h = sim.heroState();
        const hv = [_]u32{ @bitCast(p.x), @bitCast(p.y), @bitCast(p.z), @intFromEnum(h.state), h.crystals, h.hp };
        ap.hash.update(std.mem.sliceAsBytes(&hv));
        var wolf_state: []const u8 = "-";
        var wolf_dist: f32 = 0;
        var wit = sim.world.query(.{ game.Wolf, tr.Transform3D }).chunks();
        while (wit.next()) |ch| {
            for (ch.slice(game.Wolf), ch.slice(tr.Transform3D)) |wf, wt| {
                wolf_state = @tagName(wf.state);
                wolf_dist = Vec3.v(wt.pos.x - p.x, 0, wt.pos.z - p.z).length();
                const wv = [_]u32{ @bitCast(wt.pos.x), @bitCast(wt.pos.z), @intFromEnum(wf.state) };
                ap.hash.update(std.mem.sliceAsBytes(&wv));
            }
        }
        if (ap.trace) |w| {
            if (ap.ticks % 60 == 0) {
                w.print("t={d:0>5} pos=({d:.2}, {d:.2}, {d:.2}) hero={s} hp={d} crystals={d}/{d} wolf={s}@{d:.1}\n", .{
                    ap.ticks, p.x, p.y, p.z, @tagName(h.state), h.hp, h.crystals, sim.stats().crystals_total, wolf_state, wolf_dist,
                }) catch {};
            }
        }
    }

    pub fn digest(ap: *Autopilot) u64 {
        return ap.hash.final();
    }
};

pub const Result = struct {
    hash: u64,
    crystals: u32,
    deaths: u32,
    trace: []u8,
};

/// Runs `ticks` ticks of the autopilot in a fresh headless world and returns the trace and its hash.
pub fn run(gpa: std.mem.Allocator, seed: u64, ticks: u32, workers: ?u32, scene_text: ?[:0]const u8) !Result {
    const sim = try game.Sim.create(gpa, .{ .workers = workers, .scene_text = scene_text });
    defer sim.destroy(gpa);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var ap = Autopilot.init(seed);
    ap.trace = &out.writer;
    sim.world.update(0);
    e.r3d.camera3d.snap(&sim.world);
    for (0..ticks) |_| {
        ap.step(sim);
        sim.tick(1.0 / 60.0);
        ap.after(sim);
    }
    const h = sim.heroState();
    return .{ .hash = ap.digest(), .crystals = h.crystals, .deaths = h.deaths, .trace = try out.toOwnedSlice() };
}
