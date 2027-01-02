//! 3D cameras in the style of the 2D rig (`enginex.camera2d`): a camera is an entity with `Camera3D`
//! and a `Transform3D`, optionally steered by a rig (`CameraSwingArm3D` or `FirstPerson`) and shaken by
//! `CameraShake3D`. A brain
//! resource picks the enabled camera with the highest `priority`, blends from the previous one
//! with the same `Blend` and `Ease` types, and hands the renderer the view.
//!
//!     transform.install3D(&world);
//!     camera3d.install(&world);
//!     const cam = world.spawn(.{
//!         Transform3D{},
//!         camera3d.Camera3D{ .fov_deg = 60 },
//!         camera3d.CameraSwingArm3D{ .target = hero, .target_offset = .{ .y = 1.4 }, .length = 4 },
//!     });
//!     // each tick, before world.update: feed the rig
//!     world.get(camera3d.CameraSwingArm3D, cam).?.look(ctx.input.look(dt));
//!     // in the render callback, the view the engine drew this frame:
//!     const view = camera3d.viewAt(&world, alpha);
//!
//! Cameras are roots: a rig writes the world transform into `Transform3D`.
//!
//! Collision: a swing arm pulls the camera in when something on its `collision_layers` stands between the
//! arm's root and where the camera wants to be. The engine does not know the physics world, so it calls a plain function
//! you give the brain (`CameraBrain3D.collision`), which the physics step implements with a sphere cast
//! (`physics3d.installCameraCollision`). It returns how far along the segment the way is free (0..1), or
//! null when it is clear.
const comps2d = @import("camera2d/components.zig");
const ecs = @import("ecs/ecs.zig");
const layers = @import("physics2d/layers.zig");
const m = @import("math.zig");
const m3 = @import("math3d.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const tr = @import("transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Entity = ecs.Entity;
pub const Blend = comps2d.Blend;
pub const Damping = comps2d.Damping;
pub const Ease = @import("camera2d/ease.zig").Ease;

pub const Projection = enum { perspective, orthographic };

/// The shape of a bright out of focus point.
pub const BokehShape = enum { box, hexagon, circle };

/// How many samples a blur takes, and at what size it takes them: `very_low` and `low` work at half the size of
/// the picture, `medium` and `high` at its size; `circle` always at half.
pub const BokehQuality = enum { very_low, low, medium, high };

/// Depth of field of a camera: what is nearer than `near_distance` or farther than `far_distance` is blurred, by
/// as much as `amount` allows. Off until `far` or `near` is set. Blended with the camera.
///
/// A negative transition asks for a physical blur instead of a smooth one: the blur then grows with the distance
/// from the focus, as the lens of a camera makes it, with no end.
pub const DepthOfField = struct {
    /// Blur what is farther than `far_distance`.
    far: bool = false,
    /// Where the far blur begins, in metres from the camera along its view.
    far_distance: f32 = 10,
    /// The distance beyond `far_distance` over which the blur grows to its largest.
    far_transition: f32 = 5,
    /// Blur what is nearer than `near_distance`.
    near: bool = false,
    near_distance: f32 = 2,
    /// The distance before `near_distance` over which the blur grows to its largest.
    near_transition: f32 = 1,
    /// The largest blur: 1 is a radius of 64 pixels of a picture of any size.
    amount: f32 = 0.1,
    shape: BokehShape = .hexagon,
    quality: BokehQuality = .low,

    pub fn active(d: DepthOfField) bool {
        return (d.far or d.near) and d.amount > 0;
    }

    /// What the renderer takes from the camera.
    pub fn view(d: DepthOfField) Dof {
        const size = std.math.clamp(d.amount, 0, 1) * 64;
        return .{
            .far = .{ .on = d.far, .distance = d.far_distance, .transition = d.far_transition, .size = size },
            .near = .{ .on = d.near, .distance = d.near_distance, .transition = d.near_transition, .size = size },
            .shape = d.shape,
            .quality = d.quality,
        };
    }
};

/// One side (far or near) of the depth of field of a view.
pub const DofSide = struct {
    on: bool = false,
    distance: f32 = 0,
    transition: f32 = 0,
    /// The largest blur radius in pixels, scaled by how much of this side a blend between cameras has.
    size: f32 = 0,
};

/// The depth of field of a view (`DepthOfField` of the live camera, and of the blend between two).
pub const Dof = struct {
    far: DofSide = .{},
    near: DofSide = .{},
    shape: BokehShape = .hexagon,
    quality: BokehQuality = .low,

    pub fn active(d: Dof) bool {
        return (d.far.on and d.far.size > 0.001) or (d.near.on and d.near.size > 0.001);
    }

    fn mixSide(a: DofSide, b: DofSide, k: f32) DofSide {
        if (a.on and b.on) return .{
            .on = true,
            .distance = m.lerp(a.distance, b.distance, k),
            .transition = if ((a.transition < 0) != (b.transition < 0)) (if (k < 0.5) a.transition else b.transition) else m.lerp(a.transition, b.transition, k),
            .size = m.lerp(a.size, b.size, k),
        };
        // A camera without this side fades it in or out instead of switching it.
        if (a.on) return .{ .on = true, .distance = a.distance, .transition = a.transition, .size = a.size * (1 - k) };
        if (b.on) return .{ .on = true, .distance = b.distance, .transition = b.transition, .size = b.size * k };
        return .{};
    }

    pub fn mix(a: Dof, b: Dof, k: f32) Dof {
        return .{
            .far = mixSide(a.far, b.far, k),
            .near = mixSide(a.near, b.near, k),
            .shape = if (k < 0.5) a.shape else b.shape,
            .quality = if (k < 0.5) a.quality else b.quality,
        };
    }
};

/// How a camera exposes the picture. It takes effect in a render graph that has the `exposure` stage
/// (`Gfx.setStage(.exposure, true)`, `addToGraph(.exposure)`).
pub const Exposure = struct {
    /// The scene's brightness is multiplied by this. 1 leaves it as it is.
    multiplier: f32 = 1,
    /// Follow the brightness of the image: the multiplier is scaled by `scale` over the mean brightness (the mean over
    /// the pixels of the largest colour channel, kept between the two sensitivities), which moves toward the
    /// brightness of each frame over time. A cut starts at the right exposure.
    auto: bool = false,
    /// How fast the exposure follows, per second: each frame moves `1 - exp(-speed * dt)` of the way.
    speed: f32 = 0.5,
    /// The mean brightness that leaves the image as it is (the multiplier is `scale` over the mean brightness).
    scale: f32 = 0.4,
    /// The lowest and the highest sensitivity (ISO) the camera takes: the mean brightness is kept between
    /// 0.00125 times each. A dark scene is lifted up to the highest, a bright one is held at the lowest.
    min_sensitivity: f32 = 0,
    max_sensitivity: f32 = 800,

    pub fn mix(a: Exposure, b: Exposure, k: f32) Exposure {
        var r = if (k < 0.5) a else b;
        r.multiplier = m.lerp(a.multiplier, b.multiplier, k);
        return r;
    }
};

/// A 3D virtual camera. Its `Transform3D` places it. The brain shows the enabled camera with the
/// highest `priority`.
pub const Camera3D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"3d";
    /// `perspective` uses `fov_deg`. `orthographic` uses `ortho_size`.
    projection: Projection = .perspective,
    /// Vertical field of view in degrees (perspective).
    fov_deg: f32 = 60,
    /// Half the height of the view in metres (orthographic).
    ortho_size: f32 = 10,
    /// Distance to the near clip plane in metres. Nothing nearer is drawn.
    near: f32 = 0.1,
    /// Distance to the far clip plane in metres. Nothing farther is drawn.
    far: f32 = 200,
    /// Higher wins. Equal priorities: the camera enabled last wins.
    priority: i32 = 0,
    /// A disabled camera is not updated and never chosen.
    enabled: bool = true,
    /// How the view arrives here when this camera becomes the live one.
    blend_in: Blend = .cut,
    /// Blur by distance, off by default (see `DepthOfField`). Needs the `dof` stage in the render graph.
    dof: DepthOfField = .{},
    exposure: Exposure = .{},
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const Runtime = struct {
        was_enabled: bool = false,
        enabled_tick: u32 = 0,
    };

    pub fn view(cam: Camera3D, g: tr.GlobalTransform3D) View3D {
        return .{
            .pos = g.pos,
            .rot = g.rot,
            .fov = std.math.degreesToRadians(cam.fov_deg),
            .near = cam.near,
            .far = cam.far,
            .ortho = cam.projection == .orthographic,
            .ortho_half_h = cam.ortho_size,
            .dof = cam.dof.view(),
            .exposure = cam.exposure,
        };
    }
};

