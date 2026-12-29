//! Light components and their GPU layout. A light is an entity with a `Transform3D` and one of
//! `DirectionalLight3D` (the sun, shines along the entity's -z), `PointLight3D` or `SpotLight3D` (shines
//! along -z). A `color` is sRGB, as written; the renderer converts it to linear light once when it packs
//! the light, and `intensity` multiplies the linear colour. Radiance of a point or spot light at
//! distance `d` is `colour * intensity / d^2`, windowed to zero at `range`; the sun's is
//! `colour * intensity` everywhere.
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const std = @import("std");

pub const Color = m.Color;
pub const Vec3 = m3.Vec3;

/// The sun. At most one casts shadows (the first enabled one found).
pub const DirectionalLight3D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"3d";
    /// The colour of the light, sRGB.
    color: Color = .white,
    /// Multiplies the linear colour. The sun lights every point with `color` times this.
    intensity: f32 = 3,
    /// False turns the light off. Only the first enabled `DirectionalLight3D` lights the scene.
    enabled: bool = true,
    cast_shadows: bool = true,
    /// Cascades of the shadow map, 1 to 4.
    cascades: u8 = 4,
    /// Distance from the camera the shadows reach. Beyond it a surface is lit without shadow.
    shadow_distance: f32 = 60,
    /// 0 splits the range evenly, 1 logarithmically (more detail near the camera).
    split_lambda: f32 = 0.8,
    /// Depth bias in metres along the light, the same in every cascade: a surface only shadows a point that is
    /// at least this much nearer the sun. Too little makes a lit surface shadow itself; too much lifts a
    /// shadow off its caster.
    depth_bias: f32 = 0.02,
    /// Normal offset in texels of the cascade a point falls in, scaled by `1 - N.L`. A texel is a few millimetres
    /// across in the first cascade and grows with the cascade; the offset is in texels because what a flat
    /// surface needs follows the texel, not a fixed length.
    normal_bias: f32 = 1.5,
    /// Scales the light the volumetric fog scatters from this light; 0 leaves it out.
    volumetric_fog_energy: f32 = 1,
    /// Angular size of the sun in degrees (the real one is about 0.5). Its shadows soften with the distance from the
    /// caster to the lit surface; 0 keeps the width of their edge the same.
    angular_size_deg: f32 = 0,
};

pub const PointLight3D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"3d";
    /// The colour of the light, sRGB.
    color: Color = .white,
    /// Multiplies the linear colour. Well inside `range`, at `d` metres the light is `color * intensity / d^2`;
    /// it is windowed to zero at `range`.
    intensity: f32 = 10,
    /// Light reaches no further than this, in metres.
    range: f32 = 8,
    enabled: bool = true,
    /// Casts omnidirectional shadows when the render graph has a `point_shadows` pass. At most
    /// `max_point_shadows` lights per frame get them, the nearest first.
    cast_shadows: bool = true,
    /// Depth bias in metres along the face axis the fragment falls on.
    depth_bias: f32 = 0.03,
    /// Scales the light the volumetric fog scatters from this light; 0 leaves it out.
    volumetric_fog_energy: f32 = 1,
};

/// A light that shines in a cone along the entity's -z.
pub const SpotLight3D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"3d";
    /// The colour of the light, sRGB.
    color: Color = .white,
    /// Multiplies the linear colour. Well inside `range`, at `d` metres on the axis of the cone the light is
    /// `color * intensity / d^2`; it is windowed to zero at `range`.
    intensity: f32 = 40,
    /// Light reaches no further than this, in metres.
    range: f32 = 14,
    /// Half angles of the cone, in degrees. Full intensity inside `inner`, none outside `outer`.
    inner_deg: f32 = 20,
    /// Half angle of the cone at which the light reaches zero, in degrees. At least 0.5.
    outer_deg: f32 = 32,
    enabled: bool = true,
    /// Gives the light a shadow map. At most 4 spot lights per frame get one, the nearest to the camera first.
    cast_shadows: bool = true,
    /// Depth bias in metres along the axis of the cone, at any distance. A point is also looked up 2 cm along its
    /// surface normal, scaled by `1 - N.L`.
    depth_bias: f32 = 0.02,
    /// Scales the light the volumetric fog scatters from this light; 0 leaves it out.
    volumetric_fog_energy: f32 = 1,
    /// Radius of the light's source in metres. Its shadows soften with the distance from the caster to the lit
    /// surface; 0 keeps the width of their edge the same.
    radius: f32 = 0,
};

