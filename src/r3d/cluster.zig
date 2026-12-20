//! Clustered forward lighting: the view frustum is cut into a 3D grid of clusters (froxels), and
//! every cluster gets the list of lights that reach it, so a fragment shades with the few lights
//! of its own cluster instead of all of them.
//!
//! Grid: `gx` x `gy` tiles of the screen (by NDC, so the grid follows the viewport size) and `gz`
//! depth slices that grow exponentially from the near plane to the far plane. A cluster's box is
//! the view-space box around its eight corners. A light reaches a cluster when its bounding sphere
//! (`lights.boundingSphere`) touches that box. A cluster keeps at most `max_per_cluster` lights, in
//! ascending light order; further lights are dropped and counted in `Bins.overflow`.
//!
//! Data layout, the same for both ways of binning: `counts[cluster]` and
//! `indices[cluster * max_per_cluster + i]`, with cluster = (z * gy + y) * gx + x. On a backend
//! with compute shaders (`cluster.glsl`, one thread per cluster) the two arrays are written into
//! one R32UI image by the GPU. Elsewhere `binCpu` fills them and the renderer uploads them. The
//! fragment shader reads that image as a texture, so there is one lighting shader.
//!
//! The image is `list_width` (`max_per_cluster` + 1) texels wide and `2 * clusters` rows high: row
//! `c` holds the lights of cluster `c` and, in its last texel, their count; row `clusters + c` the
//! same for the decals (`binDecalsCpu`: a decal is a box, and reaches a cluster when the boxes
//! overlap). One image serves both, as a fragment shader may bind only 16 textures on OpenGL 4.1.
const std = @import("std");
const m3 = @import("../math3d.zig");
const lights_mod = @import("lights.zig");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;

pub const gx = 16;
pub const gy = 9;
pub const gz = 24;
pub const clusters = gx * gy * gz;
pub const max_per_cluster = 64;
/// Texels per row of the list image: the indices, then the count.
pub const list_width = max_per_cluster + 1;

/// What the grid depends on: the camera.
pub const View = struct {
    view: Mat4,
    near: f32,
    far: f32,
    /// Half extents of the near-plane... per unit depth for a perspective camera (tan of the half
    /// angles); half width and height in metres for an orthographic one.
    half_x: f32,
    half_y: f32,
    ortho: bool = false,

    pub fn perspective(view: Mat4, fov_y: f32, aspect: f32, near: f32, far: f32) View {
        const ty = @tan(fov_y * 0.5);
        return .{ .view = view, .near = near, .far = far, .half_x = ty * aspect, .half_y = ty };
    }

    /// Depth (positive, along the view direction) of the boundary before slice `k` (0..gz).
    pub fn sliceDepth(v: View, k: u32) f32 {
        return v.near * std.math.pow(f32, v.far / v.near, @as(f32, @floatFromInt(k)) / gz);
    }

    /// The slice a view depth falls into, clamped to the grid.
    pub fn sliceOf(v: View, depth: f32) u32 {
        const s = @log(@max(depth, v.near) / v.near) / @log(v.far / v.near) * gz;
        return @intFromFloat(std.math.clamp(@floor(s), 0, gz - 1));
    }

    fn corner(v: View, nx: f32, ny: f32, z: f32) Vec3 {
        if (v.ortho) return .{ .x = nx * v.half_x, .y = ny * v.half_y, .z = -z };
        return .{ .x = nx * v.half_x * z, .y = ny * v.half_y * z, .z = -z };
    }

    /// The view-space box of cluster (ix, iy, iz).
    pub fn bounds(v: View, ix: u32, iy: u32, iz: u32) Aabb {
        const x0 = @as(f32, @floatFromInt(ix)) / gx * 2 - 1;
        const x1 = @as(f32, @floatFromInt(ix + 1)) / gx * 2 - 1;
        const y0 = @as(f32, @floatFromInt(iy)) / gy * 2 - 1;
        const y1 = @as(f32, @floatFromInt(iy + 1)) / gy * 2 - 1;
        const z0 = v.sliceDepth(iz);
        const z1 = v.sliceDepth(iz + 1);
        var b = Aabb{};
        for ([_]f32{ x0, x1 }) |x| for ([_]f32{ y0, y1 }) |y| for ([_]f32{ z0, z1 }) |z| b.grow(v.corner(x, y, z));
        return b;
    }
};

