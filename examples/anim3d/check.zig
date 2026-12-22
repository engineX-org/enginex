const std = @import("std");
const e = @import("enginex");
const game_mod = @import("game.zig");

const testing = std.testing;
const gfx = e.gfx;
const input = e.input;
const sapp = e.sokol.app;
const Game = game_mod.Game;
const StateHash = e.math.det.StateHash;

const dt: f32 = 1.0 / 60.0;

fn setup() !void {
    gfx.headless = true;
    input.live = true;
    if (!e.fileio.useDefaultAssetRoot()) return error.SkipZigTest;
}

fn key(k: sapp.Keycode, down: bool) void {
    var ev = sapp.Event{ .type = if (down) .KEY_DOWN else .KEY_UP, .key_code = k };
    input.onEvent(&ev);
}

fn pad(buttons: u32, axes: [6]f32) void {
    e.gamepad.injectForTest(0, buttons, axes);
}

fn run(g: *Game, n: usize) void {
    for (0..n) |_| {
        g.tick(dt, null);
        input.endTick();
    }
}

fn near(want: f32, got: f32) !void {
    try testing.expectApproxEqAbs(want, got, 1e-4);
}

fn path(g: *Game, buf: []u8) []const u8 {
    return g.statePath(buf);
}

const Pad = struct {
    const a: u32 = 1 << @backingInt(e.gamepad.Button.a);
    const x: u32 = 1 << @backingInt(e.gamepad.Button.x);
    const b: u32 = 1 << @backingInt(e.gamepad.Button.b);
};

fn script(g: *Game, hashes: *std.ArrayList(u64)) !void {
    var buf: [64]u8 = undefined;

    run(g, 30);
    try near(1, g.clipWeight(game_mod.clip_idle));
    try testing.expectEqualStrings("ground", path(g, &buf));

    key(.W, true);
    run(g, 60);
    try testing.expectEqual(game_mod.Device.keyboard, g.device);
    try near(game_mod.walk_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_walk));
    try near(0, g.clipWeight(game_mod.clip_idle));
    try near(0, g.clipWeight(game_mod.clip_run));

    key(.LEFT_SHIFT, true);
    run(g, 60);
    try near(game_mod.run_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_run));
    try near(0, g.clipWeight(game_mod.clip_walk));

    key(.W, false);
    key(.LEFT_SHIFT, false);
    run(g, 60);
    try near(0, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_idle));
    try hashes.append(testing.allocator, hashOf(g));

    key(.SPACE, true);
    g.tick(dt, null);
    input.endTick();
    key(.SPACE, false);
    try near(1.0 / 60.0 / 0.08, g.clipWeight(game_mod.clip_jump_start));
    try testing.expect(!g.animGraph().isSet(g.compiled().param("jump").?));
    run(g, 10);
    try testing.expectEqualStrings("jump_start", path(g, &buf));
    try near(1, g.clipWeight(game_mod.clip_jump_start));
    try testing.expect(g.walker().y > 0.3);
    try hashes.append(testing.allocator, hashOf(g));
    run(g, 30);
    try testing.expectEqualStrings("jump_air", path(g, &buf));
    try near(1, g.clipWeight(game_mod.clip_jump_air));
    run(g, 20);
    try testing.expectEqualStrings("jump_land", path(g, &buf));
    try testing.expectEqual(@as(f32, 0), g.walker().y);
    run(g, 5);
    try near(1, g.clipWeight(game_mod.clip_jump_land));
    run(g, 60);
    try testing.expectEqualStrings("ground", path(g, &buf));
    try near(1, g.clipWeight(game_mod.clip_idle));

    const gestures = g.gestures;
    key(.F, true);
    run(g, 1);
    key(.F, false);
    run(g, 15);
    try near(1, g.clipWeight(game_mod.clip_gesture));
    run(g, 120);
    try testing.expectEqual(gestures + 1, g.gestures);
    try near(0, g.clipWeight(game_mod.clip_gesture));

    pad(0, .{ 0.56, 0, 0, 0, 0, 0 });
    run(g, 40);
    try testing.expectEqual(game_mod.Device.gamepad, g.device);
    try near(game_mod.walk_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_walk));
    try near(0, g.clipWeight(game_mod.clip_run));
    try hashes.append(testing.allocator, hashOf(g));

    pad(0, .{ 0.56 + (1.0 - 0.56) * 0.5, 0, 0, 0, 0, 0 });
    run(g, 40);
    try testing.expect(g.walker().speed > game_mod.walk_speed and g.walker().speed < game_mod.run_speed);
    try testing.expect(g.clipWeight(game_mod.clip_walk) > 0 and g.clipWeight(game_mod.clip_run) > 0);
    try near(1, g.clipWeight(game_mod.clip_walk) + g.clipWeight(game_mod.clip_run));

    pad(0, .{ 1, 0, 0, 0, 0, 0 });
    run(g, 40);
    try near(game_mod.run_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_run));

    pad(0, @splat(0));
    run(g, 60);
    try near(1, g.clipWeight(game_mod.clip_idle));

    pad(Pad.a, @splat(0));
    run(g, 1);
    pad(0, @splat(0));
    run(g, 10);
    try testing.expectEqualStrings("jump_start", path(g, &buf));
    run(g, 120);
    try testing.expectEqualStrings("ground", path(g, &buf));

    pad(Pad.x, @splat(0));
    run(g, 1);
    pad(0, @splat(0));
    run(g, 16);
    try near(1, g.clipWeight(game_mod.clip_gesture));
    run(g, 120);

    pad(0, .{ 0.4, 0, 0, 0, 0, 0 });
    run(g, 30);
    const half = g.walker().speed;
    pad(Pad.b, .{ 0.4, 0, 0, 0, 0, 0 });
    run(g, 40);
    try testing.expect(half < game_mod.walk_speed);
    try near(game_mod.run_speed, g.walker().speed);
    pad(0, @splat(0));
    run(g, 60);

    const yaw = g.orbit().yaw;
    key(.E, true);
    run(g, 30);
    key(.E, false);
    try testing.expect(g.orbit().yaw < yaw);
    try hashes.append(testing.allocator, hashOf(g));
}

