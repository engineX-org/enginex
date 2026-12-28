const e = @import("enginex");
const game_mod = @import("game.zig");
const std = @import("std");

const testing = std.testing;
const sapp = e.sokol.app;
const Game = game_mod.Game;
const StateHash = e.math.det.StateHash;
const Vec3 = e.math3d.Vec3;

const dt: f32 = 1.0 / 60.0;

fn setup() !void {
    var files: e.fileio.AssetFiles = .{};
    if (!files.useDefaultRoot()) return error.SkipZigTest;
}

fn key(g: *Game, o: struct { k: sapp.Keycode, down: bool }) void {
    var ev = sapp.Event{ .type = if (o.down) .KEY_DOWN else .KEY_UP, .key_code = o.k };
    g.input.onEvent(&ev);
}

fn pad(g: *Game, buttons: u32, axes: [6]f32) void {
    g.input.pads.injectForTest(0, buttons, axes);
}

fn run(g: *Game, n: usize) void {
    for (0..n) |_| {
        g.step(dt, null);
        g.input.endTick();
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

    key(g, .{ .k = .W, .down = true });
    run(g, 60);
    try testing.expectEqual(game_mod.Device.keyboard, g.device);
    try near(game_mod.walk_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_walk));
    try near(0, g.clipWeight(game_mod.clip_idle));
    try near(0, g.clipWeight(game_mod.clip_run));

    key(g, .{ .k = .LEFT_SHIFT, .down = true });
    run(g, 60);
    try near(game_mod.run_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_run));
    try near(0, g.clipWeight(game_mod.clip_walk));

    key(g, .{ .k = .W, .down = false });
    key(g, .{ .k = .LEFT_SHIFT, .down = false });
    run(g, 60);
    try near(0, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_idle));
    try hashes.append(testing.allocator, hashOf(g));

    key(g, .{ .k = .SPACE, .down = true });
    g.step(dt, null);
    g.input.endTick();
    key(g, .{ .k = .SPACE, .down = false });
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
    key(g, .{ .k = .F, .down = true });
    run(g, 1);
    key(g, .{ .k = .F, .down = false });
    run(g, 15);
    try near(1, g.clipWeight(game_mod.clip_gesture));
    run(g, 120);
    try testing.expectEqual(gestures + 1, g.gestures);
    try near(0, g.clipWeight(game_mod.clip_gesture));

    pad(g, 0, .{ 0.56, 0, 0, 0, 0, 0 });
    run(g, 40);
    try testing.expectEqual(game_mod.Device.gamepad, g.device);
    try near(game_mod.walk_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_walk));
    try near(0, g.clipWeight(game_mod.clip_run));
    try hashes.append(testing.allocator, hashOf(g));

    pad(g, 0, .{ 0.56 + (1.0 - 0.56) * 0.5, 0, 0, 0, 0, 0 });
    run(g, 40);
    try testing.expect(g.walker().speed > game_mod.walk_speed and g.walker().speed < game_mod.run_speed);
    try testing.expect(g.clipWeight(game_mod.clip_walk) > 0 and g.clipWeight(game_mod.clip_run) > 0);
    try near(1, g.clipWeight(game_mod.clip_walk) + g.clipWeight(game_mod.clip_run));

    pad(g, 0, .{ 1, 0, 0, 0, 0, 0 });
    run(g, 40);
    try near(game_mod.run_speed, g.walker().speed);
    try near(1, g.clipWeight(game_mod.clip_run));

    pad(g, 0, @splat(0));
    run(g, 60);
    try near(1, g.clipWeight(game_mod.clip_idle));

    pad(g, Pad.a, @splat(0));
    run(g, 1);
    pad(g, 0, @splat(0));
    run(g, 10);
    try testing.expectEqualStrings("jump_start", path(g, &buf));
    run(g, 120);
    try testing.expectEqualStrings("ground", path(g, &buf));

    pad(g, Pad.x, @splat(0));
    run(g, 1);
    pad(g, 0, @splat(0));
    run(g, 16);
    try near(1, g.clipWeight(game_mod.clip_gesture));
    run(g, 120);

    pad(g, 0, .{ 0.4, 0, 0, 0, 0, 0 });
    run(g, 30);
    const half = g.walker().speed;
    pad(g, Pad.b, .{ 0.4, 0, 0, 0, 0, 0 });
    run(g, 40);
    try testing.expect(half < game_mod.walk_speed);
    try near(game_mod.run_speed, g.walker().speed);
    pad(g, 0, @splat(0));
    run(g, 60);

    const yaw = g.orbit().yaw;
    key(g, .{ .k = .E, .down = true });
    run(g, 30);
    key(g, .{ .k = .E, .down = false });
    try testing.expect(g.orbit().yaw < yaw);
    try hashes.append(testing.allocator, hashOf(g));
}

