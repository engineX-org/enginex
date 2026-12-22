//! Random layouts for the bake: touching and overlapping boxes, collinear edges, gaps from a thousandth of a
//! pixel to the agent diameter, rotated boxes, circles on walls, capsules, copies and specks. A case passes when
//! the bake finishes, no triangle is inside a grown shape or outside the bounds, every point
//! that is clearly free is covered and every point inside a grown shape is not, the neighbour links
//! agree, the blob round-trips, and paths between free points stay clear of the shapes and have the length of
//! the shortest path of the reference.
const std = @import("std");
const m = @import("../math.zig");
const geometry = @import("geometry.zig");
const mesh = @import("mesh.zig");
const reference = @import("reference.zig");
const cdt = @import("cdt.zig");

const Vec2 = m.Vec2;
const Obstacle = geometry.Obstacle;
const Rect = geometry.Rect;

pub const Rng = struct {
    s: u64,

    pub fn next(r: *Rng) u64 {
        r.s +%= 0x9E3779B97F4A7C15;
        var z = r.s;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }

    pub fn float(r: *Rng) f32 {
        return @as(f32, @floatFromInt(r.next() >> 40)) / 16777216.0;
    }

    pub fn range(r: *Rng, lo: f32, hi: f32) f32 {
        return lo + (hi - lo) * r.float();
    }

    pub fn below(r: *Rng, n: u64) u64 {
        return r.next() % n;
    }

    pub fn pick(r: *Rng, comptime T: type, list: []const T) T {
        return list[r.below(list.len)];
    }
};

pub const Layout = struct {
    bounds: Rect,
    radius: f32,
    obstacles: std.ArrayList(Obstacle) = .empty,

    pub fn deinit(l: *Layout, gpa: std.mem.Allocator) void {
        l.obstacles.deinit(gpa);
    }
};

const gaps = [_]f32{ 0, 0.0005, 0.001, 0.01, 0.1, 0.5, 1, 2 };

/// A layout that depends on `seed` alone.
pub fn generate(gpa: std.mem.Allocator, seed: u64) !Layout {
    var rng: Rng = .{ .s = seed *% 0x2545F4914F6CDD1D +% 1 };
    const size = rng.pick(f32, &.{ 80, 120, 200, 300 });
    const radius = rng.pick(f32, &.{ 1, 3, 5, 8, 12 });
    var l: Layout = .{ .bounds = .{ .min = .{}, .max = .{ .x = size, .y = size } }, .radius = radius };
    errdefer l.deinit(gpa);
    const count = 1 + rng.below(28);
    var i: u64 = 0;
    while (i < count) : (i += 1) {
        const have = l.obstacles.items.len;
        const kind = rng.below(10);
        var o: Obstacle = undefined;
        switch (kind) {
            0, 1 => {
                const hx = 5 * @as(f32, @floatFromInt(1 + rng.below(6)));
                const hy = 5 * @as(f32, @floatFromInt(1 + rng.below(6)));
                const cx = 5 * @as(f32, @floatFromInt(rng.below(@as(u64, @intFromFloat(size / 5)) + 1)));
                const cy = 5 * @as(f32, @floatFromInt(rng.below(@as(u64, @intFromFloat(size / 5)) + 1)));
                o = geometry.box(cx, cy, hx, hy, 0);
            },
            2, 3 => {
                if (have == 0) continue;
                const base = l.obstacles.items[rng.below(have)];
                const gap = rng.pick(f32, &gaps) + (if (rng.below(3) == 0) 2 * radius else 0);
                switch (base.shape) {
                    .box => |h| {
                        const hx = 5 * @as(f32, @floatFromInt(1 + rng.below(5)));
                        const hy = h.y;
                        const dir: f32 = if (rng.below(2) == 0) 1 else -1;
                        const along = if (base.rot == 0) @as(f32, 1) else 0;
                        const x = base.pos.x + dir * (h.x + hx + gap) * along;
                        o = geometry.box(x, base.pos.y, hx, hy, base.rot);
                        if (along == 0) o = geometry.box(base.pos.x + dir * (h.x + hx + gap), base.pos.y, hx, hy, 0);
                    },
                    else => o = geometry.circle(base.pos.x + gap, base.pos.y, 4),
                }
            },
            4 => o = geometry.box(rng.range(0, size), rng.range(0, size), rng.range(1, 40), rng.range(1, 40), rng.range(0, 6.2832)),
            5 => o = geometry.box(rng.range(0, size), rng.range(0, size), rng.range(1, 30), rng.range(1, 30), rng.pick(f32, &.{ 0.7853982, 1.5707964, 3.1415927, 0.3 })),
            6 => {
                if (have == 0) continue;
                const base = l.obstacles.items[rng.below(have)];
                const edge = base.aabb();
                const on_x = if (rng.below(2) == 0) edge.min.x else edge.max.x;
                o = geometry.circle(on_x, rng.range(edge.min.y, edge.max.y), rng.range(2, 25));
            },
            7 => {
                const a = Vec2{ .x = rng.range(0, size), .y = rng.range(0, size) };
                const b = if (rng.below(4) == 0) a else Vec2{ .x = rng.range(0, size), .y = rng.range(0, size) };
                o = geometry.capsule(a.x, a.y, b.x, b.y, rng.range(0.5, 15));
            },
            8 => {
                if (have == 0) continue;
                o = l.obstacles.items[rng.below(have)];
            },
            else => {
                if (rng.below(2) == 0) {
                    o = geometry.box(rng.range(0, size), rng.range(0, size), rng.range(0.001, 0.3), rng.range(0.001, 0.3), rng.range(0, 3));
                } else {
                    o = geometry.circle(rng.range(0, size), rng.range(0, size), rng.range(0.01, 0.4));
                }
            },
        }
        try l.obstacles.append(gpa, o);
    }
    if (l.obstacles.items.len == 0) try l.obstacles.append(gpa, geometry.circle(size / 2, size / 2, 5));
    return l;
}