pub fn sphereHitsAabb(c: Vec3, r: f32, b: Aabb) bool {
    const p = Vec3{
        .x = std.math.clamp(c.x, b.min.x, b.max.x),
        .y = std.math.clamp(c.y, b.min.y, b.max.y),
        .z = std.math.clamp(c.z, b.min.z, b.max.z),
    };
    return p.sub(c).lengthSq() <= r * r;
}

pub const Bins = struct {
    counts: []u32,
    indices: []u32,
    /// Lights that did not fit in a full cluster, summed over clusters.
    overflow: u32 = 0,

    pub fn alloc(gpa: std.mem.Allocator) !Bins {
        return .{
            .counts = try gpa.alloc(u32, clusters),
            .indices = try gpa.alloc(u32, clusters * max_per_cluster),
        };
    }

    pub fn free(b: *Bins, gpa: std.mem.Allocator) void {
        gpa.free(b.counts);
        gpa.free(b.indices);
    }

    pub fn clear(b: *Bins) void {
        @memset(b.counts, 0);
        b.overflow = 0;
    }

    pub fn list(b: *const Bins, cluster: usize) []const u32 {
        return b.indices[cluster * max_per_cluster ..][0..b.counts[cluster]];
    }

    pub fn eql(a: *const Bins, o: *const Bins) bool {
        if (a.overflow != o.overflow) return false;
        for (0..clusters) |i| if (!std.mem.eql(u32, a.list(i), o.list(i))) return false;
        return true;
    }
};

/// Cluster boxes for one camera, computed once and used for every light.
pub const Boxes = struct {
    b: [clusters]Aabb,

    pub fn init(v: View) Boxes {
        var s: Boxes = undefined;
        for (0..gz) |iz| for (0..gy) |iy| for (0..gx) |ix| {
            s.b[(iz * gy + iy) * gx + ix] = v.bounds(@intCast(ix), @intCast(iy), @intCast(iz));
        };
        return s;
    }
};

/// The reference: every cluster against every light, in light order. Slow, obviously right.
pub fn binReference(v: View, lights: []const lights_mod.Packed, out: *Bins) void {
    out.clear();
    for (0..clusters) |ci| {
        const iz = ci / (gx * gy);
        const iy = (ci / gx) % gy;
        const ix = ci % gx;
        const box = v.bounds(@intCast(ix), @intCast(iy), @intCast(iz));
        for (lights, 0..) |l, li| {
            const s = lights_mod.boundingSphere(l);
            const c = v.view.transformPoint(s.center);
            if (!sphereHitsAabb(c, s.radius, box)) continue;
            if (out.counts[ci] < max_per_cluster) {
                out.indices[ci * max_per_cluster + out.counts[ci]] = @intCast(li);
                out.counts[ci] += 1;
            } else out.overflow += 1;
        }
    }
}

/// The CPU fallback: light by light, each against the clusters inside the slice and tile range its
/// sphere can reach. Gives exactly the result of `binReference`.
pub fn binCpu(v: View, boxes: *const Boxes, lights: []const lights_mod.Packed, out: *Bins) void {
    const Ctx = struct {
        lights: []const lights_mod.Packed,
        fn sphere(c: @This(), i: usize) Sphere {
            const s = lights_mod.boundingSphere(c.lights[i]);
            return .{ .center = s.center, .radius = s.radius };
        }
        fn hits(_: @This(), _: usize, c: Vec3, r: f32, b: Aabb) bool {
            return sphereHitsAabb(c, r, b);
        }
    };
    binItems(v, boxes, lights.len, Ctx{ .lights = lights }, out);
}

pub const Sphere = struct { center: Vec3, radius: f32 };

