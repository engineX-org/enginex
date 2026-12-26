const e = @import("enginex");
const level = @import("level.zig");
const std = @import("std");

const ecs = e.ecs;
const nav2d = e.nav2d;
const Vec2 = e.math.Vec2;
const Path = nav2d.Path;
const time = e.sokol.time;

const radius: f32 = 9;
const out = e.log.out;

fn nowTicks() u64 {
    return time.now();
}

fn msSince(t0: u64) f64 {
    return time.ms(time.diff(time.now(), t0));
}

fn median(v: []f64) f64 {
    if (v.len == 0) return 0;
    std.mem.sort(f64, v, {}, std.sort.asc(f64));
    return v[v.len / 2];
}

fn percentile(v: []f64, p: f64) f64 {
    if (v.len == 0) return 0;
    std.mem.sort(f64, v, {}, std.sort.asc(f64));
    return v[@min(v.len - 1, @as(usize, @intFromFloat(p * @as(f64, @floatFromInt(v.len)))))];
}

fn mean(v: []const f64) f64 {
    if (v.len == 0) return 0;
    var s: f64 = 0;
    for (v) |x| s += x;
    return s / @as(f64, @floatFromInt(v.len));
}

fn kb(n: usize) f64 {
    return @as(f64, @floatFromInt(n)) / 1024.0;
}

const Pair = struct { a: Vec2, b: Vec2 };

const ParJob = struct {
    queries: []nav2d.Query,
    pairs: []const Pair,
    paths: []Path,

    fn run(ctx: *anyopaque, index: u32, thread: u32) void {
        const j: *ParJob = @ptrCast(@alignCast(ctx));
        j.queries[thread].findPath(j.pairs[index].a, j.pairs[index].b, &j.paths[index]);
    }
};

fn parallelHash(gpa: std.mem.Allocator, mesh: *const nav2d.Mesh, pairs: []const Pair, workers: u32) !u64 {
    var w = try ecs.World.init(.{ .gpa = gpa, .threads = workers, .draw = null });
    defer w.deinit();
    const n = w.workerCount() + 1;
    const qs = try gpa.alloc(nav2d.Query, n);
    defer gpa.free(qs);
    for (qs) |*q| q.* = try nav2d.Query.init(gpa, mesh);
    defer for (qs) |*q| q.deinit();
    const paths = try gpa.alloc(Path, pairs.len);
    defer gpa.free(paths);
    var job: ParJob = .{ .queries = qs, .pairs = pairs, .paths = paths };
    w.pool.run(@intCast(pairs.len), &job, ParJob.run);
    var h = std.hash.Wyhash.init(0);
    for (paths) |*p| p.hashInto(&h);
    return h.final();
}

