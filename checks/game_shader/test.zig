const e = @import("enginex");
const shd = @import("shd_tinted");
const shd_lens = @import("shd_lens");
const std = @import("std");

const gpa = std.testing.allocator;
const tinted = e.gfx.Program.of(shd, "tinted");
const lens = e.gfx.Program.of(shd_lens, "lens");
const wide = e.gfx.Program.of(shd_lens, "wide");

const graph: [:0]const u8 =
    \\.{
    \\    .layers = .{.{ .name = "world" }},
    \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }, .{ .name = "graded" } },
    \\    .passes = .{
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "grade", .kind = .{ .fullscreen = .{ .material = "materials/tinted.material", .inputs = .{.{ .slot = "src", .target = "scene" }}, .target = "graded" } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "graded" }} } } },
    \\    },
    \\}
;
const material: [:0]const u8 = ".{ .shader = \"tinted\", .params = .{ .{ .name = \"tint\", .value = .{ 1, 0.5, 0.25 } }, .{ .name = \"amount\", .value = .{0.8} } } }";
const material_name = "materials/tinted.material";

const Bare = struct {};

fn start() !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{tinted} });
    errdefer h.deinit();
    if (!h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph, .materials = &.{.{ .name = material_name, .text = material }} })) return error.TestUnexpectedResult;
    return h;
}

test "game shader: the build module holds the file and the text it includes" {
    try std.testing.expectEqualStrings("tinted.glsl", shd.glsl_file);
    try std.testing.expect(std.mem.find(u8, shd.glsl, "@include tinted_common.glsl") != null);
    try std.testing.expect(std.mem.find(u8, shd.glsl_included, "float amount;   // @range 0 2") != null);
    const block = tinted.info.blockNamed("fs_params").?;
    try std.testing.expectEqual(@as(u16, @offsetOf(shd.FsParams, "amount")), block.members[1].offset);
}

test "game shader: a material on the game's program loads at start and its parameters reach the pass" {
    var h = try start();
    defer h.deinit();
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.amount"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.8), v[0]);
    try std.testing.expectEqual(@as(usize, 3), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.tint"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.25), v[2]);
    try h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("grade.amount"), 0.3);
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.amount"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.3), v[0]);
}

const lens_graph: [:0]const u8 =
    \\.{
    \\    .layers = .{.{ .name = "world" }},
    \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }, .{ .name = "bent" } },
    \\    .passes = .{
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "lens", .kind = .{ .fullscreen = .{ .material = "materials/lens.material", .inputs = .{.{ .slot = "src", .target = "scene" }}, .target = "bent" } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "bent" }} } } },
    \\    },
    \\}
;
const lens_material: [:0]const u8 =
    \\.{ .shader = "lens", .params = .{
    \\    .{ .name = "warp", .value = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 } },
    \\    .{ .name = "rings", .value = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 } },
    \\    .{ .name = "weights", .value = .{ 0.25, 0, 0, 0, 0.75, 0, 0, 0 } },
    \\} }
;

test "game shader: a material's mat4 and array parameters take all their numbers, laid out as sokol-shdc lays out the block" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{lens} });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = lens_graph, .materials = &.{.{ .name = "materials/lens.material", .text = lens_material }} }));
    const block = h.ctx.gfx.graphHost().?.findMaterial("materials/lens.material").?.desc.blocks[1];
    try std.testing.expectEqual(@as(u16, @sizeOf(shd_lens.LensParams)), block.size);
    for (block.fields) |f| {
        inline for (.{ "sys_view", "sys_inv_view_proj", "sys_camera_pos", "sys_sun_dir", "warp", "rings", "weights" }) |name| {
            if (std.mem.eql(u8, f.name, name)) try std.testing.expectEqual(@as(u16, @offsetOf(shd_lens.LensParams, name)), f.offset);
        }
    }
    const gx = h.ctx.gfx;
    var v: [16]f32 = undefined;
    try std.testing.expectEqualSlices(f32, &e.math3d.Mat4.identity.m, try gx.getUniform(try gx.uniform("lens.warp"), &v));
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 }, try gx.getUniform(try gx.uniform("lens.rings"), &v));
    try std.testing.expectEqualSlices(f32, &.{ 0.25, 0, 0, 0, 0.75, 0, 0, 0 }, try gx.getUniform(try gx.uniform("lens.weights"), &v));
    try expectRefusedMaterial(&h, ".{ .shader = \"lens\", .params = .{ .{ .name = \"warp\", .value = .{ 1, 0, 0, 1 } } } }", "parameter 'warp' takes 16 numbers, got 4");
    try expectRefusedMaterial(&h, ".{ .shader = \"lens\", .params = .{ .{ .name = \"sys_view\", .value = .{1} } } }", "'sys_view' is filled by the engine");
}

