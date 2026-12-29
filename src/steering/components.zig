const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const std = @import("std");

const Vec2 = m.Vec2;

pub const agent_bits = "steering";

pub const auto_range_radii: f32 = 12;

/// An entity that steers and avoids others. It lives on the ground plane: the x and y of a
/// `Transform2D`, or the x and z of a `Transform3D`; the agent's y in 3D is never touched. Lengths
/// are in the units of the transform (pixels in 2D, meters in 3D) and speeds in units per second.
/// Give agents no parent: the position is the local `Transform2D` or `Transform3D`.
///
/// Where the preferred velocity comes from, first match: the `NavAgent3D` (3D) or `NavAgent2D` of the
/// entity while it is active, a `SteerGoal` that is not `.idle`, else `desired`.
pub const SteerAgent = struct {
    pub const scene_group = "Navigation";
    pub const scene_needs = .{ .install = @import("steering.zig"), .call = "steering.install" };
    /// Radius of the agent's disc on the ground plane. Avoidance keeps the discs of agents apart.
    radius: f32 = 0.5,
    /// Fastest speed of the agent. Goals and avoidance never ask for more.
    max_speed: f32 = 3,
    /// Largest change of velocity per second. 0 means no limit.
    max_acceleration: f32 = 20,
    /// An agent that has more priority than a neighbour gives way less: of every avoidance between
    /// two agents it takes `other / (own + other)`. Equal priorities share it equally.
    priority: f32 = 1,
    /// Bit set that other agents match their `mask` against.
    layers: u32 = 1,
    /// This agent avoids the agents that have a bit of `mask` in their `layers`.
    mask: u32 = 0xFFFF_FFFF,
    /// False: the agent steers and moves but never gives way.
    avoid: bool = true,
    /// Seconds ahead the agent checks for collisions with its neighbours. A larger value gives way earlier.
    time_horizon: f32 = 2,
    /// Neighbours farther than this are ignored, and the neighbour grid has cells of the largest value
    /// among the agents. 0 picks `2 * radius + 2 * max_speed * time_horizon`, at most `auto_range_radii`
    /// radii, so the cells stay near the size of the agents. Fast agents that must see far ahead set it.
    neighbor_distance: f32 = 0,
    /// Only this many nearest neighbours count. At most `orca.max_neighbors`.
    max_neighbors: u8 = 10,
    /// 3D: agents whose y differs by more than this do not see each other (different floors).
    height: f32 = 2,
    /// Seconds the agent must stand still against neighbours in its way before it queues: it counts as
    /// arrived at a target that is full. Fixed seconds, not scaled by speed, so a game picks the wait it
    /// can bear.
    queue_after: f32 = 4,
    /// Seconds the way must stay free before a queued agent moves on again.
    release_after: f32 = 1,
    /// Preferred velocity on the ground plane while there is no `NavAgent3D` and no goal: x, y in 2D;
    /// x, z in 3D. A game that steers by itself sets this every tick.
    desired: Vec2 = .{},

    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .layers = .{ .bits = agent_bits },
        .mask = .{ .bits = agent_bits },
        .radius = .{ .min = 0.001, .max = 1000, .step = 0.05 },
        .max_speed = .{ .min = 0, .max = 10000, .step = 0.1 },
        .max_acceleration = .{ .min = 0, .max = 100000, .step = 0.5 },
        .priority = .{ .min = 0, .max = 100, .step = 0.1 },
        .time_horizon = .{ .min = 0.1, .max = 20, .step = 0.1 },
        .queue_after = .{ .min = 0, .max = 600, .step = 0.5 },
        .release_after = .{ .min = 0, .max = 600, .step = 0.5 },
        .neighbor_distance = .{ .min = 0, .max = 100000, .step = 0.5 },
        .max_neighbors = .{ .min = 1, .max = 32, .step = 1 },
        .height = .{ .min = 0, .max = 1000, .step = 0.1 },
        .desired = .{ .min = -10000, .max = 10000, .step = 0.1 },
    };

    /// Set by the steering system every tick. Read it after the system ran in `.update`.
    pub const Runtime = struct {
        active: bool = false,
        is3d: bool = false,
        /// Position on the ground plane and the height (3D) the tick started with.
        pos: Vec2 = .{},
        y: f32 = 0,
        /// The velocity the tick started with: the body's, else what the system wrote last.
        vel: Vec2 = .{},
        preferred: Vec2 = .{},
        /// The agent goes somewhere to stop: a nav agent, an `arrive` goal, or `desired`. `seek`, `flee`
        /// and `wander` never queue.
        arriving: bool = true,
        /// The velocity the agent wants before queueing. `preferred` is zero while it queues.
        wanted: Vec2 = .{},
        /// The agent wants to move but stood still for `queue_after` seconds against neighbours in its way, the way a
        /// crowd does at a target that is full. It waits, wanting no velocity, until the way is free for a
        /// `release_after` seconds. A game that sets `desired` itself reads this to count the agent as arrived.
        queued: bool = false,
        /// Seconds the agent has stood pressed against its neighbours; while queued, what is left of
        /// `release_after`.
        pressed: f32 = 0,
        /// What avoidance allowed, before the acceleration limit.
        safe: Vec2 = .{},
        out: Vec2 = .{},
        /// Position in this tick's neighbour grid.
        slot: u32 = 0,
        neighbors: u8 = 0,
    };

    pub fn range(a: *const SteerAgent) f32 {
        if (a.neighbor_distance > 0) return a.neighbor_distance;
        return @min(2 * a.radius + 2 * a.max_speed * a.time_horizon, auto_range_radii * a.radius);
    }
};

