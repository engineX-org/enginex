//! What a particle emitter does, independent of how it is drawn or whether it lives in 2D or 3D:
//! the `Process` parameters (the emission shape, velocity, forces, collision, size and colour over life),
//! the colliders, and the uniform block that one simulation step takes. `cpu.zig` runs a step on the CPU
//! and `src/shaders/particles_sim.glsl` on the GPU, with the same arithmetic on the same block.
//!
//! A 2D emitter uses the same parameters with a flat shape (a box with no depth, a ring) and gravity
//! and directions in the plane; nothing here depends on the 3D renderer.
const std = @import("std");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");

const Vec3 = m3.Vec3;

pub const EmissionShape = enum(u8) {
    /// Every particle starts at the shape's offset.
    point,
    /// Inside a ball of radius `extents.x`.
    sphere,
    /// On the surface of that ball.
    sphere_surface,
    /// Inside a box with half extents `extents`.
    box,
    /// An annulus in the x z plane between `ring_inner_radius` and `extents.x`, `extents.y` high on each side.
    ring,
};

pub const CollisionMode = enum(u8) {
    disabled,
    /// A particle bounces off a collider, losing speed to `collision_bounce` and `collision_friction`.
    rigid,
    /// A particle that touches a collider ends there.
    hide_on_contact,
};

/// The process material of an emitter: where particles start, where they go and how they change.
/// A particle starts at rest at the emitter, falls with gravity and lives one second by default.
pub const Process = struct {
    emission_shape: EmissionShape = .point,
    /// Sphere and ring: `x` is the radius, ring: `y` the half height. Box: the half extents.
    emission_extents: Vec3 = .{ .x = 1, .y = 1, .z = 1 },
    /// Ring only.
    ring_inner_radius: f32 = 0,
    /// Moves the shape, in the emitter's space.
    emission_offset: Vec3 = .{},
    /// The axis of the cone of initial velocities, in the emitter's space.
    direction: Vec3 = .{ .x = 1, .y = 0, .z = 0 },
    /// Half angle of the cone, in degrees: 180 is every direction.
    spread_deg: f32 = 45,
    /// 0 to 1: squashes the cone along one axis, towards a fan.
    flatness: f32 = 0,
    /// Metres per second along the cone.
    initial_velocity_min: f32 = 0,
    initial_velocity_max: f32 = 0,
    /// Metres per second squared, in the world.
    gravity: Vec3 = .{ .x = 0, .y = -9.8, .z = 0 },
    /// Along the particle's velocity.
    linear_accel_min: f32 = 0,
    linear_accel_max: f32 = 0,
    /// Away from (positive) or towards the emitter.
    radial_accel_min: f32 = 0,
    radial_accel_max: f32 = 0,
    /// Around the world's y axis through the emitter.
    tangential_accel_min: f32 = 0,
    tangential_accel_max: f32 = 0,
    /// Metres per second that a particle loses every second, never past zero.
    damping_min: f32 = 0,
    damping_max: f32 = 0,
    /// A force from smooth noise of the particle's place, in metres per second squared. 0 is off.
    turbulence_strength: f32 = 0,
    /// Noise cells per metre.
    turbulence_scale: f32 = 0.5,
    /// How fast the noise drifts, in cells per second.
    turbulence_speed: f32 = 0.3,
    collision_mode: CollisionMode = .disabled,
    /// 0 to 1: how much of the speed into a collider comes back.
    collision_bounce: f32 = 0,
    /// 0 to 1: how much of the speed along a collider is lost at a hit.
    collision_friction: f32 = 0.2,
    /// Radius of a particle for collisions, in metres.
    collision_radius: f32 = 0.01,
    /// Degrees of spin at birth, between the two.
    angle_min_deg: f32 = 0,
    angle_max_deg: f32 = 0,
    /// Degrees per second.
    angular_velocity_min_deg: f32 = 0,
    angular_velocity_max_deg: f32 = 0,
    /// Multiplies the size a particle draws with, picked per particle between the two.
    scale_min: f32 = 1,
    scale_max: f32 = 1,
    /// The size over a life, as four values at 0, 1/3, 2/3 and 1 of it, joined by lines.
    scale_curve: [4]f32 = .{ 1, 1, 1, 1 },
    /// The colour over a life, in four steps like `scale_curve`. White stays white, a fade is a falling alpha.
    color_ramp: [4]m.Color = .{ .{}, .{}, .{}, .{} },

    pub const scene_hints = .{
        .emission_extents = .{ .min = 0, .max = 1000, .step = 0.05 },
        .ring_inner_radius = .{ .min = 0, .max = 1000, .step = 0.05 },
        .spread_deg = .{ .min = 0, .max = 180, .step = 1 },
        .flatness = .{ .min = 0, .max = 1, .step = 0.01 },
        .collision_bounce = .{ .min = 0, .max = 1, .step = 0.01 },
        .collision_friction = .{ .min = 0, .max = 1, .step = 0.01 },
        .collision_radius = .{ .min = 0, .max = 10, .step = 0.005 },
        .turbulence_strength = .{ .min = 0, .max = 100, .step = 0.05 },
        .turbulence_scale = .{ .min = 0.001, .max = 100, .step = 0.01 },
        .scale_min = .{ .min = 0, .max = 100, .step = 0.01 },
        .scale_max = .{ .min = 0, .max = 100, .step = 0.01 },
    };
};