/// An arm from a target entity to the camera, which sits at its end and looks back along it at the
/// target. `yaw` turns the arm about +y (0 puts the camera behind a target that looks along -z),
/// `pitch` raises it above the target (positive looks down on the target), both in radians. Files
/// hold them as `yaw_deg` and `pitch_deg`. The arm lags behind the target by `position_lag` and turns
/// by `rotation_lag`, and pulls in when something on its `collision_layers` stands in the way.
///
/// A third-person camera feeds it with `look` and `zoom`. A top-down or fixed-angle camera is an arm
/// the game does not feed: a pitch of 60 to 90 degrees and `follow_rotation` off keep its angle
/// whatever the target does.
pub const CameraSwingArm3D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"3d";
    pub const scene_hints = .{
        .target = .{ .pick = .{ .entity_with = .{ .component = tr.Transform3D } } },
        .collision_layers = .{ .layers_of = "Collider3D" },
    };
    /// The entity the arm starts from. With null, or a destroyed entity, the arm's root stays where it
    /// last was; while there never was a target the camera is not placed at all.
    target: Entity = Entity.null_entity,
    /// Added to the target's world position, in world axes: the root of the arm, the point the camera
    /// looks at (head height).
    target_offset: Vec3 = .{ .y = 1.4 },
    /// Added at the camera's end of the arm, in the camera's own axes: x moves it right (over the
    /// shoulder), y up and z back. The probe sweeps to this point too.
    socket_offset: Vec3 = .{},
    yaw: f32 = 0,
    /// The yaw in degrees, the file's twin of `yaw`: about +y, 0 puts the camera behind a target that
    /// looks along -z and positive turns the view left.
    yaw_deg: f32 = 0,
    pitch: f32 = 0.35,
    /// The pitch in degrees, the file's twin of `pitch`. Positive looks down on the target.
    pitch_deg: f32 = std.math.radiansToDegrees(@as(f32, 0.35)),
    /// How long the arm is, in metres: the distance from its root to the camera. A collision can pull
    /// the camera closer.
    length: f32 = 4,
    /// The shortest `length` that `zoom` allows, in metres.
    min_length: f32 = 1,
    /// The longest `length` that `zoom` allows, in metres.
    max_length: f32 = 12,
    /// The lowest pitch that `look` allows, in degrees.
    min_pitch_deg: f32 = -20,
    /// The highest pitch that `look` allows, in degrees.
    max_pitch_deg: f32 = 80,
    /// Turn the arm with the target's heading, its turn about +y: `yaw` then counts from the way the
    /// target faces, so the camera stays behind it as it turns. The target's pitch and roll never
    /// tilt the arm.
    follow_rotation: bool = false,
    position_lag: Damping = .{ .exp_per_second = 12 },
    /// How the arm turns toward its yaw and pitch, and the target's heading with `follow_rotation`.
    rotation_lag: Damping = .none,
    /// Radius of the sphere cast from the root to the camera; the camera stays this far from walls.
    collision_radius: f32 = 0.25,
    /// The collision layers the arm pulls in for, one bit per layer of the game (`L.mask(&.{ .world, .water }).bits`),
    /// every layer by default. Triggers, the target and the entities below the target never stop it. A change
    /// counts from the next tick.
    collision_layers: u64 = layers.LayerMask.everything.bits,
    /// How fast the camera moves back out after a collision pulled it in, metres per second.
    recover_speed: f32 = 6,
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_runtime = .{ "yaw", "pitch" };
    pub const Runtime = struct {
        root: Vec3 = .{},
        have_root: bool = false,
        rot: Quat = .{},
        /// The target's heading the arm last saw, kept while the target is gone.
        heading: f32 = 0,
        eff_length: f32 = 0,
    };

    /// Turns the arm. `d.x` is yaw (positive turns the view right), `d.y` pitch (positive looks down
    /// on the target), both in radians.
    pub fn look(a: *CameraSwingArm3D, d: m.Vec2) void {
        a.yaw -= d.x;
        a.pitch = std.math.clamp(a.pitch + d.y, std.math.degreesToRadians(a.min_pitch_deg), std.math.degreesToRadians(a.max_pitch_deg));
    }

    /// Makes the arm shorter (negative) or longer (positive).
    pub fn zoom(a: *CameraSwingArm3D, delta: f32) void {
        a.length = std.math.clamp(a.length + delta, a.min_length, a.max_length);
    }

    fn aim(a: *const CameraSwingArm3D, heading: f32) Quat {
        return Quat.fromEuler(-a.pitch, if (a.follow_rotation) a.yaw + heading else a.yaw, 0);
    }

    fn socket(a: *const CameraSwingArm3D, root: Vec3, rot: Quat, length: f32) Vec3 {
        return root.add(rot.rotate(Vec3.v(a.socket_offset.x, a.socket_offset.y, a.socket_offset.z + length)));
    }

    pub fn sceneNotes(a: *const CameraSwingArm3D, w: *ecs.World, _: Entity, out: *scene.Notes) void {
        if (targetPoint(w, a.target, a.target_offset) == null) out.problem("target: no entity with a Transform3D is set, so the rig does not place the camera and it stays at its Transform3D", .{});
    }
};

