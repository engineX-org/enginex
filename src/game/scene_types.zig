//! The component types Courier's scene files can hold, and where the files come from.
//!
//! Scene and prefab files are read from `src/game/` on disk in Debug builds (edit, restart, no
//! rebuild) and fall back to the copies compiled into the binary; other builds use only the
//! embedded copies, like render.zon.
const std = @import("std");
const builtin = @import("builtin");
const e = @import("engine");
const scene = e.scene;
const comps = @import("components.zig");
const enemy = @import("enemy.zig");

/// Registration order is the order components are written in.
pub const types = .{
    comps.Transform2D,
    comps.ChildOf,
    comps.Body2D,
    comps.Collider,
    comps.Solid,
    comps.Terrain,
    comps.Hazard,
    comps.Bridge,
    comps.Breakable,
    comps.Ring,
    comps.Sprite,
    comps.Light,
    comps.Flicker,
    comps.Bob,
    comps.Checkpoint,
    comps.Npc,
    comps.Pickup,
    enemy.Enemy,
    comps.Zone,
    comps.CameraRegion,
    comps.Backdrop,
    comps.Hollow,
    comps.SpawnPoint,
};

var storage: scene.Registry = undefined;
var ready = false;

/// The registry, built on first use (component ids are assigned at run time).
pub fn registry() *const scene.Registry {
    if (!ready) {
        storage = scene.Registry.init(types);
        ready = true;
    }
    return &storage;
}

pub const scene_path = "scenes/chapter1.zon";

pub const file_names = [_][]const u8{
    "scenes/chapter1.zon",
    "prefabs/ground_outpost.zon",
    "prefabs/ground_mine.zon",
    "prefabs/plank.zon",
    "prefabs/beam.zon",
    "prefabs/timber.zon",
    "prefabs/hazard.zon",
    "prefabs/bridge.zon",
    "prefabs/cracked_wall.zon",
    "prefabs/ring.zon",
    "prefabs/lantern.zon",
    "prefabs/crystal.zon",
    "prefabs/light_warm.zon",
    "prefabs/light_cyan.zon",
    "prefabs/lamp_flame.zon",
    "prefabs/support_flame.zon",
    "prefabs/prop.zon",
    "prefabs/prop_hanging.zon",
    "prefabs/npc.zon",
    "prefabs/vessel.zon",
    "prefabs/relic.zon",
    "prefabs/relic_light.zon",
    "prefabs/rebel.zon",
    "prefabs/trooper.zon",
    "prefabs/mite.zon",
};

const embedded_files = blk: {
    var files: [file_names.len]scene.EmbeddedFile = undefined;
    for (file_names, 0..) |name, i| files[i] = .{ .path = name, .bytes = @embedFile(name) };
    break :blk files;
};

const embedded: scene.EmbeddedSource = .{ .files = &embedded_files };
var disk: scene.DiskSource = .{ .root = "src/game" };
var layered: scene.LayeredSource = undefined;

/// Where `scene.load` and `scene.instantiate` read files from.
pub fn source() scene.Source {
    if (builtin.mode == .debug) {
        layered = .{ .first = disk.source(), .second = embedded.source() };
        return layered.source();
    }
    return embedded.source();
}
