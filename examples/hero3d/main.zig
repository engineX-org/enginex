//! hero3d: a small playable 3D game on the engine. A skinned hero (a Jolt character) runs, jumps, dashes and
//! swings a sword; a wolf patrols, chases and bites; floating crystals are collected through physics sensors;
//! props have colliders made from their models; the orbit camera keeps out of walls. The level is
//! `hero3d.scene` with prefabs in `prefabs/`, so it is data.
//!
//!   zig build hero3d -- [--assets=<folder>] [--res=1600x900] [--scale=1] [--view=orbit|fp] [--graph=<file>]
//!   zig build hero3d -- --editor [--debug-draw]          (the scene editor on hero3d.scene; --debug-draw shows the wolf's route and ranges in the Scene view)
//!   zig build hero3d -- --editor --editor-nav-check     (window and GPU: Bake navigation in the editor, sent to zig-out/nav_bake, writes the bytes of the committed hero3d.navmesh; the Scene view shows the mesh and the wolf's path, the Game view neither; `--editor-nav-shots=<dir>` keeps the pictures)
//!   zig build hero3d -- --editor --editor-preview-check (window and GPU: with Preview on, the Scene view shows the picture of the picked camera, which for the orbit camera is the Game view's picture; `--editor-preview-shots=<dir>` keeps the pictures)
//!   zig build hero3d-nav-bake                            (bakes the level to assets/3d/hero3d.navmesh; `--headless --nav-bake[=<file>]` does the same)
//!   zig build hero3d -- --headless --autopilot --seed=1 [--ticks=1800] [--workers=N]   (prints a trace)
//!   zig build hero3d -- --headless --autopilot --seed=1 --tick-hash=file   (the file gets a line of subsystem hashes per tick)
//!   zig build -Doptimize=ReleaseFast hero3d -- --bench=out.json --frames=600
//!
//! Keys: WASD / left stick move, Space / A jump (coyote time, jump buffer), Shift / B dash, left mouse / X
//! attack, mouse / right stick look, wheel zoom, F / Y first person, Tab mouse capture, G debug views,
//! F3 profiler, Esc quit.
//! The effect and scale benchmarks are in `checks/3d` (`zig build bench-checks3d -Dcheck=<name>`).
//! The assets are in `assets/` next to this file. `--assets=<folder>` points at another folder.
const autopilot = @import("autopilot.zig");
const e = @import("enginex");
const game = @import("game.zig");
const std = @import("std");

const ecs = e.ecs;
const gfx = e.gfx;
const editor_nav_check = @import("editor_nav_check.zig");
const editor_preview_check = @import("editor_preview_check.zig");
const shadow_bias_check = @import("shadow_bias_check.zig");
const prof = e.profiler;
const m = e.math;
const render3d = e.render3d;
const tr = e.transform;
const text = e.text;
const c3 = e.camera3d;
const Vec3 = e.math3d.Vec3;

fn debugShapes(world: *ecs.World) void {
    const d = e.debug.of(world);
    const lift = Vec3.v(0, 0.05, 0);
    var wolves = world.query(.{ game.Wolf, tr.Transform3D }).chunks();
    while (wolves.next()) |ch| {
        for (ch.slice(game.Wolf), ch.slice(tr.Transform3D)) |wf, t| {
            const route = [3]Vec3{ wf.route[0].add(lift), wf.route[1].add(lift), wf.route[2].add(lift) };
            d.polyline(.{ .pts = &route, .closed = true, .s = .{ .color = m.Color.hex("ffa630") } });
            for (route) |p| d.cross(p, 0.5, .{ .color = m.Color.hex("ffa630"), .depth_test = false });
            d.circle(t.pos.add(lift), Vec3.up, wf.sight, .{ .color = m.Color.hex("ffe14d") });
            d.circle(t.pos.add(lift), Vec3.up, wf.lose, .{ .color = m.Color.hex("ff5a4d") });
            d.arrow(t.pos.add(Vec3.v(0, 1, 0)), t.pos.add(Vec3.v(-m.det.sin(wf.heading), 1, -m.det.cos(wf.heading))), .{ .color = m.Color.hex("ffffff"), .depth_test = false });
        }
    }
    var crystals = world.query(.{ game.Crystal, tr.Transform3D }).chunks();
    while (crystals.next()) |ch| {
        for (ch.slice(tr.Transform3D)) |t| d.sphere(t.pos, 0.45, .{ .color = m.Color.hex("4de1ff") });
    }
}

