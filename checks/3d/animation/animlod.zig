const e = @import("enginex");
const std = @import("std");
const log = e.log;
const common = @import("../common.zig");
const world_mod = @import("world.zig");

const ecs = e.ecs;
const anim = e.anim;
const graph = anim.graph;
const tr = e.transform;
const render3d = e.render3d;
const lodm = render3d.anim_lod;
const Vec3 = e.math3d.Vec3;
const Aabb = e.math3d.Aabb;
const Quat = e.math3d.Quat;
const StateHash = e.math.det.StateHash;
const Rows = render3d.anim.Rows;

const dt: f32 = 1.0 / 60.0;
const asset = "anim/hero.animgraph";

const Crowd = struct { idx: u32 = 0 };

const Layout = struct {
    n: u32,
    near: f32 = 2.5,
    far: f32 = 60,
    speeds: []const f32 = &.{ 0, 1.6, 3.2 },
    shadows: bool = false,
    upper: bool = false,
};

const Sim = world_mod.Sim;

fn only(over: anytype) lodm.Settings {
    var st = lodm.off;
    inline for (@typeInfo(@TypeOf(over)).@"struct".field_names) |name| @field(st, name) = @field(over, name);
    return st;
}

fn failf(f: *Failure, cond: bool, comptime fmt: []const u8, args: anytype) void {
    if (cond) return;
    log.err("checks3d: animlod check FAIL: " ++ fmt ++ "\n", args);
    f.ok = false;
}

const Failure = struct { ok: bool = true };

fn newSim(o: struct { gpa: std.mem.Allocator, workers: ?u32, mesh_lod: bool, lod: lodm.Settings }) !*Sim {
    const sim = try Sim.create(o.gpa, .{ .workers = o.workers });
    sim.h.ctx.assets.models.lod.enabled = o.mesh_lod;
    lodm.Settings.of(sim.world).* = o.lod;
    return sim;
}

fn spawnCrowd(sim: *Sim, l: Layout) !void {
    const c = try sim.world.resource(anim.Anim).?.loadGraph(asset);
    const speed = c.param("speed").?;
    const upper = c.param("upper").?;
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    const right = view.rot.rotate(Vec3.right);
    for (0..l.n) |i| {
        const k: f32 = @floatFromInt(i);
        const t = if (l.n > 1) k / @as(f32, @floatFromInt(l.n - 1)) else 0;
        const d = l.near + (l.far - l.near) * t;
        const side = (@as(f32, @floatFromInt(i % 7)) - 3) * d * 0.12;
        var p = view.pos.add(fwd.scale(d)).add(right.scale(side));
        p.y = 0;
        const ent = sim.world.spawn(.{
            Crowd{ .idx = @intCast(i) },
            tr.Transform3D{ .pos = p },
            render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = l.shadows },
            render3d.Animator3D{},
            graph.AnimGraph{ .asset = asset },
        });
        sim.world.get(graph.AnimGraph, ent).?.setFloat(speed, l.speeds[i % l.speeds.len]);
        if (l.upper and i % 2 == 1) sim.world.get(graph.AnimGraph, ent).?.setFloat(upper, 1);
    }
}

const Trace = struct {
    palette: std.ArrayList(u64) = .empty,
    logic: std.ArrayList(u64) = .empty,
    evaluated: std.ArrayList(u32) = .empty,
    shared: std.ArrayList(u32) = .empty,
    deferred: std.ArrayList(u32) = .empty,
    forced: std.ArrayList(u32) = .empty,
    base_only: std.ArrayList(u32) = .empty,
    hidden: std.ArrayList(u32) = .empty,
    max_wait: u32 = 0,
    min_palettes: u32 = 1 << 30,
    rates: [4]u32 = .{ 0, 0, 0, 0 },

    fn deinit(t: *Trace, gpa: std.mem.Allocator) void {
        inline for (.{ "palette", "logic", "evaluated", "shared", "deferred", "forced", "base_only", "hidden" }) |f| @field(t, f).deinit(gpa);
    }
};

fn snapshot(gpa: std.mem.Allocator, sim: *Sim, t: *Trace) !void {
    var ph = std.hash.Wyhash.init(0);
    var lh: StateHash = .{};
    var q = sim.world.query(.{ Crowd, render3d.Animator3D, graph.AnimGraph }).chunks();
    var rates: [4]u32 = .{ 0, 0, 0, 0 };
    var with_palette: u32 = 0;
    while (q.next()) |ch| {
        for (ch.slice(render3d.Animator3D), ch.slice(graph.AnimGraph)) |*a, *g| {
            if (render3d.anim.FramePalettes.of(sim.world).current(a)) |rows| {
                ph.update(std.mem.sliceAsBytes(rows));
                with_palette += 1;
            }
            g.hashInto(&lh);
            if (a.lod.has) t.max_wait = @max(t.max_wait, a.lod.age);
            rates[@min(3, std.math.log2_int(u8, a.lod.rate))] += 1;
        }
    }
    t.rates = rates;
    t.min_palettes = @min(t.min_palettes, with_palette);
    try t.palette.append(gpa, ph.final());
    try t.logic.append(gpa, lh.final());
    const s = lodm.State.of(sim.world).stats;
    try t.evaluated.append(gpa, s.evaluated);
    try t.shared.append(gpa, s.shared);
    try t.deferred.append(gpa, s.deferred);
    try t.forced.append(gpa, s.forced);
    try t.base_only.append(gpa, s.base_only);
    try t.hidden.append(gpa, s.hidden);
}

fn runCrowd(gpa: std.mem.Allocator, workers: ?u32, l: Layout, st: lodm.Settings, ticks: u32) !Trace {
    const sim = try newSim(.{ .gpa = gpa, .workers = workers, .mesh_lod = true, .lod = st });
    defer sim.destroy(gpa);
    sim.tick(dt);
    sim.tick(dt);
    try spawnCrowd(sim, l);
    var t: Trace = .{};
    errdefer t.deinit(gpa);
    for (0..ticks) |_| {
        sim.tick(dt);
        try snapshot(gpa, sim, &t);
    }
    return t;
}

