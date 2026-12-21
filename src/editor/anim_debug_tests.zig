const std = @import("std");
const scene = @import("../scene/scene.zig");
const graph = @import("../anim/graph.zig");
const debug = @import("anim_debug.zig");

const testing = std.testing;
const AnimGraph = graph.AnimGraph;

const text =
    \\.{
    \\    .version = 1,
    \\    .params = .{
    \\        .{ .name = "speed" },
    \\        .{ .name = "jump", .kind = .trigger },
    \\    },
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "Idle" } } },
    \\        .{ .id = 2, .kind = .{ .clip = .{ .clip = "Run" } } },
    \\        .{ .id = 3, .kind = .{ .blend1d = .{ .param = "speed", .entries = .{ .{ .node = 1, .at = 0 }, .{ .node = 2, .at = 4 } } } } },
    \\        .{ .id = 4, .kind = .{ .state = .{ .name = "ground", .motion = 3 } } },
    \\        .{ .id = 5, .kind = .{ .clip = .{ .clip = "Jump", .loop = false } } },
    \\        .{ .id = 6, .kind = .{ .state = .{ .name = "air", .motion = 5 } } },
    \\        .{ .id = 7, .kind = .{ .machine = .{ .entry = 4, .states = .{ 4, 6 }, .transitions = .{
    \\            .{ .from = 4, .to = 6, .duration = 0.25, .conditions = .{.{ .param = "jump", .op = .fired }} },
    \\        } } } },
    \\        .{ .id = 8, .kind = .{ .layer = .{ .input = 7 } } },
    \\        .{ .id = 9, .kind = .{ .output = .{ .layers = .{8} } } },
    \\    },
    \\    .output = 9,
    \\}
;

const layered =
    \\.{
    \\    .version = 1,
    \\    .params = .{
    \\        .{ .name = "level", .kind = .int },
    \\        .{ .name = "wave", .kind = .trigger },
    \\    },
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "Idle" } } },
    \\        .{ .id = 2, .kind = .{ .clip = .{ .clip = "Run" } } },
    \\        .{ .id = 3, .kind = .{ .state = .{ .name = "calm", .motion = 1 } } },
    \\        .{ .id = 4, .kind = .{ .state = .{ .name = "busy", .motion = 2 } } },
    \\        .{ .id = 5, .kind = .{ .machine = .{ .entry = 3, .states = .{ 3, 4 }, .transitions = .{
    \\            .{ .from = 3, .to = 4, .duration = 0.1, .conditions = .{.{ .param = "level", .op = .gt, .value = 2 }} },
    \\        } } } },
    \\        .{ .id = 6, .kind = .{ .layer = .{ .input = 5 } } },
    \\        .{ .id = 7, .kind = .{ .clip = .{ .clip = "Jump", .loop = false } } },
    \\        .{ .id = 8, .kind = .{ .clip = .{ .clip = "Run" } } },
    \\        .{ .id = 9, .kind = .{ .state = .{ .name = "rest", .motion = 7 } } },
    \\        .{ .id = 10, .kind = .{ .state = .{ .name = "gesture", .motion = 8 } } },
    \\        .{ .id = 11, .kind = .{ .machine = .{ .entry = 9, .states = .{ 9, 10 }, .transitions = .{
    \\            .{ .from = 9, .to = 10, .duration = 0.1, .conditions = .{.{ .param = "wave", .op = .fired }} },
    \\        } } } },
    \\        .{ .id = 12, .kind = .{ .layer = .{ .input = 11 } } },
    \\        .{ .id = 13, .kind = .{ .output = .{ .layers = .{ 6, 12 } } } },
    \\    },
    \\    .output = 13,
    \\}
;

const dt = debug.tick_seconds;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    store: scene.Store(graph.Graph),
    value: graph.Graph,
    compiled: *const graph.Compiled,
    binding: *graph.Binding,

    fn setup(f: *Fixture, source: [:0]const u8, name: []const u8) !void {
        f.arena = .init(testing.allocator);
        f.store = scene.Store(graph.Graph).init(testing.allocator, scene.Source.none);
        var diag: scene.Diag = .{};
        try f.store.parseText(name, source, &f.value, &diag);
        f.compiled = try graph.compile(f.arena.allocator(), name, &f.value, &diag);
        f.binding = try graph.Binding.fromDurations(testing.allocator, f.compiled, &.{
            .{ .name = "Idle", .duration = 2 },
            .{ .name = "Run", .duration = 0.5 },
            .{ .name = "Jump", .duration = 1 },
        });
    }

    fn deinit(f: *Fixture) void {
        f.binding.deinit(testing.allocator);
        f.store.deinit();
        f.arena.deinit();
    }
};

