const anim = @import("anim.zig");
const Assets = @import("../Assets.zig");
const assets = @import("assets.zig");
const cam3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const render = @import("render.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const testing = std.testing;
const alloc = testing.allocator;

const Rig = struct {
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn open(r: *Rig, root: []const u8) !void {
        r.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = alloc });
        r.loaded.files.setRoot(root);
        r.link = .{ .gpa = alloc, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = alloc, .threads = 2, .link = &r.link });
        tr.install3D(&r.w);
        cam3d.install(&r.w);
        render.install(&r.w);
        _ = r.w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    }

    fn deinit(r: *Rig) void {
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
    }

    fn frame(r: *Rig) void {
        r.w.update(1.0 / 60.0);
        render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
    }
};

fn triangleGltf(buf: []u8, size: f32) ![]const u8 {
    var bin: [44]u8 = @splat(0);
    const pos = [9]f32{ -size, 0, 0, size, 0, 0, 0, size, 0 };
    @memcpy(bin[0..36], std.mem.sliceAsBytes(&pos));
    @memcpy(bin[36..42], std.mem.sliceAsBytes(&[3]u16{ 0, 1, 2 }));
    var b64: [64]u8 = undefined;
    const enc = std.base64.standard.Encoder.encode(&b64, &bin);
    return std.mem.print(buf,
        \\{{"asset":{{"version":"2.0"}},"scene":0,"scenes":[{{"nodes":[0]}}],"nodes":[{{"mesh":0}}],
        \\"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"indices":1}}]}}],
        \\"buffers":[{{"byteLength":44,"uri":"data:application/octet-stream;base64,{s}"}}],
        \\"bufferViews":[{{"buffer":0,"byteOffset":0,"byteLength":36}},{{"buffer":0,"byteOffset":36,"byteLength":6}}],
        \\"accessors":[{{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[{d},0,0],"max":[{d},{d},0]}},
        \\{{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}}]}}
    , .{ enc, -size, size, size });
}

test "render3d: model loading: 60 models from 60 files load in one world and all draw headless, with no error logged" {
    var s = try test_scratch.Scratch.init();
    defer s.deinit();
    const n = 60;
    for (0..n) |i| {
        var name: [32]u8 = undefined;
        var text: [1024]u8 = undefined;
        try s.write(try std.mem.print(&name, "m{d}.gltf", .{i}), try triangleGltf(&text, 0.1 + 0.01 * @as(f32, @floatFromInt(i))));
    }
    var r: Rig = undefined;
    try r.open(s.path());
    defer r.deinit();
    var names: [n][16]u8 = undefined;
    var ents: [n]ecs.Entity = undefined;
    for (&names, &ents, 0..) |*nm, *en, i| {
        const path = try std.mem.print(nm, "m{d}.gltf", .{i});
        const x: f32 = @floatFromInt(i % 10);
        const y: f32 = @floatFromInt(i / 10);
        en.* = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(x - 4.5, y - 3, -12) }, comps.Mesh3D{ .mesh = path } });
    }
    log.expectErr(.{});
    r.frame();
    r.frame();
    try testing.expect(!log.endExpectedErr());
    for (ents, 0..) |en, i| {
        const h = r.w.get(comps.Mesh3D, en).?.rt.asset;
        try testing.expect(r.loaded.models.alive(h));
        for (ents[0..i]) |other| try testing.expect(r.w.get(comps.Mesh3D, other).?.rt.asset != h);
    }
    try testing.expectEqual(@as(u32, n), r.gx.r3d.stats.visible);
}

test "render3d: model loading: a scene that lists two child nodes gives the instances of the file that lists only their top ancestor, and drops the mesh no node uses" {
    var r: Rig = undefined;
    try r.open("assets/3d/checks");
    defer r.deinit();
    const models = &r.loaded.models;
    const fixed = models.get(try models.load(null, "scene_child_fixed.gltf")).model;
    const listed = models.get(try models.load(null, "scene_child.gltf")).model;
    try testing.expectEqual(@as(usize, 3), fixed.instances.len);
    try testing.expectEqual(@as(usize, 3), fixed.meshes.len);
    try testing.expectEqual(fixed.meshes.len, listed.meshes.len);
    try testing.expectEqual(fixed.instances.len, listed.instances.len);
    for (fixed.instances, listed.instances) |a, b| {
        try testing.expectEqual(a.mesh, b.mesh);
        try testing.expectEqual(a.node, b.node);
        try testing.expect(a.offset.approx(b.offset, 1e-6));
    }
    try testing.expect(fixed.bounds.min.approx(listed.bounds.min, 1e-6) and fixed.bounds.max.approx(listed.bounds.max, 1e-6));
}

test "render3d: model loading: a missing model named by 300 entities logs one line, and a later load returns NotFound without another" {
    var r: Rig = undefined;
    try r.open("assets/3d/checks");
    defer r.deinit();
    for (0..300) |i| {
        const x: f32 = @floatFromInt(i % 20);
        _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(x, 0, -10) }, comps.Mesh3D{ .mesh = "missing.glb" } });
    }
    log.expectErr(.{ .contains = "missing.glb" });
    for (0..4) |_| r.frame();
    _ = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "missing.glb" } });
    r.frame();
    try testing.expectError(error.NotFound, r.loaded.models.load(null, "missing.glb"));
    try testing.expect(log.endExpectedErr());
    try testing.expectEqual(@as(u32, 1), log.expectedErrCount());
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);
}

