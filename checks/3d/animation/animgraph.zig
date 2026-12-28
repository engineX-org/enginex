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
const scene = e.scene;
const Vec3 = e.math3d.Vec3;
const StateHash = e.math.det.StateHash;

const dt: f32 = 1.0 / 60.0;
const total_ticks = 450;
const entity_name = "graph hero";
const asset = "anim/hero.animgraph";

const Rows = render3d.anim.Rows;

const Script = struct {
    speed_at: [5]struct { tick: u32, value: f32 } = .{
        .{ .tick = 0, .value = 0 },
        .{ .tick = 20, .value = 1.6 },
        .{ .tick = 40, .value = 3.2 },
        .{ .tick = 60, .value = 0.8 },
        .{ .tick = 250, .value = 3.2 },
    },
    jump_at: u32 = 100,
    upper_on: [2]u32 = .{ 260, 360 },
    upper_off: [2]u32 = .{ 330, 430 },
    upper_second: f32 = 0.5,
};

const Handles = struct {
    speed: graph.ParamHandle,
    jump: graph.ParamHandle,
    upper: graph.ParamHandle,
};

const Run = struct {
    sim: *world_mod.Sim,
    ent: ecs.Entity,
    h: Handles,
    tick: u32 = 0,
    use_upper: bool,
    hashes: [total_ticks]u64 = undefined,
    swings: [8]u32 = undefined,
    swing_n: usize = 0,
    palette: [render3d.anim.max_joints]Rows = undefined,
    palette_n: usize = 0,
    path_at_jump: [3][16]u8 = undefined,

    fn graphOf(r: *Run) *graph.AnimGraph {
        return r.sim.world.get(graph.AnimGraph, r.ent).?;
    }

    fn step(r: *Run, script: Script) void {
        const g = r.graphOf();
        for (script.speed_at) |s| if (s.tick == r.tick) g.setFloat(r.h.speed, s.value);
        if (r.tick == script.jump_at) g.trigger(r.h.jump);
        if (r.use_upper) {
            for (script.upper_on, 0..) |t, i| if (t == r.tick) g.setFloat(r.h.upper, if (i == 0) 1 else script.upper_second);
            for (script.upper_off) |t| if (t == r.tick) g.setFloat(r.h.upper, 0);
        }
        r.sim.tick(dt);
        r.tick += 1;
        const g2 = r.graphOf();
        var hs: StateHash = .{};
        g2.hashInto(&hs);
        if (r.tick <= total_ticks) r.hashes[r.tick - 1] = hs.final();
        for (r.sim.world.resource(anim.AnimEvents).?.all()) |ev| {
            if (ev.kind == .graph_event and ev.entity.toBits() == r.ent.toBits() and std.mem.eql(u8, ev.name, "swing")) {
                if (r.swing_n < r.swings.len) r.swings[r.swing_n] = r.tick;
                r.swing_n += 1;
            }
        }
    }

    fn leaf(r: *Run, id: u32) f32 {
        const g = r.graphOf();
        return g.view.leaf[r.compiled().leafOfClip(id).?];
    }

    fn state(r: *Run, id: u32) f32 {
        const g = r.graphOf();
        return g.view.state[r.compiled().stateOfNode(id).?];
    }

    fn compiled(r: *Run) *const graph.Compiled {
        return r.sim.world.resource(anim.Anim).?.loadGraph(asset) catch |err| @panic(@errorName(err));
    }

    fn capture(r: *Run) void {
        const a = r.sim.world.get(render3d.Animator3D, r.ent).?;
        const rows = render3d.anim.FramePalettes.of(r.sim.world).current(a) orelse return;
        r.palette_n = rows.len;
        @memcpy(r.palette[0..rows.len], rows);
    }
};

const Failure = struct {
    ok: bool = true,

    fn check(f: *Failure, cond: bool, comptime fmt: []const u8, args: anytype) void {
        if (cond) return;
        log.err("checks3d: animgraph check FAIL: " ++ fmt ++ "\n", args);
        f.ok = false;
    }
};

fn spawnHero(sim: *world_mod.Sim) ecs.Entity {
    return sim.world.spawn(.{
        scene.SceneId{ .id = 9001 },
        scene.Name{ .str = entity_name },
        tr.Transform3D{ .pos = Vec3.v(0, 0, 30) },
        render3d.Mesh3D{ .mesh = "hero.glb" },
        render3d.Animator3D{},
        graph.AnimGraph{ .asset = asset },
    });
}

