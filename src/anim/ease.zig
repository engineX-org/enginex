//! Easing curves for tweens, timelines and camera blends. Every curve maps 0 to 0 and 1 to 1 exactly.
//!
//! The five curves the camera always had keep their f32 formulas bit for bit. The others are
//! evaluated in f64 with `enginex.math.det` and rounded once to f32, so they give the same bits on
//! every target and are within 1 ulp of the exact value.
const det = @import("../det.zig");
const std = @import("std");

pub const Ease = enum {
    linear,
    in_quad,
    out_quad,
    in_out_quad,
    smooth,
    smoother,
    in_cubic,
    out_cubic,
    in_out_cubic,
    in_quart,
    out_quart,
    in_out_quart,
    in_quint,
    out_quint,
    in_out_quint,
    in_sine,
    out_sine,
    in_out_sine,
    in_expo,
    out_expo,
    in_out_expo,
    in_circ,
    out_circ,
    in_out_circ,
    in_back,
    out_back,
    in_out_back,
    in_elastic,
    out_elastic,
    in_out_elastic,
    in_bounce,
    out_bounce,
    in_out_bounce,

    /// `t` is clamped to 0..1.
    pub fn apply(self: Ease, t_in: f32) f32 {
        const t = std.math.clamp(t_in, 0.0, 1.0);
        switch (self) {
            .linear => return t,
            .in_quad => return t * t,
            .out_quad => return t * (2.0 - t),
            .in_out_quad => return if (t < 0.5) 2.0 * t * t else 1.0 - 2.0 * (1.0 - t) * (1.0 - t),
            .smooth => return t * t * (3.0 - 2.0 * t),
            .smoother, .in_cubic, .out_cubic, .in_out_cubic, .in_quart, .out_quart, .in_out_quart, .in_quint, .out_quint, .in_out_quint, .in_sine, .out_sine, .in_out_sine, .in_expo, .out_expo, .in_out_expo, .in_circ, .out_circ, .in_out_circ, .in_back, .out_back, .in_out_back, .in_elastic, .out_elastic, .in_out_elastic, .in_bounce, .out_bounce, .in_out_bounce => {},
        }
        if (t == 0) return 0;
        if (t == 1) return 1;
        return @floatCast(eval(self, t));
    }
};

const pi = std.math.pi;
const c1 = 1.70158;
const c2 = c1 * 1.525;
const c3 = c1 + 1.0;
const c4 = 2.0 * pi / 3.0;
const c5 = 2.0 * pi / 4.5;

fn pw(x: f64, y: f64) f64 {
    return det.pow(x, y);
}

fn outBounce(t: f64) f64 {
    const n1 = 7.5625;
    const d1 = 2.75;
    if (t < 1.0 / d1) return n1 * t * t;
    if (t < 2.0 / d1) {
        const u = t - 1.5 / d1;
        return n1 * u * u + 0.75;
    }
    if (t < 2.5 / d1) {
        const u = t - 2.25 / d1;
        return n1 * u * u + 0.9375;
    }
    const u = t - 2.625 / d1;
    return n1 * u * u + 0.984375;
}

fn eval(e: Ease, t: f64) f64 {
    return switch (e) {
        .linear, .in_quad, .out_quad, .in_out_quad, .smooth => unreachable,
        .smoother => t * t * t * (t * (t * 6.0 - 15.0) + 10.0),
        .in_cubic => t * t * t,
        .out_cubic => 1.0 - pw(1.0 - t, 3),
        .in_out_cubic => if (t < 0.5) 4.0 * t * t * t else 1.0 - pw(-2.0 * t + 2.0, 3) / 2.0,
        .in_quart => t * t * t * t,
        .out_quart => 1.0 - pw(1.0 - t, 4),
        .in_out_quart => if (t < 0.5) 8.0 * t * t * t * t else 1.0 - pw(-2.0 * t + 2.0, 4) / 2.0,
        .in_quint => t * t * t * t * t,
        .out_quint => 1.0 - pw(1.0 - t, 5),
        .in_out_quint => if (t < 0.5) 16.0 * t * t * t * t * t else 1.0 - pw(-2.0 * t + 2.0, 5) / 2.0,
        .in_sine => 1.0 - det.cos(t * pi / 2.0),
        .out_sine => det.sin(t * pi / 2.0),
        .in_out_sine => -(det.cos(pi * t) - 1.0) / 2.0,
        .in_expo => pw(2.0, 10.0 * t - 10.0),
        .out_expo => 1.0 - pw(2.0, -10.0 * t),
        .in_out_expo => if (t < 0.5) pw(2.0, 20.0 * t - 10.0) / 2.0 else (2.0 - pw(2.0, -20.0 * t + 10.0)) / 2.0,
        .in_circ => 1.0 - @sqrt(1.0 - t * t),
        .out_circ => @sqrt(1.0 - (t - 1.0) * (t - 1.0)),
        .in_out_circ => if (t < 0.5)
            (1.0 - @sqrt(1.0 - 4.0 * t * t)) / 2.0
        else
            (@sqrt(1.0 - (-2.0 * t + 2.0) * (-2.0 * t + 2.0)) + 1.0) / 2.0,
        .in_back => c3 * t * t * t - c1 * t * t,
        .out_back => 1.0 + c3 * pw(t - 1.0, 3) + c1 * pw(t - 1.0, 2),
        .in_out_back => if (t < 0.5)
            (pw(2.0 * t, 2) * ((c2 + 1.0) * 2.0 * t - c2)) / 2.0
        else
            (pw(2.0 * t - 2.0, 2) * ((c2 + 1.0) * (t * 2.0 - 2.0) + c2) + 2.0) / 2.0,
        .in_elastic => -pw(2.0, 10.0 * t - 10.0) * det.sin((t * 10.0 - 10.75) * c4),
        .out_elastic => pw(2.0, -10.0 * t) * det.sin((t * 10.0 - 0.75) * c4) + 1.0,
        .in_out_elastic => if (t < 0.5)
            -(pw(2.0, 20.0 * t - 10.0) * det.sin((20.0 * t - 11.125) * c5)) / 2.0
        else
            (pw(2.0, -20.0 * t + 10.0) * det.sin((20.0 * t - 11.125) * c5)) / 2.0 + 1.0,
        .in_bounce => 1.0 - outBounce(1.0 - t),
        .out_bounce => outBounce(t),
        .in_out_bounce => if (t < 0.5) (1.0 - outBounce(1.0 - 2.0 * t)) / 2.0 else (1.0 + outBounce(2.0 * t - 1.0)) / 2.0,
    };
}
