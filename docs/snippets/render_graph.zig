const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const graph_text: [:0]const u8 = @embedFile("render_graph.zon");

// ANCHOR: uniform
const Hud = struct {
    danger: e.gfx.Gfx.Uniform,
    hero_uv: e.gfx.Gfx.Uniform,

    fn init(gx: *e.gfx.Gfx) !Hud {
        return .{ .danger = try gx.uniform("post.danger"), .hero_uv = try gx.uniform("post.hero_uv") };
    }

    fn onHit(hud: Hud, gx: *e.gfx.Gfx, danger: f32) !void {
        try gx.setUniform(hud.danger, danger);
        try gx.setUniform(hud.hero_uv, e.math.v2(0.5, 0.6));
    }
};
// ANCHOR_END: uniform

const Bare = struct {};

fn harness() !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "render-graph-doc", .assets = false, .audio = false });
    errdefer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph_text }));
    return h;
}

test "render graph: the page's graph loads, and a game sets a uniform through the handle of its pass and field name" {
    var h = try harness();
    defer h.deinit();
    const hud = try Hud.init(h.ctx.gfx);
    try hud.onHit(h.ctx.gfx, 0.4);
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("post.danger"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.4), v[0]);
    try std.testing.expectEqual(@as(usize, 2), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("post.hero_uv"), &v)).len);
    try std.testing.expectEqual(@as(f32, 0.6), v[1]);
    try std.testing.expectEqual(@as(usize, 1), (try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("glow_down.bright_pass"), &v)).len);
    try std.testing.expectEqual(@as(f32, 1), v[0]);
}

test "render graph: an unknown name, a wrong size and an engine field are errors" {
    var h = try harness();
    defer h.deinit();
    try std.testing.expectError(error.UnknownUniform, h.ctx.gfx.uniform("post.dangr"));
    try std.testing.expectError(error.WrongSize, h.ctx.gfx.setUniform(try h.ctx.gfx.uniform("post.hero_uv"), 1));
    try std.testing.expectError(error.UnknownUniform, h.ctx.gfx.uniform("post.time"));
}

// ANCHOR: check
const rendergraph = e.rendergraph;

fn checkGraph(alloc: std.mem.Allocator, source: [:0]const u8, diag: *rendergraph.schema.Diag) !void {
    var parsed = try rendergraph.schema.parse(alloc, "render.zon", source, diag);
    defer parsed.deinit();
    var reg = try rendergraph.effects.Registry.withBuiltins(alloc);
    defer reg.deinit();
    var plan = try rendergraph.plan.compile(.{ .gpa = alloc, .file = "render.zon", .graph = &parsed.graph, .reg = reg.slice(), .viewports = &.{e.math.Rect.r(0, 0, 1, 1)}, .diag = diag });
    plan.deinit();
}
// ANCHOR_END: check

fn compileError(source: [:0]const u8, diag: *e.rendergraph.schema.Diag) !void {
    checkGraph(gpa, source, diag) catch return;
    return error.TestExpectedRejection;
}

test "render graph: the page's graph passes the check a game's test runs" {
    var diag: rendergraph.schema.Diag = .{};
    try checkGraph(gpa, graph_text, &diag);
}

fn broken(old: []const u8, new: []const u8) ![:0]u8 {
    const text = try std.mem.replaceOwned(u8, gpa, graph_text, old, new);
    defer gpa.free(text);
    try std.testing.expect(!std.mem.eql(u8, text, graph_text));
    return gpa.dupeSentinel(u8, text, 0);
}

fn expectRejected(old: []const u8, new: []const u8, needle: []const u8) !void {
    const text = try broken(old, new);
    defer gpa.free(text);
    var diag: e.rendergraph.schema.Diag = .{};
    try compileError(text, &diag);
    const msg = diag.message();
    if (std.mem.find(u8, msg, needle) == null) {
        std.log.err("message did not contain '{s}':\n{s}", .{ needle, msg });
        return error.TestUnexpectedMessage;
    }
}

test "render graph: the compiler names the pass and the field of a mistake" {
    try expectRejected(".target = \"glow_tmp\",\n", ".target = \"glow_tmp\",\n.typo = 1,\n", "render.zon:");
    try expectRejected(".{ .slot = \"screen\", .target = \"scene\" }", ".{ .slot = \"screen\", .target = \"scen\" }", "'post': input 'scen': unknown target");
    try expectRejected(".{ .slot = \"g4\", .target = \"glow\" },", "", "g4");
    try expectRejected(".target = \"glow_tmp\",\n", ".target = \"glow\",\n", "also draws into");
    try expectRejected(".inputs = .{.{ .slot = \"src\", .target = \"look\" }}", ".inputs = .{.{ .slot = \"src\", .target = \"glow_tmp\" }}", "before any pass writes it");
    try expectRejected(".{ .name = \"scene\", .clear = .{ 0, 0, 0, 1 } },", ".{ .name = \"scene\" },", "needs a 'clear' colour");
}
