const anim = @import("anim/anim.zig");
const app = @import("app.zig");
const camera2d = @import("camera2d/camera2d.zig");
const ecs = @import("ecs/ecs.zig");
const editor_host = @import("editor/host.zig");
const gfx = @import("gfx.zig");
const input = @import("input.zig");
const log = @import("log.zig");
const math = @import("math.zig");
const physics2d = @import("physics2d/physics2d.zig");
const scene = @import("scene/scene.zig");
const sokol = @import("sokol");
const std = @import("std");
const timer = @import("timer.zig");
const transform = @import("transform.zig");

const sapp = sokol.app;
const sg = sokol.gfx;

const scene_text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 10, 20 } } } } } }";

const Game = struct {
    loads: u32 = 0,
    ticks: u32 = 0,
    reload_at: u32 = 5,
    stray_at: u32 = 3,

    pub fn sceneLoaded(g: *Game, _: *app.Ctx) void {
        g.loads += 1;
    }

    pub fn tick(g: *Game, ctx: *app.Ctx, _: f32) void {
        g.ticks += 1;
        var it = ctx.world.query(.{*transform.Transform2D}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(transform.Transform2D)) |*t| t.pos.x += 1;
        }
        if (g.ticks == g.stray_at) _ = ctx.world.spawn(.{transform.Transform2D{}});
        if (g.ticks == g.reload_at) ctx.reloadScene();
    }
};

const options: app.Options = .{
    .name = "reload-test",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = scene_text } },
    .assets = false,
    .audio = false,
};

fn startX(h: *app.Harness(Game)) f32 {
    var it = h.ctx.world.query(.{transform.Transform2D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(transform.Transform2D)) |t| return t.pos.x;
    }
    return std.math.nan(f32);
}

test "runner: ctx.reloadScene after a tick builds the world again from the scene and runs sceneLoaded" {
    var h = try app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    const world = h.ctx.world;
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);

    h.tick(4);
    try std.testing.expectEqual(@as(f32, 14), startX(&h));
    try std.testing.expectEqual(@as(u32, 2), world.alive);
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);

    h.tick(1);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    try std.testing.expectEqual(@as(f32, 10), startX(&h));
    try std.testing.expectEqual(@as(u32, 1), world.alive);
    try std.testing.expect(world == h.ctx.world);

    h.tick(2);
    try std.testing.expectEqual(@as(f32, 12), startX(&h));
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
}

const one_text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"one\", .components = .{ .Transform2D = .{ .pos = .{ 1, 0 } } } } } }";
const two_text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"two\", .components = .{ .Transform2D = .{ .pos = .{ 2, 0 } } } } } }";
const hud_text: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"hud\", .components = .{ .Transform2D = .{ .pos = .{ 3, 0 } } } } } }";

const ChangeGame = struct {
    loads: u32 = 0,
    change_to: ?[]const u8 = null,
    load_beside: ?[]const u8 = null,
    hud_on_load: bool = false,
    names: [4][]const u8 = @splat(""),

    pub fn sceneLoaded(g: *ChangeGame, ctx: *app.Ctx) void {
        g.loads += 1;
        g.names = @splat("");
        var it = ctx.world.query(.{scene.Name}).chunks();
        var n: usize = 0;
        while (it.next()) |ch| {
            for (ch.slice(scene.Name)) |nm| {
                if (n < g.names.len) g.names[n] = nm.str;
                n += 1;
            }
        }
        if (g.hud_on_load) _ = ctx.scenes.load("scenes/hud.scene", .{}) catch |err| std.debug.panic("load hud: {s}", .{@errorName(err)});
    }

    pub fn tick(g: *ChangeGame, ctx: *app.Ctx, _: f32) void {
        if (g.change_to) |p| _ = ctx.scenes.change(p, .{}) catch |err| std.debug.panic("change {s}: {s}", .{ p, @errorName(err) });
        if (g.load_beside) |p| _ = ctx.scenes.load(p, .{}) catch |err| std.debug.panic("load {s}: {s}", .{ p, @errorName(err) });
        g.change_to = null;
        g.load_beside = null;
    }
};

const change_options: app.Options = .{
    .name = "change-test",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/one.scene\" }" },
        .{ .path = "scenes/one.scene", .bytes = one_text },
        .{ .path = "scenes/two.scene", .bytes = two_text },
        .{ .path = "scenes/hud.scene", .bytes = hud_text },
    },
    .assets = false,
    .audio = false,
};

fn xs(h: *app.Harness(ChangeGame), out: []f32) []f32 {
    var n: usize = 0;
    var it = h.ctx.world.query(.{transform.Transform2D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(transform.Transform2D)) |t| {
            out[n] = t.pos.x;
            n += 1;
        }
    }
    std.mem.sort(f32, out[0..n], {}, std.sort.asc(f32));
    return out[0..n];
}

fn expectPaths(h: *app.Harness(ChangeGame), want: []const []const u8) !void {
    try std.testing.expectEqual(want.len, h.ctx.scenes.count());
    for (want, 0..) |p, i| try std.testing.expectEqualStrings(p, h.ctx.scenes.pathAt(i));
}

test "scene: a runner game changes to a second scene file through ctx.scenes; the world holds only its entities, and ctx.reloadScene keeps it" {
    var h = try app.Harness(ChangeGame).init(std.testing.allocator, change_options);
    defer h.deinit();
    var buf: [8]f32 = undefined;
    try expectPaths(&h, &.{"scenes/one.scene"});
    try std.testing.expectEqualSlices(f32, &.{1}, xs(&h, &buf));

    h.game.change_to = "scenes/two.scene";
    h.tick(1);
    try std.testing.expectEqualSlices(f32, &.{2}, xs(&h, &buf));
    try expectPaths(&h, &.{"scenes/two.scene"});
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    const saved = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "\"two\"") != null);

    h.ctx.reloadScene();
    h.tick(1);
    try std.testing.expectEqualSlices(f32, &.{2}, xs(&h, &buf));
    try expectPaths(&h, &.{"scenes/two.scene"});
    try std.testing.expectEqual(@as(u32, 3), h.game.loads);
    try std.testing.expectEqual(@as(u32, 1), h.ctx.world.alive);
}