/// Trauma-based shake of any `Camera3D`, the 3D twin of `CameraShake2D`. `trauma` (0..1) decays by
/// `decay` per second. Each tick the view moves by `amplitude` (metres, in the camera's own axes) and
/// turns by `rotation_amplitude_deg` (pitch, yaw and roll), each scaled by `trauma^2` and by smooth value
/// noise in -1..1 of its own channel, read at `phase`. `phase` advances by `frequency` per second and
/// starts again at 0 once the trauma is gone. The noise comes from `seed`, so a shake is the same for the
/// same seed, trauma and tick rate. `camera3d.viewAt` adds the shake to the view and does not interpolate
/// it between ticks; `camera3d.current` leaves it out. Add trauma with `camera3d.addTrauma`.
pub const CameraShake3D = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"3d";
    pub const scene_skip = .{ "trauma", "offset", "rotation", "phase" };
    trauma: f32 = 0,
    /// Trauma lost per second. Trauma 1 at decay 1.6 dies out in 0.625 seconds.
    decay: f32 = 1.6,
    /// The largest move on each axis of the camera, in metres, reached at trauma 1.
    amplitude: Vec3 = .{ .x = 0.12, .y = 0.08, .z = 0 },
    /// The largest turn in pitch (x), yaw (y) and roll (z), in degrees, reached at trauma 1.
    rotation_amplitude_deg: Vec3 = .{ .x = 1.5, .y = 1.5, .z = 3 },
    /// How fast the noise changes: the lattice points of the noise it passes per second.
    frequency: f32 = 18,
    seed: u32 = 0,
    /// The move of the last tick, in the camera's axes (read-only).
    offset: Vec3 = .{},
    /// The turn of the last tick, in the camera's axes (read-only).
    rotation: Quat = .{},
    phase: f32 = 0,

    fn step(s: *CameraShake3D, dt: f32) void {
        s.trauma = @max(s.trauma - dt * s.decay, 0);
        if (s.trauma == 0) {
            s.phase = 0;
            s.offset = .{};
            s.rotation = .{};
            return;
        }
        s.phase += s.frequency * dt;
        const sq = s.trauma * s.trauma;
        var n: [6]f32 = undefined;
        for (&n, 0..) |*v, i| v.* = m.valueNoise1(s.phase, s.seed +% @as(u32, @intCast(i)) *% 0x9e3779b9) * sq;
        s.offset = .{ .x = n[0] * s.amplitude.x, .y = n[1] * s.amplitude.y, .z = n[2] * s.amplitude.z };
        const r = s.rotation_amplitude_deg.scale(std.math.pi / 180.0);
        s.rotation = Quat.fromEuler(n[3] * r.x, n[4] * r.y, n[5] * r.z);
    }
};

