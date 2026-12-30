const e = @import("enginex");
const std = @import("std");

const r3 = e.render3d;
const World = e.ecs.World;
const Entity = e.ecs.Entity;

const empty = [_]e.scene.EmbeddedFile{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = ".{ .version = 1, .entities = .{} }" } };

pub const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    }
};

fn open() !e.app.Harness(Game) {
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "morph-doc", .files = &empty, .assets = false, .audio = false });
    h.ctx.assets.files.setRoot("assets/3d");
    return h;
}

fn spawnFace(w: *World) Entity {
    return w.spawn(.{ e.transform.Transform3D{}, r3.Mesh3D{ .mesh = "checks/AnimatedMorphCube.glb" } });
}

// ANCHOR: weights
fn morph(w: *World, face: Entity) !void {
    w.add(face, r3.MorphWeights{});
    w.get(r3.MorphWeights, face).?.weights[0] = 0.5;
    var cmd = w.commands();
    try w.resource(e.anim.Anim).?.tween(.{ .cmd = &cmd, .target = face, .path = "MorphWeights.weights.1", .to = .of(1.0), .seconds = 0.3 });
}
// ANCHOR_END: weights

fn weights(w: *World, face: Entity) *const [r3.morph.max_weights]f32 {
    return &w.get(r3.MorphWeights, face).?.weights;
}

test "morph targets: a weight set by hand stays and a tween moves another to its end" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const face = spawnFace(w);
    h.tick(1);
    try morph(w, face);
    h.tick(30);
    try std.testing.expectEqual(@as(f32, 0.5), weights(w, face)[0]);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), weights(w, face)[1], 1e-5);
    try std.testing.expectEqual(@as(usize, 64), r3.morph.max_weights);
}

test "morph targets: the weights channel of a clip drives the weights while the animator plays it" {
    var h = try open();
    defer h.deinit();
    const w = h.ctx.world;
    const face = w.spawn(.{ e.transform.Transform3D{}, r3.Mesh3D{ .mesh = "checks/AnimatedMorphCube.glb" }, r3.MorphWeights{}, r3.Animator3D{ .clip = "Square" } });
    var seen: [2]bool = .{ false, false };
    for (0..240) |_| {
        h.tick(1);
        for (weights(w, face)[0..2], &seen) |x, *s| if (x > 0.1) {
            s.* = true;
        };
    }
    try std.testing.expect(seen[0] and seen[1]);
}