test "scene: a file loaded beside the runner's scene through ctx.scenes survives ctx.reloadScene, in order" {
    var h = try app.Harness(ChangeGame).init(std.testing.allocator, change_options);
    defer h.deinit();
    var buf: [8]f32 = undefined;
    h.game.load_beside = "scenes/hud.scene";
    h.tick(1);
    try expectPaths(&h, &.{ "scenes/one.scene", "scenes/hud.scene" });

    h.ctx.reloadScene();
    h.tick(1);
    try std.testing.expectEqualSlices(f32, &.{ 1, 3 }, xs(&h, &buf));
    try expectPaths(&h, &.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expect(h.ctx.scenes.find("scenes/hud.scene").?.find(1) != null);

    try std.testing.expect(h.ctx.scenes.unload("scenes/hud.scene"));
    try std.testing.expectEqualSlices(f32, &.{1}, xs(&h, &buf));
}

test "scene: a sceneLoaded that loads a file beside the scene gets the one ctx.reloadScene loaded again, once" {
    var h = try app.Harness(ChangeGame).init(std.testing.allocator, change_options);
    defer h.deinit();
    var buf: [8]f32 = undefined;
    h.game.hud_on_load = true;
    h.ctx.reloadScene();
    h.tick(1);
    try expectPaths(&h, &.{ "scenes/one.scene", "scenes/hud.scene" });
    h.ctx.reloadScene();
    h.tick(1);
    try expectPaths(&h, &.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expectEqualSlices(f32, &.{ 1, 3 }, xs(&h, &buf));
    try std.testing.expectEqual(@as(u32, 3), h.game.loads);
}

test "scene: a tick that changes ctx.scenes is followed by one sceneLoaded that sees the new scene; a tick that changes nothing calls none" {
    var h = try app.Harness(ChangeGame).init(std.testing.allocator, change_options);
    defer h.deinit();
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);
    h.tick(3);
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);

    h.game.change_to = "scenes/two.scene";
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    try std.testing.expectEqualStrings("two", h.game.names[0]);
    try std.testing.expectEqualStrings("", h.game.names[1]);
    h.tick(3);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);

    h.game.load_beside = "scenes/hud.scene";
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 3), h.game.loads);
    try std.testing.expect(h.ctx.scenes.unload("scenes/hud.scene"));
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 4), h.game.loads);
    try std.testing.expectEqualStrings("two", h.game.names[0]);
    try std.testing.expectEqualStrings("", h.game.names[1]);
}

test "scene: a sceneLoaded that loads a HUD after the game's change runs once, not again for its own load" {
    var h = try app.Harness(ChangeGame).init(std.testing.allocator, change_options);
    defer h.deinit();
    h.game.hud_on_load = true;
    h.game.change_to = "scenes/two.scene";
    h.tick(1);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
    try expectPaths(&h, &.{ "scenes/two.scene", "scenes/hud.scene" });
    h.tick(5);
    try std.testing.expectEqual(@as(u32, 2), h.game.loads);
}

const Act = enum { jump, fire, aim, steer };

fn controls() input.ActionMap(Act) {
    var map: input.ActionMap(Act) = .{};
    map.bind(.jump, &.{ .{ .axis = .{ .axis = .left_x, .dir = 1 } }, .{ .key = .SPACE }, .{ .key = .W } });
    map.bind(.fire, &.{.{ .button = .x }});
    map.bind(.steer, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
    return map;
}

const KeyGame = struct {
    map: input.ActionMap(Act) = controls(),
    presses: u32 = 0,
    held_ticks: u32 = 0,
    releases: u32 = 0,
    jumps: u32 = 0,
    jump_held_ticks: u32 = 0,
    fires: u32 = 0,
    clicks: u32 = 0,

    pub fn tick(g: *KeyGame, ctx: *app.Ctx, _: f32) void {
        if (ctx.input.keyJustPressed(.SPACE)) g.presses += 1;
        if (ctx.input.keyDown(.SPACE)) g.held_ticks += 1;
        if (ctx.input.key_released[@intCast(@backingInt(sapp.Keycode.SPACE))]) g.releases += 1;
        if (g.map.justPressed(.jump)) g.jumps += 1;
        if (g.map.pressed(.jump)) g.jump_held_ticks += 1;
        if (g.map.justPressed(.fire)) g.fires += 1;
        if (ctx.input.mouseDown(0)) g.clicks += 1;
    }
};

fn keyHarness() !app.Harness(KeyGame) {
    return app.Harness(KeyGame).init(std.testing.allocator, .{ .name = "key-test", .assets = false, .audio = false });
}

test "input: a key pressed in a Harness is just pressed for one tick, stays held, then releases" {
    var h = try keyHarness();
    defer h.deinit();

    try h.press(.{ .key = .SPACE });
    h.tick(10);
    try std.testing.expectEqual(@as(u32, 1), h.game.presses);
    try std.testing.expectEqual(@as(u32, 10), h.game.held_ticks);
    try std.testing.expectEqual(@as(u32, 0), h.game.releases);

    try h.release(.{ .key = .SPACE });
    h.tick(10);
    try std.testing.expectEqual(@as(u32, 1), h.game.presses);
    try std.testing.expectEqual(@as(u32, 10), h.game.held_ticks);
    try std.testing.expectEqual(@as(u32, 1), h.game.releases);
}

test "input: tap holds a key for the ticks given and then lets go" {
    var h = try keyHarness();
    defer h.deinit();

    try h.tap(.{ .target = .{ .key = .SPACE }, .ticks = 4 });
    h.tick(6);
    try std.testing.expectEqual(@as(u32, 1), h.game.presses);
    try std.testing.expectEqual(@as(u32, 4), h.game.held_ticks);
    try std.testing.expectEqual(@as(u32, 1), h.game.releases);
}

test "input: an action pressed by name fires once, stays held, and releases" {
    var h = try keyHarness();
    defer h.deinit();

    try h.press(.{ .action = .{ .map = .jump } });
    h.tick(8);
    try std.testing.expectEqual(@as(u32, 1), h.game.jumps);
    try std.testing.expectEqual(@as(u32, 8), h.game.jump_held_ticks);
    try std.testing.expectEqual(@as(u32, 1), h.game.presses);

    try h.release(.{ .action = .{ .map = .jump } });
    h.tick(8);
    try std.testing.expectEqual(@as(u32, 1), h.game.jumps);
    try std.testing.expectEqual(@as(u32, 8), h.game.jump_held_ticks);

    try h.tap(.{ .target = .{ .action = .{ .map = .jump } }, .ticks = 3 });
    h.tick(5);
    try std.testing.expectEqual(@as(u32, 2), h.game.jumps);
    try std.testing.expectEqual(@as(u32, 11), h.game.jump_held_ticks);
}

test "input: a pad button and a mouse button are pressed and tapped" {
    var h = try keyHarness();
    defer h.deinit();

    try h.press(.{ .action = .{ .map = .fire } });
    h.tick(5);
    try std.testing.expectEqual(@as(u32, 1), h.game.fires);
    try std.testing.expect(h.ctx.input.pads.anyDown(.x));
    try h.release(.{ .button = .x });
    h.tick(1);
    try std.testing.expect(!h.ctx.input.pads.anyDown(.x));

    try h.tap(.{ .target = .{ .button = .x }, .ticks = 2 });
    h.tick(3);
    try std.testing.expectEqual(@as(u32, 2), h.game.fires);

    try h.tap(.{ .target = .{ .mouse = .left }, .ticks = 3 });
    h.tick(3);
    try std.testing.expectEqual(@as(u32, 3), h.game.clicks);
    try std.testing.expect(!h.ctx.input.mouseDown(0));
}

const Menu = enum { accept, back };

fn menuControls() input.ActionMap(Menu) {
    var menu: input.ActionMap(Menu) = .{};
    menu.bind(.accept, &.{.{ .key = .ENTER }});
    return menu;
}

const Second = enum { jump, fire, aim, steer };

fn secondControls() input.ActionMap(Second) {
    var map: input.ActionMap(Second) = .{};
    map.bind(.fire, &.{.{ .button = .x }});
    return map;
}

const TwoMapGame = struct {
    map: input.ActionMap(Act) = controls(),
    menu: input.ActionMap(Menu) = menuControls(),
    second: input.ActionMap(Second) = secondControls(),
    jumps: u32 = 0,
    second_jumps: u32 = 0,
    accepts: u32 = 0,

    pub fn tick(g: *TwoMapGame, _: *app.Ctx, _: f32) void {
        if (g.second.justPressed(.fire)) g.second_jumps += 1;
        if (g.map.justPressed(.jump)) g.jumps += 1;
        if (g.menu.justPressed(.accept)) g.accepts += 1;
    }
};

test "input: actions of two action maps are pressed by the map that names them" {
    var h = try app.Harness(TwoMapGame).init(std.testing.allocator, .{ .name = "two-maps", .assets = false, .audio = false });
    defer h.deinit();

    try h.tap(.{ .target = .{ .action = .{ .menu = .accept } } });
    try h.tap(.{ .target = .{ .action = .{ .map = .jump } }, .ticks = 2 });
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 1), h.game.accepts);
    try std.testing.expectEqual(@as(u32, 1), h.game.jumps);
    try std.testing.expectError(error.NoInjectableBinding, h.press(.{ .action = .{ .menu = .back } }));
}