/// Mouse-look at the eye of the target. `yaw` and `pitch` are in radians; files hold `yaw_deg` and `pitch_deg`.
pub const FirstPerson = struct {
    pub const scene_group = "Camera";
    pub const scene_dims = .@"3d";
    pub const scene_hints = .{ .target = .{ .pick = .{ .entity_with = .{ .component = tr.Transform3D } } } };
    /// The entity whose eye the camera sits at. With null, or a destroyed entity, the camera keeps its
    /// position and only turns.
    target: Entity = Entity.null_entity,
    /// Added to the target's world position: the eye.
    eye_offset: Vec3 = .{ .y = 1.6 },
    yaw: f32 = 0,
    /// The yaw in degrees, the file's twin of `yaw`: about +y, 0 looks along -z and positive turns left.
    yaw_deg: f32 = 0,
    /// Positive looks up.
    pitch: f32 = 0,
    /// The pitch in degrees, the file's twin of `pitch`. Positive looks up.
    pitch_deg: f32 = 0,
    /// The lowest pitch that `look` allows, in degrees.
    min_pitch_deg: f32 = -88,
    /// The highest pitch that `look` allows, in degrees.
    max_pitch_deg: f32 = 88,

    pub const scene_runtime = .{ "yaw", "pitch" };

    /// Turns the view. `d.x` is yaw (positive turns right), `d.y` pitch (positive looks up), in radians.
    pub fn look(f: *FirstPerson, d: m.Vec2) void {
        f.yaw -= d.x;
        f.pitch = std.math.clamp(f.pitch + d.y, std.math.degreesToRadians(f.min_pitch_deg), std.math.degreesToRadians(f.max_pitch_deg));
    }

    pub fn rotation(f: *const FirstPerson) Quat {
        return Quat.fromEuler(f.pitch, f.yaw, 0);
    }

    pub fn sceneNotes(f: *const FirstPerson, w: *ecs.World, _: Entity, out: *scene.Notes) void {
        if (targetPoint(w, f.target, f.eye_offset) == null) out.problem("target: no entity with a Transform3D is set, so the rig only turns the camera and it stays at the position of its Transform3D", .{});
    }
};

/// What the brain calls to keep a camera out of walls: a sphere of `radius` swept from `from` to
/// `to` that hits the colliders of `layers` (`CameraSwingArm3D.collision_layers`) and passes over
/// `target` and the entities below it. Return the fraction (0..1) of the way the sphere gets before it
/// hits something, or null when the way is clear.
pub const CollisionFn = *const fn (ctx: ?*anyopaque, probe: Probe) ?f32;

pub const Probe = struct {
    from: Vec3,
    to: Vec3,
    radius: f32,
    layers: u64,
    target: Entity,
};

pub const CollisionHook = struct {
    ctx: ?*anyopaque = null,
    cast: CollisionFn,
};

/// What the renderer needs to know about the camera.
pub const View3D = struct {
    pos: Vec3 = .{},
    rot: Quat = .{},
    fov: f32 = 1.0,
    near: f32 = 0.1,
    far: f32 = 200,
    ortho: bool = false,
    ortho_half_h: f32 = 10,
    dof: Dof = .{},
    exposure: Exposure = .{},

    pub fn viewMatrix(v: View3D) Mat4 {
        return Mat4.compose(v.pos, v.rot, Vec3.one).inverseAffine();
    }

    pub fn worldMatrix(v: View3D) Mat4 {
        return Mat4.compose(v.pos, v.rot, Vec3.one);
    }

    pub fn projection(v: View3D, aspect: f32) Mat4 {
        if (v.ortho) return Mat4.orthographic(.{ .l = -v.ortho_half_h * aspect, .r_ = v.ortho_half_h * aspect, .b = -v.ortho_half_h, .t = v.ortho_half_h, .near = v.near, .far = v.far });
        return Mat4.perspective(v.fov, aspect, v.near, v.far);
    }

    pub fn forward(v: View3D) Vec3 {
        return v.rot.rotate(Vec3.forward);
    }

    pub fn mix(a: View3D, b: View3D, k: f32) View3D {
        if (k >= 1) return b;
        if (k <= 0) return a;
        return .{
            .pos = a.pos.lerp(b.pos, k),
            .rot = Quat.slerp(a.rot, b.rot, k),
            .fov = m.lerp(a.fov, b.fov, k),
            .near = m.lerp(a.near, b.near, k),
            .far = m.lerp(a.far, b.far, k),
            .ortho = if (k < 0.5) a.ortho else b.ortho,
            .ortho_half_h = m.lerp(a.ortho_half_h, b.ortho_half_h, k),
            .dof = Dof.mix(a.dof, b.dof, k),
            .exposure = Exposure.mix(a.exposure, b.exposure, k),
        };
    }
};

