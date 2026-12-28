const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: collider
const Layer = enum { world, player };
const L = e.physics3d.Layers(Layer);
const ModelCollider = e.render3d.collider.ModelCollider(Layer);

const Game = struct {
    pub const components = .{ModelCollider};

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        var layers = L.Matrix.none();
        layers.collide(.player, .world);
        e.physics3d.install(ctx.world, .{ .layers = layers });
        e.render3d.collider.install(ctx.world, Layer);
    }
};
// ANCHOR_END: collider

// ANCHOR: shape
fn crateShape(world: *e.ecs.World) ?e.physics3d.Shape {
    const made = e.render3d.collider.shapeFor(world, "builtin:cube", .box, .{ .x = 2, .y = 1, .z = 2 }) orelse return null;
    return made.shape;
}
// ANCHOR_END: shape

const options: e.app.Options = .{
    .name = "models-doc",
    .scene = "scenes/main.scene",
    .files = &.{.{ .path = "scenes/main.scene", .bytes = @embedFile("models.scene") }},
    .assets = false,
    .audio = false,
};

test "models: a ModelCollider gives the entity a static body and a collider made from its model" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.tick(1);
    for ([_]u32{ 2, 3 }) |id| {
        const ent = h.ctx.scenes.first().?.find(id).?;
        try std.testing.expect(h.ctx.world.has(L.Collider3D, ent));
        try std.testing.expect(h.ctx.world.has(e.physics3d.Body3D, ent));
    }
}

test "models: shapeFor bakes the scale into a box around the model" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const shape = crateShape(h.ctx.world).?;
    try std.testing.expectApproxEqAbs(@as(f32, 1), shape.box.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), shape.box.y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), shape.box.z, 1e-5);
}
