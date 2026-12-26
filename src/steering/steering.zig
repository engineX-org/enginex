//! Steering and local avoidance for agents in 2D and 3D: `enginex.steering`.
//!
//!     steering.install(&world, .{});
//!     const e = world.spawn(.{ Transform2D{ ... }, Body2D{ .kind = .kinematic }, steering.SteerAgent{ .radius = 12, .max_speed = 90 } });
//!     world.add(e, steering.SteerGoal{ .kind = .arrive, .point = .{ .x = 400, .y = 200 } });
//!
//! Every tick, in `.update`, each `SteerAgent` gets a preferred velocity (the `NavAgent3D` path, a
//! `SteerGoal`, or `SteerAgent.desired`). Agents then avoid each other with optimal reciprocal collision
//! avoidance: circles on the ground plane, a time horizon and a limit on the neighbours, solved per
//! agent from a snapshot of all agents made at the start of the tick. The safe velocity goes to
//! `Body2D.velocity` or `Body3D.velocity` (x and z only) when the entity has a body, else the
//! transform moves.
//!
//! The result does not depend on the number of workers: an agent reads the snapshot and writes only
//! its own row, neighbours come in the order of a serially built grid, and trig is `math.det`.
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const std = @import("std");

pub const grid = @import("grid.zig");
pub const orca = @import("orca.zig");
pub const system_impl = @import("system.zig");
const comps = @import("components.zig");

pub const Grid = grid.Grid;
pub const SteerAgent = comps.SteerAgent;
pub const SteerGoal = comps.SteerGoal;
pub const GoalKind = comps.GoalKind;
pub const Steering = system_impl.Steering;
pub const system = system_impl.system;
pub const drawAgent = system_impl.drawAgent;
pub const noise = system_impl.noise;

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ SteerAgent, SteerGoal };
pub const agent_bits = comps.agent_bits;

pub const Config = struct {
    seed: u64 = 0,
    debug_draw: bool = false,
};

/// Adds the steering resource and the system (`.update`, set `.steering`). The set runs after `.nav`, so agents read
/// this tick's path, and before `.game`, whatever order the modules are installed in. Calling it again does nothing.
pub fn install(w: *ecs.World, cfg: Config) void {
    if (!w.firstInstall(@This())) return;
    if (w.resource(Steering) == null) w.insertResource(Steering{ .seed = cfg.seed, .debug_draw = cfg.debug_draw });
    debug.install(w);
    w.configureSet(.update, .steering, .{ .after = &.{.nav}, .before = &.{.game} });
    w.addSystemIn(.update, .steering, "steering.agents", system);
}

test {
    _ = @import("grid.zig");
    _ = @import("tests.zig");
}
