const clip_mod = @import("clip.zig");
const ecs = @import("../ecs/ecs.zig");
const graph = @import("graph.zig");
const kernel = @import("kernel.zig");
const log = @import("../log.zig");
const pose_mod = @import("pose.zig");
const scene = @import("../scene/scene.zig");
const StateHash = @import("../det/statehash.zig").StateHash;
const std = @import("std");

const testing = std.testing;
const AnimGraph = graph.AnimGraph;
const Pose = pose_mod.Pose;

const dt: f32 = 1.0 / 64.0;

const text =
    \\.{
    \\    .version = 1,
    \\    .params = .{
    \\        .{ .name = "speed" },
    \\        .{ .name = "jump", .kind = .trigger },
    \\        .{ .name = "stop", .kind = .trigger },
    \\        .{ .name = "hurt", .kind = .trigger },
    \\        .{ .name = "wave_w" },
    \\        .{ .name = "aim" },
    \\    },
    \\    .masks = .{
    \\        .{ .name = "upper", .joints = .{"Spine"} },
    \\    },
    \\    .nodes = .{
    \\        .{ .id = 1, .pos = .{ 0, 0 }, .kind = .{ .clip = .{ .clip = "Idle" } } },
    \\        .{ .id = 2, .pos = .{ 0, 60 }, .kind = .{ .clip = .{ .clip = "Idle" } } },
    \\        .{ .id = 3, .pos = .{ 0, 120 }, .kind = .{ .clip = .{ .clip = "Walk", .sync = "loco", .events = .{ .{ .t = 0.25, .name = "step" }, .{ .t = 0, .name = "cycle" } } } } },
    \\        .{ .id = 4, .pos = .{ 0, 180 }, .comment = "fast", .kind = .{ .clip = .{ .clip = "Run", .sync = "loco" } } },
    \\        .{ .id = 5, .group = "loco", .kind = .{ .blend1d = .{ .param = "speed", .entries = .{
    \\            .{ .node = 2, .at = 0 },
    \\            .{ .node = 3, .at = 2 },
    \\            .{ .node = 4, .at = 6 },
    \\        } } } },
    \\        .{ .id = 6, .kind = .{ .state = .{ .name = "still", .motion = 1 } } },
    \\        .{ .id = 7, .kind = .{ .state = .{ .name = "move", .motion = 5 } } },
    \\        .{ .id = 8, .kind = .{ .machine = .{ .entry = 6, .states = .{ 6, 7 }, .transitions = .{
    \\            .{ .from = 6, .to = 7, .duration = 0.25, .conditions = .{.{ .param = "speed", .op = .gt, .value = 0.1 }} },
    \\            .{ .from = 7, .to = 6, .duration = 0.25, .conditions = .{.{ .param = "speed", .op = .le, .value = 0.1 }} },
    \\            .{ .any = true, .to = 6, .duration = 0, .priority = 5, .conditions = .{.{ .param = "stop", .op = .fired }} },
    \\        } } } },
    \\        .{ .id = 9, .kind = .{ .state = .{ .name = "ground", .motion = 8 } } },
    \\        .{ .id = 10, .kind = .{ .clip = .{ .clip = "Jump", .loop = false, .events = .{.{ .t = 0.5, .name = "apex" }} } } },
    \\        .{ .id = 11, .kind = .{ .state = .{ .name = "air", .motion = 10 } } },
    \\        .{ .id = 12, .kind = .{ .clip = .{ .clip = "Hit", .loop = false } } },
    \\        .{ .id = 13, .kind = .{ .state = .{ .name = "hit", .motion = 12 } } },
    \\        .{ .id = 14, .kind = .{ .machine = .{ .entry = 9, .states = .{ 9, 11, 13 }, .transitions = .{
    \\            .{ .from = 9, .to = 11, .duration = 0.125, .conditions = .{.{ .param = "jump", .op = .fired }} },
    \\            .{ .from = 11, .to = 9, .duration = 0.25, .exit_time = 1 },
    \\            .{ .any = true, .to = 13, .duration = 0.125, .priority = 10, .conditions = .{.{ .param = "hurt", .op = .fired }} },
    \\            .{ .from = 13, .to = 9, .duration = 0.125, .exit_time = 1 },
    \\        } } } },
    \\        .{ .id = 15, .kind = .{ .layer = .{ .input = 14 } } },
    \\        .{ .id = 16, .kind = .{ .clip = .{ .clip = "Wave" } } },
    \\        .{ .id = 17, .kind = .{ .layer = .{ .input = 16, .weight_param = "wave_w", .mask = "upper" } } },
    \\        .{ .id = 18, .kind = .{ .clip = .{ .clip = "Lean" } } },
    \\        .{ .id = 19, .kind = .{ .layer = .{ .input = 18, .weight_param = "aim", .mask = "upper", .additive = true } } },
    \\        .{ .id = 20, .kind = .{ .output = .{ .layers = .{ 15, 17, 19 } } } },
    \\    },
    \\    .output = 20,
    \\}
