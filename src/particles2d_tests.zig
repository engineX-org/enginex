const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const m = @import("math.zig");
const particles2d = @import("particles2d.zig");
const std = @import("std");
const tr = @import("transform.zig");

const alloc = std.testing.allocator;
const dt: f32 = 1.0 / 60.0;

fn spawn(w: *ecs.World, p: particles2d.GpuParticles2D) ecs.Entity {
    return w.spawn(.{ tr.Transform2D{}, tr.GlobalTransform2D{}, p });
}

test "particles2d: a one-shot burst that despawns is removed when its last particle is dead, and others stay" {
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    particles2d.install(&w);
    const spread = spawn(&w, .{ .one_shot = true, .despawn_when_done = true, .lifetime = 0.5, .explosiveness = 0 });
    const sudden = spawn(&w, .{ .one_shot = true, .despawn_when_done = true, .lifetime = 0.5, .explosiveness = 1 });
    const kept = spawn(&w, .{ .one_shot = true, .lifetime = 0.5, .explosiveness = 1 });
    const looping = spawn(&w, .{ .despawn_when_done = true, .lifetime = 0.5, .explosiveness = 1 });
    for (0..25) |_| w.update(dt);
    try std.testing.expect(w.isAlive(sudden));
    for (0..10) |_| w.update(dt);
    try std.testing.expect(!w.isAlive(sudden));
    for (0..20) |_| w.update(dt);
    try std.testing.expect(w.isAlive(spread));
    for (0..15) |_| w.update(dt);
    try std.testing.expect(!w.isAlive(spread));
    for (0..120) |_| w.update(dt);
    try std.testing.expect(w.isAlive(kept));
    try std.testing.expect(w.isAlive(looping));
}

test "particles2d: two worlds with an emitter on the same entity index each keep and draw their own" {
    const gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    var link: ecs.RunLink = .{ .gpa = alloc, .gfx = gx };
    defer link.deinit();
    var near = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &link });
    defer near.deinit();
    var far = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &link });
    defer far.deinit();
    particles2d.install(&near);
    particles2d.install(&far);
    const near_ent = near.spawn(.{ tr.GlobalTransform2D{ .pos = m.v2(10, 0) }, particles2d.GpuParticles2D{ .amount = 8 } });
    const far_ent = far.spawn(.{ tr.GlobalTransform2D{ .pos = m.v2(5000, 0) }, particles2d.GpuParticles2D{ .amount = 32 } });
    try std.testing.expectEqual(near_ent.toBits(), far_ent.toBits());
    for (0..3) |_| near.update(dt);
    for (0..5) |_| far.update(dt);

    const near_info = particles2d.Emitters.of(&near).info(near_ent).?;
    const far_info = particles2d.Emitters.of(&far).info(far_ent).?;
    try std.testing.expectEqual(@as(u32, 8), near_info.amount);
    try std.testing.expectEqual(@as(u32, 3), near_info.steps);
    try std.testing.expectEqual(@as(u32, 32), far_info.amount);
    try std.testing.expectEqual(@as(u32, 5), far_info.steps);

    const cv = gx.layer("world");
    cv.reset();
    link.run(1);
    try std.testing.expectEqual(@as(usize, 2), cv.customs.items.len);
    const first = cv.customs.items[0];
    const second = cv.customs.items[1];
    try std.testing.expect(first.data != second.data);
    try std.testing.expect(first.bounds.hasPoint(m.v2(10, 0)) and !first.bounds.hasPoint(m.v2(5000, 0)));
    try std.testing.expect(second.bounds.hasPoint(m.v2(5000, 0)) and !second.bounds.hasPoint(m.v2(10, 0)));
}
