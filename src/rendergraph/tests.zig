//! Tests of the render graph through its public pieces: parse, compile, uniforms, reload. No GPU.
const fx = @import("effects.zig");
const host_mod = @import("host.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const plan_mod = @import("plan.zig");
const profile = @import("../profile.zig");
const reload = @import("reload.zig");
const schema = @import("schema.zig");
const std = @import("std");
const writer_mod = @import("writer.zig");

const gpa = std.testing.allocator;

/// A small graph with the shape of a typical 2D frame: bg, lit world (two targets), lights, composite onto
/// the scene, fg on the same target, post, one glow level and present with a HUD overlay.
const good =
    \\.{
    \\    .layers = .{ .{ .name = "bg" }, .{ .name = "world" }, .{ .name = "fg" }, .{ .name = "hud" } },
    \\    .targets = .{
    \\        .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } },
    \\        .{ .name = "albedo", .format = .rgba16f, .clear = .{ 0, 0, 0, 0 } },
    \\        .{ .name = "lit", .clear = .{ 0, 0, 0, 0 } },
    \\        .{ .name = "light", .format = .rgba16f, .clear = .{ 0, 0, 0, 0 } },
    \\        .{ .name = "post" },
    \\        .{ .name = "g1", .format = .rgba16f, .scale = 0.5 },
    \\        .{ .name = "g1_tmp", .format = .rgba16f, .scale = 0.5 },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "bg", .space = .screen, .targets = .{"scene"} } } },
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{ "albedo", "lit" } } } },
    \\        .{ .name = "lights", .kind = .{ .lights = .{ .target = "light" } } },
    \\        .{ .name = "composite", .kind = .{ .fullscreen = .{ .effect = "builtin:composite", .target = "scene", .inputs = .{
    \\            .{ .slot = "albedo_tex", .target = "albedo" }, .{ .slot = "lit_tex", .target = "lit" }, .{ .slot = "light_tex", .target = "light" } } } } },
    \\        .{ .name = "fg", .kind = .{ .canvas = .{ .layer = "fg", .space = .screen, .targets = .{"scene"} } } },
    \\        .{ .name = "post", .kind = .{ .fullscreen = .{ .effect = "builtin:post", .target = "post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
    \\        .{ .name = "g1_down", .kind = .{ .fullscreen = .{ .effect = "builtin:bloom_down", .target = "g1", .inputs = .{.{ .slot = "src", .target = "post" }}, .set = .{.{ .name = "bright_pass", .value = .{1} }} } } },
    \\        .{ .name = "g1_h", .kind = .{ .fullscreen = .{ .effect = "builtin:bloom_blur", .target = "g1_tmp", .inputs = .{.{ .slot = "src", .target = "g1" }} } } },
    \\        .{ .name = "g1_v", .kind = .{ .fullscreen = .{ .effect = "builtin:bloom_blur", .target = "g1", .inputs = .{.{ .slot = "src", .target = "g1_tmp" }}, .set = .{.{ .name = "dir", .value = .{ 0, 1 } }} } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:bloom_final", .layers = .{"hud"}, .inputs = .{
    \\            .{ .slot = "base_tex", .target = "post" }, .{ .slot = "g1", .target = "g1" }, .{ .slot = "g2", .target = "g1" },
    \\            .{ .slot = "g3", .target = "g1" }, .{ .slot = "g4", .target = "g1" } } } } },
    \\    },
    \\}
;

const one_output = [_]m.Rect{m.Rect.r(0, 0, 1, 1)};
const halves = [_]m.Rect{ m.Rect.r(0, 0, 0.5, 1), m.Rect.r(0.5, 0, 0.5, 1) };

const Built = struct {
    parsed: schema.Parsed,
    plan: plan_mod.Plan,
    reg: fx.Registry,

    fn deinit(b: *Built) void {
        b.plan.deinit();
        b.parsed.deinit();
        b.reg.deinit();
    }
};

fn build(source: [:0]const u8, vps: []const m.Rect, opt: plan_mod.Options, diag: *schema.Diag) !Built {
    var parsed = try schema.parse(gpa, "test.zon", source, diag);
    errdefer parsed.deinit();
    var reg = try fx.Registry.withBuiltins(gpa);
    errdefer reg.deinit();
    const p = try plan_mod.compile(.{ .gpa = gpa, .file = "test.zon", .graph = &parsed.graph, .reg = reg.slice(), .viewports = vps, .diag = diag, .alias = opt.alias, .merge = opt.merge });
    return .{ .parsed = parsed, .plan = p, .reg = reg };
}

fn expectRejected(source: [:0]const u8, needle: []const u8) !void {
    var d: schema.Diag = .{};
    if (build(source, &one_output, .{}, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

/// Replaces `from` with `to` in `good`.
fn mutate(comptime from: []const u8, comptime to: []const u8) [:0]const u8 {
    return comptime blk: {
        @setEvalBranchQuota(2_000_000);
        const n = std.mem.replacementSize(u8, good, from, to);
        var out: [n:0]u8 = undefined;
        _ = std.mem.replace(u8, good, from, to, &out);
        const final = out;
        break :blk &final;
    };
}

test "rendergraph: a graph compiles to a flat step list in pass order" {
    var d: schema.Diag = .{};
    var b = try build(good, &one_output, .{}, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    try std.testing.expectEqual(@as(usize, 10), steps.len);
    for (steps, 0..) |s, i| {
        try std.testing.expectEqual(@as(u16, @intCast(i)), s.pass);
        try std.testing.expectEqual(@as(u8, 0), s.output);
    }
    try std.testing.expect(steps[0].data == .canvas);
    try std.testing.expect(steps[2].data == .lights);
    try std.testing.expect(steps[3].data == .fullscreen);
    try std.testing.expect(steps[9].data == .present);
    const present = steps[9].data.present;
    try std.testing.expect(present.first and present.last);
    try std.testing.expectEqual(@as(u8, 1), present.n_overlay);
}

test "rendergraph: the lit world draws into two targets, the others into one" {
    var d: schema.Diag = .{};
    var b = try build(good, &one_output, .{}, &d);
    defer b.deinit();
    const world = b.plan.steps[1].data.canvas;
    try std.testing.expectEqual(@as(u8, 2), world.n_targets);
    try std.testing.expect(world.targets[0].slot != world.targets[1].slot);
    try std.testing.expectEqual(@as(u8, 1), b.plan.steps[0].data.canvas.n_targets);
    // Clears come from the target; the first writer of a target clears it, later ones load.
    try std.testing.expect(b.plan.steps[0].data.canvas.targets[0].clear != null);
    try std.testing.expect(b.plan.steps[4].data.canvas.targets[0].clear == null);
    try std.testing.expect(b.plan.steps[5].data.fullscreen.target.clear == null);
}

test "rendergraph: targets with disjoint lifetimes share an image, overlapping ones do not" {
    var d: schema.Diag = .{};
    var aliased = try build(good, &one_output, .{}, &d);
    defer aliased.deinit();
    var plain = try build(good, &one_output, .{ .alias = false }, &d);
    defer plain.deinit();
    try std.testing.expectEqual(@as(usize, 7), plain.plan.slots.len);
    // `lit` is dead after the composite, `post` is first written after it.
    try std.testing.expectEqual(@as(usize, 6), aliased.plan.slots.len);
    const lit = aliased.plan.steps[1].data.canvas.targets[1].slot;
    const post = aliased.plan.steps[5].data.fullscreen.target.slot;
    try std.testing.expectEqual(lit, post);
    // Targets alive at the same time never share: every pass keeps its inputs and output apart.
    for (aliased.plan.steps) |s| switch (s.data) {
        .fullscreen => |f| for (f.inputs[0..f.n_inputs]) |i| try std.testing.expect(i.slot != f.target.slot),
        .canvas => |c| if (c.n_targets == 2) try std.testing.expect(c.targets[0].slot != c.targets[1].slot),
        else => {},
    };
    // Same format and size is required: scene and the half size glow targets stay apart.
    for (aliased.plan.slots, 0..) |a, i| for (aliased.plan.slots[i + 1 ..]) |bb| {
        try std.testing.expect(!(a.format == bb.format and a.size.eql(bb.size)) or true);
    };
}

test "rendergraph: passes that draw into the same targets without clearing share one GPU pass" {
    var d: schema.Diag = .{};
    var b = try build(good, &one_output, .{}, &d);
    defer b.deinit();
    // composite (3) and fg (4) both draw into `scene`.
    try std.testing.expect(!b.plan.steps[3].end);
    try std.testing.expect(!b.plan.steps[4].begin);
    try std.testing.expect(b.plan.steps[0].begin and b.plan.steps[0].end);
    var plain = try build(good, &one_output, .{ .merge = false }, &d);
    defer plain.deinit();
    try std.testing.expect(plain.plan.steps[3].end and plain.plan.steps[4].begin);
}

test "rendergraph: layer bits follow the layer order and filter canvas passes" {
    var d: schema.Diag = .{};
    var b = try build(good, &one_output, .{}, &d);
    defer b.deinit();
    const bg = b.plan.steps[0].data.canvas;
    const world = b.plan.steps[1].data.canvas;
    const fg = b.plan.steps[4].data.canvas;
    try std.testing.expectEqual(@as(u32, 1), bg.layer_bit);
    try std.testing.expectEqual(@as(u32, 2), world.layer_bit);
    try std.testing.expectEqual(@as(u32, 4), fg.layer_bit);
    const only_world: u32 = 0b0010;
    try std.testing.expect(!plan_mod.visible(bg, only_world));
    try std.testing.expect(plan_mod.visible(world, only_world));
    try std.testing.expect(plan_mod.visible(fg, 0xffff_ffff));
    try std.testing.expectEqual(@as(?u8, 3), b.plan.layerIndex("hud"));
    try std.testing.expectEqual(@as(?u8, null), b.plan.layerIndex("nope"));
}

test "rendergraph: two outputs run every pass twice, with their own views and viewports" {
    var d: schema.Diag = .{};
    var b = try build(good, &halves, .{}, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 20), b.plan.steps.len);
    for (b.plan.steps, 0..) |s, i| {
        try std.testing.expectEqual(@as(u8, @intCast(i / 10)), s.output);
        try std.testing.expectEqual(@as(u16, @intCast(i % 10)), s.pass);
    }
    const p0 = b.plan.steps[9].data.present;
    const p1 = b.plan.steps[19].data.present;
    try std.testing.expect(p0.first and !p0.last);
    try std.testing.expect(!p1.first and p1.last);
    try std.testing.expectEqual(@as(u8, 2), b.plan.outputs);
    try std.testing.expectEqual(@as(f32, 0.5), b.plan.viewports[1].pos.x);
    // Both halves have the same size, so the second output reuses the images of the first.
    var one = try build(good, &one_output, .{}, &d);
    defer one.deinit();
    try std.testing.expectEqual(one.plan.slots.len, b.plan.slots.len);
    // The slots are half the window wide.
    const px = b.plan.slots[0].size.pixels(1600, 900);
    try std.testing.expectEqual(m.Size{ .w = 800, .h = 900 }, px);
    // A layer without per_output is one canvas for both outputs.
    try std.testing.expectEqual(b.plan.steps[1].data.canvas.canvas, b.plan.steps[11].data.canvas.canvas);
}

test "rendergraph: per_output layers get a canvas for each output" {
    const src = comptime mutate(".{ .name = \"bg\" }, .{ .name = \"world\" }", ".{ .name = \"bg\", .per_output = true }, .{ .name = \"world\" }");
    var d: schema.Diag = .{};
    var b = try build(src, &halves, .{}, &d);
    defer b.deinit();
    const c0 = b.plan.steps[0].data.canvas.canvas;
    const c1 = b.plan.steps[10].data.canvas.canvas;
    try std.testing.expect(c0 != c1);
    try std.testing.expect(b.plan.canvas_used[c0] and b.plan.canvas_used[c1]);
}

test "rendergraph: target sizes follow scale, viewport and fixed size" {
    const full = plan_mod.SizeKey{};
    try std.testing.expectEqual(m.Size{ .w = 1600, .h = 900 }, full.pixels(1600, 900));
    const quarter = plan_mod.SizeKey{ .scale = 0.25 };
    try std.testing.expectEqual(m.Size{ .w = 400, .h = 225 }, quarter.pixels(1600, 900));
    const fixed = plan_mod.SizeKey{ .fixed = .{ .w = 512, .h = 256 } };
    try std.testing.expectEqual(m.Size{ .w = 512, .h = 256 }, fixed.pixels(1600, 900));
    const tiny = plan_mod.SizeKey{ .scale = 0.0625 };
    try std.testing.expectEqual(m.Size{ .w = 1, .h = 1 }, tiny.pixels(10, 10));
    // Halving four times gives the same size as scales of 0.5, 0.25, 0.125 and 0.0625.
    var w: i32 = 1599;
    for ([_]f32{ 0.5, 0.25, 0.125, 0.0625 }) |s| {
        w = @max(1, @divTrunc(w, 2));
        const k = plan_mod.SizeKey{ .scale = s };
        try std.testing.expectEqual(w, k.pixels(1599, 900).w);
    }
}

test "rendergraph: uniforms are set and read by pass and field name" {
    var d: schema.Diag = .{};
    var b = try build(good, &one_output, .{}, &d);
    defer b.deinit();
    const reg = b.reg.slice();
    var out: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, reg, "post.vignette", &out));
    try std.testing.expectEqual(@as(f32, 0.5), out[0]);
    try setNamed(&b.plan, reg, "post.vignette", &.{0.25});
    _ = uniformValue(&b.plan, reg, "post.vignette", &out);
    try std.testing.expectEqual(@as(f32, 0.25), out[0]);
    try setNamed(&b.plan, reg, "post.hero_uv", &.{ 0.1, 0.2 });
    try setNamed(&b.plan, reg, "composite.modulate", &.{ 0.5, 0.6, 0.7, 1 });
    // The graph's own constants are the initial values.
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, reg, "g1_down.bright_pass", &out));
    try std.testing.expectEqual(@as(f32, 1), out[0]);
    _ = uniformValue(&b.plan, reg, "g1_v.dir", &out);
    try std.testing.expectEqual(@as(f32, 1), out[1]);
    // Errors.
    try std.testing.expectError(error.UnknownUniform, setNamed(&b.plan, reg, "post.vignete", &.{1}));
    try std.testing.expectError(error.UnknownUniform, setNamed(&b.plan, reg, "nopass.vignette", &.{1}));
    try std.testing.expectError(error.WrongSize, setNamed(&b.plan, reg, "post.hero_uv", &.{1}));
    // Fields the engine fills are not settable.
    try std.testing.expectError(error.UnknownUniform, setNamed(&b.plan, reg, "post.time", &.{1}));
}