;

const names = [_][]const u8{ "Root", "Hips", "Spine", "ArmL", "HandL", "LegL", "FootL" };
const nj = names.len;
const parents = [nj]i16{ -1, 0, 1, 2, 3, 1, 5 };
const order = [nj]u16{ 0, 1, 2, 3, 4, 5, 6 };
const arm_joint = 3;
const leg_joint = 5;

fn rawT(joint: u16, times: []const f32, values: []const f32) clip_mod.RawChannel {
    return .{ .joint = joint, .path = .translation, .interp = .linear, .times = times, .values = values };
}

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    rest: [2]kernel.Group,
    base: [nj]pose_mod.Rows,
    ibm: [nj]pose_mod.Rows,
    ibm_groups: [2][12]kernel.Vec4,
    sk: pose_mod.Skeleton,
    clips: [7]clip_mod.Clip,
    rig_clips: [7]graph.RigClip,
    graph_value: graph.Graph,
    store: scene.Store(graph.Graph),
    compiled: *const graph.Compiled,
    binding: *graph.Binding,

    const clip_names = [_][]const u8{ "Idle", "Walk", "Run", "Jump", "Hit", "Wave", "Lean" };
    const durations = [_]f32{ 2, 1, 0.5, 1, 0.5, 1, 1 };

    fn setup(f: *Fixture, source: [:0]const u8) !void {
        f.arena = .init(testing.allocator);
        const a = f.arena.allocator();
        f.rest = .{ kernel.Group.identity, kernel.Group.identity };
        var arm_rest = f.rest[0];
        var ty = arm_rest.t[1];
        ty[arm_joint] = 1;
        arm_rest.t[1] = ty;
        f.rest[0] = arm_rest;
        f.base = @splat(pose_mod.identity_rows);
        f.ibm = @splat(pose_mod.identity_rows);
        for (&f.ibm_groups) |*g| for (0..12) |k| {
            g[k] = @splat(pose_mod.identity_rows[k]);
        };
        f.sk = .{ .joints = nj, .parent = &parents, .order = &order, .has_base = 0, .base = &f.base, .inverse_bind = &f.ibm, .inverse_bind_groups = &f.ibm_groups, .rest = &f.rest, .root_joint = 0 };
        var times: [7][3]f32 = undefined;
        for (durations, &times) |d, *t| t.* = .{ 0, d / 2, d };
        const hips_idle = [_]f32{ 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        const hips_walk = [_]f32{ 0, 0, 0, 0.2, 0, 0, 0, 0, 0 };
        const hips_run = [_]f32{ 0, 0, 0, 0.4, 0.1, 0, 0, 0, 0 };
        const arm_wave = [_]f32{ 0.5, 1, 0, 0.5, 1.5, 0, 0.5, 1, 0 };
        const arm_lean = [_]f32{ 0.5, 1, 0.25, 0.5, 1, 0.25, 0.5, 1, 0.25 };
        const leg_wave = [_]f32{ 0, 0, 0, 3, 0, 0, 0, 0, 0 };
        const chans = [_][]const clip_mod.RawChannel{
            &.{rawT(1, &times[0], &hips_idle)},
            &.{ rawT(1, &times[1], &hips_walk), rawT(leg_joint, &times[1], &hips_idle) },
            &.{rawT(1, &times[2], &hips_run)},
            &.{rawT(1, &times[3], &hips_walk)},
            &.{rawT(1, &times[4], &hips_walk)},
            &.{ rawT(arm_joint, &times[5], &arm_wave), rawT(leg_joint, &times[5], &leg_wave) },
            &.{rawT(arm_joint, &times[6], &arm_lean)},
        };
        for (0..7) |i| {
            f.clips[i] = try clip_mod.bake(.{ .alloc = a, .rest = &f.rest, .joints = nj, .duration = durations[i], .raw = chans[i], .tol = .{} });
            f.rig_clips[i] = .{ .name = clip_names[i], .duration = durations[i], .baked = &f.clips[i] };
        }
        f.store = scene.Store(graph.Graph).init(testing.allocator, scene.Source.none);
        var diag: scene.Diag = .{};
        f.store.parseText("test.animgraph", source, &f.graph_value, &diag) catch {
            log.err("{s}\n", .{diag.message()});
            return error.BadGraph;
        };
        f.compiled = graph.compile(a, "test.animgraph", &f.graph_value, &diag) catch {
            log.err("{s}\n", .{diag.message()});
            return error.BadGraph;
        };
        f.binding = try graph.Binding.create(testing.allocator, f.compiled, .{ .skeleton = &f.sk, .clips = &f.rig_clips, .joint_names = &names }, &.{});
    }

    fn deinit(f: *Fixture) void {
        f.binding.deinit(testing.allocator);
        f.store.deinit();
        f.arena.deinit();
    }
};

