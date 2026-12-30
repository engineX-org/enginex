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

// ANCHOR: library
fn spawnCharacter(w: *World) Entity {
    return w.spawn(.{
        e.transform.Transform3D{},
        r3.Mesh3D{ .mesh = "character.glb" },
        r3.Animator3D{ .libraries = &.{"character_clips.glb"}, .clip = "Idle_Loop" },
    });
}

fn jumpStart(w: *World, character: Entity) void {
    w.get(r3.Animator3D, character).?.playOnce("Jump_Start", 0.1);
}
// ANCHOR_END: library

fn clipName(w: *World, ent: Entity) []const u8 {
    const md = &e.Assets.of(w).?.models.get(w.get(r3.Mesh3D, ent).?.rt.asset).model;
    return w.get(r3.Animator3D, ent).?.currentName(md);
}

test "clip libraries: a model without clips plays the clips of a library with the same skeleton" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "clip-libraries-doc", .files = &empty, .assets = false, .audio = false });
    defer h.deinit();
    h.ctx.assets.files.setRoot("examples/anim3d/assets");
    const w = h.ctx.world;
    const one = spawnCharacter(w);
    const two = spawnCharacter(w);
    h.tick(2);
    try std.testing.expectEqualStrings("Idle_Loop", clipName(w, one));
    jumpStart(w, one);
    h.tick(1);
    try std.testing.expectEqualStrings("Jump_Start", clipName(w, one));
    try std.testing.expectEqualStrings("Idle_Loop", clipName(w, two));
    try std.testing.expectEqual(@as(u32, 1), h.ctx.assets.clips.stats.bakes);
}

test "clip libraries: a scene names the library files of an animator" {
    const files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("clip-libraries.scene") } };
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "clip-libraries-doc", .files = &files, .assets = false, .audio = false });
    defer h.deinit();
    h.ctx.assets.files.setRoot("examples/anim3d/assets");
    h.tick(2);
    var q = h.ctx.world.query(.{r3.Animator3D}).chunks();
    const character = q.next().?.entities()[0];
    try std.testing.expectEqualStrings("Walk_Loop", clipName(h.ctx.world, character));
}