fn param(f: *const Fixture, g: *AnimGraph, name: []const u8, v: f32) void {
    for (f.compiled.params, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) debug.setParam(g, f.compiled, i, v);
}

fn row(s: *const debug.Snapshot, name: []const u8) debug.ClipRow {
    for (s.clips[0..s.clip_n]) |c| if (std.mem.eql(u8, c.name, name)) return c;
    unreachable;
}

fn key(f: *const Fixture, reloads: u32) debug.Key {
    return .{ .sid = 4, .entity = 1, .reloads = reloads, .tab = 0, .compiled = f.compiled };
}

test "editor: the animation graph panel shows the state path, weights, parameters and transition history of a graph" {
    var f: Fixture = undefined;
    try f.setup(text, "dbg.animgraph");
    defer f.deinit();
    var g: AnimGraph = .{ .asset = "dbg.animgraph" };
    param(&f, &g, "speed", 2);
    for (0..10) |_| graph.step(&g, f.compiled, f.binding, dt);

    var s = debug.read(&g, f.compiled);
    try testing.expectEqualStrings("ground", s.statePath());
    try testing.expectEqual(@as(u32, 10), s.ticks);
    try testing.expectEqual(@as(usize, 1), s.machine_n);
    try testing.expectEqualStrings("root", s.machines[0].name);
    try testing.expectEqualStrings("ground", s.machines[0].state);
    try testing.expectEqualStrings("", s.machines[0].next);
    try testing.expectEqual(@as(f32, 0.5), row(&s, "Idle").weight);
    try testing.expectEqual(@as(f32, 0.5), row(&s, "Run").weight);
    try testing.expectEqual(@as(f32, 0), row(&s, "Jump").weight);
    try testing.expectEqualStrings("speed", s.params[0].name);
    try testing.expectEqual(@as(f32, 2), s.params[0].value);
    try testing.expectEqual(@as(usize, 0), s.history_n);

    param(&f, &g, "jump", 1);
    for (0..8) |_| graph.step(&g, f.compiled, f.binding, dt);
    s = debug.read(&g, f.compiled);
    const p: f32 = 8 * dt / 0.25;
    try testing.expectEqualStrings("air", s.statePath());
    try testing.expectEqualStrings("ground", s.machines[0].state);
    try testing.expectEqualStrings("air", s.machines[0].next);
    try testing.expectApproxEqAbs(p, s.machines[0].progress, 1e-5);
    try testing.expectApproxEqAbs(p, row(&s, "Jump").weight, 1e-5);
    try testing.expectApproxEqAbs((1 - p) * 0.5, row(&s, "Idle").weight, 1e-5);
    try testing.expectEqual(@as(f32, 0), s.params[1].value);
    try testing.expectEqual(@as(usize, 1), s.history_n);
    try testing.expectEqual(@as(u32, 10), s.history[0].tick);
    try testing.expectEqualStrings("root", s.history[0].machine);
    try testing.expectEqualStrings("ground", s.history[0].from);
    try testing.expectEqualStrings("air", s.history[0].to);

    debug.setParam(&g, f.compiled, 0, 4);
    s = debug.read(&g, f.compiled);
    try testing.expectEqual(@as(f32, 4), s.params[0].value);
    graph.step(&g, f.compiled, f.binding, dt);
    s = debug.read(&g, f.compiled);
    const p2: f32 = 9 * dt / 0.25;
    try testing.expectApproxEqAbs((1 - p2) * 1.0, row(&s, "Run").weight, 1e-5);
    try testing.expectEqual(@as(f32, 0), row(&s, "Idle").weight);
    try testing.expectApproxEqAbs(p2, s.machines[0].progress, 1e-5);
}

