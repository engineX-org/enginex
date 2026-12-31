//! The endings of the project files the engine reads through a `scene.Source`. The loaders name their
//! files with these, and the build (`enginex-build/files.zig`) embeds every file that ends in `embedded`,
//! so a kind the engine loads and a kind a shipping build carries cannot drift apart.
const std = @import("std");

pub const scene = ".scene";
pub const material = ".material";
pub const zon = ".zon";
pub const animgraph = ".animgraph";
pub const anim2d = ".anim2d";
pub const timeline = ".timeline";
pub const atlas = ".atlas";
pub const skel2d = ".skel2d";
pub const clips2d = ".clips2d";
pub const tileset = ".tileset";
pub const model_import = ".import";

pub const embedded = [_][]const u8{ scene, material, zon, animgraph, anim2d, timeline, atlas, skel2d, clips2d };

/// Whether the file `path` has one of the `embedded` endings, so it is ZON text.
pub fn isEmbedded(path: []const u8) bool {
    for (embedded) |ext| if (std.mem.endsWith(u8, path, ext)) return true;
    return false;
}

pub const images = [_][]const u8{ ".png", ".jpg", ".jpeg", ".hdr" };
pub const sounds = [_][]const u8{ ".wav", ".mp3", ".ogg" };
pub const fonts = [_][]const u8{".ttf"};
pub const models = [_][]const u8{ ".glb", ".gltf" };
/// Data files the engine reads from the asset folder.
pub const asset_data = [_][]const u8{ ".navmesh", ".navmesh2d", ".bonemap", tileset, model_import };

pub const Kind = enum { scene, data, image, sound, font, model };

/// What the file `path` is by its ending, or null for a file the engine does not read.
pub fn kindOf(path: []const u8) ?Kind {
    if (std.mem.endsWith(u8, path, scene)) return .scene;
    inline for (.{ embedded, asset_data, images, sounds, fonts, models }, .{ Kind.data, Kind.data, Kind.image, Kind.sound, Kind.font, Kind.model }) |endings, kind| {
        for (endings) |ext| if (std.ascii.endsWithIgnoreCase(path, ext)) return kind;
    }
    return null;
}
