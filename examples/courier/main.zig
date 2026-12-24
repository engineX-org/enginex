//! Courier, a 2D metroidvania, as an example game on engineX.
//!
//!   zig build courier                                   play
//!   zig build courier -- --headless --autopilot=full    regression run, exits non-zero when stuck
//!   zig build courier -- --headless --probe=mech_probe  mechanics probe (also jump_probe)
//!   zig build courier -- --autopilot=full --shots=/abs/dir   windowed run with screenshots
//!   add --lockstep for frame-exact, repeatable screenshots, drawn offscreen at res x scale pixels
//!   add --offscreen to draw with no window and no display (Metal, Vulkan on Linux)
//!   --res=WxH --scale=N  size of lockstep shots in points and pixels per point (default 1600x900, 2)
//!   zig build courier -- --editor                        the scene editor (Debug builds or -Deditor=true)
//!   zig build courier -- --editor --editor-shadow-check  the Scene and Game views with soft shadows (see editor_shadow_check.zig)
//!   zig build courier -- --scene-fmt=examples/courier/scenes/chapter1.scene   rewrite a scene, prefab or style file in canonical form
//!   zig build courier -- --graph-fmt=examples/courier/render.zon   rewrite the render graph in canonical form
//!   zig build courier -- --headless --autopilot=full --bench=out.json [--frames=600] [--warmup=60]
//!   --unthrottled       with --no-vsync on macOS: render as fast as the GPU allows, not once per refresh
//!   --lowdpi            one pixel per point (1600x900 on a Retina display)
//!   --pass-off=a,b      switch render graph passes off, for timing ablations
//!   --no-cull           draw every quad and mesh, whether it is in view or not (A/B for culling)
//!   --tick-hash=<file>  one line of subsystem hashes per tick, to compare two machines
const std = @import("std");
const e = @import("enginex");
const Game = @import("game.zig").Game;
const ap_mod = @import("autopilot.zig");
const scene_load = @import("scene_load.zig");
const level = @import("level.zig");
const gfx = e.gfx;

const Driver = union(enum) {
    none,
    autopilot: ap_mod.Autopilot,
    mech: ap_mod.MechProbe,
    jump: ap_mod.JumpProbe,
    /// `--editor-probe`: checks the scene editor's document on Courier's scene, then quits.
    editor_probe,
};

const Ctx = struct {
    game: *Game,
    driver: Driver = .none,
    proto: Driver = .none,
};

/// `--tick-hash=<file>`: one line per tick with a hash per subsystem (`tick hero world bodies camera rng`
/// and the sum), to find the first tick and subsystem at which two machines differ.
var tick_hash_path: ?[:0]const u8 = null;
var tick_hash_out: std.Io.Writer.Allocating = undefined;
var tick_hash_n: u32 = 0;

fn logTickHash(g: *Game) void {
    const comps = @import("components.zig");
    const StateHash = e.math.det.StateHash;
    const w = &g.world;
    var hero: StateHash = .{};
    const hr = g.hero();
    // `HitSet.enemies` is `undefined` past `n`: hash the part that is set.
    inline for (@typeInfo(@TypeOf(hr.h.*)).@"struct".field_names) |fname| {
        if (comptime std.mem.eql(u8, fname, "swing_hits")) {
            hero.update(hr.h.swing_hits.enemies[0..hr.h.swing_hits.n].len);
            for (hr.h.swing_hits.enemies[0..hr.h.swing_hits.n]) |id| hero.update(id);
            hero.update(hr.h.swing_hits.breakables);
            hero.update(hr.h.swing_hits.hazard);
        } else hero.update(@field(hr.h.*, fname));
    }
    hero.update(hr.k.t.*);
    hero.update(hr.k.g.*);
    hero.update(hr.k.b.*);
    hero.update(hr.k.cs.*);
    var world: StateHash = .{};
    var tit = w.query(.{comps.Transform2D}).chunks();
    while (tit.next()) |ch| {
        for (ch.entities(), ch.slice(comps.Transform2D)) |ent, t| {
            world.update(ent.toBits());
            world.update(t);
        }
    }
    var bodies: StateHash = .{};
    var bit = w.query(.{comps.Body2D}).chunks();
    while (bit.next()) |ch| for (ch.slice(comps.Body2D)) |b| bodies.update(b.velocity);
    var cam: StateHash = .{};
    var cit = w.query(.{ e.camera2d.Camera2D, comps.Transform2D }).chunks();
    while (cit.next()) |ch| for (ch.slice(e.camera2d.Camera2D), ch.slice(comps.Transform2D)) |c2, t| {
        cam.update(c2.enabled);
        cam.update(t);
    };
    var rng: StateHash = .{};
    rng.update(g.rng.prng);
    const parts = [_]u64{ hero.final(), world.final(), bodies.final(), cam.final(), rng.final() };
    tick_hash_n += 1;
    tick_hash_out.writer.print("{d} {x:0>16} {x:0>16} {x:0>16} {x:0>16} {x:0>16}\n", .{ tick_hash_n, parts[0], parts[1], parts[2], parts[3], parts[4] }) catch {};
}

fn startDriver(c: *Ctx) void {
    c.driver = c.proto;
    switch (c.driver) {
        .none => {},
        .autopilot => c.game.autopilot_on = true,
        .mech => |*p| p.start(c.game),
        .jump => |*p| p.start(c.game),
        .editor_probe => {
            if (comptime e.build_options.editor) {
                e.app.requestQuit(@import("editor_probe.zig").run(c.game));
            } else {
                std.debug.print("courier: this build has no editor\n", .{});
                e.app.requestQuit(2);
            }
        },
    }
}