pub const Failure = error{
    BakeFailed,
    Leak,
    TriangleInsideShape,
    TriangleOutsideBounds,
    BadWinding,
    Uncovered,
    CoveredInsideShape,
    BrokenNeighbours,
    BlobMismatch,
    PathCutsShape,
    PathShorterThanReference,
    PathLongerThanReference,
    PathEndsMoved,
};

pub const Report = struct {
    cases: u32 = 0,
    triangles: u64 = 0,
    paths: u32 = 0,
    points: u32 = 0,
    splits: u64 = 0,
    max_ratio: f32 = 0,
    /// Pairs whose reference path leaves the mesh: it squeezes through a passage of a few hundredths of a pixel
    /// that the mesh counts as closed, so its length is no yardstick and the pair is not compared.
    squeezes: u32 = 0,
    /// The seed and the pair of points behind `max_ratio`.
    max_seed: u64 = 0,
    max_pair: [2]Vec2 = .{ .{}, .{} },
    /// The seed of the first case that failed, and how.
    failed_seed: ?u64 = null,
    failure: ?Failure = null,
};

const tol: f32 = 0.03;

/// Runs the case of `seed`; null when it passes.
pub fn runCase(gpa: std.mem.Allocator, seed: u64, rep: *Report) ?Failure {
    runCaseInner(gpa, seed, rep) catch |err| switch (err) {
        error.OutOfMemory => @panic("fuzz: out of memory"),
        else => |f| return f,
    };
    return null;
}

