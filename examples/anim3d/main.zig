//! anim3d: a rigged character walking, running and jumping on a flat ground, moved by an animation graph.
//! It is the example to read for how a game uses `enginex.anim.graph`: `game.zig` is the game and
//! `scenes/main.scene` its world, this file is the window, the camera view, the overlay and the editor.
//!
//!   zig build anim3d -- [--assets=<folder>] [--shot=/abs/file.png] [--shot-tick=<n>] [--demo]
//!   zig build anim3d -- --face-cam         frame the face of the human character (for a shot)
//!   zig build anim3d -- --face-check [--face-mutation=ignore] [--morph=cpu|gpu]  (window, with --lockstep: face targets change the shot around the face only)
//!   zig build anim3d -- --retarget-check [--retarget-mutation=own]  (the two characters side by side play one walk, retargeted; compared in pixels)
//!   zig build anim3d -- --editor           open the scene editor (Debug builds)
//!   zig build anim3d -- --scene-fmt=<file> rewrite a scene as the editor saves it
//!
//! Keys: T makes the human character talk or idle, WASD or arrows move (Shift runs), Space jumps, F makes the gesture, Q and E turn the camera, Tab
//! captures the mouse to turn it, Esc quits. Gamepad: left stick moves (a half tilt walks, a full one
//! runs), A jumps, X or Y makes the gesture, right stick turns the camera, RT or B runs.
//! `--demo` plays a scripted walk, run, jump and gesture instead of reading the controls.
const std = @import("std");
const e = @import("enginex");
const game_mod = @import("game.zig");
const face_check = @import("face_check.zig");
const retarget_check = @import("retarget_check.zig");

const gfx = e.gfx;
const text = e.text;
const m = e.math;
const r3d = e.r3d;
const c3 = r3d.camera3d;
const Game = game_mod.Game;

var game: *Game = undefined;
var font: text.FontVar = undefined;
var shot_path: ?[:0]const u8 = null;
var shot_tick: u32 = 200;
var shot_frame_at: u32 = 0;
var demo = false;
var face_cam = false;
var face_checker: ?face_check.Check = null;
var retarget_checker: ?retarget_check.Check = null;
var in_editor = false;
var ticks: u32 = 0;
var frames: u32 = 0;

const EditorHost = struct {
    pub fn editorWorld(_: *EditorHost) *e.ecs.World {
        return &game.world;
    }

    pub fn editorScene(_: *EditorHost) e.editor.SceneRefs {
        return .{ .prefabs = &game.prefabs, .loaded = &game.loaded };
    }

    pub fn editorReload(_: *EditorHost, bytes: []const u8) void {
        const copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        defer e.fileio.alloc.free(copy);
        game.destroy();
        game = Game.create(e.fileio.alloc, null, copy) catch @panic("the editor handed over a scene that does not load");
    }
};

fn init(_: *anyopaque) void {
    font = .{ .font = text.loadFontUpTo("fonts/Cormorant.ttf", 126) };
    text.finish();
}

fn shutdown(_: *anyopaque) void {
    r3d.render.shutdown();
}

fn demoControls(t: u32) game_mod.Controls {
    var ctl: game_mod.Controls = .{};
    if (t >= 20 and t < 180) ctl.move = .{ .z = -game_mod.walk_speed / game_mod.run_speed };
    if (t >= 180 and t < 420) ctl.move = .{ .z = -1 };
    ctl.jump = t == 280;
    ctl.gesture = t == 450;
    return ctl;
}