test "input: two action maps with the same action names are told apart by their field" {
    var h = try app.Harness(TwoMapGame).init(std.testing.allocator, .{ .name = "same-enum", .assets = false, .audio = false });
    defer h.deinit();

    try h.tap(.{ .target = .{ .action = .{ .second = .fire } } });
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 1), h.game.second_jumps);
    try std.testing.expectEqual(@as(u32, 0), h.game.jumps);
}

test "input: every action map of the game is a resource of the world, updated by the runner before the game's tick" {
    var h = try app.Harness(TwoMapGame).init(std.testing.allocator, options);
    defer h.deinit();

    try std.testing.expect(h.ctx.world.resource(input.ActionMap(Act)).? == &h.game.map);
    try std.testing.expect(h.ctx.world.resource(input.ActionMap(Menu)).? == &h.game.menu);
    try std.testing.expect(h.ctx.world.resource(input.ActionMap(Second)).? == &h.game.second);
    try h.tap(.{ .target = .{ .action = .{ .menu = .accept } } });
    try std.testing.expectEqual(@as(u32, 1), h.game.accepts);
    try std.testing.expectEqual(@as(u64, 1), h.game.menu.updates);
}

const Walk = enum { left, right, jump };

fn walkControls() input.ActionMap(Walk) {
    var map: input.ActionMap(Walk) = .{};
    map.bind(.left, &.{.{ .key = .A }});
    map.bind(.right, &.{.{ .key = .D }});
    map.bind(.jump, &.{.{ .key = .SPACE }});
    return map;
}

const Walker = struct {
    speed: f32 = 10,

    pub fn update(w: *Walker, go: ecs.GameObject) void {
        const map = go.world().resource(input.ActionMap(Walk)).?;
        const at = go.pos2D();
        go.setPos2D(.{ .x = at.x + map.axis(.left, .right) * w.speed, .y = at.y });
    }
};

const WalkGame = struct {
    map: input.ActionMap(Walk) = walkControls(),
    walker: ecs.Entity = ecs.Entity.null_entity,
    jump_ticks: u32 = 0,
    jumps_by_name: u32 = 0,
    axis_by_name: f32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        ctx.world.addSystem(.update, climb);
    }

    pub fn sceneLoaded(g: *WalkGame, ctx: *app.Ctx) void {
        g.walker = ctx.world.spawn(.{ transform.Transform2D{}, Walker{} });
    }

    fn climb(q: ecs.Query(.{ *transform.Transform2D, ecs.With(Walker) }), map: ecs.Res(input.ActionMap(Walk)), actions: ecs.Res(input.Actions), game: ecs.ResMut(WalkGame)) void {
        const g = game.get();
        if (map.get().pressed(.jump)) g.jump_ticks += 1;
        if (actions.get().justPressed("jump")) g.jumps_by_name += 1;
        if (actions.get().pressed("jump")) q.each(struct {
            fn f(t: *transform.Transform2D) void {
                t.pos.y -= 1;
            }
        }.f);
        g.axis_by_name = actions.get().axis(.{ .neg = "left", .pos = "right" });
    }
};

test "input: a script moves its entity from the game's ActionMap, and a system reads the map and its actions by name" {
    var h = try app.Harness(WalkGame).init(std.testing.allocator, options);
    defer h.deinit();
    const world = h.ctx.world;

    try h.press(.{ .action = .{ .map = .right } });
    h.tick(3);
    try std.testing.expectEqual(@as(f32, 30), world.get(transform.Transform2D, h.game.walker).?.pos.x);
    try std.testing.expectEqual(@as(f32, 1), h.game.axis_by_name);
    try h.release(.{ .action = .{ .map = .right } });

    try h.press(.{ .action = .{ .map = .left } });
    h.tick(1);
    try std.testing.expectEqual(@as(f32, 20), world.get(transform.Transform2D, h.game.walker).?.pos.x);
    try std.testing.expectEqual(@as(f32, -1), h.game.axis_by_name);
    try h.release(.{ .action = .{ .map = .left } });

    try h.tap(.{ .target = .{ .action = .{ .map = .jump } }, .ticks = 4 });
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 4), h.game.jump_ticks);
    try std.testing.expectEqual(@as(u32, 1), h.game.jumps_by_name);
    try std.testing.expectEqual(@as(f32, -4), world.get(transform.Transform2D, h.game.walker).?.pos.y);
    try std.testing.expectEqual(@as(f32, 0), h.game.axis_by_name);
}

test "input: an action with no key or pad button binding cannot be pressed" {
    var h = try keyHarness();
    defer h.deinit();

    try std.testing.expectError(error.NoInjectableBinding, h.press(.{ .action = .{ .map = .steer } }));
    try std.testing.expectError(error.NoInjectableBinding, h.release(.{ .action = .{ .map = .aim } }));
    try std.testing.expectError(error.NoInjectableBinding, h.tap(.{ .target = .{ .action = .{ .map = .steer } } }));
    h.tick(2);
    try std.testing.expectEqual(@as(u32, 0), h.game.jumps);
}