/// The loop of `binCpu`, for anything that has a bounding sphere (to find the clusters it may reach) and an exact test
/// against a cluster's view-space box: `ctx.sphere(i)` and `ctx.hits(i, centre in view space, radius, box)`.
fn binItems(v: View, boxes: *const Boxes, n: usize, ctx: anytype, out: *Bins) void {
    out.clear();
    for (0..n) |li| {
        const s = ctx.sphere(li);
        const c = v.view.transformPoint(s.center);
        const r = s.radius;
        const d_near = -c.z - r;
        const d_far = -c.z + r;
        if (d_far < v.near or d_near > v.far) continue;
        const z0 = if (d_near <= v.near) 0 else v.sliceOf(d_near);
        const z1 = v.sliceOf(d_far);
        var rx = [2]f32{ -std.math.inf(f32), std.math.inf(f32) };
        var ry = [2]f32{ -std.math.inf(f32), std.math.inf(f32) };
        if (!v.ortho and d_near > 1e-3) {
            // The NDC extent of the sphere: the extremes of x / z lie at the nearest or farthest depth.
            const lo_z = @max(d_near, v.near);
            rx = ndcRange(c.x - r, c.x + r, lo_z, d_far, v.half_x);
            ry = ndcRange(c.y - r, c.y + r, lo_z, d_far, v.half_y);
        }
        const ratio = std.math.pow(f32, v.far / v.near, 1.0 / @as(f32, gz));
        var iz = z0;
        while (iz <= z1) : (iz += 1) {
            for (0..gy) |iy| {
                if (!tileMayHit(ry, @intCast(iy), gy, ratio)) continue;
                for (0..gx) |ix| {
                    if (!tileMayHit(rx, @intCast(ix), gx, ratio)) continue;
                    const ci = (iz * gy + iy) * gx + ix;
                    if (!ctx.hits(li, c, r, boxes.b[ci])) continue;
                    if (out.counts[ci] < max_per_cluster) {
                        out.indices[ci * max_per_cluster + out.counts[ci]] = @intCast(li);
                        out.counts[ci] += 1;
                    } else out.overflow += 1;
                }
            }
        }
    }
}

/// A decal's box in the world: its centre and its three half axes (each the direction of an axis times the half extent).
pub const DecalBox = struct {
    center: Vec3,
    ax: Vec3,
    ay: Vec3,
    az: Vec3,

    pub fn radius(d: DecalBox) f32 {
        return d.ax.add(d.ay).add(d.az).length();
    }

    fn bound(d: DecalBox) Sphere {
        return .{ .center = d.center, .radius = @max(@max(d.ax.add(d.ay).add(d.az).length(), d.ax.add(d.ay).sub(d.az).length()), @max(d.ax.sub(d.ay).add(d.az).length(), d.ax.sub(d.ay).sub(d.az).length())) };
    }
};

/// Whether a box with the given centre and half axes (all in the same space) and an axis aligned box overlap: the
/// separating axis test over the three faces of each box and the nine cross products of their edges. Mirrored in
/// `cluster.glsl`.
pub fn obbHitsAabb(c: Vec3, a0: Vec3, a1: Vec3, a2: Vec3, b: Aabb) bool {
    const bc = b.center();
    const hb = b.extents();
    const d = c.sub(bc);
    const axes = [3]Vec3{ a0, a1, a2 };
    // The faces of the aabb.
    const ex = @abs(a0.x) + @abs(a1.x) + @abs(a2.x);
    const ey = @abs(a0.y) + @abs(a1.y) + @abs(a2.y);
    const ez = @abs(a0.z) + @abs(a1.z) + @abs(a2.z);
    if (@abs(d.x) > hb.x + ex or @abs(d.y) > hb.y + ey or @abs(d.z) > hb.z + ez) return false;
    // The faces of the obb.
    for (axes) |a| {
        const l = a.length();
        if (l < 1e-6) continue;
        const u = a.scale(1.0 / l);
        const rb = hb.x * @abs(u.x) + hb.y * @abs(u.y) + hb.z * @abs(u.z);
        if (@abs(u.dot(d)) > l + rb) return false;
    }
    // The edges against the edges.
    const unit = [3]Vec3{ Vec3.right, Vec3.up, .{ .z = 1 } };
    for (unit) |e| for (axes) |a| {
        const n = e.cross(a);
        const nl = n.length();
        if (nl < 1e-6) continue;
        const nn = n.scale(1.0 / nl);
        const ro = @abs(nn.dot(a0)) + @abs(nn.dot(a1)) + @abs(nn.dot(a2));
        const rb = hb.x * @abs(nn.x) + hb.y * @abs(nn.y) + hb.z * @abs(nn.z);
        if (@abs(nn.dot(d)) > ro + rb) return false;
    };
    return true;
}

