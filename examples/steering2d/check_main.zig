//! The check, the bench and the editor shots of steering2d. `zig build test-steering2d` runs `--check`;
//! `zig build steering-bench` runs `--bench-agents`; `zig build steering2d-check -- <flags>` runs one. The game is
//! `main.zig`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const check = @import("check.zig");
const game = @import("main.zig");

const EditorScript = struct {
    dir: []const u8 = "",

    fn hook(self: *EditorScript) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *EditorScript = @ptrCast(@alignCast(ctx.?));
        var buf: [600]u8 = undefined;
        switch (frame) {
            20 => {
                s.hideGraphPanel();
                s.focusWindow("Scene");
                s.select(5);
            },
            40 => s.report("play", s.doc().play()),
            80 => s.screenshot(std.mem.print(&buf, "{s}/editor_steering_selected_start.png", .{self.dir}) catch return),
            385 => s.screenshot(std.mem.print(&buf, "{s}/editor_steering_selected_crossing.png", .{self.dir}) catch return),
            395 => s.quit(0),
            else => {},
        }
    }
};

const Check = struct {
    pub const Flags = struct {
        check: bool = false,
        expect_state: ?[:0]const u8 = null,
        editor_shots: ?[:0]const u8 = null,
        bench_agents: ?u32 = null,
        range: f32 = 100,
    };

    inner: *game.Game,
    checking: bool,
    state: check.Check,
    editor_script: EditorScript,
    gpa: std.mem.Allocator,

    pub fn tool(ctx: *e.app.Ctx, flags: Flags) ?u8 {
        const n = flags.bench_agents orelse return null;
        check.bench(n, ctx.flags.workers, flags.range) catch |err| {
            log.err("steering2d: bench failed: {s}\n", .{@errorName(err)});
            return 1;
        };
        return 0;
    }

    pub fn configure(cfg: *e.app.Config, flags: Flags) void {
        game.Game.configure(cfg, .{});
        cfg.lockstep = cfg.lockstep or flags.check;
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx, flags: Flags }) !*Check {
        const g = try o.gpa.create(Check);
        errdefer o.gpa.destroy(g);
        g.gpa = o.gpa;
        g.checking = o.flags.check;
        g.state = .{};
        g.editor_script = .{ .dir = o.flags.editor_shots orelse "" };
        g.state.expect(o.flags.expect_state);
        g.inner = try game.Game.create(.{ .gpa = o.gpa, .ctx = o.ctx, .flags = .{} });
        return g;
    }

    pub fn destroy(g: *Check) void {
        game.Game.destroy(g.inner);
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Check, ctx: *e.app.Ctx, dt: f32) void {
        g.inner.map.update(ctx.input);
        g.inner.step(dt);
        if (g.checking) g.state.tick(g.inner);
    }

    pub fn render(g: *Check, ctx: *e.app.Ctx, alpha: f32) void {
        game.Game.render(g.inner, ctx, alpha);
    }

    pub fn configureEditor(o: *e.editor.Options, flags: Flags) void {
        game.Game.configureEditor(o, .{});
        if (flags.editor_shots != null) o.script = .from_game;
    }

    pub fn editorScript(g: *Check) ?e.editor.ScriptHook {
        return g.editor_script.hook();
    }

    pub fn editorWorld(g: *Check) *e.ecs.World {
        return game.Game.editorWorld(g.inner);
    }

    pub fn editorScene(g: *Check) e.editor.SceneRefs {
        return game.Game.editorScene(g.inner);
    }

    pub fn editorReload(g: *Check, bytes: []const u8) void {
        game.Game.editorReload(g.inner, bytes);
    }

    pub fn editorFiles(g: *Check) *e.scene.Source {
        return game.Game.editorFiles(g.inner);
    }
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Check, init, game.options);
}
