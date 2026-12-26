//! Courier, a 2D metroidvania, as an example game on engineX.
//!
//!   zig build courier                                   play
//!   zig build courier -- --editor                        the scene editor (Debug builds or -Deditor=true)
//!   zig build courier -- --scene-fmt=examples/courier/scenes/chapter1.scene   rewrite a scene, prefab or style file in canonical form
//!   zig build courier -- --graph-fmt=examples/courier/render.zon   rewrite the render graph in canonical form
//!   add --lockstep for frame-exact, repeatable screenshots, drawn offscreen at res x scale pixels
//!   add --offscreen to draw with no window and no display (Metal, Vulkan on Linux)
//!   --res=WxH --scale=N  size of lockstep shots in points and pixels per point (default 1600x900, 2)
//!   --unthrottled       with --no-vsync on macOS: render as fast as the GPU allows, not once per refresh
//!   --lowdpi            one pixel per point (1600x900 on a Retina display)
//!
//! The autopilot, the probes, the editor probe, the benches and the tick hash are in `check_main.zig`:
//!   zig build courier-check -- --headless --autopilot=full    regression run, exits non-zero when stuck
//!   zig build courier-check -- --headless --probe=mech_probe  mechanics probe (also jump_probe)
//!   zig build courier-check -- --autopilot=full --shots=/abs/dir   windowed run with screenshots
//!   zig build courier-check -- --editor --editor-shadow-check  the Scene and Game views with soft shadows (see editor_shadow_check.zig)
//!   zig build courier-check -- --headless --autopilot=full --bench=out.json [--frames=600] [--warmup=60]
//!   --pass-off=a,b      switch render graph passes off, for timing ablations
//!   --no-cull           draw every quad and mesh, whether it is in view or not (A/B for culling)
//!   --tick-hash=<file>  one line of subsystem hashes per tick, to compare two machines
const e = @import("enginex");
const Game = @import("game.zig").Game;
const level = @import("level.zig");
const scene_load = @import("scene_load.zig");
const Session = @import("session.zig").Session;
const std = @import("std");

pub const App = struct {
    game: Game,
    gpa: std.mem.Allocator,

    pub fn tool(ctx: *e.app.Ctx) ?u8 {
        const check = ctx.flags.scene_check != null;
        const path = ctx.flags.scene_fmt orelse ctx.flags.scene_check orelse return null;
        scene_load.format(path, check) catch |err| {
            if (err == error.NotCanonical) {
                e.log.err("{s}: not in canonical form (run --scene-fmt={s})\n", .{ path, path });
            } else {
                e.log.err("courier: cannot format {s}: {s}\n", .{ path, @errorName(err) });
            }
            return 1;
        };
        return 0;
    }

    pub fn configure(cfg: *e.app.Config) void {
        cfg.title = "Courier \u{2014} Chapter I: The Seal of Veyra";
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, seed: ?u64 = null }) !*App {
        const a = try o.gpa.create(App);
        errdefer o.gpa.destroy(a);
        a.* = .{ .game = undefined, .gpa = o.gpa };
        a.game.session = try Session.create(.{ .gpa = o.gpa, .seed = o.seed, .input = o.ctx.input, .audio = o.ctx.audio });
        a.game.load();
        return a;
    }

    pub fn destroy(a: *App) void {
        a.game.session.destroy();
        a.gpa.destroy(a);
    }

    pub fn tick(a: *App, _: *e.app.Ctx, dt: f32) void {
        const g = &a.game;
        if (g.quit_requested) {
            e.app.requestQuit(0);
            return;
        }
        if (g.reload_requested) {
            g.destroy();
            e.app.time_scale = 1.0;
            g.load();
            return;
        }
        g.physicsTick(dt);
    }

    pub fn render(a: *App, ctx: *e.app.Ctx, alpha: f32) void {
        if (ctx.mode == .headless) return;
        a.game.render(alpha);
    }

    pub fn editorHost(a: *App) e.editor.Host {
        return e.editor.Host.from(Game, &a.game);
    }

    pub fn configureEditor(o: *e.editor.Options) void {
        o.scene_path = @import("scene_types.zig").scene_path;
        o.grid = level.tile;
    }
};

pub const options: e.app.Options = .{
    .name = "courier",
    .graph = "render.zon",
    .files = @import("game_files").files,
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(App, init, options);
}
