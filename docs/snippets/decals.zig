const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const scene_files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/decals.scene\" }" }, .{ .path = "scenes/decals.scene", .bytes = @embedFile("decals.scene") } };

const Bare = struct {};

test "decals: the decal of the page's scene keeps its box, and its fields keep the defaults of the table" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "decal-doc", .files = &scene_files, .assets = false, .audio = false });
    defer h.deinit();
    var decals = h.ctx.world.query(.{e.render3d.Decal}).chunks();
    const d = decals.next().?.slice(e.render3d.Decal)[0];
    try std.testing.expectEqual(@as(f32, 2.6), d.size.x);
    try std.testing.expectEqual(@as(f32, 1), d.emission_energy);
    try std.testing.expectEqual(@as(f32, 0.3), d.upper_fade);
    try std.testing.expectEqual(@as(f32, 0.3), d.lower_fade);
    try std.testing.expectEqual(@as(f32, 40), d.distance_fade_begin);
    try std.testing.expectEqual(@as(u32, 0xfffff), d.mask);
    try std.testing.expect(!d.distance_fade);
}