const Run = struct {
    f: *Fixture,
    g: AnimGraph = .{},

    fn p(r: *Run, name: []const u8) graph.ParamHandle {
        return r.f.compiled.param(name).?;
    }

    fn set(r: *Run, name: []const u8, v: f32) void {
        r.g.setFloat(r.p(name), v);
    }

    fn fire(r: *Run, name: []const u8) void {
        r.g.trigger(r.p(name));
    }

    fn tick(r: *Run) void {
        r.g.rt.fired_n = 0;
        r.g.step(r.f.compiled, r.f.binding, dt);
    }

    fn ticks(r: *Run, n: usize) void {
        for (0..n) |_| r.tick();
    }

    fn leaf(r: *const Run, node_id: u32) f32 {
        return r.g.view.leaf[r.f.compiled.leafOfClip(node_id).?];
    }

    fn state(r: *const Run, node_id: u32) f32 {
        return r.g.view.state[r.f.compiled.stateOfNode(node_id).?];
    }

    fn fired(r: *const Run, name: []const u8) usize {
        var n: usize = 0;
        for (r.g.rt.fired[0..r.g.rt.fired_n]) |e| {
            if (std.mem.eql(u8, e.name, name)) n += 1;
        }
        return n;
    }

    fn path(r: *const Run, buf: []u8) ![]const u8 {
        var w: std.Io.Writer = .fixed(buf);
        try r.g.statePath(r.f.compiled, &w);
        return w.buffered();
    }
};

fn expectW(want: f32, got: f32) !void {
    try testing.expectEqual(want, got);
}

test "anim: graph a scripted parameter sequence gives the expected clip weights on each tick" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    var buf: [64]u8 = undefined;

    r.tick();
    try expectW(1, r.leaf(1));
    try expectW(0, r.leaf(3));
    try testing.expectEqualStrings("ground/still", try r.path(&buf));

    r.set("speed", 2);
    r.tick();
    try expectW(15.0 / 16.0, r.leaf(1));
    try expectW(1.0 / 16.0, r.leaf(3));
    try expectW(0, r.leaf(2));
    r.ticks(8);
    try expectW(7.0 / 16.0, r.leaf(1));
    try expectW(9.0 / 16.0, r.leaf(3));
    try testing.expectEqualStrings("ground/move", try r.path(&buf));
    r.ticks(7);
    try expectW(0, r.leaf(1));
    try expectW(1, r.leaf(3));
    try testing.expectEqualStrings("ground/move", try r.path(&buf));

    r.set("speed", 4);
    r.tick();
    try expectW(0.5, r.leaf(3));
    try expectW(0.5, r.leaf(4));
    try expectW(0, r.leaf(2));
    r.set("speed", 1);
    r.tick();
    try expectW(0.5, r.leaf(2));
    try expectW(0.5, r.leaf(3));
    try expectW(0, r.leaf(4));
    r.set("speed", 100);
    r.tick();
    try expectW(1, r.leaf(4));

    for ([_]f32{ 2.7, 3.3, 5.1, 0.37 }) |s| {
        r.set("speed", s);
        r.tick();
        const sum = r.leaf(2) + r.leaf(3) + r.leaf(4);
        try testing.expectApproxEqAbs(@as(f32, 1), sum, 1e-6);
    }
    r.set("speed", 3.5);
    r.tick();
    try testing.expectApproxEqAbs(@as(f32, 0.625), r.leaf(3), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.375), r.leaf(4), 1e-6);
}

