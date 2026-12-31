//! The tests of hud. `zig build test` runs them: each starts the game headless through `e.app.Harness` on
//! `scenes/level.scene`.
const e = @import("enginex");
const game = @import("main.zig");
const std = @import("std");

const m = e.math;
const ui = e.ui;
const alloc = std.testing.allocator;

fn entity(h: *e.app.Harness(game.Game), id: u32) e.ecs.Entity {
    return h.ctx.scenes.first().?.find(id).?;
}

fn gameFile(path: []const u8) [:0]const u8 {
    for (game.options.files) |f| if (std.mem.eql(u8, f.path, path)) return f.bytes;
    return "";
}

fn drawFrame(h: *e.app.Harness(game.Game)) *const ui.Layout {
    h.ctx.gfx.beginFrame();
    h.ctx.run.link.run(0);
    return ui.Layout.of(h.ctx.world).?;
}

test "a pause stops the coins and the crate, and the HUD goes on: the count stays shown and the banner comes up in the middle" {
    var h = try e.app.Harness(game.Game).init(alloc, game.options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "hud.zon", .embedded = gameFile("hud.zon") }));
    h.tick(150);
    const w = h.ctx.world;
    try std.testing.expectEqualStrings("Coins 2", w.get(ui.Label, entity(&h, 5)).?.text);
    try std.testing.expect(!w.get(ui.UiNode, entity(&h, 8)).?.visible);
    try std.testing.expect(drawFrame(&h).rect(entity(&h, 8)) != null);

    try h.tap(.{ .target = .{ .action = .{ .map = .pause } } });
    const turned = w.get(e.transform.Transform2D, entity(&h, 2)).?.rot;
    h.tick(120);
    try std.testing.expectEqual(turned, w.get(e.transform.Transform2D, entity(&h, 2)).?.rot);
    try std.testing.expectEqualStrings("Coins 2", w.get(ui.Label, entity(&h, 5)).?.text);
    try std.testing.expect(w.get(ui.UiNode, entity(&h, 8)).?.visible);
    const layout = drawFrame(&h);
    try std.testing.expectEqual(m.Rect.r(480, 300, 320, 120), layout.rect(entity(&h, 8)).?);
    try std.testing.expect(layout.textRect(entity(&h, 9)).?.size.x > 0);

    try h.tap(.{ .target = .{ .action = .{ .map = .pause } } });
    h.tick(60);
    try std.testing.expectEqualStrings("Coins 3", w.get(ui.Label, entity(&h, 5)).?.text);
    try std.testing.expect(!w.get(ui.UiNode, entity(&h, 8)).?.visible);
}

test "the level saves as the file holds it" {
    var h = try e.app.Harness(game.Game).init(alloc, game.options);
    defer h.deinit();
    const saved = try h.saveScene(alloc);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(gameFile("scenes/level.scene"), saved);
}