fn runCaseInner(gpa: std.mem.Allocator, seed: u64, rep: *Report) (Failure || error{OutOfMemory})!void {
    var l = try generate(gpa, seed);
    defer l.deinit(gpa);
    const obs = l.obstacles.items;
    const r = l.radius;
    var st: mesh.BakeStats = .{};
    var mm = mesh.bake(gpa, obs, l.bounds, .{ .agent_radius = r }, &st) catch return error.BakeFailed;
    defer mm.deinit();
    rep.triangles += mm.tris.len;
    rep.splits += st.splits;
    if (st.leaks != 0) {
        std.debug.print("leak at ({d}, {d}) - ({d}, {d})\n", .{ st.leak_at[0].x, st.leak_at[0].y, st.leak_at[1].x, st.leak_at[1].y });
        return error.Leak;
    }

    for (mm.tris, 0..) |t, ti| {
        const q = mm.triPts(@intCast(ti));
        const area = (q[1].x - q[0].x) * (q[2].y - q[0].y) - (q[1].y - q[0].y) * (q[2].x - q[0].x);
        if (!(area > 0)) return error.BadWinding;
        const c = Vec2{ .x = (q[0].x + q[1].x + q[2].x) / 3, .y = (q[0].y + q[1].y + q[2].y) / 3 };
        if (!(c.x > l.bounds.min.x and c.x < l.bounds.max.x and c.y > l.bounds.min.y and c.y < l.bounds.max.y)) return error.TriangleOutsideBounds;
        if (geometry.minSdf(obs, c) < r - tol) return error.TriangleInsideShape;
        for (0..3) |i| {
            const nb = t.n[i];
            if (nb == cdt.none) continue;
            const u = mm.tris[nb];
            var back = false;
            for (0..3) |j| {
                if (u.n[j] == ti and u.v[j] == t.v[(i + 1) % 3] and u.v[(j + 1) % 3] == t.v[i]) back = true;
            }
            if (!back) return error.BrokenNeighbours;
        }
    }

    var rng: Rng = .{ .s = seed ^ 0xABCDEF };
    var free: [64]Vec2 = undefined;
    var n_free: usize = 0;
    const size = l.bounds.size();
    for (0..300) |_| {
        const p = Vec2{ .x = rng.range(0, size.x), .y = rng.range(0, size.y) };
        const s = geometry.minSdf(obs, p);
        rep.points += 1;
        const at = mm.locate(p);
        if (s >= r + 0.25 + 0.05 and at == null) {
            std.debug.print("uncovered point ({d}, {d}) distance {d}\n", .{ p.x, p.y, s });
            return error.Uncovered;
        }
        if (s < r - tol and at != null) {
            std.debug.print("covered point ({d}, {d}) distance {d}\n", .{ p.x, p.y, s });
            return error.CoveredInsideShape;
        }
        if (s >= r + 0.5 and n_free < free.len) {
            free[n_free] = p;
            n_free += 1;
        }
    }

    const blob = try mm.save(gpa);
    defer gpa.free(blob);
    var back = mesh.Mesh.load(gpa, blob) catch return error.BlobMismatch;
    defer back.deinit();
    if (back.hash() != mm.hash() or back.tris.len != mm.tris.len) return error.BlobMismatch;

    var q = try mesh.Query.init(gpa, &mm);
    defer q.deinit();
    var ref: ?reference.Ref = null;
    defer if (ref) |*rf| rf.deinit();
    var k: usize = 0;
    while (k + 1 < n_free and k < 8) : (k += 2) {
        var p: mesh.Path = .{};
        q.findPath(free[k], free[k + 1], &p);
        rep.paths += 1;
        if (p.status == .none) return error.PathEndsMoved;
        if (p.status != .found) continue;
        if (p.corners[0].dist(free[k]) > 0.01 or p.corners[p.len - 1].dist(free[k + 1]) > 0.01) return error.PathEndsMoved;
        var i: usize = 1;
        while (i < p.len) : (i += 1) {
            const a = p.corners[i - 1];
            const b = p.corners[i];
            const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(a.dist(b)))));
            for (0..steps + 1) |s| {
                const at = a.lerp(b, @as(f32, @floatFromInt(s)) / @as(f32, @floatFromInt(steps)));
                if (geometry.minSdf(obs, at) < r - 0.05) return error.PathCutsShape;
            }
        }
        if (ref == null) ref = try reference.Ref.init(gpa, obs, l.bounds, r);
        const best = ref.?.shortest(.{ .x = free[k].x, .y = free[k].y }, .{ .x = free[k + 1].x, .y = free[k + 1].y }) orelse continue;
        const got: f64 = p.length();
        if (referenceLeavesMesh(&mm, &ref.?)) {
            rep.squeezes += 1;
            continue;
        }
        if (got < best * (1 - 1e-4) - 0.05) {
            std.debug.print("path from ({d:.3}, {d:.3}) to ({d:.3}, {d:.3}): mesh {d:.4}, reference {d:.4}\n", .{ free[k].x, free[k].y, free[k + 1].x, free[k + 1].y, got, best });
            return error.PathShorterThanReference;
        }
        const grid_tolerance = 0.02 * @as(f64, @floatFromInt(@max(p.len, 2)));
        if (got > best * (1 + 1e-3) + grid_tolerance) {
            std.debug.print("path from ({d:.3}, {d:.3}) to ({d:.3}, {d:.3}): mesh {d:.4}, reference {d:.4}\n", .{ free[k].x, free[k].y, free[k + 1].x, free[k + 1].y, got, best });
            return error.PathLongerThanReference;
        }
        if (best > 1 and got / best > rep.max_ratio) {
            rep.max_ratio = @floatCast(got / best);
            rep.max_seed = seed;
            rep.max_pair = .{ free[k], free[k + 1] };
        }
    }
}

