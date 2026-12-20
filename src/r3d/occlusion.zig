//! Occlusion culling of the meshes of a view: a mesh is left out when the large opaque meshes in front of it
//! cover all of it.
//!
//! The big opaque meshes of the frame are rasterised into a small depth buffer on the CPU from the camera that
//! draws the frame, then a max-depth pyramid (a hierarchical Z, "farthest depth of the occluder in this
//! block") is built from it, and the bounds of every mesh are tested against the pyramid before the mesh is
//! sorted into a draw list. The buffer is made from the current frame's own matrices, so there is no history to
//! reproject: a camera cut, a fast turn or a moving occluder needs no special case, and the result is the same
//! on every graphics backend (nothing is read back from the GPU).
//!
//! The test never culls what can show. Three things keep it conservative:
//!  - A texel counts as covered when the texel's centre is inside an occluder triangle, and the buffer is then
//!    filtered with a 3 x 3 maximum: a texel whose neighbour is empty becomes empty (the occluder's outline is
//!    eroded by one texel), and a covered texel takes the farthest depth of its neighbours (a slanted occluder
//!    is as far away as it gets anywhere in the texel).
//!  - A mesh is tested by the nearest depth of its bounds against every texel its screen rectangle touches
//!    (pyramid level chosen so that the rectangle covers at most 2 x 2 texels), with a small margin in front of
//!    the occluder so that a mesh standing against a wall stays drawn.
//!  - A mesh whose bounds reach the near plane, and every triangle that is only partly in front of the near
//!    plane (it is clipped), count as in view.
const std = @import("std");
const m3 = @import("../math3d.zig");
const fileio = @import("../fileio.zig");

const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const alloc = fileio.alloc;

/// Which faces a surface leaves out, as the cull mode of a pipeline does: `.back` keeps the counter-clockwise faces.
pub const Side = enum { back, front, both };

/// A depth that no occluder reached: anything is in front of it.
const empty = std.math.inf(f32);
const max_levels = 12;
/// Texels of buffer around the screen on every side. An occluder that goes off the screen covers them too, so the
/// filter erodes it at its own outline only, not at the edge of the screen.
const guard: u32 = 1;

pub const Rect = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    /// The least depth of the box: view distance for a perspective view, depth 0 to 1 for an orthographic one.
    near: f32,
    /// A corner is at or behind the near plane: no rectangle.
    crosses_near: bool,
};

/// The depth buffer and its pyramid. Level 0 is `w` x `h`; each level halves the one before, rounding up.
var width: u32 = 0;
var height: u32 = 0;
var ortho: bool = false;
var level_w: [max_levels]u32 = @splat(0);
var level_h: [max_levels]u32 = @splat(0);
var levels: [max_levels][]f32 = @splat(&.{});
var n_levels: u32 = 0;
var scratch: []f32 = &.{};

fn freeAll() void {
    for (&levels) |*l| {
        if (l.len > 0) alloc.free(l.*);
        l.* = &.{};
    }
    if (scratch.len > 0) alloc.free(scratch);
    scratch = &.{};
    width = 0;
    height = 0;
    n_levels = 0;
}

pub fn shutdown() void {
    freeAll();
}

/// Sizes the buffer (`w` x `h` texels) and clears it. `is_ortho` says which depth the triangles carry.
pub fn begin(w: u32, h: u32, is_ortho: bool) void {
    ortho = is_ortho;
    if (w != width or h != height) {
        freeAll();
        width = w;
        height = h;
        var lw = w + 2 * guard;
        var lh = h + 2 * guard;
        var i: u32 = 0;
        while (true) {
            level_w[i] = lw;
            level_h[i] = lh;
            levels[i] = alloc.alloc(f32, @as(usize, lw) * lh) catch @panic("oom");
            i += 1;
            if ((lw == 1 and lh == 1) or i == max_levels) break;
            lw = (lw + 1) / 2;
            lh = (lh + 1) / 2;
        }
        n_levels = i;
        scratch = alloc.alloc(f32, @as(usize, level_w[0]) * level_h[0]) catch @panic("oom");
    }
    @memset(levels[0], empty);
}

