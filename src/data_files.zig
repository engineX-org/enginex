//! The endings of the project files the engine reads through a `scene.Source`. The loaders name their
//! files with these, and the build (`enginex-build/files.zig`) embeds every file that ends in `embedded`,
//! so a kind the engine loads and a kind a shipping build carries cannot drift apart. Files the engine
//! reads from the asset folder (`.navmesh`, `.navmesh2d`, `.bonemap`, models, textures, sounds) are not
//! here.
pub const scene = ".scene";
pub const material = ".material";
pub const zon = ".zon";
pub const animgraph = ".animgraph";
pub const anim2d = ".anim2d";
pub const timeline = ".timeline";
pub const atlas = ".atlas";
pub const skel2d = ".skel2d";
pub const clips2d = ".clips2d";

pub const embedded = [_][]const u8{ scene, material, zon, animgraph, anim2d, timeline, atlas, skel2d, clips2d };
