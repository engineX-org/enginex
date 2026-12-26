//! The 2D navigation mesh. Every obstacle is grown by the agent radius into a convex polygon that
//! contains the true offset. `arrange.zig` cuts the outlines at their crossings, on the pixel grid
//! of `cdt.zig`, and the resulting segments go into a constrained Delaunay triangulation. The triangles
//! outside the level or inside an outline are dropped, and a path is the shortest any-angle path over
//! the triangles, found by Polyanya.
//!
//! Everything a query does is arithmetic and square roots, so paths do not depend on the machine or
//! on the number of worker threads. The mesh is a blob of bytes with a checked header: `Mesh.load`
//! reads what `Mesh.save` wrote.
const arrange = @import("arrange.zig");
const cdt = @import("cdt.zig");
const geometry = @import("geometry.zig");
const m = @import("../math.zig");
const path_mod = @import("path.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const Obstacle = geometry.Obstacle;
const Rect = geometry.Rect;
const P = cdt.P;
pub const Path = path_mod.Path;
const none = cdt.none;

pub const Error = error{
    /// No shapes, or the bounds are empty.
    NoGeometry,
    /// The radius is not a positive finite number, or a shape has a value that is not finite.
    BadSettings,
    /// The blob is not a 2D navigation mesh: truncated, damaged or from another version.
    BadBlob,
    /// The triangulation did not finish; `bake` falls back to a coarser snap before it gives up.
    BuildFailed,
    OutOfMemory,
};

pub const BakeSettings = struct {
    /// The agent is a disc of this radius; the mesh is the area its center can reach.
    agent_radius: f32 = 8,
    /// Largest distance, in pixels, between a round shape and the polygon that replaces it. The
    /// polygon is always on the outside, so a path never gets closer than the radius.
    arc_error: f32 = 0.25,
};

pub const Poly = struct { first: u32, count: u32, lo: P, hi: P };

pub const Polys = struct {
    pts: std.ArrayList(P) = .empty,
    polys: std.ArrayList(Poly) = .empty,

    pub fn deinit(s: *Polys, gpa: std.mem.Allocator) void {
        s.pts.deinit(gpa);
        s.polys.deinit(gpa);
    }

    pub fn points(s: *const Polys, i: usize) []const P {
        const p = s.polys.items[i];
        return s.pts.items[p.first .. p.first + p.count];
    }

    /// True when `q` is inside polygon `i`, or within `margin` pixels of its inside.
    pub fn contains(s: *const Polys, i: usize, q: P, margin: f64) bool {
        const p = s.polys.items[i];
        if (q.x <= p.lo.x - margin or q.x >= p.hi.x + margin or q.y <= p.lo.y - margin or q.y >= p.hi.y + margin) return false;
        const ps = s.points(i);
        for (ps, 0..) |a, k| {
            const b = ps[(k + 1) % ps.len];
            const len = @sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));
            if (cdt.orient(a, b, q) <= -margin * len + 1e-9) return false;
        }
        return true;
    }
};

fn lessP(_: void, a: P, b: P) bool {
    return a.x < b.x or (a.x == b.x and a.y < b.y);
}

fn hull(gpa: std.mem.Allocator, in: []P, out: *std.ArrayList(P)) !void {
    std.mem.sort(P, in, {}, lessP);
    const base = out.items.len;
    for (in) |p| {
        while (out.items.len >= base + 2 and cdt.orient(out.items[out.items.len - 2], out.items[out.items.len - 1], p) <= 0) _ = out.pop();
        try out.append(gpa, p);
    }
    const lower = out.items.len + 1;
    var i = in.len - 1;
    while (i > 0) {
        i -= 1;
        const p = in[i];
        while (out.items.len >= lower and cdt.orient(out.items[out.items.len - 2], out.items[out.items.len - 1], p) <= 0) _ = out.pop();
        try out.append(gpa, p);
    }
    _ = out.pop();
}

const snap = cdt.snap;
const snap_grid = cdt.grid;

/// Triangles whose centroid is nearer than this to a grown outline are dropped: they are the slivers that the
/// rounding to the grid leaves along an outline, and with them go the passages narrower than twice this.
pub const sliver: f64 = 2.0 / snap_grid;

