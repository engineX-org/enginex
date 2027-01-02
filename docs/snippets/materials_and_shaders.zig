const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: program
const shd = @import("shd_mine");

pub const options: e.app.Options = .{
    .name = "mine",
    .shaders = &.{e.gfx.Program.of(shd, "mine")},
};
// ANCHOR_END: program

// ANCHOR: mesh
const shd_swell = @import("shd_swell");

pub const sea_options: e.app.Options = .{
    .name = "sea",
    .shaders = &.{ e.gfx.Program.of(shd_swell, "swell"), e.gfx.Program.of(shd_swell, "swell_depth"), e.gfx.Program.of(shd_swell, "swell_velocity") },
};
// ANCHOR_END: mesh

const Bare = struct {};

test "materials and shaders: a mesh material on the game's own program with waves names its depth and velocity programs" {
    var o = sea_options;
    o.assets = false;
    o.audio = false;
    var h = try e.app.Harness(Bare).init(gpa, o);
    defer h.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    var sea = try e.rendergraph.material.load(gpa, "materials/swell.material", @embedFile("materials/swell.material"), &h.ctx.gfx.registry, &d);
    defer sea.deinit();
    try std.testing.expectEqual(e.rendergraph.effects.Kind.mesh_static, sea.desc.kind);
    try std.testing.expectEqualStrings("swell_depth", sea.desc.depth_program);
    try std.testing.expectEqual(@as(f32, 0.1), sea.get("height").?[0]);
}

test "materials and shaders: a material on the game's own shader is drawn by a pass, and its parameter is a uniform of the pass" {
    var o = options;
    o.assets = false;
    o.audio = false;
    var h = try e.app.Harness(Bare).init(gpa, o);
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{
        .name = "render.zon",
        .embedded = @embedFile("materials_and_shaders_mine.zon"),
        .materials = &.{.{ .name = "materials/mine.material", .text = @embedFile("materials/mine.material") }},
    }));
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.strength"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.5), v[0]);
    try h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("grade.strength"), 0.8);
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.strength"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.8), v[0]);
    try std.testing.expectError(error.UnknownUniform, h.ctx.gfx.uniform("grade.sys_flip"));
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
    try std.testing.expectEqual(@as(usize, 2), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("post.hero_uv"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.6), v[1]);
    try h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("post.danger"), 0.4);
}

// ANCHOR: live
const Rain = struct {
    roughness: e.gfx.Gfx.Uniform,

    fn init(gx: *e.gfx.Gfx) !Rain {
        return .{ .roughness = try gx.uniform("materials/brass.material.roughness") };
    }

    fn wet(r: Rain, gx: *e.gfx.Gfx, amount: f32) !void {
        try gx.setUniform(r.roughness, 0.35 + (0.1 - 0.35) * amount);
    }
};
// ANCHOR_END: live

test "materials and shaders: setUniform sets a material's parameter by its path for what draws with it, and a Save keeps the file's value" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "material-doc", .assets = false, .audio = false });
    defer h.deinit();
    const gx = h.ctx.gfx;
    try std.testing.expect(gx.setupHeadless(.{
        .name = "render.zon",
        .embedded = @embedFile("materials_and_shaders.zon"),
        .materials = &.{
            .{ .name = "materials/post.material", .text = @embedFile("materials/post.material") },
            .{ .name = "materials/brass.material", .text = @embedFile("materials/brass.material") },
        },
    }));
    const rain = try Rain.init(gx);
    try rain.wet(gx, 1);
    var v: [4]f32 = undefined;
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), (try gx.getUniform(rain.roughness, &v))[0], 1e-6);
    const brass = gx.graphHost().?.findMaterial("materials/brass.material").?;
    try std.testing.expectEqual(@as(f32, 0.35), brass.get("roughness").?[0]);
    const effect = gx.effectDesc(gx.ensureMaterial("materials/brass.material").?);
    var drawn: f32 = 0;
    for (effect.blocks) |b| for (b.fields) |f| if (std.mem.eql(u8, f.name, "roughness")) {
        drawn = f.default[0];
    };
    try std.testing.expectApproxEqAbs(@as(f32, 0.1), drawn, 1e-6);

    try gx.setUniform(try gx.uniform("materials/post.material.danger"), 0.7);
    try std.testing.expectEqual(@as(f32, 0.7), (try gx.getUniform(try gx.uniform("post.danger"), &v))[0]);
    try std.testing.expectError(error.WrongSize, gx.setUniform(rain.roughness, [2]f32{ 0, 1 }));
    try std.testing.expectError(error.UnknownUniform, gx.uniform("materials/brass.material.shine"));
}

fn loadError(name: []const u8, source: [:0]const u8, needle: []const u8) !void {
    var reg = try e.rendergraph.effects.Registry.withBuiltins(gpa);
    defer reg.deinit();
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
    var reg = try e.rendergraph.effects.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    var brass = try e.rendergraph.material.load(gpa, "materials/brass.material", @embedFile("materials/brass.material"), &reg, &d);
    defer brass.deinit();
    try std.testing.expectEqual(@as(f32, 0.35), brass.get("roughness").?[0]);
    try std.testing.expectEqual(e.rendergraph.effects.Kind.mesh_static, brass.desc.kind);

    var shore = try e.rendergraph.material.load(gpa, "materials/shore.material", @embedFile("materials/shore.material"), &reg, &d);
    defer shore.deinit();
    try std.testing.expectEqual(@as(f32, 120), shore.get("detail_scale").?[0]);
    try std.testing.expectEqualSlices(f32, &.{ 15, 40 }, shore.get("detail_fade").?);
    for (shore.desc.textures) |t| if (e.rendergraph.effects.detailTexture(t.name) != null) try std.testing.expect(t.fixed.len > 0);

    const post: [:0]const u8 = @embedFile("materials/post.material");
    const no_grain = try std.mem.replaceOwned(u8, gpa, post, "        .{ .name = \"grain\", .value = .{0.03} },\n", "");
    defer gpa.free(no_grain);
    const no_grain_z = try gpa.dupeSentinel(u8, no_grain, 0);
    defer gpa.free(no_grain_z);
    try loadError("post.material", no_grain_z, "post.material:2:15: error: parameter 'grain' of shader 'builtin:post' is missing");
    try loadError("post.material", ".{ .shader = \"builtin:post\", .params = .{ .{ .name = \"sys_time\", .value = .{1} } } }", "filled by the engine");
    try loadError("post.material", ".{ .shader = \"builtin:post\", .textures = .{ .{ .slot = \"noise\", .path = \"art/noise.png\" } } }", "has no texture 'noise' (textures: screen)");
    try loadError("post.material", ".{ .shader = \"builtin:post\", .layout = .quad }", "layout .quad needs the vertex inputs");
}
