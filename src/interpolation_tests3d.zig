const app = @import("app.zig");
const camera3d = @import("camera3d.zig");
const ecs = @import("ecs/ecs.zig");
const interpolation = @import("interpolation_tests.zig");
const render3d = @import("render3d/render3d.zig");
const std = @import("std");
const transform = @import("transform.zig");

fn install3d(w: *ecs.World) void {
    transform.install3D(w);
    camera3d.install(w);
    render3d.install(w);
}

fn move3d(ctx: *app.Ctx, move: interpolation.Move) void {
    const crate = ctx.scenes.first().?.find(2).?;
    const t = ctx.world.get(transform.Transform3D, crate).?;
    switch (move) {
        .walk => t.pos.x += 1,
        .teleport => transform.teleport3D(ctx.world, crate, t.pos.add(.{ .x = 10 }), null),
    }
}

const Game3 = interpolation.Game(install3d, move3d);

const crate_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 0, 2, 12 } }, .Camera3D = .{ .far = 100 } } },
    \\    .{ .id = 2, .components = .{ .Transform3D = .{ .pos = .{ 2, 0, 0 } }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    .{ .id = 3, .components = .{ .Transform3D = .{ .pos = .{ 0, 3, 0 } }, .ChildOf = .{ .parent = 2 }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\} }
    \\
;

const options: app.Options = .{
    .name = "interpolation-3d",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/crate.scene\" }" }, .{ .path = "scenes/crate.scene", .bytes = crate_scene } },
    .assets = false,
    .audio = false,
};

fn expectMeshesAt(h: *app.Harness(Game3), alpha: f32, x: f32) !void {
    h.ctx.world.runRenderHooks(alpha);
    const r = h.ctx.gfx.r3d;
    try std.testing.expectEqual(@as(u32, 2), r.stats.entities);
    var ys: [2]f32 = undefined;
    for (r.ents[0..2], &ys) |en, *y| {
        const p = en.world.position();
        try std.testing.expectApproxEqAbs(x, p.x, 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 0), p.z, 1e-4);
        y.* = p.y;
    }
    std.mem.sort(f32, &ys, {}, std.sort.asc(f32));
    try std.testing.expectApproxEqAbs(@as(f32, 0), ys[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 3), ys[1], 1e-4);
}

test "transform3d: a mesh moved in Game.tick and its child are drawn between the two tick positions" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{});
    defer h.deinit();
    h.tick(1);
    try expectMeshesAt(&h, 0.5, 2.5);
    try expectMeshesAt(&h, 1, 3);
    h.tick(1);
    try expectMeshesAt(&h, 0.25, 3.25);
}

test "transform3d: a mesh teleported with transform.teleport3D and its child are drawn at the new place at once" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{ .move = .teleport });
    defer h.deinit();
    h.tick(1);
    try expectMeshesAt(&h, 0.5, 12);
    h.tick(1);
    try expectMeshesAt(&h, 0, 22);
}