/// `--pass-off=a,b`: render graph passes to switch off (their targets are still cleared).
var pass_off: ?[]const u8 = null;

fn applyPassOff() void {
    const list = pass_off orelse return;
    const h = gfx.graphHost() orelse return;
    var it = std.mem.tokenizeScalar(u8, list, ',');
    while (it.next()) |name| {
        for (h.parsed.graph.passes, 0..) |ps, i| {
            if (std.mem.eql(u8, ps.name, name) and !h.setEnabled(i, false)) std.debug.print("courier: cannot switch off pass {s}\n", .{name});
        }
    }
}

const App = struct {
    pub const Flags = struct {
        autopilot: ?[:0]const u8 = null,
        sloppy: bool = false,
        log: ?[:0]const u8 = null,
        editor_probe: bool = false,
        probe: ?[:0]const u8 = null,
        seed: ?u64 = null,
        pass_off: ?[:0]const u8 = null,
        no_cull: bool = false,
        tick_hash: ?[:0]const u8 = null,
        editor_shots: ?[:0]const u8 = null,
        editor_select: ?u32 = null,
        editor_floor: u32 = 1,
        editor_prefab: [:0]const u8 = "prefabs/lantern.scene",
        editor_capsule: u32 = 5,
        editor_subscene: [:0]const u8 = "scenes/mine.scene",
        editor_subfocus: u32 = 0,
        editor_shadow_check: bool = false,
    };

    game: Game,
    c: Ctx,

    pub fn tool(ctx: *e.app.Ctx, _: Flags) ?u8 {
        const path = ctx.flags.scene_fmt orelse return null;
        scene_load.format(path) catch |err| {
            std.debug.print("courier: cannot format {s}: {s}\n", .{ path, @errorName(err) });
            return 1;
        };
        return 0;
    }

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "Courier \u{2014} Chapter I: The Seal of Veyra";
    }

    pub fn init(a: *App, ctx: *e.app.Ctx, flags: Flags) !void {
        a.c = .{ .game = &a.game };
        pass_off = flags.pass_off;
        if (flags.no_cull) gfx.culling = false;
        if (flags.seed) |sd| @import("game.zig").seed_override = sd;
        if (flags.tick_hash) |path| {
            tick_hash_path = path;
            tick_hash_out = std.Io.Writer.Allocating.init(e.fileio.alloc);
        }
        if (flags.autopilot != null) {
            a.c.proto = .{ .autopilot = .{ .opts = .{
                .sloppy = flags.sloppy,
                .shots_dir = ctx.flags.shots,
                .log_path = flags.log,
            } } };
            ap_mod.shots_dir = ctx.flags.shots;
        }
        if (flags.editor_probe) a.c.proto = .editor_probe;
        if (flags.probe) |pr| {
            if (std.mem.eql(u8, pr, "mech_probe")) a.c.proto = .{ .mech = .{} } else if (std.mem.eql(u8, pr, "jump_probe")) a.c.proto = .{ .jump = .{} } else {
                std.debug.print("courier: unknown probe {s}\n", .{pr});
                std.process.exit(2);
            }
        }
        applyPassOff();
        a.game.create();
        startDriver(&a.c);
    }

    pub fn tick(a: *App, _: *e.app.Ctx, dt: f32) void {
        const c = &a.c;
        const g = c.game;
        if (g.quit_requested) {
            e.app.requestQuit(0);
            return;
        }
        if (g.reload_requested) {
            g.destroy();
            e.app.time_scale = 1.0;
            g.create();
            startDriver(c);
            return;
        }
        g.physicsTick(dt);
        switch (c.driver) {
            .none => {},
            .autopilot => |*ap| ap.tick(g, dt),
            .mech => |*mp| mp.tick(g),
            .jump => |*j| j.tick(g),
            .editor_probe => {},
        }
        if (tick_hash_path != null) logTickHash(g);
    }

    pub fn render(a: *App, ctx: *e.app.Ctx, alpha: f32) void {
        if (ctx.mode == .headless) return;
        a.game.render(alpha);
    }

    pub fn deinit(_: *App) void {
        if (tick_hash_path) |path| {
            if (!e.fileio.writeFile(path, tick_hash_out.written())) std.debug.print("courier: cannot write {s}\n", .{path});
        }
    }

    pub fn configureEditor(a: *App, o: *e.editor.Options, flags: Flags) void {
        o.host = e.editor.Host.from(Game, &a.game);
        o.scene_path = @import("scene_types.zig").scene_path;
        o.grid = level.T;
        if (flags.editor_shots) |dir| {
            editor_script = .{
                .dir = dir,
                .select = flags.editor_select,
                .floor = flags.editor_floor,
                .prefab = flags.editor_prefab,
                .capsule = flags.editor_capsule,
                .sub_scene = flags.editor_subscene,
                .sub_focus = flags.editor_subfocus,
            };
            o.script = editor_script.hook();
        }
        if (flags.editor_shadow_check) o.script = editor_shadow_check.hook();
    }
};

var editor_script: @import("editor_script.zig").Script = undefined;
var editor_shadow_check: @import("editor_shadow_check.zig").Check = .{};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(App, init, .{
        .name = "courier",
        .graph = "render.zon",
        .files = @import("game_files").files,
    });
}