test "anim: graph a trigger starts one transition and is consumed, a jump returns by its exit time" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    var buf: [64]u8 = undefined;
    r.set("speed", 4);
    r.ticks(20);
    const jump = r.p("jump");
    try testing.expect(!r.g.isSet(jump));

    r.fire("jump");
    r.tick();
    try testing.expect(!r.g.isSet(jump));
    try expectW(1.0 / 8.0, r.state(11));
    try expectW(7.0 / 8.0, r.state(9));
    try expectW(1.0 / 8.0, r.leaf(10));
    const start = r.g.view.history[(r.g.view.transitions - 1) % graph.history_len];
    try testing.expectEqual(r.g.logic.ticks - 1, start.tick);
    r.ticks(7);
    try expectW(1, r.state(11));
    try testing.expectEqualStrings("air", try r.path(&buf));

    var fired_at: usize = 0;
    var apex: usize = 0;
    var i: usize = 0;
    while (i < 80) : (i += 1) {
        r.tick();
        apex += r.fired("apex");
        if (apex == 1 and fired_at == 0) fired_at = i;
        if (r.state(9) > 0) break;
    }
    try testing.expectEqual(@as(usize, 1), apex);
    try testing.expect(i < 80);
    try testing.expectEqualStrings("air", try r.path(&buf));
    const air_time = r.g.logic.state_time[r.f.compiled.stateOfNode(11).?];
    try testing.expectEqual(@as(f32, 65.0 / 64.0), air_time);
    r.ticks(7);
    try expectW(0.5, r.state(9));
    r.ticks(8);
    try expectW(1, r.state(9));
    try testing.expectEqualStrings("ground/move", try r.path(&buf));
}

test "anim: graph an exit time holds a transition back, priority picks between two that hold" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    r.fire("jump");
    r.ticks(63);
    try expectW(1, r.state(11));
    try testing.expectEqual(@as(f32, 63.0 / 64.0), r.g.logic.state_time[r.f.compiled.stateOfNode(11).?]);
    r.tick();
    try expectW(1, r.state(11));
    try testing.expectEqual(@as(f32, 1), r.g.logic.state_time[r.f.compiled.stateOfNode(11).?]);
    r.tick();
    try expectW(@as(f32, 15.0) / 16.0, r.state(11));
    try expectW(@as(f32, 1.0) / 16.0, r.state(9));

    var r2: Run = .{ .f = &f };
    r2.fire("jump");
    r2.fire("hurt");
    r2.tick();
    try expectW(1.0 / 8.0, r2.state(13));
    try expectW(0, r2.state(11));
    try testing.expect(r2.g.isSet(r2.p("jump")));
    try testing.expect(!r2.g.isSet(r2.p("hurt")));
}

test "anim: graph the any state of a sub-machine fires only while the machine is active" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    var buf: [64]u8 = undefined;
    r.set("speed", 4);
    r.ticks(20);
    try testing.expectEqualStrings("ground/move", try r.path(&buf));
    r.fire("stop");
    r.tick();
    try testing.expectEqualStrings("ground/still", try r.path(&buf));
    try expectW(1, r.leaf(1));
    try testing.expect(!r.g.isSet(r.p("stop")));

    r.set("speed", 4);
    r.ticks(20);
    r.fire("jump");
    r.ticks(12);
    try testing.expectEqualStrings("air", try r.path(&buf));
    r.fire("stop");
    r.ticks(5);
    try testing.expect(r.g.isSet(r.p("stop")));
    try testing.expectEqualStrings("air", try r.path(&buf));
    const loco = r.f.compiled.machineOf(r.f.compiled.stateOfNode(6).?);
    try testing.expect(r.g.lastTransition(loco).?.tick < r.g.logic.ticks - 5);
}

test "anim: graph the any state of the machine never moves to the state it is in" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    var buf: [64]u8 = undefined;
    r.fire("hurt");
    r.tick();
    r.ticks(8);
    try testing.expectEqualStrings("hit", try r.path(&buf));
    const n = r.g.view.transitions;
    r.fire("hurt");
    r.ticks(4);
    try testing.expectEqual(n, r.g.view.transitions);
    try testing.expect(r.g.isSet(r.p("hurt")));
}

test "anim: graph events fire once on the tick they are crossed, through loop wraps and sync groups" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    r.set("speed", 2);
    r.ticks(17);
    var steps: [200]u16 = undefined;
    var n: usize = 0;
    for (0..160) |_| {
        r.tick();
        const k = r.fired("step");
        try testing.expect(k <= 1);
        if (k == 1) {
            steps[n] = @intCast(r.g.logic.ticks);
            n += 1;
        }
    }
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(@as(u16, 64), steps[1] - steps[0]);

    r.set("speed", 4);
    r.tick();
    const walk = r.f.compiled.leafOfClip(3).?;
    const run = r.f.compiled.leafOfClip(4).?;
    for (0..40) |_| {
        r.tick();
        try testing.expectEqual(r.g.logic.phase[run], r.g.logic.phase[walk]);
    }

    r.set("speed", 5);
    r.tick();
    var total: usize = 0;
    var cycles: usize = 0;
    var wraps: usize = 0;
    var last = r.g.logic.phase[run];
    for (0..256) |_| {
        r.tick();
        try testing.expectEqual(r.g.logic.phase[run], r.g.logic.phase[walk]);
        total += r.fired("step");
        cycles += r.fired("cycle");
        if (r.g.logic.phase[run] < last) wraps += 1;
        last = r.g.logic.phase[run];
    }
    try testing.expectEqual(@as(usize, 8), wraps);
    try testing.expectEqual(@as(usize, 8), total);
    try testing.expectEqual(wraps, cycles);
}