test "editor: a machine on a second layer is named by its layer and its history says so" {
    var f: Fixture = undefined;
    try f.setup(layered, "layered.animgraph");
    defer f.deinit();
    var g: AnimGraph = .{ .asset = "layered.animgraph" };
    for (0..3) |_| graph.step(&g, f.compiled, f.binding, dt);
    var s = debug.read(&g, f.compiled);
    try testing.expectEqual(@as(usize, 2), s.machine_n);
    try testing.expectEqualStrings("root", s.machines[0].name);
    try testing.expectEqualStrings("calm", s.machines[0].state);
    try testing.expectEqualStrings("layer 1", s.machines[1].name);
    try testing.expectEqualStrings("rest", s.machines[1].state);

    param(&f, &g, "wave", 1);
    for (0..3) |_| graph.step(&g, f.compiled, f.binding, dt);
    s = debug.read(&g, f.compiled);
    try testing.expectEqual(@as(usize, 1), s.history_n);
    try testing.expectEqualStrings("layer 1", s.history[0].machine);
    try testing.expectEqualStrings("rest", s.history[0].from);
    try testing.expectEqualStrings("gesture", s.history[0].to);
}

test "editor: scrubbing the preview replays the saved state and never changes the scene" {
    var f: Fixture = undefined;
    try f.setup(text, "dbg.animgraph");
    defer f.deinit();
    var saved: AnimGraph = .{ .asset = "dbg.animgraph" };
    param(&f, &saved, "speed", 4);
    for (0..5) |_| graph.step(&saved, f.compiled, f.binding, dt);
    const before = saved;

    var p: debug.Preview = .{};
    p.seek(&saved, f.compiled, f.binding, 0);
    var s = debug.read(&p.sim, f.compiled);
    try testing.expectEqualStrings("ground", s.statePath());
    try testing.expectEqual(@as(f32, 1), row(&s, "Run").weight);

    p.set[1] = 1;
    p.seek(&saved, f.compiled, f.binding, 8 * dt);
    s = debug.read(&p.sim, f.compiled);
    try testing.expectEqualStrings("ground", s.machines[0].state);
    try testing.expectEqualStrings("air", s.machines[0].next);
    try testing.expectApproxEqAbs(@as(f32, 8 * dt / 0.25), s.machines[0].progress, 1e-4);
    try testing.expectEqual(@as(usize, 1), s.history_n);

    p.seek(&saved, f.compiled, f.binding, 0.5);
    s = debug.read(&p.sim, f.compiled);
    try testing.expectEqualStrings("air", s.statePath());
    try testing.expectEqual(@as(f32, 1), row(&s, "Jump").weight);
    const again = debug.read(&p.sim, f.compiled);
    p.seek(&saved, f.compiled, f.binding, 0.5);
    const replay = debug.read(&p.sim, f.compiled);
    try testing.expectEqual(again.history[0].tick, replay.history[0].tick);
    try testing.expectEqual(row(&again, "Jump").phase, row(&replay, "Jump").phase);

    try testing.expectEqualSlices(u8, std.mem.asBytes(&before.logic), std.mem.asBytes(&saved.logic));
    try testing.expectEqual(@as(u32, 0), saved.view.transitions);
}

test "editor: a preview of a scene saved with another version of the graph starts from the graph's defaults and leaves the scene alone" {
    var f: Fixture = undefined;
    try f.setup(text, "dbg.animgraph");
    defer f.deinit();
    var saved: AnimGraph = .{ .asset = "dbg.animgraph" };
    saved.logic.started = true;
    saved.logic.ticks = 7;
    saved.logic.params[0] = 3;
    saved.sig = .{ 1, 2 };
    const before = saved;

    var p: debug.Preview = .{};
    const shown = p.show(key(&f, 0), &saved, f.binding);
    const s = debug.read(shown, f.compiled);
    try testing.expectEqual(@as(f32, 0), s.params[0].value);
    try testing.expect(s.ticks < 2);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&before.sig), std.mem.asBytes(&saved.sig));
    try testing.expectEqual(before.logic.ticks, saved.logic.ticks);
    try testing.expectEqual(before.logic.params[0], saved.logic.params[0]);
    try testing.expect(saved.logic.started);
}