fn hashOf(g: *Game) u64 {
    var h: StateHash = .{};
    g.animGraph().hashInto(&h);
    h.update(g.walker().*);
    return h.final();
}

fn once(workers: ?u32, lod: e.render3d.anim_lod.Settings, hashes: *std.ArrayList(u64)) !void {
    var h = try e.app.Harness(Game).initWorkers(e.fileio.alloc, game_mod.options, workers);
    defer h.deinit();
    e.render3d.anim_lod.Settings.of(h.ctx.world).* = lod;
    const g = h.game;
    try script(g, hashes);
}

test "anim3d: scripted keyboard and gamepad input gives the states and blend weights of the graph" {
    try setup();
    var a: std.ArrayList(u64) = .empty;
    defer a.deinit(testing.allocator);
    try once(0, .{}, &a);
    var b: std.ArrayList(u64) = .empty;
    defer b.deinit(testing.allocator);
    try once(null, .{}, &b);
    try testing.expectEqualSlices(u64, a.items, b.items);
    for ([_]?u32{ 0, null }) |workers| {
        var c: std.ArrayList(u64) = .empty;
        defer c.deinit(testing.allocator);
        try once(workers, .{ .rate_lod = true, .budget = 1, .share_poses = true, .skip_hidden = true }, &c);
        try testing.expectEqualSlices(u64, a.items, c.items);
    }
}

test "anim3d: the scene has the character and the camera and is in the form the editor saves" {
    try setup();
    var h = try e.app.Harness(Game).initWorkers(e.fileio.alloc, game_mod.options, 0);
    defer h.deinit();
    const g = h.game;
    try testing.expect(g.playable());
    try testing.expectEqual(@as(usize, 6), h.ctx.scenes.first().?.entities.len);
    const out = try h.saveScene(testing.allocator);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(game_mod.embedded_scene, out);
}

test "anim3d: the character has no clips of its own, plays the ten of its library file, and the graph binds them by name" {
    try setup();
    var h = try e.app.Harness(Game).initWorkers(e.fileio.alloc, game_mod.options, 0);
    defer h.deinit();
    const g = h.game;
    run(g, 5);
    const mr = g.world.get(e.render3d.Mesh3D, g.hero).?;
    const md = &h.ctx.assets.models.get(mr.rt.asset).model;
    try testing.expectEqual(@as(usize, 0), md.clips.len);
    const set = e.render3d.anim.setOf(g.world.get(e.render3d.Animator3D, g.hero).?, md).?;
    try testing.expectEqual(@as(usize, 10), set.clips.len);
    try testing.expectEqualStrings("character_clips.glb", set.origin[set.indexOf("Idle_Loop").?]);
    const binding = g.animGraph().rt.binding.?;
    try testing.expectEqual(@as(usize, 0), binding.missing.len);
    for (binding.clips) |cb| try testing.expect(cb.baked != null);
    try near(1, g.clipWeight(game_mod.clip_idle));
}

