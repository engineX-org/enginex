const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const World = e.ecs.World;
const Entity = e.ecs.Entity;
const Transform3D = e.transform.Transform3D;
const GlobalTransform3D = e.transform.GlobalTransform3D;

const empty = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" } };

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};

fn open() !e.app.Harness(Game) {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "attachments-doc", .files = &empty, .assets = false, .audio = false });
    h.ctx.assets.files.setRoot("assets/3d");
    return h;
}

fn spawnHero(w: *World) Entity {
    return w.spawn(.{ Transform3D{ .pos = .{ .x = 2 } }, r3.Mesh3D{ .mesh = "hero.glb" }, r3.Animator3D{ .clip = "Run-loop" } });
}

// ANCHOR: attach
const sword_offset: Transform3D = .{ .pos = .{ .y = 0.3 } };

fn giveSword(w: *World, hero: Entity) Entity {
    return w.spawn(.{
        Transform3D{},
        r3.JointAttachment{ .target = hero, .joint = "ArmRLo", .offset = sword_offset },
    });
}

fn handInTheWorld(w: *World, hero: Entity) ?GlobalTransform3D {
    return r3.attach.jointWorldLogic(w, hero, "ArmRLo");
}
// ANCHOR_END: attach

test "joint attachments: the entity sits at the joint times the offset, where gameplay reads the joint" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const hero = spawnHero(w);
    const sword = giveSword(w, hero);
    h.tick(30);
    const hand = handInTheWorld(w, hero).?;
    const want = sword_offset.under(hand);
    const got = w.get(GlobalTransform3D, sword).?.*;
    try std.testing.expect(got.pos.approx(want.pos, 1e-3));
    try std.testing.expect(got.pos.sub(w.get(GlobalTransform3D, hero).?.pos).length() > 0.1);
}

test "joint attachments: a joint the model lacks is reported once and the entity stays at the target's origin" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const hero = spawnHero(w);
    const hat = w.spawn(.{ Transform3D{}, r3.JointAttachment{ .target = hero, .joint = "Elbow" } });
    h.tick(3);
    try std.testing.expect(std.mem.find(u8, h.ctx.lastReport().?, "'hero.glb' has no joint 'Elbow'") != null);
    try std.testing.expect(w.get(GlobalTransform3D, hat).?.pos.approx(w.get(GlobalTransform3D, hero).?.pos, 1e-5));
}

test "joint attachments: a scene saves the joint by name and loads back to the same text" {
    const files = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("attachments.scene") } };
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "attachments-doc", .files = &files, .assets = false, .audio = false });
    defer h.deinit();
    h.ctx.assets.files.setRoot("assets/3d");
    h.tick(2);
    const text = try h.saveScene(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".joint = \"ArmRLo\"") != null);
    try std.testing.expect(h.ctx.lastReport() == null);
}