/// A vertex in clip space (x, y, z, w) of a depth 0 to 1 projection.
pub const Clip = [4]f32;

fn lerpClip(a: Clip, b: Clip, t: f32) Clip {
    return .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t };
}

/// Rasterises one triangle into level 0: the nearest depth wins. `side` is the faces that count as the
/// surface (a one-sided mesh occludes only from its front, counter-clockwise on the screen).
pub fn triangle(a: Clip, b: Clip, c: Clip, side: Side) void {
    // Clip against the near plane (clip z >= 0): up to four vertices come out.
    var poly: [4]Clip = undefined;
    var n: usize = 0;
    const v = [3]Clip{ a, b, c };
    for (0..3) |i| {
        const p = v[i];
        const q = v[(i + 1) % 3];
        const p_in = p[2] >= 0;
        const q_in = q[2] >= 0;
        if (p_in) {
            poly[n] = p;
            n += 1;
        }
        if (p_in != q_in) {
            const t = p[2] / (p[2] - q[2]);
            poly[n] = lerpClip(p, q, t);
            n += 1;
        }
    }
    if (n < 3) return;
    for (1..n - 1) |i| fill(poly[0], poly[i], poly[i + 1], side);
}

const Vert = struct { x: f64, y: f64, attr: f32 };

fn project(p: Clip) Vert {
    const w: f64 = p[3];
    const inv = 1.0 / w;
    const fw: f64 = @floatFromInt(width);
    const fh: f64 = @floatFromInt(height);
    return .{
        .x = (@as(f64, p[0]) * inv * 0.5 + 0.5) * fw + guard,
        .y = (0.5 - @as(f64, p[1]) * inv * 0.5) * fh + guard,
        .attr = if (ortho) p[2] else @floatCast(inv),
    };
}

fn fill(a: Clip, b: Clip, c: Clip, side: Side) void {
    // A vertex at the near plane of a perspective view has w = near > 0; w <= 0 cannot come out of the clip.
    if (!ortho and (a[3] <= 0 or b[3] <= 0 or c[3] <= 0)) return;
    const v0 = project(a);
    var v1 = project(b);
    var v2 = project(c);
    var area = (v1.x - v0.x) * (v2.y - v0.y) - (v2.x - v0.x) * (v1.y - v0.y);
    if (!std.math.isFinite(area) or @abs(area) < 1e-9) return;
    // Counter-clockwise in clip space is clockwise in rows that count downwards, so area < 0.
    const front = area < 0;
    switch (side) {
        .back => if (!front) return,
        .front => if (front) return,
        .both => {},
    }
    if (area < 0) {
        std.mem.swap(Vert, &v1, &v2);
        area = -area;
    }
    const min_x = @min(v0.x, @min(v1.x, v2.x));
    const max_x = @max(v0.x, @max(v1.x, v2.x));
    const min_y = @min(v0.y, @min(v1.y, v2.y));
    const max_y = @max(v0.y, @max(v1.y, v2.y));
    // Texel centres at x + 0.5.
    const x_lo: i64 = @max(0, @as(i64, @intFromFloat(@floor(min_x - 0.5))));
    const x_hi: i64 = @min(@as(i64, level_w[0]) - 1, @as(i64, @intFromFloat(@ceil(max_x - 0.5))));
    const y_lo: i64 = @max(0, @as(i64, @intFromFloat(@floor(min_y - 0.5))));
    const y_hi: i64 = @min(@as(i64, level_h[0]) - 1, @as(i64, @intFromFloat(@ceil(max_y - 0.5))));
    if (x_lo > x_hi or y_lo > y_hi) return;

    // Edge i is opposite vertex i. The value at a point is the area of the triangle it makes with the edge;
    // it is positive inside. Set up in doubles from the first texel centre: the values on the screen are
    // small even when the triangle's coordinates are not.
    const e_v = [3][2]Vert{ .{ v1, v2 }, .{ v2, v0 }, .{ v0, v1 } };
    var step_x: [3]f32 = undefined;
    var step_y: [3]f32 = undefined;
    var row0: [3]f64 = undefined;
    var tol: [3]f32 = undefined;
    const cx: f64 = @as(f64, @floatFromInt(x_lo)) + 0.5;
    const cy: f64 = @as(f64, @floatFromInt(y_lo)) + 0.5;
    for (0..3) |i| {
        const p = e_v[i][0];
        const q = e_v[i][1];
        const dx = q.x - p.x;
        const dy = q.y - p.y;
        // e(x, y) = dx * (y - p.y) - dy * (x - p.x)
        step_x[i] = @floatCast(-dy);
        step_y[i] = @floatCast(dx);
        row0[i] = dx * (cy - p.y) - dy * (cx - p.x);
        // A texel centre within a thousandth of a texel of an edge counts as inside, so that two triangles
        // that share an edge leave no gap.
        tol[i] = @floatCast((@abs(dx) + @abs(dy)) * 1e-3);
    }
    const inv_area: f32 = @floatCast(1.0 / area);
    const at = [3]f32{ v0.attr, v1.attr, v2.attr };
    const buf = levels[0];
    var y = y_lo;
    while (y <= y_hi) : (y += 1) {
        const dy: f64 = @floatFromInt(y - y_lo);
        var e0: f32 = @floatCast(row0[0] + dy * step_y[0]);
        var e1: f32 = @floatCast(row0[1] + dy * step_y[1]);
        var e2: f32 = @floatCast(row0[2] + dy * step_y[2]);
        var x = x_lo;
        const row = @as(usize, @intCast(y)) * level_w[0];
        while (x <= x_hi) : (x += 1) {
            if (e0 >= -tol[0] and e1 >= -tol[1] and e2 >= -tol[2]) {
                const att = (e0 * at[0] + e1 * at[1] + e2 * at[2]) * inv_area;
                const d = if (ortho) att else 1.0 / att;
                const idx = row + @as(usize, @intCast(x));
                if (d >= 0 and d < buf[idx]) buf[idx] = d;
            }
            e0 += step_x[0];
            e1 += step_x[1];
            e2 += step_x[2];
        }
    }
}

