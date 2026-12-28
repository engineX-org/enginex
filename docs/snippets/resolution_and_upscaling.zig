const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const materials = [_]e.rendergraph.host.EmbeddedFile{
    .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
    .{ .name = "materials/resample.material", .text = @embedFile("materials/resample.material") },
    .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
};

const Bare = struct {};

fn open(graph: [:0]const u8) !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "upscaling-doc", .assets = false, .audio = false });
    errdefer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph, .materials = &materials }));
    return h;
}

fn pixels(h: *e.app.Harness(Bare), target: []const u8) e.math.Size {
    const plan = &h.ctx.gfx.graphHost().?.plan;
    for (plan.targets) |t| if (std.mem.eql(u8, t.name, target)) return plan.slots[t.slot.?].size.pixels(1000, 600);
    return .{ .w = 0, .h = 0 };
}

test "resolution and upscaling: scaled targets follow the render scale, the window sized ones do not" {
    var h = try open(@embedFile("resolution_and_upscaling.zon"));
    defer h.deinit();
    try std.testing.expectEqual(e.math.Size{ .w = 1500, .h = 900 }, pixels(&h, "hdr"));
    try std.testing.expectEqual(e.math.Size{ .w = 1500, .h = 900 }, pixels(&h, "ldr_scene"));
    try std.testing.expectEqual(e.math.Size{ .w = 1000, .h = 600 }, pixels(&h, "ldr"));
    try std.testing.expectEqualDeep(e.gfx.Upscaler{ .render_scale = 1.5 }, h.ctx.gfx.upscaler());
    try std.testing.expect(h.ctx.gfx.setUpscalerSharpness(0.25));
    try std.testing.expectEqual(@as(?f32, 0.25), h.ctx.gfx.upscalerSharpness());
}

test "resolution and upscaling: the render scale is 0.25 to 4" {
    try std.testing.expectError(error.Unavailable, blk: {
        var h = try open(@embedFile("resolution_and_upscaling.zon"));
        defer h.deinit();
        break :blk h.ctx.gfx.setUpscaler(.{ .render_scale = 5 });
    });
}

test "resolution and upscaling: FSR2's quality picks the size of the scene targets" {
    var h = try open(@embedFile("resolution_and_upscaling_fsr2.zon"));
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 0), h.ctx.gfx.graphHost().?.plan.warnings.len);
    try std.testing.expectEqualDeep(e.gfx.Upscaler{ .fsr2 = .balanced }, h.ctx.gfx.upscaler());
    try std.testing.expectEqual(@as(i32, 588), pixels(&h, "hdr").w);
    try std.testing.expectEqual(e.math.Size{ .w = 1000, .h = 600 }, pixels(&h, "hdr_up"));
    try std.testing.expectEqual(@as(?f32, 0.5), h.ctx.gfx.upscalerSharpness());
}

test "resolution and upscaling: FSR2 at quality 0 takes the graph's render scale" {
    const text = try std.mem.replaceOwned(u8, gpa, @embedFile("resolution_and_upscaling_fsr2.zon"), ".{ .name = \"quality\", .value = .{2} }", ".{ .name = \"quality\", .value = .{0} }");
    defer gpa.free(text);
    const z = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(z);
    var h = try open(z);
    defer h.deinit();
    try std.testing.expectEqual(e.math.Size{ .w = 500, .h = 300 }, pixels(&h, "hdr"));
    try std.testing.expectEqualDeep(e.gfx.Upscaler{ .fsr2 = .custom }, h.ctx.gfx.upscaler());
}
