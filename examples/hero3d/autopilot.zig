//! A scripted player: walks to the nearest crystals, jumps for the high ones, dashes, swings at the wolf
//! when it comes close, and prints a trace. With a seed it is fully deterministic (the seed picks which of
//! the nearest crystals comes next and when the spare jumps happen), so two runs, and runs with any
//! number of workers, must print the same trace. It drives the same `Controls` the keyboard does.
const e = @import("enginex");
const game = @import("game.zig");
const std = @import("std");

const ecs = e.ecs;
const m = e.math;
const tr = e.transform;
const Vec3 = e.math3d.Vec3;
const StateHash = m.det.StateHash;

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
    /// One line per tick with a hash per subsystem (`--tick-hash=<file>`), to find the first tick and
    /// subsystem at which two machines differ: `tick ctl hero wolf cam anim crystals`.
    tick_log: ?*std.Io.Writer = null,
    full_state: bool = false,
    state_hash: StateHash = .{},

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
        const hv = [_]u32{ @bitCast(p.x), @bitCast(p.y), @bitCast(p.z), @backingInt(h.state), h.crystals, h.hp };
        ap.hash.update(std.mem.sliceAsBytes(&hv));
        var wolf_state: []const u8 = "-";
        var wolf_dist: f32 = 0;
        var wit = sim.world.query(.{ game.Wolf, tr.Transform3D }).chunks();
        while (wit.next()) |ch| {
            for (ch.slice(game.Wolf), ch.slice(tr.Transform3D)) |wf, wt| {
                wolf_state = @tagName(wf.state);
                wolf_dist = Vec3.v(wt.pos.x - p.x, 0, wt.pos.z - p.z).length();
                const wv = [_]u32{ @bitCast(wt.pos.x), @bitCast(wt.pos.z), @backingInt(wf.state) };
                ap.hash.update(std.mem.sliceAsBytes(&wv));
            }
        }
        if (ap.tick_log != null or ap.full_state) ap.logTick(ap.tick_log, sim);
        if (ap.trace) |w| {
            if (ap.ticks % 60 == 0) {
                w.print("t={d:0>5} pos=({d:.2}, {d:.2}, {d:.2}) hero={s} hp={d} crystals={d}/{d} wolf={s}@{d:.1}\n", .{
                    ap.ticks, p.x, p.y, p.z, @tagName(h.state), h.hp, h.crystals, sim.stats().crystals_total, wolf_state, wolf_dist,
                }) catch |err| @panic(@errorName(err));
            }
        }
    }

    fn logTick(ap: *Autopilot, w_opt: ?*std.Io.Writer, sim: *game.Sim) void {
        const wd = &sim.world;
        var hc: StateHash = .{};
        hc.update(sim.controls().*);
        var hh: StateHash = .{};
        hh.update(sim.heroState().*);
        hh.update(wd.get(tr.Transform3D, sim.hero).?.*);
        hh.update(wd.get(e.physics3d.Body3D, sim.hero).?.velocity);
        hh.update(wd.get(e.physics3d.CharacterState3D, sim.hero).?.*);
        var hw: StateHash = .{};
        var ha: StateHash = .{};
        var wit = wd.query(.{ game.Wolf, tr.Transform3D, e.physics3d.Body3D, e.physics3d.CharacterState3D, e.render3d.Animator3D }).chunks();
        while (wit.next()) |ch| {
            for (ch.slice(game.Wolf), ch.slice(tr.Transform3D), ch.slice(e.physics3d.Body3D), ch.slice(e.physics3d.CharacterState3D), ch.slice(e.render3d.Animator3D)) |wf, wt, wb, wcs, wan| {
                hw.update(wf);
                hw.update(wt);
                hw.update(wb.velocity);
                hw.update(wcs);
                hashAnimator(&ha, wan);
            }
        }
        hashAnimator(&ha, wd.get(e.render3d.Animator3D, sim.hero).?.*);
        var hcam: StateHash = .{};
        hcam.update(wd.get(tr.Transform3D, sim.orbit_cam).?.*);
        hcam.update(wd.get(e.camera3d.CameraSwingArm3D, sim.orbit_cam).?.*);
        var hcr: StateHash = .{};
        var cit = wd.query(.{ game.Crystal, tr.Transform3D }).chunks();
        while (cit.next()) |ch| {
            for (ch.entities(), ch.slice(tr.Transform3D)) |ent, t| {
                hcr.update(ent.toBits());
                hcr.update(t);
            }
        }
        const parts = [_]u64{ hc.final(), hh.final(), hw.final(), hcam.final(), ha.final(), hcr.final() };
        ap.state_hash.update(parts);
        if (w_opt) |w| w.print("{d} {x:0>16} {x:0>16} {x:0>16} {x:0>16} {x:0>16} {x:0>16}\n", .{ ap.ticks, parts[0], parts[1], parts[2], parts[3], parts[4], parts[5] }) catch |err| @panic(@errorName(err));
    }

    fn hashAnimator(h: *StateHash, an: e.render3d.Animator3D) void {
        h.update(an.speed);
        h.update(an.paused);
        h.update(an.root_motion);
        h.update(an.cur);
        h.update(an.prev);
        h.update(an.fade_t);
        h.update(an.fade_dur);
        h.update(an.request);
        h.update(an.request_len);
        h.update(an.request_fade);
        h.update(an.request_loop);
        h.update(an.started);
    }

    pub fn digest(ap: *Autopilot) u64 {
        return ap.hash.final();
    }
};

pub const Result = struct {
    hash: u64,
    /// Over every subsystem of every tick (controls, hero, wolf, camera, animation, crystals).
    state: u64,
    crystals: u32,
    deaths: u32,
    trace: []u8,
};

pub fn run(o: struct { gpa: std.mem.Allocator, assets: *e.Assets, seed: u64, ticks: u32, workers: ?u32, scene_text: ?[:0]const u8, tick_log: ?*std.Io.Writer, lod: e.render3d.anim_lod.Settings = .{} }) !Result {
    var registry = game.initRegistry();
    var link: e.ecs.RunLink = .{ .gpa = o.gpa, .assets = o.assets };
    defer link.deinit();
    const sim = try game.Sim.create(o.gpa, .{ .registry = &registry, .workers = o.workers, .link = &link, .scene_text = o.scene_text });
    defer sim.destroy(o.gpa);
    e.render3d.anim_lod.Settings.of(&sim.world).* = o.lod;
    var out: std.Io.Writer.Allocating = .init(o.gpa);
    errdefer out.deinit();
    var ap = Autopilot.init(o.seed);
    ap.trace = &out.writer;
    ap.tick_log = o.tick_log;
    ap.full_state = true;
    sim.world.update(0);
    e.camera3d.snap(&sim.world);
    for (0..o.ticks) |_| {
        ap.step(sim);
        sim.tick(1.0 / 60.0);
        ap.after(sim);
    }
    const h = sim.heroState();
    return .{ .hash = ap.digest(), .state = ap.state_hash.final(), .crystals = h.crystals, .deaths = h.deaths, .trace = try out.toOwnedSlice() };
}