fn sum(xs: []const u32) u64 {
    var s: u64 = 0;
    for (xs) |x| s += x;
    return s;
}

fn same(a: []const u64, b: []const u64) bool {
    return std.mem.eql(u64, a, b);
}

const Pop = struct {
    last: [render3d.anim.max_joints][3]f32 = undefined,
    have: bool = false,
    worst: f32 = 0,
    steps: [pop_ticks + 2]f32 = @splat(0),
    n: usize = 0,
    rest: [render3d.anim.max_joints][3]f32 = undefined,
    nj: usize = 0,

    fn init(sim: *Sim, ent: ecs.Entity) Pop {
        var p: Pop = .{};
        const mr = sim.world.get(render3d.Mesh3D, ent).?;
        const md = &e.Assets.of(sim.world).?.models.get(mr.rt.asset).model;
        const sk = &md.skeleton.?;
        var arena: render3d.anim.skeleton_pose.PoseArena = undefined;
        arena.reset();
        const rest = arena.pose(sk);
        p.nj = sk.joints;
        for (0..p.nj) |j| {
            const w = sk.jointWorld(rest, j);
            p.rest[j] = .{ w[3], w[7], w[11] };
        }
        return p;
    }

    fn push(p: *Pop, sim: *Sim, ent: ecs.Entity) void {
        const a = sim.world.get(render3d.Animator3D, ent).?;
        const rows = render3d.anim.FramePalettes.of(sim.world).current(a) orelse return;
        var now: [render3d.anim.max_joints][3]f32 = undefined;
        for (0..p.nj) |j| {
            const m = rows[j];
            const r = p.rest[j];
            now[j] = .{
                m[0] * r[0] + m[1] * r[1] + m[2] * r[2] + m[3],
                m[4] * r[0] + m[5] * r[1] + m[6] * r[2] + m[7],
                m[8] * r[0] + m[9] * r[1] + m[10] * r[2] + m[11],
            };
        }
        var step: f32 = 0;
        if (p.have) for (0..p.nj) |j| {
            const d = [3]f32{ now[j][0] - p.last[j][0], now[j][1] - p.last[j][1], now[j][2] - p.last[j][2] };
            step = @max(step, @sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]));
        };
        p.worst = @max(p.worst, step);
        if (p.n < p.steps.len) p.steps[p.n] = step;
        p.n += 1;
        p.last = now;
        p.have = true;
    }
};

const pop_ticks = 600;

fn windowRatio(a: *const Pop, b: *const Pop) f32 {
    var worst: f32 = 0;
    for (8..pop_ticks) |i| {
        var m: f32 = 0;
        for (i - 8..i + 1) |k| m = @max(m, a.steps[k]);
        if (m > 1e-4) worst = @max(worst, b.steps[i] / m);
    }
    return worst;
}
fn popSeries(gpa: std.mem.Allocator, st: lodm.Settings, budget_crowd: u32) !Pop {
    const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = st });
    defer sim.destroy(gpa);
    sim.tick(dt);
    sim.tick(dt);
    const c = try sim.world.resource(anim.Anim).?.loadGraph(asset);
    const speed = c.param("speed").?;
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    const ent = sim.world.spawn(.{
        Crowd{},
        tr.Transform3D{ .pos = view.pos.add(fwd.scale(4)) },
        render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false },
        render3d.Animator3D{},
        graph.AnimGraph{ .asset = asset },
    });
    if (budget_crowd > 0) try spawnCrowd(sim, .{ .n = budget_crowd, .near = 5, .far = 20 });
    sim.tick(dt);
    var pop = Pop.init(sim, ent);
    for (0..pop_ticks) |i| {
        const k: f32 = @floatFromInt(i);
        const out = if (i < pop_ticks / 2) k / (pop_ticks / 2) else 2 - k / (pop_ticks / 2);
        const dist = 4 + 150 * out;
        sim.world.get(tr.Transform3D, ent).?.pos = view.pos.add(fwd.scale(dist));
        const g = sim.world.get(graph.AnimGraph, ent).?;
        const sp: f32 = if (i % 200 < 100) 3.2 else 1.0;
        g.setFloat(speed, sp);
        sim.tick(dt);
        pop.push(sim, ent);
    }
    return pop;
}

fn frameAndTick(sim: *Sim) void {
    render3d.Render3d.beginFrame(sim.world, e.camera3d.current(sim.world), 1);
    sim.tick(dt);
}

const Hidden = struct { palettes: u32 = 0, evaluated_hidden_run: u32 = 0, hidden: u32 = 0, caught_up: u32 = 0, occlusion_culled: u32 = 0, equal: bool = false, evaluated_visible: u32 = 0 };

fn hiddenRun(o: struct { gpa: std.mem.Allocator, features: bool, wall_at_start: bool }) !struct { h: Hidden, pal: u64 } {
    const sim = try newSim(.{ .gpa = o.gpa, .workers = 0, .mesh_lod = true, .lod = if (o.features) only(.{ .skip_hidden = true }) else lodm.off });
    defer sim.destroy(o.gpa);
    sim.h.ctx.gfx.r3d.settings.occlusion_culling = true;
    sim.tick(dt);
    sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    const wall_pos = view.pos.add(fwd.scale(8));
    const wall = sim.world.spawn(.{
        tr.Transform3D{ .pos = if (o.wall_at_start) Vec3.v(wall_pos.x, 0, wall_pos.z) else Vec3.v(wall_pos.x + 500, 0, wall_pos.z), .scale = Vec3.v(60, 40, 1), .rot = view.rot },
        render3d.Mesh3D{ .mesh = "builtin:cube", .cast_shadows = false },
    });
    try spawnCrowd(sim, .{ .n = 30, .near = 20, .far = 26, .speeds = &.{ 1.6, 3.2 } });
    var out: Hidden = .{};
    for (0..40) |_| frameAndTick(sim);
    out.hidden = lodm.State.of(sim.world).stats.hidden;
    out.evaluated_hidden_run = lodm.State.of(sim.world).stats.evaluated;
    out.occlusion_culled = sim.h.ctx.gfx.r3d.stats.occlusion_culled;
    sim.world.get(tr.Transform3D, wall).?.pos = Vec3.v(wall_pos.x + 500, 0, wall_pos.z);
    sim.world.update(0);
    render3d.Render3d.beginFrame(sim.world, e.camera3d.current(sim.world), 1);
    out.caught_up = lodm.State.of(sim.world).stats.caught_up;
    const ps = palState(sim);
    out.palettes = ps.with_palette;
    return .{ .h = out, .pal = ps.hash };
}