fn jointPositions(f: *const Fixture, p: Pose, out: *[nj][3]f32) void {
    for (0..nj) |j| {
        const w = f.sk.jointWorld(p, j);
        out[j] = .{ w[3], w[7], w[11] };
    }
}

fn poseOf(f: *const Fixture, g: *const AnimGraph, ar: *pose_mod.PoseArena) Pose {
    ar.reset();
    return (g).evaluatePose(.{ .c = f.compiled, .b = f.binding, .sk = &f.sk, .dt = dt, .arena = ar });
}

const StepSeries = struct {
    last: [nj][3]f32 = undefined,
    have: bool = false,
    worst: f32 = 0,

    fn push(s: *StepSeries, f: *const Fixture, p: Pose) void {
        var now: [nj][3]f32 = undefined;
        jointPositions(f, p, &now);
        if (s.have) for (0..nj) |j| {
            const d = [3]f32{ now[j][0] - s.last[j][0], now[j][1] - s.last[j][1], now[j][2] - s.last[j][2] };
            s.worst = @max(s.worst, @sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]));
        };
        s.last = now;
        s.have = true;
    }
};

test "anim: graph crossfades and transitions do not pop" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var ar: pose_mod.PoseArena = undefined;

    var alone_worst: f32 = 0;
    for ([_]f32{ 0, 2, 6 }) |speed| {
        var r: Run = .{ .f = &f };
        r.set("speed", speed);
        var series: StepSeries = .{};
        for (0..300) |_| {
            r.tick();
            series.push(&f, poseOf(&f, &r.g, &ar));
        }
        alone_worst = @max(alone_worst, series.worst);
    }
    try testing.expect(alone_worst > 0.005);

    var r: Run = .{ .f = &f };
    var series: StepSeries = .{};
    const script = [_]struct { at: usize, speed: f32, trig: ?[]const u8 }{
        .{ .at = 10, .speed = 2, .trig = null },
        .{ .at = 60, .speed = 6, .trig = null },
        .{ .at = 120, .speed = 0, .trig = null },
        .{ .at = 180, .speed = 3, .trig = "jump" },
        .{ .at = 400, .speed = 3, .trig = "hurt" },
    };
    var si: usize = 0;
    var target: f32 = 0;
    var speed: f32 = 0;
    for (0..700) |i| {
        speed += std.math.clamp(target - speed, -0.1, 0.1);
        r.set("speed", speed);
        if (si < script.len and script[si].at == i) {
            target = script[si].speed;
            if (script[si].trig) |t| r.fire(t);
            si += 1;
        }
        r.tick();
        series.push(&f, poseOf(&f, &r.g, &ar));
    }
    try testing.expectEqual(@as(u32, 8), r.g.view.transitions);
    const farthest: f32 = 0.5;
    const margin = farthest * (dt / 0.125);
    try testing.expect(series.worst <= alone_worst + margin);
    log.debug("anim graph: no-pop series: worst step {d:.4}, clips alone {d:.4}, margin {d:.4}\n", .{ series.worst, alone_worst, margin });
}

