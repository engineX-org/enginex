const e = @import("enginex");
const shd = @import("shd_ripple");
const std = @import("std");

const gpa = std.testing.allocator;
const ripple = e.gfx.Program.of(shd, "ripple");
const programs = [_]e.gfx.Program{ ripple, e.gfx.Program.of(shd, "ripple_depth"), e.gfx.Program.of(shd, "ripple_velocity"), e.gfx.Program.of(shd, "flat"), e.gfx.Program.of(shd, "clash") };

const graph: [:0]const u8 =
    \\.{
    \\    .targets = .{
    \\        .{ .name = "depth", .format = .depth, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .clear = .{ 0, 0, 0, 1 } },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "prepass", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = "depth" } } },
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .material = "materials/ripple.material" } } },
    \\        .{ .name = "transparent", .kind = .{ .scene3d = .{ .stage = .transparent_pass, .color = "hdr", .depth = "depth", .material = "materials/ripple.material", .scene_copy = true } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr" }} } } },
    \\    },
    \\}
;

const material_name = "materials/ripple.material";
const material: [:0]const u8 =
    \\.{
    \\    .shader = "ripple",
    \\    .layout = .static_mesh,
    \\    .textures = .{.{ .slot = "foam", .path = "white.png", .sampler = .{ .filter = .nearest, .wrap = .repeat } }},
    \\    .params = .{ .{ .name = "height", .value = .{0.25} }, .{ .name = "tint", .value = .{ 1, 0.5, 0.25 } } },
    \\    .depth_shader = "ripple_depth",
    \\    .velocity_shader = "ripple_velocity",
    \\}
;

const Bare = struct {};

fn start() !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "mesh-shader-test", .assets = false, .audio = false, .shaders = &programs });
    errdefer h.deinit();
    if (!h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph, .materials = &.{.{ .name = material_name, .text = material }} })) return error.TestUnexpectedResult;
    return h;
}

fn expectRefused(h: *e.app.Harness(Bare), text: [:0]const u8, needle: []const u8) !void {
    var d: e.rendergraph.schema.Diag = .{};
    if (e.rendergraph.material.load(gpa, "m.material", text, &h.ctx.gfx.registry, &d)) |loaded| {
        var m = loaded;
        m.deinit();
        return error.TestExpectedError;
    } else |err| try std.testing.expectEqual(error.InvalidMaterial, err);
    std.testing.expect(std.mem.find(u8, d.message(), needle) != null) catch |err| {
        e.log.err("message was: {s}", .{d.message()});
        return err;
    };
}

test "mesh shader: a graph's mesh passes draw with a game's program that moves vertices, its depth and velocity programs named, its parameters set, the camera fields and samplers its own, a sampler that reads only base_tex taking the model's" {
    var h = try start();
    defer h.deinit();
    const host = h.ctx.gfx.graphHost().?;
    const m = host.findMaterial(material_name).?;
    try std.testing.expectEqualStrings("ripple_depth", m.desc.depth_program);
    try std.testing.expectEqualStrings("ripple_velocity", m.desc.velocity_program);
    try std.testing.expectEqual(e.rendergraph.effects.Kind.mesh_static, m.desc.kind);
    try std.testing.expectEqual(@as(f32, 0.25), m.get("height").?[0]);
    try std.testing.expectEqual(@as(f32, 0.5), m.get("tint").?[1]);
    try std.testing.expect(m.params[0].hint.has_range);
    try std.testing.expect(m.params[1].hint.color);
    try std.testing.expectEqual(@as(usize, 0), host.plan.warnings.len);
    var filled: usize = 0;
    for (m.desc.blocks) |b| for (b.fields) |f| switch (f.kind) {
        .view, .inv_view_proj, .camera_pos, .sun_dir => filled += 1,
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 4), filled);
    try std.testing.expectEqual(@as(usize, 2), m.desc.samplers.len);
    try std.testing.expectEqual(@as(?e.rendergraph.effects.Sampler, null), m.desc.samplers[0].sampler);
    try std.testing.expectEqual(@as(?u8, 0), m.desc.samplers[0].model_texture);
    try std.testing.expectEqual(@as(u8, 7), m.desc.samplers[1].slot);
    try std.testing.expectEqual(e.rendergraph.effects.Sampler{ .filter = .nearest, .wrap = .repeat }, m.desc.samplers[1].sampler.?);
    try std.testing.expectEqual(@as(?u8, null), m.desc.samplers[1].model_texture);
}

test "mesh shader: a program on the engine's vertex stage needs no depth or velocity program" {
    var h = try start();
    defer h.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    var m = try e.rendergraph.material.load(gpa, "flat.material",
        \\.{ .shader = "flat", .layout = .static_mesh, .textures = .{.{ .slot = "foam", .path = "white.png" }}, .params = .{ .{ .name = "tint", .value = .{ 1, 1, 1 } } } }
    , &h.ctx.gfx.registry, &d);
    defer m.deinit();
    try std.testing.expectEqualStrings("", m.desc.depth_program);
}

test "mesh shader: a program with its own vertex stage and no depth or velocity program is refused, naming the field" {
    var h = try start();
    defer h.deinit();
    const base =
        \\.{ .shader = "ripple", .layout = .static_mesh, .textures = .{.{ .slot = "foam", .path = "white.png" }},
        \\    .params = .{ .{ .name = "height", .value = .{0.25} }, .{ .name = "tint", .value = .{ 1, 1, 1 } } },
    ;
    try expectRefused(&h, base ++ " .velocity_shader = \"ripple_velocity\" }", "has its own vertex stage 'vs', which may move the vertices: give .depth_shader");
    try expectRefused(&h, base ++ " .depth_shader = \"ripple_depth\" }", "give .velocity_shader");
    try expectRefused(&h, base ++ " .depth_shader = \"nope\", .velocity_shader = \"ripple_velocity\" }", "unknown depth_shader 'nope' (game: ripple ripple_depth ripple_velocity flat clash)");
}

test "mesh shader: a texture on a binding of the engine's, or a texture without an image, is refused" {
    var h = try start();
    defer h.deinit();
    try expectRefused(&h, ".{ .shader = \"clash\", .layout = .static_mesh, .textures = .{.{ .slot = \"speckle\", .path = \"white.png\" }} }", "texture 'speckle' of shader 'clash' has binding 5, which the engine's 'sys_cl_tex' holds");
    try expectRefused(&h, ".{ .shader = \"flat\", .layout = .static_mesh, .params = .{ .{ .name = \"tint\", .value = .{ 1, 1, 1 } } } }", "texture 'foam' of shader 'flat' has no image");
}

test "mesh shader: a depth or velocity program belongs to a mesh material" {
    var h = try start();
    defer h.deinit();
    try expectRefused(&h, ".{ .shader = \"builtin:post\", .depth_shader = \"ripple_depth\", .params = .{ .{ .name = \"vignette\", .value = .{0.5} }, .{ .name = \"grain\", .value = .{0.03} }, .{ .name = \"danger\", .value = .{0} }, .{ .name = \"darkness\", .value = .{0.2} }, .{ .name = \"hero_uv\", .value = .{ 0.5, 0.6 } }, .{ .name = \"fringe\", .value = .{0.0018} } } }", "a depth or velocity shader is for a .static_mesh material");
}