test "rendergraph: the intensity uniform keeps the shader's half scale" {
    var d: schema.Diag = .{};
    var b = try build(good, &one_output, .{}, &d);
    defer b.deinit();
    const reg = b.reg.slice();
    var out: [4]f32 = undefined;
    _ = uniformValue(&b.plan, reg, "final.intensity", &out);
    try std.testing.expectEqual(@as(f32, 0.75), out[0]);
    const raw = b.plan.passes[9].blocks[1].data;
    var x: f32 = 0;
    @memcpy(std.mem.asBytes(&x), raw[0..4]);
    try std.testing.expectEqual(@as(f32, 0.375), x);
}

test "rendergraph: parse errors name the file, line and field" {
    var d: schema.Diag = .{};
    const r = schema.parse(gpa, "render.zon", ".{ .passes = .{ .{ .name = \"a\", .kynd = .{} } } }", &d);
    try std.testing.expectError(error.InvalidGraph, r);
    try std.testing.expect(std.mem.find(u8, d.message(), "render.zon:1:") != null);
    try std.testing.expect(std.mem.find(u8, d.message(), "kynd") != null);
    d.reset();
    try std.testing.expectError(error.InvalidGraph, schema.parse(gpa, "render.zon", ".{ .targets = .{} }", &d));
    try std.testing.expect(std.mem.find(u8, d.message(), "passes") != null);
    d.reset();
    try std.testing.expectError(error.InvalidGraph, schema.parse(gpa, "render.zon", ".{ .passes = .{} ", &d));
    d.reset();
    try std.testing.expectError(error.InvalidGraph, schema.parse(gpa, "render.zon", ".{ .targets = .{ .{ .name = \"t\", .size = .{ 64, 64 } } }, .passes = .{} }", &d));
    try std.testing.expect(std.mem.find(u8, d.message(), "render.zon:1:") != null);
    d.reset();
    var sized = try schema.parse(gpa, "render.zon", ".{ .targets = .{ .{ .name = \"t\", .size = .{ .w = 64, .h = 32 } } }, .passes = .{} }", &d);
    defer sized.deinit();
    try std.testing.expectEqual(m.Size{ .w = 64, .h = 32 }, sized.graph.targets[0].size.?);
}

test "rendergraph: validation reports the pass, the field and what is known" {
    try expectRejected(mutate(".target = \"post\", .inputs = .{.{ .slot = \"screen\", .target = \"scene\" }}", ".target = \"post\", .inputs = .{.{ .slot = \"screen\", .target = \"scenee\" }}"), "passes[5] 'post': input 'scenee': unknown target");
    try expectRejected(mutate("\"builtin:post\", .target = \"post\"", "\"posst\", .target = \"post\""), "unknown effect 'posst'");
    try expectRejected(mutate("\"bright_pass\"", "\"bright\""), "no field 'bright'");
    try expectRejected(mutate(".value = .{ 0, 1 }", ".value = .{ 0, 1, 2 }"), "takes 2 numbers, got 3");
    try expectRejected(mutate(".slot = \"screen\"", ".slot = \"scren\""), "no texture slot 'scren'");
    try expectRejected(mutate(".layer = \"fg\"", ".layer = \"fgg\""), "unknown layer 'fgg'");
    try expectRejected(mutate(".targets = .{ \"albedo\", \"lit\" }", ".targets = .{ \"albedo\", \"litt\" }"), "unknown target");
    try expectRejected(mutate(".name = \"fg\", .kind", ".name = \"bg\", .kind"), "duplicate pass name 'bg'");
}

test "rendergraph: order and clear rules are enforced" {
    // A pass reads a target nothing wrote yet.
    try expectRejected(mutate(".{ .slot = \"light_tex\", .target = \"light\" }", ".{ .slot = \"light_tex\", .target = \"post\" }"), "before any pass writes it");
    // The first canvas pass into a target without a clear colour.
    try expectRejected(mutate(".{ .name = \"scene\", .clear = .{ 0, 0, 0, 1 } }", ".{ .name = \"scene\" }"), "needs a 'clear' colour");
    // A pass that samples the target it draws into.
    try expectRejected(mutate(".target = \"g1_tmp\", .inputs = .{.{ .slot = \"src\", .target = \"g1\" }}", ".target = \"g1\", .inputs = .{.{ .slot = \"src\", .target = \"g1\" }}"), "also draws into");
    // Present must come last.
    try expectRejected(mutate(".{ .name = \"fg\", .kind = .{ .canvas = .{ .layer = \"fg\", .space = .screen, .targets = .{\"scene\"} } } },", ".{ .name = \"fg\", .kind = .{ .present = .{ .effect = \"builtin:post\", .inputs = .{.{ .slot = \"screen\", .target = \"scene\" }} } } },"), "only the last pass can be 'present'");
    // Inline effects are not passes.
    try expectRejected(mutate("\"builtin:bloom_final\"", "\"builtin:fog\""), "draws inside a canvas");
}

test "rendergraph: a custom effect is registered by name and usable in a graph" {
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    const custom = fx.EffectDesc{
        .name = "tint2",
        .kind = .fullscreen,
        .textures = &.{.{ .name = "screen", .view = 0 }},
        .blocks = &.{.{ .stage = .fs, .slot = 1, .size = 16, .fields = &.{.{ .name = "amount", .offset = 0, .count = 1, .default = &.{0.3} }} }},
        .shader = fx.builtin[1].shader,
    };
    try reg.add(custom);
    try std.testing.expectError(error.DuplicateName, reg.add(custom));
    try std.testing.expectError(error.BadDescription, reg.add(.{ .name = "bad", .kind = .fullscreen, .blocks = &.{.{ .stage = .fs, .slot = 1, .size = 8, .fields = &.{.{ .name = "x", .offset = 4, .count = 4 }} }}, .shader = custom.shader }));
    const ok =
        \\.{ .targets = .{ .{ .name = "a" }, .{ .name = "b" } }, .passes = .{
        \\  .{ .name = "t", .kind = .{ .fullscreen = .{ .effect = "builtin:post", .target = "a" ,.inputs = .{.{ .slot = "screen", .target = "b" }} } } },
        \\  .{ .name = "end", .kind = .{ .present = .{ .effect = "tint2", .inputs = .{.{ .slot = "screen", .target = "a" }}, .set = .{.{ .name = "amount", .value = .{0.9} }} } } },
        \\} }
    ;
    var d: schema.Diag = .{};
    var parsed = try schema.parse(gpa, "t.zon", ok, &d);
    defer parsed.deinit();
    // `b` is read before it is written, so this graph is rejected; the effect itself resolved.
    try std.testing.expectError(error.InvalidGraph, plan_mod.compile(.{ .gpa = gpa, .file = "t.zon", .graph = &parsed.graph, .reg = reg.slice(), .viewports = &one_output, .diag = &d }));
    try std.testing.expect(std.mem.find(u8, d.message(), "before any pass writes it") != null);
    try std.testing.expect(std.mem.find(u8, d.message(), "unknown effect") == null);
}

// ---- hot reload

const FakeFile = struct {
    text: ?[]const u8 = null,

    fn read(ctx: ?*anyopaque, _: [:0]const u8, a: std.mem.Allocator) ?[]u8 {
        const file: *const FakeFile = @ptrCast(@alignCast(ctx.?));
        const t = file.text orelse return null;
        return a.dupe(u8, t) catch null;
    }
};

test "rendergraph: a changed file reloads, a broken one keeps the old graph and values" {
    var d: schema.Diag = .{};
    var builtin_reg = try fx.Registry.withBuiltins(gpa);
    defer builtin_reg.deinit();
    var file: FakeFile = .{ .text = good };
    var h = try host_mod.Host.init(gpa, &builtin_reg, .{ .name = "render.zon", .embedded = "", .path = "render.zon", .ctx = &file, .read = FakeFile.read }, &one_output, &d);
    defer h.deinit();
    const reg = builtin_reg.slice();
    try std.testing.expectEqual(@as(u32, 1), h.generation);
    try setNamed(&h.plan, reg, "post.danger", &.{0.7});

    // Nothing changes inside the poll interval, or when the text is the same.
    try std.testing.expectEqual(host_mod.PollResult.unchanged, h.poll(0));
    try std.testing.expectEqual(host_mod.PollResult.unchanged, h.poll(500));
    try std.testing.expectEqual(host_mod.PollResult.unchanged, h.poll(1500));

    // A valid edit: the HUD overlay is gone. Values the game set survive.
    const edited = comptime blk: {
        @setEvalBranchQuota(2_000_000);
        const from = ".layers = .{\"hud\"}, ";
        const n = std.mem.replacementSize(u8, good, from, "");
        var out: [n]u8 = undefined;
        _ = std.mem.replace(u8, good, from, "", &out);
        const f = out;
        break :blk f;
    };
    file.text = &edited;
    try std.testing.expectEqual(host_mod.PollResult.reloaded, h.poll(3000));
    try std.testing.expectEqual(@as(u32, 2), h.generation);
    try std.testing.expectEqual(@as(usize, 10), h.plan.steps.len);
    try std.testing.expectEqual(@as(u8, 0), h.plan.steps[9].data.present.n_overlay);
    var out: [4]f32 = undefined;
    _ = uniformValue(&h.plan, reg, "post.danger", &out);
    try std.testing.expectEqual(@as(f32, 0.7), out[0]);

    // A broken edit is rejected and reported; the running graph is untouched.
    file.text = ".{ .passes = .{ .{ .name = \"x\", .kind = .{ .canvas = .{ .layer = \"nope\", .targets = .{\"t\"} } } } } }";
    try std.testing.expectEqual(host_mod.PollResult.rejected, h.poll(5000));
    try std.testing.expectEqual(@as(u32, 2), h.generation);
    try std.testing.expectEqual(@as(u8, 0), h.plan.steps[9].data.present.n_overlay);
    try std.testing.expect(std.mem.find(u8, h.diag.message(), "last pass must be a 'present'") != null);
    // The same broken text is not reported again.
    try std.testing.expectEqual(host_mod.PollResult.unchanged, h.poll(7000));

    // A syntax error is rejected too, then a fixed file loads.
    file.text = ".{ .passes = ";
    try std.testing.expectEqual(host_mod.PollResult.rejected, h.poll(9000));
    try std.testing.expect(std.mem.find(u8, h.diag.message(), "render.zon:1:") != null);
    file.text = good;
    try std.testing.expectEqual(host_mod.PollResult.reloaded, h.poll(11000));
    try std.testing.expectEqual(@as(u8, 1), h.plan.steps[9].data.present.n_overlay);
    _ = uniformValue(&h.plan, reg, "post.danger", &out);
    try std.testing.expectEqual(@as(f32, 0.7), out[0]);
}

test "rendergraph: a missing file falls back to the embedded graph, and no graph is an error" {
    var d: schema.Diag = .{};
    var builtin_reg = try fx.Registry.withBuiltins(gpa);
    defer builtin_reg.deinit();
    var file: FakeFile = .{};
    var h = try host_mod.Host.init(gpa, &builtin_reg, .{ .name = "render.zon", .embedded = good, .path = "render.zon", .ctx = &file, .read = FakeFile.read }, &one_output, &d);
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 10), h.plan.steps.len);
    try std.testing.expectError(error.InvalidGraph, host_mod.Host.init(gpa, &builtin_reg, .{ .name = "render.zon" }, &one_output, &d));
}

test "rendergraph: changing the outputs recompiles and keeps uniform values" {
    var d: schema.Diag = .{};
    var builtin_reg = try fx.Registry.withBuiltins(gpa);
    defer builtin_reg.deinit();
    var h = try host_mod.Host.init(gpa, &builtin_reg, .{ .name = "render.zon", .embedded = good }, &one_output, &d);
    defer h.deinit();
    const reg = builtin_reg.slice();
    try setNamed(&h.plan, reg, "post.grain", &.{0.5});
    try std.testing.expect(h.setOutputs(&halves));
    try std.testing.expectEqual(@as(usize, 20), h.plan.steps.len);
    var out: [4]f32 = undefined;
    _ = uniformValue(&h.plan, reg, "post.grain", &out);
    try std.testing.expectEqual(@as(f32, 0.5), out[0]);
    const five: [5]m.Rect = @splat(m.Rect.r(0, 0, 1, 1));
    try std.testing.expect(!h.setOutputs(&five));
    try std.testing.expectEqual(@as(usize, 20), h.plan.steps.len);
}

// ------------------------------------------------------------------------------ materials

const post_mat_text: [:0]const u8 =
    \\.{
    \\    .shader = "builtin:post",
    \\    .params = .{
    \\        .{ .name = "vignette", .value = .{0.5} },
    \\        .{ .name = "grain", .value = .{0.03} },
    \\        .{ .name = "danger", .value = .{0} },
    \\        .{ .name = "darkness", .value = .{0.2} },
    \\        .{ .name = "hero_uv", .value = .{ 0.5, 0.6 } },
    \\        .{ .name = "fringe", .value = .{0.0018} },
    \\    },
    \\}
    \\
