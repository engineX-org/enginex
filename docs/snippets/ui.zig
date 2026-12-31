const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const ui = e.ui;

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .view = .{ .base = .{ .w = 1280, .h = 720 } }, .start_scene = \"scenes/hud.scene\" }" },
    .{ .path = "scenes/hud.scene", .bytes = @embedFile("ui_hud.scene") },
};

// ANCHOR: score
pub const ScoreText = struct {};

pub const Score = struct { points: u32 = 0 };

fn showScore(w: *ecs.World) void {
    const points = w.resource(Score).?.points;
    var it = w.query(.{ ui.Label, ScoreText }).chunks();
    while (it.next()) |ch| {
        for (ch.entities()) |label| ui.Label.print(w, label, "Score {d}", .{points});
    }
}

pub const Game = struct {
    pub const components = .{ScoreText};

    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        ctx.world.insertResource(Score{});
        ctx.world.addSystemIn(.update, .ui, "game.showScore", showScore);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .gpa = o.gpa };
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }
};
// ANCHOR_END: score

const graph =
    \\.{
    \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
    \\    .targets = .{.{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }},
    \\    .passes = .{
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "present", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .layers = .{"hud"} } } },
    \\    },
    \\}
;

test "ui: the score box sits 16 units in from the top right corner, its label shows the score while the game is paused, and a wider window moves the box with the corner" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "ui-doc", .files = &files, .assets = false, .audio = false });
    defer h.deinit();
    const gx = h.ctx.gfx;
    try std.testing.expect(gx.setupHeadless(.{ .name = "render.zon", .embedded = graph }));
    const box = h.ctx.scenes.first().?.find(1).?;
    const label = h.ctx.scenes.first().?.find(2).?;

    h.ctx.world.pause(&.{.game});
    h.ctx.world.resource(Score).?.points = 40;
    h.tick(1);
    gx.beginFrame();
    h.ctx.run.link.run(0);
    const layout = ui.Layout.of(h.ctx.world).?;
    const placed = layout.rect(box).?;
    try std.testing.expectEqual(e.math.Rect.r(1280 - 16 - 220, 16, 220, 56), placed);
    try std.testing.expectEqualStrings("Score 40", h.ctx.world.get(ui.Label, label).?.text);

    gx.setHeadlessSize(.{ .w = 1600, .h = 720 });
    gx.beginFrame();
    h.ctx.run.link.run(0);
    try std.testing.expectEqual(e.math.Rect.r(1600 - 16 - 220, 16, 220, 56), ui.Layout.of(h.ctx.world).?.rect(box).?);
}
