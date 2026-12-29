const e = @import("enginex");
const std = @import("std");

const scene = e.scene;
const m = e.math;
const Entity = e.ecs.Entity;
const Transform3D = e.transform.Transform3D;
const gpa = std.testing.allocator;

const sample_text = @embedFile("project/scenes/sample.scene");
const hall_text = @embedFile("project/scenes/hall.scene");

// ANCHOR: kinds
const Mode = enum { calm, alert };
const Shape = union(enum) { none, box: m.Vec2, circle: f32 };
const Patrol = struct { from: m.Vec2 = .{}, to: m.Vec2 = .{} };

pub const Sample = struct {
    on: bool = false,
    count: u8 = 3,
    ratio: f32 = 0.5,
    mode: Mode = .calm,
    at: m.Vec2 = .{},
    tint: m.Color = .white,
    shade: m.Color = .white,
    area: m.Rect = .{},
    steps: [3]u8 = .{ 1, 2, 3 },
    tags: []const []const u8 = &.{},
    limit: ?f32 = null,
    label: []const u8 = "",
    shape: Shape = .none,
    patrol: Patrol = .{},
    target: Entity = Entity.null_entity,
};
// ANCHOR_END: kinds

fn registry() scene.Registry {
    return scene.Registry.init(scene.gameComponents(.{Sample}));
}

fn firstMessage(text: [:0]const u8, buf: *scene.Diag) ![]const u8 {
    const reg = registry();
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var loaded = scene.loadBytes(&world, &prefabs, "scenes/x.scene", text, .{ .diag = buf, .quiet = true }) catch return buf.message();
    defer loaded.deinit();
    if (loaded.problems.len == 0) return error.TestExpectedError;
    buf.print("{s}", .{loaded.problems[0]});
    return buf.message();
}

test "scene format: every field kind loads and saves as written" {
    const reg = registry();
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&world, &prefabs, "scenes/sample.scene", sample_text, .{});
    defer loaded.deinit();

    const s = world.get(Sample, loaded.find(1).?).?;
    try std.testing.expectEqual(loaded.find(2).?, s.target);
    try std.testing.expectEqual(@as(f32, 0x6e) / 255.0, s.tint.r);
    try std.testing.expectEqual(@as(f32, 0.5), s.shade.a);
    try std.testing.expectEqual(@as(f32, 64), s.area.size.x);
    try std.testing.expectEqual(@as(f32, 12), s.shape.circle);
    try std.testing.expectEqual(@as(usize, 2), s.tags.len);
    try std.testing.expectEqual(Entity.null_entity, world.get(Sample, loaded.find(2).?).?.target);

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try scene.save(&world, &prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(sample_text, out.written());
}

test "scene format: rotations are degrees and load as written" {
    const reg = registry();
    var world = try e.ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var loaded = try scene.loadBytes(&world, &prefabs, "scenes/hall.scene", hall_text, .{});
    defer loaded.deinit();

    const t = world.get(Transform3D, loaded.find(1).?).?;
    const want = e.math3d.Quat.fromEuler(std.math.degreesToRadians(-10.0), std.math.degreesToRadians(450.0), 0);
    try std.testing.expect(t.rot.approx(want, 1e-5));

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try scene.save(&world, &prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(hall_text, out.written());
}

test "scene format: errors name the file, the line and the column" {
    const cases = [_]struct { text: [:0]const u8, want: []const u8 }{
        .{
            .text = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform3D = .{ .rot = .{ 0, 0, 0, 1 } } } } } }",
            .want = "scenes/x.scene:1:81: error: unknown field .rot of Transform3D: angles are written in degrees, as .rot_deg = .{ pitch, yaw, roll }",
        },
        .{
            .text = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Sample = .{ .target = 7 } } } } }",
            .want = "scenes/x.scene:1:85: error: entity reference 7 does not name any entity of this scene",
        },
        .{
            .text = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Sampel = .{} } } } }",
            .want = "scenes/x.scene:1:63: error: unknown component .Sampel; did you mean .Sample?",
        },
        .{
            .text = ".{ .version = 2, .entities = .{} }",
            .want = "scenes/x.scene:1:15: error: unsupported version 2 (this build reads 1)",
        },
        .{
            .text = ".{ .version = 1, .entities = .{ .{ .id = 1 }, .{ .id = 1 } } }",
            .want = "scenes/x.scene:1:47: error: duplicate entity id 1",
        },
    };
    for (cases) |c| {
        var diag: scene.Diag = .{};
        try std.testing.expectEqualStrings(c.want, try firstMessage(c.text, &diag));
    }
}

test "scene format: fileKind tells a scene from a prefab" {
    try std.testing.expectEqual(scene.FileKind.scene, scene.fileKind(gpa, sample_text));
    try std.testing.expectEqual(scene.FileKind.prefab, scene.fileKind(gpa, @embedFile("project/prefabs/lantern.scene")));
    try std.testing.expectEqual(scene.FileKind.prefab, scene.fileKind(gpa, @embedFile("project/prefabs/rebel.scene")));
}
