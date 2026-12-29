//! Rotations in files, all through the public API (`load`, `save`) and the file text. Names start
//! with "scene:" so `zig build test-scene` runs them.
const ecs = @import("../ecs/ecs.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const profile = @import("../profile.zig");
const scene = @import("scene.zig");
const std = @import("std");
const steering = @import("../steering/steering.zig");
const transform = @import("../transform.zig");

const alloc = std.testing.allocator;
const Quat = m3.Quat;
const Vec3 = m3.Vec3;
const Transform2D = transform.Transform2D;
const Transform3D = transform.Transform3D;
const rad = std.math.degreesToRadians;

fn registry() scene.Registry {
    return scene.Registry.init(.{ Transform2D, Transform3D, steering.SteerGoal });
}

const Loaded = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    result: scene.LoadResult,

    fn open(text: [:0]const u8) !*Loaded {
        const l = try alloc.create(Loaded);
        errdefer alloc.destroy(l);
        l.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
        errdefer l.world.deinit();
        l.reg = registry();
        l.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &l.reg, .source = scene.Source.none, .keep_unknown = false });
        errdefer l.prefabs.deinit();
        var diag: scene.Diag = .{};
        l.result = scene.loadBytes(&l.world, &l.prefabs, "r.scene", text, .{ .diag = &diag }) catch |e| {
            log.err("{s}\n", .{diag.message()});
            return e;
        };
        return l;
    }

    fn close(l: *Loaded) void {
        l.result.deinit();
        l.prefabs.deinit();
        l.world.deinit();
        alloc.destroy(l);
    }

    fn entity(l: *Loaded, id: u32) ecs.Entity {
        return l.result.find(id).?;
    }

    fn saved(l: *Loaded) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        try scene.save(&l.world, &l.prefabs, &out.writer, .{});
        return out.toOwnedSlice();
    }
};

fn expectLoadError(text: [:0]const u8, wanted: []const u8) !void {
    const reg = registry();
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none, .keep_unknown = false });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    if (scene.loadBytes(&w, &prefabs, "r.scene", text, .{ .diag = &diag, .quiet = true })) |*ok| {
        var r = ok.*;
        r.deinit();
        return error.TestExpectedError;
    } else |err| try std.testing.expectEqual(error.InvalidScene, err);
    if (std.mem.find(u8, diag.message(), wanted) == null) {
        log.err("message was:\n{s}\nwanted: {s}\n", .{ diag.message(), wanted });
        return error.TestUnexpectedMessage;
    }
}

fn quatNear(want: Quat, got: Quat) !void {
    const same = want.approx(got, 1e-5);
    const flipped = want.approx(.{ .x = -got.x, .y = -got.y, .z = -got.z, .w = -got.w }, 1e-5);
    if (!same and !flipped) {
        log.err("wanted {any}, got {any}\n", .{ want, got });
        return error.TestUnexpectedResult;
    }
}

fn block(comptime id: u32, comptime component: []const u8) []const u8 {
    return std.fmt.comptimePrint("        .{{\n            .id = {d},\n            .components = .{{\n                {s},\n            }},\n        }},\n", .{ id, component });
}

fn file(comptime blocks: []const u8) [:0]const u8 {
    return ".{\n    .version = 1,\n    .entities = .{\n" ++ blocks ++ "    },\n}\n";
}