/// Lights per frame the renderer handles (point and spot together).
pub const max_lights = 1024;
/// Spot lights with a shadow map.
pub const max_spot_shadows = 4;
/// Point lights with shadows, six faces each.
pub const max_point_shadows = 4;

pub const kind_point: f32 = 0;
pub const kind_spot: f32 = 1;

/// One light as the shaders read it: 4 RGBA32F texels.
pub const Packed = extern struct {
    /// World position and range.
    pos_range: [4]f32,
    /// Linear colour (the light's sRGB colour converted) times intensity, and the kind (0 point, 1 spot).
    color_kind: [4]f32,
    /// Direction the light shines (spot), and the cosine of the outer angle.
    dir_cos_outer: [4]f32,
    /// Cosine of the inner angle (spot), shadow slot (-1 none), depth bias in metres (point), the
    /// light's `volumetric_fog_energy`.
    cos_inner_shadow: [4]f32,
};

pub const texels_per_light = 4;

pub fn packPoint(pos: Vec3, c: PointLight3D, shadow_slot: i32) Packed {
    const lin = c.color.toLinear();
    return .{
        .pos_range = .{ pos.x, pos.y, pos.z, c.range },
        .color_kind = .{ lin.r * c.intensity, lin.g * c.intensity, lin.b * c.intensity, kind_point },
        .dir_cos_outer = .{ 0, -1, 0, -1 },
        .cos_inner_shadow = .{ -1, @floatFromInt(shadow_slot), c.depth_bias, c.volumetric_fog_energy },
    };
}

pub fn packSpot(pos: Vec3, dir: Vec3, c: SpotLight3D, shadow_slot: i32) Packed {
    const outer = std.math.degreesToRadians(@max(c.outer_deg, 0.5));
    const inner = std.math.degreesToRadians(std.math.clamp(c.inner_deg, 0, c.outer_deg - 0.1));
    const lin = c.color.toLinear();
    return .{
        .pos_range = .{ pos.x, pos.y, pos.z, c.range },
        .color_kind = .{ lin.r * c.intensity, lin.g * c.intensity, lin.b * c.intensity, kind_spot },
        .dir_cos_outer = .{ dir.x, dir.y, dir.z, @cos(outer) },
        .cos_inner_shadow = .{ @cos(inner), @floatFromInt(shadow_slot), 0, c.volumetric_fog_energy },
    };
}

/// The sphere that bounds what the light can reach: its range for a point light, the smallest
/// sphere around the cone for a spot light. Binning and culling both use it.
pub fn boundingSphere(l: Packed) struct { center: Vec3, radius: f32 } {
    const pos = Vec3.v(l.pos_range[0], l.pos_range[1], l.pos_range[2]);
    const range = l.pos_range[3];
    if (l.color_kind[3] < 0.5) return .{ .center = pos, .radius = range };
    const dir = Vec3.v(l.dir_cos_outer[0], l.dir_cos_outer[1], l.dir_cos_outer[2]);
    const cos_o = l.dir_cos_outer[3];
    const sin_o = @sqrt(@max(0, 1 - cos_o * cos_o));
    if (cos_o <= 0.70710678) {
        // Wide cone: the sphere through the rim circle and the apex.
        return .{ .center = pos.add(dir.scale(range * cos_o)), .radius = range * sin_o };
    }
    const r = range / (2 * cos_o);
    return .{ .center = pos.add(dir.scale(r)), .radius = r };
}

const testing = std.testing;

test "render3d: a spot's bounding sphere contains the whole cone" {
    const l = packSpot(Vec3.v(1, 2, 3), Vec3.v(0, -1, 0), .{ .range = 10, .outer_deg = 30 }, -1);
    const s = boundingSphere(l);
    // The tip and the rim of the cone are inside.
    try testing.expect(s.center.sub(Vec3.v(1, 2, 3)).length() <= s.radius + 1e-4);
    const rim_r = 10 * @sin(std.math.degreesToRadians(@as(f32, 30)));
    const rim_d = 10 * @cos(std.math.degreesToRadians(@as(f32, 30)));
    const rim = Vec3.v(1 + rim_r, 2 - rim_d, 3);
    try testing.expect(s.center.sub(rim).length() <= s.radius + 1e-3);
    const wide = boundingSphere(packSpot(.{}, Vec3.v(0, 0, -1), .{ .range = 5, .outer_deg = 70 }, -1));
    try testing.expect(wide.radius <= 5);
}