const Act = enum { fwd, back, left, right, jump, dash, attack, cam, debug, mouse, quit };

fn needWindow(headless: bool, name: []const u8) void {
    if (!headless) return;
    e.log.err("hero3d: --{s} needs a window\n", .{name});
    std.process.exit(2);
}

fn useAssets(ctx: *e.app.Ctx) void {
    const files = &ctx.assets.files;
    if (ctx.flags.assets) |dir| {
        files.setRoot(dir);
    } else if (!files.useDefaultRoot()) {
        e.log.err("hero3d: cannot find the assets (run from the repository root or pass --assets=<dir>)\n", .{});
        std.process.exit(2);
    }
    if (!files.has("hero.glb") or !files.has("fonts/Cormorant.ttf")) {
        e.log.err("hero3d: the asset folder needs hero.glb and fonts/Cormorant.ttf\n", .{});
        std.process.exit(2);
    }
}

const Game = struct {
    pub const Flags = struct {
        nav_bake: ?[:0]const u8 = null,

        autopilot: bool = false,
        seed: u32 = 1,
        ticks: ?u32 = null,
        trace: bool = false,
        tick_hash: ?[:0]const u8 = null,

        view: enum { orbit, fp } = .orbit,
        debug_draw: bool = false,

        shadow_bias_check: bool = false,
        sun_atlas: u32 = 4096,

        editor_nav_check: bool = false,
        editor_nav_shots: ?[:0]const u8 = null,
        editor_preview_check: bool = false,
        editor_preview_shots: ?[:0]const u8 = null,
        editor_shots: ?[:0]const u8 = null,
        editor_select: u32 = 9,
        editor_light: u32 = 25,
        editor_context: ?[:0]const u8 = null,
    };

    gpa: std.mem.Allocator,
    registry: e.scene.Registry,
    layers: game.L.Matrix,
    sim: *game.Sim = undefined,
    map: e.input.ActionMap(Act) = .{},
    in_editor: bool = false,
    sim_workers: ?u32 = null,
    link: ?*e.ecs.RunLink = null,
    sim_text: ?[:0]u8 = null,
    // zlinter-disable-next-line example_scene_source - backlog 143: hero3d builds its own scene sources in each `Sim`, and the editor's slot outlives them
    editor_files: e.scene.LayeredSource = .{ .first = e.scene.Source.none, .second = e.scene.Source.none },
    ap: ?autopilot.Autopilot = null,
    font: text.FontVar,
    mouse_captured: bool = false,
    prev_mouse_attack: bool = false,
    tick_count: u32 = 0,
    frames: u32 = 0,
    shadow_bias_checker: ?shadow_bias_check.Check = null,
    scene_override: ?[:0]const u8 = null,
    start_fp: bool = false,
    opt_ticks: u32 = 0,
    show_trace: bool = false,
    opt_debug_draw: bool = false,
    editor_nav: editor_nav_check.Check = .{},
    editor_preview: ?editor_preview_check.Check = null,
    trace_buf: std.Io.Writer.Allocating,
    tick_hash_path: ?[:0]const u8 = null,
    tick_hash_buf: std.Io.Writer.Allocating,

    pub fn tool(ctx: *e.app.Ctx, f: Flags) ?u8 {
        if (ctx.flags.scene_fmt orelse ctx.flags.scene_check) |path| {
            game.format(e.fileio.alloc, path, ctx.flags.scene_check != null) catch |err| {
                if (err == error.NotCanonical) {
                    e.log.err("{s}: not in canonical form (run --scene-fmt={s})\n", .{ path, path });
                } else {
                    e.log.err("hero3d: cannot format {s}: {s}\n", .{ path, @errorName(err) });
                }
                return 1;
            };
            return 0;
        }
        const bake = f.nav_bake orelse return null;
        useAssets(ctx);
        ctx.gfx.headless = true;
        return @import("nav_check.zig").bake(e.fileio.alloc, ctx.assets, if (bake.len == 0) null else bake);
    }

    pub fn wantsShots(f: Flags) bool {
        return f.shadow_bias_check;
    }

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "hero3d";
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const ctx = o.ctx;
        const f = o.flags;
        const g = try o.gpa.create(Game);
        errdefer o.gpa.destroy(g);
        const headless = ctx.flags.headless;
        useAssets(ctx);
        g.* = .{
            .gpa = o.gpa,
            .registry = game.initRegistry(),
            .layers = try ctx.project.collisionMatrix(game.Layer),
            .font = .{ .font = ctx.assets.fonts.loadUpTo("fonts/Cormorant.ttf", 126) },
            .trace_buf = std.Io.Writer.Allocating.init(e.fileio.alloc),
            .tick_hash_buf = std.Io.Writer.Allocating.init(e.fileio.alloc),
        };
        g.opt_debug_draw = f.debug_draw;
        if (f.shadow_bias_check) {
            needWindow(headless, "shadow-bias-check");
            g.shadow_bias_checker = .{ .sun_atlas = f.sun_atlas };
            g.scene_override = shadow_bias_check.scene_text;
        }
        g.start_fp = f.view == .fp;
        if (f.autopilot) {
            g.ap = autopilot.Autopilot.init(f.seed);
            g.opt_ticks = f.ticks orelse 0;
            if (headless and g.opt_ticks == 0) g.opt_ticks = 1800;
            if (f.trace or headless) g.show_trace = true;
        }

        g.in_editor = ctx.mode == .editor;
        g.sim_workers = ctx.flags.workers;
        g.link = &ctx.run.link;
        g.sim = try game.Sim.create(e.fileio.alloc, .{ .registry = &g.registry, .workers = ctx.flags.workers, .link = g.link, .scene_text = g.scene_override, .editor = g.in_editor, .files = g.editor_files.source(), .layers = g.layers });
        if (g.ap != null and g.show_trace) g.ap.?.trace = &g.trace_buf.writer;
        if (g.ap != null) if (f.tick_hash) |path| {
            g.tick_hash_path = path;
            g.ap.?.tick_log = &g.tick_hash_buf.writer;
            g.ap.?.full_state = true;
        };
        if (f.editor_nav_shots) |dir| g.editor_nav.dir = dir;
        if (f.editor_preview_check) g.editor_preview = .{ .dir = f.editor_preview_shots orelse "zig-out" };
        if (headless) {
            g.sim.world.update(0);
            c3.snap(&g.sim.world);
        }
        if (!headless) ctx.gfx.addToGraph(.taa) catch |err| e.log.warn("hero3d: no temporal antialiasing: {s}\n", .{@errorName(err)});
        g.bindControls(ctx);
        return g;
    }

    pub fn destroy(g: *Game) void {
        if (g.show_trace) e.log.out("{s}", .{g.trace_buf.written()});
        if (g.tick_hash_path) |path| {
            if (!e.fileio.writeFile(path, g.tick_hash_buf.written())) e.log.err("hero3d: cannot write {s}\n", .{path});
        }
        g.trace_buf.deinit();
        g.tick_hash_buf.deinit();
        g.gpa.destroy(g);
    }

    fn bindControls(g: *Game, ctx: *e.app.Ctx) void {
        const map = &g.map;
        map.bind(.fwd, &.{ .{ .key = .W }, .{ .key = .UP }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        map.bind(.back, &.{ .{ .key = .S }, .{ .key = .DOWN }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        map.bind(.left, &.{ .{ .key = .A }, .{ .key = .LEFT }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        map.bind(.right, &.{ .{ .key = .D }, .{ .key = .RIGHT }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        map.bind(.dash, &.{ .{ .key = .LEFT_SHIFT }, .{ .key = .RIGHT_SHIFT }, .{ .button = .b } });
        map.bind(.attack, &.{ .{ .key = .J }, .{ .button = .x } });
        map.bind(.cam, &.{ .{ .key = .F }, .{ .button = .y } });
        map.bind(.debug, &.{.{ .key = .G }});
        map.bind(.mouse, &.{.{ .key = .TAB }});
        map.bind(.quit, &.{.{ .key = .ESCAPE }});
        if (g.start_fp) g.sim.setFirstPerson(.{ .on = true });
        if (!ctx.gfx.headless and g.ap == null and !g.in_editor) g.setMouse(.{ .run = ctx.run, .on = true });
    }

    fn setMouse(g: *Game, o: struct { run: *e.app.Run, on: bool }) void {
        g.mouse_captured = o.on;
        o.run.lockMouse(o.on);
    }

    fn readControls(g: *Game, in: *const e.input.State) void {
        const sim = g.sim;
        const ctl = sim.controls();
        ctl.* = .{};
        const look = in.look(0.0 + 1.0 / 60.0);
        if (sim.firstPerson()) {
            sim.world.get(c3.FirstPerson, sim.fp_cam).?.look(.{ .x = look.x, .y = -look.y });
        } else {
            const orbit = sim.world.get(c3.ThirdPersonOrbit, sim.orbit_cam).?;
            orbit.look(look);
            orbit.zoom(-in.mouseScroll() * 0.4);
        }
        const mouse_attack = in.mouseDown(0) and g.mouse_captured;
        ctl.move = game.moveFrom(sim.camYaw(), g.map.axis(.left, .right), g.map.axis(.back, .fwd));
        ctl.jump_pressed = g.map.justPressed(.jump);
        ctl.jump_held = g.map.pressed(.jump);
        ctl.dash_pressed = g.map.justPressed(.dash);
        ctl.attack_pressed = g.map.justPressed(.attack) or (mouse_attack and !g.prev_mouse_attack);
        g.prev_mouse_attack = mouse_attack;
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        const gx = ctx.gfx;
        const sim = g.sim;
        g.tick_count += 1;
        if (g.in_editor and !sim.playable()) return;
        if (g.map.justPressed(.quit)) ctx.quit(0);
        if (g.map.justPressed(.cam)) sim.setFirstPerson(.{ .on = !sim.firstPerson() });
        if (g.map.justPressed(.mouse) and !gx.headless) g.setMouse(.{ .run = ctx.run, .on = !g.mouse_captured });
        if (g.map.justPressed(.debug)) {
            const n = @typeInfo(render3d.render.Debug).@"enum".field_names.len;
            gx.r3d.settings.debug = @fromBackingInt(@intCast((@backingInt(gx.r3d.settings.debug) + 1) % n));
        }
        if (g.ap) |*a| {
            a.step(sim);
        } else if (g.shadow_bias_checker == null) g.readControls(ctx.input);
        sim.tick(dt);
        if (g.ap) |*a| {
            a.after(sim);
            if (g.opt_ticks != 0 and a.ticks >= g.opt_ticks) {
                e.log.out("hero3d: autopilot done ticks={d} crystals={d}/{d} deaths={d} hash=0x{x:0>16}\n", .{ a.ticks, sim.heroState().crystals, sim.stats().crystals_total, sim.heroState().deaths, a.digest() });
                ctx.quit(0);
            }
        }
    }

    fn drawHud(g: *Game, gx: *gfx.Gfx, cv: *gfx.Canvas) void {
        const sim = g.sim;
        if (!sim.playable()) return;
        const st = sim.stats();
        const h = sim.heroState();
        var buf: [96]u8 = undefined;
        const big: text.Style = .{ .font = &g.font, .size = 34, .color = m.Color.hex("f2efe6"), .outline_size = 5, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        const small: text.Style = .{ .font = &g.font, .size = 22, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        const l1 = std.mem.print(&buf, "Crystals {d} / {d}", .{ h.crystals, st.crystals_total }) catch "";
        _ = text.drawLine(cv, big, m.v2(24, 16), l1, null);
        var i: u8 = 0;
        while (i < h.max_hp) : (i += 1) {
            const col = if (i < h.hp) m.Color.hex("e4604a") else m.Color.rgba(0.2, 0.1, 0.1, 0.7);
            cv.rect(m.Rect.r(26 + @as(f32, @floatFromInt(i)) * 26, 62, 20, 20), col);
        }
        if (h.crystals == st.crystals_total and st.crystals_total > 0) _ = text.drawLine(cv, big, m.v2(24, 92), "All crystals found", null);
        _ = text.drawLine(cv, small, m.v2(24, gx.frame.canvas.y - 34), "WASD move  Space jump  Shift dash  click attack  F first person", null);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        g.frames += 1;
        if (g.opt_debug_draw and !g.in_editor) debugShapes(&g.sim.world);
        if (prof.enabled) {
            const s = gx.r3d.stats;
            prof.counter("render3d.draws", s.draws);
            prof.counter("render3d.instances", s.instances);
            prof.counter("render3d.visible", s.visible);
            prof.counter("render3d.lights", s.lights);
            prof.counter("render3d.shadow_draws", s.shadow_draws);
            prof.counter("render3d.point_lights", s.point_lights);
            prof.counter("render3d.point_faces", s.point_faces);
            prof.counter("render3d.point_draws", s.point_draws);
            prof.counter("render3d.range_culled", s.range_culled);
            prof.counter("render3d.faded", s.faded);
            prof.counter("render3d.triangles", s.triangles);
            prof.counter("render3d.shadow_triangles", s.shadow_triangles);
            prof.counter("render3d.skin_meshes", s.skin_meshes);
            prof.counter("render3d.skin_vertices", s.skin_vertices);
            prof.counter("render3d.skin_shared", s.skin_shared);
            prof.counter("render3d.occlusion_culled", s.occlusion_culled);
            prof.counter("render3d.occluder_triangles", s.occluder_triangles);
        }
        if (!gx.headless) g.drawHud(gx, gx.layer("hud"));
        if (g.shadow_bias_checker) |*hc| if (hc.step(gx, g.sim, g.frames, g.tick_count)) |code| ctx.quit(code);
    }

    pub fn configureEditor(o: *e.editor.Options, f: Flags) void {
        o.scene_path = "hero3d.scene";
        o.new_entity_components = &.{"Transform3D"};
        o.grid = 1;
        o.script = if (f.editor_nav_check or f.editor_preview_check) .from_game else .none;
        o.script3 = if (f.editor_shots) |dir| .{
            .dir = dir,
            .select = f.editor_select,
            .light = f.editor_light,
            .context_file = f.editor_context,
        } else null;
    }

    pub fn editorScript(g: *Game) ?e.editor.ScriptHook {
        if (g.editor_preview) |*check| return check.hook();
        return g.editor_nav.hook();
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.sim.world;
    }

    pub fn editorScene(g: *Game) e.editor.SceneRefs {
        return .{ .prefabs = &g.sim.prefabs, .loaded = &g.sim.loaded };
    }

    pub fn editorReload(g: *Game, bytes: []const u8) void {
        const scene_copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        g.sim.destroy(e.fileio.alloc);
        g.sim = game.Sim.create(e.fileio.alloc, .{ .registry = &g.registry, .workers = g.sim_workers, .link = g.link, .scene_text = scene_copy, .editor = true, .files = g.editor_files.source(), .layers = g.layers }) catch |err| {
            e.log.err("hero3d: the editor handed over a scene that does not load: {s}\n", .{@errorName(err)});
            @panic("scene");
        };
        if (g.sim_text) |old| e.fileio.alloc.free(old);
        g.sim_text = scene_copy;
    }

    pub fn editorCollisions(g: *Game, rows: []const e.project.Collision) void {
        const file: e.project.Project = .{ .collisions = rows };
        g.layers = file.collisionMatrix(game.Layer) catch return;
    }

    pub fn editorFiles(g: *Game) *e.scene.Source {
        return &g.editor_files.first;
    }

    pub fn editorOverlay(g: *Game, world: *ecs.World) void {
        if (g.opt_debug_draw) debugShapes(world);
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "hero3d",
        .graph = "hero3d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .loading_frame = true,
        .high_dpi = false,
        .shot_scale = 1,
    });
}
