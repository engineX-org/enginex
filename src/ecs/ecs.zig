//! Archetype ECS with a multi-threaded scheduler. See `README.md` in the engine directory for the
//! overview; the pieces are documented in their files.
//!
//!     var world = try ecs.World.init(.{ .gpa = alloc, .threads = null, .link = null });
//!     defer world.deinit();
//!     const e = world.spawn(.{ Position{ ... }, Velocity{ ... } });
//!     world.addSystem(.update, move);
//!     world.update(dt);
const cfg = @import("config.zig");
const std = @import("std");

pub const Entity = cfg.Entity;
pub const config = cfg;
pub const Mask = cfg.Mask;
/// Id of component type `T`, for the dynamic world calls (`componentBytes`, `spawnIn`, ...).
pub const componentId = @import("registry.zig").componentId;

const world_mod = @import("world.zig");
pub const World = world_mod.World;
pub const defaultWorkers = world_mod.defaultWorkers;
pub const RenderHook = world_mod.RenderHook;
pub const RunLink = world_mod.RunLink;

const query_mod = @import("query.zig");
pub const Query = query_mod.Query;
pub const Lookup = query_mod.Lookup;
pub const With = query_mod.With;
pub const Without = query_mod.Without;

const commands = @import("commands.zig");
pub const Commands = commands.Commands;
pub const Pending = commands.Pending;
pub const EditMode = @import("time.zig").EditMode;
pub const Time = @import("time.zig").Time;

const events = @import("events.zig");
pub const Events = events.Events;
pub const EventWriter = events.EventWriter;
pub const EventReader = events.EventReader;

const system = @import("system.zig");
pub const Phase = system.Phase;
pub const Set = system.Set;
pub const RenderStage = world_mod.RenderStage;
pub const Res = system.Res;
pub const ResMut = system.ResMut;

const script = @import("script.zig");
pub const GameObject = script.GameObject;

pub const jobs = @import("jobs.zig");

test {
    std.testing.refAllDecls(@This());
    _ = @import("entity.zig");
    _ = @import("archetype.zig");
    _ = @import("tests.zig");
    _ = @import("../platform/sync.zig");
    _ = @import("../platform/cpu.zig");
}
