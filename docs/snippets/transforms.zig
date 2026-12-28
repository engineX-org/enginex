const e = @import("enginex");
const std = @import("std");

const ecs = e.ecs;
const transform = e.transform;
const Transform2D = transform.Transform2D;
const ChildOf = transform.ChildOf;

// ANCHOR: child
fn spawnCart(world: *ecs.World) struct { cart: ecs.Entity, lamp: ecs.Entity } {
    transform.install2D(world);
    const cart = world.spawn(.{Transform2D{ .pos = .{ .x = 100, .y = 50 } }});
    const lamp = world.spawn(.{ Transform2D{ .pos = .{ .x = 10 } }, ChildOf{ .parent = cart } });
    return .{ .cart = cart, .lamp = lamp };
}
// ANCHOR_END: child

// ANCHOR: reparent
fn dropLamp(world: *ecs.World, lamp: ecs.Entity) !void {
    try transform.setParent2D(world, lamp, null, .world);
}
// ANCHOR_END: reparent

test "transforms: a child's world transform is its parent's applied to its local one" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    const s = spawnCart(&world);
    world.update(1.0 / 60.0);
    const g = transform.world2D(&world, s.lamp).?;
    try std.testing.expectApproxEqAbs(@as(f32, 110), g.pos.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 50), g.pos.y, 1e-4);
    try std.testing.expectEqual(@as(f32, 10), world.get(Transform2D, s.lamp).?.pos.x);
}

test "transforms: reparenting with .world keeps the entity where it is" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    const s = spawnCart(&world);
    world.update(1.0 / 60.0);
    try dropLamp(&world, s.lamp);
    try std.testing.expect(!world.has(ChildOf, s.lamp));
    try std.testing.expectApproxEqAbs(@as(f32, 110), world.get(Transform2D, s.lamp).?.pos.x, 1e-4);
    try std.testing.expectError(error.Cycle, transform.setParent2D(&world, s.cart, s.cart, .world));
}

test "transforms: a destroyed parent takes its children with it" {
    var world = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = null });
    defer world.deinit();
    const s = spawnCart(&world);
    world.update(1.0 / 60.0);
    world.destroy(s.cart);
    world.update(1.0 / 60.0);
    try std.testing.expect(!world.isAlive(s.lamp));
}
