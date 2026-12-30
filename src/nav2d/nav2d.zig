//! 2D navigation for top down games: paths around the static colliders of a level.
//!
//!     const nav2d = enginex.nav2d;
//!     nav2d.install(&world, .{});
//!     nav2d.bakeFrom(&world, Layer);       // lets the module read the static colliders
//!     _ = world.spawn(.{ nav2d.NavMesh2D{ .agent_radius = 9 } });
//!
//!     var agent: nav2d.NavAgent2D = .{};
//!     agent.setGoal(.{ .entity = hero });
//!     _ = world.spawn(.{ Transform2D{}, agent, steering.SteerAgent{ .radius = 9 } });
//!     // after `world.update`, `agent.desired_velocity` is what steering (or `Body2D.velocity`) uses
//!
//! The mesh is a polygon mesh: every static `Body2D` collider (box, circle, capsule), and every rectangle of
//! tiles of a `TileMap2D` that are full or not walkable, is grown by the agent radius, the grown outlines are triangulated, and a path is the shortest any-angle path over the
//! triangles (Polyanya), so it bends exactly where an agent's disc touches a corner. It is baked in a few
//! milliseconds at run time (and again when a collider changes), or baked once to a file that ships.
//! Searches use arithmetic and square roots only, so paths do not depend on the machine or on the
//! number of worker threads.
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");

pub const agent = @import("agent.zig");
pub const arrange = @import("arrange.zig");
pub const cdt = @import("cdt.zig");
pub const draw = @import("draw.zig");
pub const fuzz = @import("fuzz.zig");
pub const geometry = @import("geometry.zig");
pub const mesh = @import("mesh.zig");
pub const reference = @import("reference.zig");
pub const world = @import("world.zig");

pub const Obstacle = geometry.Obstacle;
pub const Rect = geometry.Rect;
pub const BakeSettings = mesh.BakeSettings;
pub const BakeStats = mesh.BakeStats;
pub const Mesh = mesh.Mesh;
pub const Query = mesh.Query;
pub const Path = mesh.Path;
pub const PathStatus = @import("path.zig").Status;
pub const bake = mesh.bake;
pub const Error = world.Error;
pub const NavMesh2D = world.NavMesh2D;
pub const NavAgent2D = agent.NavAgent2D;
pub const AgentState = agent.AgentState;
pub const bakeWorld = world.bakeWorld;
pub const bakeLevel = world.bakeLevel;
pub const bakeFrom = world.bakeFrom;
pub const rebake = world.rebake;
pub const rebakeCount = world.rebakeCount;
pub const setBlob = world.setBlob;
pub const setMesh = world.setMesh;
pub const load = world.load;
pub const save = world.save;
pub const setBaked = world.setBaked;
pub const saveStamp = world.saveStamp;
pub const readStamp = world.readStamp;
pub const loadedStamp = world.loadedStamp;
pub const stamp_ext = world.stamp_ext;
pub const sourceHash = world.sourceHash;
pub const levelHash = world.levelHash;
pub const levelChanged = world.levelChanged;
pub const sourceHashRuns = world.sourceHashRuns;
pub const dataSets = world.dataSets;
pub const ready = world.ready;
pub const resolve = world.resolve;
pub const loadedMesh = world.loadedMesh;
pub const firstNavMesh = world.firstNavMesh;
pub const findPath = world.findPath;
pub const nearestPoint = world.nearestPoint;
pub const raycast = world.raycast;
pub const drawMesh = draw.drawMesh;
pub const drawAgentPath = draw.drawAgentPath;
pub const previewPath = draw.previewPath;

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ NavMesh2D, NavAgent2D };

pub const Config = struct {
    debug_draw: bool = false,
};

/// Adds the navigation resource and the agent system (`.update`, set `.nav`). The set runs before `.steering` and
/// `.game`, so the systems that read `NavAgent2D` see this tick's paths whatever order they are added in. Calling it
/// again does nothing.
pub fn install(w: *ecs.World, cfg: Config) void {
    if (!w.firstInstall(@This())) return;
    world.insert(w);
    w.resource(world.Nav).?.debug_draw = cfg.debug_draw;
    debug.install(w);
    w.configureSet(.update, .nav, .{ .before = &.{ .steering, .game } });
    w.addSystemIn(.update, .nav, "nav2d.agents", agent.system);
}

test {
    _ = @import("tests.zig");
}