/// The outline of `o` grown by `r`: the hull of the corner points of the shape plus a regular polygon
/// that circumscribes the disc of radius `r` plus the rounding of the shape. The arcs are off by at
/// most `arc_error` pixels, always on the outside.
pub fn inflate(gpa: std.mem.Allocator, o: *const Obstacle, r: f32, arc_error: f32, polys: *Polys) !void {
    var core: [4]P = undefined;
    var n_core: usize = 0;
    var rho: f64 = r;
    switch (o.shape) {
        .box => |h| {
            const cs = [4]Vec2{ .{ .x = -h.x, .y = -h.y }, .{ .x = h.x, .y = -h.y }, .{ .x = h.x, .y = h.y }, .{ .x = -h.x, .y = h.y } };
            for (cs) |c| {
                const w = o.toWorld(c);
                core[n_core] = .{ .x = w.x, .y = w.y };
                n_core += 1;
            }
        },
        .circle => |cr| {
            core[0] = .{ .x = o.pos.x, .y = o.pos.y };
            n_core = 1;
            rho += cr;
        },
        .capsule => |cp| {
            const a = o.toWorld(cp.a);
            const b = o.toWorld(cp.b);
            core[0] = .{ .x = a.x, .y = a.y };
            core[1] = .{ .x = b.x, .y = b.y };
            n_core = 2;
            rho += cp.radius;
        },
    }
    const nf = @ceil(std.math.pi * @sqrt(rho / (2 * @as(f64, arc_error))));
    const n: usize = @intFromFloat(std.math.clamp(nf, 8, 64));
    const step = 2 * std.math.pi / @as(f64, @floatFromInt(n));
    const outer = rho / m.det.cos(step * 0.5) + 2.0 / snap_grid;
    var cloud: std.ArrayList(P) = .empty;
    defer cloud.deinit(gpa);
    for (core[0..n_core]) |c| {
        for (0..n) |k| {
            const ang = (@as(f64, @floatFromInt(k)) + 0.5) * step;
            try cloud.append(gpa, .{ .x = snap(c.x + outer * m.det.cos(ang)), .y = snap(c.y + outer * m.det.sin(ang)) });
        }
    }
    const first: u32 = @intCast(polys.pts.items.len);
    try hull(gpa, cloud.items, &polys.pts);
    const ps = polys.pts.items[first..];
    var lo = ps[0];
    var hi = ps[0];
    for (ps) |p| {
        lo = .{ .x = @min(lo.x, p.x), .y = @min(lo.y, p.y) };
        hi = .{ .x = @max(hi.x, p.x), .y = @max(hi.y, p.y) };
    }
    try polys.polys.append(gpa, .{ .first = first, .count = @intCast(ps.len), .lo = lo, .hi = hi });
}

pub const Tri = struct { v: [3]u32, n: [3]u32 };

pub const BakeStats = struct {
    polygons: u32 = 0,
    outline_points: u32 = 0,
    /// Crossings of outline segments, rounded to the grid before the triangulation.
    splits: u32 = 0,
    cdt_triangles: u32 = 0,
    /// Constrained edges between two walkable triangles: always 0 for a sound bake.
    leaks: u32 = 0,
    /// The first constrained edge between two walkable triangles, to read a failure.
    leak_at: [2]Vec2 = .{ .{}, .{} },
    peak_bytes: usize = 0,
};

const magic: u32 = 0x4432564e;
const version: u32 = 1;
const header_size = 52;

