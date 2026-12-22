//!     // once: bake the level and keep the file
//!     try world.update(0); // the model colliders exist after one update
//!     const baked = try nav.bakeWorld(&world, Layer, gpa, null);
//!     try nav.save("level.navmesh", baked.blob);
//!
//!     // in the game: a `NavMesh` entity names the file, agents ask for paths
//!     nav.install(&world); // before the systems that read `NavAgent`
//!     agent.setTargetEntity(hero);
//!     body.velocity = agent.desired_velocity; // after the nav system ran in `.update`
//!
//! The mesh is made offline and the file is what ships, so every machine uses the same mesh.
//! Searches use arithmetic and square roots only, and the results do not depend on the number of
//! worker threads.
const ecs = @import("../ecs/ecs.zig");

pub const geometry = @import("geometry.zig");
pub const mesh = @import("mesh.zig");
pub const world = @import("world.zig");
pub const agent = @import("agent.zig");

pub const Geometry = geometry.Geometry;
pub const collectStatic = geometry.collectStatic;
pub const BakeSettings = mesh.BakeSettings;
pub const BakeResult = mesh.BakeResult;
pub const bake = mesh.bake;
pub const Mesh = mesh.Mesh;
pub const Query = mesh.Query;
pub const Path = mesh.Path;
pub const PathStatus = mesh.PathStatus;
pub const Error = world.Error;
pub const NavMesh = world.NavMesh;
pub const NavAgent = agent.NavAgent;
pub const AgentState = agent.AgentState;
pub const bakeWorld = world.bakeWorld;
pub const setBlob = world.setBlob;
pub const load = world.load;
pub const save = world.save;
pub const ready = world.ready;
pub const findPath = world.findPath;
pub const nearestPoint = world.nearestPoint;
pub const raycast = world.raycast;

/// The components a scene file can hold; add them to the game's scene registry.
pub const components = .{ NavMesh, NavAgent };

/// Adds the navigation resource and the agent system (`.update`). Call it before the systems that
/// read `NavAgent`: systems that touch the same data run in the order they were added.
pub fn install(w: *ecs.World) void {
    world.insert(w);
    w.addSystem(.update, agent.system);
}

test {
    _ = @import("tests.zig");
}
