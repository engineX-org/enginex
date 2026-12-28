//! Paths over a baked navigation mesh for 3D games, built on Recast and Detour: `enginex.nav3d`.
//!
//!     // once: bake the level and keep the file
//!     world.update(0); // the model colliders exist after one update
//!     const baked = try nav3d.bakeWorld(&world, Layer, gpa, null);
//!     try nav3d.save("level.navmesh", baked.blob);
//!
//!     // in the game: a `NavMesh3D` entity names the file, agents ask for paths
//!     nav3d.install(&world);
//!     agent.setTargetEntity(hero);
//!     body.velocity = agent.desired_velocity; // after the nav system ran in `.update`
//!
//! The mesh is made offline and the file is what ships, so every machine uses the same mesh.
//! Searches use arithmetic and square roots only, and the results do not depend on the number of
//! worker threads.
const ecs = @import("../ecs/ecs.zig");

pub const agent = @import("agent.zig");
pub const draw = @import("draw.zig");
pub const geometry = @import("geometry.zig");
pub const mesh = @import("mesh.zig");
pub const world = @import("world.zig");

pub const Geometry = geometry.Geometry;
pub const collectStatic = geometry.collectStatic;
pub const BakeSettings = mesh.BakeSettings;
pub const BakeResult = mesh.BakeResult;
pub const bake = mesh.bake;
pub const Mesh = mesh.Mesh;
pub const Polygon = mesh.Polygon;
pub const Query = mesh.Query;
pub const Path = mesh.Path;
pub const PathStatus = mesh.PathStatus;
pub const Error = world.Error;
pub const NavMesh3D = world.NavMesh3D;
pub const NavAgent3D = agent.NavAgent3D;
pub const AgentState = agent.AgentState;
pub const bakeWorld = world.bakeWorld;
pub const bakeFrom = world.bakeFrom;
pub const bakeLevel = world.bakeLevel;
pub const sourceHash = world.sourceHash;
pub const levelHash = world.levelHash;
pub const levelChanged = world.levelChanged;
pub const sourceHashRuns = world.sourceHashRuns;
pub const setBaked = world.setBaked;
pub const saveStamp = world.saveStamp;
pub const readStamp = world.readStamp;
pub const loadedStamp = world.loadedStamp;
pub const loadedMesh = world.loadedMesh;
pub const stamp_ext = world.stamp_ext;
pub const dataSets = world.dataSets;
pub const firstNavMesh = world.firstNavMesh;
pub const resolve = world.resolve;
pub const drawMesh = draw.drawMesh;
pub const drawAgentPath = draw.drawAgentPath;
pub const previewPath = draw.previewPath;
pub const hasAuthoredTarget = draw.hasAuthoredTarget;
pub const setBlob = world.setBlob;
pub const load = world.load;
pub const save = world.save;
pub const ready = world.ready;
pub const findPath = world.findPath;
pub const nearestPoint = world.nearestPoint;
pub const raycast = world.raycast;

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ NavMesh3D, NavAgent3D };

/// Adds the navigation resource and the agent system (`.update`, set `.nav`). The set runs before `.steering` and
/// `.game`, so the systems that read `NavAgent3D` see this tick's paths whatever order they are added in. Calling it
/// again does nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    world.insert(w);
    w.configureSet(.update, .nav, .{ .before = &.{ .steering, .game } });
    w.addSystemIn(.update, .nav, "nav3d.agents", agent.system);
}

test {
    _ = @import("tests.zig");
}
