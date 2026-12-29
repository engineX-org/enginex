const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const materials = [_]e.rendergraph.host.EmbeddedFile{
    .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
    .{ .name = "materials/taa.material", .text = @embedFile("materials/taa.material") },
    .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
};

const Bare = struct {};

fn open(graph: [:0]const u8) !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "antialiasing-doc", .assets = false, .audio = false });
    errdefer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph, .materials = &materials }));
    return h;
}

fn warnings(h: *e.app.Harness(Bare)) []const []const u8 {
    return h.ctx.gfx.graphHost().?.plan.warnings;
}

fn expectRefused(graph: [:0]const u8, old: []const u8, new: []const u8, needle: []const u8) !void {
    const text = try std.mem.replaceOwned(u8, gpa, graph, old, new);
    defer gpa.free(text);
    try std.testing.expect(!std.mem.eql(u8, text, graph));
    const z = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(z);
    var reg = try e.rendergraph.effects.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    if (e.rendergraph.host.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = z, .materials = &materials }, &.{e.math.Rect.r(0, 0, 1, 1)}, &d)) |loaded| {
        var host = loaded;
        host.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        std.log.err("message did not contain '{s}':\n{s}", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

const msaa_graph: [:0]const u8 = @embedFile("antialiasing.zon");
const taa_graph: [:0]const u8 = @embedFile("antialiasing_taa.zon");

test "antialiasing: MSAA and FXAA together, FXAA reads as the mode, MSAA without it" {
    var h = try open(msaa_graph);
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 0), warnings(&h).len);
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.fxaa, h.ctx.gfx.antialiasing());
    try h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("fxaa.subpix"), 0.5);
    try h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("fxaa.search_steps"), 8);
    try std.testing.expect(h.ctx.gfx.setPassEnabled(.{ .name = "fxaa", .on = false }));
    try std.testing.expectEqualDeep(e.gfx.Antialiasing{ .msaa = 4 }, h.ctx.gfx.antialiasing());
}

test "antialiasing: only canvas and scene3d passes draw into a multisampled target, and multisampled depth is not read" {
    try expectRefused(msaa_graph, ".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .samples = 4 }", "only canvas and scene3d passes can");
    try expectRefused(msaa_graph, ".inputs = .{.{ .slot = \"hdr\", .target = \"hdr\" }}", ".inputs = .{.{ .slot = \"hdr\", .target = \"depth\" }}", "multisampled depth target");
    try expectRefused(msaa_graph, ".clear = .{ 1, 0, 0, 0 }, .samples = 4", ".clear = .{ 1, 0, 0, 0 }, .samples = 3", "samples must be 1, 2, 4 or 8");
}

test "antialiasing: TAA alone plans without a warning, and FXAA after it is warned about" {
    var h = try open(taa_graph);
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 0), warnings(&h).len);
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.taa, h.ctx.gfx.antialiasing());
    try std.testing.expect(h.ctx.gfx.setPassEnabled(.{ .name = "fxaa", .on = true }));
    try std.testing.expectEqual(@as(usize, 1), warnings(&h).len);
    try std.testing.expect(std.mem.find(u8, warnings(&h)[0], "FXAA after temporal antialiasing") != null);
}

test "antialiasing: the temporal pass needs a velocity target that a velocity stage wrote" {
    try expectRefused(taa_graph, ".{ .slot = \"velocity\", .target = \"velocity\" }", ".{ .slot = \"velocity\", .target = \"hdr\" }", "velocity");
}

test "antialiasing: an SMAA present pass on a 3D and on a 2D graph" {
    var h = try open(@embedFile("antialiasing_smaa.zon"));
    defer h.deinit();
    try std.testing.expectEqualDeep(e.gfx.Antialiasing{ .smaa = .ultra }, h.ctx.gfx.antialiasing());
    try h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("smaa.edge_threshold"), 0.1);
    var h2 = try open(@embedFile("antialiasing_2d.zon"));
    defer h2.deinit();
    try std.testing.expectEqualDeep(e.gfx.Antialiasing{ .smaa = .high }, h2.ctx.gfx.antialiasing());
}

test "antialiasing: SMAA reads a single-sample rgba8 image" {
    try expectRefused(@embedFile("antialiasing_smaa.zon"), ".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .format = .rgba16f }", "rgba8");
}