const PalState = struct { hash: u64, with_palette: u32 };

fn palState(sim: *Sim) PalState {
    var ph = std.hash.Wyhash.init(0);
    var n: u32 = 0;
    var q = sim.world.query(.{ Crowd, render3d.Animator3D }).chunks();
    while (q.next()) |ch| for (ch.slice(render3d.Animator3D)) |*a| {
        const rows = render3d.anim.FramePalettes.of(sim.world).current(a) orelse continue;
        ph.update(std.mem.sliceAsBytes(rows));
        n += 1;
    };
    return .{ .hash = ph.final(), .with_palette = n };
}

fn crowdEntities(gpa: std.mem.Allocator, sim: *Sim) !std.ArrayList(ecs.Entity) {
    var out: std.ArrayList(ecs.Entity) = .empty;
    var q = sim.world.query(.{Crowd}).chunks();
    while (q.next()) |ch| for (ch.entities()) |en| try out.append(gpa, en);
    return out;
}

fn toggleOff(gpa: std.mem.Allocator, f: *Failure) !void {
    const names = [_][]const u8{ "rate_lod", "budget", "share_poses", "skip_hidden" };
    const sets = [_]lodm.Settings{ only(.{ .rate_lod = true }), only(.{ .budget = 20 }), only(.{ .share_poses = true }), only(.{ .skip_hidden = true }) };
    var ref: [30]u64 = undefined;
    {
        const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = lodm.off });
        defer sim.destroy(gpa);
        sim.tick(dt);
        sim.tick(dt);
        try spawnCrowd(sim, .{ .n = 60 });
        for (0..40) |_| sim.tick(dt);
        for (&ref) |*r| {
            sim.tick(dt);
            r.* = palState(sim).hash;
        }
    }
    for (sets, names) |st, name| {
        const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = st });
        defer sim.destroy(gpa);
        sim.tick(dt);
        sim.tick(dt);
        try spawnCrowd(sim, .{ .n = 60 });
        for (0..40) |_| sim.tick(dt);
        const rows_on = lodm.State.of(sim.world).cacheRows();
        lodm.Settings.of(sim.world).* = lodm.off;
        var equal: u32 = 0;
        for (ref) |r| {
            sim.tick(dt);
            if (palState(sim).hash == r) equal += 1;
        }
        var left: u32 = 0;
        var q = sim.world.query(.{render3d.Animator3D}).chunks();
        while (q.next()) |ch| for (ch.slice(render3d.Animator3D)) |*a| {
            if (a.lod.slot != render3d.anim.FramePalettes.none or a.lod.has) left += 1;
        };
        failf(f, equal == ref.len, "{s} switched off at run time: {d} of {d} palettes equal the run that never had it", .{ name, equal, ref.len });
        failf(f, lodm.State.of(sim.world).cacheRows() == 0 and left == 0 and !lodm.State.of(sim.world).live(), "{s} switched off: {d} cache rows ({d} before) and {d} animators with state are left", .{ name, lodm.State.of(sim.world).cacheRows(), rows_on, left });
    }
}

fn shipped(gpa: std.mem.Allocator, f: *Failure, lay: Layout, off: *const Trace) !void {
    const d: lodm.Settings = .{};
    failf(f, d.rate_lod and d.share_poses and d.skip_hidden and d.budget == 0 and d.interpolate, "the default settings are not rate LOD, shared poses and skipped hidden entities with no budget", .{});
    var ref = try runCrowd(gpa, 0, lay, d, 120);
    defer ref.deinit(gpa);
    failf(f, same(off.logic.items[0..90], ref.logic.items[0..90]), "the graph state hashes change with the default settings", .{});
    failf(f, sum(ref.evaluated.items[64..]) < @as(u64, lay.n) * 56 / 2, "the default settings do not save evaluations", .{});
    for ([_]u32{ 1, 2, 8 }) |workers| {
        var t = try runCrowd(gpa, workers, lay, d, 120);
        defer t.deinit(gpa);
        failf(f, same(ref.palette.items, t.palette.items), "the palettes with the default settings differ between 0 and {d} workers", .{workers});
        failf(f, same(ref.logic.items, t.logic.items), "the graph state hashes with the default settings differ between 0 and {d} workers", .{workers});
        failf(f, std.mem.eql(u32, ref.evaluated.items, t.evaluated.items) and std.mem.eql(u32, ref.shared.items, t.shared.items), "the evaluations a tick with the default settings differ between 0 and {d} workers", .{workers});
    }
}

fn budgetTies(gpa: std.mem.Allocator, f: *Failure) !void {
    const lay: Layout = .{ .n = 1500, .near = 20, .far = 20 };
    const st = only(.{ .rate_lod = true, .budget = 150, .max_defer = 12 });
    var ref = try runCrowd(gpa, 0, lay, st, 40);
    defer ref.deinit(gpa);
    failf(f, sum(ref.deferred.items[8..]) > 0, "the budget of 150 deferred nothing in a crowd of 1500", .{});
    for ([_]u32{ 2, 8 }) |workers| {
        var t = try runCrowd(gpa, workers, lay, st, 40);
        defer t.deinit(gpa);
        failf(f, same(ref.palette.items, t.palette.items), "a crowd of equal sizes under a budget has other palettes with {d} workers than with 0", .{workers});
        failf(f, std.mem.eql(u32, ref.evaluated.items, t.evaluated.items) and std.mem.eql(u32, ref.deferred.items, t.deferred.items), "the evaluations and deferrals a tick of a crowd of equal sizes differ between 0 and {d} workers", .{workers});
    }
}

const swap_ticks = 24;