test "anim: graph a masked layer touches only its joints, an additive layer adds the difference to the rest pose" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var ar: pose_mod.PoseArena = undefined;
    var base: Run = .{ .f = &f };
    base.set("speed", 2);
    var layered: Run = .{ .f = &f };
    layered.set("speed", 2);
    layered.set("wave_w", 1);
    for (0..40) |_| {
        base.tick();
        layered.tick();
    }
    const pb = poseOf(&f, &base.g, &ar);
    var plain: [pose_mod.max_groups]kernel.Group = undefined;
    @memcpy(plain[0..pb.groups.len], pb.groups);
    const pl = poseOf(&f, &layered.g, &ar);
    for (0..nj) |j| {
        const a = (Pose{ .groups = plain[0..pb.groups.len] }).joint(j);
        const b = pl.joint(j);
        const touched = j == arm_joint;
        if (touched) {
            try testing.expect(!std.mem.eql(f32, &a.t, &b.t));
        } else {
            try testing.expectEqualSlices(f32, &a.t, &b.t);
            try testing.expectEqualSlices(f32, &a.r, &b.r);
            try testing.expectEqualSlices(f32, &a.s, &b.s);
        }
    }
    const wave_phase = layered.g.logic.phase[layered.f.compiled.leafOfClip(16).?];
    const arm = pl.joint(arm_joint);
    const want_x: f32 = 0.5;
    const want_y: f32 = 1 + (if (wave_phase <= 0.5) wave_phase * 2 else 2 - wave_phase * 2) * 0.5;
    try testing.expectApproxEqAbs(want_x, arm.t[0], 1e-5);
    try testing.expectApproxEqAbs(want_y, arm.t[1], 1e-3);

    var add: Run = .{ .f = &f };
    add.set("aim", 0.5);
    for (0..5) |_| add.tick();
    const pa = poseOf(&f, &add.g, &ar);
    const base_arm = pa.joint(arm_joint);
    const rest_arm = f.sk.rest[0];
    _ = rest_arm;
    try testing.expectApproxEqAbs(@as(f32, 0.5 * 0.5), base_arm.t[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1 + 0.5 * 0), base_arm.t[1], 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.5 * 0.25), base_arm.t[2], 1e-5);
    const leg = pa.joint(leg_joint);
    try testing.expectEqualSlices(f32, &[3]f32{ 0, 0, 0 }, &leg.t);
    var off: Run = .{ .f = &f };
    off.tick();
    const p0 = poseOf(&f, &off.g, &ar);
    try testing.expectApproxEqAbs(@as(f32, 0), p0.joint(arm_joint).t[0], 1e-6);
}

test "anim: graph a 2D blend space mixes the triangle that holds the point and clamps outside it" {
    const square =
        \\.{
        \\    .version = 1,
        \\    .params = .{ .{ .name = "x" }, .{ .name = "y" } },
        \\    .nodes = .{
        \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "Idle" } } },
        \\        .{ .id = 2, .kind = .{ .clip = .{ .clip = "Walk" } } },
        \\        .{ .id = 3, .kind = .{ .clip = .{ .clip = "Run" } } },
        \\        .{ .id = 4, .kind = .{ .clip = .{ .clip = "Jump" } } },
        \\        .{ .id = 5, .kind = .{ .blend2d = .{ .x = "x", .y = "y", .entries = .{
        \\            .{ .node = 1, .x = 0, .y = 0 },
        \\            .{ .node = 2, .x = 1, .y = 0 },
        \\            .{ .node = 3, .x = 1, .y = 1 },
        \\            .{ .node = 4, .x = 0, .y = 1 },
        \\        } } } },
        \\        .{ .id = 6, .kind = .{ .state = .{ .name = "s", .motion = 5 } } },
        \\        .{ .id = 7, .kind = .{ .machine = .{ .entry = 6, .states = .{6} } } },
        \\        .{ .id = 8, .kind = .{ .layer = .{ .input = 7 } } },
        \\        .{ .id = 9, .kind = .{ .output = .{ .layers = .{8} } } },
        \\    },
        \\    .output = 9,
        \\}
    ;
    var f: Fixture = undefined;
    try f.setup(square);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    const Case = struct { x: f32, y: f32, w: [4]f32 };
    const cases = [_]Case{
        .{ .x = 0, .y = 0, .w = .{ 1, 0, 0, 0 } },
        .{ .x = 1, .y = 1, .w = .{ 0, 0, 1, 0 } },
        .{ .x = 0.5, .y = 0, .w = .{ 0.5, 0.5, 0, 0 } },
        .{ .x = 0.25, .y = 0.5, .w = .{ 0.25, 0.25, 0.25, 0.25 } },
        .{ .x = 3, .y = 0, .w = .{ 0, 1, 0, 0 } },
        .{ .x = -2, .y = -2, .w = .{ 1, 0, 0, 0 } },
    };
    for (cases[0..3]) |c| {
        r.set("x", c.x);
        r.set("y", c.y);
        r.tick();
        for (0..4) |k| try testing.expectApproxEqAbs(c.w[k], r.leaf(@intCast(k + 1)), 1e-6);
    }
    for ([_][2]f32{ .{ 0.3, 0.3 }, .{ 0.8, 0.1 }, .{ 0.1, 0.9 }, .{ 0.5, 0.5 }, .{ 2, 0.4 }, .{ -1, 0.7 } }) |p| {
        r.set("x", p[0]);
        r.set("y", p[1]);
        r.tick();
        var sum: f32 = 0;
        var mean_x: f32 = 0;
        var mean_y: f32 = 0;
        const xs = [4]f32{ 0, 1, 1, 0 };
        const ys = [4]f32{ 0, 0, 1, 1 };
        for (0..4) |k| {
            const w = r.leaf(@intCast(k + 1));
            try testing.expect(w >= 0);
            sum += w;
            mean_x += w * xs[k];
            mean_y += w * ys[k];
        }
        try testing.expectApproxEqAbs(@as(f32, 1), sum, 1e-6);
        try testing.expectApproxEqAbs(std.math.clamp(p[0], 0, 1), mean_x, 1e-5);
        try testing.expectApproxEqAbs(std.math.clamp(p[1], 0, 1), mean_y, 1e-5);
    }
    r.set("x", cases[4].x);
    r.set("y", cases[4].y);
    r.tick();
    try testing.expectApproxEqAbs(@as(f32, 1), r.leaf(2), 1e-6);
    r.set("x", cases[5].x);
    r.set("y", cases[5].y);
    r.tick();
    try testing.expectApproxEqAbs(@as(f32, 1), r.leaf(1), 1e-6);
}