pub const GoalKind = enum {
    /// Wants no velocity. The agent still gives way.
    idle,
    /// Full speed at the target. Does not slow down, so it overshoots a point.
    seek,
    /// Full speed, slowing inside `slowing_radius`, and a stop within `stopping_distance`.
    arrive,
    flee,
    /// Wanders at `wander_speed` of the maximum, turning by a hashed amount each tick.
    wander,
};

/// What an `SteerAgent` wants: go to, run from or wander. The target is `target` while that entity is
/// alive and has a transform, else `point`.
pub const SteerGoal = struct {
    pub const scene_group = "Navigation";
    pub const scene_needs = .{ .install = @import("steering.zig"), .call = "steering.install" };
    /// The behaviour. With `.idle` the agent takes its velocity from `SteerAgent.desired`. An active
    /// `NavAgent2D` or `NavAgent3D` on the entity overrides the goal, whatever its kind.
    kind: GoalKind = .idle,
    /// `seek`, `arrive` and `flee`: an entity to go to or run from. It wins over `point` while it is alive
    /// and has a `Transform2D` or `Transform3D`.
    target: ecs.Entity = ecs.Entity.null_entity,
    /// The point to go to, on the ground plane: x, y in 2D; x, z in 3D.
    point: Vec2 = .{},
    /// `arrive`: the agent slows down from this distance to the target.
    slowing_radius: f32 = 3,
    /// `arrive`: inside this distance the agent has arrived and stops.
    stopping_distance: f32 = 0.2,
    /// `flee`: the agent runs only while the target is closer than this. 0 means always.
    flee_distance: f32 = 0,
    /// `wander`: the fastest turn, radians per second. Files hold `wander_turn_deg`, degrees per second.
    wander_turn: f32 = 2,
    /// `wander`: the fastest turn, degrees per second. Scene files hold this; the game reads and sets
    /// `wander_turn` in radians.
    wander_turn_deg: f32 = std.math.radiansToDegrees(@as(f32, 2)),
    /// `wander`: the speed as a fraction of the agent's maximum.
    wander_speed: f32 = 0.5,

    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_runtime = .{"wander_turn"};
    pub const scene_hints = .{
        .point = .{ .min = -100000, .max = 100000, .step = 0.1, .when = .{ .kind = .{ .seek, .arrive, .flee } } },
        .target = .{ .pick = .{ .entity_with = .{} }, .when = .{ .kind = .{ .seek, .arrive, .flee } } },
        .slowing_radius = .{ .min = 0, .max = 1000, .step = 0.1, .when = .{ .kind = .{.arrive} } },
        .stopping_distance = .{ .min = 0, .max = 1000, .step = 0.05, .when = .{ .kind = .{.arrive} } },
        .flee_distance = .{ .min = 0, .max = 100000, .step = 0.5, .when = .{ .kind = .{.flee} } },
        .wander_turn_deg = .{ .min = 0, .max = 1146, .step = 5, .when = .{ .kind = .{.wander} } },
        .wander_speed = .{ .min = 0, .max = 1, .step = 0.05, .when = .{ .kind = .{.wander} } },
    };

    pub const Runtime = struct {
        /// `arrive`: inside the stopping distance, or waiting in a queue at a target that is full (see
        /// `SteerAgent.Runtime.queued`). Leaves again when the target moves away or the way is free.
        arrived: bool = false,
        queued: bool = false,
        /// `wander`: the direction, radians. Valid once `heading_set`.
        heading: f32 = 0,
        heading_set: bool = false,
    };

    pub fn goTo(g: *SteerGoal, p: Vec2) void {
        g.kind = .arrive;
        g.point = p;
        g.target = ecs.Entity.null_entity;
        g.rt.arrived = false;
    }

    pub fn goToEntity(g: *SteerGoal, e: ecs.Entity) void {
        g.kind = .arrive;
        g.target = e;
        g.rt.arrived = false;
    }

    pub fn arrived(g: *const SteerGoal) bool {
        return g.kind == .arrive and g.rt.arrived;
    }
};