pub const Mesh = struct {
    gpa: std.mem.Allocator,
    verts: []Vec2,
    tris: []Tri,
    bounds: Rect,
    radius: f32,
    origin: Vec2,
    cell: f32,
    cols: u32,
    rows: u32,
    cell_start: []u32,
    cell_tris: []u32,
    /// Vertices on an edge that has no triangle across it: the places where a shortest path can bend.
    corner: []bool,

    pub fn deinit(mesh: *Mesh) void {
        mesh.gpa.free(mesh.verts);
        mesh.gpa.free(mesh.tris);
        mesh.gpa.free(mesh.cell_start);
        mesh.gpa.free(mesh.cell_tris);
        mesh.gpa.free(mesh.corner);
    }

    pub fn polygonCount(mesh: *const Mesh) u32 {
        return @intCast(mesh.tris.len);
    }

    /// Bytes of the baked data and its index.
    pub fn bytes(mesh: *const Mesh) usize {
        return mesh.verts.len * @sizeOf(Vec2) + mesh.tris.len * @sizeOf(Tri) + mesh.cell_start.len * 4 + mesh.cell_tris.len * 4;
    }

    pub fn hash(mesh: *const Mesh) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(std.mem.sliceAsBytes(mesh.verts));
        h.update(std.mem.sliceAsBytes(mesh.tris));
        return h.final();
    }

    pub fn triPts(mesh: *const Mesh, t: u32) [3]Vec2 {
        const tr = mesh.tris[t];
        return .{ mesh.verts[tr.v[0]], mesh.verts[tr.v[1]], mesh.verts[tr.v[2]] };
    }

    fn cross(a: Vec2, b: Vec2, c: Vec2) f32 {
        return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    }

    fn cellOf(mesh: *const Mesh, p: Vec2) [2]u32 {
        const fx = (p.x - mesh.origin.x) / mesh.cell;
        const fy = (p.y - mesh.origin.y) / mesh.cell;
        const cx: i32 = @intFromFloat(std.math.clamp(@floor(fx), 0, @as(f32, @floatFromInt(mesh.cols - 1))));
        const cy: i32 = @intFromFloat(std.math.clamp(@floor(fy), 0, @as(f32, @floatFromInt(mesh.rows - 1))));
        return .{ @intCast(cx), @intCast(cy) };
    }

    /// The triangle that holds `p`, or null when `p` is outside the mesh.
    pub fn locate(mesh: *const Mesh, p: Vec2) ?u32 {
        if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return null;
        const c = mesh.cellOf(p);
        const ci = c[1] * mesh.cols + c[0];
        for (mesh.cell_tris[mesh.cell_start[ci]..mesh.cell_start[ci + 1]]) |t| {
            const q = mesh.triPts(t);
            if (cross(q[0], q[1], p) >= -1e-3 and cross(q[1], q[2], p) >= -1e-3 and cross(q[2], q[0], p) >= -1e-3) return t;
        }
        return null;
    }

    fn closestOnSegment(a: Vec2, b: Vec2, p: Vec2) Vec2 {
        const d = b.sub(a);
        const l2 = d.lengthSq();
        if (l2 == 0) return a;
        const t = std.math.clamp(p.sub(a).dot(d) / l2, 0, 1);
        return a.add(d.scale(t));
    }

    pub fn closestOnTri(mesh: *const Mesh, t: u32, p: Vec2) Vec2 {
        const q = mesh.triPts(t);
        if (cross(q[0], q[1], p) >= 0 and cross(q[1], q[2], p) >= 0 and cross(q[2], q[0], p) >= 0) return p;
        var best = closestOnSegment(q[0], q[1], p);
        var bd = best.dist(p);
        for (1..3) |i| {
            const c = closestOnSegment(q[i], q[(i + 1) % 3], p);
            const d = c.dist(p);
            if (d < bd) {
                bd = d;
                best = c;
            }
        }
        return best;
    }

    pub const Snap = struct { tri: u32, pos: Vec2 };

    /// The point of the mesh nearest to `p` (`p` itself when it is inside) and its triangle; null for
    /// an empty mesh or a point that is not finite.
    pub fn snapTo(mesh: *const Mesh, p: Vec2) ?Snap {
        if (mesh.tris.len == 0 or !std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return null;
        if (mesh.locate(p)) |t| return .{ .tri = t, .pos = p };
        const c = mesh.cellOf(p);
        var rad: u32 = 1;
        const max_rad = @max(mesh.cols, mesh.rows);
        while (rad <= max_rad * 2) : (rad *= 2) {
            var best: ?Snap = null;
            var bd: f32 = std.math.inf(f32);
            const x0 = if (c[0] > rad) c[0] - rad else 0;
            const y0 = if (c[1] > rad) c[1] - rad else 0;
            const x1 = @min(c[0] + rad, mesh.cols - 1);
            const y1 = @min(c[1] + rad, mesh.rows - 1);
            var y = y0;
            while (y <= y1) : (y += 1) {
                var x = x0;
                while (x <= x1) : (x += 1) {
                    const ci = y * mesh.cols + x;
                    for (mesh.cell_tris[mesh.cell_start[ci]..mesh.cell_start[ci + 1]]) |t| {
                        const q = mesh.closestOnTri(t, p);
                        const d = q.dist(p);
                        if (d < bd or (d == bd and best != null and t < best.?.tri)) {
                            bd = d;
                            best = .{ .tri = t, .pos = q };
                        }
                    }
                }
            }
            if (best != null and bd <= @as(f32, @floatFromInt(rad)) * mesh.cell) return best;
        }
        return null;
    }

    fn buildIndex(mesh: *Mesh) !void {
        mesh.corner = try mesh.gpa.alloc(bool, mesh.verts.len);
        @memset(mesh.corner, false);
        for (mesh.tris) |t| {
            for (0..3) |i| {
                if (t.n[i] != none) continue;
                mesh.corner[t.v[i]] = true;
                mesh.corner[t.v[(i + 1) % 3]] = true;
            }
        }
        const size = mesh.bounds.size();
        const cell: f32 = 64;
        mesh.cell = cell;
        mesh.origin = mesh.bounds.min;
        mesh.cols = @intFromFloat(@max(1, @min(1024, @ceil(size.x / cell))));
        mesh.rows = @intFromFloat(@max(1, @min(1024, @ceil(size.y / cell))));
        mesh.cell = @max(cell, @max(size.x / @as(f32, @floatFromInt(mesh.cols)), size.y / @as(f32, @floatFromInt(mesh.rows))));
        mesh.cell_start = try mesh.gpa.alloc(u32, mesh.cols * mesh.rows + 1);
        errdefer mesh.gpa.free(mesh.cell_start);
        mesh.cell_tris = &.{};
        @memset(mesh.cell_start, 0);
        var cursor: []u32 = &.{};
        defer if (cursor.len > 0) mesh.gpa.free(cursor);
        for (0..2) |pass| {
            if (pass == 1) {
                var sum: u32 = 0;
                for (mesh.cell_start) |*c| {
                    const k = c.*;
                    c.* = sum;
                    sum += k;
                }
                mesh.cell_tris = try mesh.gpa.alloc(u32, sum);
                cursor = try mesh.gpa.dupe(u32, mesh.cell_start);
            }
            for (0..mesh.tris.len) |ti| {
                const q = mesh.triPts(@intCast(ti));
                const mn = Vec2{ .x = @min(q[0].x, @min(q[1].x, q[2].x)), .y = @min(q[0].y, @min(q[1].y, q[2].y)) };
                const mx = Vec2{ .x = @max(q[0].x, @max(q[1].x, q[2].x)), .y = @max(q[0].y, @max(q[1].y, q[2].y)) };
                const c0 = mesh.cellOf(mn);
                const c1 = mesh.cellOf(mx);
                var y = c0[1];
                while (y <= c1[1]) : (y += 1) {
                    var x = c0[0];
                    while (x <= c1[0]) : (x += 1) {
                        const ci = y * mesh.cols + x;
                        if (pass == 0) {
                            mesh.cell_start[ci] += 1;
                        } else {
                            mesh.cell_tris[cursor[ci]] = @intCast(ti);
                            cursor[ci] += 1;
                        }
                    }
                }
            }
        }
    }

    /// The bytes of the mesh: a header (magic, version, radius, counts, bounds, checksum), the
    /// vertices and the triangles with their neighbours. The caller frees them.
    pub fn save(mesh: *const Mesh, gpa: std.mem.Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        const payload = mesh.verts.len * 8 + mesh.tris.len * 24;
        try out.ensureTotalCapacity(gpa, header_size + payload);
        put32(&out, magic);
        put32(&out, version);
        put32(&out, @bitCast(mesh.radius));
        put32(&out, @intCast(mesh.verts.len));
        put32(&out, @intCast(mesh.tris.len));
        put32(&out, @bitCast(mesh.bounds.min.x));
        put32(&out, @bitCast(mesh.bounds.min.y));
        put32(&out, @bitCast(mesh.bounds.max.x));
        put32(&out, @bitCast(mesh.bounds.max.y));
        put32(&out, 0);
        put64(&out, 0);
        put32(&out, 0);
        for (mesh.verts) |v| {
            put32(&out, @bitCast(v.x));
            put32(&out, @bitCast(v.y));
        }
        for (mesh.tris) |t| {
            for (t.v) |x| put32(&out, x);
            for (t.n) |x| put32(&out, x);
        }
        const sum = std.hash.Wyhash.hash(0, out.items[header_size..]);
        std.mem.writeInt(u64, out.items[40..48], sum, .little);
        return out.toOwnedSlice(gpa);
    }

    fn put32(out: *std.ArrayList(u8), v: u32) void {
        out.appendSliceAssumeCapacity(&std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
    }

    fn put64(out: *std.ArrayList(u8), v: u64) void {
        out.appendSliceAssumeCapacity(&std.mem.toBytes(std.mem.nativeToLittle(u64, v)));
    }

    /// Reads what `save` wrote. A blob that is truncated, from another version, damaged, or whose
    /// indices point outside the arrays gives `error.BadBlob`.
    pub fn load(gpa: std.mem.Allocator, blob: []const u8) Error!Mesh {
        if (blob.len < header_size) return error.BadBlob;
        const rd = struct {
            fn u32at(b: []const u8, at: usize) u32 {
                return std.mem.readInt(u32, b[at..][0..4], .little);
            }
        };
        if (rd.u32at(blob, 0) != magic or rd.u32at(blob, 4) != version) return error.BadBlob;
        const radius: f32 = @bitCast(rd.u32at(blob, 8));
        const nv: usize = rd.u32at(blob, 12);
        const nt: usize = rd.u32at(blob, 16);
        const want = std.math.add(usize, header_size, std.math.add(usize, std.math.mul(usize, nv, 8) catch return error.BadBlob, std.math.mul(usize, nt, 24) catch return error.BadBlob) catch return error.BadBlob) catch return error.BadBlob;
        if (blob.len != want) return error.BadBlob;
        if (std.hash.Wyhash.hash(0, blob[header_size..]) != std.mem.readInt(u64, blob[40..48], .little)) return error.BadBlob;
        if (!(radius > 0) or !std.math.isFinite(radius)) return error.BadBlob;
        const bounds = Rect{
            .min = .{ .x = @bitCast(rd.u32at(blob, 20)), .y = @bitCast(rd.u32at(blob, 24)) },
            .max = .{ .x = @bitCast(rd.u32at(blob, 28)), .y = @bitCast(rd.u32at(blob, 32)) },
        };
        if (!(bounds.max.x > bounds.min.x and bounds.max.y > bounds.min.y) or !std.math.isFinite(bounds.max.x + bounds.max.y + bounds.min.x + bounds.min.y)) return error.BadBlob;
        const verts = gpa.alloc(Vec2, nv) catch return error.OutOfMemory;
        errdefer gpa.free(verts);
        const tris = gpa.alloc(Tri, nt) catch return error.OutOfMemory;
        errdefer gpa.free(tris);
        var at: usize = header_size;
        for (verts) |*v| {
            v.x = @bitCast(rd.u32at(blob, at));
            v.y = @bitCast(rd.u32at(blob, at + 4));
            if (!std.math.isFinite(v.x) or !std.math.isFinite(v.y)) return error.BadBlob;
            at += 8;
        }
        for (tris) |*t| {
            for (0..3) |i| {
                t.v[i] = rd.u32at(blob, at + i * 4);
                t.n[i] = rd.u32at(blob, at + 12 + i * 4);
                if (t.v[i] >= nv or (t.n[i] != none and t.n[i] >= nt)) return error.BadBlob;
            }
            at += 24;
        }
        var mesh: Mesh = .{
            .gpa = gpa,
            .verts = verts,
            .tris = tris,
            .bounds = bounds,
            .radius = radius,
            .origin = bounds.min,
            .cell = 64,
            .cols = 1,
            .rows = 1,
            .cell_start = &.{},
            .cell_tris = &.{},
            .corner = &.{},
        };
        mesh.buildIndex() catch return error.OutOfMemory;
        return mesh;
    }
};

/// Bakes `obstacles` into a mesh for an agent of `s.agent_radius`. `bounds` is the area the agent may
/// be in (null: the bounds of the shapes). The same shapes and settings give the same bytes.
pub fn bake(gpa: std.mem.Allocator, obstacles: []const Obstacle, bounds_in: ?Rect, s: BakeSettings, stats_out: ?*BakeStats) Error!Mesh {
    if (!(s.agent_radius > 0) or !std.math.isFinite(s.agent_radius) or !(s.arc_error > 0) or !std.math.isFinite(s.arc_error)) return error.BadSettings;
    for (obstacles) |o| {
        const bb = o.aabb();
        if (!std.math.isFinite(bb.min.x + bb.min.y + bb.max.x + bb.max.y)) return error.BadSettings;
    }
    const bounds = bounds_in orelse geometry.boundsOf(obstacles) orelse return error.NoGeometry;
    if (!(bounds.max.x > bounds.min.x and bounds.max.y > bounds.min.y)) return error.NoGeometry;
    var stats: BakeStats = .{};
    defer if (stats_out) |o| {
        o.* = stats;
    };
    return bakeInner(gpa, obstacles, bounds, s, &stats) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.BuildFailed,
    };
}

