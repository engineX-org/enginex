//! engineX: sokol for windowing, graphics and audio, Box2D for 2D physics, Jolt for 3D physics, an
//! ECS, a render graph, a scene format and an ImGui editor. A game imports this module as
//! `enginex`.
//!
//! The project profile (`GameOptions.profile` in build.zig) decides which half is compiled. A `2d`
//! build leaves out `render3d`, `physics3d`, `nav3d` and `camera3d`; a `3d` build has everything.
const std = @import("std");

pub const b2 = @import("box2d");
pub const build_options = @import("build_options");
pub const c = @import("cdeps");
pub const profile = @import("profile.zig");
pub const sokol = @import("sokol");

pub const Assets = @import("Assets.zig");
pub const audio = @import("audio.zig");
pub const clock = @import("clock.zig");
pub const debug = @import("debug.zig");
pub const fileio = @import("fileio.zig");
pub const gamepad = @import("gamepad.zig");
pub const gfx = @import("gfx.zig");
pub const input = @import("input.zig");
pub const lights2d = @import("lights2d.zig");
pub const log = @import("log.zig");
pub const math = @import("math.zig");
pub const math3d = @import("math3d.zig");
pub const mesh2d = @import("mesh2d.zig");
pub const particles2d = @import("particles2d.zig");
pub const rendergraph = @import("rendergraph/rendergraph.zig");
pub const report = @import("report.zig");
pub const skel2d = @import("skel2d.zig");
pub const sprite2d = @import("sprite2d.zig");
pub const text = @import("text.zig");
pub const tilemap2d = @import("tilemap2d.zig");
pub const timer = @import("timer.zig");
pub const ui = @import("ui/ui.zig");
pub const physics3d = if (profile.has3d) @import("physics3d/physics3d.zig") else @compileError("enginex.physics3d needs `.profile = .@\"3d\"` in build.zig");
pub const nav3d = if (profile.has3d) @import("nav3d/nav3d.zig") else @compileError("enginex.nav3d needs `.profile = .@\"3d\"` in build.zig");
pub const anim = @import("anim/anim.zig");
pub const behaviour = @import("behaviour.zig");
pub const ecs = @import("ecs/ecs.zig");
pub const nav2d = @import("nav2d/nav2d.zig");
pub const physics2d = @import("physics2d/physics2d.zig");
pub const profiler = @import("profiler.zig");
pub const project = @import("project.zig");
pub const steering = @import("steering/steering.zig");
pub const transform = @import("transform.zig");
pub const render3d = if (profile.has3d) @import("render3d/render3d.zig") else @compileError("enginex.render3d needs `.profile = .@\"3d\"` in build.zig");
pub const camera2d = @import("camera2d/camera2d.zig");
pub const camera3d = if (profile.has3d) @import("camera3d.zig") else @compileError("enginex.camera3d needs `.profile = .@\"3d\"` in build.zig");
pub const app = @import("app.zig");
pub const scene = @import("scene/scene.zig");

/// Installs the modules every game of the build's profile has and that need no settings: `timer.install` and
/// `ui.install` in every build, and `transform.install2D`, `camera2d.install` and `sprite2d.install` in a `2d` build or
/// `transform.install3D`, `camera3d.install` and `render3d.install` in a `3d` build. Physics, navigation, steering, animation and audio take settings
/// or are not in every game, so a game installs them itself. The order of the calls does not matter.
pub fn installDefaults(w: *ecs.World) void {
    timer.install(w);
    ui.install(w);
    if (comptime profile.has3d) {
        transform.install3D(w);
        camera3d.install(w);
        render3d.install(w);
    } else {
        transform.install2D(w);
        camera2d.install(w, .{});
        sprite2d.install(w);
    }
}
/// The scene editor, built with `-Deditor` (default for Debug builds). `struct {}` without it.
pub const editor = if (build_options.editor) @import("editor/api.zig") else struct {};

test {
    inline for (comptime std.meta.declarations(@This())) |decl| {
        const needs3d = comptime std.mem.eql(u8, decl, "physics3d") or std.mem.eql(u8, decl, "render3d") or std.mem.eql(u8, decl, "nav3d") or std.mem.eql(u8, decl, "camera3d");
        if (comptime profile.has3d or !needs3d) _ = &@field(@This(), decl);
    }
    _ = @import("loop.zig");
    _ = @import("runner_tests.zig");
    _ = @import("first_frame_tests.zig");
    if (profile.has3d) _ = @import("first_frame_tests3d.zig");
    _ = @import("interpolation_tests.zig");
    _ = @import("behaviour_tests.zig");
    _ = @import("physics_pairs_tests.zig");
    if (profile.has3d) _ = @import("physics_pairs_tests3d.zig");
    _ = @import("physics_forces_tests.zig");
    if (profile.has3d) _ = @import("physics_forces_tests3d.zig");
    _ = @import("timer_tests.zig");
    if (profile.has3d) _ = @import("behaviour_tests3d.zig");
    if (profile.has3d) _ = @import("interpolation_tests3d.zig");
    if (profile.has3d) _ = @import("camera_collision_tests3d.zig");
    if (profile.has3d) _ = @import("camera_rig_tests3d.zig");
    _ = @import("det/tests.zig");
    _ = @import("det/statehash.zig");
    _ = @import("anim/tests.zig");
    _ = @import("anim/sprite_tests.zig");
    _ = @import("anim/skeleton_tests.zig");
    _ = @import("anim/graph_tests.zig");
    _ = @import("anim/ik_tests.zig");
    _ = @import("skel2d_tests.zig");
    _ = @import("sprite2d_tests.zig");
    _ = @import("tilemap2d_tests.zig");
    _ = @import("ui/tests.zig");
    _ = @import("install_order_tests.zig");
    if (profile.has3d) _ = @import("install_order_tests3d.zig");
    _ = @import("particles2d_tests.zig");
    _ = @import("audio_tests.zig");
    _ = @import("platform/paths.zig");
    _ = @import("profile_tests.zig");
    if (build_options.editor) _ = @import("editor/Editor.zig");
    if (build_options.editor) _ = @import("runner_editor_tests.zig");
    if (build_options.editor) _ = @import("material/hot.zig");
    if (build_options.editor) _ = @import("material/shdc.zig");
}
