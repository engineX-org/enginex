//! Components of the 3D physics layer. Units are meters, kilograms and seconds, y is up, angles are
//! radians. They mirror the 2D ones (`physics2d/components.zig`).
const cfg = @import("../ecs/config.zig");
const pose = @import("pose.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const world = @import("world.zig");

pub const Vec3 = pose.Vec3;
pub const Quat = pose.Quat;
pub const Entity = cfg.Entity;

pub const BodyKind = enum(u8) {
    /// Never moves by itself. Writing `Transform3D` teleports it.
    static,
    /// Moves by `velocity` and `angular_velocity`, is never pushed, and pushes dynamic bodies.
    kinematic,
    /// Simulated by Jolt.
    dynamic,
    /// A character: set `velocity`, the physics layer slides the character through the
    /// world (Jolt's CharacterVirtual: slopes, stairs, ground sticking) and writes the slid
    /// velocity and the floor, wall and ceiling state to `CharacterState3D`. The entity origin is
    /// the character's feet.
    character,
};

/// A rigid body. The shape comes from `Collider3D` on the same entity. A body is created on the first
/// tick it has `Transform3D`, `Body3D` and `Collider3D`, and destroyed with the entity or when either
/// of `Body3D` and `Collider3D` is removed. Edits to the collider, `kind`, damping, `gravity_scale`
/// and the flags after creation are picked up by setting `rebuild`. It derives a `PrevTransform3D`, so the
/// body moves smoothly between ticks.
pub const Body3D = struct {
    pub const scene_group = "Physics";
    pub const scene_needs = .{ .install = @import("physics3d.zig"), .call = "physics3d.install", .partners = .{"Collider3D"} };
    pub const scene_dims = .@"3d";
    pub const scene_derives = .{tr.PrevTransform3D};
    kind: BodyKind = .dynamic,
    /// Meters per second. In for kinematic and character bodies. For dynamic bodies it is in and
    /// out: the physics layer writes the simulated velocity back every tick, and a value that game
    /// code changed since then is applied to the body.
    velocity: Vec3 = .{},
    /// Radians per second around each world axis. Kinematic and dynamic bodies. Files hold
    /// `angular_velocity_deg`, degrees per second.
    angular_velocity: Vec3 = .{},
    /// The angular velocity in degrees per second, the file's twin of `angular_velocity`.
    angular_velocity_deg: Vec3 = .{},
    /// Dynamic bodies only. Characters and kinematic bodies are not affected by gravity.
    gravity_scale: f32 = 1,
    /// Dynamic bodies only. Slows the body's movement over time, at this rate per second. 0 does not slow it.
    linear_damping: f32 = 0,
    /// Dynamic bodies only. Slows the body's spin over time, at this rate per second. 0 does not slow it.
    angular_damping: f32 = 0.05,
    /// Dynamic bodies: the body never rotates (a pushable crate that must not tip over).
    lock_rotation: bool = false,
    /// Continuous collision for fast small bodies (Jolt's linear cast motion quality).
    bullet: bool = false,
    /// A body at rest may sleep: it is not simulated until something wakes it. False keeps it awake.
    can_sleep: bool = true,
    /// Set to recreate the Jolt body from the components on the next tick. Cleared by the layer.
    rebuild: bool = false,
    /// Engine state; leave it alone and never copy a live `Body3D` to another entity.
    rt: Runtime = .{},

    pub const scene_skip = .{ "rebuild", "rt" };
    pub const scene_runtime = .{"angular_velocity"};

    pub const Runtime = struct {
        alive: bool = false,
        /// The resource that owns the body, to drop its bookkeeping when the body goes.
        phys: ?*world.Physics3D = null,
        teleport: bool = false,
        moving: bool = false,
        /// The shape was invalid; the body is not retried until `rebuild` is set.
        failed: bool = false,
        layer: u8 = 0,
        /// Jolt body id (for a character, the id of its inner body).
        body: u32 = 0,
        /// The CharacterVirtual of a `.character` body.
        character: ?*anyopaque = null,
        last_pos: Vec3 = .{},
        last_rot: Quat = .{},
        last_vel: Vec3 = .{},
        last_av: Vec3 = .{},
    };

    /// Destroys the Jolt body, character included. The ECS runs it when the component goes away.
    pub fn deinit(self: *Body3D) void {
        if (self.rt.alive) {
            if (self.rt.phys) |p| p.destroyBody(&self.rt);
            self.rt.alive = false;
        }
    }
};

/// What a character stands on.
pub const GroundState = enum(u8) {
    /// Standing on ground it can walk on.
    on_ground,
    /// Touching ground that is too steep to stand on.
    on_steep_ground,
    /// In contact with something but not supported by it (a wall, a ceiling).
    not_supported,
    in_air,
};

/// Settings and results of a `.character` body. Add it next to `Body3D{ .kind = .character }`. It is a
/// separate component so that bodies that are not characters do not pay for it. A character body
/// without it gets one at the end of its first tick and is created with these defaults.
pub const CharacterState3D = struct {
    pub const scene_group = "Physics";
    pub const scene_dims = .@"3d";
    // Results of the last move.
    on_floor: bool = false,
    on_wall: bool = false,
    on_ceiling: bool = false,
    /// Same as `on_floor` but also true for ground that is too steep (`ground == .on_steep_ground`).
    ground: GroundState = .in_air,
    /// Normal of the ground under the character, valid while `ground` is `on_ground` or `on_steep_ground`.
    floor_normal: Vec3 = .{ .y = 1 },
    /// Normal of the wall that stopped the character, valid while `on_wall`.
    wall_normal: Vec3 = .{},
    /// Velocity of the ground under the character (a moving platform).
    floor_velocity: Vec3 = .{},
    /// The entity the character stands on, or null.
    floor_entity: Entity = Entity.null_entity,
    /// Seconds since the character was last on ground. 0 while on ground. Handy for coyote time:
    /// allow a jump while `air_time < 0.1`.
    air_time: f32 = 0,

    // Settings.
    /// Steepest slope the character can stand on and walk up, in degrees from horizontal.
    max_slope_deg: f32 = 50,
    /// Highest step the character walks up without jumping, in meters. 0 turns stairs off.
    step_height: f32 = 0.4,
    /// A character that was on the ground and is not moving up is pulled down by at most this much
    /// to stay on the ground over small steps and slopes. 0 turns it off.
    floor_snap: f32 = 0.5,
    /// Mass in kg, for the force on what the character stands on and pushes.
    mass: f32 = 70,
    /// Most force in newtons with which the character pushes dynamic bodies. 0 pushes nothing.
    push_strength: f32 = 100,
    /// Gap kept to walls, in meters.
    padding: f32 = 0.02,

    pub const scene_skip = .{ "on_floor", "on_wall", "on_ceiling", "ground", "floor_normal", "wall_normal", "floor_velocity", "floor_entity", "air_time" };
};

/// Index of a mesh given to `Physics3D.addMesh`.
pub const MeshId = u32;

pub const Capsule = struct {
    /// Half the length of the straight part, not counting the two caps.
    half_height: f32,
    radius: f32,
};

pub const Cylinder = struct {
    half_height: f32,
    radius: f32,
};

/// Collider shapes. Sizes are in meters and do not follow `Transform3D.scale`. A shape stands on the
/// y axis (capsule and cylinder). `convex_hull` takes the hull of the vertices of a mesh from
/// `Physics3D.addMesh`; `mesh` is the triangle soup of one, for static and kinematic bodies only.
pub const Shape = union(enum) {
    /// Half extents.
    box: Vec3,
    sphere: f32,
    capsule: Capsule,
    cylinder: Cylinder,
    convex_hull: MeshId,
    mesh: MeshId,
};

/// The shape of a body, with its layer and material. One collider per entity. Make the type with
/// the game's layer enum: `physics3d.Layers(Layer).Collider3D`, so a layer that is not in the enum
/// does not compile.
///
/// A trigger (`is_trigger`) detects overlaps and never blocks; it is a kinematic sensor in Jolt, so
/// it also sees bodies that sleep. A character is built from its shape as one capsule, sphere,
/// cylinder or box (convex hulls and meshes are not allowed).
pub fn Collider3D(Layer: type) type {
    return struct {
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const LayerType = Layer;
        pub const scene_name = "Collider3D";
        pub const scene_dims = .@"3d";
        shape: Shape,
        /// Shape center relative to the entity origin.
        offset: Vec3 = .{},
        layer: Layer,
        is_trigger: bool = false,
        friction: f32 = 0.6,
        restitution: f32 = 0,
        /// kg per cubic meter (Jolt's default is 1000).
        density: f32 = 1000,
    };
}
