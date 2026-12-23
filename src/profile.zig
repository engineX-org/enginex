//! The project profile, set by `GameOptions.profile` in the build: `2d` or `3d`. A 2D build
//! has no 3D renderer, 3D physics, Jolt or glTF reader. A 3D build has everything.
const build_options = @import("build_options");

/// What a component, render graph pass kind, material layout or editor tool belongs to.
pub const Dims = enum {
    any,
    @"2d",
    @"3d",
};

pub const has3d = build_options.dim3d;
/// SMAA is compiled in: the build found an smaa present pass in a graph file of the game, or
/// `GameOptions.smaa` is true.
pub const has_smaa = build_options.has_smaa;

/// What a stand-in `smaa` pass warns with. A graph file with the pass makes the next build compile SMAA.
pub const no_smaa = "SMAA is not in this build: rebuild to use it";

/// Whether something tagged `d` is offered by this project.
pub fn visible(d: Dims) bool {
    return switch (d) {
        .any, .@"2d" => true,
        .@"3d" => has3d,
    };
}

pub fn visibleIn(d: Dims, with3d: bool) bool {
    return switch (d) {
        .any, .@"2d" => true,
        .@"3d" => with3d,
    };
}

pub const hint_3d = "this project is built with the 2d profile; set `.profile = .@\"3d\"` in build.zig";