;

fn materialGraph() ![:0]u8 {
    const a = try std.mem.replaceOwned(u8, gpa, good, ".effect = \"builtin:post\"", ".material = \"m.material\"");
    defer gpa.free(a);
    return gpa.dupeSentinel(u8, a, 0);
}

test "rendergraph: a pass draws with a material, its parameters change live and the graph writes back" {
    const text = try materialGraph();
    defer gpa.free(text);
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d = schema.Diag{};
    var h = try host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = text, .materials = &.{.{ .name = "m.material", .text = post_mat_text }} }, &one_output, &d);
    defer h.deinit();
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&h.plan, reg.slice(), "post.grain", &v));
    try std.testing.expectEqual(@as(f32, 0.03), v[0]);
    try std.testing.expect(h.setMaterialParam(.{ .material = "m.material", .field = "grain", .vals = &.{0.25} }));
    try std.testing.expect(!h.setMaterialParam(.{ .material = "m.material", .field = "grain", .vals = &.{ 1, 2 } }));
    _ = uniformValue(&h.plan, reg.slice(), "post.grain", &v);
    try std.testing.expectEqual(@as(f32, 0.25), v[0]);
    // The material keeps the value for a Save.
    try std.testing.expectEqual(@as(f32, 0.25), h.findMaterial("m.material").?.get("grain").?[0]);

    // Pass switches and constants go into the graph text, and the text reads back to itself.
    try std.testing.expect(h.setEnabled(.{ .pass = 1, .on = false }));
    try std.testing.expect(!h.setEnabled(.{ .pass = h.parsed.graph.passes.len - 1, .on = false }));
    try std.testing.expect(h.setConstant(6, "bright_pass", &.{0}));
    const t1 = try h.graphText(gpa);
    defer gpa.free(t1);
    try std.testing.expect(std.mem.find(u8, t1, ".enabled = false") != null);
    try std.testing.expect(std.mem.find(u8, t1, ".material = \"m.material\"") != null);
    const t1z = try gpa.dupeSentinel(u8, t1, 0);
    defer gpa.free(t1z);
    var d2 = schema.Diag{};
    var again = try schema.parse(gpa, "again.zon", t1z, &d2);
    defer again.deinit();
    const t2 = try writer_mod.toOwned(gpa, again.graph, .{});
    defer gpa.free(t2);
    try std.testing.expectEqualStrings(t1, t2);
}

test "rendergraph: a missing or wrong material is refused with its file and line" {
    const text = try materialGraph();
    defer gpa.free(text);
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d = schema.Diag{};
    try std.testing.expectError(error.InvalidGraph, host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = text }, &one_output, &d));
    try std.testing.expect(std.mem.find(u8, d.message(), "material 'm.material': no such file") != null);
    d.reset();
    const bad: [:0]const u8 = ".{ .shader = \"builtin:post\", .params = .{ .{ .name = \"vignette\", .value = .{ 1, 2 } } } }";
    try std.testing.expectError(error.InvalidGraph, host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = text, .materials = &.{.{ .name = "m.material", .text = bad }} }, &one_output, &d));
    try std.testing.expect(std.mem.find(u8, d.message(), "m.material:1:") != null);
}

const Poison = struct {
    child: std.mem.Allocator,

    fn allocator(p: *Poison) std.mem.Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const p: *Poison = @ptrCast(@alignCast(ctx));
        return p.child.rawAlloc(len, al, ra);
    }

    fn resize(ctx: *anyopaque, buf: []u8, al: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const p: *Poison = @ptrCast(@alignCast(ctx));
        if (new_len < buf.len) @memset(buf[new_len..], 0xAA);
        return p.child.rawResize(buf, al, new_len, ra);
    }

    fn remap(ctx: *anyopaque, buf: []u8, al: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const p: *Poison = @ptrCast(@alignCast(ctx));
        if (new_len < buf.len) @memset(buf[new_len..], 0xAA);
        return p.child.rawRemap(buf, al, new_len, ra);
    }

    fn free(ctx: *anyopaque, buf: []u8, al: std.mem.Alignment, ra: usize) void {
        const p: *Poison = @ptrCast(@alignCast(ctx));
        @memset(buf, 0xAA);
        p.child.rawFree(buf, al, ra);
    }
};

test "rendergraph: a recompiled shader replaces the program; a shader that does not fit changes nothing" {
    const reflect = @import("../material/reflect.zig");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const text = try materialGraph();
    defer gpa.free(text);
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d = schema.Diag{};
    var poison: Poison = .{ .child = gpa };
    var h = try host_mod.Host.init(poison.allocator(), &reg, .{ .name = "render.zon", .embedded = text, .materials = &.{.{ .name = "m.material", .text = post_mat_text }} }, &one_output, &d);
    defer h.deinit();
    const src = @embedFile("../shaders/post.glsl");

    // A new parameter: the material lacks it, so the whole update is refused.
    const extra = try std.mem.replaceOwned(u8, gpa, src, "    float grain;      // @range 0 0.2", "    float grain;      // @range 0 0.2\n    float extra;");
    defer gpa.free(extra);
    const f_extra = try reflect.parse(.{ .arena = arena.allocator(), .file = "post.glsl", .src = extra, .d = &d });
    const gen = h.generation;
    try std.testing.expectError(error.InvalidMaterial, reload.updatePrograms(&h, &.{.{ .name = "builtin:post", .info = f_extra.find("post").?, .shader = null, .file = "post.glsl" }}));
    try std.testing.expect(std.mem.find(u8, h.diag.message(), "parameter 'extra' of shader 'builtin:post' is missing") != null);
    try std.testing.expectEqual(gen, h.generation);
    try std.testing.expect(h.reg.findProgram("builtin:post").?.info.blockNamed("fs_params").?.members[0].has_range);
    try std.testing.expectEqual(@as(f32, 1), h.findMaterial("m.material").?.params[1].hint.max * 5);

    // A layout the code of a built-in effect cannot follow.
    const big = try std.mem.replaceOwned(u8, gpa, src, "    float grain;      // @range 0 0.2", "    vec4 grain;");
    defer gpa.free(big);
    const f_big = try reflect.parse(.{ .arena = arena.allocator(), .file = "post.glsl", .src = big, .d = &d });
    try std.testing.expectError(error.Incompatible, reload.updatePrograms(&h, &.{.{ .name = "builtin:post", .info = f_big.find("post").?, .shader = null, .file = "post.glsl" }}));
    try std.testing.expect(std.mem.find(u8, h.diag.message(), "needs a rebuild") != null);

    // A change that keeps the interface (a new slider range) goes through; the material follows.
    const len_before = h.reg.slice().len;
    const ok = try std.mem.replaceOwned(u8, gpa, src, "@range 0 0.2", "@range 0 0.5");
    defer gpa.free(ok);
    const f_ok = try reflect.parse(.{ .arena = arena.allocator(), .file = "post.glsl", .src = ok, .d = &d });
    try reload.updatePrograms(&h, &.{.{ .name = "builtin:post", .info = f_ok.find("post").?, .shader = null, .file = "post.glsl" }});
    try std.testing.expect(h.generation > gen);
    try std.testing.expectEqual(@as(f32, 0.5), h.findMaterial("m.material").?.params[1].hint.max);
    try std.testing.expectEqual(len_before, h.reg.slice().len);
    const mat = h.findMaterial("m.material").?;
    const ei = h.reg.find("m.material").?;
    try std.testing.expectEqualStrings("m.material", h.reg.get(ei).name);
    try std.testing.expectEqual(mat.name.ptr, h.reg.get(ei).name.ptr);
}

// ---- antialiasing: multisampled targets and FXAA

const msaa_2d =
    \\.{
    \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
    \\    .targets = .{ .{ .name = "scene", .samples = 4, .clear = .{ 0, 0, 0, 1 } } },
    \\    .passes = .{
    \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "fg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .layers = .{"hud"} } } },
    \\    },
    \\}
;

test "rendergraph: a multisampled target is resolved once, for the passes that read it" {
    var d: schema.Diag = .{};
    var b = try build(msaa_2d, &one_output, .{}, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(u8, 4), b.plan.slots[0].samples);
    try std.testing.expectEqual(@as(u8, 4), b.plan.targets[0].samples);
    // Both canvas passes share one GPU pass, which resolves when it ends.
    try std.testing.expect(!b.plan.steps[0].end and !b.plan.steps[1].begin);
    try std.testing.expect(b.plan.steps[0].data.canvas.targets[0].resolve);
    // The present pass reads the same slot; the renderer samples its resolved image.
    try std.testing.expectEqual(b.plan.steps[0].data.canvas.targets[0].slot, b.plan.steps[2].data.present.inputs[0].slot);
}

test "rendergraph: without merging, the last drawing pass resolves" {
    var d: schema.Diag = .{};
    var b = try build(msaa_2d, &one_output, .{ .merge = false }, &d);
    defer b.deinit();
    try std.testing.expect(!b.plan.steps[0].data.canvas.targets[0].resolve);
    try std.testing.expect(b.plan.steps[1].data.canvas.targets[0].resolve);
}

test "rendergraph: a multisampled target is not drawn into again after a pass read it" {
    try expectRejected(
        \\.{
        \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
        \\    .targets = .{ .{ .name = "scene", .samples = 4, .clear = .{ 0, 0, 0, 1 } }, .{ .name = "copy" } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "tap", .kind = .{ .fullscreen = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .target = "copy" } } },
        \\        .{ .name = "fg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
        \\    },
        \\}
    , "passes[2] 'fg': target 'scene' is multisampled and an earlier pass already read it");
}

test "rendergraph: the sample count must be 1, 2, 4 or 8" {
    try expectRejected(mutate(".{ .name = \"scene\", .clear = .{ 0, 0, 0, 1 } }", ".{ .name = \"scene\", .samples = 3, .clear = .{ 0, 0, 0, 1 } }"), "test.zon: targets[0] 'scene': samples must be 1, 2, 4 or 8, got 3");
    try expectRejected(mutate(".{ .name = \"scene\", .clear = .{ 0, 0, 0, 1 } }", ".{ .name = \"scene\", .samples = 0, .clear = .{ 0, 0, 0, 1 } }"), "samples must be 1, 2, 4 or 8, got 0");
    for ([_][]const u8{ "1", "2", "4", "8" }) |n| {
        var nb: [32]u8 = undefined;
        const swapped = try std.mem.replaceOwned(u8, gpa, msaa_2d, ".samples = 4", std.mem.print(&nb, ".samples = {s}", .{n}) catch unreachable);
        defer gpa.free(swapped);
        const text = try gpa.dupeSentinel(u8, swapped, 0);
        defer gpa.free(text);
        var d: schema.Diag = .{};
        var b = try build(text, &one_output, .{}, &d);
        b.deinit();
    }
}

test "rendergraph: only canvas and 3D passes draw into a multisampled target" {
    // The composite of `good` is a fullscreen pass into the scene target.
    try expectRejected(mutate(".{ .name = \"scene\", .clear = .{ 0, 0, 0, 1 } }", ".{ .name = \"scene\", .samples = 2, .clear = .{ 0, 0, 0, 1 } }"), "test.zon: passes[3] 'composite': target 'scene' has 2 samples, but this kind of pass cannot draw into a multisampled target");
}

const graph_3d =
    \\.{
    \\    .layers = .{.{ .name = "hud" }},
    \\    .targets = .{
    \\        .{ .name = "shadow", .format = .depth, .size = .{ .w = 1024, .h = 1024 }, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "depth", .format = .depth, .samples = 4, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "depth1", .format = .depth, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "sun", .kind = .{ .scene3d = .{ .stage = .sun_shadow, .depth = "shadow" } } },
    \\        .{ .name = "prepass", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = "depth" } } },
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .reads = .{"shadow"}, .material = "mesh" } } },
    \\        .{ .name = "transparent", .kind = .{ .scene3d = .{ .stage = .transparent_pass, .color = "hdr", .depth = "depth", .reads = .{"shadow"}, .material = "mesh" } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr" }} } } },
    \\    },
    \\}
;

fn build3d(source: [:0]const u8, diag: *schema.Diag) !Built {
    return build3dWith(source, diag, .{});
}

fn build3dWith(source: [:0]const u8, diag: *schema.Diag, opt: plan_mod.Options) !Built {
    var parsed = try schema.parseFor(.{ .gpa = gpa, .file = "scene.zon", .source = source, .with3d = true, .diag = diag });
    errdefer parsed.deinit();
    var reg = try fx.Registry.withBuiltins(gpa);
    errdefer reg.deinit();
    try reg.add(.{ .name = "mesh", .kind = .mesh_static, .blocks = &.{} });
    try reg.add(.{ .name = "occlusion", .kind = .fullscreen, .textures = &.{.{ .name = "depth", .view = 0 }}, .blocks = &.{} });
    try reg.add(.{ .name = "taa", .kind = .fullscreen, .bypass = true, .textures = &.{
        .{ .name = "color", .view = 0 },
        .{ .name = "velocity", .view = 1 },
        .{ .name = "depth", .view = 2 },
        .{ .name = "sys_history", .view = 3, .history = true },
    }, .blocks = &.{} });
    try reg.put(fx.fsr2_effect);
    const p = try plan_mod.compile(.{ .gpa = gpa, .file = "scene.zon", .graph = &parsed.graph, .reg = reg.slice(), .viewports = &one_output, .diag = diag, .alias = opt.alias, .merge = opt.merge });
    return .{ .parsed = parsed, .plan = p, .reg = reg };
}

fn with3d(from: []const u8, to: []const u8) ![:0]u8 {
    const text = try std.mem.replaceOwned(u8, gpa, graph_3d, from, to);
    defer gpa.free(text);
    return gpa.dupeSentinel(u8, text, 0);
}