test "game shader: a uniform's handle sets a mat4 and arrays, refuses a wrong size, and names the same field after a new plan" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{lens} });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = lens_graph, .materials = &.{.{ .name = "materials/lens.material", .text = lens_material }} }));
    const gx = h.ctx.gfx;
    const m3 = e.math3d;
    const warp = try gx.uniform("lens.warp");
    const rings = try gx.uniform("lens.rings");
    const weights = try gx.uniform("lens.weights");
    try std.testing.expectEqual(warp, try gx.uniform("lens.warp"));
    const moved = m3.Mat4.translation(m3.Vec3.v(1, 2, 3));
    try gx.setUniform(warp, moved);
    try gx.setUniform(rings, [_]m3.Vec4{ .{ .x = 1 }, .{ .y = 2 }, .{ .z = 3, .w = 4 } });
    try gx.setUniform(weights, [_]f32{ 0.5, 0, 0, 0, 1.5, 0, 0, 0 });
    try std.testing.expectError(error.WrongSize, gx.setUniform(warp, m3.Vec4{}));
    try std.testing.expectError(error.WrongSize, gx.setUniform(weights, 1));
    try std.testing.expectError(error.UnknownUniform, gx.uniform("lens.sys_view"));
    var v: [16]f32 = undefined;
    try std.testing.expectError(error.WrongSize, gx.getUniform(warp, v[0..4]));

    try std.testing.expect(gx.graphHost().?.setOutputs(&.{e.math.Rect.r(0, 0, 1, 1)}));
    try std.testing.expectEqualSlices(f32, &moved.m, try gx.getUniform(warp, &v));
    try std.testing.expectEqualSlices(f32, &.{ 1, 0, 0, 0, 0, 2, 0, 0, 0, 0, 3, 4 }, try gx.getUniform(rings, &v));
    try std.testing.expectEqualSlices(f32, &.{ 0.5, 0, 0, 0, 1.5, 0, 0, 0 }, try gx.getUniform(weights, &v));
}

const wide_material: [:0]const u8 = blk: {
    @setEvalBranchQuota(10_000);
    var t: []const u8 = ".{ .shader = \"wide\", .params = .{ .{ .name = \"taps\", .value = .{ 0";
    for (1..260 * 4) |_| t = t ++ ", 0";
    break :blk t ++ " } } } }";
};

test "game shader: a material whose uniform blocks the GPU backend cannot hold is refused, naming the backend and the figure" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{ lens, wide } });
    defer h.deinit();
    const reg = &h.ctx.gfx.registry;
    const buffer = 4 * 1024 * 1024;
    reg.uniform_limits = .of(.{ .backend = .GLCORE, .gl_vertex_components = 4096, .uniform_buffer_size = buffer });
    try expectRefusedMaterial(&h, wide_material, "the uniform blocks of the fragment stage of shader 'wide' are 4160 bytes, the engine's included; a stage on OpenGL holds 4096 (GL_MAX_FRAGMENT_UNIFORM_COMPONENTS, the 1024 floats OpenGL 4.1 guarantees)");
    reg.uniform_limits = .of(.{ .backend = .VULKAN, .vk_uniform_range = 256, .uniform_buffer_size = buffer });
    try expectRefusedMaterial(&h, lens_material, std.fmt.comptimePrint("uniform block 'lens_params' of shader 'lens' is {d} bytes; a block on Vulkan holds 256 (maxUniformBufferRange of the device)", .{@sizeOf(shd_lens.LensParams)}));
    reg.uniform_limits = .of(.{ .backend = .METAL_MACOS, .uniform_buffer_size = buffer });
    var d: e.rendergraph.schema.Diag = .{};
    var m = try e.rendergraph.material.load(gpa, "wide.material", wide_material, reg, &d);
    m.deinit();
}