pub const ColliderKind = enum(u8) { plane, sphere, box };

/// A solid shape that particles bounce off or die on: a plane (the ground is below it), a ball or a box.
/// `to_local` takes a world point into the collider's space (rows of a 3x4 matrix, rotation and
/// translation only), `half` is the radius in `x` for a ball or the half extents of a box.
pub const Collider = struct {
    kind: ColliderKind,
    to_local: [3][4]f32,
    half: [3]f32 = .{ 0, 0, 0 },
};

pub const max_colliders = 8;

/// A 3x4 affine matrix in rows: the emitter's place at the start or the end of a step.
pub const Xf = [3][4]f32;

pub const xf_identity: Xf = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 } };

pub fn xfOf(mat: m3.Mat4) Xf {
    var o: Xf = undefined;
    for (0..3) |r| for (0..4) |c| {
        o[r][c] = mat.m[c * 4 + r];
    };
    return o;
}

/// What the emitter itself asks for, beside the `Process`.
pub const Config = struct {
    amount: u32 = 8,
    lifetime: f32 = 1,
    explosiveness: f32 = 0,
    /// How far the spawn times scatter from the even spread over the cycle, 0 to 1.
    randomness: f32 = 0,
    lifetime_randomness: f32 = 0,
    one_shot: bool = false,
    local_coords: bool = false,
    emitting: bool = true,
    seed: u32 = 0,
    /// A 2D emitter: particles live in the x y plane. Shapes are flat (a disc, a rectangle, an annulus), the cone
    /// of velocities is a fan of angles, tangential acceleration turns around the z axis and nothing moves in z.
    planar: bool = false,
    /// Texels across the state images.
    width: u32 = 1024,
};

/// One step of the simulation: the emitter's clock before and after it, how long it is and where the
/// emitter was at both ends.
pub const Step = struct {
    t0: f32,
    t1: f32,
    dt: f32,
    prev: Xf = xf_identity,
    cur: Xf = xf_identity,
};

/// The uniform block of `particles_sim.glsl` (`ps_params`), field for field.
pub const StepParams = extern struct {
    p0: [4]f32,
    p1: [4]f32,
    p2: [4]f32,
    p3: [4]f32,
    ext: [4]f32,
    off: [4]f32,
    prev: [3][4]f32,
    cur: [3][4]f32,
    dir: [4]f32,
    vel: [4]f32,
    grav: [4]f32,
    acc0: [4]f32,
    acc1: [4]f32,
    turb: [4]f32,
    origin: [4]f32,
    ip: [4]i32,
    col0: [max_colliders][4]f32,
    col1: [max_colliders][4]f32,
    col2: [max_colliders][4]f32,
    colp: [max_colliders][4]f32,

    /// The bytes of the first uniform block (`ps_params`) and of the second (`ps_colliders`).
    pub fn mainBytes(p: *const StepParams) []const u8 {
        return std.mem.asBytes(p)[0..@offsetOf(StepParams, "col0")];
    }

    pub fn colliderBytes(p: *const StepParams) []const u8 {
        return std.mem.asBytes(p)[@offsetOf(StepParams, "col0")..];
    }
};

fn rad(deg: f32) f32 {
    return deg * (std.math.pi / 180.0);
}

fn rotationOf(x: Xf) [3][3]f32 {
    var r: [3][3]f32 = undefined;
    for (0..3) |c| {
        const l = @sqrt(x[0][c] * x[0][c] + x[1][c] * x[1][c] + x[2][c] * x[2][c]);
        const k: f32 = if (l > 1e-12) 1.0 / l else 0;
        for (0..3) |row| r[row][c] = x[row][c] * k;
    }
    return r;
}