const WindowGame = struct {
    size: math.Size = .{ .w = 0, .h = 0 },
    scale: f32 = 0,
    format: sg.PixelFormat = .DEFAULT,
    fb: math.Size = .{ .w = 0, .h = 0 },
    backend: []const u8 = "",
    shots_pending: bool = true,

    pub fn render(g: *WindowGame, ctx: *app.Ctx, _: f32) void {
        const gx = ctx.gfx;
        g.size = gx.windowSize();
        g.scale = gx.windowScale();
        g.format = gx.windowFormat();
        g.fb = gx.fbSize();
        g.backend = gx.backendName();
        gx.requestScreenshot("never.png");
        g.shots_pending = gx.screenshotPending();
        const want_locked = true;
        ctx.run.lockMouse(want_locked);
        const want_fullscreen = true;
        ctx.run.setFullscreen(want_fullscreen);
    }
};

test "render: the Gfx and Run calls a game makes from render answer in a headless run instead of aborting" {
    var h = try app.Harness(WindowGame).init(std.testing.allocator, .{ .name = "window-test", .assets = false, .audio = false });
    defer h.deinit();
    h.tick(1);
    WindowGame.render(h.game, h.ctx, 0);
    try std.testing.expectEqual(math.Size{ .w = 1280, .h = 720 }, h.game.size);
    try std.testing.expectEqual(h.game.size, h.game.fb);
    try std.testing.expectEqual(@as(f32, 1), h.game.scale);
    try std.testing.expectEqual(sg.PixelFormat.NONE, h.game.format);
    try std.testing.expectEqualStrings("headless", h.game.backend);
    try std.testing.expect(!h.game.shots_pending);
}

const ClickGame = struct {
    canvas: math.Vec2 = .{},
    clicked: ?math.Vec2 = null,

    pub fn install(ctx: *app.Ctx) void {
        camera2d.install(ctx.world, .{});
    }

    pub fn tick(g: *ClickGame, ctx: *app.Ctx, _: f32) void {
        g.canvas = ctx.canvasSize();
        if (ctx.input.mouseDown(0)) g.clicked = ctx.mouseCanvas();
    }
};

const ViewCase = struct { view: [:0]const u8, window: math.Size, canvas: math.Vec2, px_of_100_50: math.Vec2 };
const view_cases = [_]ViewCase{
    .{ .view = ".{ .version = 1, .start_scene = \"main.scene\", .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep } }", .window = .{ .w = 800, .h = 800 }, .canvas = .{ .x = 320, .y = 180 }, .px_of_100_50 = .{ .x = 250, .y = 300 } },
    .{ .view = ".{ .version = 1, .start_scene = \"main.scene\", .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .expand } }", .window = .{ .w = 800, .h = 800 }, .canvas = .{ .x = 320, .y = 320 }, .px_of_100_50 = .{ .x = 250, .y = 125 } },
    .{ .view = ".{ .version = 1, .start_scene = \"main.scene\", .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer } }", .window = .{ .w = 1000, .h = 700 }, .canvas = .{ .x = 320, .y = 180 }, .px_of_100_50 = .{ .x = 320, .y = 230 } },
    .{ .view = ".{ .version = 1, .start_scene = \"main.scene\", .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .expand, .scale = .integer } }", .window = .{ .w = 1000, .h = 700 }, .canvas = .{ .x = 333, .y = 233 }, .px_of_100_50 = .{ .x = 300, .y = 150 } },
};

fn clickHarness(comptime c: ViewCase) !app.Harness(ClickGame) {
    var h = try app.Harness(ClickGame).init(std.testing.allocator, .{ .name = "view-test", .files = &.{ .{ .path = "project.zon", .bytes = c.view }, .{ .path = "main.scene", .bytes = scene_text } }, .assets = false, .audio = false });
    h.ctx.gfx.setHeadlessSize(c.window);
    return h;
}

test "view: the canvas has the size each aspect policy and scale mode gives a window of another shape" {
    inline for (view_cases) |c| {
        var h = try clickHarness(c);
        defer h.deinit();
        h.tick(1);
        try std.testing.expectEqual(c.canvas, h.game.canvas);
    }
}

test "view: a click on the window pixel a canvas point is drawn at reads back that canvas point under each policy" {
    inline for (view_cases) |c| {
        var h = try clickHarness(c);
        defer h.deinit();
        var ev = std.mem.zeroes(sapp.Event);
        ev.type = .MOUSE_MOVE;
        ev.mouse_x = c.px_of_100_50.x;
        ev.mouse_y = c.px_of_100_50.y;
        h.ctx.input.onEvent(&ev);
        h.ctx.input.press(.{ .mouse = .left });
        h.tick(1);
        const got = h.game.clicked orelse return error.NoClick;
        try std.testing.expectApproxEqAbs(@as(f32, 100), got.x, 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 50), got.y, 1e-3);
    }
}

test "view: the cameras of a game with another base confine to its canvas from the first tick, before any frame" {
    var h = try clickHarness(view_cases[0]);
    defer h.deinit();
    h.tick(1);
    try std.testing.expectEqual(math.v2(320, 180), camera2d.brainOutput(h.ctx.world, 0).view_size);
}

test "view: camera2d.fit keeps a board and its margin in view under every policy and window, and fills the base" {
    const board = math.Rect.r(-200, 100, 1000, 400);
    const margin: f32 = 20;
    inline for (view_cases) |c| {
        var h = try clickHarness(c);
        defer h.deinit();
        const w = h.ctx.world;
        const cam = w.spawn(.{ transform.Transform2D{}, camera2d.Camera2D{} });
        camera2d.fit(.{ .world = w, .camera = cam, .world_rect = board, .margin = margin });
        h.tick(1);
        const v = camera2d.current(w);
        const shown = (camera2d.Camera2D{ .zoom = v.zoom }).viewRect(v.center, h.game.canvas);
        try std.testing.expect(shown.pos.x <= board.pos.x - margin + 1e-3 and shown.pos.y <= board.pos.y - margin + 1e-3);
        try std.testing.expect(shown.end().x >= board.end().x + margin - 1e-3 and shown.end().y >= board.end().y + margin - 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 320), (board.size.x + 2 * margin) * v.zoom, 1e-3);
    }
}

const unread_scene: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 10, 20 } }, .Gone = .{ .n = 1 } } } } }";

test "runner: a game whose scene names a component it does not have runs, with the entity's other components, and logs one warning with the place and the reason" {
    var with_unread = options;
    with_unread.files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = unread_scene } };
    log.expectErr(.{ .contains = "main.scene:1:103: warning: unknown component .Gone; kept as the file has it" });
    var h = try app.Harness(Game).init(std.testing.allocator, with_unread);
    defer h.deinit();
    try std.testing.expect(log.endExpectedErr());
    try std.testing.expectEqual(@as(u32, 1), log.expectedErrCount());
    try std.testing.expectEqual(@as(u32, 1), h.game.loads);
    h.tick(2);
    try std.testing.expectEqual(@as(f32, 12), startX(&h));
}

const one_entity: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{} } } }";
const two_entities: [:0]const u8 = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{} }, .{ .id = 2, .components = .{} } } }";

