// zlinter-disable example_scene_source - backlog 153: Courier builds its own scene sources until it is ported
//! The component types Courier's scene files can hold, and where the files come from.
//!
//! Scene, prefab and style files are read from `examples/courier/` on disk in Debug builds (edit, restart, no
//! rebuild) and fall back to the copies compiled into the binary; other builds use only the
//! embedded copies, like render.zon.
const builtin = @import("builtin");
const e = @import("enginex");
const std = @import("std");
const scene = e.scene;
const comps = @import("components.zig");
const enemy = @import("enemy.zig");
const game_files = @import("game_files");

pub const types = .{
    comps.Collider,
    comps.Solid,
    comps.Terrain,
    comps.Hazard,
    comps.Bridge,
    comps.Breakable,
    comps.Ring,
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
    comps.Plate,
    comps.FogLayer,
    comps.ScreenFx,
};

var storage: scene.Registry = undefined;
var ready = false;

/// The registry, built on first use (component ids are assigned at run time).
pub fn registry() *const scene.Registry {
    if (!ready) {
        storage = scene.Registry.init(scene.gameComponents(types));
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
    "anim/hero.anim2d",
    "anim/rebel.anim2d",
    "anim/trooper.anim2d",
    "anim/mite.anim2d",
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

const generated_files = blk: {
    var n = 0;
    for (game_files.files) |f| {
        if (std.mem.startsWith(u8, f.path, e.fileio.generated_dir ++ "/")) n += 1;
    }
    var out: [n]scene.EmbeddedFile = undefined;
    var i = 0;
    for (game_files.files) |f| {
        if (std.mem.startsWith(u8, f.path, e.fileio.generated_dir ++ "/")) {
            out[i] = f;
            i += 1;
        }
    }
    break :blk out;
};

const embedded_files = blk: {
    var files: [file_names.len + generated_files.len]scene.EmbeddedFile = undefined;
    for (file_names, 0..) |name, i| files[i] = .{ .path = name, .bytes = @embedFile(name) };
    for (generated_files, 0..) |f, i| files[file_names.len + i] = f;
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