/// Filters level 0 and builds the rest of the pyramid. Call once after the last `triangle`.
pub fn finish() void {
    const w: usize = level_w[0];
    const h: usize = level_h[0];
    const buf = levels[0];
    // 3 x 3 maximum, rows first. Texels past the edge of the buffer repeat the edge.
    for (0..h) |y| for (0..w) |x| {
        const l = buf[y * w + (if (x > 0) x - 1 else x)];
        const r = buf[y * w + (if (x + 1 < w) x + 1 else x)];
        scratch[y * w + x] = @max(buf[y * w + x], @max(l, r));
    };
    for (0..h) |y| for (0..w) |x| {
        const up = scratch[(if (y > 0) y - 1 else y) * w + x];
        const dn = scratch[(if (y + 1 < h) y + 1 else y) * w + x];
        buf[y * w + x] = @max(scratch[y * w + x], @max(up, dn));
    };
    for (1..n_levels) |i| {
        const sw: usize = level_w[i - 1];
        const sh: usize = level_h[i - 1];
        const dw: usize = level_w[i];
        const dh: usize = level_h[i];
        const src = levels[i - 1];
        const dst = levels[i];
        for (0..dh) |y| for (0..dw) |x| {
            const x1 = @min(x * 2 + 1, sw - 1);
            const y1 = @min(y * 2 + 1, sh - 1);
            dst[y * dw + x] = @max(@max(src[y * 2 * sw + x * 2], src[y * 2 * sw + x1]), @max(src[y1 * sw + x * 2], src[y1 * sw + x1]));
        };
    }
}

