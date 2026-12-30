const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const humanoid = e.anim.humanoid;
const World = e.ecs.World;
const Entity = e.ecs.Entity;

const empty = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" } };

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

// ANCHOR: retarget
fn spawnHuman(w: *World) Entity {
    return w.spawn(.{
        e.transform.Transform3D{},
        r3.Mesh3D{ .mesh = "human.glb" },
        r3.Animator3D{ .libraries = &.{"character_clips.glb"}, .clip = "Walk_Loop" },
    });
}
// ANCHOR_END: retarget

test "retargeting: a library of another humanoid rig is baked for the model and plays by name" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "retargeting-doc", .files = &empty, .assets = false, .audio = false });
    defer h.deinit();
    h.ctx.assets.files.setRoot("examples/anim3d/assets");
    const w = h.ctx.world;
    const human = spawnHuman(w);
    h.tick(2);
    const md = &e.Assets.of(w).?.models.get(w.get(r3.Mesh3D, human).?.rt.asset).model;
    try std.testing.expectEqualStrings("Walk_Loop", w.get(r3.Animator3D, human).?.currentName(md));
    try std.testing.expectEqual(@as(u32, 1), h.ctx.assets.clips.stats.retargets);
    try std.testing.expectEqual(@as(usize, 56), humanoid.Role.all.len);
}

test "retargeting: a bone map file reads as roles, joint names and the retarget options" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: [240]u8 = undefined;
    var len: usize = 0;
    const file = try humanoid.parse(arena.allocator(), "retargeting.bonemap", @embedFile("retargeting.bonemap"), &diag, &len);
    try std.testing.expect(file.guess);
    try std.testing.expectEqual(humanoid.Retarget.auto, file.retarget);
    try std.testing.expectEqual(humanoid.Role.upper_arm_l, file.map[1].role);
    try std.testing.expectEqualStrings("upperarm01.L", file.map[1].joint);
    try std.testing.expectEqualStrings("", file.map[2].joint);
    try std.testing.expectEqual(humanoid.Role.jaw, file.keep_translation[0]);
    try std.testing.expectEqual(@as(?f32, null), file.hips_scale);

    const names = [_][]const u8{ "root", "upperarm01.L", "jaw" };
    const parents = [_]i16{ -1, 0, 0 };
    const res = humanoid.resolve(&names, &parents, file);
    try std.testing.expectEqual(@as(?usize, 0), res.map.joint(.hips));
    try std.testing.expectEqual(@as(?usize, 1), res.map.joint(.upper_arm_l));
    try std.testing.expectEqual(@as(?usize, null), res.map.joint(.jaw));
}