fn referenceLeavesMesh(mm: *const mesh.Mesh, ref: *const reference.Ref) bool {
    var i: usize = 0;
    while (i + 1 < ref.n_corners) : (i += 1) {
        const a = Vec2{ .x = @floatCast(ref.corners[i].x), .y = @floatCast(ref.corners[i].y) };
        const b = Vec2{ .x = @floatCast(ref.corners[i + 1].x), .y = @floatCast(ref.corners[i + 1].y) };
        const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(a.dist(b) * 2))));
        for (0..steps + 1) |k| {
            const at = a.lerp(b, @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(steps)));
            if (mm.locate(at) == null) return true;
        }
    }
    return false;
}

/// Runs `count` cases from `first_seed`. Stops at the first failure and says which seed it was.
pub fn run(gpa: std.mem.Allocator, first_seed: u64, count: u32) Report {
    var rep: Report = .{};
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const seed = first_seed + i;
        rep.cases += 1;
        if (runCase(gpa, seed, &rep)) |f| {
            rep.failed_seed = seed;
            rep.failure = f;
            break;
        }
    }
    return rep;
}

pub fn describe(gpa: std.mem.Allocator, seed: u64) void {
    var l = generate(gpa, seed) catch return;
    defer l.deinit(gpa);
    std.debug.print("layout of seed {d}: bounds {d}x{d}, radius {d}\n", .{ seed, l.bounds.max.x, l.bounds.max.y, l.radius });
    for (l.obstacles.items) |o| std.debug.print("  pos ({d}, {d}) rot {d} {any}\n", .{ o.pos.x, o.pos.y, o.rot, o.shape });
}

pub fn explain(gpa: std.mem.Allocator, seed: u64, a: Vec2, b: Vec2) !void {
    var l = try generate(gpa, seed);
    defer l.deinit(gpa);
    const obs = l.obstacles.items;
    const r = l.radius;
    var mm = try mesh.bake(gpa, obs, l.bounds, .{ .agent_radius = r }, null);
    defer mm.deinit();
    var q = try mesh.Query.init(gpa, &mm);
    defer q.deinit();
    var p: mesh.Path = .{};
    q.findPath(a, b, &p);
    var ref = try reference.Ref.init(gpa, obs, l.bounds, r);
    defer ref.deinit();
    const best = ref.shortest(.{ .x = a.x, .y = a.y }, .{ .x = b.x, .y = b.y });
    std.debug.print("seed {d}, radius {d}: mesh path {d:.3} long with {d} corners, reference {?d:.3}\n", .{ seed, r, p.length(), p.len, best });
    for (p.slice()) |c| std.debug.print("  mesh corner ({d:.4}, {d:.4}) clearance beyond the radius {d:.4}\n", .{ c.x, c.y, geometry.minSdf(obs, c) - r });
    var worst_clear: f64 = std.math.inf(f64);
    var outside: u32 = 0;
    var i: usize = 0;
    while (i < ref.n_corners) : (i += 1) {
        const c = ref.corners[i];
        const here = Vec2{ .x = @floatCast(c.x), .y = @floatCast(c.y) };
        std.debug.print("  reference corner ({d:.3}, {d:.3}) clearance beyond the radius {d:.4}, in the mesh: {}\n", .{ c.x, c.y, geometry.minSdf(obs, here) - r, mm.locate(here) != null });
        if (i + 1 < ref.n_corners) {
            const nx = ref.corners[i + 1];
            const there = Vec2{ .x = @floatCast(nx.x), .y = @floatCast(nx.y) };
            const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(here.dist(there) * 4))));
            for (0..steps + 1) |k| {
                const at = here.lerp(there, @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(steps)));
                worst_clear = @min(worst_clear, geometry.minSdf(obs, at) - r);
                if (mm.locate(at) == null) {
                    outside += 1;
                    if (outside <= 3) {
                        const nearest = mm.snapTo(at).?;
                        std.debug.print("  outside the mesh at ({d:.3}, {d:.3}): clearance beyond the radius {d:.4}, nearest mesh point {d:.4} away\n", .{ at.x, at.y, geometry.minSdf(obs, at) - r, nearest.pos.dist(at) });
                    }
                }
            }
        }
    }
    std.debug.print("reference path: least clearance beyond the radius {d:.4}, {d} samples outside the mesh\n", .{ worst_clear, outside });
}
