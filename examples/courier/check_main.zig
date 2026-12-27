//! Courier's checks: the autopilot, the probes, the editor probe and shots, the benches and the tick hash.
//! `zig build test` and the `test-courier-*` steps run them; `zig build courier-check -- <flags>` runs one. The game
//! is `main.zig`: this program runs it and drives it.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const ap_mod = @import("autopilot.zig");
const game_main = @import("main.zig");
const gfx = e.gfx;

const Game = @import("game.zig").Game;
const GameApp = game_main.App;

const Driver = union(enum) {
    none,
    autopilot: ap_mod.Autopilot,
    mech: ap_mod.MechProbe,
    jump: ap_mod.JumpProbe,
    /// `--editor-probe`: checks the scene editor's document on Courier's scene, then quits.
    editor_probe,
};

const Script = union(enum) {
    none,
    shots: @import("editor_script.zig").Script,
    shadow: @import("editor_shadow_check.zig").Check,
};

const Ctx = struct {
    game: *Game,
    driver: Driver = .none,
    proto: Driver = .none,
};

/// `--tick-hash=<file>`: one line per tick with a hash per subsystem (`tick hero world bodies camera rng`
/// and the sum), to find the first tick and subsystem at which two machines differ.
const TickHash = struct {
    path: [:0]const u8,
    out: std.Io.Writer.Allocating,
    n: u32 = 0,

    fn record(th: *TickHash, g: *Game) void {
        const comps = @import("components.zig");
        const StateHash = e.math.det.StateHash;
        const w = &g.world;
        var hero: StateHash = .{};
        const hr = g.hero();
        inline for (@typeInfo(@TypeOf(hr.h.*)).@"struct".field_names) |fname| {
            if (comptime std.mem.eql(u8, fname, "swing_hits")) {
                hero.update(hr.h.swing_hits.liveEnemies().len);
                for (hr.h.swing_hits.liveEnemies()) |id| hero.update(id);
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
        th.n += 1;
        th.out.writer.print("{d} {x:0>16} {x:0>16} {x:0>16} {x:0>16} {x:0>16}\n", .{ th.n, parts[0], parts[1], parts[2], parts[3], parts[4] }) catch |err| @panic(@errorName(err));
    }
};

fn startDriver(c: *Ctx) void {
    c.driver = c.proto;
    switch (c.driver) {
        .none => {},
        .autopilot => c.game.autopilot_on = true,
        .mech => |*p| p.start(c.game),
        .jump => |*p| p.start(c.game),
        .editor_probe => {
            if (comptime e.build_options.editor) {
                var probe: @import("EditorProbe.zig") = .{};
                c.game.session.ctx.run.requestQuit(probe.run(c.game));
            } else {
                log.err("courier: this build has no editor\n", .{});
                c.game.session.ctx.run.requestQuit(2);
            }
        },
    }
}

/// `--pass-off=a,b`: render graph passes to switch off (their targets are still cleared).
fn applyPassOff(gx: *gfx.Gfx, pass_off: ?[]const u8) void {
    const list = pass_off orelse return;
    const h = gx.graphHost() orelse return;
    var it = std.mem.tokenizeScalar(u8, list, ',');
    while (it.next()) |name| {
        for (h.parsed.graph.passes, 0..) |ps, i| {
            if (std.mem.eql(u8, ps.name, name) and !h.setEnabled(.{ .pass = i, .on = false })) log.err("courier: cannot switch off pass {s}\n", .{name});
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
        editor_floor: ?u32 = null,
        editor_prefab: [:0]const u8 = "prefabs/lantern.scene",
        editor_capsule: ?u32 = null,
        editor_subscene: [:0]const u8 = "scenes/mine.scene",
        editor_subfocus: u32 = 0,
        editor_shadow_check: bool = false,
    };

    inner: *GameApp,
    c: Ctx,
    gpa: std.mem.Allocator,
    tick_hash: ?TickHash,
    script: Script,

    pub fn tool(ctx: *e.app.Ctx, _: Flags) ?u8 {
        return GameApp.tool(ctx);
    }

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        GameApp.configure(cfg);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*App {
        const ctx = o.ctx;
        const flags = o.flags;
        const a = try o.gpa.create(App);
        errdefer o.gpa.destroy(a);
        a.gpa = o.gpa;
        a.c = .{ .game = undefined };
        a.tick_hash = null;
        a.script = .none;
        if (flags.no_cull) ctx.gfx.culling = false;
        if (flags.tick_hash) |path| a.tick_hash = .{ .path = path, .out = std.Io.Writer.Allocating.init(e.fileio.alloc) };
        if (flags.autopilot != null) {
            a.c.proto = .{ .autopilot = .{ .opts = .{
                .sloppy = flags.sloppy,
                .shots_dir = ctx.flags.shots,
                .log_path = flags.log,
            } } };
        }
        if (flags.editor_shots) |dir| {
            a.script = .{ .shots = .{
                .dir = dir,
                .select = flags.editor_select,
                .floor = flags.editor_floor,
                .prefab = flags.editor_prefab,
                .capsule = flags.editor_capsule,
                .sub_scene = flags.editor_subscene,
                .sub_focus = flags.editor_subfocus,
            } };
        }
        if (flags.editor_shadow_check) a.script = .{ .shadow = .{} };
        if (flags.editor_probe) a.c.proto = .editor_probe;
        if (flags.probe) |pr| {
            if (std.mem.eql(u8, pr, "mech_probe")) a.c.proto = .{ .mech = .{} } else if (std.mem.eql(u8, pr, "jump_probe")) a.c.proto = .{ .jump = .{} } else {
                log.err("courier: unknown probe {s}\n", .{pr});
                std.process.exit(2);
            }
        }
        applyPassOff(ctx.gfx, flags.pass_off);
        const scripted_seed: ?u64 = if (a.script == .none) null else 1;
        a.inner = try GameApp.create(.{ .gpa = o.gpa, .ctx = ctx, .seed = flags.seed orelse scripted_seed });
        a.c.game = &a.inner.game;
        startDriver(&a.c);
        return a;
    }

    pub fn tick(a: *App, ctx: *e.app.Ctx, dt: f32) void {
        const c = &a.c;
        const g = c.game;
        if (g.quit_requested) {
            GameApp.tick(a.inner, ctx, dt);
            return;
        }
        if (g.reload_requested) {
            GameApp.tick(a.inner, ctx, dt);
            startDriver(c);
            return;
        }
        GameApp.tick(a.inner, ctx, dt);
        switch (c.driver) {
            .none => {},
            .autopilot => |*ap| ap.tick(g, dt),
            .mech => |*mp| mp.tick(g),
            .jump => |*j| j.tick(g),
            .editor_probe => {},
        }
        if (a.tick_hash) |*th| th.record(g);
    }

    pub fn render(a: *App, ctx: *e.app.Ctx, alpha: f32) void {
        GameApp.render(a.inner, ctx, alpha);
    }

    pub fn destroy(a: *App) void {
        if (a.tick_hash) |*th| {
            if (!e.fileio.writeFile(th.path, th.out.written())) log.err("courier: cannot write {s}\n", .{th.path});
            th.out.deinit();
        }
        GameApp.destroy(a.inner);
        a.gpa.destroy(a);
    }

    pub fn editorHost(a: *App) e.editor.Host {
        return GameApp.editorHost(a.inner);
    }

    pub fn configureEditor(o: *e.editor.Options, flags: Flags) void {
        GameApp.configureEditor(o);
        if (flags.editor_shots != null or flags.editor_shadow_check) o.script = .from_game;
    }

    pub fn editorScript(a: *App) ?e.editor.ScriptHook {
        return switch (a.script) {
            .none => null,
            .shots => |*s| s.hook(),
            .shadow => |*s| s.hook(),
        };
    }
};

pub fn main(init: std.process.Init) !void {
    e.app.runGame(App, init, game_main.options);
}
