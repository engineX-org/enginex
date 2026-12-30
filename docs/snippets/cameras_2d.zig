const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const camera2d = e.camera2d;
const Transform2D = e.transform.Transform2D;
const Rect = e.math.Rect;

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install2D(ctx.world);
        camera2d.install(ctx.world, .{});
    }
};

// ANCHOR: rig
const regions = [_]camera2d.Region{
    .{ .rect = Rect.r(0, -2000, 4000, 2400) },
    .{ .rect = Rect.r(4000, -4000, 600, 4400), .free_y = true, .offset_scale = .{ .x = 1, .y = 0.5 } },
};
const world_rect = Rect.r(-1000, -5000, 7000, 6000);

fn spawnCamera(world: *e.ecs.World, hero: e.ecs.Entity, start: e.math.Vec2) e.ecs.Entity {
    return world.spawn(.{
        Transform2D{ .pos = start },
        camera2d.Camera2D{ .blend_in = camera2d.Blend.over(0.8) },
        camera2d.CameraFollow2D{ .target = hero, .offset = .{ .y = -150 }, .damping = .{ .lerp_per_second = 6 } },
        camera2d.CameraLookAhead2D{ .distance = 90, .min_speed = 40, .rate = 2.5 },
        camera2d.CameraConfiner2D{ .regions = &regions, .limits = world_rect, .probe_offset = .{ .y = -20 } },
        camera2d.CameraShake2D{},
    });
}
// ANCHOR_END: rig

// ANCHOR: calls
fn onHit(world: *e.ecs.World) void {
    camera2d.addTrauma(world, 0.4);
}

fn afterTeleport(world: *e.ecs.World) void {
    camera2d.snap(world);
}

fn viewForRender(world: *e.ecs.World, alpha: f32) camera2d.View2D {
    return camera2d.viewAt(world, 0, alpha);
}
// ANCHOR_END: calls

// ANCHOR: fit
fn showBoard(world: *e.ecs.World, camera: e.ecs.Entity, board: Rect) void {
    camera2d.fit(.{ .world = world, .camera = camera, .world_rect = board, .margin = 24 });
    camera2d.snap(world);
}
// ANCHOR_END: fit

// ANCHOR: draw_rig
fn showRig(world: *e.ecs.World, camera: e.ecs.Entity) bool {
    return camera2d.drawRig(.{ .w = world, .d = e.debug.of(world), .e = camera });
}
// ANCHOR_END: draw_rig

const empty_scene = ".{ .version = 1, .entities = .{} }";

test "2d cameras: a follow camera draws its rig, snaps to its target plus offset, follows it, and shakes on a hit" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "cameras-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    const w = h.ctx.world;
    const hero = w.spawn(.{Transform2D{ .pos = .{ .x = 1000, .y = 0 } }});
    const camera = spawnCamera(w, hero, .{});
    try std.testing.expect(showRig(w, camera));
    try std.testing.expect(!showRig(w, hero));
    h.tick(1);
    afterTeleport(w);
    h.tick(1);
    const v = viewForRender(w, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 1000), v.center.x, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, -150), v.center.y, 0.5);

    w.get(Transform2D, hero).?.pos.x = 1200;
    h.tick(120);
    try std.testing.expect(viewForRender(w, 1).center.x > 1150);

    onHit(w);
    h.tick(1);
    const shaken = viewForRender(w, 1);
    try std.testing.expect(shaken.shake.x != 0 or shaken.shake.y != 0);
}

test "2d cameras: fit centres the camera on a board and zooms it so the board and its margin fill the base size" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "cameras-2d-fit-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    const w = h.ctx.world;
    const camera = w.spawn(.{ Transform2D{}, camera2d.Camera2D{} });
    showBoard(w, camera, Rect.r(0, 0, 2512, 400));
    h.tick(1);
    const v = viewForRender(w, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 1256), v.center.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 200), v.center.y, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), v.zoom, 1e-4);
}
