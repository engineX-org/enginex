//! Components of the 2D physics layer. Units are pixels, y grows down, angles are radians.
const std = @import("std");
const b2 = @import("box2d");
const m = @import("../math.zig");
const cfg = @import("../ecs/config.zig");
const world = @import("world.zig");

pub const Vec2 = m.Vec2;
pub const Entity = cfg.Entity;

/// Where an entity is. The physics systems write it for dynamic, kinematic and character bodies and
/// read it for static bodies, so game code moves a kinematic body by writing `Body2D.velocity` and a
/// teleport goes through `physics.teleport`. `scale` is visual only: collider sizes are in
/// `Collider2D` and do not follow it.
pub const Transform2D = struct {
    pos: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,

    /// The transform to draw between two ticks: `Transform2D.interpolate(prev, cur, alpha)` where
    /// `alpha` is the fraction of the tick that has elapsed (the app loop's render alpha). The
    /// angle takes the short way around.
    pub fn interpolate(prev: PrevTransform2D, cur: Transform2D, alpha: f32) Transform2D {
        if (!prev.valid) return cur;
        var d = cur.rot - prev.rot;
        d = d - m.TAU * @round(d / m.TAU);
        return .{
            .pos = prev.pos.lerp(cur.pos, alpha),
            .rot = prev.rot + d * alpha,
            .scale = prev.scale.lerp(cur.scale, alpha),
        };
    }
};

/// Copy of `Transform2D` as it was at the start of the tick, for render interpolation. Add it next to
/// `Transform2D` on entities that are drawn between ticks; the physics layer refreshes it in
/// `.pre_update`, before any game code moves the entity, so it holds the place at the end of the
/// previous tick whoever moved the entity. A render system draws `Transform2D.interpolate(prev, cur,
/// alpha)`, which is `lerp(prev, cur, alpha)` (the angle takes the short way round). A new
/// `PrevTransform2D{}` is not valid yet and is drawn at `cur` until the next tick fills it.
/// After a teleport use `physics.teleport`, which sets it too, otherwise the entity is drawn sliding
/// from the old place for one frame.
pub const PrevTransform2D = struct {
    pos: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,
    valid: bool = false,

    pub fn of(t: Transform2D) PrevTransform2D {
        return .{ .pos = t.pos, .rot = t.rot, .scale = t.scale, .valid = true };
    }
};

/// Makes the entity a child. Every tick, in `.post_update` after the physics systems, the child's
/// `Transform2D` is set from its parent's:
///
///     pos   = parent.pos + rotate(parent.rot, offset * parent.scale)
///     rot   = parent.rot + rot
///     scale = parent.scale * scale
///
/// Chains work (a child of a child); a chain is resolved from its root down, whatever the order of
/// the entities in memory. Chains deeper than `hierarchy.max_depth` are left untouched.
///
/// Rule for a destroyed parent: children, and their children, are destroyed too, at the end of the
/// tick in which the parent is found dead (Unity and Godot do the same). A child whose `parent` is
/// the null entity is not a child yet and keeps its transform.
///
/// A child's transform is written after the physics step, so a child that has a collider follows its
/// parent with one tick of delay.
pub const ChildOf = struct {
    parent: Entity = Entity.null_entity,
    offset: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,
};

pub const BodyKind = enum(u8) {
    /// Never moves by itself. Writing `Transform2D` teleports it.
    static,
    /// Moves by `velocity` and `angular_velocity`, is never pushed, and pushes dynamic bodies.
    kinematic,
    /// Simulated by Box2D.
    dynamic,
    /// Godot's CharacterBody2D: set `velocity`, the physics layer calls move_and_slide and writes the
    /// slid velocity and the floor, wall and ceiling flags to `CharacterState2D`. It is a kinematic
    /// body in Box2D, so triggers and dynamic bodies see it. See `CharacterState2D`.
    character,
};

/// A rigid body. The shape comes from `Collider2D` on the same entity. A body is created on the
/// first tick it has `Transform2D`, `Body2D` and `Collider2D`, and destroyed with the entity or when
/// either of `Body2D` and `Collider2D` is removed. Edits to `Collider2D`, `kind`, `gravity_scale`,
/// `fixed_rotation`, damping or `bullet` after creation are picked up by setting `rebuild`.
pub const Body2D = struct {
    kind: BodyKind = .dynamic,
    /// Pixels per second. In for kinematic and character bodies. For dynamic bodies it is in and
    /// out: the physics layer writes the simulated velocity back every tick, and a value that game
    /// code changed since then is applied to the body.
    velocity: Vec2 = .{},
    /// Radians per second. Kinematic and dynamic bodies.
    angular_velocity: f32 = 0,
    /// Dynamic bodies only. Characters and kinematic bodies are not affected by gravity.
    gravity_scale: f32 = 1,
    linear_damping: f32 = 0,
    angular_damping: f32 = 0,
    fixed_rotation: bool = false,
    /// Continuous collision against dynamic and kinematic bodies, for fast small bodies.
    bullet: bool = false,
    can_sleep: bool = true,
    /// Set to recreate the Box2D body from the components on the next tick. Cleared by the layer.
    rebuild: bool = false,
    /// Engine state; leave it alone and never copy a live `Body2D` to another entity.
    rt: Runtime = .{},

    pub const scene_skip = .{ "rebuild", "rt" };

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
    };

    /// Destroys the Box2D body, shapes included. The ECS runs it when the component goes away.
    pub fn deinit(self: *Body2D) void {
        if (self.rt.alive) {
            if (self.rt.phys) |p| p.clearShape(self.rt.shape);
            b2.b2DestroyBody(self.rt.body);
            self.rt.alive = false;
        }
    }
};

/// How many contacts a character remembers between ticks, to tell new contacts from old ones.
pub const max_character_contacts = 8;

/// Settings and results of a `.character` body. Add it next to `Body2D{ .kind = .character }`. It is a
/// separate component so that bodies that are not characters do not pay for it. A character body
/// without it gets one at the end of its first tick and is not moved until the next.
pub const CharacterState2D = struct {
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
/// the game's layer enum: `physics.Layers(Layer).Collider2D`, so a layer that is not in the enum
/// does not compile.
///
/// A trigger (`is_trigger`) detects overlaps and never blocks. A `one_way` collider blocks characters
/// and kinematic movers only while they are above it and moving down; dynamic bodies treat it as an
/// ordinary solid. Characters move as capsules: a box collider becomes the capsule inscribed in
/// it, a circle becomes a capsule of zero length.
pub fn Collider2D(comptime Layer: type) type {
    return struct {
        pub const LayerType = Layer;
        pub const scene_name = "Collider2D";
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