/// The block for one step. With local coordinates the particles live in the emitter's space: gravity
/// is turned into it and colliders (which are in the world) do not apply.
pub fn pack(proc: *const Process, cfg: Config, step: Step, colliders: []const Collider) StepParams {
    var p: StepParams = std.mem.zeroes(StepParams);
    const amount: f32 = @floatFromInt(@max(cfg.amount, 1));
    p.p0 = .{ amount, step.t0, step.t1, step.dt };
    p.p1 = .{ @max(cfg.lifetime, 1e-4), std.math.clamp(cfg.explosiveness, 0, 1), std.math.clamp(cfg.lifetime_randomness, 0, 1), std.math.clamp(cfg.randomness, 0, 1) };
    p.p2 = .{
        if (cfg.emitting) 1 else 0,
        if (cfg.one_shot) 1 else 0,
        if (cfg.local_coords) 1 else 0,
        @floatFromInt(@backingInt(proc.collision_mode)),
    };
    p.p3 = .{ @floatFromInt(@backingInt(proc.emission_shape)), proc.ring_inner_radius, std.math.clamp(proc.collision_bounce, 0, 1), std.math.clamp(proc.collision_friction, 0, 1) };
    const e = proc.emission_extents;
    p.ext = .{ e.x, e.y, e.z, @max(proc.collision_radius, 0) };
    const n = @min(colliders.len, max_colliders);
    p.off = .{ proc.emission_offset.x, proc.emission_offset.y, proc.emission_offset.z, @floatFromInt(n) };
    p.prev = step.prev;
    p.cur = step.cur;
    const d = proc.direction.normalized();
    const dv = if (d.lengthSq() > 0.5) d else Vec3.up;
    p.dir = .{ dv.x, dv.y, dv.z, rad(std.math.clamp(proc.spread_deg, 0, 180)) };
    p.vel = .{ std.math.clamp(proc.flatness, 0, 1), proc.initial_velocity_min, proc.initial_velocity_max, if (cfg.planar) 1 else 0 };
    var g = [3]f32{ proc.gravity.x, proc.gravity.y, if (cfg.planar) 0 else proc.gravity.z };
    if (cfg.local_coords) {
        const r = rotationOf(step.cur);
        var gl: [3]f32 = undefined;
        for (0..3) |c| gl[c] = r[0][c] * g[0] + r[1][c] * g[1] + r[2][c] * g[2];
        g = gl;
    }
    p.grav = .{ g[0], g[1], g[2], 0 };
    p.acc0 = .{ proc.linear_accel_min, proc.linear_accel_max, proc.radial_accel_min, proc.radial_accel_max };
    p.acc1 = .{ proc.tangential_accel_min, proc.tangential_accel_max, @max(proc.damping_min, 0), @max(proc.damping_max, 0) };
    p.turb = .{ proc.turbulence_strength, proc.turbulence_scale, proc.turbulence_speed, 1 };
    p.origin = if (cfg.local_coords) .{ 0, 0, 0, 0 } else .{ step.cur[0][3], step.cur[1][3], step.cur[2][3], 0 };
    for (colliders[0..n], 0..) |c, i| {
        p.col0[i] = c.to_local[0];
        p.col1[i] = c.to_local[1];
        p.col2[i] = c.to_local[2];
        p.colp[i] = .{ @floatFromInt(@backingInt(c.kind)), c.half[0], c.half[1], c.half[2] };
    }
    p.ip = .{ @bitCast(cfg.seed), @intCast(cfg.width), 0, 0 };
    return p;
}

/// What tells emitters apart, so two emitters with the same seed do not make the same particles. An entity a
/// scene file made has the id it has in that file (and the number of the load, since two files can share ids):
/// the other entities of the world do not change it, so an emitter makes the same particles when an unrelated
/// entity is added to the scene or removed from it. An entity made at run time has its index, which differs
/// from the one of every other living entity. The top bit tells the two apart.
pub fn emitterSalt(scene_id: ?[2]u32, index: u32) u32 {
    const sid = scene_id orelse return index & 0x7fff_ffff;
    return 0x8000_0000 | ((sid[0] *% 0x9e3779b1 +% sid[1] *% 0x85ebca6b) >> 1);
}

/// Mixes the seed of an emitter with the salt of `emitterSalt`.
pub fn mixSeed(seed: u32, salt: u32) u32 {
    var h = seed ^ (salt *% 0x9e3779b9);
    h ^= h >> 16;
    h *%= 0x85ebca6b;
    h ^= h >> 13;
    h *%= 0xc2b2ae35;
    h ^= h >> 16;
    return h;
}

/// Texels the three state images are, for `amount` particles in rows of `width`.
pub fn stateHeight(amount: u32, width: u32) u32 {
    return @max((amount + width - 1) / width, 1);
}

test "process: the uniform block is a whole number of vec4s, as the shader declares it" {
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(StepParams) % 16);
    try std.testing.expectEqual(@as(usize, (19 + 4 * max_colliders + 1) * 16), @sizeOf(StepParams));
}
