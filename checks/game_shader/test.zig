const e = @import("enginex");
const shd = @import("shd_tinted");
const std = @import("std");

const gpa = std.testing.allocator;
const tinted = e.gfx.Program.of(shd, "tinted");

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
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("grade.amount", &v));
    try std.testing.expectEqual(@as(f32, 0.8), v[0]);
    try std.testing.expectEqual(@as(?u8, 3), h.ctx.gfx.getUniform("grade.tint", &v));
    try std.testing.expectEqual(@as(f32, 0.25), v[2]);
    try h.ctx.gfx.setUniform("grade.amount", 0.3);
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("grade.amount", &v));
    try std.testing.expectEqual(@as(f32, 0.3), v[0]);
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
    try std.testing.expect(e.rendergraph.host.setMaterialParam(host, material_name, "amount", &.{1.5}));
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("grade.amount", &v));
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
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("grade.amount", &v));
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
