//! Draw distance of a `MeshRenderer`: how far from the camera a mesh is drawn, how it fades in and out
//! over a margin, and how far it casts shadows.
//!
//! Distances are metres from the camera to the centre of the mesh's world bounds. A weight is how much
//! of the mesh is drawn: 1 solid, 0 gone. The renderer draws a weight between the two as a dither
//! (a fixed 8 x 8 ordered pattern on the screen, or on the shadow map), so the mesh
//! fades through 64 levels with no extra pass, and temporal antialiasing smooths the pattern out.
const std = @import("std");

pub const FadeMode = enum {
    /// The mesh is drawn or not. A margin widens the range once the mesh is shown and narrows it while it is
    /// hidden, so a camera hovering at a limit does not make it flicker.
    disabled,
    /// The mesh fades in over `begin_margin` metres past `begin` and out over `end_margin` metres before `end`.
    self,
    /// The mesh itself is drawn or not as with `disabled`; the meshes that name it as their `visibility_parent`
    /// fade instead, opposite to the ramp `self` would give it. A far proxy of a group, with the detailed
    /// meshes of the group as dependents, crosses over without a hole.
    dependencies,
};

pub const Range = struct {
    begin: f32 = 0,
    begin_margin: f32 = 0,
    /// 0 is no end.
    end: f32 = 0,
    end_margin: f32 = 0,
    mode: FadeMode = .disabled,

    pub fn limited(r: Range) bool {
        return r.begin > 0 or r.end > 0;
    }
};

/// What the last frame decided for a mesh with a margin and no fade; the next frame uses it for the
/// hysteresis.
pub const Shown = enum(u8) { unknown, hidden, shown };

fn ramp(x: f32, width: f32) f32 {
    if (width <= 0) return if (x > 0) 1 else 0;
    return std.math.clamp(x / width, 0, 1);
}

/// The weight the range gives a mesh at distance `d` when it fades itself.
pub fn fadeWeight(r: Range, d: f32) f32 {
    const in: f32 = if (r.begin > 0) ramp(d - r.begin, r.begin_margin) else 1;
    const out: f32 = if (r.end > 0) ramp(r.end - d, r.end_margin) else 1;
    return @min(in, out);
}

/// The weight of a mesh at distance `d`. `shown` carries the hysteresis of `.disabled` meshes from frame to frame.
pub fn weight(r: Range, d: f32, shown: *Shown) f32 {
    if (!r.limited()) return 1;
    switch (r.mode) {
        .self => return fadeWeight(r, d),
        .dependencies => return if (d >= r.begin and (r.end <= 0 or d < r.end)) 1 else 0,
        .disabled => {
            if (r.begin_margin <= 0 and r.end_margin <= 0) return if (d >= r.begin and (r.end <= 0 or d < r.end)) 1 else 0;
            var lo = r.begin;
            var hi = r.end;
            switch (shown.*) {
                .unknown => {},
                .shown => {
                    lo -= r.begin_margin;
                    if (hi > 0) hi += r.end_margin;
                },
                .hidden => {
                    if (lo > 0) lo += r.begin_margin;
                    if (hi > 0) hi -= r.end_margin;
                },
            }
            const on = d >= lo and (hi <= 0 or d < hi);
            shown.* = if (on) .shown else .hidden;
            return if (on) 1 else 0;
        },
    }
}

/// How much of a dependent is drawn when the mesh it depends on is at distance `d`: the rest of what the
/// parent's own fade leaves.
pub fn dependentWeight(parent: Range, d: f32) f32 {
    if (parent.mode != .dependencies or !parent.limited()) return 1;
    return 1 - fadeWeight(parent, d);
}

/// The weight of a shadow caster at distance `d`: it fades out over the `margin` metres before `distance`. No
/// distance (0) casts at any range.
pub fn shadowWeight(distance: f32, margin: f32, d: f32) f32 {
    if (distance <= 0) return 1;
    return ramp(distance - d, @min(margin, distance));
}
