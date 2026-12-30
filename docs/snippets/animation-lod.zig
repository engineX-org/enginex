const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const lod = e.render3d.anim_lod;
const World = e.ecs.World;
const Entity = e.ecs.Entity;

const empty = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" } };

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

fn open() !e.app.Harness(Game) {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "animation-lod-doc", .files = &empty, .assets = false, .audio = false });
    h.ctx.assets.files.setRoot("assets/3d");
    return h;
}

fn spawnHero(w: *World, x: f32) Entity {
    return w.spawn(.{ e.transform.Transform3D{ .pos = .{ .x = x } }, r3.Mesh3D{ .mesh = "hero.glb" }, r3.Animator3D{ .clip = "Idle-loop" } });
}

// ANCHOR: settings
fn crowdSettings(w: *World, player: Entity, boss: Entity) void {
    lod.Settings.of(w).* = .{ .budget = 400 };
    w.get(r3.Animator3D, player).?.lod_pin = true;
    w.get(r3.Animator3D, boss).?.lod_bias = 2;
}

fn fullEvaluation(w: *World) void {
    lod.Settings.of(w).* = lod.off;
}
// ANCHOR_END: settings

test "animation level of detail: rate, shared poses and hidden skipping are on by default and the budget is off" {
    const s: lod.Settings = .{};
    try std.testing.expect(s.rate_lod and s.interpolate and s.share_poses and s.skip_hidden);
    try std.testing.expectEqual(@as(u32, 0), s.budget);
    try std.testing.expectEqual(@as(f32, 0.30), s.half_below);
    try std.testing.expectEqual(@as(f32, 0.12), s.quarter_below);
    try std.testing.expectEqual(@as(f32, 0.05), s.eighth_below);
    try std.testing.expectEqual(@as(f32, 0.15), s.hysteresis);
    try std.testing.expectEqual(@as(u8, 4), s.base_rate);
    try std.testing.expectEqual(@as(f32, 3), s.catch_up);
    try std.testing.expectEqual(@as(u32, 16), s.max_defer);
    try std.testing.expect(!lod.off.active());
}

test "animation level of detail: entities in the same state of the same model share one evaluation" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const player = spawnHero(w, 0);
    const boss = spawnHero(w, 2);
    var crowd: [6]Entity = undefined;
    for (&crowd, 0..) |*c, i| c.* = spawnHero(w, @floatFromInt(4 + i));
    crowdSettings(w, player, boss);
    lod.Settings.of(w).skip_hidden = false;
    h.tick(3);
    const stats = lod.State.of(w).stats;
    try std.testing.expectEqual(@as(u32, 8), stats.animated);
    try std.testing.expect(stats.shared > 0);
    try std.testing.expect(stats.evaluated < 8);
    const a = r3.anim.FramePalettes.of(w).current(w.get(r3.Animator3D, crowd[0]).?).?;
    const b = r3.anim.FramePalettes.of(w).current(w.get(r3.Animator3D, crowd[5]).?).?;
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));

    fullEvaluation(w);
    h.tick(1);
    try std.testing.expect(!lod.Settings.of(w).active());
}
