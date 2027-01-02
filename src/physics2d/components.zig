//! Components of the 2D physics layer. Units are pixels, y grows down, angles are radians.
const b2 = @import("box2d");
const cfg = @import("../ecs/config.zig");
const m = @import("../math.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const world = @import("world.zig");

pub const Vec2 = m.Vec2;
pub const Entity = cfg.Entity;

/// The transform types live in `transform.zig`; physics re-exports them. `Transform2D` is local to the
/// parent, `GlobalTransform2D` is the world transform, and static and kinematic bodies follow the
/// world transform of their entity. See `transform.zig` for the hierarchy rules.
pub const Transform2D = tr.Transform2D;
pub const GlobalTransform2D = tr.GlobalTransform2D;
pub const PrevTransform2D = tr.PrevTransform2D;
pub const ChildOf = tr.ChildOf;

/// The axes a dynamic body does not move along (`Body2D.lock_translation`).
pub const AxisLocks = struct {
    x: bool = false,
    y: bool = false,

    pub const all: AxisLocks = .{ .x = true, .y = true };
};

/// The one axis a 2D body turns about, z, out of the screen (`Body2D.lock_rotation`).
pub const RotationLock = struct {
    z: bool = false,
};

pub const BodyKind = enum(u8) {
    /// Never moves by itself. Writing `Transform2D` teleports it.
    static,
    /// Moves by `velocity` and `angular_velocity`, is never pushed, and pushes dynamic bodies.
    kinematic,
    /// Simulated by Box2D.
    dynamic,
    /// A character: set `velocity`, the physics layer calls move_and_slide and writes the
    /// slid velocity and the floor, wall and ceiling flags to `CharacterState2D`. It is a kinematic
    /// body in Box2D, so triggers and dynamic bodies see it. See `CharacterState2D`.
    character,
};

/// A rigid body. The shape comes from `Collider2D` on the same entity. A body is created on the
/// first tick it has `Transform2D`, `Body2D` and `Collider2D`, and destroyed with the entity or when
/// either of `Body2D` and `Collider2D` is removed. Edits to `Collider2D`, `kind`, `gravity_scale`,
/// the locks, damping or `bullet` after creation are picked up by setting `rebuild`. It derives a
/// `PrevTransform2D`, so the body moves smoothly between ticks.
pub const Body2D = struct {
    pub const scene_group = "Physics";
    pub const scene_needs = .{ .install = @import("physics2d.zig"), .call = "physics2d.install", .partners = .{"Collider2D"} };
    pub const scene_dims = .@"2d";
    pub const scene_derives = .{tr.PrevTransform2D};
    kind: BodyKind = .dynamic,
    /// Pixels per second. In for kinematic and character bodies. For dynamic bodies it is in and
    /// out: the physics layer writes the simulated velocity back every tick, and a value that game
    /// code changed since then is applied to the body.
    velocity: Vec2 = .{},
    /// Radians per second. Kinematic and dynamic bodies. Files hold `angular_velocity_deg`, degrees per second.
    angular_velocity: f32 = 0,
    /// The angular velocity in degrees per second, the file's twin of `angular_velocity`.
    angular_velocity_deg: f32 = 0,
    /// Dynamic bodies only. Characters and kinematic bodies are not affected by gravity.
    gravity_scale: f32 = 1,
    /// Dynamic bodies only. Slows the body's movement over time, at this rate per second. 0 does not slow it.
    linear_damping: f32 = 0,
    /// Dynamic bodies only. Slows the body's spin over time, at this rate per second. 0 does not slow it.
    angular_damping: f32 = 0,
    /// Dynamic bodies only: `z` stops the body turning.
    lock_rotation: RotationLock = .{},
    /// Dynamic bodies only: the axes the body does not move along.
    lock_translation: AxisLocks = .{},
    /// Continuous collision against dynamic and kinematic bodies, for fast small bodies.
    bullet: bool = false,
    /// A body at rest may sleep: it is not simulated until something wakes it. False keeps it awake.
    can_sleep: bool = true,
    /// Set to recreate the Box2D body from the components on the next tick. Cleared by the layer.
    rebuild: bool = false,
    /// Engine state; leave it alone and never copy a live `Body2D` to another entity.
    rt: Runtime = .{},

    pub const scene_skip = .{ "rebuild", "rt" };
    pub const scene_runtime = .{"angular_velocity"};

    pub const Runtime = struct {
        alive: bool = false,
        /// The resource that owns the body, to drop its shape bookkeeping when the body goes.
        phys: ?*world.Physics2D = null,
        teleport: bool = false,
        moving: bool = false,
        layer: u8 = 0,
        body: b2.b2BodyId = std.mem.zeroes(b2.b2BodyId),
        shape: b2.b2ShapeId = std.mem.zeroes(b2.b2ShapeId),
        last_pos: Vec2 = .{},
        last_rot: f32 = 0,
        last_vel: Vec2 = .{},
        last_av: f32 = 0,
        /// The mover capsule of a character body, relative to the body origin.
        c1: Vec2 = .{},
        c2: Vec2 = .{},
        radius: f32 = 0,
        pushes: Pushes = .{},
    };

    pub const Pushes = struct {
        force: Vec2 = .{},
        torque: f32 = 0,
        impulse: Vec2 = .{},
        at_force: Vec2 = .{},
        at_moment: f32 = 0,
        at_impulse: Vec2 = .{},
        at_angular: f32 = 0,
        at_ref: Vec2 = .{},
        has_at: bool = false,
    };

    /// Pushes a dynamic body through its center of mass with `force` (kilograms times pixels per
    /// second squared). What a tick adds with this and the other pushes acts in the physics step of
    /// that tick (in `.post_update`) and is then cleared: a force that lasts is added every tick,
    /// from a system in `.update` or a script, and a frame that runs several ticks applies a force
    /// added once to one tick only. While the world is paused (`dt` of 0) it waits for the next step.
    /// Kinematic, static and character bodies ignore it.
    pub fn addForce(self: *Body2D, force: Vec2) void {
        self.rt.pushes.force = self.rt.pushes.force.add(force);
    }

    /// Turns a dynamic body about its center of mass; positive turns it the way a positive
    /// `angular_velocity` does.
    pub fn addTorque(self: *Body2D, torque: f32) void {
        self.rt.pushes.torque += torque;
    }

    /// Pushes a dynamic body with `force` at the world point `point`: a point off the center of mass
    /// also turns it.
    pub fn addForceAt(self: *Body2D, o: struct { force: Vec2, point: Vec2 }) void {
        const pushes = &self.rt.pushes;
        if (!pushes.has_at) {
            pushes.at_ref = o.point;
            pushes.has_at = true;
        }
        const r = o.point.sub(pushes.at_ref);
        pushes.at_force = pushes.at_force.add(o.force);
        pushes.at_moment += r.x * o.force.y - r.y * o.force.x;
    }

    /// Adds `impulse` over the mass to the velocity of a dynamic body before the step, on top of a
    /// `velocity` written in the same tick.
    pub fn addImpulse(self: *Body2D, impulse: Vec2) void {
        self.rt.pushes.impulse = self.rt.pushes.impulse.add(impulse);
    }

    /// As `addImpulse`, at the world point `point`: a point off the center of mass also changes the
    /// angular velocity.
    pub fn addImpulseAt(self: *Body2D, o: struct { impulse: Vec2, point: Vec2 }) void {
        const pushes = &self.rt.pushes;
        if (!pushes.has_at) {
            pushes.at_ref = o.point;
            pushes.has_at = true;
        }
        const r = o.point.sub(pushes.at_ref);
        pushes.at_impulse = pushes.at_impulse.add(o.impulse);
        pushes.at_angular += r.x * o.impulse.y - r.y * o.impulse.x;
    }

    /// Destroys the Box2D body, shapes included. The ECS runs it when the component goes away.
    pub fn deinit(self: *Body2D) void {
        self.dropBody(.{ .gone = true });
    }

    /// Destroys the Box2D body, if there is one; `gone` when no body replaces it (see `Physics2D.destroyBody`).
    pub fn dropBody(self: *Body2D, o: struct { gone: bool }) void {
        const rt = &self.rt;
        if (!rt.alive) return;
        const p = rt.phys.?;
        p.destroyBody(.{ .entity = p.entityOfBody(rt.body).?, .body = rt.body, .shapes = &.{rt.shape}, .gone = o.gone });
        rt.alive = false;
        rt.phys = null;
    }
};

/// How many contacts a character remembers between ticks, to tell new contacts from old ones.
pub const max_character_contacts = 8;

/// Settings and results of a `.character` body. Add it next to `Body2D{ .kind = .character }`. It is a
/// separate component so that bodies that are not characters do not pay for it. A character body
/// without it gets one at the end of its first tick and is not moved until the next.
pub const CharacterState2D = struct {
    pub const scene_group = "Physics";
    pub const scene_dims = .@"2d";
    // Results of the last move_and_slide.
    on_floor: bool = false,
    on_wall: bool = false,
    on_ceiling: bool = false,
    /// Normal of the wall that stopped the character, valid while `on_wall`.
    wall_normal: Vec2 = .{},

    // Settings.
    /// A character that was on the floor and is not moving up is pulled down by at most this much
    /// to stay on the ground over small steps. 0 turns it off.
    floor_snap: f32 = 1,

    /// Entities touched at the end of the last move; used to raise collision enter and exit.
    touching: [max_character_contacts]Entity = @splat(Entity.null_entity),
    touching_count: u8 = 0,

    pub const scene_skip = .{ "on_floor", "on_wall", "on_ceiling", "wall_normal", "touching", "touching_count" };
};

pub const Capsule = struct { a: Vec2, b: Vec2, radius: f32 };

/// Collider shapes. Sizes are in pixels and do not follow `Transform2D.scale`.
pub const Shape = union(enum) {
    /// Half extents.
    box: Vec2,
    circle: f32,
    capsule: Capsule,
};

/// The shape of a body, with its layer and material. One collider per entity. Make the type with
/// the game's layer enum: `physics2d.Layers(Layer).Collider2D`, so a layer that is not in the enum
/// does not compile.
///
/// A trigger (`is_trigger`) detects overlaps and never blocks. A `one_way` collider blocks characters
/// and kinematic movers only while they are above it and moving down; dynamic bodies treat it as an
/// ordinary solid. Characters move as capsules: a box collider becomes the capsule inscribed in
/// it, a circle becomes a capsule of zero length.
pub fn Collider2D(Layer: type) type {
    return struct {
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const LayerType = Layer;
        pub const scene_name = "Collider2D";
        pub const scene_dims = .@"2d";
        shape: Shape,
        offset: Vec2 = .{},
        layer: Layer,
        is_trigger: bool = false,
        one_way: bool = false,
        friction: f32 = 0.6,
        restitution: f32 = 0,
        density: f32 = 1,
    };
}
