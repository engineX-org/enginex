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

var ctx: Ctx = undefined;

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
    var cit = w.query(.{ e.camera.Camera2D, comps.Transform2D }).chunks();
    while (cit.next()) |ch| for (ch.slice(e.camera.Camera2D), ch.slice(comps.Transform2D)) |c2, t| {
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

fn init(p: *anyopaque) void {
    const c: *Ctx = @ptrCast(@alignCast(p));
    applyPassOff();
    c.game.create();
    startDriver(c);
}

fn tick(p: *anyopaque, dt: f32, real_dt: f32) void {
    const c: *Ctx = @ptrCast(@alignCast(p));
    const g = c.game;
    if (g.quit_requested) {
        e.app.requestQuit(0);
        return;
    }
    if (g.reload_requested) {
        // get_tree().reload_current_scene(): rebuild everything, settings survive on disk.
        g.destroy();
        e.app.time_scale = 1.0;
        g.create();
        startDriver(c);
        return;
    }
    g.physicsTick(dt, real_dt);
    switch (c.driver) {
        .none => {},
        .autopilot => |*a| a.tick(g, dt),
        .mech => |*m| m.tick(g),
        .jump => |*j| j.tick(g),
        .editor_probe => {},
    }
    if (tick_hash_path != null) logTickHash(g);
}

fn render(p: *anyopaque, alpha: f32, _: f32) void {
    const c: *Ctx = @ptrCast(@alignCast(p));
    if (gfx.headless) return;
    c.game.render(alpha);
}

fn shutdown(_: *anyopaque) void {
    if (tick_hash_path) |path| {
        if (!e.fileio.writeFile(path, tick_hash_out.written())) std.debug.print("courier: cannot write {s}\n", .{path});
    }
}

// --------------------------------------------------------------------------- main

fn argValue(args: []const [:0]const u8, name: []const u8) ?[:0]const u8 {
    for (args) |a| {
        if (std.mem.startsWith(u8, a, "--") and std.mem.startsWith(u8, a[2..], name) and a.len > name.len + 2 and a[name.len + 2] == '=') {
            return a[name.len + 3 ..];
        }
    }
    return null;
}

fn hasFlag(args: []const [:0]const u8, name: []const u8) bool {
    for (args) |a| {
        if (std.mem.startsWith(u8, a, "--") and std.mem.eql(u8, a[2..], name)) return true;
    }
    return argValue(args, name) != null;
}

fn intArg(args: []const [:0]const u8, name: []const u8, default: u32) u32 {
    const v = argValue(args, name) orelse return default;
    return std.fmt.parseInt(u32, v, 10) catch {
        std.debug.print("courier: --{s} needs a number\n", .{name});
        std.process.exit(2);
    };
}

/// The art, audio and fonts are in `assets/` next to this file; the build says where. `--assets=<dir>` overrides.
fn findAssets(args: []const [:0]const u8) void {
    if (argValue(args, "assets")) |a| return e.fileio.setAssetRoot(a);
    if (e.fileio.useDefaultAssetRoot()) return;
    std.debug.print("courier: cannot find the assets (pass --assets=<dir>)\n", .{});
    std.process.exit(2);
}

var editor_script: @import("editor_script.zig").Script = undefined;

pub fn main(init_: std.process.Init) !void {
    const args = try init_.minimal.args.toSlice(init_.arena.allocator());
    // `--scene-fmt=<file>` rewrites a scene file in canonical form and exits.
    if (argValue(args, "scene-fmt")) |path| {
        scene_load.format(path) catch |err| {
            std.debug.print("courier: cannot format {s}: {s}\n", .{ path, @errorName(err) });
            std.process.exit(1);
        };
        std.process.exit(0);
    }
    // `--graph-fmt=<file>` rewrites a render graph in canonical form; `--graph-check=<file>` exits 1
    // when the file is not canonical (a saved graph reads back to the same bytes).
    for ([_][]const u8{ "graph-fmt", "graph-check" }) |flag| {
        if (argValue(args, flag)) |path| {
            const check = std.mem.eql(u8, flag, "graph-check");
            const code = e.rendergraph.host.formatFile(path, check);
            std.process.exit(code);
        }
    }
    findAssets(args);
    pass_off = argValue(args, "pass-off");
    if (hasFlag(args, "no-cull")) gfx.culling = false;
    const headless = hasFlag(args, "headless");
    if (argValue(args, "seed")) |sd| @import("game.zig").seed_override = std.fmt.parseInt(u64, sd, 10) catch null;
    var game: Game = undefined;
    ctx = .{ .game = &game };
    if (argValue(args, "tick-hash")) |path| {
        tick_hash_path = path;
        tick_hash_out = std.Io.Writer.Allocating.init(e.fileio.alloc);
    }
    if (hasFlag(args, "autopilot")) {
        ctx.proto = .{ .autopilot = .{ .opts = .{
            .sloppy = hasFlag(args, "sloppy"),
            .shots_dir = argValue(args, "shots"),
            .log_path = argValue(args, "log"),
        } } };
        ap_mod.shots_dir = argValue(args, "shots");
        if (ap_mod.shots_dir) |d| {
            var buf: [512]u8 = undefined;
            e.fileio.makeDir(std.fmt.bufPrintSentinel(&buf, "{s}", .{d}, 0) catch "");
        }
    }
    if (hasFlag(args, "editor-probe")) ctx.proto = .editor_probe;
    if (argValue(args, "probe")) |pr| {
        if (std.mem.eql(u8, pr, "mech_probe")) ctx.proto = .{ .mech = .{} } else if (std.mem.eql(u8, pr, "jump_probe")) ctx.proto = .{ .jump = .{} } else {
            std.debug.print("courier: unknown probe {s}\n", .{pr});
            std.process.exit(2);
        }
    }
    var bench: ?e.app.Bench = null;
    if (argValue(args, "bench")) |out_path| {
        if (!e.profiler.enabled) {
            std.debug.print("courier: --bench needs the profiler (build without -Dprofile=false)\n", .{});
            std.process.exit(2);
        }
        bench = .{
            .frames = intArg(args, "frames", 600),
            .warmup = intArg(args, "warmup", 60),
            .out_path = out_path,
        };
    }
    // --res=WxH asks for a window of exactly that many pixels (no high-DPI scaling), for benchmarks.
    var res_w: i32 = 1600;
    var res_h: i32 = 900;
    var res_given = false;
    if (argValue(args, "res")) |r| {
        var it = std.mem.splitScalar(u8, r, 'x');
        res_w = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        res_h = std.fmt.parseInt(i32, it.next() orelse "", 10) catch 0;
        if (res_w <= 0 or res_h <= 0) {
            std.debug.print("courier: --res needs WxH, such as --res=1600x900\n", .{});
            std.process.exit(2);
        }
        res_given = true;
    }
    // Lockstep screenshots are res x scale pixels (default 1600x900 at 2: 3200x1800) on any display.
    const lockstep = hasFlag(args, "lockstep");
    const shot_scale: i32 = if (hasFlag(args, "lowdpi")) 1 else @intCast(intArg(args, "scale", 2));
    const shot_size: ?[2]i32 = if (lockstep and argValue(args, "shots") != null and !headless)
        .{ res_w * shot_scale, res_h * shot_scale }
    else
        null;
    const app_game: e.app.Game = .{ .ctx = &ctx, .init = init, .tick = tick, .render = render, .shutdown = shutdown };
    const app_config: e.app.Config = .{
        .title = "Courier — Chapter I: The Seal of Veyra",
        .app_name = "CourierZig",
        .headless = headless,
        .offscreen = hasFlag(args, "offscreen"),
        .audio = !headless,
        .bench = bench,
        .lockstep = lockstep,
        .shot_size = shot_size,
        .width = res_w,
        .height = res_h,
        .high_dpi = !res_given and !hasFlag(args, "lowdpi"),
        .vsync = !hasFlag(args, "no-vsync"),
        .unthrottled = hasFlag(args, "unthrottled"),
        .report_startup = hasFlag(args, "report-startup"),
        .render_graph = .{
            .name = "render.zon",
            .embedded = @embedFile("render.zon"),
            .materials = &.{.{ .name = "materials/post.material", .text = @embedFile("materials/post.material") }},
            .path = argValue(args, "graph") orelse e.fileio.projectFile("/render.zon"),
        },
    };
    // `--editor` opens the scene editor around the game (Debug builds, or -Deditor=true).
    if (comptime e.build_options.editor) {
        if (hasFlag(args, "editor")) {
            std.process.exit(e.editor.run(app_game, app_config, .{
                .host = e.editor.Host.from(Game, &game),
                .scene_path = @import("scene_types.zig").scene_path,
                .source_dir = e.fileio.project_dir,
                .grid = level.T,
                .asset_exists = e.fileio.assetExists,
                .script = if (argValue(args, "editor-shots")) |dir| blk: {
                    editor_script = .{
                        .dir = dir,
                        .select = if (argValue(args, "editor-select")) |s| std.fmt.parseInt(u32, s, 10) catch null else null,
                        .floor = if (argValue(args, "editor-floor")) |s| std.fmt.parseInt(u32, s, 10) catch 1 else 1,
                        .prefab = argValue(args, "editor-prefab") orelse "prefabs/lantern.scene",
                        .capsule = if (argValue(args, "editor-capsule")) |s| std.fmt.parseInt(u32, s, 10) catch 5 else 5,
                        .sub_scene = argValue(args, "editor-subscene") orelse "scenes/mine.scene",
                        .sub_focus = if (argValue(args, "editor-subfocus")) |s| std.fmt.parseInt(u32, s, 10) catch 0 else 0,
                    };
                    break :blk editor_script.hook();
                } else null,
            }));
        }
    } else if (hasFlag(args, "editor")) {
        std.debug.print("courier: this build has no editor (build with -Deditor=true)\n", .{});
        std.process.exit(2);
    }
    std.process.exit(e.app.run(app_game, app_config));
}
