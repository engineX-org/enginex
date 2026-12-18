//! The component types Courier's scene files can hold, and where the files come from.
//!
//! Scene, prefab and style files are read from `examples/courier/` on disk in Debug builds (edit, restart, no
//! rebuild) and fall back to the copies compiled into the binary; other builds use only the
//! embedded copies, like render.zon.
const std = @import("std");
const builtin = @import("builtin");
const e = @import("enginex");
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
    comps.Backdrop,
    comps.Hollow,
    comps.SpawnPoint,
    comps.Player,
    comps.ParallaxLayer,
    comps.FogLayer,
    e.camera.Camera2D,
    e.camera.Follow,
    e.camera.LookAhead,
    e.camera.DeadZone,
    e.camera.Confiner,
    e.camera.Shake,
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

pub const scene_path = "scenes/chapter1.scene";

pub const file_names = [_][]const u8{
    "scenes/chapter1.scene",
    "scenes/backdrop.scene",
    "scenes/outpost.scene",
    "scenes/mine.scene",
    "scenes/stage.scene",
    "prefabs/hero.scene",
    "prefabs/prop_lamp.scene",
    "prefabs/prop_support.scene",
    "prefabs/prop_glow.scene",
    "prefabs/ground_outpost.scene",
    "prefabs/ground_mine.scene",
    "prefabs/plank.scene",
    "prefabs/beam.scene",
    "prefabs/timber.scene",
    "prefabs/hazard.scene",
    "prefabs/bridge.scene",
    "prefabs/cracked_wall.scene",
    "prefabs/ring.scene",
    "prefabs/lantern.scene",
    "prefabs/crystal.scene",
    "prefabs/light_warm.scene",
    "prefabs/light_cyan.scene",
    "prefabs/lamp_flame.scene",
    "prefabs/support_flame.scene",
    "prefabs/prop.scene",
    "prefabs/prop_hanging.scene",
    "prefabs/npc.scene",
    "prefabs/vessel.scene",
    "prefabs/relic.scene",
    "prefabs/relic_light.scene",
    "prefabs/rebel.scene",
    "prefabs/trooper.scene",
    "prefabs/mite.scene",
    "styles/rock_outpost.style",
    "styles/rock_mine.style",
    "styles/plank.style",
    "styles/beam.style",
    "styles/timber.style",
};

const embedded_files = blk: {
    var files: [file_names.len]scene.EmbeddedFile = undefined;
    for (file_names, 0..) |name, i| files[i] = .{ .path = name, .bytes = @embedFile(name) };
    break :blk files;
};

const embedded: scene.EmbeddedSource = .{ .files = &embedded_files };
var disk: scene.DiskSource = .{ .root = e.fileio.project_dir };
var layered: scene.LayeredSource = undefined;

/// Where `scene.load` and `scene.instantiate` read files from.
pub fn source() scene.Source {
    if (builtin.mode == .debug) {
        layered = .{ .first = disk.source(), .second = embedded.source() };
        return layered.source();
    }
    return embedded.source();
}
