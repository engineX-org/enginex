const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");
const world_mod = @import("world.zig");

const ecs = e.ecs;
const tr = e.transform;
const render3d = e.render3d;
const lodm = render3d.anim_lod;
const attach = render3d.attach;
const Vec3 = e.math3d.Vec3;
const Quat = e.math3d.Quat;
const Sim = world_mod.Sim;

const dt: f32 = 1.0 / 60.0;
const joint_name = "ArmRLo";

const Failure = struct {
    ok: bool = true,

    fn expect(f: *Failure, cond: bool, comptime fmt: []const u8, args: anytype) void {
        if (cond) return;
        log.err("checks3d: attach check FAIL: " ++ fmt ++ "\n", args);
        f.ok = false;
    }
};

const Actor = struct {
    body: ecs.Entity,
    prop: ecs.Entity,
    child: ecs.Entity,
};

fn spawnActor(o: struct { sim: *Sim, pos: Vec3, pin: bool }) Actor {
    const body = o.sim.world.spawn(.{
        tr.Transform3D{ .pos = o.pos },
        tr.PrevTransform3D{},
        render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false },
        render3d.Animator3D{ .clip = "Run-loop", .lod_pin = o.pin },
        Walker{},
    });
    const prop = o.sim.world.spawn(.{
        tr.Transform3D{},
        tr.PrevTransform3D{},
        render3d.JointAttachment{ .target = body, .joint = joint_name },
    });
    const child = o.sim.world.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 0.4, 0) },
        tr.ChildOf{ .parent = prop },
        tr.PrevTransform3D{},
    });
    return .{ .body = body, .prop = prop, .child = child };
}

fn frame(sim: *Sim, alpha: f32) void {
    render3d.render.beginFrame(sim.world, e.camera3d.current(sim.world), alpha);
}

fn skinPoint(sim: *Sim, a: Actor, alpha: f32) Vec3 {
    const w = sim.world;
    const md = &e.Assets.of(w).?.models.get(w.get(render3d.Mesh3D, a.body).?.rt.asset).model;
    const sk = &md.skeleton.?;
    const j = attach.jointIndex(md, joint_name).?;
    var arena: render3d.anim.skeleton_pose.PoseArena = undefined;
    arena.reset();
    const rest = sk.jointWorld(arena.pose(sk), j);
    const rp = Vec3.v(rest[3], rest[7], rest[11]);
    const an = w.get(render3d.Animator3D, a.body).?;
    const m = if (render3d.anim.palettes.current(an)) |rows| rows[j] else render3d.anim.identity_rows;
    const skinned = Vec3.v(
        m[0] * rp.x + m[1] * rp.y + m[2] * rp.z + m[3],
        m[4] * rp.x + m[5] * rp.y + m[6] * rp.z + m[7],
        m[8] * rp.x + m[9] * rp.y + m[10] * rp.z + m[11],
    );
    const t = tr.GlobalTransform3D.interpolate(w.get(tr.PrevTransform3D, a.body).?.*, w.get(tr.GlobalTransform3D, a.body).?.*, alpha);
    return t.pos.add(t.rot.rotate(skinned.mul(t.scale)));
}

fn propPos(sim: *Sim, a: Actor) Vec3 {
    return sim.world.get(tr.GlobalTransform3D, a.prop).?.pos;
}

const Run = struct {
    worst_full: f32 = 0,
    worst_lod: f32 = 0,
    worst_hidden_drift: f32 = 0,
    worst_snap: f32 = 0,
    worst_child: f32 = 0,
    rates: [4]u32 = .{ 0, 0, 0, 0 },
    held: u32 = 0,
    stale_frames: u32 = 0,
    hash: u64 = 0,
};

fn rateIndex(r: u8) usize {
    return @min(3, std.math.log2_int(u8, r));
}

const Walker = struct { n: u32 = 0 };

fn walkFn(t: *tr.Transform3D, w: *Walker) void {
    w.n += 1;
    const k: f32 = @floatFromInt(w.n);
    t.pos = t.pos.add(Vec3.v(0.04 * @cos(k * 0.05), 0, 0.05 * @sin(k * 0.05)));
}

fn walkSystem(w: *ecs.World) void {
    w.query(.{ *tr.Transform3D, *Walker }).each(walkFn);
}

