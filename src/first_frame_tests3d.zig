const app = @import("app.zig");
const camera3d = @import("camera3d.zig");
const ecs = @import("ecs/ecs.zig");
const first_frame = @import("first_frame_tests.zig");
const render3d = @import("render3d/render3d.zig");
const std = @import("std");
const transform = @import("transform.zig");

fn install3d(w: *ecs.World) void {
    transform.install3D(w);
    camera3d.install(w);
    render3d.install(w);
}

fn place3d(ctx: *app.Ctx) void {
    const parent = ctx.scenes.first().?.find(2).?;
    ctx.world.get(transform.Transform3D, parent).?.pos.y += 2;
}

const Game3 = first_frame.Game(install3d, place3d);

const scene_a: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 0, 2, 12 } }, .Camera3D = .{ .far = 100 } } },
    \\    .{ .id = 2, .components = .{ .Transform3D = .{ .pos = .{ 2, 0, 0 }, .rot_deg = .{ 0, 90, 0 } } } },
    \\    .{ .id = 3, .components = .{ .Transform3D = .{ .pos = .{ 0, 0, -1 } }, .ChildOf = .{ .parent = 2 }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\} }
    \\
;
const scene_b: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 0, 2, 12 } }, .Camera3D = .{ .far = 100 } } },
    \\    .{ .id = 2, .components = .{ .Transform3D = .{ .pos = .{ -2, 1, 0 }, .rot_deg = .{ 0, 90, 0 } } } },
    \\    .{ .id = 3, .components = .{ .Transform3D = .{ .pos = .{ 0, 0, -1 } }, .ChildOf = .{ .parent = 2 }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\} }
    \\
;
const camera_only: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 0, 2, 12 } }, .Camera3D = .{ .far = 100 } } } } }";
const lamp_prefab: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .local = 1, .components = .{ .Transform3D = .{ .pos = .{ 3, 0, -2 } } } },
    \\    .{ .local = 2, .components = .{ .Transform3D = .{ .pos = .{ 0, 1, 0 } }, .ChildOf = .{ .parent = 1 }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\} }
    \\
;

const options: app.Options = .{
    .name = "first-frame-3d",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/a.scene\" }" },
        .{ .path = "scenes/a.scene", .bytes = scene_a },
        .{ .path = "scenes/b.scene", .bytes = scene_b },
        .{ .path = "scenes/camera.scene", .bytes = camera_only },
        .{ .path = "prefabs/lamp.scene", .bytes = lamp_prefab },
    },
    .assets = false,
    .audio = false,
};

fn expectMeshAt(h: *app.Harness(Game3), alpha: f32, at: [3]f32) !void {
    h.ctx.world.runRenderHooks(alpha);
    const r = h.ctx.gfx.r3d;
    try std.testing.expectEqual(@as(u32, 1), r.stats.entities);
    const p = r.ents[0].world.position();
    try std.testing.expectApproxEqAbs(at[0], p.x, 1e-4);
    try std.testing.expectApproxEqAbs(at[1], p.y, 1e-4);
    try std.testing.expectApproxEqAbs(at[2], p.z, 1e-4);
}

test "transform3d: a scene's child mesh is drawn at its place before the first tick" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{});
    defer h.deinit();
    try expectMeshAt(&h, 1, .{ 1, 0, 0 });
    try expectMeshAt(&h, 0.5, .{ 1, 0, 0 });
}

test "transform3d: the frame after a sceneLoaded that moves a parent draws its child mesh where it went" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{ .place = true });
    defer h.deinit();
    try expectMeshAt(&h, 0.5, .{ 1, 2, 0 });
    h.reload(scene_b);
    try expectMeshAt(&h, 0.5, .{ -3, 3, 0 });
}

test "transform3d: the frame after ctx.reloadScene draws the child mesh at its place" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{ .act = .reload });
    defer h.deinit();
    h.tick(1);
    try expectMeshAt(&h, 0.5, .{ 1, 0, 0 });
}

test "transform3d: the frame after an editor rebuild draws the child mesh at its place" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{});
    defer h.deinit();
    h.reload(scene_b);
    try expectMeshAt(&h, 0.5, .{ -3, 1, 0 });
}

test "transform3d: the frame after a tick that changes the scene draws the new child mesh at its place" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{ .act = .change });
    defer h.deinit();
    h.tick(1);
    try expectMeshAt(&h, 0.5, .{ -3, 1, 0 });
}

test "transform3d: a prefab instanced in a tick draws its child mesh at its place in the next frame" {
    var h = try app.Harness(Game3).initFlags(std.testing.allocator, options, 0, .{ .act = .instance, .start = "scenes/camera.scene" });
    defer h.deinit();
    h.tick(1);
    try expectMeshAt(&h, 0.5, .{ 3, 1, -2 });
}