test "render3d: model loading: a Mesh3D whose file was missing draws once the file is written and Assets.forget names it" {
    var s = try test_scratch.Scratch.init();
    defer s.deinit();
    var r: Rig = undefined;
    try r.open(s.path());
    defer r.deinit();
    const ent = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -5) }, comps.Mesh3D{ .mesh = "late.gltf" } });
    log.expectErr(.{ .contains = "late.gltf" });
    r.frame();
    r.frame();
    try testing.expect(log.endExpectedErr());
    try testing.expect(r.w.get(comps.Mesh3D, ent).?.rt.failed);
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);
    var text: [1024]u8 = undefined;
    try s.write("late.gltf", try triangleGltf(&text, 0.5));
    r.frame();
    try testing.expectEqual(@as(u32, 0), r.gx.r3d.stats.visible);
    r.loaded.forget("late.gltf");
    r.frame();
    try testing.expect(r.loaded.models.alive(r.w.get(comps.Mesh3D, ent).?.rt.asset));
    try testing.expectEqual(@as(u32, 1), r.gx.r3d.stats.visible);
}

fn expectNear(want: Vec3, got: Vec3, size: f32) !void {
    if (want.approx(got, 0.01 * size)) return;
    std.log.err("corner {any}, wanted {any} within 1% of {d}", .{ got, want, size });
    return error.TestUnexpectedResult;
}

test "render3d: model loading: modelBounds of a skinned model takes in the scale of its mesh node and the turn and scale of its armature, with an Animator3D and an import file" {
    var s = try test_scratch.Scratch.init();
    defer s.deinit();
    for ([_][:0]const u8{ "node_scaled.gltf", "node_unscaled.gltf", "bind_pose.gltf" }) |name| {
        var pb: [64]u8 = undefined;
        const bytes = fileio.readFile(try std.mem.printSentinel(&pb, "assets/3d/checks/{s}", .{name}, 0)) orelse return error.TestUnexpectedResult;
        defer fileio.alloc.free(bytes);
        try s.write(name, bytes);
        if (std.mem.eql(u8, name, "node_scaled.gltf")) try s.write("node_doubled.gltf", bytes);
    }
    try s.write("node_doubled.gltf.import", ".{ .scale = .{ 2, 2, 2 } }");
    var r: Rig = undefined;
    try r.open(s.path());
    defer r.deinit();
    const unscaled = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "node_unscaled.gltf" } });
    const scaled = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "node_scaled.gltf" } });
    const posed = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "node_scaled.gltf" }, anim.Animator3D{} });
    const doubled = r.w.spawn(.{ tr.Transform3D{}, comps.Mesh3D{ .mesh = "node_doubled.gltf" } });
    const turned = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(1, 2, 3) }, comps.Mesh3D{ .mesh = "bind_pose.gltf" } });

    const small = (render.modelBounds(.{ .w = &r.w, .e = unscaled }) orelse return error.TestUnexpectedResult).local;
    try expectNear(Vec3.v(0, -0.002, -0.002), small.min, 0.03);
    try expectNear(Vec3.v(0.03, 0.002, 0.002), small.max, 0.03);
    for ([_]ecs.Entity{ scaled, posed }) |en| {
        const b = (render.modelBounds(.{ .w = &r.w, .e = en }) orelse return error.TestUnexpectedResult).local;
        try expectNear(small.min.scale(100), b.min, 3);
        try expectNear(small.max.scale(100), b.max, 3);
    }
    const db = (render.modelBounds(.{ .w = &r.w, .e = doubled }) orelse return error.TestUnexpectedResult).local;
    try expectNear(small.min.scale(200), db.min, 6);
    try expectNear(small.max.scale(200), db.max, 6);
    const bar = render.modelBounds(.{ .w = &r.w, .e = turned }) orelse return error.TestUnexpectedResult;
    try expectNear(Vec3.v(-3, -0.15, -0.15), bar.local.min, 3);
    try expectNear(Vec3.v(0, 0.15, 0.15), bar.local.max, 3);
    try expectNear(Vec3.v(-2, 1.85, 2.85), bar.world.min, 3);
    try expectNear(Vec3.v(1, 2.15, 3.15), bar.world.max, 3);
    const md = &r.loaded.models.get(r.w.get(comps.Mesh3D, scaled).?.rt.asset).model;
    try expectNear(md.bounds.min, md.animBounds(null).min, 3);
    try expectNear(md.bounds.max, md.animBounds(null).max, 3);
}

test "render3d: model loading: a skinned model whose mesh node has scale 100 is not culled while the far end of its bar is in view" {
    var r: Rig = undefined;
    try r.open("assets/3d/checks");
    defer r.deinit();
    const edge = 10 * @tan(std.math.degreesToRadians(30.0));
    const down = m3.Quat.axisAngle(Vec3.v(0, 0, 1), -std.math.pi / 2.0);
    const at = tr.Transform3D{ .pos = Vec3.v(0, edge + 0.5, -10), .rot = down };
    _ = r.w.spawn(.{ at, comps.Mesh3D{ .mesh = "node_scaled.gltf" } });
    _ = r.w.spawn(.{ at, comps.Mesh3D{ .mesh = "node_scaled.gltf" }, anim.Animator3D{} });
    r.frame();
    r.frame();
    try testing.expectEqual(@as(u32, 2), r.gx.r3d.stats.visible);
}