/// The screen rectangle (in texels) and the nearest depth of the box under `vp`.
pub fn project_box(vp: Mat4, b: Aabb) Rect {
    var r = Rect{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32), .near = std.math.inf(f32), .crosses_near = false };
    const fw: f32 = @floatFromInt(width);
    const fh: f32 = @floatFromInt(height);
    for (0..8) |i| {
        const x = if (i & 1 != 0) b.max.x else b.min.x;
        const y = if (i & 2 != 0) b.max.y else b.min.y;
        const z = if (i & 4 != 0) b.max.z else b.min.z;
        const cw = vp.m[3] * x + vp.m[7] * y + vp.m[11] * z + vp.m[15];
        const cz = vp.m[2] * x + vp.m[6] * y + vp.m[10] * z + vp.m[14];
        if (cz < 0 or cw <= 0) {
            r.crosses_near = true;
            return r;
        }
        const cx = vp.m[0] * x + vp.m[4] * y + vp.m[8] * z + vp.m[12];
        const cy = vp.m[1] * x + vp.m[5] * y + vp.m[9] * z + vp.m[13];
        const sx = (cx / cw * 0.5 + 0.5) * fw;
        const sy = (0.5 - cy / cw * 0.5) * fh;
        r.x0 = @min(r.x0, sx);
        r.x1 = @max(r.x1, sx);
        r.y0 = @min(r.y0, sy);
        r.y1 = @max(r.y1, sy);
        r.near = @min(r.near, if (ortho) cz else cw);
    }
    return r;
}

/// How much of the screen the rectangle covers, 0 to 1 (a box at the near plane counts as all of it).
pub fn screenShare(r: Rect) f32 {
    if (r.crosses_near) return 1;
    const x0 = std.math.clamp(r.x0, 0, @as(f32, @floatFromInt(width)));
    const x1 = std.math.clamp(r.x1, 0, @as(f32, @floatFromInt(width)));
    const y0 = std.math.clamp(r.y0, 0, @as(f32, @floatFromInt(height)));
    const y1 = std.math.clamp(r.y1, 0, @as(f32, @floatFromInt(height)));
    return (x1 - x0) * (y1 - y0) / (@as(f32, @floatFromInt(width)) * @as(f32, @floatFromInt(height)));
}

/// A mesh must be this much behind the occluder to be culled: 0.5 % of its distance and 5 cm.
fn margin(depth: f32) f32 {
    if (ortho) return 0.002;
    return depth * 0.005 + 0.05;
}

/// True when the box is hidden behind the occluders of the buffer. `vp` is the matrix the buffer was made with.
pub fn occluded(vp: Mat4, b: Aabb) bool {
    const r = project_box(vp, b);
    if (r.crosses_near) return false;
    const fw: f32 = @floatFromInt(width);
    const fh: f32 = @floatFromInt(height);
    if (r.x1 < 0 or r.y1 < 0 or r.x0 >= fw or r.y0 >= fh) return false;
    // Texels of the screen the box touches, then in the buffer (which has a guard around the screen).
    const x0: u32 = @as(u32, @intFromFloat(@max(r.x0, 0))) + guard;
    const y0: u32 = @as(u32, @intFromFloat(@max(r.y0, 0))) + guard;
    const x1: u32 = @min(@as(u32, @intFromFloat(@max(r.x1, 0))), width - 1) + guard;
    const y1: u32 = @min(@as(u32, @intFromFloat(@max(r.y1, 0))), height - 1) + guard;
    // The first level where the rectangle touches at most 2 x 2 texels.
    var lv: u5 = 0;
    while (lv + 1 < n_levels and ((x1 >> lv) - (x0 >> lv) > 1 or (y1 >> lv) - (y0 >> lv) > 1)) lv += 1;
    const lw = level_w[lv];
    const buf = levels[lv];
    const limit = r.near - margin(r.near);
    var y = y0 >> lv;
    while (y <= y1 >> lv) : (y += 1) {
        var x = x0 >> lv;
        while (x <= x1 >> lv) : (x += 1) {
            // The farthest occluder depth in the texel must be in front of the box.
            if (!(buf[y * lw + x] < limit)) return false;
        }
    }
    return true;
}

/// Level 0, for a test that wants to look at it: `width * height` depths, `inf` where nothing covers.
pub fn depthLevel(level: u32) struct { w: u32, h: u32, depth: []const f32 } {
    return .{ .w = level_w[level], .h = level_h[level], .depth = levels[level] };
}