fn churn(gpa: std.mem.Allocator, st: lodm.Settings, rows_base: *usize, rows_after: *usize, rows_during: *usize) !PalState {
    const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = st });
    defer sim.destroy(gpa);
    sim.tick(dt);
    sim.tick(dt);
    for (0..3) |_| sim.tick(dt);
    rows_base.* = lodm.State.of(sim.world).cacheRows();
    try spawnCrowd(sim, .{ .n = 50, .near = 3, .far = 12 });
    var ents = try crowdEntities(gpa, sim);
    for (ents.items) |en| sim.world.get(render3d.Animator3D, en).?.lod_pin = true;
    for (0..swap_ticks) |_| sim.tick(dt);
    rows_during.* = lodm.State.of(sim.world).cacheRows();
    for (ents.items) |en| sim.world.destroy(en);
    ents.deinit(gpa);
    for (0..3) |_| sim.tick(dt);
    rows_after.* = lodm.State.of(sim.world).cacheRows();
    try spawnCrowd(sim, .{ .n = 50, .near = 3, .far = 12 });
    ents = try crowdEntities(gpa, sim);
    defer ents.deinit(gpa);
    for (ents.items) |en| sim.world.get(render3d.Animator3D, en).?.lod_pin = true;
    for (0..swap_ticks) |_| sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    const plain = sim.world.spawn(.{ Crowd{}, tr.Transform3D{ .pos = Vec3.v(view.pos.x + fwd.x * 4, 0, view.pos.z + fwd.z * 4) }, render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false }, render3d.Animator3D{ .lod_pin = true } });
    for (0..8) |_| sim.tick(dt);
    const mr = sim.world.get(render3d.Mesh3D, plain).?;
    mr.mesh = "wolf.glb";
    mr.rt.asset = render3d.assets.invalid;
    for (0..8) |_| sim.tick(dt);
    const first = ents.items[0];
    sim.world.get(graph.AnimGraph, first).?.asset = "";
    for (0..8) |_| sim.tick(dt);
    return palState(sim);
}

fn churnCheck(gpa: std.mem.Allocator, f: *Failure) !void {
    var b0: usize = 0;
    var a0: usize = 0;
    var d0: usize = 0;
    var b1: usize = 0;
    var a1: usize = 0;
    var d1: usize = 0;
    const off = try churn(gpa, lodm.off, &b0, &a0, &d0);
    const on = try churn(gpa, only(.{ .rate_lod = true, .budget = 30 }), &b1, &a1, &d1);
    log.debug("checks3d: animlod churn: pose cache {d} rows before the crowd, {d} with it, {d} after it despawned\n", .{ b1, d1, a1 });
    failf(f, off.hash == on.hash and off.with_palette == on.with_palette, "after a despawn, a respawn, a model swap and a graph swap the pinned entities show a different pose than the old path ({d} and {d} palettes)", .{ on.with_palette, off.with_palette });
    failf(f, d1 > b1 and a1 == b1, "the pose cache holds {d} rows after the crowd despawned, {d} before it and {d} with it", .{ a1, b1, d1 });
}

fn shadowOnly(gpa: std.mem.Allocator, f: *Failure) !void {
    var stale: [2]bool = undefined;
    for ([_]bool{ false, true }, 0..) |cast, k| {
        const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = only(.{ .skip_hidden = true }) });
        defer sim.destroy(gpa);
        sim.tick(dt);
        sim.tick(dt);
        const view = e.camera3d.current(sim.world);
        const fwd = view.rot.rotate(Vec3.forward);
        _ = try sim.world.resource(anim.Anim).?.loadGraph(asset);
        const ent = sim.world.spawn(.{ Crowd{}, tr.Transform3D{ .pos = Vec3.v(view.pos.x - fwd.x * 3, 0, view.pos.z - fwd.z * 3) }, render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = cast }, render3d.Animator3D{}, graph.AnimGraph{ .asset = asset } });
        for (0..12) |_| frameAndTick(sim);
        stale[k] = sim.world.get(render3d.Animator3D, ent).?.lod.stale;
    }
    failf(f, stale[0] and !stale[1], "an entity behind the camera: skipped {any} without a shadow (wanted true), {any} with one (wanted false)", .{ stale[0], stale[1] });
}

fn shareMore(gpa: std.mem.Allocator, f: *Failure) !void {
    const lay: Layout = .{ .n = 80, .upper = true, .speeds = &.{ 0, 0, 3.2, 3.2 } };
    var off = try runCrowd(gpa, 0, lay, lodm.off, 50);
    defer off.deinit(gpa);
    var on = try runCrowd(gpa, 0, lay, only(.{ .share_poses = true }), 50);
    defer on.deinit(gpa);
    failf(f, same(off.palette.items, on.palette.items), "shared poses with a layer on for half the crowd differ from the unshared ones", .{});
    failf(f, on.shared.items[49] >= 70, "only {d} of 80 entities with and without the layer shared", .{on.shared.items[49]});
    var hashes: [2][90]u64 = undefined;
    var shared_after: u32 = 0;
    var shared_mid: u32 = 0;
    var skin_shared: [2]u32 = .{ 0, 0 };
    var skin_meshes: [2]u32 = .{ 0, 0 };
    for ([_]bool{ false, true }, 0..) |share, k| {
        const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = only(.{ .share_poses = share }) });
        defer sim.destroy(gpa);
        sim.tick(dt);
        sim.tick(dt);
        const view = e.camera3d.current(sim.world);
        const fwd = view.rot.rotate(Vec3.forward);
        for (0..40) |i| {
            const p = view.pos.add(fwd.scale(5 + @as(f32, @floatFromInt(i % 8))));
            _ = sim.world.spawn(.{ Crowd{}, tr.Transform3D{ .pos = Vec3.v(p.x, 0, p.z) }, render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false }, render3d.Animator3D{ .clip = "Idle-loop" } });
        }
        for (0..90) |t| {
            if (t == 10) {
                var q = sim.world.query(.{ Crowd, *render3d.Animator3D }).chunks();
                while (q.next()) |ch| for (ch.slice(render3d.Animator3D)) |*a| a.play("Run-loop", 1.0);
            }
            sim.tick(dt);
            hashes[k][t] = palState(sim).hash;
            if (share and t == 20) shared_mid = lodm.State.of(sim.world).stats.shared;
            if (share and t == 85) shared_after = lodm.State.of(sim.world).stats.shared;
        }
        render3d.Render3d.beginFrame(sim.world, view, 1);
        skin_shared[k] = sim.h.ctx.gfx.r3d.stats.skin_shared;
        skin_meshes[k] = sim.h.ctx.gfx.r3d.stats.skin_meshes;
    }
    failf(f, std.mem.eql(u64, &hashes[0], &hashes[1]), "shared plain animators in a crossfade differ from the unshared ones", .{});
    failf(f, shared_after >= 36, "{d} of 40 plain animators shared after the crossfade ended", .{shared_after});
    for (skin_shared, skin_meshes, 0..) |sh, n, k| failf(f, n >= 1 and n <= 8 and sh >= 10 * n, "{d} skinned outputs shared and {d} made for a crowd of plain animators in one pose (poses shared by the animation level of detail: {})", .{ sh, n, k == 1 });
    failf(f, shared_mid >= 36, "{d} of 40 plain animators shared in the middle of a crossfade", .{shared_mid});
}