fn hashOf(g: *Game) u64 {
    var h: StateHash = .{};
    g.animGraph().hashInto(&h);
    h.update(g.walker().*);
    return h.final();
}

fn once(workers: ?u32, hashes: *std.ArrayList(u64)) !void {
    const g = try Game.create(e.fileio.alloc, workers, null);
    defer g.destroy();
    try script(g, hashes);
}

test "anim3d: scripted keyboard and gamepad input gives the states and blend weights of the graph" {
    try setup();
    var a: std.ArrayList(u64) = .empty;
    defer a.deinit(testing.allocator);
    try once(0, &a);
    var b: std.ArrayList(u64) = .empty;
    defer b.deinit(testing.allocator);
    try once(null, &b);
    try testing.expectEqualSlices(u64, a.items, b.items);
    e.r3d.anim_lod.defaults = .{ .rate_lod = true, .budget = 1, .share_poses = true, .skip_hidden = true };
    defer e.r3d.anim_lod.defaults = .{};
    for ([_]?u32{ 0, null }) |workers| {
        var c: std.ArrayList(u64) = .empty;
        defer c.deinit(testing.allocator);
        try once(workers, &c);
        try testing.expectEqualSlices(u64, a.items, c.items);
    }
}

test "anim3d: the scene has the character and the camera and is in the form the editor saves" {
    try setup();
    const g = try Game.create(e.fileio.alloc, 0, null);
    defer g.destroy();
    try testing.expect(g.playable());
    try testing.expectEqual(@as(usize, 5), g.loaded.entities.len);
    const out = try game_mod.canonical(testing.allocator, game_mod.embedded_scene);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(game_mod.embedded_scene, out);
}
