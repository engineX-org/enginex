//! hud: a HUD made of UI elements in `scenes/level.scene` (`enginex.ui`). A coin counter sits in the top left
//! corner, a title at the top, a hint at the bottom, and a framed pause menu in the middle while the game is
//! paused, with a button that resumes and one that quits. The crate turns and the coins count up in `.game`
//! systems, which a pause stops; the HUD's own systems are in `.ui`, which goes on.
//!
//!   zig build hud                          play
//!   zig build hud -- --editor              the scene in the editor (Debug builds)
//!
//! The rendered check is in `check_main.zig` (`zig build test-hud`), the tests of the game in `main_test.zig`.
//!
//! Keys: P pauses and goes on, Esc quits. In the pause menu the arrow keys or the mouse pick a button and Enter,
//! Space or a click presses it.
const e = @import("enginex");
const std = @import("std");

const ui = e.ui;
const Transform2D = e.transform.Transform2D;

/// Turns the entity at `speed` radians a second.
pub const Spin = struct {
    speed: f32 = 1.5,
};

/// The `Label` that shows the coins.
pub const CoinText = struct {};

/// The element shown while the game is paused.
pub const PauseMenu = struct {};

pub const Coins = struct {
    count: u32 = 0,
};

pub const Act = enum { pause, quit, up, down, accept };

pub const Game = struct {
    pub const components = .{ Spin, CoinText, PauseMenu };

    map: e.input.ActionMap(Act) = .{},
    pressed: e.ecs.Events(ui.Pressed).Cursor = .{},
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        ctx.world.insertResource(Coins{});
        ctx.world.addSystemIn(.update, .game, "hud.spin", spin);
        ctx.world.addSystemIn(.update, .game, "hud.count", count);
        ctx.world.addSystemIn(.update, .ui, "hud.show", show);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        if (g.map.justPressed(.pause)) togglePause(ctx.world);
        for (ctx.world.resource(e.ecs.Events(ui.Pressed)).?.read(&g.pressed)) |ev| {
            if (std.mem.eql(u8, ev.name, "resume")) togglePause(ctx.world);
            if (std.mem.eql(u8, ev.name, "quit")) ctx.quit(0);
        }
    }
};

pub fn togglePause(w: *e.ecs.World) void {
    if (w.time().paused) return w.unpause();
    w.pause(&.{.game});
    var it = w.query(.{ui.Button}).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(ui.Button)) |ent, b| {
            if (std.mem.eql(u8, b.name, "resume")) ui.Focus.of(w).set(ent);
        }
    }
}

fn spin(q: e.ecs.Query(.{ *Transform2D, Spin }), time: e.ecs.Res(e.ecs.Time)) void {
    var it = q.chunks();
    while (it.next()) |ch| {
        for (ch.slice(Transform2D), ch.slice(Spin)) |*t, s| t.rot += s.speed * time.get().dt;
    }
}

fn count(coins: e.ecs.ResMut(Coins), time: e.ecs.Res(e.ecs.Time)) void {
    coins.get().count = @intFromFloat(@floor(time.get().elapsed));
}

fn show(w: *e.ecs.World) void {
    const coins = w.resource(Coins).?.count;
    var labels = w.query(.{ ui.Label, CoinText }).chunks();
    while (labels.next()) |ch| {
        for (ch.entities()) |ent| ui.Label.print(w, ent, "Coins {d}", .{coins});
    }
    var banners = w.query(.{ *ui.UiNode, PauseMenu }).chunks();
    while (banners.next()) |ch| {
        for (ch.slice(ui.UiNode)) |*n| n.visible = w.time().paused;
    }
}

pub const options: e.app.Options = .{
    .name = "hud",
    .graph = "hud.zon",
    .files = @import("game_files").files,
    .audio = false,
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, options);
}

test {
    _ = @import("main_test.zig");
}