const Hop = enum { jump, fire };

fn hopControls() input.ActionMap(Hop) {
    var map: input.ActionMap(Hop) = .{};
    map.bind(.jump, &.{.{ .key = .W }});
    map.bind(.fire, &.{.{ .key = .F }});
    return map;
}

const ProjectGame = struct {
    map: input.ActionMap(Hop) = hopControls(),
    jumps: u32 = 0,
    fires: u32 = 0,

    pub fn tick(g: *ProjectGame, _: *app.Ctx, _: f32) void {
        if (g.map.justPressed(.jump)) g.jumps += 1;
        if (g.map.justPressed(.fire)) g.fires += 1;
    }
};

fn projectHarness(comptime project: [:0]const u8) !app.Harness(ProjectGame) {
    return app.Harness(ProjectGame).init(std.testing.allocator, .{
        .name = "project-test",
        .files = &.{ .{ .path = "project.zon", .bytes = project }, .{ .path = "one.scene", .bytes = one_entity }, .{ .path = "two.scene", .bytes = two_entities } },
        .assets = false,
        .audio = false,
    });
}

test "project: one game starts on the scene its project.zon names, and owns its world when the file names none" {
    var one = try projectHarness(".{ .version = 1, .start_scene = \"one.scene\" }");
    defer one.deinit();
    try std.testing.expectEqual(@as(usize, 1), one.ctx.world.entityCount());
    try std.testing.expectEqualStrings("one.scene", one.ctx.scenes.pathAt(0));
    var two = try projectHarness(".{ .version = 1, .start_scene = \"two.scene\" }");
    defer two.deinit();
    try std.testing.expectEqual(@as(usize, 2), two.ctx.world.entityCount());
    try std.testing.expectEqualStrings("two.scene", two.ctx.scenes.pathAt(0));
}

test "project: a Harness started on a scene, as --start-scene does, loads it in place of the start scene of project.zon" {
    var h = try app.Harness(ProjectGame).initScene(std.testing.allocator, .{
        .name = "project-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"one.scene\" }" }, .{ .path = "one.scene", .bytes = one_entity }, .{ .path = "two.scene", .bytes = two_entities } },
        .assets = false,
        .audio = false,
    }, "two.scene");
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 2), h.ctx.world.entityCount());
    try std.testing.expectEqualStrings("two.scene", h.ctx.scenes.pathAt(0));
}

test "project: one game jumps on the key or the mouse button its project.zon binds, and no longer on the key bound in code" {
    var keyed = try projectHarness(".{ .version = 1, .actions = .{ .jump = .{ .{ .key = .SPACE } } } }");
    defer keyed.deinit();
    try keyed.tap(.{ .target = .{ .key = .W } });
    keyed.tick(1);
    try std.testing.expectEqual(@as(u32, 0), keyed.game.jumps);
    try keyed.tap(.{ .target = .{ .key = .SPACE } });
    keyed.tick(1);
    try std.testing.expectEqual(@as(u32, 1), keyed.game.jumps);
    try keyed.tap(.{ .target = .{ .action = .{ .map = .jump } } });
    try std.testing.expectEqual(@as(u32, 2), keyed.game.jumps);

    var clicked = try projectHarness(".{ .version = 1, .actions = .{ .jump = .{ .{ .mouse = .right } } } }");
    defer clicked.deinit();
    try clicked.tap(.{ .target = .{ .key = .SPACE } });
    clicked.tick(1);
    try std.testing.expectEqual(@as(u32, 0), clicked.game.jumps);
    try clicked.tap(.{ .target = .{ .mouse = .right } });
    clicked.tick(1);
    try std.testing.expectEqual(@as(u32, 1), clicked.game.jumps);
}

test "project: an action the file does not name keeps the binding of the code, and a game with no file keeps them all" {
    var some = try projectHarness(".{ .version = 1, .actions = .{ .jump = .{ .{ .key = .SPACE } } } }");
    defer some.deinit();
    try some.tap(.{ .target = .{ .key = .F } });
    try std.testing.expectEqual(@as(u32, 1), some.game.fires);

    var none = try app.Harness(ProjectGame).init(std.testing.allocator, .{ .name = "project-test", .assets = false, .audio = false });
    defer none.deinit();
    try none.tap(.{ .target = .{ .key = .W } });
    try std.testing.expectEqual(@as(u32, 1), none.game.jumps);
    try std.testing.expectEqual(@as(i32, 1600), none.ctx.project.window.width);
}

test "project: an action that no map of the game has stops the start with the file, the line and the actions there are" {
    log.expectErr(.{ .contains = "project.zon:2:3: error: the game has no action .jmp (its actions are: jump, fire)" });
    try std.testing.expectError(error.InvalidProject, projectHarness(".{ .version = 1, .actions = .{\n .jmp = .{ .{ .key = .SPACE } } } }"));
    try std.testing.expect(log.endExpectedErr());
}

test "project: a file that does not parse stops the start with the file, the line and the reason" {
    log.expectErr(.{ .contains = "project.zon:1:19: error: unknown field .scene" });
    try std.testing.expectError(error.InvalidProject, projectHarness(".{ .version = 1, .scene = \"one.scene\" }"));
    try std.testing.expect(log.endExpectedErr());
}

const TouchLayer = enum { world, player, pickup };

const TouchGame = struct {
    pub const components = .{physics2d.Layers(TouchLayer).Collider2D};

    pub fn install(ctx: *app.Ctx) !void {
        physics2d.install(ctx.world, .{ .layers = try ctx.project.collisionMatrix(TouchLayer) });
    }
};

const touch_scene =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .static }, .Collider2D = .{ .shape = .{ .circle = 20 }, .layer = .pickup, .is_trigger = true } } },
    \\    .{ .id = 2, .components = .{ .Transform2D = .{}, .Body2D = .{ .kind = .kinematic }, .Collider2D = .{ .shape = .{ .circle = 20 }, .layer = .player } } },
    \\} }
;

fn touchEvents(comptime collisions: []const u8) !usize {
    var h = try app.Harness(TouchGame).init(std.testing.allocator, .{
        .name = "touch-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\", " ++ collisions ++ " }" }, .{ .path = "main.scene", .bytes = touch_scene } },
        .assets = false,
        .audio = false,
    });
    defer h.deinit();
    var n: usize = 0;
    var cursor: ecs.Events(physics2d.Event).Cursor = .{};
    for (0..3) |_| {
        h.tick(1);
        for (h.ctx.world.resource(ecs.Events(physics2d.Event)).?.read(&cursor)) |ev| n += @intFromBool(ev.kind == .trigger_enter);
    }
    return n;
}

test "project: a body that enters a trigger raises a trigger event when the collisions of project.zon let their layers touch, from either row" {
    try std.testing.expectEqual(@as(usize, 1), try touchEvents(".collisions = .{ .player = .{.pickup} }"));
    try std.testing.expectEqual(@as(usize, 1), try touchEvents(".collisions = .{ .pickup = .{ .world, .player } }"));
    try std.testing.expectEqual(@as(usize, 0), try touchEvents(".collisions = .{ .player = .{.world} }"));
    try std.testing.expectEqual(@as(usize, 0), try touchEvents(""));
}

