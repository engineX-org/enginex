const e = @import("enginex");
const finished = @import("src/main.zig");
const std = @import("std");

const m = e.math;
const text = e.text;
const CharacterState3D = e.physics3d.CharacterState3D;
const Layer = finished.Layer;
const Move = finished.Move;
const Player = finished.Player;
const Transform3D = e.transform.Transform3D;
const animate = finished.animate;
const faceMovement = finished.faceMovement;
const fall = finished.fall;
const installAnimation = finished.installAnimation;
const installPhysics = finished.installPhysics;
const run = finished.run;

const Act = enum { left, right, forward, back, jump, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{ Player, e.physics3d.Layers(Layer).Collider3D };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        installPhysics(ctx.world);
        try installAnimation(ctx);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.loadUpTo("fonts/Cinzel.ttf", 126) }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .LEFT }, .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .RIGHT }, .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.forward, &.{ .{ .key = .UP }, .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.back, &.{ .{ .key = .DOWN }, .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        g.map.bind(.quit, &.{.{ .key = .ESCAPE }});
        return g;
    }

    pub fn destroy(g: *Game) void {
        g.gpa.destroy(g);
    }

    pub fn sceneLoaded(_: *Game, ctx: *e.app.Ctx) void {
        if (ctx.mode != .headless) return;
        ctx.world.update(0);
        e.camera3d.snap(ctx.world);
    }

    pub fn tick(g: *Game, ctx: *e.app.Ctx, dt: f32) void {
        g.map.update(ctx.input);
        if (g.map.justPressed(.quit)) ctx.quit(0);
        fall(ctx.world, dt);
        const jumped = run(ctx.world, .{ .x = g.map.axis(.left, .right), .z = g.map.axis(.forward, .back), .jump = g.map.justPressed(.jump) });
        faceMovement(ctx.world);
        animate(ctx.world, jumped);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "Arrow keys or WASD run, Space jumps", null);
    }
};
// ANCHOR_END: game

pub fn region(src: []const u8, name: []const u8) ![]const u8 {
    var buf: [64]u8 = undefined;
    const open = try std.mem.print(&buf, "// ANCHOR: {s}\n", .{name});
    const start = (std.mem.find(u8, src, open) orelse return error.NoAnchor) + open.len;
    const close = try std.mem.print(&buf, "        // ANCHOR_END: {s}\n", .{name});
    const end = std.mem.findPos(u8, src, start, close) orelse return error.NoAnchor;
    return src[start..end];
}

pub fn entity(src: []const u8, id: u32) ![]const u8 {
    var buf: [64]u8 = undefined;
    const line = try std.mem.print(&buf, "            .id = {d},\n", .{id});
    const at = std.mem.find(u8, src, line) orelse return error.NoEntity;
    const start = std.mem.findLast(u8, src[0..at], "        .{\n") orelse return error.NoEntity;
    const end = (std.mem.findPos(u8, src, at, "\n        },\n") orelse return error.NoEntity) + "\n        },\n".len;
    return src[start..end];
}

pub fn replace(gpa: std.mem.Allocator, src: []const u8, id: u32, with: []const u8) ![]u8 {
    const old = try entity(src, id);
    const at = std.mem.find(u8, src, old).?;
    return std.mem.concat(gpa, u8, &.{ src[0..at], with, src[at + old.len ..] });
}

pub fn append(gpa: std.mem.Allocator, src: []const u8, more: []const u8) ![:0]u8 {
    const end = std.mem.findLast(u8, src, "    },\n}").?;
    return std.mem.concatWithSentinel(gpa, u8, &.{ src[0..end], more, src[end..] }, 0);
}

pub fn readFile(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, gpa, .limited(1 << 20));
}

pub fn stepOneScene(gpa: std.mem.Allocator) ![:0]u8 {
    const template = try readFile(gpa, "tools/enginex/templates/3d/src/scenes/main.scene");
    defer gpa.free(template);
    const scene = try readFile(gpa, "docs/tutorials/3d-character/src/scenes/main.scene");
    defer gpa.free(scene);
    const grounded = try replace(gpa, template, 1, try region(scene, "ground"));
    defer gpa.free(grounded);
    const with_player = try replace(gpa, grounded, 2, try region(scene, "player"));
    defer gpa.free(with_player);
    return append(gpa, with_player, try region(scene, "blocks"));
}

pub fn optionsWith(files: []const e.scene.EmbeddedFile) e.app.Options {
    var o = finished.options;
    o.scene = files[0].path;
    o.files = files;
    return o;
}

fn play(world: *e.ecs.World, ticks: usize, move: Move) void {
    const dt: f32 = @floatCast(e.app.tick_seconds);
    for (0..ticks) |_| {
        fall(world, dt);
        const jumped = run(world, move);
        faceMovement(world);
        animate(world, jumped);
        world.update(dt);
    }
}

test "3d character, step 1: the hero lands on the ground, runs up onto the step and jumps" {
    const gpa = std.testing.allocator;
    const scene = try stepOneScene(gpa);
    defer gpa.free(scene);
    const files = [_]e.scene.EmbeddedFile{.{ .path = "scenes/step1.scene", .bytes = scene }};
    var h = try e.app.Harness(Game).init(gpa, optionsWith(&files));
    defer h.deinit();
    const w = h.ctx.world;
    const hero = h.ctx.scenes.first().?.find(2).?;
    play(w, 30, .{});
    try std.testing.expect(w.get(CharacterState3D, hero).?.on_floor);
    play(w, 60, .{ .x = 1 });
    const t = w.get(Transform3D, hero).?;
    try std.testing.expect(t.pos.x > 3 and t.pos.x < 5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), t.pos.y, 0.05);
    play(w, 1, .{ .jump = true });
    play(w, 20, .{});
    try std.testing.expect(w.get(Transform3D, hero).?.pos.y > 1);
}
