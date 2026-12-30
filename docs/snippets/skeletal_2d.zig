const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const skel2d = e.skel2d;

// ANCHOR: install
const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install2D(ctx.world);
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        skel2d.install(ctx.world, .{ .source = ctx.source });
    }
};
// ANCHOR_END: install

// ANCHOR: play
fn walk(world: *e.ecs.World, hero: e.ecs.Entity) void {
    world.get(skel2d.Skeleton2D, hero).?.play("walk");
}
// ANCHOR_END: play

const bad_rig = ".{ .version = 1, .bones = .{ .{ .name = \"a\" } }, .parts = .{.{ .name = \"leg\", .indices = .{ 0, 0, 0 }, .vertices = .{.{}} }} }";

const options: e.app.Options = .{
    .name = "skeletal-2d-doc",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" },
        .{ .path = "scenes/main.scene", .bytes = @embedFile("skeletal_2d.scene") },
        .{ .path = "rig/hero.skel2d", .bytes = @embedFile("skeletal_2d.skel2d") },
        .{ .path = "rig/hero.clips2d", .bytes = @embedFile("skeletal_2d.clips2d") },
        .{ .path = "rig/bad.skel2d", .bytes = bad_rig },
    },
    .assets = false,
    .audio = false,
};

test "2d skeletal animation: a scene's skeleton plays its clip, and play switches to another" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.tick(1);
    const hero = h.ctx.scenes.first().?.find(1).?;
    const sk = h.ctx.world.get(skel2d.Skeleton2D, hero).?;
    try std.testing.expectEqual(@as(usize, 2), sk.palette().?.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0), sk.boneLocal("thigh").?.angle(), 1e-5);
    walk(h.ctx.world, hero);
    h.tick(1);
    try std.testing.expect(sk.boneLocal("thigh").?.angle() > 0.3);
    h.tick(23);
    try std.testing.expect(sk.boneLocal("thigh").?.angle() < -0.3);
}

test "2d skeletal animation: a vertex with no bone is an error that names the part and the vertex" {
    e.log.expectErr(.{});
    defer _ = e.log.endExpectedErr();
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const assets = h.ctx.world.resource(skel2d.Assets).?;
    try std.testing.expectError(error.InvalidRig, assets.load("rig/bad.skel2d", ""));
    try std.testing.expect(std.mem.find(u8, assets.message(), "part 'leg' vertex 0 has no bone") != null);
}
