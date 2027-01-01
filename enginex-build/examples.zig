//! The examples of this repository and the helper that builds one of them.
const game_build = @import("game.zig");
const std = @import("std");
const Profile = game_build.Profile;
const Game = game_build.Game;

pub const Example = struct {
    name: []const u8,
    dir: []const u8,
    profile: Profile,
    assets: bool = true,
    assets_dir: ?[]const u8 = null,
    root: ?[]const u8 = null,
    /// The example has a `check_main.zig` (see `addCheck`).
    check: bool = false,
    sheets: []const game_build.SheetSource = &.{},
    smaa: ?bool = null,
    shaders: []const game_build.Game.ShaderOptions = &.{},
};

pub const examples = struct {
    pub const courier: Example = .{ .name = "courier", .check = true, .dir = "courier", .profile = .@"2d", .sheets = &.{
        .{ .name = "hero", .frames = "assets/art/hero/anim", .anchors = "assets/art/hero/anim/anchors.json" },
        .{ .name = "rebel", .frames = "assets/art/enemy/rebel", .anchors = "assets/art/enemy/rebel/anchors.json" },
        .{ .name = "trooper", .frames = "assets/art/enemy/trooper", .anchors = "assets/art/enemy/trooper/anchors.json" },
        .{ .name = "mite", .frames = "assets/art/enemy/mite", .anchors = "assets/art/enemy/mite/anchors.json" },
    } };
    pub const boids: Example = .{ .name = "boids", .check = true, .dir = "boids", .profile = .@"2d" };
    pub const steering2d: Example = .{ .name = "steering2d", .check = true, .dir = "steering2d", .profile = .@"2d", .assets = false };
    pub const nav2d: Example = .{ .name = "nav2d", .check = true, .dir = "nav2d", .profile = .@"2d" };
    pub const hero3d: Example = .{ .name = "hero3d", .dir = "hero3d", .assets_dir = "assets/3d", .profile = .@"3d" };
    pub const checks3d: Example = .{ .name = "checks3d", .dir = "checks3d", .root = "checks/3d", .assets_dir = "assets/3d", .profile = .@"3d", .smaa = true, .shaders = &.{ .{ .name = "water", .source = "checks/3d/shaders/water.glsl" }, .{ .name = "worldpos", .source = "checks/3d/shaders/worldpos.glsl" }, .{ .name = "depthresolve", .source = "checks/3d/shaders/depthresolve.glsl" }, .{ .name = "depthresolve_water", .source = "checks/3d/shaders/depthresolve_water.glsl" }, .{ .name = "textures", .source = "checks/3d/shaders/textures.glsl" }, .{ .name = "bend", .source = "checks/3d/shaders/bend.glsl" } } };
    pub const anim3d: Example = .{ .name = "anim3d", .dir = "anim3d", .profile = .@"3d" };
    pub const physics3d: Example = .{ .name = "physics3d", .dir = "physics3d", .profile = .@"3d", .assets = false };
    pub const split_demo: Example = .{ .name = "split-demo", .dir = "split_demo", .profile = .@"2d", .assets = false };
    pub const lights2d: Example = .{ .name = "lights2d", .check = true, .dir = "lights2d", .profile = .@"2d", .assets = false };
    pub const mesh2d: Example = .{ .name = "mesh2d", .check = true, .dir = "mesh2d", .profile = .@"2d", .assets = false };
    pub const culling2d: Example = .{ .name = "culling2d", .check = true, .dir = "culling2d", .profile = .@"2d", .assets = false };
    pub const particles2d: Example = .{ .name = "particles2d", .check = true, .dir = "particles2d", .profile = .@"2d", .assets = false };
    pub const sprite2d: Example = .{ .name = "sprite2d", .check = true, .dir = "sprite2d", .profile = .@"2d" };
    pub const skel2d: Example = .{ .name = "skel2d", .check = true, .dir = "skel2d", .profile = .@"2d" };
    pub const tiles2d: Example = .{ .name = "tiles2d", .check = true, .dir = "tiles2d", .profile = .@"2d" };
    pub const hud: Example = .{ .name = "hud", .check = true, .dir = "hud", .profile = .@"2d" };
};

/// One example through the same helper a user's game calls. The repository root is the working
/// directory of every run, and the source folder of the example is its project folder.
pub fn addExample(o: struct {
    eng: *game_build.Enginex,
    ex: Example,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    name: ?[]const u8 = null,
    profiler: ?bool = null,
    shipping: bool = false,
    main: []const u8 = "main.zig",
    /// The build step that runs the game. null: the step of the example's name, when `name` is null.
    run_step: ?[]const u8 = null,
}) Game {
    const b = o.eng.b;
    const ex = o.ex;
    const game = o.eng.addGame(.{
        .name = o.name orelse ex.name,
        .root_source_file = b.path(b.fmt("{s}/{s}", .{ ex.root orelse b.fmt("examples/{s}", .{ex.dir}), o.main })),
        .target = o.target,
        .optimize = o.optimize,
        .profile = ex.profile,
        .assets = if (ex.assets) b.path(ex.assets_dir orelse b.fmt("examples/{s}/assets", .{ex.dir})) else null,
        .project_dir = b.path(ex.root orelse b.fmt("examples/{s}", .{ex.dir})),
        .standard_steps = false,
        .run_step = o.run_step orelse if (o.name == null) ex.name else null,
        .profiler = o.profiler,
        .shipping = o.shipping,
        .sheets = ex.sheets,
        .smaa = ex.smaa,
    });
    for (ex.shaders) |sh| game.addShader(sh);
    return game;
}

/// The checks of an example: its `check_main.zig` next to its `main.zig`, built as `<name>-check` with the same
/// engine options. The game's own executable has none of that code.
pub fn addCheck(o: struct {
    eng: *game_build.Enginex,
    ex: Example,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    name: ?[]const u8 = null,
    shipping: bool = false,
}) Game {
    return addExample(.{ .eng = o.eng, .ex = o.ex, .target = o.target, .optimize = o.optimize, .name = o.name orelse o.eng.b.fmt("{s}-check", .{o.ex.name}), .main = "check_main.zig", .shipping = o.shipping, .run_step = if (o.name == null) o.eng.b.fmt("{s}-check", .{o.ex.name}) else null });
}
