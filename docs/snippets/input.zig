const e = @import("enginex");
const std = @import("std");

// ANCHOR: bind
const Act = enum { left, right, jump };

fn bindControls(map: *e.input.ActionMap(Act)) void {
    map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
    map.bind(.left, &.{ .{ .key = .A }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{ .{ .key = .D }, .{ .button = .dpad_right }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.setDeadzone(.left, 0.3);
}
// ANCHOR_END: bind

// ANCHOR: event
test "input: an action map reads a key press" {
    var map = e.input.ActionMap(Act){};
    bindControls(&map);
    var in: e.input.State = .{};
    var ev = std.mem.zeroes(e.sokol.app.Event);
    ev.type = .KEY_DOWN;
    ev.key_code = .SPACE;
    in.onEvent(&ev);
    map.update(&in);
    try std.testing.expect(map.justPressed(.jump));
    try std.testing.expect(map.pressed(.jump));
    try std.testing.expectEqual(@as(f32, 0), map.axis(.left, .right));
}
// ANCHOR_END: event

const Transform2D = e.transform.Transform2D;

const files = [_]e.scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
    .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{}, .Runner = .{} } } } }" },
};

// ANCHOR: systems
pub const Runner = struct {
    speed: f32 = 4,
    jumps: u32 = 0,

    pub fn update(r: *Runner, go: e.ecs.GameObject) void {
        const map = go.world().resource(e.input.ActionMap(Act)).?;
        const at = go.pos2D();
        go.setPos2D(.{ .x = at.x + map.axis(.left, .right) * r.speed, .y = at.y });
    }
};

fn countJumps(q: e.ecs.Query(.{*Runner}), actions: e.ecs.Res(e.input.Actions)) void {
    if (!actions.get().justPressed("jump")) return;
    q.each(struct {
        fn f(r: *Runner) void {
            r.jumps += 1;
        }
    }.f);
}

pub const Game = struct {
    pub const components = .{Runner};

    controls: e.input.ActionMap(Act) = .{},

    pub fn install(ctx: *e.app.Ctx) void {
        ctx.world.addSystem(.update, countJumps);
    }
};
// ANCHOR_END: systems

test "input: a script reads the game's action map as a resource, and a system reads an action by name" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "runner", .files = &files, .assets = false, .audio = false });
    defer h.deinit();
    bindControls(&h.game.controls);
    try h.tap(.{ .target = .{ .action = .{ .controls = .right } }, .ticks = 5 });
    try h.tap(.{ .target = .{ .action = .{ .controls = .jump } } });
    var it = h.ctx.world.query(.{ Transform2D, Runner }).chunks();
    const ch = it.next().?;
    try std.testing.expectEqual(@as(f32, 20), ch.slice(Transform2D)[0].pos.x);
    try std.testing.expectEqual(@as(u32, 1), ch.slice(Runner)[0].jumps);
}