fn tick(_: *anyopaque, dt: f32, _: f32) void {
    ticks += 1;
    if (!game.playable()) return;
    if (game.map.justPressed(.quit)) e.app.requestQuit(0);
    if (game.map.justPressed(.lock_mouse) and !gfx.headless and !in_editor) {
        game.mouse_locked = !game.mouse_locked;
        e.input.lockMouse(game.mouse_locked);
    }
    if (demo and ticks == 440) game.orbit().yaw = std.math.pi;
    game.tick(dt, if (demo) demoControls(ticks) else null);
    if (face_cam and ticks == 1) {
        const orbit = game.orbit();
        orbit.target = game.human;
        orbit.pivot_offset = .{ .y = 1.56 };
        orbit.min_distance = 0.5;
        orbit.distance = 0.55;
        orbit.pitch = 0.05;
        orbit.yaw = -0.3;
    }
    if (face_checker) |*fc| if (fc.step(game, frames, ticks)) |code| e.app.requestQuit(code);
    if (retarget_checker) |*rc| if (rc.step(game, frames, ticks)) |code| e.app.requestQuit(code);
}

const bar_color = m.Color.hex("e8b04a");

fn drawOverlay(cv: *gfx.Canvas) void {
    const big: text.Style = .{ .font = &font, .size = 30, .color = m.Color.hex("f2efe6"), .outline_size = 5, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    const small: text.Style = .{ .font = &font, .size = 22, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
    const g = game.animGraph();
    const c = game.compiled();
    var buf: [200]u8 = undefined;
    var path_buf: [64]u8 = undefined;
    const wk = game.walker();

    cv.rect(m.Rect.r(0, 0, 520, 96 + 26 * @as(f32, @floatFromInt(c.clips.len))), m.Color.rgba(0, 0, 0, 0.4));
    var y: f32 = 8;
    _ = text.drawLine(cv, big, m.v2(18, y), std.fmt.bufPrint(&buf, "state  {s}", .{game.statePath(&path_buf)}) catch "", null);
    y += 40;
    _ = text.drawLine(cv, small, m.v2(18, y), std.fmt.bufPrint(&buf, "speed {d:.2}  target {d:.2}   input {s}  stick ({d:.2}, {d:.2})", .{ wk.speed, wk.target, @tagName(game.device), game.stick.x, game.stick.y }) catch "", null);
    y += 30;
    for (c.clips, 0..) |cl, i| {
        const w = g.view.leaf[i];
        const label = if (cl.speed != 1) std.fmt.bufPrint(&buf, "{s} x{d:.1}", .{ cl.name, cl.speed }) catch cl.name else cl.name;
        _ = text.drawLine(cv, small, m.v2(18, y), label, null);
        cv.rect(m.Rect.r(190, y + 6, 200, 14), m.Color.rgba(1, 1, 1, 0.12));
        cv.rect(m.Rect.r(190, y + 6, 200 * w, 14), bar_color);
        _ = text.drawLine(cv, small, m.v2(400, y), std.fmt.bufPrint(&buf, "{d:.2}", .{w}) catch "", null);
        y += 26;
    }
    _ = text.drawLine(cv, small, m.v2(18, y + 6), std.fmt.bufPrint(&buf, "gestures {d}", .{game.gestures}) catch "", null);
    _ = text.drawLine(cv, small, m.v2(18, gfx.view_h - 58), "WASD move  Shift run  Space jump  F gesture  Q/E camera  Tab mouse", null);
    _ = text.drawLine(cv, small, m.v2(18, gfx.view_h - 32), "Gamepad: left stick move (half walks, full runs)  RT/B run  A jump  X/Y gesture  right stick camera", null);
}

fn render(_: *anyopaque, alpha: f32, _: f32) void {
    frames += 1;
    const view = c3.viewForRender(&game.world, alpha);
    r3d.beginFrame(&game.world, view, alpha);
    if (!game.playable()) return;
    if (retarget_checker == null) drawOverlay(gfx.layer("hud"));
    if (shot_path) |p| {
        if (shot_frame_at == 0 and ticks >= shot_tick and frames > 2) {
            shot_frame_at = frames;
            gfx.requestScreenshot(p);
        }
        if (shot_frame_at != 0 and frames == shot_frame_at + 8) e.app.requestQuit(0);
    }
}

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args[1..]) |a| {
        if (a.len > name.len + 3 and std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a[2 + name.len] == '=') return a[3 + name.len ..];
    }
    return null;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args[1..]) |a| if (a.len == name.len + 2 and std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    return false;
}

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    if (argValue(args, "assets")) |a| e.fileio.setAssetRoot(a) else if (!e.fileio.useDefaultAssetRoot()) {
        std.debug.print("anim3d: cannot find the assets (pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    if (argValue(args, "scene-fmt")) |path| {
        game_mod.format(e.fileio.alloc, path) catch |err| {
            std.debug.print("anim3d: cannot format {s}: {s}\n", .{ path, @errorName(err) });
            std.process.exit(1);
        };
        std.process.exit(0);
    }
    shot_path = argValue(args, "shot");
    if (argValue(args, "shot-tick")) |v| shot_tick = std.fmt.parseInt(u32, v, 10) catch shot_tick;
    demo = hasFlag(args, "demo");
    face_cam = hasFlag(args, "face-cam");
    if (argValue(args, "morph")) |mm| r3d.env.morph_mode = std.meta.stringToEnum(r3d.render.BlendMode, mm) orelse .auto;
    if (hasFlag(args, "face-check")) {
        if (gfx.headless) {
            std.debug.print("anim3d: --face-check needs a window\n", .{});
            std.process.exit(2);
        }
        face_checker = .{};
        if (argValue(args, "face-mutation")) |name| {
            face_check.mutation = std.meta.stringToEnum(face_check.Mutation, name) orelse {
                std.debug.print("anim3d: --face-mutation=ignore\n", .{});
                std.process.exit(2);
            };
        }
    }

    if (hasFlag(args, "retarget-check")) {
        if (gfx.headless) {
            std.debug.print("anim3d: --retarget-check needs a window or an offscreen target\n", .{});
            std.process.exit(2);
        }
        retarget_checker = .{};
        if (argValue(args, "retarget-mutation")) |name| {
            retarget_check.mutation = std.meta.stringToEnum(retarget_check.Mutation, name) orelse {
                std.debug.print("anim3d: --retarget-mutation=own\n", .{});
                std.process.exit(2);
            };
        }
    }

    in_editor = hasFlag(args, "editor");
    game = try Game.create(e.fileio.alloc, null, null);
    var dummy: u8 = 0;
    const app_game: e.app.Game = .{ .ctx = &dummy, .init = init, .tick = tick, .render = render, .shutdown = shutdown };
    const config: e.app.Config = .{
        .title = "anim3d",
        .app_name = "Anim3D",
        .audio = false,
        .width = 1280,
        .height = 720,
        .high_dpi = false,
        .lockstep = hasFlag(args, "lockstep"),
        .shot_size = if (!hasFlag(args, "lockstep")) null else if (face_checker != null) face_check.shot_size else if (retarget_checker != null) retarget_check.shot_size else null,
        .render_graph = .{
            .name = "anim3d.zon",
            .embedded = @embedFile("anim3d.zon"),
            .materials = &.{
                .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
                .{ .name = "materials/pbr_skinned.material", .text = @embedFile("materials/pbr_skinned.material") },
                .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
                .{ .name = "materials/ssao.material", .text = @embedFile("materials/ssao.material") },
                .{ .name = "materials/ssao_blur.material", .text = @embedFile("materials/ssao_blur.material") },
            },
            .path = e.fileio.projectFile("/anim3d.zon"),
        },
    };
    if (comptime e.build_options.editor) {
        if (in_editor) {
            var host: EditorHost = .{};
            std.process.exit(e.editor.run(app_game, config, .{
                .host = e.editor.Host.from(EditorHost, &host),
                .scene_path = game_mod.scene_name,
                .source_dir = e.fileio.project_dir,
                .new_entity_components = &.{"Transform3D"},
                .grid = 1,
                .asset_exists = e.fileio.assetExists,
            }));
        }
    } else if (in_editor) {
        std.debug.print("anim3d: this build has no editor (build with -Deditor=true)\n", .{});
        std.process.exit(2);
    }
    std.process.exit(e.app.run(app_game, config));
}

test {
    _ = @import("check.zig");
}