fn viewBox(v: View, d: DecalBox) struct { c: Vec3, a0: Vec3, a1: Vec3, a2: Vec3 } {
    return .{ .c = v.view.transformPoint(d.center), .a0 = v.view.transformDir(d.ax), .a1 = v.view.transformDir(d.ay), .a2 = v.view.transformDir(d.az) };
}

fn decalHits(v: View, d: DecalBox, b: Aabb) bool {
    const vb = viewBox(v, d);
    return obbHitsAabb(vb.c, vb.a0, vb.a1, vb.a2, b);
}

/// Bins decals into clusters: every cluster gets the decals whose box overlaps its box, in ascending decal order, at most
/// `max_per_cluster`; the rest are counted in `out.overflow`.
pub fn binDecalsCpu(v: View, boxes: *const Boxes, decals: []const DecalBox, out: *Bins) void {
    const Ctx = struct {
        v: View,
        decals: []const DecalBox,
        fn sphere(c: @This(), i: usize) Sphere {
            return c.decals[i].bound();
        }
        fn hits(c: @This(), i: usize, _: Vec3, _: f32, b: Aabb) bool {
            return decalHits(c.v, c.decals[i], b);
        }
    };
    binItems(v, boxes, decals.len, Ctx{ .v = v, .decals = decals }, out);
}

/// The reference for `binDecalsCpu`: every cluster against every decal.
pub fn binDecalsReference(v: View, decals: []const DecalBox, out: *Bins) void {
    out.clear();
    for (0..clusters) |ci| {
        const box = v.bounds(@intCast(ci % gx), @intCast((ci / gx) % gy), @intCast(ci / (gx * gy)));
        for (decals, 0..) |d, di| {
            if (!decalHits(v, d, box)) continue;
            if (out.counts[ci] < max_per_cluster) {
                out.indices[ci * max_per_cluster + out.counts[ci]] = @intCast(di);
                out.counts[ci] += 1;
            } else out.overflow += 1;
        }
    }
}

/// Writes the lists of `lights` (rows 0 to `clusters`) and, when `decals` is not null, of the decals (the rows after) in the
/// layout of the list image: `list_width` texels a row, the count last. `dst` has `clusters * list_width` texels for the
/// lights alone, twice that with decals.
pub fn packLists(lights: *const Bins, decals: ?*const Bins, dst: []u32) void {
    for (0..clusters) |ci| {
        const row = dst[ci * list_width ..][0..list_width];
        @memcpy(row[0..max_per_cluster], lights.indices[ci * max_per_cluster ..][0..max_per_cluster]);
        row[max_per_cluster] = lights.counts[ci];
    }
    if (decals) |dc| for (0..clusters) |ci| {
        const row = dst[(clusters + ci) * list_width ..][0..list_width];
        @memcpy(row[0..max_per_cluster], dc.indices[ci * max_per_cluster ..][0..max_per_cluster]);
        row[max_per_cluster] = dc.counts[ci];
    };
}

/// The smallest and largest value of x / z (in units of the half extent) over x in [lo, hi] and
/// z in [z_near, z_far].
fn ndcRange(lo: f32, hi: f32, z_near: f32, z_far: f32, half: f32) [2]f32 {
    const a = lo / z_near;
    const b = lo / z_far;
    const c = hi / z_near;
    const d = hi / z_far;
    return .{ @min(@min(a, b), @min(c, d)) / half, @max(@max(a, b), @max(c, d)) / half };
}