const rotations_text = file(block(1, ".Transform3D = .{ .rot_deg = .{ 0, 450, 0 } }") ++
    block(2, ".Transform3D = .{ .rot_deg = .{ 0, 270, 0 } }") ++
    block(3, ".Transform3D = .{ .rot_deg = .{ 0, -90, 0 } }") ++
    block(4, ".Transform3D = .{ .rot_deg = .{ -720, 45, 400 } }") ++
    block(5, ".Transform3D = .{ .rot_deg = .{ 90, 30, 40 } }") ++
    block(6, ".Transform3D = .{ .pos = .{ 1, 2, 3 }, .rot_deg = .{ 12.5, -33.25, 7 }, .scale = .{ 2, 2, 2 } }") ++
    block(7, ".Transform2D = .{ .rot_deg = 450 }") ++
    block(8, ".Transform2D = .{ .rot_deg = 270 }") ++
    block(9, ".Transform2D = .{ .rot_deg = -90 }") ++
    block(10, ".Transform2D = .{ .pos = .{ 5, 6 }, .rot_deg = 33.3333 }") ++
    block(11, ".SteerGoal = .{ .kind = .wander, .wander_turn_deg = 540 }"));

test "scene: a rotation in degrees loads to the quaternion and the angle it says" {
    const l = try Loaded.open(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform3D = .{ .rot_deg = .{ 30, 0, 0 } } } },
        \\    .{ .id = 2, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 135, 0 } } } },
        \\    .{ .id = 3, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 0, -60 } } } },
        \\    .{ .id = 4, .components = .{ .Transform3D = .{ .rot_deg = .{ 20, 50, 70 } } } },
        \\    .{ .id = 5, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 0, 0 } } } },
        \\    .{ .id = 6, .components = .{ .Transform2D = .{ .rot_deg = 90 } } },
        \\    .{ .id = 7, .components = .{ .Transform2D = .{ .rot_deg = -45 } } },
        \\} }
    );
    defer l.close();
    const w = &l.world;

    const x = Vec3.v(1, 0, 0);
    const y = Vec3.v(0, 1, 0);
    const forward = Vec3.forward;

    try quatNear(Quat.axisAngle(x, rad(@as(f32, 30))), w.get(Transform3D, l.entity(1)).?.rot);
    try quatNear(Quat.axisAngle(y, rad(@as(f32, 135))), w.get(Transform3D, l.entity(2)).?.rot);
    try quatNear(Quat.axisAngle(.{ .z = 1 }, rad(@as(f32, -60))), w.get(Transform3D, l.entity(3)).?.rot);
    try quatNear(.{}, w.get(Transform3D, l.entity(5)).?.rot);

    const roll = Quat.axisAngle(.{ .z = 1 }, rad(@as(f32, 70)));
    const pitch = Quat.axisAngle(x, rad(@as(f32, 20)));
    const yaw = Quat.axisAngle(y, rad(@as(f32, 50)));
    try quatNear(yaw.mul(pitch).mul(roll), w.get(Transform3D, l.entity(4)).?.rot);

    const yaw90 = Quat.axisAngle(y, rad(@as(f32, 90)));
    try std.testing.expect(yaw90.rotate(forward).approx(Vec3.v(-1, 0, 0), 1e-5));
    try std.testing.expect(Quat.axisAngle(x, rad(@as(f32, 90))).rotate(forward).approx(Vec3.v(0, 1, 0), 1e-5));
    try std.testing.expect(Quat.axisAngle(.{ .z = 1 }, rad(@as(f32, 90))).rotate(x).approx(Vec3.v(0, 1, 0), 1e-5));

    try std.testing.expectApproxEqAbs(std.math.pi / 2.0, w.get(Transform2D, l.entity(6)).?.rot, 1e-6);
    try std.testing.expectApproxEqAbs(-std.math.pi / 4.0, w.get(Transform2D, l.entity(7)).?.rot, 1e-6);
}

