//! Components of Courier's world objects, the collision layers and the physics matrix.
//!
//! Every object of the level is an entity: the hero, the enemies, solids, planks, the bridge, the
//! cracked wall, hazards, rings, sprites, lights, particle emitters, falling rocks, NPCs, the
//! relic and the vessel. Story, dialogue, HUD, menus, audio, camera and settings stay plain code in
//! `Game` (see game.zig).
const std = @import("std");
const e = @import("engine");
const m = e.math;
const gfx = e.gfx;
const ecs = e.ecs;
const physics = e.physics;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const level = @import("level.zig");

pub const Transform2D = physics.Transform2D;
pub const PrevTransform2D = physics.PrevTransform2D;
pub const ChildOf = physics.ChildOf;
pub const Body2D = physics.Body2D;
pub const CharacterState2D = physics.CharacterState2D;

// ---------------------------------------------------------------------------- layers

/// The hero and the enemies collide with the level (`world` and `one_way`), never with each other.
/// `hazard` colliders are triggers.
pub const Layer = enum { world, one_way, player, enemy, hazard };
pub const L = physics.Layers(Layer);
pub const Collider = L.Collider2D;

pub fn matrix() L.Matrix {
    var mx = L.Matrix.none();
    for ([_]Layer{ .player, .enemy }) |who| {
        mx.collide(who, .world);
        mx.collide(who, .one_way);
    }
    mx.collide(.player, .hazard);
    return mx;
}

/// What rays and strikes see of the level.
pub const level_mask = L.mask(&.{ .world, .one_way });
pub const hazard_mask = L.mask(&.{.hazard}).withTriggers();

// ---------------------------------------------------------------------------- the body view

/// The three physics components of a character, handed to the code that moves it. The physics layer
/// owns them: game code sets `b.velocity` and reads the results in `cs`.
pub const Kin = struct {
    t: *Transform2D,
    b: *Body2D,
    cs: *CharacterState2D,

    pub inline fn pos(k: Kin) Vec2 {
        return k.t.pos;
    }
    pub inline fn vel(k: Kin) Vec2 {
        return k.b.velocity;
    }
    pub inline fn onFloor(k: Kin) bool {
        return k.cs.on_floor;
    }
};

// ---------------------------------------------------------------------------- level geometry

/// A rectangle of level geometry in pixels (for AI probes and light occluders). Solids are static
/// bodies; `Collider` is the physical shape.
pub const Solid = struct { rect: Rect, occluder: bool = false };
/// Terrain art of a solid (see terrain.zig).
pub const TerrainArt = @import("terrain.zig").Shape;
/// Crystal spikes: touching hurts and returns the hero to the last safe ground. A trigger body.
pub const Hazard = struct { rect: Rect };
/// A hook ring. The position is the `Transform2D`.
pub const Ring = struct {};
/// The ring that appears when the bridge collapses; a rope hangs from it.
pub const BridgeRing = struct {};
/// The rope bridge body. Destroyed when it collapses.
pub const Bridge = struct {};
/// A plank of the rope bridge (visual only); falls with the collapse. `Transform2D.pos` is its
/// top-left corner.
pub const Plank = struct {
    w: f32,
    color: Color,
    delay: f32 = 0,
    t: f32 = 0,
    drop: Vec2 = .{},
    rot: f32 = 0,
    falling: bool = false,
};
/// The cracked wall. A static body that is destroyed after four strikes.
pub const Breakable = struct { rect: Rect, hp: i32 = 4, dmg: i32 = 0 };

// ---------------------------------------------------------------------------- visuals

/// A textured sprite. `Transform2D.pos` is the top-left corner (Godot Sprite2D, centered = false).
pub const Sprite = struct {
    tex: *gfx.Texture,
    scale: f32,
    z: i32,
    flip: bool = false,
    modulate: Color = .white,
};
/// Bobbing of the relic: its sprite is drawn lifted by `bob(t)`.
pub const Bob = struct {
    t: f32 = 0,

    pub fn offset(b: Bob) f32 {
        const ph = @mod(b.t, 1.8);
        const k = if (ph < 0.9) ph / 0.9 else 1.0 - (ph - 0.9) / 0.9;
        return -10.0 * (-(@cos(m.PI * k) - 1.0) * 0.5);
    }
};
pub const Light = struct {
    color: Color,
    energy: f32,
    size: f32,
    shadow: f32 = 0,
};
/// Flickering lamp: the energy is driven by the alarm clock; `index` offsets the phase.
pub const Flicker = struct { index: f32 };
/// Linear fade of a light's energy (a Godot tween on `energy`), used by the checkpoint lanterns.
pub const LightFade = struct {
    to: f32,
    dur: f32,
    t: f32 = 0,
    from: ?f32 = null,
};
/// Makes a particle emitter follow the screen centre (the drifting motes).
pub const FollowCamera = struct {};
/// A particle emitter (`fx.Emitter`), updated by the game's emitter system.
pub const Emitter = struct {
    em: e.fx.Emitter,

    pub fn create(params: e.fx.ParticleParams, at: Vec2, seed: u64) Emitter {
        return .{ .em = e.fx.Emitter.create(params, at, seed) };
    }

    /// Frees the particles; the ECS calls it when the entity goes.
    pub fn deinit(self: *Emitter) void {
        self.em.deinit();
    }
};

// ---------------------------------------------------------------------------- gameplay

pub const Checkpoint = struct {
    id: level.CheckpointId,
    active: bool = false,
    /// Hidden checkpoints have no lantern and are lit by the story.
    lantern: bool = true,
    light: ecs.Entity = ecs.Entity.null_entity,
};
pub const Npc = struct { id: level.NpcId };
pub const PickupKind = enum { relic, vessel };
pub const Pickup = struct { kind: PickupKind };
/// A falling rock: a warning trickle of dust, then it drops and hits the hero or the ground.
pub const Rock = struct { vy: f32 = 0, warn: f32 = 0.7, r: f32 };