const CodeMatrixGame = struct {
    pub const components = .{physics2d.Layers(TouchLayer).Collider2D};

    pub fn install(ctx: *app.Ctx) void {
        physics2d.install(ctx.world, .{ .layers = physics2d.Layers(TouchLayer).Matrix.all() });
    }
};

const OwnHostGame = struct {
    world: ecs.World = undefined,
    prefabs: scene.Prefabs = undefined,
    loaded: scene.LoadResult = undefined,
    files: scene.Source = scene.Source.none,
    reloads: u32 = 0,

    pub fn editorWorld(g: *OwnHostGame) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *OwnHostGame) editor_host.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *OwnHostGame, _: []const u8) void {
        g.reloads += 1;
    }
    pub fn editorFiles(g: *OwnHostGame) *scene.Source {
        return &g.files;
    }
};

test "project: a game whose file has collisions and whose physics has another matrix, or that has no collider, starts with one warning that names the file, and a game that is its own editor host with none" {
    const files: []const scene.EmbeddedFile = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\",\n .collisions = .{ .player = .{.pickup} } }" }, .{ .path = "main.scene", .bytes = touch_scene } };
    log.expectErr(.{ .contains = "project.zon:2:20: warning: the game does not give the .collisions of the file to the physics of Collider2D" });
    var coded = try app.Harness(CodeMatrixGame).init(std.testing.allocator, .{ .name = "touch-test", .files = files, .assets = false, .audio = false });
    coded.reload(touch_scene);
    coded.deinit();
    try std.testing.expect(log.endExpectedErr());
    try std.testing.expectEqual(@as(u32, 1), log.expectedErrCount());

    log.expectErr(.{ .contains = "project.zon:2:20: warning: the file has .collisions, and the components of the game list no Collider2D or Collider3D" });
    var none = try app.Harness(ProjectGame).init(std.testing.allocator, .{ .name = "project-test", .files = &.{ files[0], .{ .path = "main.scene", .bytes = one_entity } }, .assets = false, .audio = false });
    none.deinit();
    try std.testing.expect(log.endExpectedErr());

    log.expectErr(.{});
    var own = try app.Harness(OwnHostGame).init(std.testing.allocator, .{ .name = "own-host-test", .files = &.{.{ .path = "project.zon", .bytes = ".{ .version = 1, .collisions = .{ .player = .{.pickup} } }" }}, .assets = false, .audio = false });
    own.deinit();
    try std.testing.expect(!log.endExpectedErr());

    log.expectErr(.{});
    var fitting = try app.Harness(TouchGame).init(std.testing.allocator, .{ .name = "touch-test", .files = files, .assets = false, .audio = false });
    fitting.deinit();
    try std.testing.expect(!log.endExpectedErr());
}

const Hit = struct { tick: u32 };

const Ticks = struct {
    list: [16]u32 = @splat(0),
    n: usize = 0,

    fn add(t: *Ticks, v: u32) void {
        t.list[t.n] = v;
        t.n += 1;
    }

    fn all(t: *const Ticks) []const u32 {
        return t.list[0..t.n];
    }
};

const EventGame = struct {
    ticks: u32 = 0,
    early: Ticks = .{},
    late: Ticks = .{},
    outside: Ticks = .{},
    cursor: ecs.Events(Hit).Cursor = .{},
    reload_at: u32 = 0,
    change_at: u32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        ctx.world.addEvents(Hit);
        ctx.world.addSystem(.update, readEarly);
        ctx.world.addSystem(.update, sendHit);
        ctx.world.addSystem(.update, readLate);
    }

    pub fn tick(g: *EventGame, ctx: *app.Ctx, _: f32) void {
        g.ticks += 1;
        for (ctx.world.resource(ecs.Events(Hit)).?.read(&g.cursor)) |hit| g.outside.add(hit.tick);
        if (g.ticks == g.reload_at) ctx.reloadScene();
        if (g.ticks == g.change_at) _ = ctx.scenes.change("scenes/two.scene", .{}) catch |err| std.debug.panic("change: {s}", .{@errorName(err)});
    }

    fn sendHit(out: ecs.EventWriter(Hit), game: ecs.Res(EventGame)) void {
        out.send(.{ .tick = game.get().ticks });
    }

    fn readEarly(in: ecs.EventReader(Hit), game: ecs.ResMut(EventGame)) void {
        for (in.read()) |hit| game.get().early.add(hit.tick);
    }

    fn readLate(in: ecs.EventReader(Hit), game: ecs.ResMut(EventGame)) void {
        for (in.read()) |hit| game.get().late.add(hit.tick);
    }
};

fn eventHarness() !app.Harness(EventGame) {
    var o = change_options;
    o.name = "event-test";
    return app.Harness(EventGame).init(std.testing.allocator, o);
}

test "events: a system after the sender reads an event in its tick, one before it on the next, and code outside the systems before the next update; each reads it once" {
    var h = try eventHarness();
    defer h.deinit();
    h.tick(3);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, h.game.late.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, h.game.early.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, h.game.outside.all());
    h.tick(1);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 4 }, h.game.late.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, h.game.early.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, h.game.outside.all());
}

test "events: ctx.reloadScene makes a world with no events, and the systems of the new world reach the game" {
    var h = try eventHarness();
    defer h.deinit();
    h.game.reload_at = 3;
    h.tick(5);
    try std.testing.expect(h.ctx.world.resource(EventGame).? == h.game);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 4, 5 }, h.game.late.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 4 }, h.game.early.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 4 }, h.game.outside.all());
}

test "events: ctx.scenes.change keeps the world, so an event sent before the change is read after it" {
    var h = try eventHarness();
    defer h.deinit();
    h.game.change_at = 3;
    h.tick(5);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 4, 5 }, h.game.late.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 4 }, h.game.early.all());
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3, 4 }, h.game.outside.all());
}

const AnimOrderGame = struct {
    ticks: u32 = 0,
    game_read: u32 = 0,
    react_read: u32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        ctx.world.addSystem(.update, readInGame);
        ctx.world.addSystemIn(.update, .react, "test.readInReact", readInReact);
    }

    pub fn tick(g: *AnimOrderGame, ctx: *app.Ctx, _: f32) void {
        g.ticks += 1;
        if (g.ticks != 1) return;
        var cmd = ctx.world.commands();
        ctx.world.resource(anim.Anim).?.tween(.{ .cmd = &cmd, .target = ctx.scenes.first().?.find(1).?, .path = "Transform2D.pos.x", .to = .of(5.0), .seconds = 0.1 }) catch |err| std.debug.panic("tween: {s}", .{@errorName(err)});
    }

    fn readInGame(in: ecs.EventReader(anim.Event), game: ecs.ResMut(AnimOrderGame)) void {
        for (in.read()) |ev| if (ev.kind == .tween_done) {
            game.get().game_read = game.get().ticks;
        };
    }

    fn readInReact(in: ecs.EventReader(anim.Event), game: ecs.ResMut(AnimOrderGame)) void {
        for (in.read()) |ev| if (ev.kind == .tween_done) {
            game.get().react_read = game.get().ticks;
        };
    }
};

