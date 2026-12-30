const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const particles2d = e.particles2d;

// ANCHOR: install
const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install2D(ctx.world);
        particles2d.install(ctx.world);
    }
};
// ANCHOR_END: install

// ANCHOR: burst
fn sparks(world: *e.ecs.World, at: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        e.transform.Transform2D{ .pos = at },
        particles2d.GpuParticles2D{
            .amount = 64,
            .lifetime = 0.5,
            .one_shot = true,
            .explosiveness = 1,
            .despawn_when_done = true,
            .blend = .additive,
            .size = .{ .x = 4, .y = 4 },
            .process = .{
                .spread_deg = 180,
                .initial_velocity_min = 80,
                .initial_velocity_max = 160,
                .gravity = .{ .x = 0, .y = 98, .z = 0 },
            },
        },
    });
}
// ANCHOR_END: burst

const empty_scene = ".{ .version = 1, .entities = .{} }";

test "2d particles: a one-shot burst that despawns goes with its last particle" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "particles-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    const burst = sparks(h.ctx.world, .{ .x = 100, .y = 50 });
    h.tick(10);
    const info = particles2d.Emitters.of(h.ctx.world).info(burst).?;
    try std.testing.expectEqual(@as(u32, 64), info.amount);
    try std.testing.expectEqual(@as(u32, 10), info.steps);
    h.tick(10);
    try std.testing.expect(h.ctx.world.isAlive(burst));
    h.tick(15);
    try std.testing.expect(!h.ctx.world.isAlive(burst));
}
