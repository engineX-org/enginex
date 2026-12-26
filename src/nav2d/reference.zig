//! The yardstick for path length: the shortest any-angle path between two points around the grown
//! outlines of the mesh bake, found by A* over a visibility graph whose edges are tested when a
//! node is expanded. A segment is tested against the outlines in the grid cells it passes (sampled
//! every 8 pixels), so a corner clip shorter than that can be missed.
//!
//! The outlines are made wider by the margin of the bake (`mesh.sliver`), the width below which the mesh
//! counts a passage as closed. Without it the yardstick would walk through a gap between two outlines
//! that touch, which the mesh does not.
const cdt = @import("cdt.zig");
const geometry = @import("geometry.zig");
const mesh_nav = @import("mesh.zig");
const std = @import("std");

const P = cdt.P;
const Obstacle = geometry.Obstacle;
const Rect = geometry.Rect;

fn fatten(gpa: std.mem.Allocator, src: *const mesh_nav.Polys, out: *mesh_nav.Polys, margin: f64) !void {
    for (src.polys.items, 0..) |_, pi| {
        const ps = src.points(pi);
        const first: u32 = @intCast(out.pts.items.len);
        for (ps, 0..) |v, k| {
            const prev = ps[(k + ps.len - 1) % ps.len];
            const next = ps[(k + 1) % ps.len];
            const e1x = v.x - prev.x;
            const e1y = v.y - prev.y;
            const e2x = next.x - v.x;
            const e2y = next.y - v.y;
            const l1 = @sqrt(e1x * e1x + e1y * e1y);
            const l2 = @sqrt(e2x * e2x + e2y * e2y);
            const n1 = P{ .x = e1y / l1, .y = -e1x / l1 };
            const n2 = P{ .x = e2y / l2, .y = -e2x / l2 };
            const k2 = margin / (1 + n1.x * n2.x + n1.y * n2.y);
            try out.pts.append(gpa, .{ .x = v.x + (n1.x + n2.x) * k2, .y = v.y + (n1.y + n2.y) * k2 });
        }
        const fat = out.pts.items[first..];
        var lo = fat[0];
        var hi = fat[0];
        for (fat) |p| {
            lo = .{ .x = @min(lo.x, p.x), .y = @min(lo.y, p.y) };
            hi = .{ .x = @max(hi.x, p.x), .y = @max(hi.y, p.y) };
        }
        try out.polys.append(gpa, .{ .first = first, .count = @intCast(ps.len), .lo = lo, .hi = hi });
    }
}

fn addOutside(gpa: std.mem.Allocator, out: *mesh_nav.Polys, bounds: Rect, margin: f64) !void {
    const big: f64 = 1e4;
    const x0: f64 = bounds.min.x - margin;
    const y0: f64 = bounds.min.y - margin;
    const x1: f64 = bounds.max.x + margin;
    const y1: f64 = bounds.max.y + margin;
    const boxes = [4][4]f64{
        .{ x0 - big, y0 - big, x0, y1 + big },
        .{ x1, y0 - big, x1 + big, y1 + big },
        .{ x0, y0 - big, x1, y0 },
        .{ x0, y1, x1, y1 + big },
    };
    for (boxes) |bx| {
        const first: u32 = @intCast(out.pts.items.len);
        try out.pts.append(gpa, .{ .x = bx[0], .y = bx[1] });
        try out.pts.append(gpa, .{ .x = bx[2], .y = bx[1] });
        try out.pts.append(gpa, .{ .x = bx[2], .y = bx[3] });
        try out.pts.append(gpa, .{ .x = bx[0], .y = bx[3] });
        try out.polys.append(gpa, .{ .first = first, .count = 4, .lo = .{ .x = bx[0], .y = bx[1] }, .hi = .{ .x = bx[2], .y = bx[3] } });
    }
}

