const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;
const graph_text: [:0]const u8 = @embedFile("render_graph.zon");

// ANCHOR: uniform
fn onHit(ctx: *e.app.Ctx, danger: f32) !void {
    try ctx.gfx.setUniform("post.danger", danger);
    try ctx.gfx.setUniform("post.hero_uv", e.math.v2(0.5, 0.6));
}
// ANCHOR_END: uniform

const Bare = struct {};

fn harness() !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "render-graph-doc", .assets = false, .audio = false });
    errdefer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = graph_text }));
    return h;
}

test "render graph: the page's graph loads, and a game sets a uniform by pass and field name" {
    var h = try harness();
    defer h.deinit();
    try onHit(h.ctx, 0.4);
    var v: [4]f32 = undefined;
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("post.danger", &v));
    try std.testing.expectEqual(@as(f32, 0.4), v[0]);
    try std.testing.expectEqual(@as(?u8, 2), h.ctx.gfx.getUniform("post.hero_uv", &v));
    try std.testing.expectEqual(@as(f32, 0.6), v[1]);
    try std.testing.expectEqual(@as(?u8, 1), h.ctx.gfx.getUniform("glow_down.bright_pass", &v));
    try std.testing.expectEqual(@as(f32, 1), v[0]);
}

test "render graph: an unknown name, a wrong size and an engine field are errors" {
    var h = try harness();
    defer h.deinit();
    try std.testing.expectError(error.UnknownUniform, h.ctx.gfx.setUniform("post.dangr", 1));
    try std.testing.expectError(error.WrongSize, h.ctx.gfx.setUniform("post.hero_uv", 1));
    try std.testing.expectError(error.UnknownUniform, h.ctx.gfx.setUniform("post.time", 1));
}

fn compileError(source: [:0]const u8, diag: *e.rendergraph.schema.Diag) !void {
    var parsed = e.rendergraph.schema.parse(gpa, "render.zon", source, diag) catch return;
    defer parsed.deinit();
    const reg = e.rendergraph.effects.Registry.withBuiltins();
    var plan = e.rendergraph.plan.compile(.{ .gpa = gpa, .file = "render.zon", .graph = &parsed.graph, .reg = reg.slice(), .viewports = &.{e.math.Rect.r(0, 0, 1, 1)}, .diag = diag }) catch return;
    plan.deinit();
    return error.TestExpectedRejection;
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
    try expectRejected(".target = \"glow_tmp\" } } },", ".target = \"glow_tmp\", .typo = 1 } } },", "render.zon:");
    try expectRejected(".{ .slot = \"screen\", .target = \"scene\" }", ".{ .slot = \"screen\", .target = \"scen\" }", "'post': input 'scen': unknown target");
    try expectRejected(", .{ .slot = \"g4\", .target = \"glow\" }", "", "g4");
    try expectRejected(".inputs = .{.{ .slot = \"src\", .target = \"glow\" }}, .target = \"glow_tmp\"", ".inputs = .{.{ .slot = \"src\", .target = \"glow\" }}, .target = \"glow\"", "also draws into");
    try expectRejected(".inputs = .{.{ .slot = \"src\", .target = \"look\" }}, .target = \"glow\"", ".inputs = .{.{ .slot = \"src\", .target = \"glow_tmp\" }}, .target = \"glow\"", "before any pass writes it");
    try expectRejected(".{ .name = \"scene\", .clear = .{ 0, 0, 0, 1 } },", ".{ .name = \"scene\" },", "needs a 'clear' colour");
}
