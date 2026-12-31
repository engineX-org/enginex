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

test "a pause stops the coins and the crate, and the HUD goes on: the count stays shown and the pause menu comes up in the middle" {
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
    try std.testing.expectEqual(m.Rect.r(498, 260, 284, 200), layout.rect(entity(&h, 8)).?);
    try std.testing.expectEqual(m.Rect.r(530, 332, 220, 44), layout.rect(entity(&h, 10)).?);
    try std.testing.expectEqual(m.Rect.r(530, 388, 220, 44), layout.rect(entity(&h, 11)).?);

    try h.tap(.{ .target = .{ .action = .{ .map = .pause } } });
    h.tick(60);
    try std.testing.expectEqualStrings("Coins 3", w.get(ui.Label, entity(&h, 5)).?.text);
    try std.testing.expect(!w.get(ui.UiNode, entity(&h, 8)).?.visible);
}

fn focused(h: *e.app.Harness(game.Game)) ?u32 {
    const f = ui.Focus.of(h.ctx.world).entity orelse return null;
    for ([_]u32{ 10, 11 }) |id| if (entity(h, id).eql(f)) return id;
    return null;
}

test "the pause menu is worked with the keys and the mouse: the arrows move between resume and quit, Enter resumes, a click on quit quits" {
    var h = try e.app.Harness(game.Game).init(alloc, game.options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "hud.zon", .embedded = gameFile("hud.zon") }));
    h.ctx.input.mouse_x = -100;
    h.tick(1);
    try h.tap(.{ .target = .{ .action = .{ .map = .pause } } });
    _ = drawFrame(&h);
    try std.testing.expect(h.ctx.world.time().paused);
    try std.testing.expectEqual(@as(?u32, 10), focused(&h));

    try h.tap(.{ .target = .{ .action = .{ .map = .down } } });
    try std.testing.expectEqual(@as(?u32, 11), focused(&h));
    try h.tap(.{ .target = .{ .action = .{ .map = .down } } });
    try std.testing.expectEqual(@as(?u32, 11), focused(&h));
    try h.tap(.{ .target = .{ .action = .{ .map = .up } } });
    try std.testing.expectEqual(@as(?u32, 10), focused(&h));
    try h.tap(.{ .target = .{ .action = .{ .map = .accept } } });
    h.tick(1);
    try std.testing.expect(!h.ctx.world.time().paused);
    _ = drawFrame(&h);

    try h.tap(.{ .target = .{ .action = .{ .map = .pause } } });
    _ = drawFrame(&h);
    try std.testing.expect(h.ctx.world.time().paused);
    h.ctx.input.mouse_x = 640;
    h.ctx.input.mouse_y = 410;
    h.tick(1);
    try std.testing.expectEqual(@as(?u32, 11), focused(&h));
    try std.testing.expect(!h.ctx.run.quit_requested);
    try h.tap(.{ .target = .{ .mouse = .left } });
    h.tick(1);
    try std.testing.expect(h.ctx.run.quit_requested);
}

test "the level saves as the file holds it" {
    var h = try e.app.Harness(game.Game).init(alloc, game.options);
    defer h.deinit();
    const saved = try h.saveScene(alloc);
    defer alloc.free(saved);
    try std.testing.expectEqualStrings(gameFile("scenes/level.scene"), saved);
}