pub const Ref = struct {
    gpa: std.mem.Allocator,
    polys: mesh_nav.Polys = .{},
    nodes: std.ArrayList(P) = .empty,
    g: []f64 = &.{},
    from: []u32 = &.{},
    closed: []bool = &.{},
    origin: P = .{ .x = 0, .y = 0 },
    cols: u32 = 1,
    rows: u32 = 1,
    cells: []std.ArrayList(u32) = &.{},
    seen: []u32 = &.{},
    gen: u32 = 0,
    /// The corners of the last path `shortest` found, start first.
    corners: [256]P = undefined,
    n_corners: usize = 0,

    const cell: f64 = 64;

    pub fn init(gpa: std.mem.Allocator, obstacles: []const Obstacle, bounds: Rect, radius: f32) !Ref {
        var r: Ref = .{ .gpa = gpa };
        var thin: mesh_nav.Polys = .{};
        defer thin.deinit(gpa);
        for (obstacles) |*o| try mesh_nav.inflate(gpa, o, radius, 0.25, &thin);
        try fatten(gpa, &thin, &r.polys, mesh_nav.sliver);
        const n_shapes = r.polys.polys.items.len;
        try addOutside(gpa, &r.polys, bounds, mesh_nav.sliver);
        for (0..n_shapes) |i| {
            for (r.polys.points(i)) |p| {
                var inside = false;
                for (0..r.polys.polys.items.len) |j| {
                    if (j != i and r.polys.contains(j, p, 0)) {
                        inside = true;
                        break;
                    }
                }
                if (!inside) try r.nodes.append(gpa, p);
            }
        }
        const n = r.nodes.items.len + 2;
        r.g = try gpa.alloc(f64, n);
        r.from = try gpa.alloc(u32, n);
        r.closed = try gpa.alloc(bool, n);
        r.origin = .{ .x = bounds.min.x, .y = bounds.min.y };
        r.cols = @intFromFloat(@ceil((bounds.max.x - bounds.min.x) / cell) + 1);
        r.rows = @intFromFloat(@ceil((bounds.max.y - bounds.min.y) / cell) + 1);
        r.cells = try gpa.alloc(std.ArrayList(u32), r.cols * r.rows);
        for (r.cells) |*c| c.* = .empty;
        r.seen = try gpa.alloc(u32, r.polys.polys.items.len);
        @memset(r.seen, 0);
        for (r.polys.polys.items, 0..) |pl, pi| {
            const c0 = r.cellOf(.{ .x = pl.lo.x - 8, .y = pl.lo.y - 8 });
            const c1 = r.cellOf(.{ .x = pl.hi.x + 8, .y = pl.hi.y + 8 });
            var y = c0[1];
            while (y <= c1[1]) : (y += 1) {
                var x = c0[0];
                while (x <= c1[0]) : (x += 1) try r.cells[y * r.cols + x].append(gpa, @intCast(pi));
            }
        }
        return r;
    }

    pub fn deinit(r: *Ref) void {
        r.polys.deinit(r.gpa);
        r.nodes.deinit(r.gpa);
        r.gpa.free(r.g);
        r.gpa.free(r.from);
        r.gpa.free(r.closed);
        for (r.cells) |*c| c.deinit(r.gpa);
        r.gpa.free(r.cells);
        r.gpa.free(r.seen);
    }

    fn cellOf(r: *const Ref, p: P) [2]u32 {
        const fx = std.math.clamp(@floor((p.x - r.origin.x) / cell), 0, @as(f64, @floatFromInt(r.cols - 1)));
        const fy = std.math.clamp(@floor((p.y - r.origin.y) / cell), 0, @as(f64, @floatFromInt(r.rows - 1)));
        return .{ @intFromFloat(fx), @intFromFloat(fy) };
    }

    pub fn segFree(r: *Ref, a: P, b: P) bool {
        const dl = @sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));
        r.gen +%= 1;
        const steps: usize = @intFromFloat(@ceil(dl / 8));
        var k: usize = 0;
        while (k <= steps) : (k += 1) {
            const t = if (steps == 0) 0 else @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
            const c = r.cellOf(.{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t });
            for (r.cells[c[1] * r.cols + c[0]].items) |pi| {
                if (r.seen[pi] == r.gen) continue;
                r.seen[pi] = r.gen;
                if (r.hits(pi, a, b, dl)) return false;
            }
        }
        return true;
    }

    fn hits(r: *const Ref, pi: usize, a: P, b: P, dl: f64) bool {
        const ps = r.polys.points(pi);
        var t0: f64 = 0;
        var t1: f64 = 1;
        for (ps, 0..) |p, k| {
            const q = ps[(k + 1) % ps.len];
            const fa = cdt.orient(p, q, a);
            const fb = cdt.orient(p, q, b);
            if (fa <= 0 and fb <= 0) return false;
            if (fa > 0 and fb > 0) continue;
            const t = fa / (fa - fb);
            if (fa <= 0) t0 = @max(t0, t) else t1 = @min(t1, t);
        }
        return (t1 - t0) * dl > 1e-4;
    }

    fn pos(r: *const Ref, i: usize, s: P, e: P) P {
        return switch (i) {
            0 => s,
            1 => e,
            else => r.nodes.items[i - 2],
        };
    }

    /// Length of the shortest path, or null when there is none.
    pub fn shortest(r: *Ref, s: P, e: P) ?f64 {
        const n = r.nodes.items.len + 2;
        @memset(r.g, std.math.inf(f64));
        @memset(r.closed, false);
        r.g[0] = 0;
        while (true) {
            var u: usize = n;
            var bf: f64 = std.math.inf(f64);
            for (0..n) |i| {
                if (r.closed[i] or r.g[i] == std.math.inf(f64)) continue;
                const p = r.pos(i, s, e);
                const f = r.g[i] + @sqrt((p.x - e.x) * (p.x - e.x) + (p.y - e.y) * (p.y - e.y));
                if (f < bf) {
                    bf = f;
                    u = i;
                }
            }
            if (u == n) return null;
            if (u == 1) {
                r.n_corners = 0;
                var k: usize = 1;
                while (r.n_corners < r.corners.len) {
                    r.corners[r.n_corners] = r.pos(k, s, e);
                    r.n_corners += 1;
                    if (k == 0) break;
                    k = r.from[k];
                }
                std.mem.reverse(P, r.corners[0..r.n_corners]);
                return r.g[1];
            }
            r.closed[u] = true;
            const pu = r.pos(u, s, e);
            for (0..n) |v| {
                if (r.closed[v]) continue;
                const pv = r.pos(v, s, e);
                const d = @sqrt((pv.x - pu.x) * (pv.x - pu.x) + (pv.y - pu.y) * (pv.y - pu.y));
                if (r.g[u] + d >= r.g[v]) continue;
                if (r.segFree(pu, pv)) {
                    r.g[v] = r.g[u] + d;
                    r.from[v] = @intCast(u);
                }
            }
        }
    }
};