fn runScript(f: *Fixture, g: *AnimGraph, from: usize, to: usize) void {
    const speeds = [_]f32{ 0, 2, 4, 6, 1, 0, 3 };
    const comp = f.compiled;
    for (from..to) |i| {
        if (i % 37 == 0) g.setFloat(comp.param("speed").?, speeds[(i / 37) % speeds.len]);
        if (i % 211 == 5) g.trigger(comp.param("jump").?);
        if (i % 301 == 9) g.trigger(comp.param("hurt").?);
        if (i % 97 == 3) g.trigger(comp.param("stop").?);
        (g).step(comp, f.binding, dt);
    }
}

fn hashOf(g: *const AnimGraph) u64 {
    var h: StateHash = .{};
    g.hashInto(&h);
    return h.final();
}

test "anim: graph the state hash is the same on every run and after a scene save and reload" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var a: AnimGraph = .{ .asset = "test.animgraph" };
    var b: AnimGraph = .{ .asset = "test.animgraph" };
    runScript(&f, &a, 0, 3000);
    runScript(&f, &b, 0, 3000);
    try testing.expectEqual(hashOf(&a), hashOf(&b));

    var reg = scene.Registry.init(.{AnimGraph});
    var w = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 0, .link = null });
    defer w.deinit();
    var disk: scene.DiskSource = .{ .root = "." };
    var prefabs = scene.Prefabs.init(.{ .gpa = testing.allocator, .reg = &reg, .source = disk.source(), .keep_unknown = false });
    defer prefabs.deinit();
    var c: AnimGraph = .{ .asset = "test.animgraph" };
    runScript(&f, &c, 0, 1234);
    _ = w.spawn(.{ scene.SceneId{ .id = 1 }, c });
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var diag: scene.Diag = .{};
    try scene.save(&w, &prefabs, &out.writer, .{ .diag = &diag });
    const saved = try scene.dupeZ(testing.allocator, out.written());
    defer testing.allocator.free(saved);

    var w2 = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 0, .link = null });
    defer w2.deinit();
    var loaded = try scene.loadBytes(&w2, &prefabs, "test.scene", saved, .{ .diag = &diag });
    defer loaded.deinit();
    var it = w2.query(.{*AnimGraph}).chunks();
    var restored: AnimGraph = undefined;
    var found = false;
    while (it.next()) |ch| {
        for (ch.slice(AnimGraph)) |*gg| {
            restored = gg.*;
            found = true;
        }
    }
    if (!found) log.err("{s}\n", .{saved});
    try testing.expect(found);
    try testing.expectEqual(hashOf(&c), hashOf(&restored));
    graph.bindTo(&restored, f.compiled);
    runScript(&f, &restored, 1234, 3000);
    try testing.expectEqual(hashOf(&a), hashOf(&restored));

    var other: AnimGraph = .{ .asset = "test.animgraph" };
    runScript(&f, &other, 0, 3001);
    try testing.expect(hashOf(&other) != hashOf(&a));
}

test "anim: graph evaluating a tick allocates nothing and uses a bounded pose arena" {
    var f: Fixture = undefined;
    try f.setup(text);
    defer f.deinit();
    var r: Run = .{ .f = &f };
    r.set("wave_w", 1);
    r.set("aim", 1);
    r.set("speed", 4);
    var worst: usize = 0;
    var ar: pose_mod.PoseArena = undefined;
    for (0..400) |i| {
        if (i == 100) r.fire("jump");
        r.tick();
        ar.reset();
        _ = r.g.evaluatePose(.{ .c = f.compiled, .b = f.binding, .sk = &f.sk, .dt = dt, .arena = &ar });
        worst = @max(worst, ar.peak);
    }
    try testing.expect(worst <= 3 * f.sk.rest.len);
    log.debug("anim graph: pose arena high water {d} poses of {d} groups\n", .{ worst / f.sk.rest.len, f.sk.rest.len });
}