fn expectRefusedMaterial(h: *e.app.Harness(Bare), text: [:0]const u8, needle: []const u8) !void {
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

test "game shader: a material on an unknown shader lists the game's programs with the engine's" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{tinted} });
    defer h.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    if (e.rendergraph.material.load(gpa, "m.material", ".{ .shader = \"nope\" }", &h.ctx.gfx.registry, &d)) |loaded| {
        var m = loaded;
        m.deinit();
        return error.TestExpectedError;
    } else |err| try std.testing.expectEqual(error.InvalidMaterial, err);
    std.testing.expect(std.mem.find(u8, d.message(), "unknown shader 'nope' (engine: builtin:composite builtin:post") != null and std.mem.find(u8, d.message(), "; game: tinted)") != null) catch |err| {
        e.log.err("message was: {s}", .{d.message()});
        return err;
    };
}

const game_post: e.gfx.Program = .{ .name = "post", .info = tinted.info, .shader = tinted.shader, .file = tinted.file };

test "game shader: a game program named like an engine one loads beside it, and a material picks each by name" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{game_post} });
    defer h.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    var game = try e.rendergraph.material.load(gpa, "game.material", ".{ .shader = \"post\", .params = .{ .{ .name = \"tint\", .value = .{ 1, 1, 1 } }, .{ .name = \"amount\", .value = .{0.5} } } }", &h.ctx.gfx.registry, &d);
    defer game.deinit();
    var engine = try e.rendergraph.material.load(gpa, "engine.material",
        \\.{ .shader = "builtin:post", .params = .{
        \\    .{ .name = "vignette", .value = .{0.5} }, .{ .name = "grain", .value = .{0.03} }, .{ .name = "danger", .value = .{0} },
        \\    .{ .name = "darkness", .value = .{0.2} }, .{ .name = "hero_uv", .value = .{ 0.5, 0.6 } }, .{ .name = "fringe", .value = .{0.0018} },
        \\} }
    , &h.ctx.gfx.registry, &d);
    defer engine.deinit();
    try std.testing.expectEqualStrings("post", game.desc.program);
    try std.testing.expectEqualStrings("tint", game.params[0].name);
    try std.testing.expectEqualStrings("builtin:post", engine.desc.program);
    try std.testing.expectEqualStrings("vignette", engine.params[0].name);
}

test "game shader: a game program named with the engine's prefix is refused, and so are two of one name" {
    try std.testing.expectError(error.ReservedName, e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{.{ .name = "builtin:post", .info = tinted.info, .shader = tinted.shader, .file = tinted.file }} }));
    try std.testing.expectError(error.DuplicateName, e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &.{ game_post, game_post } }));
}

test "game shader: the editor's Render Graph panel gets the parameters and hints of the game's program" {
    var h = try start();
    defer h.deinit();
    const host = h.ctx.gfx.graphHost().?;
    const m = host.findMaterial(material_name).?;
    try std.testing.expectEqual(@as(usize, 2), m.params.len);
    try std.testing.expectEqualStrings("tint", m.params[0].name);
    try std.testing.expect(m.params[0].hint.color);
    try std.testing.expectEqualStrings("amount", m.params[1].name);
    try std.testing.expect(m.params[1].hint.has_range);
    try std.testing.expectEqual(@as(f32, 2), m.params[1].hint.max);
    try std.testing.expect(host.setMaterialParam(.{ .material = material_name, .field = "amount", .vals = &.{1.5} }));
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.amount"), &v)).len);
    try std.testing.expectEqual(@as(f32, 1.5), v[0]);
}

