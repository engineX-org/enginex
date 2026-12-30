const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = @embedFile("project.zon") },
    .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"crate\", .components = .{} } } }" },
};

// ANCHOR: game
const Act = enum { left, right, jump, fire };

pub const Game = struct {
    map: e.input.ActionMap(Act) = .{},
    jumps: u32 = 0,

    pub fn tick(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.jump)) g.jumps += 1;
    }
};

pub const options: e.app.Options = .{
    .name = "crate",
    .files = &files,
    .assets = false,
    .audio = false,
};
// ANCHOR_END: game

test "project settings: the game of the page starts on its scene, with its canvas, and jumps on the key of the file" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 1), h.ctx.world.entityCount());
    try std.testing.expectEqual(e.math.v2(320, 180), h.ctx.canvasSize());
    try h.tap(.{ .target = .{ .key = .SPACE } });
    try std.testing.expectEqual(@as(u32, 1), h.game.jumps);
    try std.testing.expectEqualStrings("Crate", h.ctx.project.window.title);
}

// ANCHOR: read
fn windowOf(text: [:0]const u8, arena: std.mem.Allocator) !e.math.Size {
    var diag: e.scene.Diag = .{};
    const p = e.project.Project.parse(.{ .gpa = arena, .arena = arena, .text = text, .diag = &diag }) catch |err| {
        e.log.err("{s}\n", .{diag.message()});
        return err;
    };
    return .{ .w = p.window.width, .h = p.window.height };
}
// ANCHOR_END: read

test "project settings: the file of the page parses, and is in the form the editor saves" {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    try std.testing.expectEqual(e.math.Size{ .w = 1280, .h = 720 }, try windowOf(@embedFile("project.zon"), arena_state.allocator()));
    inline for (.{ "project.zon", "text_view.zon" }) |name| {
        var diag: e.scene.Diag = .{};
        const p = try e.project.Project.parse(.{ .gpa = gpa, .arena = arena_state.allocator(), .text = @embedFile(name), .diag = &diag });
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try p.write(&out.writer);
        try std.testing.expectEqualStrings(@embedFile(name), out.written());
    }
}
