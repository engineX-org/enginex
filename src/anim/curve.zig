//! The curve sampler that tweens, timelines and the skeletal sampler share: finding the segment of a
//! key list that holds a time, the position inside it, and shaping that position by a curve.
//!
//!     const sp = curve.span(times, t);                     // times.len >= 2, times[0] < t < times[last]
//!     const k = curve.shape(key_curve, sp.u);              // 0..1 in, 0..1 out (step gives 0)
//!     const v = curve.lerp(a, b, k);
//!
//! All of it is plain f32 arithmetic and `enginex.math.det`, so the same keys give the same bits on every
//! target.
const ease_mod = @import("ease.zig");
const std = @import("std");

pub const Ease = ease_mod.Ease;

pub const Curve = union(enum) {
    /// Holds the key's value until the next key.
    step,
    linear,
    ease: Ease,
    /// A cubic Bezier through (0,0) and (1,1) with control points (x1,y1) and (x2,y2), as
    /// `cubic-bezier(x1, y1, x2, y2)` in a style sheet: x is the position in the segment, y the
    /// progress. x1 and x2 stay within 0..1.
    bezier: [4]f32,
};

/// Index of the segment of `times` that holds `t`: the last key at or before `t`, clamped so that
/// `i + 1` is valid when there are two or more keys. `times` is sorted.
pub fn segment(times: []const f32, t: f32) usize {
    if (times.len < 2) return 0;
    var lo: usize = 0;
    var hi: usize = times.len - 1;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (times[mid] <= t) lo = mid else hi = mid;
    }
    return lo;
}

pub const Span = struct { i: usize, dt: f32, u: f32 };

/// The span of `times` that holds `t`. `times` has two or more keys.
pub fn span(times: []const f32, t: f32) Span {
    const i = segment(times, t);
    const dt = times[i + 1] - times[i];
    const u = if (dt > 1e-9) (t - times[i]) / dt else 0;
    return .{ .i = i, .dt = dt, .u = u };
}

pub inline fn lerp(a: f32, b: f32, u: f32) f32 {
    return a + (b - a) * u;
}

pub fn hermite(o: struct { p0: f32, m0: f32, p1: f32, m1: f32, dt: f32, u: f32 }) f32 {
    const uu = o.u * o.u;
    const uuu = uu * o.u;
    return (2 * uuu - 3 * uu + 1) * o.p0 + (uuu - 2 * uu + o.u) * o.dt * o.m0 + (-2 * uuu + 3 * uu) * o.p1 + (uuu - uu) * o.dt * o.m1;
}

/// The progress `y` of the Bezier `(x1, y1, x2, y2)` at position `x`. 0 and 1 map to themselves.
pub fn bezier(x1: f32, y1: f32, x2: f32, y2: f32, x_in: f32) f32 {
    const x: f64 = std.math.clamp(x_in, 0.0, 1.0);
    if (x == 0) return 0;
    if (x == 1) return 1;
    const ax: f64 = x1;
    const bx: f64 = x2;
    const ay: f64 = y1;
    const by: f64 = y2;
    var lo: f64 = 0;
    var hi: f64 = 1;
    var s: f64 = x;
    var i: u32 = 0;
    while (i < 40) : (i += 1) {
        const o = 1 - s;
        const xs = 3 * o * o * s * ax + 3 * o * s * s * bx + s * s * s;
        if (xs < x) lo = s else hi = s;
        s = (lo + hi) * 0.5;
    }
    const o = 1 - s;
    return @floatCast(3 * o * o * s * ay + 3 * o * s * s * by + s * s * s);
}

/// Shapes the position `u` (0..1) of a segment: the fraction of the way from one key to the next.
pub fn shape(c: Curve, u: f32) f32 {
    return switch (c) {
        .step => 0,
        .linear => u,
        .ease => |e| e.apply(u),
        .bezier => |b| bezier(b[0], b[1], b[2], b[3], u),
    };
}
