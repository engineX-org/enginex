//! anim3d: a rigged character walking, running and jumping on a flat ground, moved by an animation graph.
//! It is the example to read for how a game uses `enginex.anim.graph`: `game.zig` is the game and
//!
//!   zig build anim3d -- [--assets=<folder>] [--shot=/abs/file.png] [--shot-tick=<n>] [--demo]
//!   zig build anim3d -- --face-cam         frame the face of the human character (for a shot)
//!   zig build anim3d -- --face-check [--face-mutation=ignore]  (window, with --lockstep: face targets change the shot around the face only)
//!   zig build anim3d -- --retarget-check [--retarget-mutation=own]  (the two characters side by side play one walk, retargeted; compared in pixels)
//!   zig build anim3d -- --editor           open the scene editor (Debug builds)
//!   zig build anim3d -- --scene-fmt=<file> rewrite a scene as the editor saves it
//!
//! Keys: T makes the human character talk or idle, WASD or arrows move (Shift runs), Space jumps, F makes the gesture, Q and E turn the camera, Tab
//! captures the mouse to turn it, Esc quits. Gamepad: left stick moves (a half tilt walks, a full one
//! runs), A jumps, X or Y makes the gesture, right stick turns the camera, RT or B runs.
//! `--demo` plays a scripted walk, run, jump and gesture instead of reading the controls.
const e = @import("enginex");
const face_check = @import("face_check.zig");
const game_mod = @import("game.zig");
const retarget_check = @import("retarget_check.zig");
const std = @import("std");

const gfx = e.gfx;
const text = e.text;
const m = e.math;
const render3d = e.render3d;
const Game = game_mod.Game;