test "scene: the angles the Euler convention names match the engine's axes" {
    const l = try Loaded.open(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 90, 0 } } } },
        \\    .{ .id = 2, .components = .{ .Transform3D = .{ .rot_deg = .{ 90, 0, 0 } } } },
        \\    .{ .id = 3, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 0, 90 } } } },
        \\    .{ .id = 4, .components = .{ .Transform3D = .{ .rot_deg = .{ 90, 90, 0 } } } },
        \\} }
    );
    defer l.close();
    const w = &l.world;
    const turn = w.get(Transform3D, l.entity(1)).?.rot;
    try std.testing.expect(turn.rotate(Vec3.forward).approx(Vec3.v(-1, 0, 0), 1e-5));
    const up = w.get(Transform3D, l.entity(2)).?.rot;
    try std.testing.expect(up.rotate(Vec3.forward).approx(Vec3.v(0, 1, 0), 1e-5));
    const bank = w.get(Transform3D, l.entity(3)).?.rot;
    try std.testing.expect(bank.rotate(Vec3.v(1, 0, 0)).approx(Vec3.v(0, 1, 0), 1e-5));
    const both = w.get(Transform3D, l.entity(4)).?.rot;
    try std.testing.expect(both.rotate(Vec3.forward).approx(Vec3.v(0, 1, 0), 1e-5));
    try std.testing.expect(both.rotate(Vec3.v(1, 0, 0)).approx(Vec3.v(0, 0, -1), 1e-5));
}

test "scene: load then save writes the same text, angles as written" {
    const l = try Loaded.open(rotations_text);
    defer l.close();
    const text = try l.saved();
    defer alloc.free(text);
    try std.testing.expectEqualStrings(rotations_text, text);

    const again = try l.saved();
    defer alloc.free(again);
    try std.testing.expectEqualStrings(text, again);

    const w = &l.world;
    try quatNear(Quat.fromEuler(0, rad(@as(f32, 450)), 0), w.get(Transform3D, l.entity(1)).?.rot);
    try quatNear(Quat.axisAngle(.{ .y = 1 }, rad(@as(f32, 270))), w.get(Transform3D, l.entity(2)).?.rot);
    try std.testing.expectApproxEqAbs(rad(@as(f32, 450)), w.get(Transform2D, l.entity(7)).?.rot, 1e-5);
    try std.testing.expectApproxEqAbs(rad(@as(f32, 540)), w.get(steering.SteerGoal, l.entity(11)).?.wander_turn, 1e-5);
}

test "scene: a saved scene loads to the same rotations" {
    const l = try Loaded.open(rotations_text);
    defer l.close();
    const text = try l.saved();
    defer alloc.free(text);
    const z = try scene.dupeZ(alloc, text);
    defer alloc.free(z);
    const l2 = try Loaded.open(z);
    defer l2.close();
    for ([_]u32{ 1, 2, 3, 4, 5, 6 }) |id| {
        const a = l.world.get(Transform3D, l.entity(id)).?;
        const b = l2.world.get(Transform3D, l2.entity(id)).?;
        try std.testing.expectEqual(a.rot, b.rot);
    }
    for ([_]u32{ 7, 8, 9, 10 }) |id| {
        try std.testing.expectEqual(l.world.get(Transform2D, l.entity(id)).?.rot, l2.world.get(Transform2D, l2.entity(id)).?.rot);
    }
}

test "scene: code that turned an entity makes the save write the new angles, the others keep theirs" {
    const l = try Loaded.open(rotations_text);
    defer l.close();
    const w = &l.world;
    w.get(Transform3D, l.entity(1)).?.rot = Quat.fromEuler(rad(@as(f32, 10)), rad(@as(f32, 20)), rad(@as(f32, 30)));
    w.get(Transform2D, l.entity(8)).?.rot = rad(@as(f32, 15));

    const text = try l.saved();
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, block(1, ".Transform3D = .{ .rot_deg = .{ 10, 20, 30 } }")) != null);
    try std.testing.expect(std.mem.find(u8, text, block(8, ".Transform2D = .{ .rot_deg = 15 }")) != null);
    try std.testing.expect(std.mem.find(u8, text, ".rot_deg = .{ 0, 270, 0 }") != null);
    try std.testing.expect(std.mem.find(u8, text, ".rot_deg = 450") != null);
    try std.testing.expect(std.mem.find(u8, text, ".rot_deg = .{ 90, 30, 40 }") != null);
}

