//! Components of Courier's world objects, the collision layers and the physics matrix.
//!
//! The ones marked "scene" are written in `scenes/*.scene` and `prefabs/*.scene` (see scene_types.zig for
//! the registry). Their runtime-only fields are listed in `scene_skip`; `scene_derives` names the
//! components the loader adds next to them and `finalize` in scene_load.zig fills in.
//!
//! Every object of the level is an entity: the hero, the enemies, solids, planks, the bridge, the
//! cracked wall, hazards, rings, sprites, lights, particle emitters, falling rocks, NPCs, the
//! relic and the vessel. Story, dialogue, HUD, menus, audio, camera and settings stay plain code in
//! `Game` (see game.zig).
const std = @import("std");
const e = @import("enginex");
const m = e.math;
const gfx = e.gfx;
const ecs = e.ecs;
const physics = e.physics;
const Vec2 = m.Vec2;
const Rect = m.Rect;
const Color = m.Color;
const level = @import("level.zig");
const scene = e.scene;
const player_mod = @import("player.zig");
const Scarf = @import("scarf.zig").Scarf;

pub const Transform2D = physics.Transform2D;
pub const PrevTransform2D = physics.PrevTransform2D;
pub const GlobalTransform2D = physics.GlobalTransform2D;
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
    /// Local transform (relative to the parent), and the world transform the physics layer keeps in step.
    t: *Transform2D,
    g: *GlobalTransform2D,
    b: *Body2D,
    cs: *CharacterState2D,

    pub inline fn pos(k: Kin) Vec2 {
        return k.g.pos;
    }
    /// A small world-space shove along x, for an enemy that is stuck.
    pub inline fn nudgeX(k: Kin, dx: f32) void {
        k.t.pos.x += dx;
        k.g.pos.x += dx;
    }
    pub inline fn vel(k: Kin) Vec2 {
        return k.b.velocity;
    }
    pub inline fn onFloor(k: Kin) bool {
        return k.cs.on_floor;
    }
};

// ---------------------------------------------------------------------------- level geometry

/// A rectangle of level geometry (scene). `tiles` is the authored rectangle in tiles (48 px); `rect`
/// is the same in pixels, for AI probes and light occluders. Solids are static bodies: the loader adds
/// `Transform2D`, `Body2D` and `Collider` and `finalize` sets them from `tiles`.
pub const Solid = struct {
    tiles: Rect = .{ .size = .{ .x = 1, .y = 1 } },
    /// Blocks only from above (planks and beams).
    one_way: bool = false,
    /// Casts light shadows.
    occluder: bool = true,
    rect: Rect = .{},

    pub const scene_skip = .{"rect"};
    pub const scene_derives = .{ Transform2D, Body2D, Collider };
    pub const scene_hints = .{ .tiles = .{ .step = 0.1 } };
};
/// Terrain art of a solid (see terrain.zig); built by `finalize`.
pub const TerrainArt = @import("terrain.zig").Shape;
/// Which rock, timber or girder look a `Solid` gets (scene). `style` is a style file (terrain.zig).
pub const Terrain = struct {
    style: []const u8 = "styles/rock_outpost.style",

    pub const scene_derives = .{TerrainArt};
    pub const scene_hints = .{ .style = .{ .asset = .data } };
};
/// Crystal spikes: touching hurts and returns the hero to the last safe ground. A trigger body (scene).
pub const Hazard = struct {
    tiles: Rect = .{ .size = .{ .x = 1, .y = 1 } },
    rect: Rect = .{},

    pub const scene_skip = .{"rect"};
    pub const scene_derives = .{ Transform2D, Body2D, Collider };
    pub const scene_hints = .{ .tiles = .{ .step = 0.1 } };
};
/// A hook ring. The position is the `Transform2D` (scene).
pub const Ring = struct {};
/// The ring that appears when the bridge collapses; a rope hangs from it.
pub const BridgeRing = struct {};
/// The rope bridge body (scene). Destroyed when it collapses.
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
/// The cracked wall (scene). A static body that is destroyed after four strikes.
pub const Breakable = struct {
    hp: i32 = 4,
    dmg: i32 = 0,
    rect: Rect = .{},

    pub const scene_skip = .{ "dmg", "rect" };
};

// ---------------------------------------------------------------------------- visuals