fn scenario(gpa: std.mem.Allocator, name: []const u8, l: *level.Level, n_pairs: u32, n_ref: u32) !void {
    out("\n=== {s} ({d:.0}x{d:.0}, {d} obstacles, agent radius {d:.0}) ===\n", .{ name, l.width, l.height, l.obstacles.items.len, radius });
    const obs = l.obstacles.items;
    const bounds = l.bounds();
    const settings: nav2d.BakeSettings = .{ .agent_radius = radius };

    var bake_ms: [7]f64 = undefined;
    var st: nav2d.BakeStats = .{};
    var mesh: nav2d.Mesh = undefined;
    for (0..bake_ms.len) |i| {
        const t0 = nowTicks();
        const mm = try nav2d.bake(gpa, obs, bounds, settings, &st);
        bake_ms[i] = msSince(t0);
        if (i == bake_ms.len - 1) mesh = mm else {
            var tmp = mm;
            tmp.deinit();
        }
    }
    defer mesh.deinit();
    out("bake (median of {d}): {d:.2} ms; {d} outline points, {d} crossings split, {d} triangles in the triangulation, {d} walkable, {d} leaks\n", .{ bake_ms.len, median(&bake_ms), st.outline_points, st.splits, st.cdt_triangles, mesh.tris.len, st.leaks });

    var q = try nav2d.Query.init(gpa, &mesh);
    defer q.deinit();
    const blob = try mesh.save(gpa);
    defer gpa.free(blob);
    out("memory: {d:.0} KB baked ({d} verts, {d} tris, file {d:.0} KB) + {d:.0} KB per thread; bake peak {d:.0} KB\n", .{ kb(mesh.bytes()), mesh.verts.len, mesh.tris.len, kb(blob.len), kb(q.bytes()), kb(st.peak_bytes) });
    const t_load = nowTicks();
    var loaded = try nav2d.Mesh.load(gpa, blob);
    const load_ms = msSince(t_load);
    loaded.deinit();
    out("load from the file: {d:.3} ms\n", .{load_ms});

    var rng: level.Rng = .{ .s = 12345 };
    const pairs = try gpa.alloc(Pair, n_pairs);
    defer gpa.free(pairs);
    for (pairs) |*p| p.* = .{ .a = level.freePoint(l, &rng, radius + 5), .b = level.freePoint(l, &rng, radius + 5) };
    const paths = try gpa.alloc(Path, n_pairs);
    defer gpa.free(paths);
    const times = try gpa.alloc(f64, n_pairs);
    defer gpa.free(times);
    for (pairs) |pr| q.findPath(pr.a, pr.b, &paths[0]);
    var found: u32 = 0;
    var expanded: f64 = 0;
    var h = std.hash.Wyhash.init(0);
    for (pairs, 0..) |pr, i| {
        const t0 = nowTicks();
        q.findPath(pr.a, pr.b, &paths[i]);
        times[i] = msSince(t0);
        if (paths[i].status == .found) found += 1;
        expanded += @floatFromInt(paths[i].expanded);
        paths[i].hashInto(&h);
    }
    const serial = h.final();
    const sorted = try gpa.dupe(f64, times);
    defer gpa.free(sorted);
    out("query, {d} random pairs ({d} found): median {d:.4} ms, p95 {d:.4} ms, mean {d:.4} ms, triangles expanded per query {d:.0}\n", .{ n_pairs, found, median(sorted), percentile(sorted, 0.95), mean(times), expanded / @as(f64, @floatFromInt(n_pairs)) });

    var worst: usize = 0;
    for (paths, 0..) |p, k| {
        if (p.expanded > paths[worst].expanded) worst = k;
    }
    {
        var reps: [21]f64 = undefined;
        for (&reps) |*r| {
            const t0 = nowTicks();
            q.findPath(pairs[worst].a, pairs[worst].b, &paths[0]);
            r.* = msSince(t0);
        }
        const ss = q.stats;
        out("worst query ({d:.0},{d:.0}) to ({d:.0},{d:.0}): {d} triangles expanded, {d} nodes made, {d} pushed to the queue, refused: {d} dead ends, {d} too narrow, {d} dearer roots; {d:.3} ms ({d:.0} ns per expansion), path {d:.0} px for {d:.0} px as the crow flies\n", .{ pairs[worst].a.x, pairs[worst].a.y, pairs[worst].b.x, pairs[worst].b.y, paths[0].expanded, ss.made, ss.pushes, ss.dead_end, ss.narrow, ss.root_known, median(&reps), median(&reps) * 1e6 / @as(f64, @floatFromInt(paths[0].expanded)), paths[0].length(), pairs[worst].a.dist(pairs[worst].b) });
    }

    var ref = try nav2d.reference.Ref.init(gpa, obs, bounds, radius);
    defer ref.deinit();
    var ratios: std.ArrayList(f64) = .empty;
    defer ratios.deinit(gpa);
    var violation: f32 = 0;
    var i: usize = 0;
    while (i < n_pairs and ratios.items.len < n_ref) : (i += 1) {
        if (paths[i].status != .found) continue;
        const best = ref.shortest(.{ .x = pairs[i].a.x, .y = pairs[i].a.y }, .{ .x = pairs[i].b.x, .y = pairs[i].b.y }) orelse continue;
        try ratios.append(gpa, @as(f64, paths[i].length()) / best);
        var k: usize = 1;
        while (k < paths[i].len) : (k += 1) {
            const a = paths[i].corners[k - 1];
            const b = paths[i].corners[k];
            const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(a.dist(b) / 2))));
            for (0..steps + 1) |s| {
                const at = a.lerp(b, @as(f32, @floatFromInt(s)) / @as(f32, @floatFromInt(steps)));
                violation = @max(violation, radius - nav2d.geometry.minSdf(obs, at));
            }
        }
    }
    const rs = try gpa.dupe(f64, ratios.items);
    defer gpa.free(rs);
    std.mem.sort(f64, rs, {}, std.sort.asc(f64));
    out("path length / shortest any-angle path ({d} pairs): mean {d:.4} median {d:.4} p95 {d:.4} max {d:.4} min {d:.4}; worst intrusion into the radius {d:.3} px\n", .{ rs.len, mean(rs), rs[rs.len / 2], rs[@min(rs.len - 1, rs.len * 95 / 100)], rs[rs.len - 1], rs[0], violation });

    var moved = try gpa.dupe(nav2d.Obstacle, obs);
    defer gpa.free(moved);
    const pick = @min(moved.len - 1, 12);
    moved[pick] = nav2d.Obstacle.init(moved[pick].pos.add(.{ .x = 25, .y = 15 }), moved[pick].rot, moved[pick].shape);
    var rb: [7]f64 = undefined;
    for (&rb) |*r| {
        const t0 = nowTicks();
        var m2 = try nav2d.bake(gpa, moved, bounds, settings, null);
        r.* = msSince(t0);
        m2.deinit();
    }
    out("one obstacle moved: full rebake {d:.2} ms\n", .{median(&rb)});

    var m2 = try nav2d.bake(gpa, obs, bounds, settings, null);
    defer m2.deinit();
    out("search scratch after the queries: {d:.0} KB per thread (the arrays by vertex plus the room the node list and the queue grew to)\n", .{kb(q.bytes())});
    out("determinism: bake hash equal on a second run: {}", .{mesh.hash() == m2.hash()});
    const a0 = try parallelHash(gpa, &mesh, pairs, 0);
    const a4 = try parallelHash(gpa, &mesh, pairs, 4);
    const a4b = try parallelHash(gpa, &mesh, pairs, 4);
    out("; paths of all pairs, 0 workers 0x{x:0>16}, 4 workers 0x{x:0>16}, again 0x{x:0>16}; same as the serial run: {}\n", .{ a0, a4, a4b, a0 == serial and a4 == serial and a4b == serial });
}

pub fn run(gpa: std.mem.Allocator, source: e.scene.Source) !void {
    time.setup();
    const fresh = try level.Fresh.create(.{ .gpa = gpa, .source = source });
    defer fresh.destroy();
    var tm = try level.fromWorld(&fresh.world, gpa);
    defer tm.deinit(gpa);
    try scenario(gpa, "the scene", &tm, 1000, 300);
    var big = level.bigMap(gpa, 4096, 200, 4242);
    defer big.deinit(gpa);
    try scenario(gpa, "large generated map", &big, 1000, 40);
}
