const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const mesh2d = e.mesh2d;

// ANCHOR: trim
fn drawTrimmed(alloc: std.mem.Allocator, cv: *e.gfx.Canvas, tex: *const e.gfx.Texture, rgba: []const u8, w: u32, h: u32) !mesh2d.Mesh {
    const mesh = try mesh2d.trim(alloc, rgba, w, h, .{});
    cv.mesh(tex, .clamp, mesh.vertices, mesh.indices);
    return mesh;
}
// ANCHOR_END: trim

// ANCHOR: draw
fn drawMeshes(ctx: *e.app.Ctx, alpha: f32) void {
    mesh2d.draw(.{ .world = ctx.world, .assets = ctx.assets, .cv = ctx.gfx.layer("world"), .normals = ctx.gfx.tryLayer("normals", 0), .alpha = alpha });
}
// ANCHOR_END: draw

fn plate(rgba: []u8, w: u32) void {
    @memset(rgba, 0);
    const h = rgba.len / 4 / w;
    for (4..h - 4) |y| for (4..w - 4) |x| {
        rgba[(y * w + x) * 4 + 3] = 255;
    };
}

test "2d meshes: a trimmed sprite keeps every texel a linear sampler reads, without overlap, and is smaller than its quad" {
    var rgba: [32 * 16 * 4]u8 = undefined;
    plate(&rgba, 32);
    var cv: e.gfx.Canvas = .{};
    defer cv.deinit();
    const tex: e.gfx.Texture = .{ .w = 32, .h = 16 };
    var mesh = try drawTrimmed(gpa, &cv, &tex, &rgba, 32, 16);
    defer mesh.deinit(gpa);
    try std.testing.expect(mesh.triangleCount() > 0);
    try std.testing.expect(mesh.area() < 32 * 16);
    try std.testing.expectEqual(mesh.vertices.len, cv.verts.items.len);
    try std.testing.expectEqual(mesh.indices.len, cv.indices.items.len);
    const gaps = try mesh2d.coverageGaps(.{ .a = gpa, .mesh = mesh, .rgba = &rgba, .w = 32, .h = 16, .alpha_threshold = 0 });
    try std.testing.expectEqual(@as(u64, 0), gaps.missed);
    try std.testing.expectEqual(@as(u64, 0), gaps.doubled);
}

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.transform.install2D(ctx.world);
    }
};

const scene =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{
    \\        .Transform2D = .{ .pos = .{ 10, 20 } },
    \\        .Mesh2D = .{ .vertices = .{ .{ .pos = .{ 0, 0 }, .uv = .{ 0, 0 } }, .{ .pos = .{ 8, 0 }, .uv = .{ 1, 0 } }, .{ .pos = .{ 0, 8 }, .uv = .{ 0, 1 } } }, .indices = .{ 0, 1, 2 }, .z = 3 },
    \\    } },
    \\} }
;

test "2d meshes: a Mesh2D of a scene is drawn at its entity by one draw call per canvas" {
    var h = try e.app.Harness(Game).init(gpa, .{ .name = "meshes-2d-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = scene } }, .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("lights_2d.zon") }));
    const cv = h.ctx.gfx.layer("world");
    cv.reset();
    drawMeshes(h.ctx, 1);
    try std.testing.expectEqual(@as(usize, 3), cv.verts.items.len);
    try std.testing.expectEqual(@as(f32, 18), cv.verts.items[1].x);
    try std.testing.expectEqual(@as(f32, 28), cv.verts.items[2].y);
}