test "anim: a .game system added after anim.install reads an animation event on the tick after the step sends it" {
    var o = change_options;
    o.name = "anim-order-test";
    var h = try app.Harness(AnimOrderGame).init(std.testing.allocator, o);
    defer h.deinit();
    h.tick(10);
    try std.testing.expect(h.game.react_read > 0);
    try std.testing.expectEqual(h.game.react_read + 1, h.game.game_read);
}

const pause_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{
    \\    .{ .id = 1, .name = "door", .components = .{ .Transform2D = .{} } },
    \\    .{ .id = 2, .name = "crate", .components = .{ .Transform2D = .{}, .Body2D = .{}, .Collider2D = .{ .shape = .{ .circle = 8 }, .layer = .player } } },
    \\} }
;

const PauseTag = enum(u32) { scaled = 1, unscaled = 2, blink = 3 };

const PauseGame = struct {
    pub const components = .{physics2d.Layers(TouchLayer).Collider2D};

    ticks: u32 = 0,
    pause_at: u32 = 10,
    resume_at: u32 = 40,
    ui_ticks: u32 = 0,
    ui_real: f64 = 0,
    ui_scaled: f64 = 0,
    fired_at: [4]u32 = @splat(0),
    blinks: u32 = 0,

    pub fn install(ctx: *app.Ctx) void {
        physics2d.install(ctx.world, .{ .layers = physics2d.Layers(TouchLayer).Matrix.none(), .gravity = math.v2(0, 900) });
        anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
        timer.install(ctx.world);
        ctx.world.addSystemIn(.update, .ui, "test.ui", ui);
    }

    pub fn tick(g: *PauseGame, ctx: *app.Ctx, _: f32) void {
        g.ticks += 1;
        if (g.ticks == 1) {
            const timers = ctx.world.resource(timer.Timers).?;
            _ = timers.after(.{ .seconds = 0.5, .tag = @backingInt(PauseTag.scaled) });
            _ = timers.after(.{ .seconds = 0.5, .tag = @backingInt(PauseTag.unscaled), .clock = .unscaled });
            _ = timers.after(.{ .seconds = 0.1, .times = 4, .tag = @backingInt(PauseTag.blink), .clock = .unscaled });
            var cmd = ctx.world.commands();
            ctx.world.resource(anim.Anim).?.tween(.{ .cmd = &cmd, .target = ctx.scenes.first().?.find(1).?, .path = "Transform2D.pos.x", .to = .of(100.0), .seconds = 2 }) catch |err| std.debug.panic("tween: {s}", .{@errorName(err)});
        }
        if (g.ticks == g.pause_at) ctx.world.pause(&.{ .game, .anim, .physics });
        if (g.ticks == g.resume_at) ctx.world.unpause();
    }

    fn ui(time: ecs.Res(ecs.Time), in: ecs.EventReader(timer.Fired), game: ecs.ResMut(PauseGame)) void {
        const g = game.get();
        g.ui_ticks += 1;
        g.ui_real += time.get().real_dt;
        g.ui_scaled += time.get().dt;
        for (in.read()) |f| {
            if (f.tag == @backingInt(PauseTag.blink)) g.blinks += 1 else g.fired_at[f.tag] = g.ticks;
        }
    }
};

fn pauseHarness() !app.Harness(PauseGame) {
    return app.Harness(PauseGame).init(std.testing.allocator, .{
        .name = "pause-test",
        .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" }, .{ .path = "main.scene", .bytes = pause_scene } },
        .assets = false,
        .audio = false,
    });
}

fn posOf(h: *app.Harness(PauseGame), id: u32) math.Vec2 {
    return h.ctx.world.get(transform.Transform2D, h.ctx.scenes.first().?.find(id).?).?.pos;
}

test "time: a paused world stops its tweens and its physics while a .ui system runs on unscaled time, and they go on after the pause" {
    var h = try pauseHarness();
    defer h.deinit();
    h.tick(9);
    const door = posOf(&h, 1);
    const crate = posOf(&h, 2);
    try std.testing.expect(door.x > 0 and crate.y > 0);
    h.tick(30);
    try std.testing.expectEqual(door, posOf(&h, 1));
    try std.testing.expectEqual(crate, posOf(&h, 2));
    try std.testing.expectEqual(@as(u32, 39), h.game.ui_ticks);
    try std.testing.expectApproxEqAbs(@as(f64, 39.0 / 60.0), h.game.ui_real, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f64, 9.0 / 60.0), h.game.ui_scaled, 1e-4);
    h.tick(5);
    try std.testing.expect(posOf(&h, 1).x > door.x);
    try std.testing.expect(posOf(&h, 2).y > crate.y);
}

test "time: an unscaled timer made by Game.tick fires during a pause, a scaled one waits for the pause to end, and a repeating one fires its count" {
    var h = try pauseHarness();
    defer h.deinit();
    h.tick(39);
    try std.testing.expectEqual(@as(u32, 30), h.game.fired_at[@backingInt(PauseTag.unscaled)]);
    try std.testing.expectEqual(@as(u32, 0), h.game.fired_at[@backingInt(PauseTag.scaled)]);
    try std.testing.expectEqual(@as(u32, 4), h.game.blinks);
    h.tick(30);
    try std.testing.expectEqual(@as(u32, 60), h.game.fired_at[@backingInt(PauseTag.scaled)]);
    try std.testing.expectEqual(@as(u32, 4), h.game.blinks);
}

const Crate = struct { n: u32 = 0 };

const spawn_files = [_]scene.EmbeddedFile{
    .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"main.scene\" }" },
    .{ .path = "main.scene", .bytes = ".{ .version = 1, .entities = .{} }" },
    .{ .path = "prefabs/crate.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{ .pos = .{ 4, 0 } }, .Crate = .{} } }" },
};

const spawn_options: app.Options = .{ .name = "spawn-test", .files = &spawn_files, .assets = false, .audio = false };