fn bakeInner(gpa: std.mem.Allocator, obstacles: []const Obstacle, bounds: Rect, s: BakeSettings, stats: *BakeStats) !Mesh {
    var polys: Polys = .{};
    defer polys.deinit(gpa);
    for (obstacles) |*o| try inflate(gpa, o, s.agent_radius, s.arc_error, &polys);
    stats.polygons = @intCast(polys.polys.items.len);
    stats.outline_points = @intCast(polys.pts.items.len);

    const lo = P{ .x = snap(bounds.min.x), .y = snap(bounds.min.y) };
    const hi = P{ .x = snap(bounds.max.x), .y = snap(bounds.max.y) };
    var input: std.ArrayList([2]P) = .empty;
    defer input.deinit(gpa);
    const corners = [4]P{ lo, .{ .x = hi.x, .y = lo.y }, hi, .{ .x = lo.x, .y = hi.y } };
    for (0..4) |i| try input.append(gpa, .{ corners[i], corners[(i + 1) % 4] });
    for (polys.polys.items, 0..) |pl, pi| {
        const ps = polys.points(pi);
        for (0..pl.count) |k| try input.append(gpa, .{ ps[k], ps[(k + 1) % ps.len] });
    }
    var arr = try arrange.build(gpa, input.items);
    defer arr.deinit(gpa);
    stats.splits = arr.crossings;

    var all_lo = lo;
    var all_hi = hi;
    for (arr.pts.items) |p| {
        all_lo = .{ .x = @min(all_lo.x, p.x), .y = @min(all_lo.y, p.y) };
        all_hi = .{ .x = @max(all_hi.x, p.x), .y = @max(all_hi.y, p.y) };
    }
    var t = try cdt.Cdt.init(gpa, all_lo, all_hi);
    defer t.deinit();
    const idx = try gpa.alloc(u32, arr.pts.items.len);
    defer gpa.free(idx);
    for (arr.pts.items, 0..) |p, i| idx[i] = try t.insertPoint(p);
    for (arr.segs.items) |sg| try t.insertSegment(idx[sg[0]], idx[sg[1]]);
    stats.cdt_triangles = @intCast(t.tris.items.len);
    stats.peak_bytes = t.bytes() + polys.pts.capacity * @sizeOf(P);

    const walk = try gpa.alloc(u32, t.tris.items.len);
    defer gpa.free(walk);
    var n_walk: u32 = 0;
    for (t.tris.items, 0..) |tr, ti| {
        const a = t.pts.items[tr.v[0]];
        const b = t.pts.items[tr.v[1]];
        const c = t.pts.items[tr.v[2]];
        const g = P{ .x = (a.x + b.x + c.x) / 3, .y = (a.y + b.y + c.y) / 3 };
        var ok = g.x > lo.x and g.x < hi.x and g.y > lo.y and g.y < hi.y and cdt.orient(a, b, c) > 0;
        if (ok) {
            for (0..polys.polys.items.len) |pi| {
                if (polys.contains(pi, g, sliver)) {
                    ok = false;
                    break;
                }
            }
        }
        if (ok) {
            walk[ti] = n_walk;
            n_walk += 1;
        } else walk[ti] = none;
    }

    const vmap = try gpa.alloc(u32, t.pts.items.len);
    defer gpa.free(vmap);
    @memset(vmap, none);
    var verts: std.ArrayList(Vec2) = .empty;
    errdefer verts.deinit(gpa);
    const tris = try gpa.alloc(Tri, n_walk);
    errdefer gpa.free(tris);
    for (t.tris.items, 0..) |tr, ti| {
        if (walk[ti] == none) continue;
        var out: Tri = .{ .v = undefined, .n = undefined };
        for (0..3) |i| {
            const v = tr.v[i];
            if (vmap[v] == none) {
                vmap[v] = @intCast(verts.items.len);
                try verts.append(gpa, .{ .x = @floatCast(t.pts.items[v].x), .y = @floatCast(t.pts.items[v].y) });
            }
            out.v[i] = vmap[v];
            const nb = tr.n[i];
            if (nb != none and walk[nb] != none) {
                out.n[i] = walk[nb];
                if (tr.c[i] != 0) {
                    if (stats.leaks == 0) stats.leak_at = .{
                        .{ .x = @floatCast(t.pts.items[tr.v[i]].x), .y = @floatCast(t.pts.items[tr.v[i]].y) },
                        .{ .x = @floatCast(t.pts.items[tr.v[(i + 1) % 3]].x), .y = @floatCast(t.pts.items[tr.v[(i + 1) % 3]].y) },
                    };
                    stats.leaks += 1;
                }
            } else {
                out.n[i] = none;
            }
        }
        tris[walk[ti]] = out;
    }

    var mesh: Mesh = .{
        .gpa = gpa,
        .verts = try verts.toOwnedSlice(gpa),
        .tris = tris,
        .bounds = .{ .min = .{ .x = @floatCast(lo.x), .y = @floatCast(lo.y) }, .max = .{ .x = @floatCast(hi.x), .y = @floatCast(hi.y) } },
        .radius = s.agent_radius,
        .origin = .{},
        .cell = 64,
        .cols = 1,
        .rows = 1,
        .cell_start = &.{},
        .cell_tris = &.{},
        .corner = &.{},
    };
    errdefer mesh.deinit();
    try mesh.buildIndex();
    return mesh;
}