test "scene: a rotation with no angle at all is not written" {
    const l = try Loaded.open(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform3D = .{ .pos = .{ 1, 2, 3 } }, .Transform2D = .{ .rot_deg = 0 } } },
        \\} }
    );
    defer l.close();
    const text = try l.saved();
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, "rot") == null);
}

test "scene: an old rotation form is an error that names the field and the one to write" {
    try expectLoadError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform3D = .{ .rot = .{ 0, 0.7071068, 0, 0.7071068 } } } },
        \\} }
    , "unknown field .rot of Transform3D: angles are written in degrees, as .rot_deg = .{ pitch, yaw, roll }");
    try expectLoadError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform2D = .{ .rot = 1.5707964 } } },
        \\} }
    , "unknown field .rot of Transform2D: angles are written in degrees, as .rot_deg = <degrees>");
    try expectLoadError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .SteerGoal = .{ .wander_turn = 2 } } },
        \\} }
    , "unknown field .wander_turn of SteerGoal: angles are written in degrees, as .wander_turn_deg");
    try expectLoadError(
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 90, 0, 1 } } } },
        \\} }
    , "3 numbers");
}

test "scene: a prefab and its instances keep the angles they were written with" {
    const reg = registry();
    const prefab_text =
        \\.{ .version = 1, .components = .{ .Transform3D = .{ .rot_deg = .{ 0, 450, 0 } } } }
    ;
    const files = [_]scene.EmbeddedFile{.{ .path = "prefabs/turned.scene", .bytes = prefab_text }};
    const S = struct {
        const src: scene.EmbeddedSource = .{ .files = &files };
    };
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = S.src.source(), .keep_unknown = false });
    defer prefabs.deinit();
    const text: [:0]const u8 =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .prefab = "prefabs/turned.scene" },
        \\    .{ .id = 2, .prefab = "prefabs/turned.scene", .components = .{ .Transform3D = .{ .rot_deg = .{ 0, -270, 0 } } } },
        \\    .{ .id = 3, .prefab = "prefabs/turned.scene", .components = .{ .Transform3D = .{ .pos = .{ 1, 0, 0 } } } },
        \\} }
    ;
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&w, &prefabs, "r.scene", text, .{ .diag = &diag });
    defer loaded.deinit();
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.written(), "rot_deg"));
    try std.testing.expect(std.mem.find(u8, out.written(), ".rot_deg = .{ 0, -270, 0 }") != null);
    try quatNear(Quat.axisAngle(.{ .y = 1 }, rad(@as(f32, 90))), w.get(Transform3D, loaded.find(1).?).?.rot);
    try quatNear(Quat.axisAngle(.{ .y = 1 }, rad(@as(f32, 90))), w.get(Transform3D, loaded.find(2).?).?.rot);
}

test "scene: a camera rig written in degrees loads its yaw and pitch in radians and saves them as written" {
    if (!profile.has3d) return error.SkipZigTest;
    const camera3d = @import("../camera3d.zig");
    var reg = scene.Registry.init(.{ Transform3D, camera3d.ThirdPersonOrbit, camera3d.FirstPerson });
    var w = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer w.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none, .keep_unknown = false });
    defer prefabs.deinit();
    const text = file(block(1, ".ThirdPersonOrbit = .{ .yaw_deg = 450, .pitch_deg = 15 }") ++ block(2, ".FirstPerson = .{ .yaw_deg = -90 }"));
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&w, &prefabs, "r.scene", text, .{ .diag = &diag });
    defer loaded.deinit();
    const o = w.get(camera3d.ThirdPersonOrbit, loaded.find(1).?).?;
    try std.testing.expectApproxEqAbs(rad(@as(f32, 450)), o.yaw, 1e-5);
    try std.testing.expectApproxEqAbs(rad(@as(f32, 15)), o.pitch, 1e-6);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try scene.save(&w, &prefabs, &out.writer, .{});
    try std.testing.expectEqualStrings(text, out.written());
}
