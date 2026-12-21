//! The project profile, set by `GameOptions.profile` in the build: `2d`, `3d` or `both`. A 2D build
//! has no 3D renderer, 3D physics, Jolt or glTF reader. A 3D build keeps the 2D canvas for HUDs but
//! the editor hides what is 2D-only.
const build_options = @import("build_options");

/// What a component, render graph pass kind, material layout or editor tool belongs to.
pub const Dims = enum {
    any,
    @"2d",
    @"3d",
};

/// The 2D half is in this project: `2d` and `both`.
pub const has2d = build_options.dim2d;
/// The 3D half is in this project: `3d` and `both`. The 3D renderer, 3D physics and Jolt are
/// compiled only then.
pub const has3d = build_options.dim3d;
/// SMAA is compiled in: the build found an smaa present pass in a graph file of the game, or
/// `GameOptions.smaa` is true.
pub const has_smaa = build_options.has_smaa;

/// What a stand-in `smaa` pass warns with. A graph file with the pass makes the next build compile SMAA.
pub const no_smaa = "SMAA is not in this build: rebuild to use it";

/// Whether something tagged `d` is offered by this project.
pub fn visible(d: Dims) bool {
    return switch (d) {
        .any => true,
        .@"2d" => has2d,
        .@"3d" => has3d,
    };
}

/// Whether something tagged `d` is offered by a project with these halves. For tests that check
/// every profile in one build.
pub fn visibleIn(d: Dims, with2d: bool, with3d: bool) bool {
    return switch (d) {
        .any => true,
        .@"2d" => with2d,
        .@"3d" => with3d,
    };
}

pub const hint_3d = "this project is built with the 2d profile; set `.profile = .@\"3d\"` or `.both` in build.zig";