fn runScenario(o: struct { gpa: std.mem.Allocator, workers: ?u32, lod: lodm.Settings, dist: f32, pin: bool, f: *Failure, label: []const u8 }) !Run {
    lodm.defaults = o.lod;
    defer lodm.defaults = lodm.off;
    lodm.deinit();
    const sim = try Sim.create(o.gpa, .{ .workers = o.workers });
    defer sim.destroy(o.gpa);
    defer lodm.deinit();
    sim.world.addSystem(.update, walkSystem);
    sim.tick(dt);
    sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    var pos = view.pos.add(fwd.scale(o.dist));
    pos.y = 0;
    const a = spawnActor(.{ .sim = sim, .pos = pos, .pin = o.pin });
    var res: Run = .{};
    var h = std.hash.Wyhash.init(0);
    const n: usize = 300;
    for (0..n) |i| {
        sim.tick(dt);
        const alpha: f32 = if (i % 2 == 0) 1.0 else 0.5;
        frame(sim, alpha);
        if (i < 4) continue;
        const an = sim.world.get(render3d.Animator3D, a.body).?;
        if (an.lod.stale) {
            res.stale_frames += 1;
            continue;
        }
        const err = propPos(sim, a).sub(skinPoint(sim, a, alpha)).length();
        if (o.lod.rate_lod or o.lod.budget > 0 or o.lod.share_poses or o.lod.skip_hidden) {
            res.worst_lod = @max(res.worst_lod, err);
        } else res.worst_full = @max(res.worst_full, err);
        res.rates[rateIndex(an.lod.rate)] += 1;
        const pg = sim.world.get(tr.GlobalTransform3D, a.prop).?.*;
        const cg = sim.world.get(tr.GlobalTransform3D, a.child).?.*;
        const want = (tr.Transform3D{ .pos = Vec3.v(0, 0.4, 0) }).under(pg);
        res.worst_child = @max(res.worst_child, want.pos.sub(cg.pos).length());
        h.update(std.mem.asBytes(&pg));
        if (alpha == 1.0 and !o.lod.rate_lod and !o.lod.share_poses and !o.lod.skip_hidden) {
            const logic = attach.jointWorldLogic(sim.world, a.body, joint_name).?;
            res.worst_full = @max(res.worst_full, logic.pos.sub(pg.pos).length());
        }
    }
    res.hash = h.final();
    o.f.expect(res.stale_frames < 10, "{s}: the actor was skipped as hidden in {d} frames", .{ o.label, res.stale_frames });
    o.f.expect(res.worst_child < 1e-4, "{s}: a child of the attached entity is {d:.6} m off its place in the hierarchy", .{ o.label, res.worst_child });
    return res;
}

fn hiddenScenario(gpa: std.mem.Allocator, f: *Failure) !Run {
    lodm.defaults = .{};
    defer lodm.defaults = lodm.off;
    lodm.deinit();
    const sim = try Sim.create(gpa, .{ .workers = 0 });
    defer sim.destroy(gpa);
    defer lodm.deinit();
    sim.tick(dt);
    sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    var front = view.pos.add(fwd.scale(5));
    front.y = 0;
    var behind = view.pos.sub(fwd.scale(8));
    behind.y = 0;
    const a = spawnActor(.{ .sim = sim, .pos = front, .pin = false });
    var res: Run = .{};
    for (0..40) |_| {
        sim.tick(dt);
        frame(sim, 1);
    }
    f.expect(!sim.world.get(render3d.Animator3D, a.body).?.lod.stale, "the actor in view is skipped as hidden", .{});
    sim.world.get(tr.Transform3D, a.body).?.pos = behind;
    var kept: ?Vec3 = null;
    for (0..60) |_| {
        sim.tick(dt);
        frame(sim, 1);
    }
    const an = sim.world.get(render3d.Animator3D, a.body).?;
    f.expect(an.lod.stale and render3d.anim.palettes.current(an) == null, "the actor behind the camera is not skipped as hidden", .{});
    const body_pos = sim.world.get(tr.GlobalTransform3D, a.body).?.pos;
    kept = propPos(sim, a).sub(body_pos);
    for (0..30) |_| {
        sim.world.get(tr.Transform3D, a.body).?.pos.x += 0.1;
        sim.tick(dt);
        frame(sim, 1);
        res.stale_frames += 1;
        const d = propPos(sim, a).sub(sim.world.get(tr.GlobalTransform3D, a.body).?.pos);
        res.worst_hidden_drift = @max(res.worst_hidden_drift, d.sub(kept.?).length());
    }
    f.expect(res.worst_hidden_drift < 1e-4, "a hidden target's attachment drifted {d:.6} m from its entity", .{res.worst_hidden_drift});
    var back = front;
    back.x += 1;
    sim.world.get(tr.Transform3D, a.body).?.pos = back;
    sim.tick(dt);
    frame(sim, 1);
    f.expect(!sim.world.get(render3d.Animator3D, a.body).?.lod.stale, "the actor back in view still has no pose", .{});
    res.worst_snap = propPos(sim, a).sub(skinPoint(sim, a, 1)).length();
    f.expect(res.worst_snap < 1e-3, "the frame that shows the target again has the attachment {d:.6} m from the skin", .{res.worst_snap});
    for (0..20) |_| {
        sim.tick(dt);
        frame(sim, 1);
        res.worst_snap = @max(res.worst_snap, propPos(sim, a).sub(skinPoint(sim, a, 1)).length());
    }
    f.expect(res.worst_snap < 1e-3, "after a hidden period the attachment is {d:.6} m from the skin", .{res.worst_snap});
    return res;
}