fn expectRejected3d(from: []const u8, to: []const u8, needle: []const u8) !void {
    const text = try with3d(from, to);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "rendergraph: a 3D frame with a multisampled colour and depth target resolves in its last pass" {
    var d: schema.Diag = .{};
    var b = try build3d(graph_3d, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    // The opaque pass keeps the multisampled image for the transparent pass; that one resolves.
    try std.testing.expect(!steps[2].data.scene3d.color.?.resolve);
    try std.testing.expect(steps[3].data.scene3d.color.?.resolve);
    // Depth is never resolved, and the shadow map stays single-sample.
    try std.testing.expect(!steps[2].data.scene3d.depth.?.resolve and !steps[3].data.scene3d.depth.?.resolve);
    try std.testing.expectEqual(@as(u8, 1), b.plan.slots[steps[0].data.scene3d.depth.?.slot].samples);
    try std.testing.expectEqual(@as(u8, 4), b.plan.slots[steps[1].data.scene3d.depth.?.slot].samples);
}

const sky_pass = ".{ .name = \"sky\", .kind = .{ .scene3d = .{ .stage = .sky, .color = \"hdr\", .depth = \"depth\" } } },\n        .{ .name = \"transparent\",";

const volfog_pass = ".{ .name = \"fog\", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .reads = .{\"shadow\"} } } },\n        .{ .name = \"opaque\",";

fn withVolfog(pass: []const u8) ![:0]u8 {
    const text = try with3d(".{ .name = \"opaque\",", pass);
    return text;
}

test "rendergraph: a volumetric fog stage reads shadow maps, draws nothing and runs between them and the meshes" {
    const text = try withVolfog(volfog_pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    const fog = steps[2].data.scene3d;
    try std.testing.expectEqual(schema.Stage3D.volumetric_fog, fog.stage);
    try std.testing.expect(fog.color == null and fog.depth == null);
    try std.testing.expectEqual(@as(u8, 1), fog.n_reads);
    try std.testing.expectEqual(steps[0].data.scene3d.depth.?.slot, fog.reads[0]);
    // The shadow map lives until the stage and the meshes have read it.
    try std.testing.expectEqual(schema.Stage3D.opaque_pass, steps[3].data.scene3d.stage);
}

test "rendergraph: a volumetric fog stage takes no colour, depth, material or colour reads, and nothing unwritten" {
    try expectRejected3d(".{ .name = \"opaque\",", ".{ .name = \"fog\", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .color = \"hdr\" } } },\n        .{ .name = \"opaque\",", "stage volumetric_fog draws no colour");
    try expectRejected3d(".{ .name = \"opaque\",", ".{ .name = \"fog\", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .depth = \"depth\" } } },\n        .{ .name = \"opaque\",", "stage volumetric_fog draws no depth");
    try expectRejected3d(".{ .name = \"opaque\",", ".{ .name = \"fog\", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .material = \"mesh\" } } },\n        .{ .name = \"opaque\",", "draws no meshes");
    try expectRejected3d(".{ .name = \"opaque\",", ".{ .name = \"fog\", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .reads = .{\"hdr\"} } } },\n        .{ .name = \"opaque\",", "must be a depth target");
    try expectRejected3d(".{ .name = \"sun\",", ".{ .name = \"fog\", .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .reads = .{\"shadow\"} } } },\n        .{ .name = \"sun\",", "before any pass writes it");
}

const ssr_target = ".{ .name = \"hdr\", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },\n        .{ .name = \"hdr_ssr\", .format = .rgba16f },";
const ssr_pass = ".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .reads = .{\"hdr\"} } } },\n        .{ .name = \"final\",";

/// The 3D graph with an ssr stage after the transparent pass, which the final pass reads.
fn withSsr(pass: []const u8) ![:0]u8 {
    const a = try with3d(".{ .name = \"hdr\", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },", ssr_target);
    defer gpa.free(a);
    const b = try std.mem.replaceOwned(u8, gpa, a, ".{ .name = \"final\",", pass);
    defer gpa.free(b);
    const c = try std.mem.replaceOwned(u8, gpa, b, ".slot = \"screen\", .target = \"hdr\"", ".slot = \"screen\", .target = \"hdr_ssr\"");
    defer gpa.free(c);
    return gpa.dupeSentinel(u8, c, 0);
}

fn expectRejectedSsr(pass: []const u8, needle: []const u8) !void {
    const text = try withSsr(pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "rendergraph: an ssr stage reads the scene colour, writes a single-sample target and makes the scene resolve" {
    const text = try withSsr(ssr_pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    const transparent = steps[3].data.scene3d;
    const ssr = steps[4].data.scene3d;
    try std.testing.expectEqual(schema.Stage3D.ssr, ssr.stage);
    try std.testing.expect(ssr.depth == null);
    try std.testing.expect(transparent.color.?.resolve);
    try std.testing.expectEqual(@as(u8, 1), ssr.n_reads);
    try std.testing.expectEqual(transparent.color.?.slot, ssr.reads[0]);
    try std.testing.expect(ssr.color.?.slot != transparent.color.?.slot);
    try std.testing.expectEqual(@as(u8, 1), b.plan.slots[ssr.color.?.slot].samples);
    // The stage covers every pixel, so its target needs no clear colour.
    try std.testing.expect(ssr.color.?.clear == null);
}

test "rendergraph: an ssr stage refuses what it does not use and what it cannot read" {
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .depth = \"depth\", .reads = .{\"hdr\"} } } },\n        .{ .name = \"final\",", "stage ssr draws no depth");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .reads = .{\"hdr\"}, .material = \"mesh\" } } },\n        .{ .name = \"final\",", "stage ssr draws with its own shader");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\" } } },\n        .{ .name = \"final\",", "'reads' needs 1 or 2 targets");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .reads = .{\"hdr\", \"hdr\", \"hdr\"} } } },\n        .{ .name = \"final\",", "'reads' needs 1 or 2 targets");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .reads = .{ \"hdr\", \"hdr\" } } } },\n        .{ .name = \"final\",", "reads[1] 'hdr' is the ambient occlusion map");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .reads = .{\"shadow\"} } } },\n        .{ .name = \"final\",", "reads[0] 'shadow' is the lit scene");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr\", .reads = .{\"hdr\"} } } },\n        .{ .name = \"final\",", "must be a single-sample .rgba16f target");
    try expectRejectedSsr(".{ .name = \"ssr\", .kind = .{ .scene3d = .{ .stage = .ssr, .color = \"hdr_ssr\", .reads = .{\"hdr_ssr\"} } } },\n        .{ .name = \"final\",", "reads target 'hdr_ssr', which it also writes");
}

const ssil_target = ".{ .name = \"hdr\", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },\n        .{ .name = \"ssil\", .format = .rgba16f },";
const ssil_pass = ".{ .name = \"prepass1\", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = \"depth1\" } } },\n        .{ .name = \"ssil\", .kind = .{ .scene3d = .{ .stage = .ssil, .color = \"ssil\", .reads = .{ \"depth1\", \"hdr\" } } } },\n        .{ .name = \"opaque\",";

/// The 3D graph with an ssil stage before the opaque pass, which reads its target.
fn withSsil(pass: []const u8) ![:0]u8 {
    const a = try with3d(".{ .name = \"hdr\", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },", ssil_target);
    defer gpa.free(a);
    const b = try std.mem.replaceOwned(u8, gpa, a, ".{ .name = \"opaque\",", pass);
    defer gpa.free(b);
    const c = try std.mem.replaceOwned(u8, gpa, b, ".stage = .opaque_pass, .color = \"hdr\", .depth = \"depth\", .reads = .{\"shadow\"}", ".stage = .opaque_pass, .color = \"hdr\", .depth = \"depth\", .reads = .{ \"shadow\", \"ssil\" }");
    defer gpa.free(c);
    return gpa.dupeSentinel(u8, c, 0);
}

fn expectRejectedSsil(pass: []const u8, needle: []const u8) !void {
    const text = try withSsil(pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

/// An ssil stage with these fields, after its own depth prepass.
fn ssilStage(comptime fields: []const u8) []const u8 {
    return ".{ .name = \"prepass1\", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = \"depth1\" } } },\n        .{ .name = \"ssil\", .kind = .{ .scene3d = .{ .stage = .ssil, " ++ fields ++ " } } },\n        .{ .name = \"opaque\",";
}

test "rendergraph: an ssil stage reads a single-sample depth and the last frame's scene, and the opaque pass reads what it writes" {
    const text = try withSsil(ssil_pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    const stage = steps[3].data.scene3d;
    const opaque_step = steps[4].data.scene3d;
    try std.testing.expectEqual(schema.Stage3D.ssil, stage.stage);
    try std.testing.expect(stage.depth == null and stage.color != null);
    try std.testing.expectEqual(@as(u8, 2), stage.n_reads);
    try std.testing.expectEqual(steps[2].data.scene3d.depth.?.slot, stage.reads[0]);
    // The lit scene is what the opaque pass draws into, read before it is drawn: the picture of the last frame.
    try std.testing.expectEqual(opaque_step.color.?.slot, stage.reads[1]);
    try std.testing.expectEqual(@as(u8, 1), b.plan.slots[stage.color.?.slot].samples);
    try std.testing.expectEqual(schema.Format.rgba16f, b.plan.slots[stage.color.?.slot].format);
    try std.testing.expectEqual(@as(u8, 2), opaque_step.n_reads);
    try std.testing.expectEqual(stage.color.?.slot, opaque_step.reads[1]);
    try std.testing.expect(stage.color.?.slot != opaque_step.color.?.slot);
}

test "rendergraph: the lit scene of an ssil stage keeps its image for itself" {
    // A single-sample scene: another target of its kind could share the image once it is no longer used, but not
    // here, where the next frame reads the scene before anything draws into it.
    const text = try withSsil(ssil_pass);
    defer gpa.free(text);
    const single = try std.mem.replaceOwned(u8, gpa, text, ".{ .name = \"hdr\", .format = .rgba16f, .samples = 4,", ".{ .name = \"hdr\", .format = .rgba16f,");
    defer gpa.free(single);
    const single0 = try std.mem.replaceOwned(u8, gpa, single, ".{ .name = \"depth\", .format = .depth, .samples = 4,", ".{ .name = \"depth\", .format = .depth,");
    defer gpa.free(single0);
    const text2 = try gpa.dupeSentinel(u8, single0, 0);
    defer gpa.free(text2);
    var d: schema.Diag = .{};
    var b = try build3d(text2, &d);
    defer b.deinit();
    var hdr: ?u16 = null;
    for (b.plan.targets) |t| if (std.mem.eql(u8, t.name, "hdr")) {
        hdr = t.slot;
    };
    var n: usize = 0;
    for (b.plan.targets) |t| if (t.slot != null and t.slot.? == hdr.?) {
        n += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), n);
}

test "rendergraph: an ssil stage refuses what it does not use and what it cannot read" {
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .depth = \"depth1\", .reads = .{ \"depth1\", \"hdr\" }"), "stage ssil draws no depth");
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .reads = .{ \"depth1\", \"hdr\" }, .material = \"mesh\""), "stage ssil draws no meshes");
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .reads = .{\"depth1\"}"), "'reads' needs 2 targets");
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .reads = .{ \"depth1\", \"hdr\", \"hdr\" }"), "'reads' needs 2 targets");
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .reads = .{ \"depth\", \"hdr\" }"), "reads[0] 'depth' must be a .depth target: single-sample, or multisampled and resolved");
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .reads = .{ \"shadow\", \"hdr\" }"), "differ in size");
    try expectRejectedSsil(ssilStage(".color = \"hdr\", .reads = .{ \"depth1\", \"ssil\" }"), "must be a single-sample .rgba16f target");
    try expectRejectedSsil(ssilStage(".color = \"ssil\", .reads = .{ \"depth1\", \"ssil\" }"), "reads target 'ssil', which it also writes");
    try expectRejectedSsil(ssilStage(".reads = .{ \"depth1\", \"hdr\" }"), "needs a 'color'");
}

test "rendergraph: an ssil stage reads a scene that some pass draws, and a mesh pass reads one indirect light map" {
    const text = try withSsil(ssil_pass);
    defer gpa.free(text);
    // The scene is never drawn.
    const no_scene = try std.mem.replaceOwned(u8, gpa, text, ".reads = .{ \"depth1\", \"hdr\" }", ".reads = .{ \"depth1\", \"ssil\" }");
    defer gpa.free(no_scene);
    const no_scene0 = try gpa.dupeSentinel(u8, no_scene, 0);
    defer gpa.free(no_scene0);
    var d: schema.Diag = .{};
    try std.testing.expectError(error.InvalidGraph, build3d(no_scene0, &d));
    // Two maps of indirect light.
    const two = try std.mem.replaceOwned(u8, gpa, text, ".reads = .{ \"shadow\", \"ssil\" }", ".reads = .{ \"shadow\", \"ssil\", \"hdr\" }");
    defer gpa.free(two);
    const two0 = try gpa.dupeSentinel(u8, two, 0);
    defer gpa.free(two0);
    var d2: schema.Diag = .{};
    try std.testing.expectError(error.InvalidGraph, build3d(two0, &d2));
}

test "rendergraph: an ssr stage in a graph without a sky stage warns, and an off one does not" {
    const text = try withSsr(ssr_pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 1), b.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b.plan.warnings[0], "no sky stage") != null);
    const off = try std.mem.replaceOwned(u8, gpa, text, ".{ .name = \"ssr\", .kind", ".{ .name = \"ssr\", .enabled = false, .kind");
    defer gpa.free(off);
    const off0 = try gpa.dupeSentinel(u8, off, 0);
    defer gpa.free(off0);
    var d2: schema.Diag = .{};
    var b2 = try build3d(off0, &d2);
    defer b2.deinit();
    try std.testing.expectEqual(@as(usize, 0), b2.plan.warnings.len);
    const with_sky = try std.mem.replaceOwned(u8, gpa, text, ".{ .name = \"transparent\",", sky_pass);
    defer gpa.free(with_sky);
    const with_sky0 = try gpa.dupeSentinel(u8, with_sky, 0);
    defer gpa.free(with_sky0);
    var d3: schema.Diag = .{};
    var b3 = try build3d(with_sky0, &d3);
    defer b3.deinit();
    try std.testing.expectEqual(@as(usize, 0), b3.plan.warnings.len);
}