test "game shader: shader hot reload watches the game's shaders folder with no setting, and a change there reloads the program and its material" {
    if (comptime !@hasField(e.Assets.Hot, "files")) return error.SkipZigTest;
    var h = try start();
    defer h.deinit();
    const watch = &h.ctx.assets.hot;
    watch.poll(h.ctx.gfx, 0);
    var path: ?[:0]const u8 = null;
    for (watch.files.items) |f| if (std.mem.endsWith(u8, f.path, "checks/game_shader/shaders/tinted.glsl")) {
        path = f.path;
    };
    try std.testing.expect(path != null);
    try std.testing.expectEqual(@as(usize, 0), watch.ring_count);

    const src = e.fileio.readFile(path.?).?;
    defer e.fileio.alloc.free(src);
    const common_path = try std.mem.concatWithSentinel(gpa, u8, &.{ std.Io.Dir.path.dirname(path.?).?, "/tinted_common.glsl" }, 0);
    defer gpa.free(common_path);
    const common = e.fileio.readFile(common_path).?;
    defer e.fileio.alloc.free(common);
    const edited = try std.mem.replaceOwned(u8, gpa, common, "@range 0 2", "@range 0 4");
    defer gpa.free(edited);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var d: e.rendergraph.schema.Diag = .{};
    const file = try e.rendergraph.reflect.parse(.{ .arena = arena.allocator(), .file = "tinted.glsl", .included = edited, .src = src, .d = &d });

    const host = h.ctx.gfx.graphHost().?;
    try e.rendergraph.reload.updatePrograms(host, &.{.{ .name = "tinted", .info = file.find("tinted").?, .shader = null, .file = "tinted.glsl" }});
    try std.testing.expectEqual(@as(f32, 4), host.findMaterial(material_name).?.params[1].hint.max);
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("grade.amount"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.8), v[0]);
}

const many = 40;

const many_programs = blk: {
    var list: [many]e.gfx.Program = undefined;
    for (&list, 0..) |*p, i| p.* = .{ .name = std.fmt.comptimePrint("tinted_{d}", .{i}), .info = tinted.info, .shader = tinted.shader, .file = tinted.file };
    break :blk list;
};

const reloaded_programs = blk: {
    var list: [many]e.gfx.Program = undefined;
    for (&list, 0..) |*p, i| p.* = .{ .name = std.fmt.comptimePrint("reloaded_{d}", .{i}), .info = tinted.info, .shader = null, .file = tinted.file };
    break :blk list;
};

const many_materials = blk: {
    var list: [many]e.rendergraph.host.EmbeddedFile = undefined;
    for (&list, 0..) |*f, i| f.* = .{
        .name = std.fmt.comptimePrint("materials/tinted_{d}.material", .{i}),
        .text = std.fmt.comptimePrint(".{{ .shader = \"tinted_{d}\", .params = .{{ .{{ .name = \"tint\", .value = .{{ 1, 1, 1 }} }}, .{{ .name = \"amount\", .value = .{{{d}}} }} }} }}", .{ i, i }),
    };
    break :blk list;
};

test "game shader: a game registers as many programs and materials as it has, and an effect or program found before still reads the same one" {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "game-shader-test", .assets = false, .audio = false, .shaders = &([_]e.gfx.Program{tinted} ++ many_programs) });
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph, .materials = &([_]e.rendergraph.host.EmbeddedFile{.{ .name = material_name, .text = material }} ++ many_materials) }));
    const reg = &h.ctx.gfx.registry;
    const first = h.ctx.gfx.effectDesc(reg.find(material_name).?);
    const program = reg.findProgram("tinted").?;
    const capacity = reg.effects.capacity;
    for (many_materials) |f| try std.testing.expect(h.ctx.gfx.ensureMaterial(f.name) != null);
    try std.testing.expect(reg.effects.items.len > capacity);
    const programs_capacity = reg.programs.capacity;
    for (reloaded_programs) |p| try reg.addProgram(p);
    try std.testing.expect(reg.programs.items.len > programs_capacity);
    try std.testing.expectEqualStrings(material_name, first.name);
    try std.testing.expectEqualStrings("tinted", first.programName());
    try std.testing.expectEqualStrings("tinted", program.name);
    try std.testing.expectEqual(tinted.info, program.info);
    const last = h.ctx.gfx.graphHost().?.findMaterial(many_materials[many - 1].name).?;
    try std.testing.expectEqualStrings("tinted_39", last.file.shader);
    try std.testing.expectEqual(@as(f32, 39), last.get("amount").?[0]);
}