const Spawner = struct {
    pub const components = .{Crate};

    wait: f32 = 0,
    made: u32 = 0,
    direct: bool = false,
    path: []const u8 = "prefabs/crate.scene",

    pub fn install(ctx: *app.Ctx) void {
        transform.install2D(ctx.world);
        ctx.world.addSystem(.update, spawnEverySecond);
        ctx.world.addSystem(.update, spawnDirect);
    }

    fn spawnEverySecond(time: ecs.Res(ecs.Time), game: ecs.ResMut(Spawner), cmd: *ecs.Commands) void {
        const g = game.get();
        if (g.direct) return;
        g.wait += time.get().dt;
        if (g.wait < 1) return;
        g.wait -= 1;
        g.made += 1;
        const crate = cmd.instantiate(g.path);
        crate.add(Crate{ .n = g.made });
        crate.add(transform.Transform2D{ .pos = .{ .x = @floatFromInt(g.made * 10), .y = 0 } });
    }

    fn spawnDirect(w: *ecs.World) void {
        const g = w.resource(Spawner).?;
        if (!g.direct or g.made > 0) return;
        g.made = 1;
        const root = scene.instantiate(w, w.resource(scene.Prefabs).?, g.path, .{}) catch return;
        w.get(Crate, root).?.n = 99;
    }
};

const Made = struct { n: u32, x: f32 };

fn crates(world: *ecs.World, out: []Made) []Made {
    var n: usize = 0;
    var it = world.query(.{ Crate, transform.GlobalTransform2D }).chunks();
    while (it.next()) |ch| for (ch.slice(Crate), ch.slice(transform.GlobalTransform2D)) |c, g| {
        out[n] = .{ .n = c.n, .x = g.pos.x };
        n += 1;
    };
    std.mem.sort(Made, out[0..n], {}, struct {
        fn lt(_: void, a: Made, b: Made) bool {
            return a.n < b.n;
        }
    }.lt);
    return out[0..n];
}

test "ecs: a system instantiates a prefab every second through Commands, and overrides its components on the Pending" {
    var h = try app.Harness(Spawner).init(std.testing.allocator, spawn_options);
    defer h.deinit();
    h.tick(59);
    var buf: [8]Made = undefined;
    try std.testing.expectEqual(@as(usize, 0), crates(h.ctx.world, &buf).len);
    h.tick(3 * 60 + 5 - 59);
    const got = crates(h.ctx.world, &buf);
    try std.testing.expectEqual(@as(usize, 3), got.len);
    for (got, 1..) |c, n| {
        try std.testing.expectEqual(@as(u32, @intCast(n)), c.n);
        try std.testing.expectEqual(@as(f32, @floatFromInt(n * 10)), c.x);
    }
    try std.testing.expect(h.ctx.lastReport() == null);
}

test "ecs: an exclusive system instantiates a prefab directly" {
    var h = try app.Harness(Spawner).init(std.testing.allocator, spawn_options);
    defer h.deinit();
    h.game.direct = true;
    h.tick(2);
    var buf: [8]Made = undefined;
    const got = crates(h.ctx.world, &buf);
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqual(@as(u32, 99), got[0].n);
    try std.testing.expectEqual(@as(f32, 4), got[0].x);
}

test "ecs: Commands.instantiate of a prefab file that does not exist makes nothing and reports the path" {
    var h = try app.Harness(Spawner).init(std.testing.allocator, spawn_options);
    defer h.deinit();
    h.game.path = "prefabs/nope.scene";
    h.tick(90);
    var buf: [8]Made = undefined;
    try std.testing.expectEqual(@as(usize, 0), crates(h.ctx.world, &buf).len);
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "prefabs/nope.scene") != null);
}

const Rig = struct { id: u32 = 0 };

const FamilyGame = struct {
    pub const components = .{Rig};

    pub fn install(ctx: *app.Ctx) void {
        transform.install2D(ctx.world);
        ctx.world.addSystem(.update, rig);
    }

    fn rig(q: ecs.Query(.{Rig}), cmd: *ecs.Commands) void {
        if (q.count() > 0) return;
        const body = cmd.spawn(.{ transform.Transform2D{ .pos = .{ .x = 100, .y = 50 } }, Rig{ .id = 1 } });
        _ = body.spawnChild(.{ transform.Transform2D{ .pos = .{ .x = 5, .y = 0 } }, Rig{ .id = 2 } });
    }
};

test "ecs: a system spawns a parent and a child in one run; the child's ChildOf names the parent and it moves with it" {
    var h = try app.Harness(FamilyGame).init(std.testing.allocator, spawn_options);
    defer h.deinit();
    h.tick(2);
    const w = h.ctx.world;
    var parent = ecs.Entity.null_entity;
    var child = ecs.Entity.null_entity;
    var it = w.query(.{Rig}).chunks();
    while (it.next()) |ch| for (ch.entities(), ch.slice(Rig)) |e, r| {
        if (r.id == 1) parent = e else child = e;
    };
    try std.testing.expectEqual(@as(usize, 2), w.query(.{Rig}).count());
    try std.testing.expect(w.get(transform.ChildOf, child).?.parent.eql(parent));
    try std.testing.expectEqual(@as(f32, 105), w.get(transform.GlobalTransform2D, child).?.pos.x);
}

const Dropper = struct {
    dropped: bool = false,

    pub fn update(d: *Dropper, go: ecs.GameObject) void {
        if (d.dropped) return;
        d.dropped = true;
        const crate = go.instantiate("prefabs/crate.scene");
        crate.add(Crate{ .n = 7 });
        crate.add(transform.Transform2D{ .pos = .{ .x = 70, .y = 0 } });
    }
};

const DropGame = struct {
    pub const components = .{Crate};

    pub fn install(ctx: *app.Ctx) void {
        transform.install2D(ctx.world);
    }

    pub fn sceneLoaded(_: *DropGame, ctx: *app.Ctx) void {
        _ = ctx.world.spawn(.{Dropper{}});
    }
};

test "ecs: a script hook instantiates a prefab through its GameObject" {
    var h = try app.Harness(DropGame).init(std.testing.allocator, spawn_options);
    defer h.deinit();
    h.tick(2);
    var buf: [8]Made = undefined;
    const got = crates(h.ctx.world, &buf);
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqual(@as(u32, 7), got[0].n);
    try std.testing.expectEqual(@as(f32, 70), got[0].x);
}

const NamedGame = struct {
    one: ?ecs.Entity = null,
    reloads: u32 = 0,

    pub fn sceneLoaded(g: *NamedGame, ctx: *app.Ctx) void {
        g.one = ctx.world.findByName("one");
    }

    pub fn tick(g: *NamedGame, ctx: *app.Ctx, _: f32) void {
        if (g.reloads > 0) return;
        g.reloads += 1;
        ctx.reloadScene();
    }
};

test "scene: world.findByName finds the entity the scene file named, again after ctx.reloadScene, and null for a name no entity has" {
    var h = try app.Harness(NamedGame).init(std.testing.allocator, change_options);
    defer h.deinit();
    const w = h.ctx.world;
    const before = h.game.one.?;
    try std.testing.expectEqual(@as(f32, 1), w.get(transform.Transform2D, before).?.pos.x);
    try std.testing.expect(w.findByName("two") == null);

    h.tick(1);
    const after = h.game.one.?;
    try std.testing.expect(w.isAlive(after));
    try std.testing.expect(w.findByName("one").?.eql(after));
    try std.testing.expectEqual(@as(f32, 1), w.get(transform.Transform2D, after).?.pos.x);
}