fn twoViews(gpa: std.mem.Allocator, f: *Failure) !void {
    const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = only(.{ .skip_hidden = true }) });
    defer sim.destroy(gpa);
    sim.tick(dt);
    sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    var view2 = view;
    view2.rot = Quat.axisAngle(Vec3.up, std.math.pi).mul(view.rot);
    _ = try sim.world.resource(anim.Anim).?.loadGraph(asset);
    const ent = sim.world.spawn(.{ Crowd{}, tr.Transform3D{ .pos = Vec3.v(view.pos.x - fwd.x * 6, 0, view.pos.z - fwd.z * 6) }, render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false }, render3d.Animator3D{}, graph.AnimGraph{ .asset = asset } });
    var stale_ticks: u32 = 0;
    var caught: u32 = 0;
    for (0..30) |_| {
        render3d.Render3d.beginFrame(sim.world, view, 1);
        sim.h.ctx.gfx.r3d.prepareView(.{ .gfx = sim.h.ctx.gfx, .set = 1, .view = view2 });
        caught += lodm.State.of(sim.world).stats.caught_up;
        sim.h.ctx.gfx.r3d.prepareView(.{ .gfx = sim.h.ctx.gfx, .set = 0, .view = null });
        caught += lodm.State.of(sim.world).stats.caught_up;
        sim.tick(dt);
        if (sim.world.get(render3d.Animator3D, ent).?.lod.stale) stale_ticks += 1;
    }
    failf(f, stale_ticks <= 1 and caught <= 1, "the entity that only the second view sees was skipped on {d} ticks and caught up {d} times in 30 frames; wanted at most 1 and 1", .{ stale_ticks, caught });
}

fn boundsCheck(gpa: std.mem.Allocator, f: *Failure) !void {
    const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = lodm.off });
    defer sim.destroy(gpa);
    sim.tick(dt);
    sim.tick(dt);
    const c = try sim.world.resource(anim.Anim).?.loadGraph(asset);
    const speed = c.param("speed").?;
    const jump = c.param("jump").?;
    const upper = c.param("upper").?;
    const ent = sim.world.spawn(.{ Crowd{}, tr.Transform3D{ .pos = Vec3.v(0, 0, 30) }, render3d.Mesh3D{ .mesh = "hero.glb" }, render3d.Animator3D{}, graph.AnimGraph{ .asset = asset } });
    const plain = sim.world.spawn(.{ Crowd{}, tr.Transform3D{ .pos = Vec3.v(3, 0, 30) }, render3d.Mesh3D{ .mesh = "hero.glb" }, render3d.Animator3D{ .clip = "Idle-loop" } });
    sim.tick(dt);
    const md = &e.Assets.of(sim.world).?.models.get(sim.world.get(render3d.Mesh3D, ent).?.rt.asset).model;
    const ab = render3d.anim_lod.animBox(.{ .md = md, .animator = sim.world.get(render3d.Animator3D, ent) });
    const pad = md.bounds.extents().scale(0.3);
    const box = Aabb{ .min = md.bounds.min.sub(pad).min(ab.min), .max = md.bounds.max.add(pad).max(ab.max) };
    var worst_out: f32 = 0;
    var worst_clip_box: f32 = 0;
    var checked: u32 = 0;
    for (0..450) |i| {
        const g = sim.world.get(graph.AnimGraph, ent).?;
        const sp: f32 = @as(f32, @floatFromInt((i / 40) % 5)) * 0.9;
        g.setFloat(speed, sp);
        g.setFloat(upper, if (i % 160 > 60) 1 else 0.5);
        if (i % 130 == 100) g.trigger(jump);
        if (i % 90 == 0) sim.world.get(render3d.Animator3D, plain).?.play(if ((i / 90) % 2 == 0) "Run-loop" else "Idle-loop", 0.4);
        sim.tick(dt);
        for ([_]ecs.Entity{ ent, plain }) |en| {
            const rows = render3d.anim.FramePalettes.of(sim.world).current(sim.world.get(render3d.Animator3D, en).?) orelse continue;
            for (md.meshes) |*mesh| {
                if (!mesh.skinned()) continue;
                var v: usize = 0;
                while (v < mesh.vertices.len) : (v += 5) {
                    const p = mesh.vertices[v].pos;
                    const sv = mesh.skin_vertices[v];
                    var o = [3]f32{ 0, 0, 0 };
                    for (sv.joints, sv.weights) |j, wt| {
                        if (wt == 0) continue;
                        const m = rows[j];
                        const k = @as(f32, @floatFromInt(wt)) / 255.0;
                        o[0] += k * (m[0] * p[0] + m[1] * p[1] + m[2] * p[2] + m[3]);
                        o[1] += k * (m[4] * p[0] + m[5] * p[1] + m[6] * p[2] + m[7]);
                        o[2] += k * (m[8] * p[0] + m[9] * p[1] + m[10] * p[2] + m[11]);
                    }
                    const lo = [3]f32{ box.min.x, box.min.y, box.min.z };
                    const hi = [3]f32{ box.max.x, box.max.y, box.max.z };
                    const clo = [3]f32{ ab.min.x, ab.min.y, ab.min.z };
                    const chi = [3]f32{ ab.max.x, ab.max.y, ab.max.z };
                    for (0..3) |ax| {
                        worst_out = @max(worst_out, @max(lo[ax] - o[ax], o[ax] - hi[ax]));
                        worst_clip_box = @max(worst_clip_box, @max(clo[ax] - o[ax], o[ax] - chi[ax]));
                    }
                    checked += 1;
                }
            }
        }
    }
    log.debug("checks3d: animlod bounds: {d} posed vertices of a graph with layers, blends and a jump and of a crossfading animator; the farthest outside the culling box {d:.4} m, outside the clips' box alone {d:.4} m\n", .{ checked, worst_out, worst_clip_box });
    failf(f, worst_out <= 1e-4, "a posed vertex lies {d:.4} m outside the box that culls the mesh", .{worst_out});
    failf(f, worst_clip_box <= 1e-4, "a posed vertex lies {d:.4} m outside the box the clips make", .{worst_clip_box});
}

