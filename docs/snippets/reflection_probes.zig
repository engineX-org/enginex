const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const scene_files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/probes.scene\" }" }, .{ .path = "scenes/probes.scene", .bytes = @embedFile("reflection_probes.scene") } };

const Bare = struct {};

test "reflection probes: the probe of the page's scene keeps its box, and its fields keep the defaults of the table" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "probe-doc", .files = &scene_files, .assets = false, .audio = false });
    defer h.deinit();
    var probes = h.ctx.world.query(.{e.render3d.ReflectionProbe3D}).chunks();
    const p = probes.next().?.slice(e.render3d.ReflectionProbe3D)[0];
    try std.testing.expectEqual(@as(f32, 6), p.extents.x);
    try std.testing.expect(p.box_projection);
    try std.testing.expectEqual(e.render3d.probe.Capture.once, p.capture);
    try std.testing.expectEqual(e.render3d.probe.Ambient.environment, p.ambient);
    try std.testing.expectEqual(@as(u32, 128), p.resolution);
    try std.testing.expectEqual(@as(f32, 100), p.max_distance);
    try std.testing.expectEqual(@as(u32, 0xfffff), p.cull_mask);
    try std.testing.expect(!p.interior);
}