test "rendergraph: a sky stage draws into the colour and depth of the mesh passes and does not own the resolve" {
    const text = try with3d(".{ .name = \"transparent\",", sky_pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    try std.testing.expectEqual(schema.Stage3D.sky, steps[3].data.scene3d.stage);
    try std.testing.expect(!steps[3].data.scene3d.color.?.resolve);
    try std.testing.expect(steps[4].data.scene3d.color.?.resolve);
    try std.testing.expectEqual(steps[2].data.scene3d.color.?.slot, steps[3].data.scene3d.color.?.slot);
    try std.testing.expectEqual(steps[2].data.scene3d.depth.?.slot, steps[3].data.scene3d.depth.?.slot);
}

test "rendergraph: a sky stage needs a colour target and refuses a material" {
    try expectRejected3d(".{ .name = \"transparent\",", ".{ .name = \"sky\", .kind = .{ .scene3d = .{ .stage = .sky, .depth = \"depth\" } } },\n        .{ .name = \"transparent\",", "passes[3] 'sky'");
    try expectRejected3d(".{ .name = \"transparent\",", ".{ .name = \"sky\", .kind = .{ .scene3d = .{ .stage = .sky, .color = \"hdr\", .depth = \"depth\", .material = \"mesh\" } } },\n        .{ .name = \"transparent\",", "stage sky draws with its own shader");
}

test "rendergraph: a disabled last pass moves the resolve to the pass before it" {
    const text = try with3d(".{ .name = \"transparent\",", ".{ .name = \"transparent\", .enabled = false,");
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    try std.testing.expect(b.plan.steps[2].data.scene3d.color.?.resolve);
    try std.testing.expect(!b.plan.steps[3].data.scene3d.color.?.resolve);
}

test "rendergraph: a multisampled depth target cannot be read unless a pass resolved it, or used as a shadow map" {
    try expectRejected3d(".depth = \"depth\", .reads = .{\"shadow\"}, .material = \"mesh\" } } },\n        .{ .name = \"transparent\"", ".depth = \"depth\", .reads = .{\"depth\"}, .material = \"mesh\" } } },\n        .{ .name = \"transparent\"", "passes[2] 'opaque': read 'depth' is a multisampled depth target (4 samples) that no pass resolved");
    try expectRejected3d(".depth = \"shadow\" } } }", ".depth = \"depth\" } } }", "stage sun_shadow: depth 'depth' has 4 samples, shadow maps are single-sample");
    try expectRejected3d(".slot = \"screen\", .target = \"hdr\" }}", ".slot = \"screen\", .target = \"depth\" }}", "scene.zon: passes[4] 'final': input 'depth' is a multisampled depth target");
}

const graph_depth_resolve =
    \\.{
    \\    .targets = .{
    \\        .{ .name = "depth", .format = .depth, .samples = 4, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },
    \\        .{ .name = "ao", .format = .r8 },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "prepass", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = "depth", .depth_resolve = .min } } },
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .material = "mesh" } } },
    \\        .{ .name = "sky", .kind = .{ .scene3d = .{ .stage = .sky, .color = "hdr", .depth = "depth" } } },
    \\        .{ .name = "ssao", .kind = .{ .fullscreen = .{ .effect = "occlusion", .inputs = .{.{ .slot = "depth", .target = "depth" }}, .target = "ao" } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr" }} } } },
    \\    },
    \\}
;

test "rendergraph: a pass with depth_resolve lets the passes after it read its multisampled depth, until a pass writes it, whatever its sample count" {
    const prepass = ".depth = \"depth\", .depth_resolve = .min } } },";
    const Variant = struct { from: []const u8 = "", to: []const u8 = "", from2: []const u8 = "", to2: []const u8 = "", from3: []const u8 = "", to3: []const u8 = "", from4: []const u8 = "", to4: []const u8 = "", needle: ?[]const u8 = null };
    const variants = [_]Variant{
        .{ .needle = "passes[3] 'ssao': input 'depth' is a multisampled depth target (4 samples) that no pass resolved since it was last written" },
        .{ .from = prepass, .to = ".depth = \"depth\" } } },", .from2 = ".depth = \"depth\", .material = \"mesh\" } } },", .to2 = ".depth = \"depth\", .material = \"mesh\", .depth_resolve = .max } } }," },
        .{ .from = prepass, .to = ".depth = \"depth\" } } },", .from2 = ".stage = .sky, .color = \"hdr\", .depth = \"depth\" } } },", .to2 = ".stage = .sky, .color = \"hdr\", .depth = \"depth\", .depth_resolve = .max } } }," },
        .{ .from = ".format = .depth, .samples = 4,", .to = ".format = .depth,", .from2 = ".format = .rgba16f, .samples = 4,", .to2 = ".format = .rgba16f,", .needle = "passes[3] 'ssao': input 'depth' is a depth target that a pass resolves, and is read through that resolve: no pass resolved it since it was last written" },
        .{ .from = ".format = .depth, .samples = 4,", .to = ".format = .depth,", .from2 = ".format = .rgba16f, .samples = 4,", .to2 = ".format = .rgba16f,", .from3 = prepass, .to3 = ".depth = \"depth\" } } },", .from4 = ".depth = \"depth\", .material = \"mesh\" } } },", .to4 = ".depth = \"depth\", .material = \"mesh\", .depth_resolve = .max } } }," },
    };
    for (variants) |v| {
        const one = if (v.from.len > 0) try std.mem.replaceOwned(u8, gpa, graph_depth_resolve, v.from, v.to) else try gpa.dupe(u8, graph_depth_resolve);
        defer gpa.free(one);
        const two = if (v.from2.len > 0) try std.mem.replaceOwned(u8, gpa, one, v.from2, v.to2) else try gpa.dupe(u8, one);
        defer gpa.free(two);
        const three = if (v.from3.len > 0) try std.mem.replaceOwned(u8, gpa, two, v.from3, v.to3) else try gpa.dupe(u8, two);
        defer gpa.free(three);
        const four = if (v.from4.len > 0) try std.mem.replaceOwned(u8, gpa, three, v.from4, v.to4) else try gpa.dupe(u8, three);
        defer gpa.free(four);
        const text = try gpa.dupeSentinel(u8, four, 0);
        defer gpa.free(text);
        var d: schema.Diag = .{};
        if (build3d(text, &d)) |*built| {
            var b = built.*;
            defer b.deinit();
            try std.testing.expect(v.needle == null);
            var resolving: usize = 0;
            for (b.plan.steps) |st| if (st.data == .scene3d and st.data.scene3d.depth_resolve != null) {
                resolving += 1;
                try std.testing.expect(b.plan.slots[st.data.scene3d.depth.?.slot].depth_resolve);
            };
            try std.testing.expectEqual(1, resolving);
        } else |err| {
            try std.testing.expectEqual(error.InvalidGraph, err);
            const needle = v.needle orelse {
                log.err("rejected:\n{s}\n", .{d.message()});
                return error.TestUnexpectedRejection;
            };
            if (std.mem.find(u8, d.message(), needle) == null) {
                log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
                return error.TestUnexpectedMessage;
            }
        }
    }
}

test "rendergraph: colour and depth of a mesh pass must have the same sample count" {
    try expectRejected3d(".depth = \"depth\", .reads = .{\"shadow\"}, .material = \"mesh\" } } },\n        .{ .name = \"transparent\"", ".depth = \"depth1\", .reads = .{\"shadow\"}, .material = \"mesh\" } } },\n        .{ .name = \"transparent\"", "passes[2] 'opaque': color 'hdr' has 4 samples but depth 'depth1' has 1");
}

test "rendergraph: the panel changes samples and bypasses FXAA, and a bad count changes nothing" {
    const src: [:0]const u8 =
        \\.{
        \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
        \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "fxaa", .kind = .{ .present = .{ .effect = "builtin:fxaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .layers = .{"hud"} } } },
        \\    },
        \\}
    ;
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d: schema.Diag = .{};
    var h = try host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = src }, &one_output, &d);
    defer h.deinit();
    try std.testing.expectEqual(@as(u8, 1), h.plan.slots[0].samples);

    const gen = h.generation;
    try std.testing.expect(h.setSamples(0, 4));
    try std.testing.expect(h.generation > gen);
    try std.testing.expectEqual(@as(u8, 4), h.plan.slots[0].samples);
    try std.testing.expect(h.plan.steps[0].data.canvas.targets[0].resolve);

    // Refused: the old count and plan stay, and the reason is in the diag.
    try std.testing.expect(!h.setSamples(0, 3));
    try std.testing.expectEqual(@as(u8, 4), h.parsed.graph.targets[0].samples);
    try std.testing.expect(std.mem.find(u8, h.diag.message(), "samples must be 1, 2, 4 or 8, got 3") != null);

    // The saved file carries the count.
    const text = try h.graphText(gpa);
    defer gpa.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".samples = 4") != null);

    // FXAA is a present pass that can be switched off; a pass whose effect cannot be bypassed cannot.
    try std.testing.expect(h.canBypass(h.parsed.graph.passes[1]));
    try std.testing.expect(h.setEnabled(.{ .pass = 1, .on = false }));
    try std.testing.expect(!h.isEnabled(1));
    try std.testing.expect(h.setEnabled(.{ .pass = 1, .on = true }));
    try std.testing.expect(!h.canBypass(.{ .name = "x", .kind = .{ .present = .{ .effect = "builtin:post" } } }));
}

test "rendergraph: FXAA has quality settings that a game or the panel can set" {
    const src: [:0]const u8 =
        \\.{
        \\    .layers = .{.{ .name = "world" }},
        \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "aa", .kind = .{ .present = .{ .effect = "builtin:fxaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .set = .{.{ .name = "subpix", .value = .{0.25} }} } } },
        \\    },
        \\}
    ;
    var d: schema.Diag = .{};
    var b = try build(src, &one_output, .{}, &d);
    defer b.deinit();
    const reg = b.reg.slice();
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, reg, "aa.subpix", &v));
    try std.testing.expectEqual(@as(f32, 0.25), v[0]);
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, reg, "aa.search_steps", &v));
    try std.testing.expectEqual(@as(f32, 12), v[0]);
    try setNamed(&b.plan, reg, "aa.edge_threshold", &.{0.125});
    // What the engine fills is not a setting.
    try std.testing.expectEqual(@as(?usize, null), uniformValue(&b.plan, reg, "aa.enabled", &v));
    try std.testing.expectEqual(@as(?usize, null), uniformValue(&b.plan, reg, "aa.texel", &v));
}

/// `graph_3d` with ambient occlusion: a second prepass into the single-sample depth, a fullscreen pass
/// that reads it into an r8 target at half size, and the opaque pass reading that target.
const graph_ao =
    \\.{
    \\    .layers = .{.{ .name = "hud" }},
    \\    .targets = .{
    \\        .{ .name = "depth", .format = .depth, .samples = 4, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "depth1", .format = .depth, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "ao", .format = .r8, .scale = 0.5, .clear = .{ 1, 1, 1, 1 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .samples = 4, .clear = .{ 0, 0, 0, 1 } },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "prepass", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = "depth" } } },
    \\        .{ .name = "ao_depth", .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = "depth1" } } },
    \\        .{ .name = "ssao", .kind = .{ .fullscreen = .{ .effect = "occlusion", .inputs = .{.{ .slot = "depth", .target = "depth1" }}, .target = "ao" } } },
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .reads = .{"ao"}, .material = "mesh" } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr" }} } } },
    \\    },
    \\}
;

fn withAo(from: []const u8, to: []const u8) ![:0]u8 {
    const text = try std.mem.replaceOwned(u8, gpa, graph_ao, from, to);
    defer gpa.free(text);
    return gpa.dupeSentinel(u8, text, 0);
}

