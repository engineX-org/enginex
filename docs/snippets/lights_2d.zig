const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: spawn
const wall = [_]e.math.Vec2{ .{ .x = -40, .y = 0 }, .{ .x = 40, .y = 0 } };

fn addLampAndWall(world: *e.ecs.World) void {
    _ = world.spawn(.{
        e.transform.Transform2D{ .pos = .{ .x = 140, .y = -90 } },
        e.lights2d.PointLight2D{ .range = 640, .height = 110, .cast_shadows = true, .size = 6 },
    });
    _ = world.spawn(.{
        e.transform.Transform2D{ .pos = .{ .x = 0, .y = 60 } },
        e.lights2d.LightOccluder2D{ .polygon = &wall, .closed = false },
    });
}
// ANCHOR_END: spawn

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install2D(ctx.world);
        e.lights2d.install(ctx.world);
    }
};

const empty_scene = ".{ .version = 1, .entities = .{} }";

test "2d lights: a soft lights graph loads, with and without a specular target" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "lights-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "lights_2d.zon", .embedded = @embedFile("lights_2d.zon") }));
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "lights_2d_specular.zon", .embedded = @embedFile("lights_2d_specular.zon") }));
}

test "2d lights: the components become the lights and occluder edges of the frame" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "lights-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = empty_scene } }, .assets = false, .audio = false });
    defer h.deinit();
    addLampAndWall(h.ctx.world);
    h.tick(1);
    h.ctx.world.runRenderHooks(1);
    const lights = h.ctx.gfx.lights.items;
    try std.testing.expectEqual(@as(usize, 1), lights.len);
    try std.testing.expectEqual(@as(f32, 640), lights[0].radius);
    try std.testing.expectEqual(@as(f32, 140), lights[0].pos.x);
    try std.testing.expectEqual(@as(f32, 1), lights[0].shadow);
    const edges = h.ctx.gfx.occluder_segments.items;
    try std.testing.expectEqual(@as(usize, 1), edges.len);
    try std.testing.expectEqual(@as(f32, -40), edges[0].a.x);
    try std.testing.expectEqual(@as(f32, 60), edges[0].a.y);
}