test "anim3d: the human character has 163 joints, 8 influences and 52 face targets, finite palettes and bounds that hold the posed vertices" {
    try setup();
    var h = try e.app.Harness(Game).initWorkers(e.fileio.alloc, game_mod.options, 0);
    defer h.deinit();
    const g = h.game;
    run(g, 5);
    try testing.expect(!g.human.isNull());
    const mr = g.world.get(e.render3d.Mesh3D, g.human).?;
    try testing.expect(mr.rt.asset != e.render3d.assets.invalid);
    const md = &h.ctx.assets.models.get(mr.rt.asset).model;

    const joints = 163;
    const targets = 52;
    try testing.expectEqual(@as(usize, joints), md.skin.?.joints.len);
    try testing.expectEqual(@as(usize, joints), md.skeleton.?.joints);
    try testing.expectEqual(@as(usize, targets), md.morph_reach.len);
    var morphed: usize = 0;
    var bare: usize = 0;
    var eight: usize = 0;
    for (md.meshes) |mesh| {
        if (mesh.morph) |mo| {
            morphed += 1;
            try testing.expectEqual(@as(u32, targets), mo.targets);
        } else bare += 1;
        if (mesh.influences() == 8) eight += 1;
        for ([_][]const e.render3d.model.SkinVertex{ mesh.skin_vertices, mesh.skin_vertices1 }) |set| {
            for (set) |s| for (s.joints) |j| try testing.expect(j < joints);
        }
    }
    try testing.expect(morphed >= 4);
    try testing.expect(bare >= 1);
    try testing.expect(eight >= 1);
    const g_weights = g.world.get(e.render3d.MorphWeights, g.human).?;
    for (g_weights.weights) |w| try testing.expect(std.math.isFinite(w));

    var pal: [joints]e.render3d.anim.Rows = undefined;
    for ([_][]const u8{ game_mod.human_idle_clip, game_mod.human_talk_clip }) |name| {
        const ci = md.clipIndex(name) orelse return error.TestUnexpectedResult;
        const clip = &md.clips[ci];
        try testing.expect(clip.morph != null);
        try testing.expectEqual(@as(u32, targets), clip.morph.?.targets);
        var a: e.render3d.Animator3D = .{ .clip = name };
        var t: f32 = 0;
        while (t <= clip.duration + 0.1) : (t += 0.1) {
            a.step(md, if (t == 0) 0.001 else 0.1, null);
            a.evaluate(md, &pal);
            for (pal) |rows| for (rows) |x| try testing.expect(std.math.isFinite(x));
            for (md.meshes) |mesh| {
                if (!mesh.skinned()) continue;
                for (mesh.vertices, mesh.skin_vertices, 0..) |v, s0, i| {
                    var p = Vec3{};
                    const sets = [2]e.render3d.model.SkinVertex{ s0, if (mesh.skin_vertices1.len != 0) mesh.skin_vertices1[i] else .{ .joints = @splat(0), .weights = @splat(0) } };
                    for (sets) |s| for (s.joints, s.weights) |j, wt| {
                        const w = @as(f32, @floatFromInt(wt)) / 255.0;
                        const r = pal[j];
                        p.x += w * (r[0] * v.pos[0] + r[1] * v.pos[1] + r[2] * v.pos[2] + r[3]);
                        p.y += w * (r[4] * v.pos[0] + r[5] * v.pos[1] + r[6] * v.pos[2] + r[7]);
                        p.z += w * (r[8] * v.pos[0] + r[9] * v.pos[1] + r[10] * v.pos[2] + r[11]);
                    };
                    try testing.expect(std.math.isFinite(p.x + p.y + p.z));
                    const eps = 1e-3;
                    try testing.expect(p.x >= md.anim_bounds.min.x - eps and p.x <= md.anim_bounds.max.x + eps);
                    try testing.expect(p.y >= md.anim_bounds.min.y - eps and p.y <= md.anim_bounds.max.y + eps);
                    try testing.expect(p.z >= md.anim_bounds.min.z - eps and p.z <= md.anim_bounds.max.z + eps);
                }
            }
        }
    }

    run(g, 60);
    try testing.expectEqualStrings(game_mod.human_talk_clip, g.world.get(e.render3d.Animator3D, g.human).?.currentName(md));
    var moved = false;
    for (g.world.get(e.render3d.MorphWeights, g.human).?.weights[0..targets]) |w| moved = moved or w > 0.05;
    try testing.expect(moved);
    key(g, .{ .k = .T, .down = true });
    run(g, 1);
    key(g, .{ .k = .T, .down = false });
    run(g, 30);
    try testing.expectEqualStrings(game_mod.human_idle_clip, g.world.get(e.render3d.Animator3D, g.human).?.currentName(md));
}