pub const CameraBrain3D = struct {
    live: Entity = Entity.null_entity,
    prev: View3D = .{},
    cur: View3D = .{},
    valid: bool = false,
    blend: Blending = .{},
    collision: ?CollisionHook = null,
    /// Multiplies every `addTrauma`. 0 turns shake off (an accessibility setting).
    shake_scale: f32 = 1,
    /// The shake of the live camera this tick, in its own axes. Null when it has no `CameraShake3D`.
    shake: ?Shake = null,
    /// Ticks run so far; stamps `Camera3D.rt.enabled_tick`.
    tick: u32 = 0,
    /// Counts the cuts (a view that jumped instead of moving); temporal effects start again when it changes.
    cuts: u32 = 0,

    pub const Blending = struct {
        active: bool = false,
        from: View3D = .{},
        t: f32 = 0,
        seconds: f32 = 0,
        curve: Ease = .smooth,
    };

    pub const Shake = struct { offset: Vec3, rotation: Quat };

    /// The view `alpha` of the way through the tick (0..1): the views of the last two ticks are
    /// interpolated, and the shake of the current tick is added on top.
    pub fn interpolated(b: *const CameraBrain3D, alpha: f32) View3D {
        var v = View3D.mix(b.prev, b.cur, alpha);
        const s = b.shake orelse return v;
        v.pos = v.pos.add(v.rot.rotate(s.offset));
        v.rot = v.rot.mul(s.rotation);
        return v;
    }

    fn reach(b: *const CameraBrain3D, a: *const CameraSwingArm3D, root: Vec3, rot: Quat) f32 {
        const hook = b.collision orelse return a.length;
        const f = hook.cast(hook.ctx, .{ .from = root, .to = a.socket(root, rot, a.length), .radius = a.collision_radius, .layers = a.collision_layers, .target = a.target }) orelse return a.length;
        return std.math.clamp(a.length * f, 0.05, a.length);
    }

    fn showNow(b: *CameraBrain3D, cand: ?Cand) void {
        const c = cand orelse {
            b.live = Entity.null_entity;
            b.shake = null;
            b.prev = b.cur;
            return;
        };
        if (!b.valid or !b.live.eql(c.e)) b.cuts +%= 1;
        b.live = c.e;
        b.shake = null;
        b.blend.active = false;
        b.prev = c.view;
        b.cur = c.view;
        b.valid = true;
    }
};

/// Registers the brain and the camera system (`.post_update`, set `.camera`). The camera runs after `.physics` and
/// `.game` and before `.view`, whatever order the modules and the game's systems are added in; a system that reads
/// the view joins `.view`. Calling it again does nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.insertResource(CameraBrain3D{});
    w.configureSet(.post_update, .camera, .{ .after = &.{ .transform, .physics, .game, .react }, .before = &.{.view} });
    w.addSystemWith(.post_update, .{ .set = .camera, .name = "camera3d.update", .edit = true }, update);
}

pub fn brain(w: *ecs.World) *CameraBrain3D {
    return w.resource(CameraBrain3D).?;
}

/// The view as of the last tick, no interpolation.
pub fn current(w: *ecs.World) View3D {
    return brain(w).cur;
}

/// The live view `alpha` of the way through the tick, with the live camera's shake. The brain has no view
/// before the first tick or `snap`.
pub fn viewAt(w: *ecs.World, alpha: f32) View3D {
    return brain(w).interpolated(alpha);
}

/// Adds trauma (0..1, clamped at 1) to the live camera, scaled by `CameraBrain3D.shake_scale`. A camera
/// without `CameraShake3D` ignores it.
pub fn addTrauma(w: *ecs.World, amount: f32) void {
    const live = brain(w).live;
    if (!live.isNull()) addTraumaTo(w, live, amount);
}

/// Adds trauma to camera `e`, whether or not it is live.
pub fn addTraumaTo(w: *ecs.World, e: Entity, amount: f32) void {
    const s = w.get(CameraShake3D, e) orelse return;
    s.trauma = @min(s.trauma + amount * brain(w).shake_scale, 1.0);
}

/// 0 turns every shake off, 1 is full strength. For an accessibility option. Trauma already
/// accumulated still plays out.
pub fn setShakeScale(w: *ecs.World, scale: f32) void {
    brain(w).shake_scale = scale;
}

/// Places every camera now and cuts the view.
pub fn snap(w: *ecs.World) void {
    run(.{ .w = w, .dt = 0, .snapping = true });
}

pub fn update(w: *ecs.World) void {
    run(.{ .w = w, .dt = w.time().dt, .snapping = false });
}