const App = struct {
    pub const components = game_mod.scene_types;

    pub const Flags = struct {
        shot: ?[:0]const u8 = null,
        shot_tick: u32 = 200,
        demo: bool = false,
        face_cam: bool = false,
        face_check: bool = false,
        face_mutation: ?face_check.Mutation = null,
        retarget_check: bool = false,
        retarget_mutation: ?retarget_check.Mutation = null,
    };

    game: *Game,
    gpa: std.mem.Allocator,
    flags: Flags,
    font: text.FontVar,
    face_checker: ?face_check.Check,
    retarget_checker: ?retarget_check.Check,
    shot_frame_at: u32,
    ticks: u32,
    frames: u32,

    pub fn install(ctx: *e.app.Ctx) !void {
        try Game.install(ctx);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*App {
        const a = try o.gpa.create(App);
        errdefer o.gpa.destroy(a);
        a.* = .{ .game = try Game.create(.{ .gpa = o.gpa, .ctx = o.ctx }), .gpa = o.gpa, .flags = o.flags, .font = .{ .font = o.ctx.assets.fonts.loadUpTo("fonts/Cormorant.ttf", 126) }, .face_checker = null, .retarget_checker = null, .shot_frame_at = 0, .ticks = 0, .frames = 0 };
        if (o.flags.face_check) {
            if (o.ctx.mode == .headless) {
                e.log.err("anim3d: --face-check needs a window\n", .{});
                std.process.exit(2);
            }
            a.face_checker = .{ .mutation = o.flags.face_mutation orelse .none };
        }
        if (o.flags.retarget_check) {
            if (o.ctx.mode == .headless) {
                e.log.err("anim3d: --retarget-check needs a window or an offscreen target\n", .{});
                std.process.exit(2);
            }
            a.retarget_checker = .{ .mutation = o.flags.retarget_mutation orelse .none };
        }
        return a;
    }

    pub fn sceneLoaded(a: *App, ctx: *e.app.Ctx) void {
        a.game.sceneLoaded(ctx);
    }

    pub fn destroy(a: *App) void {
        render3d.render.shutdown();
        a.game.destroy();
        a.gpa.destroy(a);
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        if (cfg.lockstep and flags.face_check) cfg.shot_size = face_check.shot_size;
        if (cfg.lockstep and flags.retarget_check) cfg.shot_size = retarget_check.shot_size;
    }

    pub fn tick(a: *App, ctx: *e.app.Ctx, dt: f32) void {
        const gx = ctx.gfx;
        const g = a.game;
        a.ticks += 1;
        if (!g.playable()) return;
        if (g.map.justPressed(.quit)) ctx.quit(0);
        if (g.map.justPressed(.lock_mouse) and ctx.mode == .play) {
            g.mouse_locked = !g.mouse_locked;
            ctx.run.lockMouse(g.mouse_locked);
        }
        if (a.flags.demo and a.ticks == 440) g.orbit().yaw = std.math.pi;
        g.step(dt, if (a.flags.demo) demoControls(a.ticks) else null);
        if (a.flags.face_cam and a.ticks == 1) {
            const orbit = g.orbit();
            orbit.target = g.human;
            orbit.pivot_offset = .{ .y = 1.56 };
            orbit.min_distance = 0.5;
            orbit.distance = 0.55;
            orbit.pitch = 0.05;
            orbit.yaw = -0.3;
        }
        if (a.face_checker) |*fc| if (fc.step(gx, g, a.frames, a.ticks)) |code| ctx.quit(code);
        if (a.retarget_checker) |*rc| if (rc.step(gx, g, a.frames, a.ticks)) |code| ctx.quit(code);
    }

    pub fn render(a: *App, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        a.frames += 1;
        if (!a.game.playable()) return;
        if (a.retarget_checker == null) a.drawOverlay(gx, gx.layer("hud"));
        if (a.flags.shot) |p| {
            if (a.shot_frame_at == 0 and a.ticks >= a.flags.shot_tick and a.frames > 2) {
                a.shot_frame_at = a.frames;
                gx.requestScreenshot(p);
            }
            if (a.shot_frame_at != 0 and a.frames == a.shot_frame_at + 8) ctx.quit(0);
        }
    }

    const bar_color = m.Color.hex("e8b04a");

    fn drawOverlay(a: *App, gx: *gfx.Gfx, cv: *gfx.Canvas) void {
        const game = a.game;
        const font = &a.font;
        const big: text.Style = .{ .font = font, .size = 30, .color = m.Color.hex("f2efe6"), .outline_size = 5, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        const small: text.Style = .{ .font = font, .size = 22, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        const g = game.animGraph();
        const c = game.compiled();
        var buf: [200]u8 = undefined;
        var path_buf: [64]u8 = undefined;
        const wk = game.walker();

        cv.rect(m.Rect.r(0, 0, 520, 96 + 26 * @as(f32, @floatFromInt(c.clips.len))), m.Color.rgba(0, 0, 0, 0.4));
        var y: f32 = 8;
        _ = text.drawLine(cv, big, m.v2(18, y), std.mem.print(&buf, "state  {s}", .{game.statePath(&path_buf)}) catch "", null);
        y += 40;
        _ = text.drawLine(cv, small, m.v2(18, y), std.mem.print(&buf, "speed {d:.2}  target {d:.2}   input {s}  stick ({d:.2}, {d:.2})", .{ wk.speed, wk.target, @tagName(game.device), game.stick.x, game.stick.y }) catch "", null);
        y += 30;
        for (c.clips, 0..) |cl, i| {
            const w = g.view.leaf[i];
            const label = if (cl.speed != 1) std.mem.print(&buf, "{s} x{d:.1}", .{ cl.name, cl.speed }) catch cl.name else cl.name;
            _ = text.drawLine(cv, small, m.v2(18, y), label, null);
            cv.rect(m.Rect.r(190, y + 6, 200, 14), m.Color.rgba(1, 1, 1, 0.12));
            cv.rect(m.Rect.r(190, y + 6, 200 * w, 14), bar_color);
            _ = text.drawLine(cv, small, m.v2(400, y), std.mem.print(&buf, "{d:.2}", .{w}) catch "", null);
            y += 26;
        }
        _ = text.drawLine(cv, small, m.v2(18, y + 6), std.mem.print(&buf, "gestures {d}", .{game.gestures}) catch "", null);
        _ = text.drawLine(cv, small, m.v2(18, gx.view_h - 58), "WASD move  Shift run  Space jump  F gesture  Q/E camera  Tab mouse", null);
        _ = text.drawLine(cv, small, m.v2(18, gx.view_h - 32), "Gamepad: left stick move (half walks, full runs)  RT/B run  A jump  X/Y gesture  right stick camera", null);
    }
};

fn demoControls(t: u32) game_mod.Controls {
    var ctl: game_mod.Controls = .{};
    if (t >= 20 and t < 180) ctl.move = .{ .z = -game_mod.walk_speed / game_mod.run_speed };
    if (t >= 180 and t < 420) ctl.move = .{ .z = -1 };
    ctl.jump = t == 280;
    ctl.gesture = t == 450;
    return ctl;
}

pub fn main(init: std.process.Init) !void {
    e.app.runGame(App, init, game_mod.options);
}

test {
    _ = @import("check.zig");
}
