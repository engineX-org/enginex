//! skel2d: a jointed 2D character (`enginex.skel2d`) walking under a point light, with a normal map that turns
//! with its bones. The animation graph plays idle and walk by a speed and a wave of the right arm by a
//! second parameter.
//!
//!   zig build skel2d -- [--scene=hero|still|seam|plate_rest|plate_turned|plate_ref|plate_mirror]
//!                       [--shot=/abs/file.png] [--lockstep] [--offscreen]
//!
//! The rendered check of 2D skeletal animation is in `check_main.zig`:
//!   zig build test-skel2d-render                 (rendered check, `--check`, runs offscreen)
//!
//!   zig build skel2d -- --editor                 open the hero scene in the editor (Debug builds)
//!
//! Keys: hold D or Right to walk, W to wave, Esc quits.
const e = @import("enginex");
const Scenes = @import("Scenes.zig");
const std = @import("std");

const Scene = Scenes.Scene;

const Game = struct {
    pub const Flags = struct {
        scene: Scene = .hero,
        shot: ?[:0]const u8 = null,
    };

    flags: Flags,
    in_editor: bool,
    frame: u32,
    map: e.input.ActionMap(enum { quit, walk, wave }),
    scenes: Scenes,
    gpa: std.mem.Allocator,

    pub fn configure(cfg: *e.app.Config, _: Flags) void {
        cfg.title = "skel2d";
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .flags = o.flags, .in_editor = o.ctx.mode == .editor, .frame = 0, .map = .{}, .scenes = Scenes.init(.{ .link = &o.ctx.run.link }), .gpa = o.gpa };
        if (g.in_editor) {
            const bytes = o.ctx.source.read(o.gpa, Scenes.scene_path) orelse {
                e.log.err("skel2d: cannot read {s}\n", .{Scenes.scene_path});
                std.process.exit(1);
            };
            defer o.gpa.free(bytes);
            g.scenes.reload(bytes);
        }
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        g.map.bind(.walk, &.{ .{ .key = .D }, .{ .key = .RIGHT } });
        g.map.bind(.wave, &.{.{ .key = .W }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        const walking = g.flags.shot != null or g.map.pressed(.walk);
        g.scenes.setSpeed(if (walking) 1 else 0);
        g.scenes.setWave(if (g.map.pressed(.wave)) 1 else 0);
        g.scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, alpha: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.frame == 0 and !g.in_editor) g.scenes.setup(g.flags.scene);
        if (g.flags.shot) |p| {
            if (g.frame == 60) gx.requestScreenshot(p);
            if (g.frame == 66) ctx.quit(0);
        }
        g.scenes.record(gx, alpha);
    }

    pub fn configureEditor(o: *e.editor.Options, _: Flags) void {
        o.scene_path = Scenes.scene_path;
    }

    pub fn editorWorld(g: *Game) *e.ecs.World {
        return g.scenes.heroWorld();
    }

    pub fn editorScene(g: *Game) e.editor.SceneRefs {
        return g.scenes.refs();
    }

    pub fn editorReload(g: *Game, bytes: []const u8) void {
        const copy = e.fileio.alloc.dupeSentinel(u8, bytes, 0) catch @panic("oom");
        defer e.fileio.alloc.free(copy);
        g.scenes.reload(copy);
    }

    pub fn editorFiles(g: *Game) *e.scene.Source {
        return &g.scenes.edited.first;
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, .{
        .name = "skel2d",
        .graph = "skel2d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