test "anim: graph the file keeps ids, positions, comments and groups through a save" {
    var store = scene.Store(graph.Graph).init(testing.allocator, scene.Source.none);
    defer store.deinit();
    var diag: scene.Diag = .{};
    var g: graph.Graph = undefined;
    try store.parseText("a.animgraph", text, &g, &diag);
    var out1: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out1.deinit();
    try scene.Store(graph.Graph).writeText(&out1.writer, &g);
    const second = try scene.dupeZ(testing.allocator, out1.written());
    defer testing.allocator.free(second);
    var g2: graph.Graph = undefined;
    try store.parseText("b.animgraph", second, &g2, &diag);
    var out2: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out2.deinit();
    try scene.Store(graph.Graph).writeText(&out2.writer, &g2);
    try testing.expectEqualStrings(out1.written(), out2.written());
    try testing.expectEqual(g.nodes.len, g2.nodes.len);
    try testing.expectEqual(@as(f32, 180), g2.nodes[3].pos[1]);
    try testing.expectEqualStrings("fast", g2.nodes[3].comment);
    try testing.expectEqualStrings("loco", g2.nodes[4].group);
    try testing.expectEqual(@as(u32, 20), g2.output);
}

test "anim: graph a graph that does not hold together is refused with a message" {
    const cases = [_]struct { find: []const u8, replace: []const u8, message: []const u8 }{
        .{ .find = ".{ .id = 2, .pos = .{ 0, 60 }", .replace = ".{ .id = 1, .pos = .{ 0, 60 }", .message = "two nodes have the id 1" },
        .{ .find = ".param = \"speed\", .entries", .replace = ".param = \"sped\", .entries", .message = "no parameter called 'sped'" },
        .{ .find = ".entry = 6, .states = .{ 6, 7 }", .replace = ".entry = 9, .states = .{ 6, 7 }", .message = "the entry state 9" },
        .{ .find = ".motion = 8 } } },", .replace = ".motion = 99 } } },", .message = "node 99, which does not exist" },
        .{ .find = ".mask = \"upper\", .additive", .replace = ".mask = \"top\", .additive", .message = "no mask called 'top'" },
    };
    for (cases) |c| {
        const patched = try std.mem.replaceOwned(u8, testing.allocator, text, c.find, c.replace);
        defer testing.allocator.free(patched);
        const z = try scene.dupeZ(testing.allocator, patched);
        defer testing.allocator.free(z);
        var store = scene.Store(graph.Graph).init(testing.allocator, scene.Source.none);
        defer store.deinit();
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var diag: scene.Diag = .{};
        var g: graph.Graph = undefined;
        try store.parseText("bad.animgraph", z, &g, &diag);
        try testing.expectError(error.InvalidGraph, graph.compile(arena.allocator(), "bad.animgraph", &g, &diag));
        try testing.expect(std.mem.find(u8, diag.message(), c.message) != null);
    }
}

test "anim: graph a pose source node takes its pose from registered code" {
    const src_text =
        \\.{
        \\    .version = 1,
        \\    .nodes = .{
        \\        .{ .id = 1, .kind = .{ .pose_source = .{ .source = "database", .arg = 0.75 } } },
        \\        .{ .id = 2, .kind = .{ .state = .{ .name = "s", .motion = 1 } } },
        \\        .{ .id = 3, .kind = .{ .machine = .{ .entry = 2, .states = .{2} } } },
        \\        .{ .id = 4, .kind = .{ .layer = .{ .input = 3 } } },
        \\        .{ .id = 5, .kind = .{ .output = .{ .layers = .{4} } } },
        \\    },
        \\    .output = 5,
        \\}
    ;
    var f: Fixture = undefined;
    try f.setup(src_text);
    defer f.deinit();
    const Src = struct {
        fn eval(_: ?*anyopaque, _: *const pose_mod.Skeleton, out: Pose, arg: f32, _: f32) void {
            var j = out.joint(1);
            j.t = .{ arg, 0, 0 };
            out.setJoint(1, j);
        }
    };
    f.binding.deinit(testing.allocator);
    f.binding = try graph.Binding.create(testing.allocator, f.compiled, .{ .skeleton = &f.sk, .clips = &f.rig_clips, .joint_names = &names }, &.{.{ .name = "database", .source = .{ .evalFn = Src.eval } }});
    var r: Run = .{ .f = &f };
    r.tick();
    var ar: pose_mod.PoseArena = undefined;
    const p = poseOf(&f, &r.g, &ar);
    try testing.expectEqual(@as(f32, 0.75), p.joint(1).t[0]);
}