/// A textured sprite (scene). `Transform2D.pos` is the anchor, `pivot` (a fraction of the drawn size)
/// plus `pivot_px` is where the anchor sits on the image, so (0.5, 1) is "standing on this point".
/// The drawn size is the image size times `unit * scale`; `unit` is the 0.8 art scale of the Godot
/// project. `finalize` loads the texture and fills `tex`, `k` and `origin`.
pub const Sprite = struct {
    art: []const u8 = "",
    scale: f32 = 1,
    unit: f32 = 0.8,
    z: i32 = 0,
    flip: bool = false,
    modulate: Color = .white,
    pivot: Vec2 = .{},
    pivot_px: Vec2 = .{},
    tex: *gfx.Texture,
    k: f32 = 1,
    origin: Vec2 = .{},

    pub const scene_skip = .{ "tex", "k", "origin" };
    pub const scene_hints = .{
        .art = .{ .asset = .texture },
        .scale = .{ .min = 0.1, .max = 4, .step = 0.05 },
    };

    /// Where the image's top-left corner is drawn for an anchor at `at`.
    pub inline fn topLeft(sp: *const Sprite, at: Vec2) Vec2 {
        return at.sub(sp.origin);
    }
};
/// Bobbing of the relic: its sprite is drawn lifted by `bob(t)` (scene).
pub const Bob = struct {
    t: f32 = 0,

    pub const scene_skip = .{"t"};

    pub fn offset(b: Bob) f32 {
        const ph = @mod(b.t, 1.8);
        const k = if (ph < 0.9) ph / 0.9 else 1.0 - (ph - 0.9) / 0.9;
        return -10.0 * (-(@cos(m.PI * k) - 1.0) * 0.5);
    }
};
/// A light (scene). A light hung under another entity follows it, interpolated like it.
pub const Light = struct {
    color: Color = .white,
    energy: f32 = 1,
    size: f32 = 1,
    shadow: f32 = 0,

    pub const scene_derives = .{PrevTransform2D};
    pub const scene_hints = .{
        .energy = .{ .min = 0, .max = 3, .step = 0.05 },
        .size = .{ .min = 0.1, .max = 5, .step = 0.05 },
        .shadow = .{ .min = 0, .max = 1, .step = 0.05 },
    };
};
/// Flickering lamp: the energy is driven by the alarm clock; `index` offsets the phase (scene).
pub const Flicker = struct { index: f32 = 0 };
/// Linear fade of a light's energy (a Godot tween on `energy`), used by the checkpoint lanterns.
pub const LightFade = struct {
    to: f32,
    dur: f32,
    t: f32 = 0,
    from: ?f32 = null,
};
/// Spawn sequence of a runtime entity that has no scene id. Draw order uses it after the scene ids
/// (draw_order.zig), so entities made during play keep a stable place in a draw list.
pub const Spawned = struct { seq: u32 };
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

/// A lantern checkpoint (scene). `light` is the lantern's light entity.
pub const Checkpoint = struct {
    id: level.CheckpointId,
    active: bool = false,
    /// Hidden checkpoints have no lantern and are lit by the story.
    lantern: bool = true,
    light: ecs.Entity = ecs.Entity.null_entity,
};
/// A character you can talk to (scene).
pub const Npc = struct {
    id: level.NpcId,
    name: []const u8 = "",
};
pub const PickupKind = enum { relic, vessel };
/// Taken by walking up to it (scene).
pub const Pickup = struct { kind: PickupKind };
/// A falling rock: a warning trickle of dust, then it drops and hits the hero or the ground.
pub const Rock = struct { vy: f32 = 0, warn: f32 = 0.7, r: f32 };

// ---------------------------------------------------------------------------- level markers (scene)

/// A story trigger: the story fires while the hero stands in `rect` (in tiles).
pub const Zone = struct {
    id: level.ZoneId,
    rect: Rect = .{ .size = .{ .x = 1, .y = 1 } },

    pub const scene_hints = .{ .rect = .{ .step = 0.1 } };
};
/// Marks the hero entity (scene): the loader adds the hero's state, scarf, facing and previous
/// transform next to it, and `finalize` fills them in. The body and the collider are ordinary
/// components in `prefabs/hero.scene`, and the three lights are its child entities.
pub const Player = struct {
    pub const scene_derives = .{ player_mod.Hero, Scarf, e.camera.Facing, PrevTransform2D, CharacterState2D };
};
/// Which half of the level a background layer belongs to: it fades in with the camera's depth.
pub const Realm = enum { always, outpost, mine };
/// One background plate (scene): a texture that scrolls at `scroll` times the camera, tiled
/// `tiles` times across, with its baseline at the entity's world y. `height` is the drawn height in
/// pixels and `frac` how much of it sits above the view's middle. Layers and fog bands are drawn
/// back to front by `z`, then by their place in the file.
pub const ParallaxLayer = struct {
    art: []const u8 = "",
    scroll: Vec2 = .{ .x = 0.12, .y = 0.12 },
    height: f32 = 860,
    frac: f32 = 0.8,
    tiles: u32 = 3,
    tint: Color = .white,
    realm: Realm = .outpost,
    z: i32 = 0,

    pub const scene_hints = .{
        .art = .{ .asset = .texture },
        .scroll = .{ .min = 0, .max = 1, .step = 0.01 },
        .z = .{ .min = -100, .max = 100, .step = 1 },
    };
};
/// A band of drifting fog between background layers (scene), drawn at its `z` among them.
pub const FogLayer = struct {
    color: Color = .{ .r = 0.8, .g = 0.8, .b = 0.9, .a = 0.5 },
    depth: f32 = 0.3,
    realm: Realm = .outpost,
    z: i32 = 0,

    pub const scene_hints = .{ .depth = .{ .min = 0, .max = 1, .step = 0.01 } };
};
/// A non-colliding dark backdrop (`rect` in tiles).
pub const Backdrop = struct {
    rect: Rect = .{ .size = .{ .x = 1, .y = 1 } },
};
/// The hidden hollow, covered by rock until the cracked wall breaks (`rect` in tiles).
pub const Hollow = struct {
    rect: Rect = .{ .size = .{ .x = 1, .y = 1 } },
};
pub const SpawnKind = enum { relic, bridge_ring, escape_trooper };
/// A place the game spawns something at: the relic after the reveal, the ring of the
/// collapsing bridge, a hostile trooper when the alarm sounds (`range` is its patrol range in tiles).
pub const SpawnPoint = struct {
    kind: SpawnKind,
    range: f32 = 0,
};
