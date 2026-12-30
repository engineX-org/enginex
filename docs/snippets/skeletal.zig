const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const World = e.ecs.World;
const Entity = e.ecs.Entity;

const empty = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" } };

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

fn open() !e.app.Harness(Game) {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "skeletal-doc", .files = &empty, .assets = false, .audio = false });
    h.ctx.assets.files.setRoot("assets/3d");
    return h;
}

// ANCHOR: spawn
fn spawnHero(w: *World) Entity {
    return w.spawn(.{
        e.transform.Transform3D{},
        r3.Mesh3D{ .mesh = "hero.glb" },
        r3.Animator3D{ .clip = "Idle-loop" },
    });
}
// ANCHOR_END: spawn

// ANCHOR: play
fn attack(w: *World, hero: Entity) void {
    w.get(r3.Animator3D, hero).?.playOnce("Attack1", 0.1);
}

fn run(w: *World, hero: Entity) void {
    w.get(r3.Animator3D, hero).?.play("Run-loop", 0.2);
}
// ANCHOR_END: play

// ANCHOR: palette
fn jointCount(w: *World, hero: Entity) usize {
    const palette = r3.anim.FramePalettes.of(w).current(w.get(r3.Animator3D, hero).?) orelse return 0;
    return palette.len;
}
// ANCHOR_END: palette

fn modelOf(w: *World, ent: Entity) *const r3.model.Model {
    return &e.Assets.of(w).?.models.get(w.get(r3.Mesh3D, ent).?.rt.asset).model;
}

fn clipName(w: *World, ent: Entity) []const u8 {
    return w.get(r3.Animator3D, ent).?.currentName(modelOf(w, ent));
}

test "skeletal animation: an animator plays its first clip, crossfades to a loop and plays a one-shot to its end" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const hero = spawnHero(w);
    h.tick(2);
    try std.testing.expectEqualStrings("Idle-loop", clipName(w, hero));
    try std.testing.expectEqual(@as(usize, 45), jointCount(w, hero));

    run(w, hero);
    h.tick(2);
    try std.testing.expectEqualStrings("Run-loop", clipName(w, hero));
    try std.testing.expect(w.get(r3.Animator3D, hero).?.cur.loop);

    attack(w, hero);
    h.tick(1);
    try std.testing.expectEqualStrings("Attack1", clipName(w, hero));
    try std.testing.expect(!w.get(r3.Animator3D, hero).?.finished());
    h.tick(600);
    try std.testing.expect(w.get(r3.Animator3D, hero).?.finished());
    try std.testing.expectEqualStrings("Attack1", clipName(w, hero));
}

test "skeletal animation: a skin has at most 256 joints, a skinned file 1024 nodes and a vertex 8 influences" {
    try std.testing.expectEqual(@as(usize, 256), r3.anim.max_joints);
    try std.testing.expectEqual(@as(usize, 1024), r3.anim.max_nodes);
    try std.testing.expectEqual(@as(u8, 8), r3.model.max_influences);
}