const Cand = struct { e: Entity, cam: Camera3D, view: View3D, shake: ?CameraBrain3D.Shake = null };

fn better(a: Cand, b: Cand) bool {
    if (a.cam.priority != b.cam.priority) return a.cam.priority > b.cam.priority;
    if (a.cam.rt.enabled_tick != b.cam.rt.enabled_tick) return a.cam.rt.enabled_tick > b.cam.rt.enabled_tick;
    return a.e.index < b.e.index;
}

fn dampFactor(d: Damping, dt: f32, snapping: bool) f32 {
    return if (snapping) 1 else d.factor(dt);
}

/// Where the rig of camera `e` puts it when the view cuts to it, as `snap` and the first tick of a game
/// do: a `CameraSwingArm3D` at rest, with no lag, its length from its target and pulled in by the brain's
/// collision hook, or a `FirstPerson` at its target's eye, else where the camera is. It reads the
/// transforms as they are now and writes nothing. Null when no rig places the camera: it holds none, or
/// its arm has no target.
pub fn rigPose(w: *ecs.World, e: Entity) ?tr.GlobalTransform3D {
    const own = tr.computeWorld3D(w, e) orelse return null;
    if (w.get(CameraSwingArm3D, e)) |a| {
        if (a.target.isNull() or !w.isAlive(a.target)) return null;
        const g = tr.computeWorld3D(w, a.target) orelse return null;
        const root = g.pos.add(a.target_offset);
        const rot = a.aim(g.rot.toEuler().y);
        const length = if (w.resource(CameraBrain3D)) |b| b.reach(a, root, rot) else a.length;
        return .{ .pos = a.socket(root, rot, length), .rot = rot, .scale = own.scale };
    }
    const f = w.get(FirstPerson, e) orelse return null;
    return .{ .pos = placeOf(w, f.target, f.eye_offset) orelse own.pos, .rot = f.rotation(), .scale = own.scale };
}

fn placeOf(w: *ecs.World, target: Entity, offset: Vec3) ?Vec3 {
    if (target.isNull() or !w.isAlive(target)) return null;
    return (tr.computeWorld3D(w, target) orelse return null).pos.add(offset);
}

fn run(o: struct { w: *ecs.World, dt: f32, snapping: bool }) void {
    const b = brain(o.w);
    const edit = o.w.editing();
    b.tick +%= 1;
    var best: ?Cand = null;
    var q = o.w.query(.{ *Camera3D, *tr.Transform3D }).chunks();
    while (q.next()) |ch| {
        const cams = ch.slice(Camera3D);
        const xfs = ch.slice(tr.Transform3D);
        for (ch.entities(), cams, xfs) |e, *cam, *xf| {
            if (!cam.enabled) {
                cam.rt.was_enabled = false;
                continue;
            }
            if (!cam.rt.was_enabled) {
                cam.rt.was_enabled = true;
                cam.rt.enabled_tick = b.tick;
            }
            var shake: ?CameraBrain3D.Shake = null;
            if (!edit) {
                if (o.w.get(CameraSwingArm3D, e)) |arm| stepArm(.{ .w = o.w, .b = b, .a = arm, .xf = xf, .dt = o.dt, .snapping = o.snapping });
                if (o.w.get(FirstPerson, e)) |f| stepFirstPerson(o.w, f, xf);
                if (o.w.get(CameraShake3D, e)) |s| {
                    if (!o.snapping) s.step(o.dt);
                    if (s.trauma > 0) shake = .{ .offset = s.offset, .rotation = s.rotation };
                }
            }
            // A camera under a parent still reports its world transform.
            const placed = tr.computeWorld3D(o.w, e) orelse tr.GlobalTransform3D.of(xf.*);
            const g = if (edit) rigPose(o.w, e) orelse placed else placed;
            const cand = Cand{ .e = e, .cam = cam.*, .view = cam.view(g), .shake = shake };
            if (best == null or better(cand, best.?)) best = cand;
        }
    }
    if (edit) return b.showNow(best);
    resolve(b, best, o.dt, o.snapping);
}

fn targetPoint(w: *ecs.World, target: Entity, offset: Vec3) ?Vec3 {
    if (target.isNull() or !w.isAlive(target)) return null;
    const g = tr.world3D(w, target) orelse return null;
    return g.pos.add(offset);
}

fn stepArm(args: struct { w: *ecs.World, b: *CameraBrain3D, a: *CameraSwingArm3D, xf: *tr.Transform3D, dt: f32, snapping: bool }) void {
    const a = args.a;
    const cut = !a.rt.have_root or args.snapping;
    if (targetPoint(args.w, a.target, a.target_offset)) |want| {
        if (a.follow_rotation) a.rt.heading = tr.world3D(args.w, a.target).?.rot.toEuler().y;
        if (cut) {
            a.rt.root = want;
            a.rt.have_root = true;
            a.rt.eff_length = a.length;
        } else {
            a.rt.root = a.rt.root.lerp(want, dampFactor(a.position_lag, args.dt, args.snapping));
        }
    }
    if (!a.rt.have_root) return;
    const want_rot = a.aim(a.rt.heading);
    a.rt.rot = if (cut or a.rotation_lag == .none) want_rot else Quat.slerp(a.rt.rot, want_rot, a.rotation_lag.factor(args.dt));
    const length = args.b.reach(a, a.rt.root, a.rt.rot);
    // Pull in at once, ease back out.
    if (args.snapping or length < a.rt.eff_length) {
        a.rt.eff_length = length;
    } else {
        a.rt.eff_length = @min(length, a.rt.eff_length + a.recover_speed * args.dt);
    }
    args.xf.pos = a.socket(a.rt.root, a.rt.rot, a.rt.eff_length);
    args.xf.rot = a.rt.rot;
}