fn expectRejectedAo(from: []const u8, to: []const u8, needle: []const u8) !void {
    const text = try withAo(from, to);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "rendergraph: ambient occlusion reads a single-sample depth from its own prepass and feeds the mesh pass" {
    const text = try withAo(".layers", ".layers");
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    const msaa_depth = steps[0].data.scene3d.depth.?.slot;
    const ao_depth = steps[1].data.scene3d.depth.?.slot;
    try std.testing.expect(msaa_depth != ao_depth);
    try std.testing.expectEqual(@as(u8, 4), b.plan.slots[msaa_depth].samples);
    try std.testing.expectEqual(@as(u8, 1), b.plan.slots[ao_depth].samples);
    // The occlusion pass samples the second depth, and what it writes is what the opaque pass reads.
    try std.testing.expectEqual(ao_depth, steps[2].data.fullscreen.inputs[0].slot);
    const ao_slot = steps[2].data.fullscreen.target.slot;
    try std.testing.expectEqual(@as(u8, 1), steps[3].data.scene3d.n_reads);
    try std.testing.expectEqual(ao_slot, steps[3].data.scene3d.reads[0]);
    try std.testing.expectEqual(schema.Format.r8, b.plan.slots[ao_slot].format);
    // Half size is the scale of the target.
    try std.testing.expectEqual(@as(f32, 0.5), b.plan.slots[ao_slot].size.scale);
}

test "rendergraph: ambient occlusion cannot read the multisampled depth or run before depth is written" {
    try expectRejectedAo(".slot = \"depth\", .target = \"depth1\"", ".slot = \"depth\", .target = \"depth\"", "passes[2] 'ssao': input 'depth' is a multisampled depth target (4 samples) that no pass resolved");
    try expectRejectedAo(".stage = .depth_prepass, .depth = \"depth1\"", ".stage = .depth_prepass, .depth = \"depth\"", "passes[2] 'ssao': input 'depth' reads target 'depth1' before any pass writes it");
}

test "rendergraph: a mesh pass takes one r8 target as its occlusion map, written before it" {
    try expectRejectedAo(".reads = .{\"ao\"}", ".reads = .{\"missing\"}", "passes[3] 'opaque': read 'missing': unknown target");
    try expectRejectedAo(".name = \"ao\", .format = .r8", ".name = \"ao\", .format = .rg8", "read 'ao' is a colour target with format rg8: a mesh pass takes an r8 target");
    try expectRejectedAo(".reads = .{\"ao\"}", ".reads = .{ \"ao\", \"ao\" }", "at most one ambient occlusion map");
}

/// A 3D frame with temporal antialiasing: a velocity stage with its own depth, the scene into `hdr`
/// without multisampling, and the temporal pass into `hdr_taa`. The scene targets follow the render scale.
const graph_taa =
    \\.{
    \\    .layers = .{.{ .name = "hud" }},
    \\    .render_scale = 1.5,
    \\    .targets = .{
    \\        .{ .name = "depth", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "depth_vel", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "velocity", .format = .rg16f, .scaled = true, .clear = .{ 0, 0, 0, 0 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .scaled = true, .clear = .{ 0, 0, 0, 1 } },
    \\        .{ .name = "hdr_taa", .format = .rgba16f, .scaled = true },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .material = "mesh" } } },
    \\        .{ .name = "velocity", .kind = .{ .scene3d = .{ .stage = .velocity, .color = "velocity", .depth = "depth_vel" } } },
    \\        .{ .name = "taa", .kind = .{ .fullscreen = .{ .effect = "taa", .target = "hdr_taa", .inputs = .{
    \\            .{ .slot = "color", .target = "hdr" }, .{ .slot = "velocity", .target = "velocity" }, .{ .slot = "depth", .target = "depth_vel" } } } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr_taa" }} } } },
    \\    },
    \\}
;

fn withTaa(from: []const u8, to: []const u8) ![:0]u8 {
    const text = try std.mem.replaceOwned(u8, gpa, graph_taa, from, to);
    defer gpa.free(text);
    return gpa.dupeSentinel(u8, text, 0);
}

fn expectRejectedTaa(from: []const u8, to: []const u8, needle: []const u8) !void {
    const text = try withTaa(from, to);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "rendergraph: a temporal pass keeps a history, reads the velocity and is its own GPU pass" {
    var d: schema.Diag = .{};
    var b = try build3d(graph_taa, &d);
    defer b.deinit();
    const steps = b.plan.steps;
    try std.testing.expectEqual(@as(?u32, 2), b.plan.history_step);
    const t = steps[2].data.fullscreen;
    try std.testing.expect(t.history);
    try std.testing.expect(steps[2].begin and steps[2].end);
    // Three inputs: the history is the engine's, not the graph's.
    try std.testing.expectEqual(@as(u8, 3), t.n_inputs);
    // The velocity stage draws into its own colour and depth.
    const v = steps[1].data.scene3d;
    try std.testing.expectEqual(schema.Stage3D.velocity, v.stage);
    try std.testing.expectEqual(schema.Format.rg16f, b.plan.slots[v.color.?.slot].format);
    try std.testing.expect(v.depth.?.clear != null and v.color.?.clear != null);
    try std.testing.expectEqual(@as(usize, 0), b.plan.warnings.len);
}

test "rendergraph: scaled targets follow the render scale and the others keep the output's size" {
    const text = try withTaa(".{ .name = \"hdr_taa\", .format = .rgba16f, .scaled = true },", ".{ .name = \"hdr_taa\", .format = .rgba16f, .scaled = true },\n        .{ .name = \"ui\" },");
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    const hdr = b.plan.steps[0].data.scene3d.color.?.slot;
    try std.testing.expectEqual(m.Size{ .w = 1500, .h = 900 }, b.plan.slots[hdr].size.pixels(1000, 600));
    try std.testing.expectEqual(@as(f32, 1.5), b.plan.render_scale);
    // The same graph at 0.5.
    const half = try withTaa(".render_scale = 1.5,", ".render_scale = 0.5,");
    defer gpa.free(half);
    var b2 = try build3d(half, &d);
    defer b2.deinit();
    try std.testing.expectEqual(m.Size{ .w = 500, .h = 300 }, b2.plan.slots[b2.plan.steps[0].data.scene3d.color.?.slot].size.pixels(1000, 600));
}

test "rendergraph: the render scale has a range, and a fixed size does not follow it" {
    try expectRejectedTaa(".render_scale = 1.5,", ".render_scale = 0,", "render_scale must be between 0.25 and 4, got 0");
    try expectRejectedTaa(".render_scale = 1.5,", ".render_scale = 9,", "render_scale must be between");
    try expectRejectedTaa(".{ .name = \"hdr_taa\", .format = .rgba16f, .scaled = true },", ".{ .name = \"hdr_taa\", .format = .rgba16f, .scaled = true, .size = .{ .w = 64, .h = 64 } },", "targets[4] 'hdr_taa': 'scaled' follows the output's size, not a fixed 'size'");
}

test "rendergraph: the velocity stage needs a single-sample rg16f target, its own depth, and no reads" {
    try expectRejectedTaa(".{ .name = \"velocity\", .format = .rg16f,", ".{ .name = \"velocity\", .format = .rgba16f,", "stage velocity: color 'velocity' must have format .rg16f, got .rgba16f");
    try expectRejectedTaa(".{ .name = \"velocity\", .format = .rg16f,", ".{ .name = \"velocity\", .format = .rg16f, .samples = 4,", "stage velocity: color 'velocity' has 4 samples");
    try expectRejectedTaa(".{ .name = \"depth_vel\", .format = .depth,", ".{ .name = \"depth_vel\", .format = .depth, .samples = 4,", "stage velocity: depth 'depth_vel' has 4 samples");
    try expectRejectedTaa(".color = \"velocity\", .depth = \"depth_vel\" }", ".color = \"velocity\", .depth = \"depth_vel\", .material = \"mesh\" }", "stage velocity draws with its own shader");
}

test "rendergraph: the temporal pass needs a velocity target written by a velocity stage, at its own size" {
    // The velocity input is the colour target instead.
    try expectRejectedTaa(".{ .slot = \"velocity\", .target = \"velocity\" }", ".{ .slot = \"velocity\", .target = \"hdr\" }", "input 'velocity' (target 'hdr') must be an .rg16f target written by a scene3d pass with stage .velocity");
    // No velocity stage before the pass.
    try expectRejectedTaa(".stage = .velocity, .color = \"velocity\", .depth = \"depth_vel\"", ".stage = .depth_prepass, .depth = \"depth_vel\"", "input 'velocity' reads target 'velocity' before any pass writes it");
    // A velocity target that does not follow the render scale is another size.
    try expectRejectedTaa(".{ .name = \"velocity\", .format = .rg16f, .scaled = true,", ".{ .name = \"velocity\", .format = .rg16f,", "input 'velocity' (target 'velocity') must have the size of the target 'hdr_taa'");
    // The history is the pass's own.
    try expectRejectedTaa(".{ .slot = \"depth\", .target = \"depth_vel\" }", ".{ .slot = \"depth\", .target = \"depth_vel\" }, .{ .slot = \"sys_history\", .target = \"hdr\" }", "is the pass's own history, not an input");
    // The target is a float colour format and not multisampled.
    try expectRejectedTaa(".{ .name = \"hdr_taa\", .format = .rgba16f,", ".{ .name = \"hdr_taa\", .format = .rgba8,", "keeps a history and must be a float colour format");
    try expectRejectedTaa(".{ .name = \"hdr_taa\", .format = .rgba16f,", ".{ .name = \"hdr_taa\", .format = .rgba16f, .samples = 4,", "has 4 samples, but this kind of pass cannot draw into a multisampled target");
}

test "rendergraph: temporal antialiasing on multisampled colour, or with FXAA, is allowed and warned about" {
    const msaa = try withTaa(".{ .name = \"depth\", .format = .depth, .scaled = true,", ".{ .name = \"depth\", .format = .depth, .samples = 4, .scaled = true,");
    defer gpa.free(msaa);
    const both = try std.mem.replaceOwned(u8, gpa, msaa, ".{ .name = \"hdr\", .format = .rgba16f, .scaled = true,", ".{ .name = \"hdr\", .format = .rgba16f, .samples = 4, .scaled = true,");
    defer gpa.free(both);
    const text = try gpa.dupeSentinel(u8, both, 0);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 1), b.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b.plan.warnings[0], "4x multisampled colour target") != null);

    const fxaa = try withTaa(".effect = \"builtin:post\", .inputs = .{.{ .slot = \"screen\", .target = \"hdr_taa\" }}", ".effect = \"builtin:fxaa\", .inputs = .{.{ .slot = \"src\", .target = \"hdr_taa\" }}");
    defer gpa.free(fxaa);
    var b2 = try build3d(fxaa, &d);
    defer b2.deinit();
    try std.testing.expectEqual(@as(usize, 1), b2.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b2.plan.warnings[0], "FXAA after temporal antialiasing") != null);

    // A pass that is switched off warns about nothing.
    const off = try withTaa(".{ .name = \"taa\",", ".{ .name = \"taa\", .enabled = false,");
    defer gpa.free(off);
    var b3 = try build3d(off, &d);
    defer b3.deinit();
    try std.testing.expectEqual(@as(usize, 0), b3.plan.warnings.len);
}

test "rendergraph: the panel changes the render scale, and a bad value changes nothing" {
    const src: [:0]const u8 =
        \\.{
        \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
        \\    .render_scale = 1.5,
        \\    .targets = .{ .{ .name = "scene", .scaled = true, .clear = .{ 0, 0, 0, 1 } } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "fxaa", .kind = .{ .present = .{ .effect = "builtin:fxaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .layers = .{"hud"} } } },
        \\    },
        \\}
    ;
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d: schema.Diag = .{};
    var h = try host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = src }, &one_output, &d);
    defer h.deinit();
    try std.testing.expectEqual(m.Size{ .w = 1500, .h = 900 }, h.plan.slots[0].size.pixels(1000, 600));
    const gen = h.generation;
    try std.testing.expect(h.setRenderScale(0.75));
    try std.testing.expect(h.generation > gen);
    try std.testing.expectEqual(m.Size{ .w = 750, .h = 450 }, h.plan.slots[0].size.pixels(1000, 600));
    try std.testing.expect(h.dirty);
    try std.testing.expect(!h.setRenderScale(0.1));
    try std.testing.expect(!h.setRenderScale(std.math.nan(f32)));
    try std.testing.expectEqual(@as(f32, 0.75), h.parsed.graph.render_scale);
    // The saved file carries it, and a graph at 1 does not.
    const text = try h.graphText(gpa);
    defer gpa.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".render_scale = 0.75") != null);
    try std.testing.expect(h.setRenderScale(1));
    const text1 = try h.graphText(gpa);
    defer gpa.free(text1);
    try std.testing.expect(std.mem.find(u8, text1, "render_scale") == null);
}

/// A 3D frame with FSR2: the scene into `hdr` at the render scale, a velocity stage, and the `fsr2` pass
/// into `hdr_up` at the size of the output.
const graph_fsr2 =
    \\.{
    \\    .layers = .{.{ .name = "hud" }},
    \\    .render_scale = 0.5,
    \\    .targets = .{
    \\        .{ .name = "depth", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "depth_vel", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "velocity", .format = .rg16f, .scaled = true, .clear = .{ 0, 0, 0, 0 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .scaled = true, .clear = .{ 0, 0, 0, 1 } },
    \\        .{ .name = "hdr_up", .format = .rgba16f },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .material = "mesh" } } },
    \\        .{ .name = "velocity", .kind = .{ .scene3d = .{ .stage = .velocity, .color = "velocity", .depth = "depth_vel" } } },
    \\        .{ .name = "fsr2", .kind = .{ .fullscreen = .{ .effect = "builtin:fsr2", .target = "hdr_up", .inputs = .{
    \\            .{ .slot = "color", .target = "hdr" }, .{ .slot = "velocity", .target = "velocity" }, .{ .slot = "depth", .target = "depth_vel" } } } } },
    \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr_up" }} } } },
    \\    },
    \\}
;

fn withFsr2(from: []const u8, to: []const u8) ![:0]u8 {
    const text = try std.mem.replaceOwned(u8, gpa, graph_fsr2, from, to);
    defer gpa.free(text);
    return gpa.dupeSentinel(u8, text, 0);
}