fn unknownJoint(gpa: std.mem.Allocator, f: *Failure) !void {
    lodm.defaults = lodm.off;
    const sim = try Sim.create(gpa, .{ .workers = 0 });
    defer sim.destroy(gpa);
    sim.tick(dt);
    const pos = Vec3.v(3, 0, 3);
    const a = spawnActor(.{ .sim = sim, .pos = pos, .pin = false });
    sim.world.get(render3d.JointAttachment, a.prop).?.joint = "Elbow";
    for (0..5) |_| {
        sim.tick(dt);
        frame(sim, 1);
    }
    const att = sim.world.get(render3d.JointAttachment, a.prop).?;
    f.expect(att.rt.state == .unknown_joint, "an unknown joint gave state {s}", .{@tagName(att.rt.state)});
    const said = e.report.last(sim.world) orelse "";
    f.expect(std.mem.find(u8, said, "'Elbow'") != null, "an unknown joint was not reported: {s}", .{said});
    f.expect(propPos(sim, a).sub(sim.world.get(tr.GlobalTransform3D, a.body).?.pos).length() < 1e-5, "an unknown joint left the entity away from the target's origin", .{});
}

pub fn run(gpa: std.mem.Allocator) u8 {
    var f: Failure = .{};
    const result = runAll(gpa, &f) catch |err| {
        log.err("checks3d: attach check FAIL: {s}\n", .{@errorName(err)});
        return 1;
    };
    _ = result;
    return if (f.ok) 0 else 1;
}

fn runAll(gpa: std.mem.Allocator, f: *Failure) !void {
    const tol_full: f32 = 1e-4;
    const tol_lod: f32 = 1e-3;
    var hashes: [3]u64 = undefined;
    const workers = [3]?u32{ 0, 2, null };
    for (workers, 0..) |wk, k| {
        const full = try runScenario(.{ .gpa = gpa, .workers = wk, .lod = lodm.off, .dist = 4, .pin = false, .f = f, .label = "lod off" });
        f.expect(full.worst_full < tol_full, "lod off: the attachment is {d:.6} m from the CPU joint", .{full.worst_full});
        const near = try runScenario(.{ .gpa = gpa, .workers = wk, .lod = .{}, .dist = 4, .pin = false, .f = f, .label = "lod defaults near" });
        f.expect(near.worst_lod < tol_lod, "lod defaults, near: {d:.6} m from the skin", .{near.worst_lod});
        var far: Run = undefined;
        var rate_sum: [4]u32 = @splat(0);
        for ([_]f32{ 7, 9, 12, 16, 34 }) |d| {
            far = try runScenario(.{ .gpa = gpa, .workers = wk, .lod = .{}, .dist = d, .pin = false, .f = f, .label = "lod defaults far" });
            f.expect(far.worst_lod < tol_lod, "lod defaults at {d} m: {d:.6} m from the skin", .{ d, far.worst_lod });
            for (&rate_sum, far.rates) |*x, r| x.* += r;
            if (k == 0) log.debug("checks3d: attach: at {d} m rates 1/2/4/8: {d}/{d}/{d}/{d}, {e:.2} m from the skin\n", .{ d, far.rates[0], far.rates[1], far.rates[2], far.rates[3], far.worst_lod });
        }
        f.expect(rate_sum[1] > 20 and rate_sum[2] > 20 and rate_sum[3] > 20, "the actor was not evaluated at rates 2, 4 and 8 (frames at each: {any})", .{rate_sum});
        const budget = try runScenario(.{ .gpa = gpa, .workers = wk, .lod = .{ .budget = 1 }, .dist = 70, .pin = false, .f = f, .label = "budget" });
        f.expect(budget.worst_lod < tol_lod, "budget: {d:.6} m from the skin", .{budget.worst_lod});
        const pinned = try runScenario(.{ .gpa = gpa, .workers = wk, .lod = .{}, .dist = 70, .pin = true, .f = f, .label = "pinned" });
        f.expect(pinned.worst_lod < tol_full and pinned.rates[0] > 250, "pinned far actor: {d:.6} m from the skin, rates {any}", .{ pinned.worst_lod, pinned.rates });
        hashes[k] = far.hash ^ near.hash ^ full.hash;
        if (k == 0) {
            log.debug("checks3d: attach: lod off {e:.2} m from the CPU joint; defaults near {e:.2} m, far {e:.2} m from the skin (rates 1/2/4/8: {d}/{d}/{d}/{d}); budget {e:.2} m; pinned {e:.2} m\n", .{ full.worst_full, near.worst_lod, far.worst_lod, far.rates[0], far.rates[1], far.rates[2], far.rates[3], budget.worst_lod, pinned.worst_lod });
        }
    }
    f.expect(hashes[0] == hashes[1] and hashes[1] == hashes[2], "the attachment's transforms differ between 0, 2 and all workers", .{});
    const hid = try hiddenScenario(gpa, f);
    try unknownJoint(gpa, f);
    if (f.ok) log.debug("checks3d: attach check passed: the prop follows the joint within {e:.0} m (lod off) and {e:.0} m (rate LOD, budget, pin, hidden and back; snap {e:.2} m, drift while hidden {e:.2} m), equal for 0, 2 and all workers, children follow, an unknown joint stays at the origin\n", .{ tol_full, tol_lod, hid.worst_snap, hid.worst_hidden_drift });
}