pub fn run(gpa: std.mem.Allocator) u8 {
    return runInner(gpa) catch |err| {
        log.err("checks3d: animlod check FAIL: {s}\n", .{@errorName(err)});
        return 1;
    };
}

const everything_on = only(.{ .rate_lod = true, .share_poses = true, .budget = 100000, .skip_hidden = true });

fn skinnedLod(gpa: std.mem.Allocator, f: *Failure) !void {
    const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = lodm.off });
    defer sim.destroy(gpa);
    sim.tick(dt);
    sim.tick(dt);
    const view = e.camera3d.current(sim.world);
    const fwd = view.rot.rotate(Vec3.forward);
    const ent = sim.world.spawn(.{
        Crowd{},
        tr.Transform3D{ .pos = view.pos.add(fwd.scale(3)) },
        render3d.Mesh3D{ .mesh = "hero.glb", .cast_shadows = false },
        render3d.Animator3D{ .clip = "Idle-loop" },
    });
    sim.tick(dt);
    render3d.Render3d.beginFrame(sim.world, e.camera3d.current(sim.world), 1);
    const mr = sim.world.get(render3d.Mesh3D, ent).?;
    const md = &e.Assets.of(sim.world).?.models.get(mr.rt.asset).model;
    failf(f, md.skin != null and md.lod_levels > 1, "the skinned hero has {d} levels of detail", .{md.lod_levels});
    var tris: [2]u64 = undefined;
    for ([_]f32{ 3, 150 }, 0..) |d, k| {
        sim.world.get(tr.Transform3D, ent).?.pos = Vec3.v(view.pos.x + fwd.x * d, 0, view.pos.z + fwd.z * d);
        sim.tick(dt);
        for (0..3) |_| render3d.Render3d.beginFrame(sim.world, view, 1);
        tris[k] = sim.h.ctx.gfx.r3d.stats.triangles;
    }
    log.debug("checks3d: animlod skinned lod: {d} levels, the hero's frame has {d} triangles at 3 m and {d} at 150 m\n", .{ md.lod_levels, tris[0], tris[1] });
    failf(f, tris[1] < tris[0], "the skinned hero draws {d} triangles at 150 m and {d} at 3 m", .{ tris[1], tris[0] });
}

