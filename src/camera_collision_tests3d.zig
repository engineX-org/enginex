const app = @import("app.zig");
const camera3d = @import("camera3d.zig");
const ecs = @import("ecs/ecs.zig");
const physics3d = @import("physics3d/physics3d.zig");
const std = @import("std");

const Layer = enum { world, player, water };
const L = physics3d.Layers(Layer);

const Game = struct {
    pub const components = .{L.Collider3D};

    pub fn install(ctx: *app.Ctx) void {
        var mx = L.Matrix.none();
        mx.collide(.player, .world);
        physics3d.install(ctx.world, .{ .layers = mx, .workers = 1 });
        physics3d.installCameraCollision(ctx.world);
    }
};

fn start(comptime entities: []const u8) !app.Harness(Game) {
    return app.Harness(Game).init(std.testing.allocator, .{
        .name = "camera-collision-test",
        .files = &.{
            .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
            .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{\n" ++ entities ++ "} }" },
        },
        .assets = false,
        .audio = false,
    });
}

fn entity(h: *app.Harness(Game), id: u32) ecs.Entity {
    return h.ctx.scenes.first().?.find(id).?;
}

fn camPos(h: *app.Harness(Game)) physics3d.Vec3 {
    return camera3d.current(h.ctx.world).pos;
}

const floor = "    .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 0, -10.5, 0 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 60, 0.5, 60 } }, .layer = .world } } },\n";

test "camera3d: a swing arm around a body with a collider, and a collider below the body, stays at its length with nothing in the way, pulls in for a wall and moves back out at its recover speed once the wall is gone" {
    var h = try start(floor ++
        \\    .{ .id = 2, .name = "player", .components = .{ .Transform3D = .{ .pos = .{ 0, -9.5, 0 } }, .Body3D = .{}, .Collider3D = .{ .shape = .{ .box = .{ 0.5, 0.5, 0.5 } }, .layer = .player } } },
        \\    .{ .id = 3, .name = "backpack", .components = .{ .Transform3D = .{ .pos = .{ 0, 0.5, 1.2 } }, .ChildOf = .{ .parent = 2 }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 0.4, 0.4, 0.4 } }, .layer = .world } } },
        \\    .{ .id = 4, .components = .{ .Transform3D = .{}, .Camera3D = .{}, .CameraSwingArm3D = .{ .target = 2, .target_offset = .{ 0, 0.5, 0 }, .pitch_deg = 0, .length = 6, .position_lag = .none } } },
        \\
    );
    defer h.deinit();
    const pivot = physics3d.Vec3{ .y = -9 };
    h.tick(2);
    try std.testing.expectApproxEqAbs(@as(f32, 6), camPos(&h).sub(pivot).length(), 0.01);

    const wall = h.ctx.world.spawn(.{
        physics3d.Transform3D{ .pos = .{ .y = -9, .z = 3.5 } },
        physics3d.Body3D{ .kind = .static },
        L.Collider3D{ .shape = .{ .box = .{ .x = 5, .y = 2, .z = 0.5 } }, .layer = .world },
    });
    h.tick(1);
    try std.testing.expectApproxEqAbs(@as(f32, 2.75), camPos(&h).sub(pivot).length(), 0.05);

    h.ctx.world.destroy(wall);
    h.tick(2);
    const out = camPos(&h).sub(pivot).length();
    try std.testing.expect(out > 2.8 and out < 6);
    h.tick(60);
    try std.testing.expectApproxEqAbs(@as(f32, 6), camPos(&h).sub(pivot).length(), 0.01);
}

const player_above_lake_camera_below = floor ++
    \\    .{ .id = 2, .name = "lake", .components = .{ .Transform3D = .{ .pos = .{ 0, -0.05, 0 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 50, 0.05, 50 } }, .layer = .water } } },
    \\    .{ .id = 3, .name = "shore", .components = .{ .Transform3D = .{ .pos = .{ 0, 0.5, 0 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 0.5, 0.5, 0.5 } }, .layer = .world } } },
    \\    .{ .id = 4, .name = "player", .components = .{ .Transform3D = .{ .pos = .{ 0, 1.5, 0 } }, .Body3D = .{ .can_sleep = false }, .Collider3D = .{ .shape = .{ .box = .{ 0.5, 0.5, 0.5 } }, .layer = .player } } },
    \\
++ "    .{ .id = 5, .components = .{ .Transform3D = .{}, .Camera3D = .{}, .CameraSwingArm3D = .{ .target = 4, .target_offset = .{ 0, 0.5, 0 }, .pitch_deg = -40, .min_pitch_deg = -60, .length = 6, .position_lag = .none, .collision_layers = " ++ std.fmt.comptimePrint("{d}", .{L.mask(&.{ .world, .water }).bits}) ++ " } } },\n";

fn diveThroughLake(o: struct { remove_water: bool }) !void {
    var h = try start(player_above_lake_camera_below);
    defer h.deinit();
    const w = h.ctx.world;
    const cam = entity(&h, 5);
    h.tick(2);
    try std.testing.expect(camPos(&h).y > 0.1);
    try std.testing.expect(camPos(&h).sub(.{ .y = 2 }).length() < 6);

    if (o.remove_water) {
        w.get(camera3d.CameraSwingArm3D, cam).?.collision_layers = L.mask(&.{.world}).bits;
        h.tick(60);
        try std.testing.expectApproxEqAbs(@as(f32, 2 - 6 * @sin(std.math.degreesToRadians(@as(f32, 40)))), camPos(&h).y, 0.02);
    } else {
        h.tick(60);
        try std.testing.expect(camPos(&h).y > 0.1);
    }

    const player = entity(&h, 4);
    w.get(physics3d.Body3D, player).?.velocity.x = 8;
    h.tick(180);
    try std.testing.expect(w.get(physics3d.Transform3D, player).?.pos.y < -8);
}

test "camera3d: a camera whose mask names water stays above a lake that no body collides with, and the player falls through the lake" {
    try diveThroughLake(.{ .remove_water = false });
}

test "camera3d: after the game takes water out of the camera's mask the camera goes below the lake, and the player falls through the lake" {
    try diveThroughLake(.{ .remove_water = true });
}
