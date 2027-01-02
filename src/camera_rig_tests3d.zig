const app = @import("app.zig");
const camera3d = @import("camera3d.zig");
const ecs = @import("ecs/ecs.zig");
const m3 = @import("math3d.zig");
const std = @import("std");
const tr = @import("transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;

const Game = struct {
    pub fn install(ctx: *app.Ctx) void {
        tr.install3D(ctx.world);
        camera3d.install(ctx.world);
    }
};

fn start(comptime entities: []const u8) !app.Harness(Game) {
    return app.Harness(Game).init(std.testing.allocator, .{
        .name = "camera-rig-test",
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

fn expectVec(want: Vec3, got: Vec3, eps: f32) !void {
    std.testing.expect(got.approx(want, eps)) catch |err| {
        std.log.err("want {any}, got {any}\n", .{ want, got });
        return err;
    };
}

const hero = "    .{ .id = 1, .name = \"hero\", .components = .{ .Transform3D = .{} } },\n";

test "camera3d: a swing arm with position and rotation lag trails a target that moves and turns, and settles on the pose rigPose gives" {
    var h = try start(hero ++
        \\    .{ .id = 2, .components = .{ .Transform3D = .{}, .Camera3D = .{}, .CameraSwingArm3D = .{ .target = 1, .pitch_deg = 30, .length = 5, .follow_rotation = true, .position_lag = .{ .exp_per_second = 4 }, .rotation_lag = .{ .exp_per_second = 4 } } } },
        \\
    );
    defer h.deinit();
    const w = h.ctx.world;
    const cam = entity(&h, 2);
    h.tick(1);
    const rest = camera3d.rigPose(w, cam).?;
    try expectVec(rest.pos, camera3d.current(w).pos, 1e-4);

    const xf = w.get(tr.Transform3D, entity(&h, 1)).?;
    xf.pos = Vec3.v(6, 0, -2);
    xf.rot = Quat.axisAngle(Vec3.up, std.math.pi / 2.0);
    h.tick(1);
    const moved = camera3d.rigPose(w, cam).?;
    try std.testing.expect(camera3d.current(w).pos.sub(moved.pos).length() > 3);
    try std.testing.expect(camera3d.current(w).rot.rotate(Vec3.forward).dot(moved.rot.rotate(Vec3.forward)) < 0.99);

    h.tick(300);
    try expectVec(moved.pos, camera3d.current(w).pos, 1e-3);
    try expectVec(moved.rot.rotate(Vec3.forward), camera3d.current(w).rot.rotate(Vec3.forward), 1e-3);
    try std.testing.expect(moved.pos.x > 6 + 3);
}

test "camera3d: a swing arm that follows rotation stays behind its target as it turns, and one that does not keeps its yaw" {
    var h = try start(hero ++
        \\    .{ .id = 2, .components = .{ .Transform3D = .{}, .Camera3D = .{}, .CameraSwingArm3D = .{ .target = 1, .pitch_deg = 0, .length = 4, .follow_rotation = true, .position_lag = .none } } },
        \\    .{ .id = 3, .components = .{ .Transform3D = .{}, .Camera3D = .{}, .CameraSwingArm3D = .{ .target = 1, .pitch_deg = 0, .length = 4, .position_lag = .none } } },
        \\
    );
    defer h.deinit();
    const w = h.ctx.world;
    const follows = entity(&h, 2);
    const keeps = entity(&h, 3);
    h.tick(1);
    const root = Vec3.v(0, 1.4, 0);
    try expectVec(root.add(Vec3.v(0, 0, 4)), w.get(tr.Transform3D, follows).?.pos, 1e-4);
    try expectVec(root.add(Vec3.v(0, 0, 4)), w.get(tr.Transform3D, keeps).?.pos, 1e-4);

    w.get(tr.Transform3D, entity(&h, 1)).?.rot = Quat.axisAngle(Vec3.up, std.math.pi / 2.0);
    h.tick(1);
    try expectVec(root.add(Vec3.v(4, 0, 0)), w.get(tr.Transform3D, follows).?.pos, 1e-4);
    try expectVec(Vec3.v(-1, 0, 0), w.get(tr.Transform3D, follows).?.rot.rotate(Vec3.forward), 1e-4);
    try expectVec(root.add(Vec3.v(0, 0, 4)), w.get(tr.Transform3D, keeps).?.pos, 1e-4);
    try expectVec(Vec3.forward, w.get(tr.Transform3D, keeps).?.rot.rotate(Vec3.forward), 1e-4);
}

test "camera3d: a top-down swing arm keeps its angle and its offset from the target as the target walks and turns" {
    var h = try start(hero ++
        \\    .{ .id = 2, .components = .{ .Transform3D = .{}, .Camera3D = .{}, .CameraSwingArm3D = .{ .target = 1, .target_offset = .{ 0, 0, 0 }, .pitch_deg = 65, .length = 12, .position_lag = .none } } },
        \\
    );
    defer h.deinit();
    const w = h.ctx.world;
    const xf = w.get(tr.Transform3D, entity(&h, 1)).?;
    h.tick(1);
    const look = camera3d.current(w).forward();
    const offset = camera3d.current(w).pos.sub(xf.pos);
    try std.testing.expectApproxEqAbs(@as(f32, 12 * @sin(std.math.degreesToRadians(@as(f32, 65)))), offset.y, 1e-3);
    for (0..120) |i| {
        const t: f32 = @floatFromInt(i);
        xf.pos = Vec3.v(@cos(t * 0.05) * 8, 0, @sin(t * 0.03) * 8);
        xf.rot = Quat.axisAngle(Vec3.up, t * 0.1);
        h.tick(1);
        try expectVec(look, camera3d.current(w).forward(), 1e-4);
        try expectVec(offset, camera3d.current(w).pos.sub(xf.pos), 1e-3);
    }
}

fn shakeRun(comptime seed: []const u8, out: []camera3d.View3D) !void {
    var h = try start("    .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 0, 2, 5 } }, .Camera3D = .{}, .CameraShake3D = .{ .seed = " ++ seed ++ " } } },\n");
    defer h.deinit();
    const w = h.ctx.world;
    const cam = entity(&h, 1);
    h.tick(1);
    camera3d.addTrauma(w, 0.5);
    camera3d.addTrauma(w, 0.7);
    try std.testing.expectEqual(@as(f32, 1), w.get(camera3d.CameraShake3D, cam).?.trauma);
    for (out) |*v| {
        h.tick(1);
        v.* = camera3d.viewAt(w, 1);
        try expectVec(Vec3.v(0, 2, 5), camera3d.current(w).pos, 0);
    }
    h.tick(60);
    const s = w.get(camera3d.CameraShake3D, cam).?;
    try std.testing.expectEqual(@as(f32, 0), s.trauma);
    try std.testing.expect(s.offset.eql(.{}));
    const still = camera3d.viewAt(w, 1);
    try expectVec(Vec3.v(0, 2, 5), still.pos, 0);
    try std.testing.expect(still.rot.approx(.{}, 0));

    camera3d.setShakeScale(w, 0);
    camera3d.addTrauma(w, 1);
    try std.testing.expectEqual(@as(f32, 0), s.trauma);
}

test "camera3d: a camera shake moves and turns the view, decays to nothing, is the same for the same seed and differs for another" {
    var a: [30]camera3d.View3D = undefined;
    var b: [30]camera3d.View3D = undefined;
    var other: [30]camera3d.View3D = undefined;
    try shakeRun("3", &a);
    try shakeRun("3", &b);
    try shakeRun("4", &other);
    var moved: f32 = 0;
    var turned: f32 = 0;
    var apart: f32 = 0;
    for (a, b, other) |va, vb, vo| {
        try std.testing.expect(va.pos.eql(vb.pos));
        try std.testing.expectEqual(va.rot, vb.rot);
        moved = @max(moved, va.pos.sub(Vec3.v(0, 2, 5)).length());
        turned = @max(turned, 1 - va.forward().dot(Vec3.forward));
        apart = @max(apart, va.pos.sub(vo.pos).length());
    }
    try std.testing.expect(moved > 0.02 and moved < 0.2);
    try std.testing.expect(turned > 1e-5);
    try std.testing.expect(apart > 0.01);
    try std.testing.expect(a[a.len - 1].pos.sub(Vec3.v(0, 2, 5)).length() < moved);
}
