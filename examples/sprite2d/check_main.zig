//! The checks of sprite2d: the rendered check (`--check`, `zig build test-sprite2d`), the rendered check of the
//! view policy (`--check --view=<case>`, the same step, see `view_check.zig`) and the editor check of the context
//! preview (`--editor`, `zig build test-sprite2d-editor`, see `editor_check.zig`). The game is `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const check = @import("check.zig");
const editor_check = @import("editor_check.zig");
const Scenes = @import("Scenes.zig");
const view_check = @import("view_check.zig");

const Game = struct {
    frame: u32,
    scenes: Scenes,
    check: check.Check,
    in_editor: bool,
    editor_context: editor_check.Check,
    gpa: std.mem.Allocator,
    view: ?view_check.Case,

    pub const Flags = struct {
        check: bool = false,
        view: ?view_check.Case = null,
    };

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        cfg.title = "sprite2d";
        cfg.lockstep = true;
        cfg.shot_size = .{ .w = 1600, .h = 900 };
        if (flags.view) |c| {
            const w = view_check.want(c).window;
            cfg.width = w.w;
            cfg.height = w.h;
            cfg.high_dpi = false;
            cfg.shot_size = w;
        }
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .frame = 0, .scenes = Scenes.init(.{ .link = &o.ctx.run.link }), .check = .{}, .in_editor = o.ctx.mode == .editor, .editor_context = .{}, .gpa = o.gpa, .view = o.flags.view };
        if (o.flags.view) |c| o.ctx.gfx.view_policy = view_check.want(c).policy;
        if (g.in_editor) {
            const bytes = o.ctx.source.read(o.gpa, Scenes.editor_scene) orelse {
                log.err("sprite2d-check: cannot read {s}\n", .{Scenes.editor_scene});
                std.process.exit(1);
            };
            defer o.gpa.free(bytes);
            g.editorReload(bytes);
        } else if (!o.flags.check) {
            log.err("sprite2d-check: needs --check or --editor\n", .{});
            std.process.exit(2);
        }
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.scenes.deinit();
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, _: *e.app.Ctx, dt: f32) void {
        g.scenes.tick(dt);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        defer g.frame += 1;
        if (g.in_editor) return g.scenes.record(gx);
        if (g.view) |c| {
            if (view_check.drive(gx, c, g.frame)) |code| ctx.quit(code);
            return;
        }
        if (g.check.drive(gx, &g.scenes, g.frame)) |code| {
            ctx.quit(code);
            return;
        }
        g.scenes.record(gx);
    }

    pub fn configureEditor(o: *e.editor.Options, _: Flags) void {
        o.scene_path = Scenes.editor_scene;
        o.script = .from_game;
    }

    pub fn editorScript(g: *Game) ?e.editor.ScriptHook {
        return g.editor_context.hook();
    }

    pub fn editorWorld(g: *Game) *e.ecs.World {
        return g.scenes.world();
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
        .name = "sprite2d",
        .graph = "sprite2d.zon",
        .files = @import("game_files").files,
        .audio = false,
        .width = 1600,
        .height = 900,
    });
}