fn start(o: struct { gpa: std.mem.Allocator, workers: ?u32, text: ?[:0]const u8, use_upper: bool = true }) !*Run {
    const sim = try world_mod.Sim.create(o.gpa, .{ .workers = o.workers, .scene_text = o.text });
    errdefer sim.destroy(o.gpa);
    render3d.anim_lod.Settings.of(sim.world).* = render3d.anim_lod.off;
    const r = try o.gpa.create(Run);
    r.* = .{ .sim = sim, .ent = if (o.text == null) spawnHero(sim) else common.byName(sim.world, entity_name) orelse return error.NoHero, .h = undefined, .use_upper = o.use_upper };
    const c = try sim.world.resource(anim.Anim).?.loadGraph(asset);
    r.h = .{ .speed = c.param("speed").?, .jump = c.param("jump").?, .upper = c.param("upper").? };
    return r;
}

fn finish(gpa: std.mem.Allocator, r: *Run) void {
    r.sim.destroy(gpa);
    gpa.destroy(r);
}

fn near(a: f32, b: f32) bool {
    return @abs(a - b) <= 1e-4;
}

fn jointIndex(md: *const render3d.model.Model, name: []const u8) ?usize {
    const skin = md.skin orelse return null;
    for (skin.joints, 0..) |nd, j| if (std.mem.eql(u8, md.nodes[nd].name, name)) return j;
    return null;
}

fn palettesEqual(a: *const Run, b: *const Run, j: usize) bool {
    return std.mem.eql(f32, &a.palette[j], &b.palette[j]);
}

pub fn run(gpa: std.mem.Allocator) u8 {
    return runInner(gpa) catch |err| {
        log.err("checks3d: animgraph check FAIL: {s}\n", .{@errorName(err)});
        return 1;
    };
}

