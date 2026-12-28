const e = @import("enginex");
const finished = @import("src/main.zig");
const std = @import("std");
const step1 = @import("step1.zig");

const m = e.math;
const text = e.text;
const Layer = finished.Layer;
const Player = finished.Player;
const ThirdPersonOrbit = e.camera3d.ThirdPersonOrbit;
const Transform3D = e.transform.Transform3D;
const animate = finished.animate;
const faceMovement = finished.faceMovement;
const fall = finished.fall;
const fromCamera = finished.fromCamera;
const installAnimation = finished.installAnimation;
const installPhysics = finished.installPhysics;
const look = finished.look;
const run = finished.run;

const Act = enum { left, right, forward, back, jump, turn_left, turn_right, capture, quit };

// ANCHOR: game
pub const Game = struct {
    pub const components = .{ Player, e.physics3d.Layers(Layer).Collider3D };

    map: e.input.ActionMap(Act) = .{},
    font: text.FontVar,
    captured: bool = false,
    gpa: std.mem.Allocator,

    pub fn install(ctx: *e.app.Ctx) !void {
        e.installDefaults(ctx.world);
        installPhysics(ctx.world);
        e.physics3d.installCameraCollision(ctx.world);
        try installAnimation(ctx);
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, ctx: *e.app.Ctx }) !*Game {
        const g = try o.gpa.create(Game);
        g.* = .{ .font = .{ .font = o.ctx.assets.fonts.loadUpTo("fonts/Cinzel.ttf", 126) }, .gpa = o.gpa };
        g.map.bind(.left, &.{ .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
        g.map.bind(.right, &.{ .{ .key = .D }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
        g.map.bind(.forward, &.{ .{ .key = .W }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
        g.map.bind(.back, &.{ .{ .key = .S }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
        g.map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
        g.map.bind(.turn_left, &.{ .{ .key = .LEFT }, .{ .key = .Q } });
        g.map.bind(.turn_right, &.{ .{ .key = .RIGHT }, .{ .key = .E } });
        g.map.bind(.capture, &.{.{ .key = .TAB }});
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
        if (g.map.justPressed(.capture)) {
            g.captured = !g.captured;
            ctx.run.lockMouse(g.captured);
        }
        var turn = ctx.input.look(dt);
        turn.x += g.map.axis(.turn_left, .turn_right) * 2.5 * dt;
        look(ctx.world, turn);
        const move = fromCamera(ctx.world, g.map.axis(.left, .right), g.map.axis(.back, .forward), g.map.justPressed(.jump));
        fall(ctx.world, dt);
        const jumped = run(ctx.world, move);
        faceMovement(ctx.world);
        animate(ctx.world, jumped);
    }

    pub fn render(g: *Game, ctx: *e.app.Ctx, _: f32) void {
        const style: text.Style = .{ .font = &g.font, .size = 24, .color = m.Color.hex("d8d3c4"), .outline_size = 4, .outline_color = m.Color.rgba(0, 0, 0, 0.8) };
        _ = text.drawLine(ctx.gfx.layer("hud"), style, m.v2(20, 16), "WASD run, Space jumps, Q and E or the mouse turn the camera (Tab captures it)", null);
    }
};
// ANCHOR_END: game

fn stepTwoScene(gpa: std.mem.Allocator) ![:0]u8 {
    const one = try step1.stepOneScene(gpa);
    defer gpa.free(one);
    const scene = try step1.readFile(gpa, "docs/tutorials/3d-character/src/scenes/main.scene");
    defer gpa.free(scene);
    const two = try step1.replace(gpa, one, 3, try step1.region(scene, "camera"));
    defer gpa.free(two);
    return gpa.dupeSentinel(u8, two, 0);
}

test "3d character, step 2: the orbit camera follows the hero and forward runs away from it" {
    const gpa = std.testing.allocator;
    const scene = try stepTwoScene(gpa);
    defer gpa.free(scene);
    const files = [_]e.scene.EmbeddedFile{.{ .path = "scenes/step2.scene", .bytes = scene }};
    var h = try e.app.Harness(Game).init(gpa, step1.optionsWith(&files));
    defer h.deinit();
    const w = h.ctx.world;
    const hero = h.ctx.scenes.first().?.find(2).?;
    const camera = h.ctx.scenes.first().?.find(3).?;
    const dt: f32 = @floatCast(e.app.tick_seconds);
    look(w, .{ .x = std.math.pi / 2.0, .y = 0 });
    for (0..90) |_| {
        fall(w, dt);
        _ = run(w, fromCamera(w, 0, 1, false));
        faceMovement(w);
        w.update(dt);
    }
    const at = w.get(Transform3D, hero).?.pos;
    try std.testing.expect(at.x > 3.5);
    try std.testing.expectApproxEqAbs(@as(f32, 4), at.z, 0.1);
    const eye = w.get(Transform3D, camera).?.pos;
    try std.testing.expect(eye.x < at.x - 3);
    try std.testing.expect(w.get(ThirdPersonOrbit, camera).?.distance == 5);
}