const Node = struct {
    root: Vec2,
    right: Vec2,
    left: Vec2,
    g: f32,
    f: f32,
    parent: u32,
    next: u32,
    from: u32,
    root_v: u32,
};

pub const SearchStats = struct { made: u32 = 0, dead_end: u32 = 0, narrow: u32 = 0, root_known: u32 = 0, pushes: u32 = 0 };

const tiny: f32 = 1e-5;

fn hit(r: Vec2, x: Vec2, a: Vec2, b: Vec2) Vec2 {
    const da = Mesh.cross(r, x, a);
    const db = Mesh.cross(r, x, b);
    const den = da - db;
    if (@abs(den) < 1e-12) return if (@abs(da) <= @abs(db)) a else b;
    const u = std.math.clamp(da / den, 0, 1);
    return a.add(b.sub(a).scale(u));
}

/// The search state of one thread. Make one per worker thread of the world; a query object is not
/// safe to share.
///
/// The search is Polyanya (Cui, Harabor, Grastien: Compromise-free Pathfinding on a Navigation Mesh,
/// IJCAI 2017). It finds the shortest any-angle path over the triangles with no second pass: the
/// corners of the path are the roots of the nodes on the way to the goal.
pub const Query = struct {
    gpa: std.mem.Allocator,
    mesh: *const Mesh,
    goal: Vec2 = .{},
    goal_tri: u32 = 0,
    root_g: []f32,
    root_stamp: []u32,
    gen: u32 = 0,
    nodes: std.ArrayList(Node) = .empty,
    heap: path_mod.Heap = .{},
    corners: std.ArrayList(Vec2) = .empty,
    near_d: f32 = 0,
    near_p: Vec2 = .{},
    near_node: u32 = none,
    succ: [8]u32 = undefined,
    n_succ: u32 = 0,
    /// What the last search did: nodes made, nodes refused as dead ends or too narrow, roots refused as dearer, queue pushes.
    stats: SearchStats = .{},

    pub fn init(gpa: std.mem.Allocator, mesh: *const Mesh) !Query {
        const n = mesh.verts.len;
        const root_g = try gpa.alloc(f32, n);
        errdefer gpa.free(root_g);
        const root_stamp = try gpa.alloc(u32, n);
        @memset(root_stamp, 0);
        return .{ .gpa = gpa, .mesh = mesh, .root_g = root_g, .root_stamp = root_stamp };
    }

    pub fn deinit(q: *Query) void {
        q.gpa.free(q.root_g);
        q.gpa.free(q.root_stamp);
        q.nodes.deinit(q.gpa);
        q.heap.deinit(q.gpa);
        q.corners.deinit(q.gpa);
    }

    pub fn bytes(q: *const Query) usize {
        return q.root_g.len * 8 + q.nodes.capacity * @sizeOf(Node) +
            q.heap.items.capacity * @sizeOf(path_mod.Heap.Item) + q.corners.capacity * @sizeOf(Vec2);
    }

    fn pointOnEdge(p: Vec2, a: Vec2, b: Vec2) bool {
        const len = a.dist(b);
        if (len == 0) return p.dist(a) < 1e-4;
        if (@abs(Mesh.cross(a, b, p)) / len > 1e-4) return false;
        const t = p.sub(a).dot(b.sub(a)) / (len * len);
        return t > -1e-4 and t < 1 + 1e-4;
    }

    fn entryEdge(q: *const Query, next: u32, from: u32) usize {
        const tr = q.mesh.tris[next];
        var j: usize = 0;
        while (j < 3 and tr.n[j] != from) j += 1;
        return j;
    }

    fn rootOnEdge(q: *const Query, root: Vec2, root_v: u32, next: u32, j: usize) bool {
        const tr = q.mesh.tris[next];
        if (root_v != none and (root_v == tr.v[j] or root_v == tr.v[
            (j + 1) %
                3
        ])) return true;
        return pointOnEdge(root, q.mesh.verts[tr.v[j]], q.mesh.verts[
            tr.v[
                (j +
                    1) % 3
            ]
        ]);
    }

    fn heuristic(root: Vec2, right: Vec2, left: Vec2, goal: Vec2, on_edge: bool) f32 {
        if (on_edge) return root.dist(goal);
        var gp = goal;
        const sr = Mesh.cross(right, left, root);
        const sg = Mesh.cross(right, left, goal);
        if ((sr > 0 and sg > 0) or (sr < 0 and sg < 0)) {
            const d = left.sub(right);
            const l2 = d.lengthSq();
            if (l2 > 0) {
                const foot = right.add(d.scale(goal.sub(right).dot(d) / l2));
                gp = foot.scale(2).sub(goal);
            }
        }
        if (Mesh.cross(root, right, gp) < 0) return root.dist(right) +
            right.dist(goal);
        if (Mesh.cross(root, left, gp) > 0) return root.dist(left) +
            left.dist(goal);
        return root.dist(gp);
    }

    fn deadEnd(q: *const Query, next: u32, from: u32) bool {
        const tr = q.mesh.tris[next];
        for (tr.n) |nb| {
            if (nb != none and nb != from) return false;
        }
        return true;
    }

    fn note(q: *Query, a: Vec2, b: Vec2, node: u32) void {
        const p = Mesh.closestOnSegment(a, b, q.goal);
        const d = p.dist(q.goal);
        if (d < q.near_d) {
            q.near_d = d;
            q.near_p = p;
            q.near_node = node;
        }
    }

    fn queue(q: *Query, o: struct { root: Vec2, root_v: u32, right: Vec2, left: Vec2, g: f32, parent: u32, next: u32, from: u32 }) bool {
        if (o.next == none) return false;
        const j = q.entryEdge(o.next, o.from);
        const on_edge = q.rootOnEdge(o.root, o.root_v, o.next, j);
        if (!on_edge and o.right.dist(o.left) < tiny) {
            q.stats.narrow += 1;
            return false;
        }
        if (o.next != q.goal_tri and q.deadEnd(o.next, o.from)) {
            q.stats.dead_end += 1;
            return false;
        }
        q.stats.made += 1;
        const f = o.g + heuristic(o.root, o.right, o.left, q.goal, on_edge);
        const id: u32 = @intCast(q.nodes.items.len);
        q.nodes.append(q.gpa, .{ .root = o.root, .right = o.right, .left = o.left, .g = o.g, .f = f, .parent = o.parent, .next = o.next, .from = o.from, .root_v = o.root_v }) catch return false;
        q.note(o.right, o.left, id);
        q.succ[q.n_succ] = id;
        q.n_succ += 1;
        return true;
    }

    fn queueFinal(q: *Query, root: Vec2, root_v: u32, g: f32, parent: u32) void {
        const f = g + root.dist(q.goal);
        const id: u32 = @intCast(q.nodes.items.len);
        q.nodes.append(q.gpa, .{ .root = root, .right = root, .left = root, .g = g, .f = f, .parent = parent, .next = none, .from = none, .root_v = root_v }) catch return;
        q.succ[q.n_succ] = id;
        q.n_succ += 1;
    }

    fn rootKnown(q: *Query, v: u32, g: f32) bool {
        const known = q.root_stamp[v] == q.gen and q.root_g[v] < g - tiny;
        if (known) q.stats.root_known += 1;
        return known;
    }

    fn setRoot(q: *Query, v: u32, g: f32) void {
        if (q.root_stamp[v] != q.gen or g < q.root_g[v]) {
            q.root_stamp[v] = q.gen;
            q.root_g[v] = g;
        }
    }

    fn flush(q: *Query) void {
        q.stats.pushes += q.n_succ;
        for (q.succ[0..q.n_succ]) |id| q.heap.push(q.gpa, .{ .f = q.nodes.items[id].f, .id = id }) catch return;
        q.n_succ = 0;
    }

    fn expand(q: *Query, id: u32) void {
        const mesh = q.mesh;
        const node = q.nodes.items[id];
        const tr = mesh.tris[node.next];
        const j = q.entryEdge(node.next, node.from);
        const v_r = tr.v[(j + 1) % 3];
        const v_l = tr.v[j];
        const v_w = tr.v[(j + 2) % 3];
        const er = mesh.verts[v_r];
        const el = mesh.verts[v_l];
        const w = mesh.verts[v_w];
        const nr = tr.n[(j + 1) % 3];
        const nl = tr.n[(j + 2) % 3];
        const root = node.root;
        const on_edge = q.rootOnEdge(root, node.root_v, node.next, j);

        if (node.next == q.goal_tri) {
            if (on_edge) {
                q.queueFinal(root, node.root_v, node.g, id);
            } else {
                const to_right = Mesh.cross(root, node.right, q.goal);
                const to_left = Mesh.cross(root, node.left, q.goal);
                if (to_right >= 0 and to_left <= 0) {
                    q.queueFinal(root, node.root_v, node.g, id);
                } else if (to_right < 0) {
                    q.queueFinal(node.right, none, node.g +
                        root.dist(node.right), id);
                } else {
                    q.queueFinal(node.left, none, node.g + root.dist(node.left), id);
                }
            }
            return;
        }

        if (on_edge) {
            _ = q.queue(.{ .root = root, .root_v = node.root_v, .right = er, .left = w, .g = node.g, .parent = id, .next = nr, .from = node.next });
            _ = q.queue(.{ .root = root, .root_v = node.root_v, .right = w, .left = el, .g = node.g, .parent = id, .next = nl, .from = node.next });
            return;
        }

        const right = node.right;
        const left = node.left;
        const cw_r = Mesh.cross(root, right, w);
        const cw_l = Mesh.cross(root, left, w);
        const slack_r = 1e-4 * root.dist(right);
        const slack_l = 1e-4 * root.dist(left);
        if (cw_r > slack_r and cw_l < -slack_l) {
            _ = q.queue(.{ .root = root, .root_v = node.root_v, .right = hit(root, right, er, w), .left = w, .g = node.g, .parent = id, .next = nr, .from = node.next });
            _ = q.queue(.{ .root = root, .root_v = node.root_v, .right = w, .left = hit(root, left, w, el), .g = node.g, .parent = id, .next = nl, .from = node.next });
        } else if (cw_r <= slack_r) {
            _ = q.queue(.{ .root = root, .root_v = node.root_v, .right = hit(root, right, w, el), .left = hit(root, left, w, el), .g = node.g, .parent = id, .next = nl, .from = node.next });
        } else {
            _ = q.queue(.{ .root = root, .root_v = node.root_v, .right = hit(root, right, er, w), .left = hit(root, left, er, w), .g = node.g, .parent = id, .next = nr, .from = node.next });
        }

        if (cw_r <= slack_r and mesh.corner[v_r] and right.dist(er) < 1e-3) {
            const g2 = node.g + root.dist(er);
            if (!q.rootKnown(v_r, g2)) {
                const a = q.queue(.{ .root = er, .root_v = v_r, .right = er, .left = w, .g = g2, .parent = id, .next = nr, .from = node.next });
                const b = q.queue(.{ .root = er, .root_v = v_r, .right = w, .left = hit(root, right, w, el), .g = g2, .parent = id, .next = nl, .from = node.next });
                if (a or b) q.setRoot(v_r, g2);
            }
        }
        if (cw_l >= -slack_l and mesh.corner[v_l] and left.dist(el) < 1e-3) {
            const g2 = node.g + root.dist(el);
            if (!q.rootKnown(v_l, g2)) {
                const a = q.queue(.{ .root = el, .root_v = v_l, .right = w, .left = el, .g = g2, .parent = id, .next = nl, .from = node.next });
                const b = q.queue(.{ .root = el, .root_v = v_l, .right = hit(root, left, er, w), .left = w, .g = g2, .parent = id, .next = nr, .from = node.next });
                if (a or b) q.setRoot(v_l, g2);
            }
        }
    }

    /// The shortest path the agent's center can take from `start` to `goal`, corners first to last. A start or
    /// goal outside the mesh moves to the nearest point of it. When the goal cannot be reached, the path ends at
    /// the reachable point nearest to it and `status` is `.partial`.
    pub fn findPath(q: *Query, start: Vec2, goal: Vec2, out: *Path) void {
        out.len = 0;
        out.status = .none;
        out.expanded = 0;
        const mesh = q.mesh;
        const s = mesh.snapTo(start) orelse return;
        const gl = mesh.snapTo(goal) orelse return;
        if (s.tri == gl.tri) {
            out.push(s.pos);
            out.push(gl.pos);
            out.status = .found;
            return;
        }
        q.gen +%= 1;
        if (q.gen == 0) {
            @memset(q.root_stamp, 0);
            q.gen = 1;
        }
        q.goal = gl.pos;
        q.goal_tri = gl.tri;
        q.stats = .{};
        q.nodes.clearRetainingCapacity();
        q.heap.items.clearRetainingCapacity();
        const first = mesh.closestOnTri(s.tri, gl.pos);
        q.near_d = first.dist(gl.pos);
        q.near_p = first;
        q.near_node = none;
        q.n_succ = 0;
        const tr0 = mesh.tris[s.tri];
        for (0..3) |i| {
            _ = q.queue(.{ .root = s.pos, .root_v = none, .right = mesh.verts[tr0.v[i]], .left = mesh.verts[
                tr0.v[
                    (i + 1) % 3
                ]
            ], .g = 0, .parent = none, .next = tr0.n[i], .from = s.tri });
        }
        var expanded: u32 = 0;
        q.flush();
        var chained: u32 = none;
        while (true) {
            var id = chained;
            if (id == none) {
                const it = q.heap.pop() orelse break;
                id = it.id;
            }
            const node = q.nodes.items[id];
            if (node.next == none) {
                out.expanded = expanded;
                q.collect(id, gl.pos, s.pos, out);
                out.status = .found;
                return;
            }
            expanded += 1;
            q.n_succ = 0;
            q.expand(id);
            chained = none;
            if (q.n_succ == 1) {
                const only = q.succ[0];
                const f = q.nodes.items[only].f;
                if (q.heap.items.items.len == 0 or f < q.heap.items.items[0].f) {
                    chained = only;
                    continue;
                }
            }
            q.flush();
        }
        out.expanded = expanded;
        q.collect(q.near_node, q.near_p, s.pos, out);
        out.status = .partial;
    }

    fn collect(q: *Query, last: u32, end: Vec2, start: Vec2, out: *Path) void {
        q.corners.clearRetainingCapacity();
        q.corners.append(q.gpa, end) catch return;
        var n = last;
        while (n != none) : (n = q.nodes.items[n].parent) {
            const r = q.nodes.items[n].root;
            const prev = q.corners.items[q.corners.items.len - 1];
            if (r.x != prev.x or r.y != prev.y) q.corners.append(q.gpa, r) catch {
                return;
            };
        }
        const prev = q.corners.items[q.corners.items.len - 1];
        if (prev.x != start.x or prev.y != start.y) q.corners.append(q.gpa, start) catch return;
        var i = q.corners.items.len;
        while (i > 0) : (i -= 1) out.push(q.corners.items[i - 1]);
    }

    /// The nearest point of the mesh to `p`; null for an empty mesh.
    pub fn nearestPoint(q: *Query, p: Vec2) ?Vec2 {
        return if (q.mesh.snapTo(p)) |s| s.pos else null;
    }

    /// Where a straight walk from `from` to `to` over the mesh meets a wall; null when the way is
    /// clear. A `from` outside the mesh moves to its nearest point first.
    pub fn raycast(q: *Query, from: Vec2, to: Vec2) ?Vec2 {
        const mesh = q.mesh;
        const s = mesh.snapTo(from) orelse return null;
        const dir = to.sub(s.pos);
        var t = s.tri;
        var steps: usize = 0;
        var came: u32 = none;
        while (steps < mesh.tris.len + 4) : (steps += 1) {
            const tr = mesh.tris[t];
            var tmin: f32 = std.math.inf(f32);
            var exit: usize = 3;
            for (0..3) |i| {
                const a = mesh.verts[tr.v[i]];
                const b = mesh.verts[tr.v[(i + 1) % 3]];
                const e = b.sub(a);
                const nrm = Vec2{ .x = e.y, .y = -e.x };
                const denom = nrm.dot(dir);
                if (denom <= 0) continue;
                const ti = nrm.dot(a.sub(s.pos)) / denom;
                if (ti < tmin or (ti == tmin and tr.n[i] != came)) {
                    tmin = ti;
                    exit = i;
                }
            }
            if (exit == 3 or tmin >= 1) return null;
            const nb = tr.n[exit];
            if (nb == none) return s.pos.add(dir.scale(@max(tmin, 0)));
            came = t;
            t = nb;
        }
        return null;
    }
};