fn runInner(gpa: std.mem.Allocator) !u8 {
    var f: Failure = .{};
    const script: Script = .{};

    var a = try start(.{ .gpa = gpa, .workers = 0, .text = null });
    defer finish(gpa, a);
    const c = a.compiled();
    const idle = 1;
    const walk = 2;
    const fast = 3;
    const ground = 5;
    const jump_state = 7;
    const jump_clip = 6;
    const attack = 10;

    var path_buf: [32]u8 = undefined;
    const ground_ord: u8 = 0;
    var jump_return_tick: u32 = 0;
    var jump_dur: f32 = 0;
    var attack_dur: f32 = 0;
    {
        const mr = a.sim.world.get(render3d.Mesh3D, a.ent).?;
        _ = mr;
    }
    var upper_weights: [2]f32 = .{ 0, 0 };

    for (0..total_ticks) |_| {
        a.step(script);
        const n = a.tick;
        const g = a.graphOf();
        if (n == 2) {
            const mr = a.sim.world.get(render3d.Mesh3D, a.ent).?;
            const md = &e.Assets.of(a.sim.world).?.models.get(mr.rt.asset).model;
            jump_dur = md.clips[md.clipIndex("Jump").?].duration;
            attack_dur = md.clips[md.clipIndex("Attack1").?].duration;
        }
        switch (n) {
            1 => {
                f.check(near(a.leaf(idle), 1) and near(a.leaf(walk), 0), "tick 1: idle {d}, walk {d}, not 1 and 0", .{ a.leaf(idle), a.leaf(walk) });
                var w: std.Io.Writer = .fixed(&path_buf);
                try g.statePath(c, &w);
                f.check(std.mem.eql(u8, w.buffered(), "ground"), "tick 1: the state path is '{s}', not ground", .{w.buffered()});
            },
            21 => f.check(near(a.leaf(walk), 1) and near(a.leaf(idle), 0) and near(a.leaf(fast), 0), "tick 21 (speed 1.6): idle {d} walk {d} run {d}, not 0 1 0", .{ a.leaf(idle), a.leaf(walk), a.leaf(fast) }),
            41 => f.check(near(a.leaf(fast), 1) and near(a.leaf(walk), 0), "tick 41 (speed 3.2): walk {d} run {d}, not 0 and 1", .{ a.leaf(walk), a.leaf(fast) }),
            61 => f.check(near(a.leaf(idle), 0.5) and near(a.leaf(walk), 0.5) and near(a.leaf(fast), 0), "tick 61 (speed 0.8): idle {d} walk {d} run {d}, not 0.5 0.5 0", .{ a.leaf(idle), a.leaf(walk), a.leaf(fast) }),
            101, 102, 103, 104, 105, 106 => {
                const k: f32 = @floatFromInt(n - 100);
                const want = @min(1, k * dt / 0.08);
                f.check(near(a.state(jump_state), want) and near(a.state(ground), 1 - want), "tick {d}: jump weight {d}, ground {d}; wanted {d}", .{ n, a.state(jump_state), a.state(ground), want });
                f.check(near(a.leaf(jump_clip), want), "tick {d}: the jump clip has weight {d}, not {d}", .{ n, a.leaf(jump_clip), want });
                f.check(!g.isSet(a.h.jump), "tick {d}: the trigger was not consumed", .{n});
            },
            else => {},
        }
        if (n == 110) {
            var w: std.Io.Writer = .fixed(&path_buf);
            try g.statePath(c, &w);
            f.check(std.mem.eql(u8, w.buffered(), "jump"), "tick 110: the state path is '{s}', not jump", .{w.buffered()});
        }
        if (jump_return_tick == 0 and n > 106 and g.lastTransition(0).?.to == ground_ord) {
            jump_return_tick = g.lastTransition(0).?.tick;
        }
        if (n == 262) upper_weights[0] = a.leaf(attack);
        if (n == 362) upper_weights[1] = a.leaf(attack);
        if (n == 280) a.capture();
    }

    var want_return: u32 = 100;
    {
        var t: f32 = 0;
        const d = dt * 1 * 1 / jump_dur;
        while (t < 0.85) {
            t += d;
            want_return += 1;
        }
    }
    f.check(jump_return_tick == want_return, "the jump state handed back to ground on tick {d}, not {d} (exit time 0.85 of {d} s)", .{ jump_return_tick, want_return, jump_dur });
    f.check(near(upper_weights[0], 1) and near(upper_weights[1], 0.5), "the upper layer weighed {d} and {d} when switched on, not 1 and 0.5", .{ upper_weights[0], upper_weights[1] });

    var want_swings: [2]u32 = undefined;
    for (script.upper_on, 0..) |t0, i| {
        var p: f32 = 0;
        var k: u32 = 0;
        const d = dt * 1 * 1 / attack_dur;
        while (p < 0.5) {
            p += d;
            k += 1;
        }
        want_swings[i] = t0 + k;
    }
    f.check(a.swing_n == 2 and a.swings[0] == want_swings[0] and a.swings[1] == want_swings[1], "the swing event came {d} times, on ticks {d} and {d}; wanted two, on {d} and {d}", .{ a.swing_n, a.swings[0], a.swings[1], want_swings[0], want_swings[1] });

    var b = try start(.{ .gpa = gpa, .workers = 0, .text = null, .use_upper = false });
    defer finish(gpa, b);
    for (0..280) |_| b.step(script);
    b.capture();
    {
        const mr = a.sim.world.get(render3d.Mesh3D, a.ent).?;
        const md = &e.Assets.of(a.sim.world).?.models.get(mr.rt.asset).model;
        var masked_same: u32 = 0;
        for ([_][]const u8{ "Hips", "LegLUp", "LegRLo", "Root" }) |nm| {
            const j = jointIndex(md, nm) orelse return error.NoJoint;
            f.check(palettesEqual(a, b, j), "joint {s} moved under a layer masked to the spine", .{nm});
            masked_same += 1;
        }
        var upper_differs: u32 = 0;
        for ([_][]const u8{ "ArmLUp", "ArmRLo", "Head" }) |nm| {
            const j = jointIndex(md, nm) orelse return error.NoJoint;
            if (!palettesEqual(a, b, j)) upper_differs += 1;
        }
        f.check(upper_differs >= 2, "only {d} of three upper-body joints moved under the layer", .{upper_differs});
    }

    var other = try start(.{ .gpa = gpa, .workers = null, .text = null });
    defer finish(gpa, other);
    for (0..total_ticks) |_| other.step(script);
    f.check(std.mem.eql(u64, &a.hashes, &other.hashes), "the graph state hashes of 0 workers and all workers differ", .{});
    other.sim.tick(dt);
    a.sim.tick(dt);
    a.capture();
    other.capture();
    f.check(std.mem.eql(u8, std.mem.sliceAsBytes(a.palette[0..a.palette_n]), std.mem.sliceAsBytes(other.palette[0..other.palette_n])), "the palettes of 0 workers and all workers differ", .{});

    var first = try start(.{ .gpa = gpa, .workers = 0, .text = null });
    defer finish(gpa, first);
    for (0..225) |_| first.step(script);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var diag: scene.Diag = .{};
    try scene.save(first.sim.world, first.sim.prefabs, &out.writer, .{ .diag = &diag });
    const saved = try scene.dupeZ(gpa, out.written());
    defer gpa.free(saved);
    var resumed = try start(.{ .gpa = gpa, .workers = 0, .text = saved });
    defer finish(gpa, resumed);
    resumed.tick = 225;
    for (225..total_ticks) |_| resumed.step(script);
    f.check(std.mem.eql(u64, a.hashes[225..], resumed.hashes[225..]), "the graph state differs after a scene save and reload at tick 225", .{});

    if (f.ok) log.debug("checks3d: animgraph check passed: weights, trigger, exit time on tick {d}, swings on {d} and {d}, masked layer, {d} tick hashes equal for 0 and all workers and across a reload\n", .{ jump_return_tick, a.swings[0], a.swings[1], total_ticks });
    return if (f.ok) 0 else 1;
}
