//! The examples of this repository and the helper that builds one of them.
const std = @import("std");
const game_build = @import("game.zig");
const Profile = game_build.Profile;
const Game = game_build.Game;

pub const Example = struct {
    name: []const u8,
    dir: []const u8,
    profile: Profile,
    assets: bool = true,
    assets_dir: ?[]const u8 = null,
    root: ?[]const u8 = null,
    sheets: []const game_build.SheetSource = &.{},
    smaa: ?bool = null,
};

pub const examples = struct {
    pub const courier: Example = .{ .name = "courier", .dir = "courier", .profile = .@"2d", .sheets = &.{
        .{ .name = "hero", .frames = "assets/art/hero/anim", .anchors = "assets/art/hero/anim/anchors.json" },
        .{ .name = "rebel", .frames = "assets/art/enemy/rebel", .anchors = "assets/art/enemy/rebel/anchors.json" },
        .{ .name = "trooper", .frames = "assets/art/enemy/trooper", .anchors = "assets/art/enemy/trooper/anchors.json" },
        .{ .name = "mite", .frames = "assets/art/enemy/mite", .anchors = "assets/art/enemy/mite/anchors.json" },
    } };
    pub const boids: Example = .{ .name = "boids", .dir = "boids", .profile = .@"2d" };
    pub const steering2d: Example = .{ .name = "steering2d", .dir = "steering2d", .profile = .@"2d", .assets = false };
    pub const nav2d: Example = .{ .name = "nav2d", .dir = "nav2d", .profile = .@"2d" };
    pub const hero3d: Example = .{ .name = "hero3d", .dir = "hero3d", .assets_dir = "assets/3d", .profile = .@"3d" };
    pub const checks3d: Example = .{ .name = "checks3d", .dir = "checks3d", .root = "checks/3d", .assets_dir = "assets/3d", .profile = .@"3d", .smaa = true };
    pub const anim3d: Example = .{ .name = "anim3d", .dir = "anim3d", .profile = .@"3d" };
    pub const physics3d: Example = .{ .name = "physics3d", .dir = "physics3d", .profile = .@"3d", .assets = false };
    pub const split_demo: Example = .{ .name = "split-demo", .dir = "split_demo", .profile = .@"2d", .assets = false };
    pub const lights2d: Example = .{ .name = "lights2d", .dir = "lights2d", .profile = .@"2d", .assets = false };
    pub const mesh2d: Example = .{ .name = "mesh2d", .dir = "mesh2d", .profile = .@"2d", .assets = false };
    pub const culling2d: Example = .{ .name = "culling2d", .dir = "culling2d", .profile = .@"2d", .assets = false };
    pub const particles2d: Example = .{ .name = "particles2d", .dir = "particles2d", .profile = .@"2d", .assets = false };
    pub const sprite2d: Example = .{ .name = "sprite2d", .dir = "sprite2d", .profile = .@"2d" };
    pub const skel2d: Example = .{ .name = "skel2d", .dir = "skel2d", .profile = .@"2d" };
};

/// One example through the same helper a user's game calls. The repository root is the working
/// directory of every run, and the source folder of the example is its project folder.
pub fn addExample(b: *std.Build, ex: Example, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, over: struct {
    name: ?[]const u8 = null,
    profiler: ?bool = null,
    shipping: bool = false,
}) Game {
    return game_build.addGame(b, b, .{
        .name = over.name orelse ex.name,
        .root_source_file = b.path(b.fmt("{s}/main.zig", .{ex.root orelse b.fmt("examples/{s}", .{ex.dir})})),
        .target = target,
        .optimize = optimize,
        .profile = ex.profile,
        .assets = if (ex.assets) b.path(ex.assets_dir orelse b.fmt("examples/{s}/assets", .{ex.dir})) else null,
        .project_dir = b.path(ex.root orelse b.fmt("examples/{s}", .{ex.dir})),
        .standard_steps = false,
        .profiler = over.profiler,
        .shipping = over.shipping,
        .sheets = ex.sheets,
        .smaa = ex.smaa,
    });
}