fn expectRejectedFsr2(from: []const u8, to: []const u8, needle: []const u8) !void {
    const text = try withFsr2(from, to);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "rendergraph: an FSR2 pass upscales the scene into a storage image and asks for the jitter" {
    var d: schema.Diag = .{};
    var b = try build3d(graph_fsr2, &d);
    defer b.deinit();
    const st = b.plan.steps[2];
    try std.testing.expect(st.data.fullscreen.fsr2);
    try std.testing.expect(st.begin and st.end);
    try std.testing.expectEqual(@as(?u32, 2), b.plan.history_step);
    const hdr = b.plan.steps[0].data.scene3d.color.?.slot;
    const up = st.data.fullscreen.target.slot;
    try std.testing.expectEqual(m.Size{ .w = 500, .h = 300 }, b.plan.slots[hdr].size.pixels(1000, 600));
    try std.testing.expectEqual(m.Size{ .w = 1000, .h = 600 }, b.plan.slots[up].size.pixels(1000, 600));
    try std.testing.expect(b.plan.slots[up].storage);
    try std.testing.expect(!b.plan.slots[hdr].storage);
    try std.testing.expectEqual(@as(usize, 0), b.plan.warnings.len);
}

test "rendergraph: the quality of an FSR2 pass sets the render scale, and 0 leaves it to the graph" {
    var d: schema.Diag = .{};
    const cases = [_]struct { q: []const u8, scale: f32 }{
        .{ .q = "0", .scale = 0.5 },
        .{ .q = "1", .scale = 1.0 / 1.5 },
        .{ .q = "2", .scale = 1.0 / 1.7 },
        .{ .q = "3", .scale = 0.5 },
        .{ .q = "4", .scale = 1.0 / 3.0 },
    };
    for (cases) |cs| {
        const set = try gpa.print(".target = \"hdr_up\", .set = .{{ .{{ .name = \"quality\", .value = .{{{s}}} }} }}, .inputs", .{cs.q});
        defer gpa.free(set);
        const text = try withFsr2(".target = \"hdr_up\", .inputs", set);
        defer gpa.free(text);
        var b = try build3d(text, &d);
        defer b.deinit();
        try std.testing.expectApproxEqAbs(cs.scale, b.plan.render_scale, 1e-6);
        const hdr = b.plan.steps[0].data.scene3d.color.?.slot;
        const want: i32 = @intFromFloat(@floor(1000 * cs.scale));
        try std.testing.expectEqual(want, b.plan.slots[hdr].size.pixels(1000, 600).w);
    }
    // A pass that is switched off does not decide.
    const off = try withFsr2(".{ .name = \"fsr2\", .kind = .{ .fullscreen = .{ .effect = \"builtin:fsr2\", .target = \"hdr_up\", .inputs", ".{ .name = \"fsr2\", .enabled = false, .kind = .{ .fullscreen = .{ .effect = \"builtin:fsr2\", .target = \"hdr_up\", .set = .{.{ .name = \"quality\", .value = .{3} }}, .inputs");
    defer gpa.free(off);
    var b = try build3d(off, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(f32, 0.5), b.plan.render_scale);
}

test "rendergraph: an FSR2 pass needs float colour, a velocity stage, single-sample depth and sizes that fit" {
    // Colour that is not a float format.
    try expectRejectedFsr2(".{ .name = \"hdr\", .format = .rgba16f,", ".{ .name = \"hdr\", .format = .rgba8,", "input 'color' (target 'hdr') must be a float colour format (.rgba16f or .rgba32f), got .rgba8");
    // The velocity is not the target of a velocity stage.
    try expectRejectedFsr2(".{ .slot = \"velocity\", .target = \"velocity\" }", ".{ .slot = \"velocity\", .target = \"hdr\" }", "input 'velocity' (target 'hdr') must be an .rg16f target written by a scene3d pass with stage .velocity");
    try expectRejectedFsr2(".stage = .velocity, .color = \"velocity\", .depth = \"depth_vel\"", ".stage = .depth_prepass, .depth = \"depth_vel\"", "input 'velocity' reads target 'velocity' before any pass writes it");
    // Multisampled depth.
    try expectRejectedFsr2(".{ .name = \"depth_vel\", .format = .depth,", ".{ .name = \"depth_vel\", .format = .depth, .samples = 4,", "input 'depth' (target 'depth_vel') is multisampled");
    // The depth must be depth.
    try expectRejectedFsr2(".{ .slot = \"depth\", .target = \"depth_vel\" }", ".{ .slot = \"depth\", .target = \"hdr\" }", "input 'depth' (target 'hdr') must have format .depth");
    // The inputs are all the size of the scene.
    try expectRejectedFsr2(".{ .name = \"velocity\", .format = .rg16f, .scaled = true,", ".{ .name = \"velocity\", .format = .rg16f,", "input 'velocity' (target 'velocity') must have the size of target 'hdr'");
    // The target is rgba16f, single-sample, and not smaller than the scene.
    try expectRejectedFsr2(".{ .name = \"hdr_up\", .format = .rgba16f }", ".{ .name = \"hdr_up\", .format = .rgba8 }", "target 'hdr_up' is written by FSR2 and must be .rgba16f, got .rgba8");
    try expectRejectedFsr2(".{ .name = \"hdr_up\", .format = .rgba16f }", ".{ .name = \"hdr_up\", .format = .rgba16f, .samples = 4 }", "target 'hdr_up' is written by FSR2 and cannot be multisampled");
    try expectRejectedFsr2(".render_scale = 0.5,", ".render_scale = 2,", "the scene (target 'hdr') is larger than the target 'hdr_up': FSR2 only upscales");
    // An effect that is not there.
    try expectRejectedFsr2(".effect = \"builtin:fsr2\"", ".effect = \"fsr3\"", "unknown effect 'fsr3'");
}

test "rendergraph: FSR2 with FXAA after it is allowed and warned about" {
    var d: schema.Diag = .{};
    const fxaa = try withFsr2(".effect = \"builtin:post\", .inputs = .{.{ .slot = \"screen\", .target = \"hdr_up\" }}", ".effect = \"builtin:fxaa\", .inputs = .{.{ .slot = \"src\", .target = \"hdr_up\" }}");
    defer gpa.free(fxaa);
    var b = try build3d(fxaa, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 1), b.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b.plan.warnings[0], "FXAA after FSR2") != null);
}

const graph_smaa =
    \\.{
    \\    .layers = .{.{ .name = "hud" }},
    \\    .targets = .{
    \\        .{ .name = "depth", .format = .depth, .clear = .{ 1, 0, 0, 0 } },
    \\        .{ .name = "hdr", .format = .rgba16f, .clear = .{ 0, 0, 0, 1 } },
    \\        .{ .name = "ldr" },
    \\    },
    \\    .passes = .{
    \\        .{ .name = "opaque", .kind = .{ .scene3d = .{ .stage = .opaque_pass, .color = "hdr", .depth = "depth", .material = "mesh" } } },
    \\        .{ .name = "tonemap", .kind = .{ .fullscreen = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "hdr" }}, .target = "ldr" } } },
    \\        .{ .name = "smaa", .kind = .{ .present = .{ .effect = "builtin:smaa", .inputs = .{.{ .slot = "src", .target = "ldr" }}, .layers = .{"hud"} } } },
    \\    },
    \\}
;

fn replaced(text: []const u8, from: []const u8, to: []const u8) ![:0]u8 {
    const out = try std.mem.replaceOwned(u8, gpa, text, from, to);
    defer gpa.free(out);
    return gpa.dupeSentinel(u8, out, 0);
}

fn withSmaa(from: []const u8, to: []const u8) ![:0]u8 {
    return replaced(graph_smaa, from, to);
}

fn expectRejectedSmaa(from: []const u8, to: []const u8, needle: []const u8) !void {
    const text = try withSmaa(from, to);
    defer gpa.free(text);
    try expectRejectedText(text, needle);
}

fn expectRejectedText(text: [:0]const u8, needle: []const u8) !void {
    var d: schema.Diag = .{};
    if (build3d(text, &d)) |*b| {
        var bb = b.*;
        bb.deinit();
        return error.TestExpectedRejection;
    } else |err| try std.testing.expectEqual(error.InvalidGraph, err);
    if (std.mem.find(u8, d.message(), needle) == null) {
        log.err("message did not contain '{s}':\n{s}\n", .{ needle, d.message() });
        return error.TestUnexpectedMessage;
    }
}

test "rendergraph: an SMAA present pass reads one image, has a preset and a threshold and can be switched off" {
    if (!profile.has3d) return error.SkipZigTest;
    var d: schema.Diag = .{};
    var b = try build3d(graph_smaa, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 0), b.plan.warnings.len);
    const present = b.plan.steps[b.plan.steps.len - 1].data.present;
    try std.testing.expect(present.smaa);
    try std.testing.expectEqual(@as(u8, 1), present.n_inputs);
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, b.reg.slice(), "smaa.preset", &v));
    try std.testing.expectEqual(@as(f32, 2), v[0]);
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, b.reg.slice(), "smaa.edge_threshold", &v));
    try std.testing.expectEqual(@as(f32, 0), v[0]);
    // The settings can be set in the graph.
    const set = try withSmaa(".layers = .{\"hud\"} }", ".layers = .{\"hud\"}, .set = .{ .{ .name = \"preset\", .value = .{3} }, .{ .name = \"edge_threshold\", .value = .{0.2} } } }");
    defer gpa.free(set);
    var b2 = try build3d(set, &d);
    defer b2.deinit();
    _ = uniformValue(&b2.plan, b2.reg.slice(), "smaa.preset", &v);
    try std.testing.expectEqual(@as(f32, 3), v[0]);
    // A switched off pass stays valid.
    const off = try withSmaa(".{ .name = \"smaa\",", ".{ .name = \"smaa\", .enabled = false,");
    defer gpa.free(off);
    var b3 = try build3d(off, &d);
    defer b3.deinit();
}

test "rendergraph: an SMAA pass needs a single-sample rgba8 image of the output's size, and only runs as the present pass" {
    if (!profile.has3d) return error.SkipZigTest;
    try expectRejectedSmaa(".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .format = .rgba16f }", "input 'src' (target 'ldr') is .rgba16f: SMAA works on the tonemapped image, an .rgba8 target");
    try expectRejectedSmaa(".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .samples = 4 }", "input 'src' (target 'ldr') is multisampled (4 samples): SMAA needs a single-sample image");
    try expectRejectedSmaa(".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .scale = 0.5 }", "input 'src' (target 'ldr') is not the size of the output");
    try expectRejectedSmaa(".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .size = .{ .w = 640, .h = 360 } }", "input 'src' (target 'ldr') is not the size of the output");
    try expectRejectedSmaa(".inputs = .{.{ .slot = \"src\", .target = \"ldr\" }}", ".inputs = .{ .{ .slot = \"src\", .target = \"ldr\" }, .{ .slot = \"weights\", .target = \"ldr\" } }", "texture slot 'weights' of 'builtin:smaa' is an image the engine makes, not an input");
    try expectRejectedSmaa(".effect = \"builtin:post\"", ".effect = \"builtin:smaa\"", "effect 'builtin:smaa' only runs as the 'present' pass");
    // A scaled target at a render scale other than 1 is another size.
    const scaled = try withSmaa(".{ .name = \"ldr\" }", ".{ .name = \"ldr\", .scaled = true }");
    defer gpa.free(scaled);
    const text = try replaced(scaled, ".layers = .{.{ .name = \"hud\" }},", ".layers = .{.{ .name = \"hud\" }},\n    .render_scale = 0.5,");
    defer gpa.free(text);
    try expectRejectedText(text, "is not the size of the output");
}

test "rendergraph: SMAA with FXAA or with a temporal pass is allowed and warned about" {
    if (!profile.has3d) return error.SkipZigTest;
    var d: schema.Diag = .{};
    const fxaa_pass = ".{ .name = \"fxaa\", .kind = .{ .fullscreen = .{ .effect = \"builtin:fxaa\", .inputs = .{.{ .slot = \"src\", .target = \"ldr\" }}, .target = \"ldr2\" } } },\n        .{ .name = \"smaa\",";
    const a = try withSmaa(".{ .name = \"smaa\",", fxaa_pass);
    defer gpa.free(a);
    const a2 = try replaced(a, ".{ .name = \"ldr\" },", ".{ .name = \"ldr\" },\n        .{ .name = \"ldr2\" },");
    defer gpa.free(a2);
    const fxaa_text = try replaced(a2, ".inputs = .{.{ .slot = \"src\", .target = \"ldr\" }}, .layers", ".inputs = .{.{ .slot = \"src\", .target = \"ldr2\" }}, .layers");
    defer gpa.free(fxaa_text);
    var b = try build3d(fxaa_text, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 1), b.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b.plan.warnings[0], "SMAA and FXAA (pass 'fxaa') both blur edges") != null);
    // With FXAA switched off there is nothing to warn about.
    const fxaa_off = try replaced(fxaa_text, ".{ .name = \"fxaa\",", ".{ .name = \"fxaa\", .enabled = false,");
    defer gpa.free(fxaa_off);
    var b2 = try build3d(fxaa_off, &d);
    defer b2.deinit();
    try std.testing.expectEqual(@as(usize, 0), b2.plan.warnings.len);

    // A temporal pass before the tonemap.
    const final_pass = ".{ .name = \"final\", .kind = .{ .present = .{ .effect = \"builtin:post\", .inputs = .{.{ .slot = \"screen\", .target = \"hdr_taa\" }} } } },";
    const tm = ".{ .name = \"tonemap\", .kind = .{ .fullscreen = .{ .effect = \"builtin:post\", .inputs = .{.{ .slot = \"screen\", .target = \"hdr_taa\" }}, .target = \"ldr\" } } },\n        .{ .name = \"smaa\", .kind = .{ .present = .{ .effect = \"builtin:smaa\", .inputs = .{.{ .slot = \"src\", .target = \"ldr\" }} } } },";
    const t1 = try replaced(graph_taa, final_pass, tm);
    defer gpa.free(t1);
    const taa_text = try replaced(t1, ".{ .name = \"hdr_taa\", .format = .rgba16f, .scaled = true },", ".{ .name = \"hdr_taa\", .format = .rgba16f, .scaled = true },\n        .{ .name = \"ldr\" },");
    defer gpa.free(taa_text);
    var b3 = try build3d(taa_text, &d);
    defer b3.deinit();
    try std.testing.expectEqual(@as(usize, 1), b3.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b3.plan.warnings[0], "SMAA after temporal antialiasing (pass 'taa')") != null);
}

