const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const particles2d = @import("particles2d.zig");
const std = @import("std");
const tr = @import("transform.zig");

const alloc = std.testing.allocator;
const dt: f32 = 1.0 / 60.0;

fn spawn(w: *ecs.World, p: particles2d.GpuParticles2D) ecs.Entity {
    return w.spawn(.{ tr.Transform2D{}, tr.GlobalTransform2D{}, p });
}

test "particles2d: a one-shot burst that despawns is removed when its last particle is dead, and others stay" {
    const was = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was;
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = null });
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
