const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const World = e.ecs.World;
const Entity = e.ecs.Entity;
const Transform3D = e.transform.Transform3D;
const GlobalTransform3D = e.transform.GlobalTransform3D;
const Vec3 = e.math3d.Vec3;

const L = e.physics3d.Layers(enum { world, body });

const empty = [_]e.scene.EmbeddedFile{.{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" }};

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        r3.ik.install(ctx.world, L.mask(&.{.world}));
    }
};

fn open() !e.app.Harness(Game) {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "ik-doc", .scene = "scenes/main.scene", .files = &empty, .assets = false, .audio = false });
    h.ctx.assets.files.setRoot("examples/anim3d/assets");
    return h;
}

fn spawnCharacter(w: *World, x: f32) Entity {
    return w.spawn(.{
        Transform3D{ .pos = .{ .x = x } },
        r3.Mesh3D{ .mesh = "character.glb" },
        r3.Animator3D{ .libraries = &.{"character_clips.glb"}, .clip = "Idle_Loop" },
    });
}

// ANCHOR: rig
fn addRig(w: *World, o: struct { hero: Entity, camera: Entity, rail: Entity, constraints: *[4]r3.ik.Constraint }) void {
    o.constraints.* = .{
        .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l" },
        .{ .kind = .foot, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r" },
        .{ .kind = .look_at, .joints = &.{ "spine_03", "neck_01", "Head" }, .target = o.camera, .max_angle_deg = 70, .smooth = 0.15 },
        .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .target = o.rail, .target_pos = .{ .y = 0.1 }, .match_rotation = true },
    };
    w.add(o.hero, r3.IkRig{ .hips = "pelvis", .constraints = o.constraints });
}

fn halfIk(w: *World, hero: Entity) void {
    w.get(r3.IkRig, hero).?.weight = 0.5;
}
// ANCHOR_END: rig

fn handOf(w: *World, character: Entity) Entity {
    return w.spawn(.{ Transform3D{}, r3.JointAttachment{ .target = character, .joint = "hand_r" } });
}

fn posOf(w: *World, ent: Entity) Vec3 {
    return w.get(GlobalTransform3D, ent).?.pos;
}

test "inverse kinematics: the hand reaches the rail and an attachment on it follows the solved pose" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const plain = spawnCharacter(w, 5);
    const plain_hand = handOf(w, plain);
    h.tick(5);
    const rest = posOf(w, plain_hand).sub(Vec3.v(5, 0, 0));
    const rail = w.spawn(.{Transform3D{ .pos = rest.add(Vec3.v(0.1, -0.05, 0.12)) }});
    const camera = w.spawn(.{Transform3D{ .pos = .{ .y = 1.6, .z = 4 } }});
    const hero = spawnCharacter(w, 0);
    var constraints: [4]r3.ik.Constraint = undefined;
    addRig(w, .{ .hero = hero, .camera = camera, .rail = rail, .constraints = &constraints });
    const hand = handOf(w, hero);
    h.tick(30);
    const goal = posOf(w, rail).add(Vec3.v(0, 0.1, 0));
    try std.testing.expect(posOf(w, hand).sub(goal).length() < 0.01);
    try std.testing.expect(posOf(w, plain_hand).sub(Vec3.v(5, 0, 0)).sub(goal).length() > 0.05);
}

test "inverse kinematics: a weight of 0 leaves the pose of the clip" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const plain = spawnCharacter(w, 0);
    const rail = w.spawn(.{Transform3D{ .pos = .{ .x = 0.4, .y = 1.2, .z = 0.3 } }});
    const hero = spawnCharacter(w, 0);
    var constraints: [4]r3.ik.Constraint = undefined;
    addRig(w, .{ .hero = hero, .camera = Entity.null_entity, .rail = rail, .constraints = &constraints });
    halfIk(w, hero);
    h.tick(10);
    const palettes = r3.anim.FramePalettes.of(w);
    const differs = !std.mem.eql(u8, std.mem.sliceAsBytes(palettes.current(w.get(r3.Animator3D, hero).?).?), std.mem.sliceAsBytes(palettes.current(w.get(r3.Animator3D, plain).?).?));
    try std.testing.expect(differs);
    w.get(r3.IkRig, hero).?.weight = 0;
    h.tick(1);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(palettes.current(w.get(r3.Animator3D, plain).?).?), std.mem.sliceAsBytes(palettes.current(w.get(r3.Animator3D, hero).?).?));
}
