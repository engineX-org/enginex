const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const materials = [_]e.rendergraph.host.EmbeddedFile{
    .{ .name = "materials/tonemap.material", .text = @embedFile("materials/tonemap.material") },
    .{ .name = "materials/pbr.material", .text = @embedFile("materials/pbr.material") },
};

// ANCHOR: add
fn prepareGraph(ctx: *e.app.Ctx) !void {
    try ctx.gfx.addToGraph(.taa);
    try ctx.gfx.addToGraph(.fsr2);
    try ctx.gfx.addToGraph(.smaa);
}
// ANCHOR_END: add

// ANCHOR: modes
fn highQuality(ctx: *e.app.Ctx) !void {
    try ctx.gfx.setAntialiasing(.{ .smaa = .high });
    try ctx.gfx.setUpscaler(.off);
}

fn fastQuality(ctx: *e.app.Ctx) !void {
    try ctx.gfx.setUpscaler(.{ .fsr2 = .balanced });
    _ = ctx.gfx.setUpscalerSharpness(0.4);
}
// ANCHOR_END: modes

// ANCHOR: availability
fn pickAntialiasing(ctx: *e.app.Ctx, mode: e.gfx.Antialiasing) ?[]const u8 {
    if (ctx.gfx.antialiasingAvailability(mode)) |why| return why;
    ctx.gfx.setAntialiasing(mode) catch return ctx.gfx.graphHost().?.diag.message();
    return null;
}
// ANCHOR_END: availability

// ANCHOR: stages
fn reflections(ctx: *e.app.Ctx, on: bool) !void {
    if (ctx.gfx.stageAvailability(.ssr) != null) try ctx.gfx.addToGraph(.ssr);
    try ctx.gfx.setStage(.{ .s = .ssr, .on = on });
}
// ANCHOR_END: stages

// ANCHOR: settings
fn saveQuality(ctx: *e.app.Ctx, out: std.mem.Allocator) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(out);
    defer arena.deinit();
    const s = try ctx.gfx.graphHost().?.captureSettings(arena.allocator());
    return s.text(out);
}

fn loadQuality(ctx: *e.app.Ctx, text: [:0]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const s = try e.rendergraph.settings.Settings.parse(ctx.gpa, arena.allocator(), text);
    if (!ctx.gfx.graphHost().?.applySettings(s)) return error.Refused;
}
// ANCHOR_END: settings

const Bare = struct {};

fn open() !e.app.Harness(Bare) {
    var h = try e.app.Harness(Bare).init(gpa, .{ .name = "quality-doc", .assets = false, .audio = false });
    errdefer h.deinit();
    try std.testing.expect(h.ctx.gfx.setupHeadless(.{ .name = "render.zon", .embedded = @embedFile("antialiasing.zon"), .materials = &materials }));
    return h;
}

test "quality settings: a mode the graph lacks is refused with the reason until Add to graph puts it in" {
    var h = try open();
    defer h.deinit();
    try std.testing.expectEqualStrings("this graph has no velocity stage: add TAA/FSR2 to the graph first", pickAntialiasing(h.ctx, .taa).?);
    try std.testing.expectError(error.Unavailable, h.ctx.gfx.setAntialiasing(.taa));
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.fxaa, h.ctx.gfx.antialiasing());
    try prepareGraph(h.ctx);
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.fxaa, h.ctx.gfx.antialiasing());
    try std.testing.expectEqualDeep(e.gfx.Upscaler.off, h.ctx.gfx.upscaler());
    try std.testing.expectEqual(@as(?[]const u8, null), pickAntialiasing(h.ctx, .taa));
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.taa, h.ctx.gfx.antialiasing());
}

test "quality settings: the last call wins when two modes do not go together" {
    var h = try open();
    defer h.deinit();
    try prepareGraph(h.ctx);
    try highQuality(h.ctx);
    try std.testing.expectEqualDeep(e.gfx.Antialiasing{ .smaa = .high }, h.ctx.gfx.antialiasing());
    try std.testing.expectEqual(@as(?bool, false), h.ctx.gfx.passEnabled("fxaa"));
    try fastQuality(h.ctx);
    try std.testing.expectEqualDeep(e.gfx.Upscaler{ .fsr2 = .balanced }, h.ctx.gfx.upscaler());
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.none, h.ctx.gfx.antialiasing());
    try std.testing.expectEqual(@as(?f32, 0.4), h.ctx.gfx.upscalerSharpness());
    try h.ctx.gfx.setAntialiasing(.taa);
    try std.testing.expectEqualDeep(e.gfx.Upscaler.off, h.ctx.gfx.upscaler());
    try std.testing.expectEqualDeep(e.gfx.Antialiasing.taa, h.ctx.gfx.antialiasing());
    try h.ctx.gfx.setAntialiasing(.{ .msaa = 4 });
    try std.testing.expectEqualDeep(e.gfx.Antialiasing{ .msaa = 4 }, h.ctx.gfx.antialiasing());
}

test "quality settings: a 3D effect is switched by its stage" {
    var h = try open();
    defer h.deinit();
    try std.testing.expect(h.ctx.gfx.stageAvailability(.ssr) != null);
    try reflections(h.ctx, true);
    try std.testing.expect(h.ctx.gfx.stageEnabled(.ssr));
    try reflections(h.ctx, false);
    try std.testing.expect(!h.ctx.gfx.stageEnabled(.ssr));
}

test "quality settings: the settings of a run are saved as text and applied over the graph of the next run" {
    const text = blk: {
        var h = try open();
        defer h.deinit();
        try std.testing.expect(h.ctx.gfx.setPassEnabled(.{ .name = "fxaa", .on = false }));
        break :blk try saveQuality(h.ctx, gpa);
    };
    defer gpa.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".{ .name = \"fxaa\", .enabled = false") != null);
    const z = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(z);
    var h = try open();
    defer h.deinit();
    try loadQuality(h.ctx, z);
    try std.testing.expectEqual(@as(?bool, false), h.ctx.gfx.passEnabled("fxaa"));
    try loadQuality(h.ctx, ".{ .passes = .{ .{ .name = \"fxaa\", .set = .{ .{ .name = \"subpix\", .value = .{0.5} } } } } }");
    var v: [4]f32 = undefined;
    _ = try h.ctx.gfx.getUniform(try h.ctx.gfx.uniform("fxaa.subpix"), &v);
    try std.testing.expectEqual(@as(f32, 0.5), v[0]);
    const again = try saveQuality(h.ctx, gpa);
    defer gpa.free(again);
    try std.testing.expect(std.mem.find(u8, again, ".{ .name = \"subpix\", .value = .{0.5} }") != null);
}
