const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: install
const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install2D(ctx.world);
        e.camera2d.install(ctx.world, .{});
        e.sprite2d.install(ctx.world);
    }
};
// ANCHOR_END: install

const options: e.app.Options = .{
    .name = "sprites-doc",
    .scene = "scenes/main.scene",
    .files = &.{.{ .path = "scenes/main.scene", .bytes = @embedFile("sprites.scene") }},
    .assets = false,
    .audio = false,
};

test "sprites: the scene's sprite is drawn at its place and its lamp lights the frame, with no drawing code" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.assets.registerTexture("art/crate.png", .{ .w = 1, .h = 1 });
    h.ctx.assets.registerTexture("art/hills.png", .{ .w = 1, .h = 1 });
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("lights_2d.zon") }));
    const cv = h.ctx.gfx.layer("world");
    cv.reset();
    h.ctx.world.runRenderHooks(1);
    const v = cv.verts.items;
    try std.testing.expect(v.len > 6);
    try std.testing.expectApproxEqAbs(@as(f32, -144), v[0].x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 16), v[0].y, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, -96), v[2].x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 64), v[2].y, 1e-3);
    try std.testing.expectEqual(@as(usize, 1), h.ctx.gfx.lights.items.len);
    try std.testing.expectEqual(@as(f32, 640), h.ctx.gfx.lights.items[0].radius);
}