fn runInner(gpa: std.mem.Allocator) !u8 {
    var f: Failure = .{};
    try skinnedLod(gpa, &f);
    const n_crowd = 240;
    const lay: Layout = .{ .n = n_crowd };

    var off = try runCrowd(gpa, 0, lay, lodm.off, 90);
    defer off.deinit(gpa);
    var big = everything_on;
    big.bias = 1000;
    big.share_poses = false;
    var ident = try runCrowd(gpa, 0, lay, big, 90);
    defer ident.deinit(gpa);
    failf(&f, same(off.palette.items, ident.palette.items), "the palettes with every feature on but nothing to throttle differ from the ones with it off", .{});
    failf(&f, same(off.logic.items, ident.logic.items), "the graph state hashes differ with the features on", .{});
    var ident_share = try runCrowd(gpa, 0, lay, only(.{ .share_poses = true }), 90);
    defer ident_share.deinit(gpa);
    failf(&f, same(off.palette.items, ident_share.palette.items), "sharing poses changed a palette", .{});
    failf(&f, sum(ident_share.shared.items) > 0, "no entity shared a pose", .{});

    const lod_on = only(.{ .rate_lod = true });
    var rate = try runCrowd(gpa, 0, lay, lod_on, 128);
    defer rate.deinit(gpa);
    const total_rate_weight: f32 = blk: {
        var w: f32 = 0;
        for (rate.rates, 0..) |c, i| w += @as(f32, @floatFromInt(c)) / @as(f32, @floatFromInt(@as(u32, 1) << @intCast(i)));
        break :blk w;
    };
    const tail = rate.evaluated.items[64..];
    const mean_eval: f32 = @as(f32, @floatFromInt(sum(tail))) / @as(f32, @floatFromInt(tail.len));
    failf(&f, rate.rates[0] > 0 and rate.rates[1] > 0 and rate.rates[2] > 0 and rate.rates[3] > 0, "the crowd did not use every rate: {any}", .{rate.rates});
    failf(&f, @abs(mean_eval - total_rate_weight) <= total_rate_weight * 0.25 + 3, "{d:.1} evaluations a tick, the rates ask for {d:.1}", .{ mean_eval, total_rate_weight });
    failf(&f, mean_eval < n_crowd * 0.6, "{d:.1} evaluations a tick of {d} entities: the rate does not save", .{ mean_eval, n_crowd });
    failf(&f, sum(rate.base_only.items[64..]) > 0, "no far evaluation left out its layers", .{});
    failf(&f, rate.max_wait <= 8, "an entity waited {d} ticks for an evaluation, the longest rate is 8", .{rate.max_wait});
    failf(&f, same(off.logic.items[0..90], rate.logic.items[0..90]), "the graph state hashes differ with update rate LOD", .{});

    const budget: u32 = 40;
    const bst = only(.{ .rate_lod = true, .budget = budget, .max_defer = 12 });
    var b0 = try runCrowd(gpa, 0, lay, bst, 160);
    defer b0.deinit(gpa);
    var bn = try runCrowd(gpa, null, lay, bst, 160);
    defer bn.deinit(gpa);
    var worst_over: i64 = -1000;
    var tick_forced: u64 = 0;
    for (b0.evaluated.items[24..], b0.forced.items[24..]) |ev, fo| {
        worst_over = @max(worst_over, @as(i64, ev) - @as(i64, budget) - @as(i64, fo));
        tick_forced += fo;
    }
    failf(&f, worst_over <= 0, "a tick made {d} evaluations over the budget {d} and the forced ones", .{ worst_over, budget });
    failf(&f, sum(b0.deferred.items[24..]) > 0, "the budget never deferred an entity", .{});
    failf(&f, b0.max_wait <= bst.max_defer + 1, "an entity waited {d} ticks, the bound is {d}", .{ b0.max_wait, bst.max_defer });
    failf(&f, same(b0.palette.items, bn.palette.items), "the budget's palettes differ between 0 and all workers", .{});
    failf(&f, same(b0.logic.items, bn.logic.items) and same(b0.logic.items[0..90], off.logic.items[0..90]), "the budget changed the graph state hashes", .{});
    failf(&f, std.mem.eql(u32, b0.evaluated.items, bn.evaluated.items), "the evaluations per tick differ between 0 and all workers", .{});

    var sh = try runCrowd(gpa, 0, .{ .n = 120, .speeds = &.{ 0, 3.2 } }, only(.{ .share_poses = true }), 60);
    defer sh.deinit(gpa);
    var sh_off = try runCrowd(gpa, 0, .{ .n = 120, .speeds = &.{ 0, 3.2 } }, lodm.off, 60);
    defer sh_off.deinit(gpa);
    failf(&f, same(sh.palette.items, sh_off.palette.items), "a shared pose differs from the entity's own", .{});
    failf(&f, sh.shared.items[59] >= 100, "only {d} of 120 entities in two states shared", .{sh.shared.items[59]});
    {
        const sim = try newSim(.{ .gpa = gpa, .workers = 0, .mesh_lod = true, .lod = only(.{ .share_poses = true }) });
        defer sim.destroy(gpa);
        sim.tick(dt);
        sim.tick(dt);
        try spawnCrowd(sim, .{ .n = 20, .speeds = &.{3.2} });
        for (0..7) |_| sim.tick(dt);
        try spawnCrowd(sim, .{ .n = 20, .speeds = &.{3.2} });
        for (0..5) |_| sim.tick(dt);
        failf(&f, lodm.State.of(sim.world).stats.shared == 38, "two groups of 20 in one state 7 ticks apart shared {d} poses, wanted 38 (a leader each)", .{lodm.State.of(sim.world).stats.shared});
    }

    const alone = try popSeries(gpa, lodm.off, 0);
    const lod_pop = try popSeries(gpa, only(.{ .rate_lod = true }), 0);
    const hold_pop = try popSeries(gpa, only(.{ .rate_lod = true, .interpolate = false }), 0);
    const budget_pop = try popSeries(gpa, only(.{ .rate_lod = true, .budget = 6, .max_defer = 12 }), 60);
    const pop_factor: f32 = 3.2;
    const lod_ratio = windowRatio(&alone, &lod_pop);
    const hold_ratio = windowRatio(&alone, &hold_pop);
    const budget_ratio = windowRatio(&alone, &budget_pop);
    log.debug("checks3d: animlod pop: largest joint step in a tick as a multiple of the full-rate series' largest step in the 8 ticks before: {d:.2} with rate LOD, {d:.2} under a budget, {d:.2} holding the pose (bound {d:.1}); worst steps {d:.4} m full rate, {d:.4} rate LOD, {d:.4} budget, {d:.4} held; the graph tests' bound is {d:.4} m\n", .{ lod_ratio, budget_ratio, hold_ratio, pop_factor, alone.worst, lod_pop.worst, budget_pop.worst, hold_pop.worst, alone.worst + 0.5 * (dt / 0.125) });
    failf(&f, lod_ratio <= pop_factor, "a joint moved {d:.2} times the normal step in a tick with rate LOD, the bound is {d:.1}", .{ lod_ratio, pop_factor });
    failf(&f, budget_ratio <= pop_factor, "a joint moved {d:.2} times the normal step in a tick under a budget, the bound is {d:.1}", .{ budget_ratio, pop_factor });
    failf(&f, hold_ratio > pop_factor, "holding the pose stays within the bound ({d:.2}), so the bound proves nothing", .{hold_ratio});

    var all0 = try runCrowd(gpa, 0, lay, everything_on, 120);
    defer all0.deinit(gpa);
    var alln = try runCrowd(gpa, null, lay, everything_on, 120);
    defer alln.deinit(gpa);
    failf(&f, same(all0.logic.items, alln.logic.items) and same(all0.logic.items[0..90], off.logic.items[0..90]), "the graph state hashes change with the features on or the worker count", .{});
    failf(&f, same(all0.palette.items, alln.palette.items), "the palettes differ between 0 and all workers with every feature on", .{});

    const with_wall = try hiddenRun(.{ .gpa = gpa, .features = true, .wall_at_start = true });
    const reference = try hiddenRun(.{ .gpa = gpa, .features = false, .wall_at_start = true });
    log.debug("checks3d: animlod hidden: {d} entities of the crowd not evaluated behind a wall that culled {d} meshes, {d} evaluated after it moved, {d} caught up\n", .{ with_wall.h.hidden, with_wall.h.occlusion_culled, with_wall.h.evaluated_hidden_run, with_wall.h.caught_up });
    failf(&f, with_wall.h.hidden >= 30, "{d} of 30 entities behind the wall were left out of the tick", .{with_wall.h.hidden});
    failf(&f, reference.h.hidden == 0, "with the feature off {d} entities were hidden", .{reference.h.hidden});
    failf(&f, with_wall.h.caught_up >= 30, "{d} of 30 entities got a pose when they came into view", .{with_wall.h.caught_up});
    failf(&f, with_wall.h.palettes == 30 and reference.h.palettes == 30, "{d} and {d} of the 30 entities have a palette after the wall moved", .{ with_wall.h.palettes, reference.h.palettes });
    failf(&f, with_wall.pal == reference.pal, "the pose of an entity that came out from behind the wall is not the pose it would have had", .{});

    try shipped(gpa, &f, lay, &off);
    try budgetTies(gpa, &f);
    try toggleOff(gpa, &f);
    try churnCheck(gpa, &f);
    try shadowOnly(gpa, &f);
    try shareMore(gpa, &f);
    try twoViews(gpa, &f);
    try boundsCheck(gpa, &f);
    failf(&f, off.min_palettes == n_crowd and ident.min_palettes == n_crowd and rate.min_palettes == n_crowd and b0.min_palettes == n_crowd and all0.min_palettes == n_crowd, "a tick left an entity of the crowd without a palette", .{});

    if (f.ok) log.debug("checks3d: animlod check passed: palettes identical with the features idle, rate {d:.1} of {d} evaluations a tick, budget {d} with a longest wait of {d} ticks, shared poses equal, pop {d:.3}x, hashes equal across features and workers, hidden entities skipped and caught up\n", .{ mean_eval, n_crowd, budget, b0.max_wait, lod_ratio });
    return if (f.ok) 0 else 1;
}

