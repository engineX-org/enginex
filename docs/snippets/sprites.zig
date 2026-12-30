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

// ANCHOR: spawn
fn spawnCrate(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        e.transform.Transform2D{ .pos = at, .scale = .{ .x = 3, .y = 3 } },
        e.sprite2d.Sprite2D{ .texture = "art/crate.png", .normal_texture = "art/crate_n.png", .region = .{ .size = .{ .x = 16, .y = 16 } } },
    });
}
// ANCHOR_END: spawn

const options: e.app.Options = .{
    .name = "sprites-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("sprites.scene") } },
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

test "sprites: a sprite spawned from code has its world and previous transforms and is drawn at its place on the first frame" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("lights_2d.zon") }));
    const crate = spawnCrate(h.ctx.world, .{ .x = 120, .y = 40 });
    try std.testing.expectEqual(@as(f32, 120), h.ctx.world.get(e.transform.GlobalTransform2D, crate).?.pos.x);
    try std.testing.expect(h.ctx.world.has(e.transform.PrevTransform2D, crate));
    const cv = h.ctx.gfx.layer("world");
    cv.reset();
    h.ctx.world.runRenderHooks(0.5);
    const v = cv.verts.items;
    try std.testing.expect(v.len >= 12);
    const scene_crate = v[0..6];
    const code_crate = v[v.len - 6 ..][0..6];
    for (scene_crate, code_crate) |a, b| {
        try std.testing.expectApproxEqAbs(a.x + 240, b.x, 1e-3);
        try std.testing.expectApproxEqAbs(a.y, b.y, 1e-3);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 96), code_crate[0].x, 1e-3);
}