test "editor: the preview starts again when the compiled graph, the world or the entity changes" {
    var a: Fixture = undefined;
    try a.setup(text, "dbg.animgraph");
    defer a.deinit();
    var b: Fixture = undefined;
    try b.setup(layered, "layered.animgraph");
    defer b.deinit();
    var saved: AnimGraph = .{ .asset = "dbg.animgraph" };

    var p: debug.Preview = .{};
    _ = p.show(key(&a, 0), &saved, a.binding);
    p.set[1] = 1;
    p.set[graph.max_params - 1] = 1;
    p.time = 0.5;
    _ = p.show(key(&a, 0), &saved, a.binding);
    try testing.expectEqual(@as(usize, 2), p.overridden());

    var other: AnimGraph = .{ .asset = "layered.animgraph" };
    const shown = p.show(key(&b, 0), &other, b.binding);
    try testing.expectEqual(@as(usize, 0), p.overridden());
    try testing.expectEqual(@as(f32, 0), p.time);
    const s = debug.read(shown, b.compiled);
    try testing.expectEqual(@as(usize, 2), s.param_n);
    try testing.expectEqual(@as(f32, 0), s.params[1].value);

    p.set[0] = 5;
    _ = p.show(key(&b, 1), &other, b.binding);
    try testing.expectEqual(@as(usize, 0), p.overridden());

    p.set[0] = 5;
    var k = key(&b, 1);
    k.entity = 2;
    _ = p.show(k, &other, b.binding);
    try testing.expectEqual(@as(usize, 0), p.overridden());

    p.set[0] = 5;
    k.tab = 1;
    _ = p.show(k, &other, b.binding);
    try testing.expectEqual(@as(usize, 0), p.overridden());
}

test "editor: the preview replays only when its time, parameters, saved state or binding change" {
    var f: Fixture = undefined;
    try f.setup(text, "dbg.animgraph");
    defer f.deinit();
    var saved: AnimGraph = .{ .asset = "dbg.animgraph" };
    var p: debug.Preview = .{};
    for (0..5) |_| _ = p.show(key(&f, 0), &saved, f.binding);
    try testing.expectEqual(@as(u32, 1), p.seeks);
    p.time = 0.5;
    for (0..3) |_| _ = p.show(key(&f, 0), &saved, f.binding);
    try testing.expectEqual(@as(u32, 2), p.seeks);
    p.set[0] = 2;
    _ = p.show(key(&f, 0), &saved, f.binding);
    _ = p.show(key(&f, 0), &saved, f.binding);
    try testing.expectEqual(@as(u32, 3), p.seeks);
    saved.logic.ticks += 1;
    _ = p.show(key(&f, 0), &saved, f.binding);
    try testing.expectEqual(@as(u32, 4), p.seeks);
    p.clearParams();
    _ = p.show(key(&f, 0), &saved, f.binding);
    try testing.expectEqual(@as(u32, 5), p.seeks);
}

test "editor: a time or parameter typed out of range cannot crash the preview" {
    var f: Fixture = undefined;
    try f.setup(layered, "layered.animgraph");
    defer f.deinit();
    var saved: AnimGraph = .{ .asset = "layered.animgraph" };
    var p: debug.Preview = .{};
    const times = [_]f32{ 1e8, std.math.inf(f32), -std.math.inf(f32), std.math.nan(f32), -5, 3.4e38 };
    for (times) |t| {
        p.time = t;
        const shown = p.show(key(&f, 0), &saved, f.binding);
        try testing.expect(p.time >= 0 and p.time <= debug.max_preview_seconds);
        try testing.expect(shown.logic.ticks <= 1201);
    }
    p.time = 1e8;
    const shown = p.show(key(&f, 0), &saved, f.binding);
    try testing.expect(shown.logic.ticks >= 1199);

    const values = [_]f32{ 2147483648.0, 2147483520.0, -3e9, 3e38, -3e38, std.math.nan(f32), std.math.inf(f32), 7 };
    for (values) |v| {
        var g: AnimGraph = .{};
        debug.setParam(&g, f.compiled, 0, v);
        debug.setParam(&g, f.compiled, 1, v);
        try testing.expect(std.math.isFinite(g.logic.params[0]));
    }
    var g: AnimGraph = .{};
    debug.setParam(&g, f.compiled, 0, 2147483648.0);
    try testing.expectEqual(@as(f32, 2147483520), g.logic.params[0]);
    debug.setParam(&g, f.compiled, 0, std.math.nan(f32));
    try testing.expectEqual(@as(f32, 0), g.logic.params[0]);
    debug.setParam(&g, f.compiled, 9, 1);
}
