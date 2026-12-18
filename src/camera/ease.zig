//! Easing curves for camera blends and paths. Every curve maps 0 to 0 and 1 to 1 exactly.
const std = @import("std");

pub const Ease = enum {
    linear,
    in_quad,
    out_quad,
    in_out_quad,
    /// Smoothstep: slow start, slow end. The default of camera blends.
    smooth,

    /// `t` is clamped to 0..1.
    pub fn apply(self: Ease, t_in: f32) f32 {
        const t = std.math.clamp(t_in, 0.0, 1.0);
        return switch (self) {
            .linear => t,
            .in_quad => t * t,
            .out_quad => t * (2.0 - t),
            .in_out_quad => if (t < 0.5) 2.0 * t * t else 1.0 - 2.0 * (1.0 - t) * (1.0 - t),
            .smooth => t * t * (3.0 - 2.0 * t),
        };
    }
};
