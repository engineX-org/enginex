const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const camera3d = e.camera3d;
const Transform3D = e.transform.Transform3D;
const Vec3 = e.math3d.Vec3;

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

// ANCHOR: rig
fn spawnCameras(world: *e.ecs.World, hero: e.ecs.Entity) [2]e.ecs.Entity {
    const orbit = world.spawn(.{
        Transform3D{},
        camera3d.Camera3D{ .fov_deg = 60 },
        camera3d.CameraSwingArm3D{ .target = hero, .target_offset = .{ .y = 1.4 }, .length = 4 },
    });
    const eye = world.spawn(.{
        Transform3D{},
        camera3d.Camera3D{ .priority = 1, .enabled = false, .blend_in = camera3d.Blend.over(0.5) },
        camera3d.FirstPerson{ .target = hero },
    });
    return .{ orbit, eye };
}
// ANCHOR_END: rig

// ANCHOR: look
fn steer(ctx: *e.app.Ctx, orbit: e.ecs.Entity, eye: e.ecs.Entity, dt: f32) void {
    const look = ctx.input.look(dt);
    ctx.world.get(camera3d.CameraSwingArm3D, orbit).?.look(look);
    ctx.world.get(camera3d.FirstPerson, eye).?.look(.{ .x = look.x, .y = -look.y });
}
// ANCHOR_END: look

// ANCHOR: top_down
fn spawnTopDown(world: *e.ecs.World, hero: e.ecs.Entity) e.ecs.Entity {
    return world.spawn(.{
        Transform3D{},
        camera3d.Camera3D{ .fov_deg = 40 },
        camera3d.CameraSwingArm3D{ .target = hero, .target_offset = .{}, .pitch = std.math.degreesToRadians(@as(f32, 60)), .length = 20 },
    });
}
// ANCHOR_END: top_down

// ANCHOR: shake
fn spawnShakenCamera(world: *e.ecs.World) e.ecs.Entity {
    return world.spawn(.{
        Transform3D{ .pos = .{ .y = 2, .z = 6 } },
        camera3d.Camera3D{},
        camera3d.CameraShake3D{ .amplitude = .{ .x = 0.2, .y = 0.2 }, .seed = 7 },
    });
}

fn onExplosion(world: *e.ecs.World) void {
    camera3d.addTrauma(world, 0.6);
}
// ANCHOR_END: shake

// ANCHOR: view
fn viewForRender(world: *e.ecs.World, alpha: f32) camera3d.View3D {
    return camera3d.viewAt(world, alpha);
}
// ANCHOR_END: view

const empty_scene = ".{ .version = 1, .entities = .{} }";
const options: e.app.Options = .{ .name = "cameras-3d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false };

test "3d cameras: the orbit camera sits its distance from the pivot and looks at it" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = w.spawn(.{Transform3D{ .pos = .{ .x = 2 } }});
    const cams = spawnCameras(w, hero);
    steer(h.ctx, cams[0], cams[1], 1.0 / 60.0);
    h.tick(1);
    camera3d.snap(w);
    const v = viewForRender(w, 1);
    const pivot: Vec3 = .{ .x = 2, .y = 1.4 };
    try std.testing.expectApproxEqAbs(@as(f32, 4), v.pos.sub(pivot).length(), 1e-3);
    const to_pivot = pivot.sub(v.pos).normalized();
    try std.testing.expect(v.forward().dot(to_pivot) > 0.999);
    try std.testing.expect(v.pos.y > pivot.y);
}

test "3d cameras: enabling the first-person camera of higher priority moves the view to the eye" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = w.spawn(.{Transform3D{}});
    const cams = spawnCameras(w, hero);
    h.tick(1);
    w.get(camera3d.Camera3D, cams[1]).?.enabled = true;
    h.tick(60);
    const v = viewForRender(w, 1);
    try std.testing.expectEqual(cams[1], camera3d.brain(w).live);
    try std.testing.expectApproxEqAbs(@as(f32, 1.6), v.pos.y, 1e-3);
}

test "3d cameras: look turns the orbit and clamps its pitch, zoom clamps the distance" {
    var orbit: camera3d.CameraSwingArm3D = .{};
    orbit.look(.{ .x = 0.25, .y = 10 });
    try std.testing.expectApproxEqAbs(@as(f32, -0.25), orbit.yaw, 1e-6);
    try std.testing.expectApproxEqAbs(std.math.degreesToRadians(@as(f32, 80)), orbit.pitch, 1e-6);
    orbit.zoom(100);
    try std.testing.expectEqual(@as(f32, 12), orbit.length);
}

test "3d cameras: a top-down arm keeps its angle while the hero walks and catches up with it at its distance" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    const hero = w.spawn(.{Transform3D{}});
    _ = spawnTopDown(w, hero);
    h.tick(1);
    const look = camera3d.current(w).forward();
    w.get(Transform3D, hero).?.pos = .{ .x = 5, .z = -3 };
    h.tick(120);
    const v = camera3d.current(w);
    try std.testing.expect(v.forward().approx(look, 1e-4));
    try std.testing.expectApproxEqAbs(@as(f32, 20), v.pos.sub(.{ .x = 5, .z = -3 }).length(), 1e-3);
}

test "3d cameras: trauma shakes the view that viewAt gives and dies out" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const w = h.ctx.world;
    _ = spawnShakenCamera(w);
    h.tick(1);
    onExplosion(w);
    h.tick(3);
    try std.testing.expect(!viewForRender(w, 1).pos.eql(camera3d.current(w).pos));
    h.tick(60);
    try std.testing.expect(viewForRender(w, 1).pos.eql(camera3d.current(w).pos));
}
