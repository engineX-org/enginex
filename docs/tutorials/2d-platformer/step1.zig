const e = @import("enginex");
const finished = @import("src/main.zig");
const std = @import("std");

const m = e.math;
const physics2d = e.physics2d;
const text = e.text;
const CharacterState2D = physics2d.CharacterState2D;
const Layer = finished.Layer;
const Move = finished.Move;
const Player = finished.Player;
const Transform2D = e.transform.Transform2D;
const installPhysics = finished.installPhysics;
const run = finished.run;

const Act = enum { left, right, jump, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{ Player, physics2d.Layers(Layer).Collider2D };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        installPhysics(ctx.world);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.load("fonts/Cinzel.ttf") }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .key = .UP }, .{ .key = .W }, .{ .button = .a } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        e.transform.settle2D(ctx.world);
        e.camera2d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        run(ctx.world, dt, .{ .x = g.map.axis(.left, .right), .jump = g.map.justPressed(.jump) });
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or A and D run, Space jumps", null);
    }
};
// ANCHOR_END: game

fn region(src: []const u8, name: []const u8) ![]const u8 {
    var buf: [64]u8 = undefined;
    const open = try std.mem.print(&buf, "// ANCHOR: {s}\n", .{name});
    const start = (std.mem.find(u8, src, open) orelse return error.NoAnchor) + open.len;
    const close = try std.mem.print(&buf, "        // ANCHOR_END: {s}\n", .{name});
    const end = std.mem.findPos(u8, src, start, close) orelse return error.NoAnchor;
    return src[start..end];
}

fn entity(src: []const u8, id: u32) ![]const u8 {
    var buf: [64]u8 = undefined;
    const line = try std.mem.print(&buf, "            .id = {d},\n", .{id});
    const at = std.mem.find(u8, src, line) orelse return error.NoEntity;
    const start = std.mem.findLast(u8, src[0..at], "        .{\n") orelse return error.NoEntity;
    const end = (std.mem.findPos(u8, src, at, "\n        },\n") orelse return error.NoEntity) + "\n        },\n".len;
    return src[start..end];
}

fn stepOneScene(gpa: std.mem.Allocator, template: []const u8, finished_scene: []const u8) ![:0]u8 {
    const crate = try entity(template, 2);
    const lamp = try entity(template, 3);
    const lamp_end = std.mem.find(u8, template, lamp).? + lamp.len;
    const crate_at = std.mem.find(u8, template, crate).?;
    return std.mem.concatWithSentinel(gpa, u8, &.{
        template[0..crate_at],
        try region(finished_scene, "player"),
        template[crate_at + crate.len .. lamp_end],
        try region(finished_scene, "level"),
        template[lamp_end..],
    }, 0);
}

fn play(world: *e.ecs.World, ticks: usize, move: Move) void {
    const dt: f32 = @floatCast(e.app.tick_seconds);
    for (0..ticks) |_| {
        run(world, dt, move);
        world.update(dt);
    }
}

test "2d platformer, step 1: the player lands on the floor, jumps onto the low ledge and stands on it" {
    const gpa = std.testing.allocator;
    const template = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "tools/enginex/templates/2d/src/scenes/main.scene", gpa, .limited(1 << 20));
    defer gpa.free(template);
    const finished_scene = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "docs/tutorials/2d-platformer/src/scenes/main.scene", gpa, .limited(1 << 20));
    defer gpa.free(finished_scene);
    const scene_text = try stepOneScene(gpa, template, finished_scene);
    defer gpa.free(scene_text);

    const files = [_]e.scene.EmbeddedFile{.{ .path = "scenes/step1.scene", .bytes = scene_text }};
    var o = finished.options;
    o.scene = "scenes/step1.scene";
    o.files = &files;
    var h = try e.app.Harness(Game).init(gpa, o);
    defer h.deinit();
    const w = h.ctx.world;
    try std.testing.expectEqual(@as(usize, 1), w.query(.{e.lights2d.PointLight2D}).count());
    const player = h.ctx.scenes.first().?.find(2).?;
    play(w, 60, .{});
    try std.testing.expect(w.get(CharacterState2D, player).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 228), w.get(Transform2D, player).?.pos.y, 2);

    physics2d.teleport(w, player, m.v2(-200, 228));
    play(w, 2, .{});
    play(w, 1, .{ .x = 1, .jump = true });
    play(w, 49, .{ .x = 1 });
    play(w, 10, .{});
    try std.testing.expect(w.get(CharacterState2D, player).?.on_floor);
    try std.testing.expectApproxEqAbs(@as(f32, 124 - 32), w.get(Transform2D, player).?.pos.y, 2);
}