/// Whether tile `i` of `n` can contain a point of a sphere with NDC extent `r`. The box of a
/// cluster is the box around the corners of its frustum cell, so it reaches `ratio` (the depth
/// ratio of one slice) beyond the cell's NDC edges; the tile range is widened to match.
fn tileMayHit(r: [2]f32, i: u32, n: u32, ratio: f32) bool {
    const nf: f32 = @floatFromInt(n);
    const e0 = @as(f32, @floatFromInt(i)) / nf * 2 - 1;
    const e1 = @as(f32, @floatFromInt(i + 1)) / nf * 2 - 1;
    const lo = @min(e0 * ratio, e0 / ratio) - 1e-4;
    const hi = @max(e1 * ratio, e1 / ratio) + 1e-4;
    return r[1] >= lo and r[0] <= hi;
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

fn randomLights(rng: *std.Random.DefaultPrng, out: []lights_mod.Packed, spread: f32) void {
    const r = rng.random();
    for (out) |*l| {
        const pos = Vec3.v((r.float(f32) - 0.5) * spread, r.float(f32) * 6 - 0.5, -r.float(f32) * spread * 0.8);
        if (r.boolean()) {
            l.* = lights_mod.packPoint(pos, .{ .range = 0.5 + r.float(f32) * 8, .intensity = 5 }, -1);
        } else {
            const dir = (Vec3{ .x = r.float(f32) - 0.5, .y = -r.float(f32), .z = r.float(f32) - 0.5 }).normalized();
            l.* = lights_mod.packSpot(pos, dir, .{ .range = 2 + r.float(f32) * 12, .outer_deg = 10 + r.float(f32) * 55, .inner_deg = 5 }, -1);
        }
    }
}

fn testView() View {
    const view = Mat4.lookAt(Vec3.v(0, 2, 6), Vec3.v(0, 1, -10), Vec3.up);
    return View.perspective(view, 1.0, 16.0 / 9.0, 0.1, 80);
}

test "cluster: the CPU fallback matches the brute-force reference on random light sets" {
    var rng = std.Random.DefaultPrng.init(0x5eed);
    const v = testView();
    const boxes = try testing.allocator.create(Boxes);
    defer testing.allocator.destroy(boxes);
    boxes.* = Boxes.init(v);
    var a = try Bins.alloc(testing.allocator);
    defer a.free(testing.allocator);
    var b = try Bins.alloc(testing.allocator);
    defer b.free(testing.allocator);
    const counts = [_]usize{ 0, 1, 7, 100, 400, 1000 };
    for (counts) |n| {
        const ls = try testing.allocator.alloc(lights_mod.Packed, n);
        defer testing.allocator.free(ls);
        randomLights(&rng, ls, 60);
        binReference(v, ls, &a);
        binCpu(v, boxes, ls, &b);
        try testing.expect(a.eql(&b));
    }
}

test "cluster: a light lands in exactly the clusters its sphere touches, and overflow is counted" {
    const v = testView();
    var a = try Bins.alloc(testing.allocator);
    defer a.free(testing.allocator);
    // One point light straight ahead, 10 m away, range 1: only clusters around the screen centre.
    const one = [_]lights_mod.Packed{lights_mod.packPoint(Vec3.v(0, 2, -4), .{ .range = 1 }, -1)};
    binReference(v, &one, &a);
    var hit: usize = 0;
    for (0..clusters) |i| hit += a.counts[i];
    try testing.expect(hit > 0 and hit < 120);
    const ci = blk: {
        const z = v.sliceOf(10);
        break :blk (z * gy + gy / 2) * gx + gx / 2;
    };
    try testing.expectEqual(@as(u32, 1), a.counts[ci]);
    // 100 lights on one spot: a cluster keeps 64, the rest overflow.
    var many: [100]lights_mod.Packed = undefined;
    for (&many) |*l| l.* = lights_mod.packPoint(Vec3.v(0, 2, -4), .{ .range = 1 }, -1);
    binReference(v, &many, &a);
    try testing.expectEqual(@as(u32, max_per_cluster), a.counts[ci]);
    try testing.expect(a.overflow >= 36);
    // The kept lights are the first ones, in order.
    for (a.list(ci), 0..) |li, k| try testing.expectEqual(@as(u32, @intCast(k)), li);
}

test "cluster: slices grow exponentially and cover near to far" {
    const v = testView();
    try testing.expectApproxEqAbs(v.near, v.sliceDepth(0), 1e-6);
    try testing.expectApproxEqAbs(v.far, v.sliceDepth(gz), 1e-2);
    var prev: f32 = 0;
    for (0..gz + 1) |k| {
        const d = v.sliceDepth(@intCast(k));
        try testing.expect(d > prev);
        prev = d;
    }
    for (0..gz) |k| {
        const mid = (v.sliceDepth(@intCast(k)) + v.sliceDepth(@intCast(k + 1))) * 0.5;
        try testing.expectEqual(@as(u32, @intCast(k)), v.sliceOf(mid));
    }
}

fn randomDecals(rng: *std.Random.DefaultPrng, out: []DecalBox, spread: f32) void {
    const r = rng.random();
    for (out) |*d| {
        const rot = m3.Quat.fromEuler(r.float(f32) * 6.28, r.float(f32) * 6.28, r.float(f32) * 6.28);
        const h = Vec3.v(0.2 + r.float(f32) * 3, 0.05 + r.float(f32) * 1.5, 0.2 + r.float(f32) * 3);
        d.* = .{
            .center = Vec3.v((r.float(f32) - 0.5) * spread, r.float(f32) * 6 - 0.5, -r.float(f32) * spread * 0.8),
            .ax = rot.rotate(Vec3.right).scale(h.x),
            .ay = rot.rotate(Vec3.up).scale(h.y),
            .az = rot.rotate(.{ .z = 1 }).scale(h.z),
        };
    }
}

test "cluster: the decal binning matches the brute-force reference on random boxes" {
    var rng = std.Random.DefaultPrng.init(0xdec41);
    const v = testView();
    const boxes = try testing.allocator.create(Boxes);
    defer testing.allocator.destroy(boxes);
    boxes.* = Boxes.init(v);
    var a = try Bins.alloc(testing.allocator);
    defer a.free(testing.allocator);
    var b = try Bins.alloc(testing.allocator);
    defer b.free(testing.allocator);
    for ([_]usize{ 0, 1, 9, 120, 500 }) |n| {
        const ds = try testing.allocator.alloc(DecalBox, n);
        defer testing.allocator.free(ds);
        randomDecals(&rng, ds, 60);
        binDecalsReference(v, ds, &a);
        binDecalsCpu(v, boxes, ds, &b);
        try testing.expect(a.eql(&b));
    }
}

test "cluster: a flat decal reaches fewer clusters than the sphere around it" {
    const v = testView();
    var a = try Bins.alloc(testing.allocator);
    defer a.free(testing.allocator);
    // A 6 m x 0.2 m x 6 m slab on the floor, 12 m ahead of the camera.
    const slab = DecalBox{ .center = Vec3.v(0, 0, -6), .ax = Vec3.v(3, 0, 0), .ay = Vec3.v(0, 0.1, 0), .az = Vec3.v(0, 0, 3) };
    binDecalsReference(v, &.{slab}, &a);
    var obb: usize = 0;
    for (0..clusters) |i| obb += a.counts[i];
    const ball = [_]lights_mod.Packed{lights_mod.packPoint(slab.center, .{ .range = slab.radius() }, -1)};
    binReference(v, &ball, &a);
    var sph: usize = 0;
    for (0..clusters) |i| sph += a.counts[i];
    try testing.expect(obb > 0);
    try testing.expect(obb < sph);
}

test "cluster: packLists puts the count last in each row and the decals after the lights" {
    var l = try Bins.alloc(testing.allocator);
    defer l.free(testing.allocator);
    var d = try Bins.alloc(testing.allocator);
    defer d.free(testing.allocator);
    l.clear();
    d.clear();
    l.indices[7 * max_per_cluster] = 5;
    l.counts[7] = 1;
    d.indices[7 * max_per_cluster] = 9;
    d.indices[7 * max_per_cluster + 1] = 11;
    d.counts[7] = 2;
    const dst = try testing.allocator.alloc(u32, 2 * clusters * list_width);
    defer testing.allocator.free(dst);
    packLists(&l, &d, dst);
    try testing.expectEqual(@as(u32, 5), dst[7 * list_width]);
    try testing.expectEqual(@as(u32, 1), dst[7 * list_width + max_per_cluster]);
    try testing.expectEqual(@as(u32, 11), dst[(clusters + 7) * list_width + 1]);
    try testing.expectEqual(@as(u32, 2), dst[(clusters + 7) * list_width + max_per_cluster]);
    try testing.expectEqual(@as(u32, 0), dst[(clusters + 8) * list_width + max_per_cluster]);
}