fn stepFirstPerson(w: *ecs.World, f: *FirstPerson, xf: *tr.Transform3D) void {
    if (targetPoint(w, f.target, f.eye_offset)) |p| xf.pos = p;
    xf.rot = f.rotation();
}

fn resolve(b: *CameraBrain3D, cand: ?Cand, dt: f32, snapping: bool) void {
    const c = cand orelse {
        b.live = Entity.null_entity;
        b.shake = null;
        b.prev = b.cur;
        return;
    };
    var cut = snapping or !b.valid;
    var started = false;
    if (!b.live.eql(c.e)) {
        if (!cut) switch (c.cam.blend_in) {
            .cut => cut = true,
            .ease => |e| if (e.seconds > 0) {
                b.blend = .{ .active = true, .from = b.cur, .t = 0, .seconds = e.seconds, .curve = e.curve };
                started = true;
            } else {
                cut = true;
            },
        };
        b.live = c.e;
    }
    if (cut) {
        b.blend.active = false;
        b.cuts +%= 1;
    }
    b.shake = c.shake;
    var final = c.view;
    if (b.blend.active) {
        if (!started) b.blend.t += dt;
        if (b.blend.t >= b.blend.seconds) {
            b.blend.active = false;
        } else {
            final = View3D.mix(b.blend.from, c.view, b.blend.curve.apply(b.blend.t / b.blend.seconds));
        }
    }
    b.prev = if (cut) final else b.cur;
    b.cur = final;
    b.valid = true;
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

fn testWorld() !ecs.World {
    var w = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 1, .link = null });
    tr.install3D(&w);
    install(&w);
    return w;
}

test "camera3d: the swing arm keeps its length, follows the target and clamps pitch" {
    var w = try testWorld();
    defer w.deinit();
    const hero = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(5, 0, 5) }});
    const cam = w.spawn(.{
        tr.Transform3D{},
        Camera3D{},
        CameraSwingArm3D{ .target = hero, .length = 4, .pitch = 0.3, .position_lag = .none, .target_offset = Vec3.v(0, 1, 0) },
    });
    w.update(1.0 / 60.0);
    snap(&w);
    const v = current(&w);
    const pivot = Vec3.v(5, 1, 5);
    try testing.expectApproxEqAbs(@as(f32, 4), v.pos.sub(pivot).length(), 1e-4);
    // Behind the target (+z for yaw 0) and above it.
    try testing.expect(v.pos.z > pivot.z and v.pos.y > pivot.y);
    // The camera looks at the pivot.
    try testing.expect(v.forward().dot(pivot.sub(v.pos).normalized()) > 0.9999);
    // Pitch is clamped by `look`.
    const o = w.get(CameraSwingArm3D, cam).?;
    o.look(m.Vec2.v(0, 100));
    try testing.expectApproxEqAbs(std.math.degreesToRadians(@as(f32, 80)), o.pitch, 1e-5);
    o.look(m.Vec2.v(0, -100));
    try testing.expectApproxEqAbs(std.math.degreesToRadians(@as(f32, -20)), o.pitch, 1e-5);
    // Following: move the target, one tick later the camera has moved by the same offset.
    o.pitch = 0.3;
    w.get(tr.Transform3D, hero).?.pos = Vec3.v(9, 0, 5);
    w.update(1.0 / 60.0);
    try testing.expectApproxEqAbs(@as(f32, 9), current(&w).pos.x, 1e-4);
}

fn wallAt3(_: ?*anyopaque, p: Probe) ?f32 {
    // A wall at z = 7 (the camera sits behind the pivot at z = 5, wanting z = 9).
    if (p.to.z <= 7 or p.from.z >= 7) return null;
    return (7 - p.from.z) / (p.to.z - p.from.z);
}

test "camera3d: the collision hook pulls the swing arm in, and it eases back out" {
    var w = try testWorld();
    defer w.deinit();
    const hero = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(0, 0, 5) }});
    _ = w.spawn(.{
        tr.Transform3D{},
        Camera3D{},
        CameraSwingArm3D{ .target = hero, .length = 4, .pitch = 0, .position_lag = .none, .target_offset = .{} },
    });
    brain(&w).collision = .{ .cast = wallAt3 };
    w.update(1.0 / 60.0);
    snap(&w);
    try testing.expectApproxEqAbs(@as(f32, 7), current(&w).pos.z, 1e-3);
    // Remove the wall: the camera leaves at `recover_speed`, not at once.
    brain(&w).collision = null;
    w.update(1.0 / 60.0);
    const z1 = current(&w).pos.z;
    try testing.expect(z1 > 7 and z1 < 8);
    for (0..120) |_| w.update(1.0 / 60.0);
    try testing.expectApproxEqAbs(@as(f32, 9), current(&w).pos.z, 1e-3);
}

