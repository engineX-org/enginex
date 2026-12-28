const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: effect
const shd = @import("shd_mine");

const effects = [_]e.gfx.EffectDesc{.{
    .name = "mine",
    .kind = .fullscreen,
    .textures = &.{.{ .name = "src", .view = shd.VIEW_src }},
    .blocks = &.{
        .{ .stage = .vs, .slot = shd.UB_vs_params, .size = @sizeOf(shd.VsParams), .fields = &.{
            .{ .name = "flip", .offset = @offsetOf(shd.VsParams, "sys_flip"), .count = 1, .kind = .flip },
        } },
        .{ .stage = .fs, .slot = shd.UB_fs_params, .size = @sizeOf(shd.FsParams), .fields = &.{
            .{ .name = "strength", .offset = @offsetOf(shd.FsParams, "strength"), .count = 1, .default = .{ 0.5, 0, 0, 0 } },
        } },
    },
    .shader = shd.mineShaderDesc,
}};
// ANCHOR_END: effect

const Bare = struct {};

test "materials and shaders: a game's own effect is named by a pass and its field is set by name" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "mine-doc", .assets = false, .audio = false, .effects = &effects });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("materials_and_shaders_mine.zon") }));
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("grade.strength", &v));
    try std.testing.expectEqual(@as(f32, 0.5), v[0]);
    try h.ctx.gfx.setUniform("grade.strength", 0.8);
    try std.testing.expectError(error.UnknownUniform, h.ctx.gfx.setUniform("grade.flip", 1));
}

test "materials and shaders: a pass draws with a material and its parameters are uniforms of the pass" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "material-doc", .assets = false, .audio = false });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{
        .name = "render.zon",
        .embedded = @embedFile("materials_and_shaders.zon"),
        .materials = &.{.{ .name = "materials/post.material", .text = @embedFile("materials/post.material") }},
    }));
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?u8, 2), h.ctx.gfx.getUniform("post.hero_uv", &v));
    try std.testing.expectEqual(@as(f32, 0.6), v[1]);
    try h.ctx.gfx.setUniform("post.danger", 0.4);
}

fn loadError(name: []const u8, source: [:0]const u8, needle: []const u8) !void {
    const reg = e.rendergraph.effects.Registry.withBuiltins();
    var d: e.rendergraph.schema.Diag = .{};
    if (e.rendergraph.material.load(gpa, name, source, &reg, &d)) |loaded| {
        var m = loaded;
        m.deinit();
        return error.TestExpectedError;
    } else |err| try std.testing.expectEqual(error.InvalidMaterial, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        std.log.err("message did not contain '{s}':\n{s}", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "materials and shaders: a mesh material of the pbr program loads, and mistakes come with file, line and column" {
    const reg = e.rendergraph.effects.Registry.withBuiltins();
    var d: e.rendergraph.schema.Diag = .{};
    var brass = try e.rendergraph.material.load(gpa, "materials/brass.material", @embedFile("materials/brass.material"), &reg, &d);
    defer brass.deinit();
    try std.testing.expectEqual(@as(f32, 0.35), brass.get("roughness").?[0]);
    try std.testing.expectEqual(e.rendergraph.effects.Kind.mesh_static, brass.desc.kind);

    const post: [:0]const u8 = @embedFile("materials/post.material");
    const no_grain = try std.mem.replaceOwned(u8, gpa, post, "        .{ .name = \"grain\", .value = .{0.03} },\n", "");
    defer gpa.free(no_grain);
    const no_grain_z = try gpa.dupeSentinel(u8, no_grain, 0);
    defer gpa.free(no_grain_z);
    try loadError("post.material", no_grain_z, "post.material:2:15: error: parameter 'grain' of shader 'post' is missing");
    try loadError("post.material", ".{ .shader = \"post\", .params = .{ .{ .name = \"sys_time\", .value = .{1} } } }", "filled by the engine");
    try loadError("post.material", ".{ .shader = \"post\", .textures = .{ .{ .slot = \"noise\", .path = \"art/noise.png\" } } }", "has no texture 'noise' (textures: screen)");
    try loadError("post.material", ".{ .shader = \"post\", .layout = .quad }", "layout .quad needs the vertex inputs");
}