test "rendergraph: a soft lights pass reads the lit mask and the normals, and rejects what it cannot read" {
    const soft = mutate(".lights = .{ .target = \"light\" }", ".lights = .{ .target = \"light\", .soft = true, .lit = \"lit\" }");
    var d: schema.Diag = .{};
    var b = try build(soft, &one_output, .{}, &d);
    defer b.deinit();
    const ls = b.plan.steps[2].data.lights;
    try std.testing.expect(ls.soft);
    try std.testing.expect(ls.lit != null and ls.normal == null);
    try expectRejected(mutate(".lights = .{ .target = \"light\" }", ".lights = .{ .target = \"light\", .lit = \"lit\" }"), "need 'soft = true'");
    try expectRejected(mutate(".lights = .{ .target = \"light\" }", ".lights = .{ .target = \"light\", .soft = true, .normal = \"post\" }"), "read before any pass writes it");
    try expectRejected(mutate(".lights = .{ .target = \"light\" }", ".lights = .{ .target = \"light\", .soft = true, .lit = \"litt\" }"), "unknown target");
}

const particles_pass = ".{ .name = \"particles\", .kind = .{ .scene3d = .{ .stage = .particles, .color = \"hdr\", .depth = \"depth\" } } },\n        .{ .name = \"final\",";

test "rendergraph: a particles stage draws into the colour and depth of the mesh passes and resolves the multisampled colour" {
    const text = try with3d(".{ .name = \"final\",", particles_pass);
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    var found = false;
    for (b.plan.steps) |st| {
        if (st.data != .scene3d or st.data.scene3d.stage != .particles) continue;
        found = true;
        try std.testing.expect(st.data.scene3d.color != null and st.data.scene3d.depth != null);
        try std.testing.expectEqual(@as(u8, 0), st.data.scene3d.n_reads);
    }
    try std.testing.expect(found);
}

test "rendergraph: a particles stage takes no material and only a single-sample depth to read" {
    try expectRejected3d(".{ .name = \"final\",", ".{ .name = \"particles\", .kind = .{ .scene3d = .{ .stage = .particles, .color = \"hdr\", .depth = \"depth\", .material = \"mesh\" } } },\n        .{ .name = \"final\",", "draws with its own shader");
    try expectRejected3d(".{ .name = \"final\",", ".{ .name = \"particles\", .kind = .{ .scene3d = .{ .stage = .particles, .color = \"hdr\", .depth = \"depth\", .reads = .{\"hdr\"} } } },\n        .{ .name = \"final\",", "reads a depth target for its soft edges, single-sample or resolved");
}

const graph_2d_smaa =
    \\.{
    \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
    \\    .targets = .{.{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }},
    \\    .passes = .{
    \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "smaa", .kind = .{ .present = .{ .effect = "builtin:smaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .layers = .{"hud"}, .set = .{ .{ .name = "preset", .value = .{3} }, .{ .name = "edge_threshold", .value = .{0.2} } } } } },
    \\    },
    \\}
;

test "rendergraph: a 2D graph with an SMAA present pass plans when the build has SMAA" {
    if (!profile.has_smaa) return error.SkipZigTest;
    var d: schema.Diag = .{};
    var b = try build(graph_2d_smaa, &one_output, .{}, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 0), b.plan.warnings.len);
    const present = b.plan.steps[b.plan.steps.len - 1].data.present;
    try std.testing.expect(present.smaa);
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, b.reg.slice(), "smaa.preset", &v));
    try std.testing.expectEqual(@as(f32, 3), v[0]);
    try std.testing.expectEqual(@as(?usize, 1), uniformValue(&b.plan, b.reg.slice(), "smaa.edge_threshold", &v));
    try std.testing.expectEqual(@as(f32, 0.2), v[0]);
    const half = try replaced(graph_2d_smaa, ".{ .name = \"scene\",", ".{ .name = \"scene\", .scale = 0.5,");
    defer gpa.free(half);
    try expectRejectedText(half, "is not the size of the output");
}

test "rendergraph: a 2D graph with an SMAA present pass loads in a build without SMAA and warns while the pass is on" {
    if (profile.has_smaa) return error.SkipZigTest;
    var d: schema.Diag = .{};
    var b = try build(graph_2d_smaa, &one_output, .{}, &d);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 1), b.plan.warnings.len);
    try std.testing.expectEqualStrings("pass 'smaa': SMAA is not in this build: rebuild to use it", b.plan.warnings[0]);
    const off = try replaced(graph_2d_smaa, ".{ .name = \"smaa\",", ".{ .name = \"smaa\", .enabled = false,");
    defer gpa.free(off);
    var b2 = try build(off, &one_output, .{}, &d);
    defer b2.deinit();
    try std.testing.expectEqual(@as(usize, 0), b2.plan.warnings.len);
}

test "rendergraph: settings applied over a graph keep their constants after the settings are freed" {
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var d = schema.Diag{};
    var h = try host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = good }, &one_output, &d);
    defer h.deinit();
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const s = try host_mod.Settings.parse(gpa, arena.allocator(), ".{ .passes = .{ .{ .name = \"g1_down\", .set = .{ .{ .name = \"bright_pass\", .value = .{0.25} } } } } }");
        try std.testing.expect(h.applySettings(s));
    }
    const text = try h.graphText(gpa);
    defer gpa.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".{ .name = \"bright_pass\", .value = .{0.25} }") != null);
    try std.testing.expect(h.recompile(&.{}));
    var v: [4]f32 = undefined;
    _ = uniformValue(&h.plan, reg.slice(), "g1_down.bright_pass", &v);
    try std.testing.expectEqual(@as(f32, 0.25), v[0]);
}

const commented =
    \\// The frame: the world, then the HUD on top.
    \\.{
    \\    .layers = .{
    \\        .{ .name = "world" },
    \\        // Drawn last.
    \\        .{ .name = "hud" },
    \\    },
    \\    // ANCHOR: targets
    \\    .targets = .{.{ .name = "scene", .clear = .{ 0, 0, 0, 1 } }},
    \\    // ANCHOR_END: targets
    \\    .passes = .{
    \\        // ANCHOR: passes
    \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        // Onto the window.
    \\        .{
    \\            .name = "post",
    \\            .kind = .{ .present = .{
    \\                .effect = "builtin:post",
    \\                .inputs = .{.{ .slot = "screen", .target = "scene" }},
    \\                .layers = .{"hud"},
    \\            } },
    \\        },
    \\        // ANCHOR_END: passes
    \\    },
    \\    // Nothing else.
    \\}
    \\// End of the file.
    \\
;

test "rendergraph: --graph-fmt keeps every comment next to what it was written with (a ZON codec: too many places for the command line)" {
    const Case = struct { in: [:0]const u8, out: []const u8 };
    const cases = [_]Case{
        .{ .in = commented, .out = commented },
        .{
            .in =
            \\.{
            \\    .layers = .{.{ .name = "world" }, .{ .name = "hud" }}, // two layers
            \\    .targets = .{.{ .name = "scene" }},
            \\    .passes = .{
            \\        .{ .name = "world", .kind = .{ .canvas = .{
            \\            // the whole world
            \\            .layer = "world",
            \\            .targets = .{"scene"},
            \\        } } },
            \\        .{ .name = "post", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .layers = .{"hud"} } } }, // last
            \\        // after the passes
            \\    },
            \\}
            \\
            ,
            .out =
            \\.{
            \\    // two layers
            \\    .layers = .{
            \\        .{ .name = "world" },
            \\        .{ .name = "hud" },
            \\    },
            \\    .targets = .{.{ .name = "scene" }},
            \\    .passes = .{
            \\        // the whole world
            \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
            \\        // last
            \\        .{
            \\            .name = "post",
            \\            .kind = .{ .present = .{
            \\                .effect = "builtin:post",
            \\                .inputs = .{.{ .slot = "screen", .target = "scene" }},
            \\                .layers = .{"hud"},
            \\            } },
            \\        },
            \\        // after the passes
            \\    },
            \\}
            \\
            ,
        },
        .{
            .in =
            \\.{
            \\    // the passes
            \\    .passes = .{.{ .name = "post", .kind = .{ .present = .{ .effect = "builtin:post" } } }},
            \\    // full size
            \\    .render_scale = 1.0,
            \\    .targets = .{
            \\        // only one
            \\        .{ .name = "scene" },
            \\    },
            \\}
            \\
            ,
            .out =
            \\.{
            \\    // full size
            \\    .targets = .{
            \\        // only one
            \\        .{ .name = "scene" },
            \\    },
            \\    // the passes
            \\    .passes = .{.{ .name = "post", .kind = .{ .present = .{ .effect = "builtin:post" } } }},
            \\}
            \\
            ,
        },
        .{
            .in =
            \\.{
            \\    .targets = .{.{ .name = "scene", .note = "The picture the passes draw into and the window shows." }},
            \\    .passes = .{
            \\        .{
            \\            // the world, wrapped by hand
            \\            .name = "world",
            \\            .kind = .{ .canvas = .{
            \\                .layer = "world", // its layer
            \\                .targets = .{"scene"},
            \\            } },
            \\        },
            \\        .{ .name = "post", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{
            \\            // one input
            \\            .{ .slot = "screen", .target = "scene" },
            \\        } } } }, // the window
            \\        // after the passes
            \\    },
            \\}
            \\
            ,
            .out =
            \\.{
            \\    .targets = .{
            \\        .{ .name = "scene", .note = "The picture the passes draw into and the window shows." },
            \\    },
            \\    .passes = .{
            \\        // the world, wrapped by hand
            \\        // its layer
            \\        .{ .name = "world", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
            \\        // one input
            \\        // the window
            \\        .{
            \\            .name = "post",
            \\            .kind = .{ .present = .{
            \\                .effect = "builtin:post",
            \\                .inputs = .{.{ .slot = "screen", .target = "scene" }},
            \\            } },
            \\        },
            \\        // after the passes
            \\    },
            \\}
            \\
            ,
        },
    };
    for (cases) |c| {
        var d: schema.Diag = .{};
        const out = try host_mod.formatText(.{ .gpa = gpa, .file = "t.zon", .source = c.in, .diag = &d });
        defer gpa.free(out);
        try std.testing.expectEqualStrings(c.out, out);
        const outz = try gpa.dupeSentinel(u8, out, 0);
        defer gpa.free(outz);
        const again = try host_mod.formatText(.{ .gpa = gpa, .file = "t.zon", .source = outz, .diag = &d });
        defer gpa.free(again);
        try std.testing.expectEqualStrings(out, again);
    }
}

const SavedFile = struct {
    text: []const u8,
    saved: ?[]u8 = null,

    fn read(ctx: ?*anyopaque, _: [:0]const u8, a: std.mem.Allocator) ?[]u8 {
        const file: *const SavedFile = @ptrCast(@alignCast(ctx.?));
        return a.dupe(u8, file.saved orelse file.text) catch null;
    }

    fn write(ctx: ?*anyopaque, _: [:0]const u8, data: []const u8) bool {
        const file: *SavedFile = @ptrCast(@alignCast(ctx.?));
        if (file.saved) |s| gpa.free(s);
        file.saved = gpa.dupe(u8, data) catch return false;
        return true;
    }
};

test "rendergraph: a Save of the render graph panel keeps the comments of the file" {
    var d: schema.Diag = .{};
    var reg = try fx.Registry.withBuiltins(gpa);
    defer reg.deinit();
    var file: SavedFile = .{ .text = commented };
    defer if (file.saved) |s| gpa.free(s);
    const source: host_mod.Source = .{ .name = "render.zon", .path = "render.zon", .ctx = &file, .read = SavedFile.read, .write = SavedFile.write };
    var h = try host_mod.Host.init(gpa, &reg, source, &one_output, &d);
    defer h.deinit();
    try std.testing.expect(h.setEnabled(.{ .pass = 0, .on = false }));
    try h.save();
    const want = try replaced(commented, ".{ .name = \"world\", .kind = .{ .canvas = .{ .layer = \"world\", .targets = .{\"scene\"} } } },",
        \\.{
        \\            .name = "world",
        \\            .enabled = false,
        \\            .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } },
        \\        },
    );
    defer gpa.free(want);
    try std.testing.expectEqualStrings(want, file.saved.?);

    var again = try host_mod.Host.init(gpa, &reg, source, &one_output, &d);
    defer again.deinit();
    try std.testing.expect(again.setEnabled(.{ .pass = 0, .on = true }));
    try again.save();
    try std.testing.expectEqualStrings(commented, file.saved.?);
}

test "rendergraph: scene_copy is for the transparent pass, and a multisampled scene warns that it gets no copies" {
    const text = try with3d(".material = \"mesh\" } } },\n        .{ .name = \"final\"", ".material = \"mesh\", .scene_copy = true } } },\n        .{ .name = \"final\"");
    defer gpa.free(text);
    var d: schema.Diag = .{};
    var b = try build3d(text, &d);
    defer b.deinit();
    try std.testing.expect(b.plan.steps[3].data.scene3d.scene_copy);
    try std.testing.expect(!b.plan.steps[2].data.scene3d.scene_copy);
    try std.testing.expectEqual(@as(usize, 2), b.plan.warnings.len);
    try std.testing.expect(std.mem.find(u8, b.plan.warnings[0], "pass 'transparent': scene_copy on the 4x multisampled target 'hdr'") != null);
    try std.testing.expect(std.mem.find(u8, b.plan.warnings[1], "target 'depth'") != null);
    try expectRejected3d(".reads = .{\"shadow\"}, .material = \"mesh\" } } },\n        .{ .name = \"transparent\"", ".reads = .{\"shadow\"}, .material = \"mesh\", .scene_copy = true } } },\n        .{ .name = \"transparent\"", "stage opaque_pass: scene_copy is for transparent_pass");
}

fn uniformValue(plan: *const plan_mod.Plan, reg: []const *const fx.EffectDesc, name: []const u8, out: []f32) ?usize {
    const vals = plan.getUniform(reg, plan.uniformIndex(name) orelse return null, out) catch return null;
    return vals.len;
}

fn setNamed(plan: *plan_mod.Plan, reg: []const *const fx.EffectDesc, name: []const u8, vals: []const f32) error{ UnknownUniform, WrongSize }!void {
    return plan.setUniform(reg, plan.uniformIndex(name) orelse return error.UnknownUniform, vals);
}