fn workerLabel(workers: ?u32, buf: []u8) []const u8 {
    const w = workers orelse return "all";
    return std.mem.print(buf, "{d}", .{w}) catch "?";
}

const Config = struct { name: []const u8, st: lodm.Settings };

pub fn bench(gpa: std.mem.Allocator, n: u32, only_config: ?[]const u8, only_workers: ?u32) u8 {
    benchInner(gpa, n, only_config, only_workers) catch |err| {
        log.err("checks3d: animlod bench FAIL: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

fn benchInner(gpa: std.mem.Allocator, n: u32, only_config: ?[]const u8, only_workers: ?u32) !void {
    const configs = [_]Config{
        .{ .name = "off", .st = lodm.off },
        .{ .name = "defaults", .st = .{} },
        .{ .name = "rate", .st = only(.{ .rate_lod = true }) },
        .{ .name = "rate, hold", .st = only(.{ .rate_lod = true, .interpolate = false }) },
        .{ .name = "rate + share", .st = only(.{ .rate_lod = true, .share_poses = true }) },
        .{ .name = "rate + budget 1000", .st = only(.{ .rate_lod = true, .budget = 1000 }) },
        .{ .name = "all", .st = only(.{ .rate_lod = true, .share_poses = true, .budget = 1000, .skip_hidden = true }) },
    };
    var wbuf: [8]u8 = undefined;
    const stats = try e.profiler.Stats.create(.{ .gpa = gpa });
    defer stats.destroy();
    const picked: [1]?u32 = .{only_workers};
    const worker_list: []const ?u32 = if (only_workers != null) &picked else &.{ 0, 1, 2, 4, 8, null };
    for (worker_list) |workers| {
        for (configs) |c| {
            if (only_config) |oc| if (!std.mem.eql(u8, oc, c.name)) continue;
            const sim = try newSim(.{ .gpa = gpa, .workers = workers, .mesh_lod = false, .lod = c.st });
            defer sim.destroy(gpa);
            sim.tick(dt);
            sim.tick(dt);
            try spawnCrowd(sim, .{ .n = n, .near = 5, .far = 120, .speeds = &.{ 0, 1.6, 3.2 } });
            for (0..60) |_| sim.tick(dt);
            var times: [20]u64 = undefined;
            var ev: u64 = 0;
            var zone_ns: [6]f64 = @splat(0);
            for (&times) |*t| {
                stats.frameBegin();
                sim.tick(dt);
                stats.frameEnd();
                zone_ns[5] += @floatFromInt(e.profiler.lastFrame("anim_lod.jobs").ns);
                zone_ns[0] += @floatFromInt(e.profiler.lastFrame("anim_lod.slots").ns);
                zone_ns[1] += @floatFromInt(e.profiler.lastFrame("anim_lod.plan").ns);
                zone_ns[2] += @floatFromInt(e.profiler.lastFrame("anim_lod.select").ns);
                zone_ns[3] += @floatFromInt(e.profiler.lastFrame("anim_lod.evaluate").ns);
                zone_ns[4] += @floatFromInt(e.profiler.lastFrame("anim_lod.members").ns);
                t.* = lodm.State.of(sim.world).last_ns;
                ev += lodm.State.of(sim.world).stats.evaluated;
            }
            std.mem.sort(u64, &times, {}, std.sort.asc(u64));
            var mean: f64 = 0;
            for (times[2..18]) |t| mean += @floatFromInt(t);
            mean /= 16;
            log.debug("animlod bench: {d} characters, {s} workers, {s:<20} animation {d:.3} ms a tick (median {d:.3}), {d:.0} evaluations a tick, pose cache {d} KB\n", .{ n, workerLabel(workers, &wbuf), c.name, mean / 1e6, @as(f64, @floatFromInt(times[10])) / 1e6, @as(f64, @floatFromInt(ev)) / 20.0, lodm.State.of(sim.world).cacheRows() * 48 / 1024 });
            if (e.profiler.enabled) {
                log.debug("animlod bench: {d} characters, {s} workers, {s:<20} passes (mean us): jobs {d:.0}, slots {d:.0}, plan {d:.0}, select {d:.0}, evaluate {d:.0}, members {d:.0}\n", .{
                    n, workerLabel(workers, &wbuf), c.name, zone_ns[5] / 20e3, zone_ns[0] / 20e3, zone_ns[1] / 20e3, zone_ns[2] / 20e3, zone_ns[3] / 20e3, zone_ns[4] / 20e3,
                });
            }
        }
    }
}
