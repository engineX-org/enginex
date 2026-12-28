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
const fileio = @import("../fileio.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");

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
const edge_tolerance_texels = 1e-3;
const margin_share = 0.005;
const margin_min_m = 0.05;
const margin_ortho = 0.002;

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

/// A vertex in clip space (x, y, z, w) of a depth 0 to 1 projection.
pub const Clip = [4]f32;

fn lerpClip(a: Clip, b: Clip, t: f32) Clip {
    return .{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t };
}

const Vert = struct { x: f64, y: f64, attr: f32 };

/// The depth buffer of occlusion culling: a small image on the CPU that the occluders of a view are rasterised into.
pub const Buffer = struct {
    width: u32 = 0,
    height: u32 = 0,
    ortho: bool = false,
    level_w: [max_levels]u32 = @splat(0),
    level_h: [max_levels]u32 = @splat(0),
    levels: [max_levels][]f32 = @splat(&.{}),
    n_levels: u32 = 0,
    scratch: []f32 = &.{},

    fn freeAll(self: *Buffer) void {
        for (&self.levels) |*l| {
            if (l.len > 0) alloc.free(l.*);
            l.* = &.{};
        }
        if (self.scratch.len > 0) alloc.free(self.scratch);
        self.scratch = &.{};
        self.width = 0;
        self.height = 0;
        self.n_levels = 0;
    }

    pub fn deinit(self: *Buffer) void {
        self.freeAll();
    }

    /// Sizes the buffer (`w` x `h` texels) and clears it. `is_ortho` says which depth the triangles carry.
    pub fn begin(self: *Buffer, w: u32, h: u32, is_ortho: bool) void {
        self.ortho = is_ortho;
        if (w != self.width or h != self.height) {
            self.freeAll();
            self.width = w;
            self.height = h;
            var lw = w + 2 * guard;
            var lh = h + 2 * guard;
            var i: u32 = 0;
            while (true) {
                self.level_w[i] = lw;
                self.level_h[i] = lh;
                self.levels[i] = alloc.alloc(f32, @as(usize, lw) * lh) catch @panic("oom");
                i += 1;
                if ((lw == 1 and lh == 1) or i == max_levels) break;
                lw = (lw + 1) / 2;
                lh = (lh + 1) / 2;
            }
            self.n_levels = i;
            self.scratch = alloc.alloc(f32, @as(usize, self.level_w[0]) * self.level_h[0]) catch @panic("oom");
        }
        @memset(self.levels[0], empty);
    }

    /// Rasterises one triangle into level 0: the nearest depth wins. `side` is the faces that count as the
    /// surface (a one-sided mesh occludes only from its front, counter-clockwise on the screen).
    pub fn triangle(self: *Buffer, a: Clip, b: Clip, c: Clip, side: Side) void {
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
        for (1..n - 1) |i| self.fill(poly[0], poly[i], poly[i + 1], side);
    }

    fn project(self: *Buffer, p: Clip) Vert {
        const w: f64 = p[3];
        const inv = 1.0 / w;
        const fw: f64 = @floatFromInt(self.width);
        const fh: f64 = @floatFromInt(self.height);
        return .{
            .x = (@as(f64, p[0]) * inv * 0.5 + 0.5) * fw + guard,
            .y = (0.5 - @as(f64, p[1]) * inv * 0.5) * fh + guard,
            .attr = if (self.ortho) p[2] else @floatCast(inv),
        };
    }

    fn fill(self: *Buffer, a: Clip, b: Clip, c: Clip, side: Side) void {
        if (!self.ortho and (a[3] <= 0 or b[3] <= 0 or c[3] <= 0)) return;
        const v0 = self.project(a);
        var v1 = self.project(b);
        var v2 = self.project(c);
        var area = (v1.x - v0.x) * (v2.y - v0.y) - (v2.x - v0.x) * (v1.y - v0.y);
        if (!std.math.isFinite(area) or @abs(area) < 1e-9) return;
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
        const x_lo: i64 = @max(0, @as(i64, @intFromFloat(@floor(min_x - 0.5))));
        const x_hi: i64 = @min(@as(i64, self.level_w[0]) - 1, @as(i64, @intFromFloat(@ceil(max_x - 0.5))));
        const y_lo: i64 = @max(0, @as(i64, @intFromFloat(@floor(min_y - 0.5))));
        const y_hi: i64 = @min(@as(i64, self.level_h[0]) - 1, @as(i64, @intFromFloat(@ceil(max_y - 0.5))));
        if (x_lo > x_hi or y_lo > y_hi) return;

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
            step_x[i] = @floatCast(-dy);
            step_y[i] = @floatCast(dx);
            row0[i] = dx * (cy - p.y) - dy * (cx - p.x);
            tol[i] = @floatCast((@abs(dx) + @abs(dy)) * edge_tolerance_texels);
        }
        const inv_area: f32 = @floatCast(1.0 / area);
        const at = [3]f32{ v0.attr, v1.attr, v2.attr };
        const buf = self.levels[0];
        const row_w: usize = self.level_w[0];
        const ortho = self.ortho;
        var y = y_lo;
        while (y <= y_hi) : (y += 1) {
            const dy: f64 = @floatFromInt(y - y_lo);
            var e0: f32 = @floatCast(row0[0] + dy * step_y[0]);
            var e1: f32 = @floatCast(row0[1] + dy * step_y[1]);
            var e2: f32 = @floatCast(row0[2] + dy * step_y[2]);
            var x = x_lo;
            const row = @as(usize, @intCast(y)) * row_w;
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
    pub fn finish(self: *Buffer) void {
        const w: usize = self.level_w[0];
        const h: usize = self.level_h[0];
        const buf = self.levels[0];
        const scratch = self.scratch;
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
        for (1..self.n_levels) |i| {
            const sw: usize = self.level_w[i - 1];
            const sh: usize = self.level_h[i - 1];
            const dw: usize = self.level_w[i];
            const dh: usize = self.level_h[i];
            const src = self.levels[i - 1];
            const dst = self.levels[i];
            for (0..dh) |y| for (0..dw) |x| {
                const x1 = @min(x * 2 + 1, sw - 1);
                const y1 = @min(y * 2 + 1, sh - 1);
                dst[y * dw + x] = @max(@max(src[y * 2 * sw + x * 2], src[y * 2 * sw + x1]), @max(src[y1 * sw + x * 2], src[y1 * sw + x1]));
            };
        }
    }

    /// The screen rectangle (in texels) and the nearest depth of the box under `vp`.
    pub fn projectBox(self: *Buffer, vp: Mat4, b: Aabb) Rect {
        var r = Rect{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32), .near = std.math.inf(f32), .crosses_near = false };
        const fw: f32 = @floatFromInt(self.width);
        const fh: f32 = @floatFromInt(self.height);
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
            r.near = @min(r.near, if (self.ortho) cz else cw);
        }
        return r;
    }

    /// How much of the screen the rectangle covers, 0 to 1 (a box at the near plane counts as all of it).
    pub fn screenShare(self: *Buffer, r: Rect) f32 {
        if (r.crosses_near) return 1;
        const x0 = std.math.clamp(r.x0, 0, @as(f32, @floatFromInt(self.width)));
        const x1 = std.math.clamp(r.x1, 0, @as(f32, @floatFromInt(self.width)));
        const y0 = std.math.clamp(r.y0, 0, @as(f32, @floatFromInt(self.height)));
        const y1 = std.math.clamp(r.y1, 0, @as(f32, @floatFromInt(self.height)));
        return (x1 - x0) * (y1 - y0) / (@as(f32, @floatFromInt(self.width)) * @as(f32, @floatFromInt(self.height)));
    }

    fn margin(self: *Buffer, depth: f32) f32 {
        if (self.ortho) return margin_ortho;
        return depth * margin_share + margin_min_m;
    }

    /// True when the box is hidden behind the occluders of the buffer. `vp` is the matrix the buffer was made with.
    pub fn occluded(self: *Buffer, vp: Mat4, b: Aabb) bool {
        const r = self.projectBox(vp, b);
        if (r.crosses_near) return false;
        const fw: f32 = @floatFromInt(self.width);
        const fh: f32 = @floatFromInt(self.height);
        if (r.x1 < 0 or r.y1 < 0 or r.x0 >= fw or r.y0 >= fh) return false;
        const x0: u32 = @as(u32, @intFromFloat(@max(r.x0, 0))) + guard;
        const y0: u32 = @as(u32, @intFromFloat(@max(r.y0, 0))) + guard;
        const x1: u32 = @min(@as(u32, @intFromFloat(@max(r.x1, 0))), self.width - 1) + guard;
        const y1: u32 = @min(@as(u32, @intFromFloat(@max(r.y1, 0))), self.height - 1) + guard;
        var lv: u5 = 0;
        while (lv + 1 < self.n_levels and ((x1 >> lv) - (x0 >> lv) > 1 or (y1 >> lv) - (y0 >> lv) > 1)) lv += 1;
        const lw = self.level_w[lv];
        const buf = self.levels[lv];
        const limit = r.near - self.margin(r.near);
        var y = y0 >> lv;
        while (y <= y1 >> lv) : (y += 1) {
            var x = x0 >> lv;
            while (x <= x1 >> lv) : (x += 1) {
                if (!(buf[y * lw + x] < limit)) return false;
            }
        }
        return true;
    }
};