test "camera3d: first person clamps pitch and sits at the eye" {
    var w = try testWorld();
    defer w.deinit();
    const hero = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(1, 0, 2) }});
    const cam = w.spawn(.{ tr.Transform3D{}, Camera3D{}, FirstPerson{ .target = hero, .eye_offset = Vec3.v(0, 1.7, 0) } });
    w.update(1.0 / 60.0);
    const f = w.get(FirstPerson, cam).?;
    f.look(m.Vec2.v(0, 5));
    try testing.expectApproxEqAbs(std.math.degreesToRadians(@as(f32, 88)), f.pitch, 1e-5);
    try testing.expectApproxEqAbs(std.math.degreesToRadians(@as(f32, 88)), f.pitch, 1e-5);
    f.pitch = 0;
    f.look(m.Vec2.v(std.math.pi / 2.0, 0));
    w.update(1.0 / 60.0);
    const v = current(&w);
    try testing.expect(v.pos.approx(Vec3.v(1, 1.7, 2), 1e-4));
    // Turning right by a quarter from -z looks along +x.
    try testing.expect(v.forward().approx(Vec3.v(1, 0, 0), 1e-4));
}

test "camera3d: the brain picks by priority, blends with the entered camera's blend, ties go to the newest" {
    var w = try testWorld();
    defer w.deinit();
    const a = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, 0) }, Camera3D{} });
    w.update(1.0 / 60.0);
    try testing.expect(brain(&w).live.eql(a));
    const b = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(10, 0, 0) }, Camera3D{ .priority = 5, .blend_in = Blend.over(1.0) } });
    w.update(0.5);
    try testing.expect(brain(&w).live.eql(b));
    // Half way through the blend the view is between the two.
    w.update(0.25);
    const x = current(&w).pos.x;
    try testing.expect(x > 0.5 and x < 9.5);
    w.update(1.0);
    try testing.expectApproxEqAbs(@as(f32, 10), current(&w).pos.x, 1e-4);
    // Disable b: back to a, with a's blend (a cut).
    w.get(Camera3D, b).?.enabled = false;
    w.update(1.0 / 60.0);
    try testing.expect(brain(&w).live.eql(a));
    try testing.expectApproxEqAbs(@as(f32, 0), current(&w).pos.x, 1e-4);
    // Equal priority: the camera enabled last wins.
    const c = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(3, 0, 0) }, Camera3D{} });
    w.update(1.0 / 60.0);
    try testing.expect(brain(&w).live.eql(c));
}

test "camera3d: orthographic and perspective projections map the view centre to the clip centre" {
    const v = View3D{ .pos = Vec3.v(0, 0, 10), .fov = 1.0, .near = 1, .far = 50 };
    const vp = v.projection(2.0).mul(v.viewMatrix());
    const c = vp.transform4(Vec3.v(0, 0, 0));
    try testing.expectApproxEqAbs(@as(f32, 0), c.x / c.w, 1e-5);
    const o = View3D{ .pos = Vec3.v(0, 0, 10), .ortho = true, .ortho_half_h = 5, .near = 1, .far = 50 };
    const oc = o.projection(2.0).mul(o.viewMatrix()).transform4(Vec3.v(10, 5, 0));
    try testing.expectApproxEqAbs(@as(f32, 1), oc.x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 1), oc.y, 1e-5);
}

test "camera3d: depth of field follows the live camera and blends with the view" {
    var w = try testWorld();
    defer w.deinit();
    const a = w.spawn(.{ tr.Transform3D{}, Camera3D{} });
    w.update(1.0 / 60.0);
    try testing.expect(!current(&w).dof.active());
    // A camera with far blur takes over with a blend: the far side fades in and the distance is its own.
    const b = w.spawn(.{ tr.Transform3D{}, Camera3D{ .priority = 5, .blend_in = Blend.over(1.0), .dof = .{ .far = true, .far_distance = 20, .amount = 0.2 } } });
    w.update(0.5);
    w.update(0.25);
    const mid = current(&w).dof;
    try testing.expect(mid.far.on and !mid.near.on);
    try testing.expect(mid.far.size > 0.1 and mid.far.size < 0.2 * 64);
    try testing.expectEqual(@as(f32, 20), mid.far.distance);
    w.update(1.0);
    try testing.expectApproxEqAbs(@as(f32, 0.2 * 64), current(&w).dof.far.size, 1e-3);
    // Back to a camera without it: a cut, no blur.
    w.get(Camera3D, b).?.enabled = false;
    w.update(1.0 / 60.0);
    try testing.expect(brain(&w).live.eql(a));
    try testing.expect(!current(&w).dof.active());
    // Two cameras with blur blend their distances.
    const mixed = Dof.mix((DepthOfField{ .far = true, .far_distance = 10, .amount = 0.1 }).view(), (DepthOfField{ .far = true, .far_distance = 30, .amount = 0.1 }).view(), 0.5);
    try testing.expectApproxEqAbs(@as(f32, 20), mixed.far.distance, 1e-4);
}
