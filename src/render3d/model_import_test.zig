const anim = @import("anim.zig");
const anim_pose = @import("../anim/pose.zig");
const Assets = @import("../Assets.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const m3 = @import("../math3d.zig");
const model_import = @import("model_import.zig");
const model_mod = @import("model.zig");
const render = @import("render.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Rows = anim_pose.Rows;
const testing = std.testing;

const Rig = struct {
    scratch: test_scratch.Scratch,
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn create(o: struct { gpa: std.mem.Allocator }) !*Rig {
        const r = try o.gpa.create(Rig);
        errdefer o.gpa.destroy(r);
        r.scratch = try test_scratch.Scratch.init();
        r.gx = try gfx.Gfx.create(.{ .gpa = testing.allocator, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = testing.allocator });
        r.loaded.files.setRoot(r.scratch.path());
        r.link = .{ .gpa = testing.allocator, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = testing.allocator, .threads = 2, .link = &r.link });
        tr.install3D(&r.w);
        render.install(&r.w);
        return r;
    }

    fn destroy(r: *Rig) void {
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
        r.scratch.deinit();
        testing.allocator.destroy(r);
    }

    fn copy(r: *Rig, from: [:0]const u8, to: []const u8) !void {
        const bytes = fileio.readFile(from) orelse return error.TestUnexpectedResult;
        defer fileio.alloc.free(bytes);
        try r.scratch.write(to, bytes);
    }

    fn model(r: *Rig, path: []const u8) !*const model_mod.Model {
        const h = try r.loaded.models.load(null, path);
        return &r.loaded.models.get(h).model;
    }
};

const quad_glb: [:0]const u8 = "assets/3d/checks/uv1_quads.glb";

fn expectBox(want: Aabb, got: Aabb) !void {
    if (want.min.approx(got.min, 1e-4) and want.max.approx(got.max, 1e-4)) return;
    std.log.err("box {any} .. {any}, wanted {any} .. {any}", .{ got.min, got.max, want.min, want.max });
    return error.TestUnexpectedResult;
}

test "render3d: a model's import settings scale, turn and move it as it loads, and modelBounds gives its box in the model and in the world" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const names = [_][]const u8{ "plain", "scaled", "z_up", "yawed", "centred", "standing", "moved" };
    const sidecars = [_][]const u8{
        "",
        ".{ .scale = .{ 2, 3, 4 } }",
        ".{ .up = .z }",
        ".{ .rot_deg = .{ 0, 90, 0 } }",
        ".{ .origin = .center }",
        ".{ .scale = .{ 0.5, 0.5, 0.5 }, .origin = .bottom_center }",
        ".{ .origin = .bottom_center, .offset = .{ 1, 2, 3 } }",
    };
    for (names, sidecars) |n, text| {
        var pb: [64]u8 = undefined;
        try r.copy(quad_glb, try std.mem.print(&pb, "{s}.glb", .{n}));
        if (text.len > 0) try r.scratch.write(try std.mem.print(&pb, "{s}.glb.import", .{n}), text);
    }
    const b = (try r.model("plain.glb")).bounds;
    try testing.expect(!b.isEmpty());
    try testing.expect(b.extents().x > 0.1);

    try expectBox(.{ .min = b.min.mul(Vec3.v(2, 3, 4)), .max = b.max.mul(Vec3.v(2, 3, 4)) }, (try r.model("scaled.glb")).bounds);
    try expectBox(.{ .min = Vec3.v(b.min.x, b.min.z, -b.max.y), .max = Vec3.v(b.max.x, b.max.z, -b.min.y) }, (try r.model("z_up.glb")).bounds);
    try expectBox(.{ .min = Vec3.v(b.min.z, b.min.y, -b.max.x), .max = Vec3.v(b.max.z, b.max.y, -b.min.x) }, (try r.model("yawed.glb")).bounds);
    const half = b.extents();
    try expectBox(.{ .min = half.neg(), .max = half }, (try r.model("centred.glb")).bounds);
    const small = half.scale(0.5);
    try expectBox(.{ .min = Vec3.v(-small.x, 0, -small.z), .max = Vec3.v(small.x, 2 * small.y, small.z) }, (try r.model("standing.glb")).bounds);
    const moved = (try r.model("moved.glb")).bounds;
    try expectBox(.{ .min = Vec3.v(1 - half.x, 2, 3 - half.z), .max = Vec3.v(1 + half.x, 2 + 2 * half.y, 3 + half.z) }, moved);

    const e = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(10, 0, 0), .scale = Vec3.v(2, 2, 2) }, comps.Mesh3D{ .mesh = "moved.glb" } });
    const got = render.modelBounds(.{ .w = &r.w, .e = e }) orelse return error.TestUnexpectedResult;
    try expectBox(moved, got.local);
    try expectBox(.{ .min = moved.min.scale(2).add(Vec3.v(10, 0, 0)), .max = moved.max.scale(2).add(Vec3.v(10, 0, 0)) }, got.world);
    const bare = r.w.spawn(.{tr.Transform3D{}});
    try testing.expect(render.modelBounds(.{ .w = &r.w, .e = bare }) == null);
}

test "render3d: a broken import settings file is reported once and the model loads as the file has it; one changed on disk loads after forget" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    try r.copy(quad_glb, "plain.glb");
    try r.copy(quad_glb, "garbled.glb");
    try r.scratch.write("garbled.glb.import", ".{ .scale = .{ 2, 2 ");
    try r.copy(quad_glb, "flat.glb");
    try r.scratch.write("flat.glb.import", ".{ .scale = .{ 1, 0, 1 } }");
    try r.copy(quad_glb, "unknown.glb");
    try r.scratch.write("unknown.glb.import", ".{ .size = 2 }");
    const plain = try r.model("plain.glb");
    try testing.expectEqualStrings("", plain.import_problem);
    try testing.expect(plain.import.isNone());
    for ([_][]const u8{ "garbled.glb", "flat.glb", "unknown.glb" }) |name| {
        const md = try r.model(name);
        try testing.expect(std.mem.find(u8, md.import_problem, name) != null);
        try testing.expect(md.import.isNone());
        try expectBox(plain.bounds, md.bounds);
    }
    try testing.expect(std.mem.find(u8, (try r.model("flat.glb")).import_problem, "above 0") != null);

    try r.scratch.write("plain.glb.import", ".{ .scale = .{ 3, 3, 3 } }");
    try expectBox(plain.bounds, (try r.model("plain.glb")).bounds);
    r.loaded.forget("plain.glb.import");
    const again = try r.model("plain.glb");
    try expectBox(.{ .min = plain.bounds.min.scale(3), .max = plain.bounds.max.scale(3) }, again.bounds);
}

test "render3d: the import settings file of a model writes back the settings it read" {
    const s: model_import.Settings = .{ .up = .z, .scale = .{ 0.01, 0.01, 0.01 }, .origin = .bottom_center };
    const text = try s.text(testing.allocator);
    defer testing.allocator.free(text);
    const z = try testing.allocator.dupeSentinel(u8, text, 0);
    defer testing.allocator.free(z);
    var why_buf: [256]u8 = undefined;
    var why = std.Io.Writer.fixed(&why_buf);
    try testing.expectEqualDeep(s, try model_import.Settings.parse(.{ .gpa = testing.allocator, .name = "a.glb.import", .text = z, .why = &why }));
    try testing.expect(std.mem.find(u8, text, "rot_deg") == null);
}

fn inside(b: Aabb, p: Vec3) bool {
    const eps = 1e-3;
    return p.x >= b.min.x - eps and p.y >= b.min.y - eps and p.z >= b.min.z - eps and p.x <= b.max.x + eps and p.y <= b.max.y + eps and p.z <= b.max.z + eps;
}

fn skinnedAt(mesh: *const model_mod.Mesh, pal: []const Rows, v: usize) Vec3 {
    const p = mesh.vertices[v].pos;
    var acc = Vec3.zero;
    for (mesh.skin_vertices[v].joints, mesh.skin_vertices[v].weights) |j, wt| {
        const row = pal[j];
        const w = @as(f32, @floatFromInt(wt)) / 255.0;
        acc = acc.add(Vec3.v(row[0] * p[0] + row[1] * p[1] + row[2] * p[2] + row[3], row[4] * p[0] + row[5] * p[1] + row[6] * p[2] + row[7], row[8] * p[0] + row[9] * p[1] + row[10] * p[2] + row[11]).scale(w));
    }
    return acc;
}

const turn_text = ".{ .up = .z, .scale = .{ 2, 2, 2 }, .rot_deg = .{ 0, 90, 0 }, .offset = .{ 1, 0, 0 } }";

test "render3d: a skinned and an animated glTF model with import settings animate as the corrected model: skin, joints, node clips and their boxes" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const sources = [_][:0]const u8{ "assets/3d/checks/twoskin.glb", "assets/3d/checks/BoxAnimated.glb" };
    for (sources, [_][]const u8{ "skin", "box" }) |src, n| {
        var pb: [64]u8 = undefined;
        try r.copy(src, try std.mem.print(&pb, "{s}.glb", .{n}));
        try r.copy(src, try std.mem.print(&pb, "{s}_turned.glb", .{n}));
        try r.scratch.write(try std.mem.print(&pb, "{s}_turned.glb.import", .{n}), turn_text);
    }
    for ([_][]const u8{ "skin", "box" }) |n| {
        var pb: [64]u8 = undefined;
        const plain = try r.model(try std.mem.print(&pb, "{s}.glb", .{n}));
        const turned = try r.model(try std.mem.print(&pb, "{s}_turned.glb", .{n}));
        const xf = turned.import_matrix;
        try testing.expect(!std.meta.eql(xf.m, Mat4.identity.m));
        try testing.expect(plain.clips.len > 0);
        try testing.expectEqual(plain.clips.len, turned.clips.len);
        try expectBox(plain.bounds.transformed(xf), turned.bounds);
        try testing.expect(inside(turned.anim_bounds, turned.bounds.min) and inside(turned.anim_bounds, turned.bounds.max));
        const sk0 = &plain.skeleton.?;
        const sk1 = &turned.skeleton.?;
        try testing.expectEqual(sk0.joints, sk1.joints);
        var pal0: [model_mod.max_joints]Rows = undefined;
        var pal1: [model_mod.max_joints]Rows = undefined;
        for (plain.clips, turned.clips) |*c0, *c1| for ([_]f32{ 0, 0.37, 0.8 }) |frac| {
            var arena: anim_pose.PoseArena = undefined;
            arena.reset();
            const p0 = arena.pose(sk0);
            const p1 = arena.pose(sk1);
            c0.baked.sample(p0, c0.duration * frac);
            c1.baked.sample(p1, c1.duration * frac);
            for (0..sk0.joints) |j| {
                const w0 = sk0.jointWorld(p0, j);
                const w1 = sk1.jointWorld(p1, j);
                const at = xf.transformPoint(Vec3.v(w0[3], w0[7], w0[11]));
                try testing.expect(at.approx(Vec3.v(w1[3], w1[7], w1[11]), 1e-3));
            }
            sk0.palette(p0, pal0[0..sk0.joints]);
            sk1.palette(p1, pal1[0..sk1.joints]);
            for (plain.meshes, turned.meshes) |*m0, *m1| {
                if (!m0.skinned()) continue;
                var v: usize = 0;
                while (v < m0.vertices.len) : (v += 7) {
                    const want = xf.transformPoint(skinnedAt(m0, pal0[0..sk0.joints], v));
                    const got = skinnedAt(m1, pal1[0..sk1.joints], v);
                    try testing.expect(want.approx(got, 1e-3));
                    try testing.expect(inside(turned.anim_bounds, got));
                }
            }
        };
        for (plain.instances, turned.instances) |was, now| {
            const want = if (plain.meshes[was.mesh].skinned()) was.offset else xf.mul(was.offset);
            try testing.expect(want.approx(now.offset, 1e-4));
        }
    }
}

test "render3d: root motion with import settings is in the corrected model's space, and a locked root stays put" {
    const data = fileio.readFile(model_mod.test_art ++ "two_skeletons.glb") orelse return error.TestUnexpectedResult;
    var md = try model_mod.Model.loadBytes(.{ .gpa = testing.allocator, .path = "two_skeletons.glb", .data = data, .import = .{ .scale = .{ 2, 2, 2 }, .rot_deg = .{ 0, 90, 0 } } });
    defer md.deinit();
    const nj = md.skeleton.?.joints;
    var pal: [model_mod.max_joints]Rows = undefined;
    for ([_]anim.RootMotion{ .extract, .off }, [_]Vec3{ Vec3.v(2, 0, 0), Vec3.zero }) |mode, want| {
        var a = anim.Animator3D{ .root = "b_root", .root_motion = mode };
        a.playOnce("Wave", 0);
        var moved = Vec3.zero;
        for (0..40) |_| {
            anim.update(&a, &md, 0.05, null, pal[0..nj]);
            moved = moved.add(a.root_delta);
        }
        try testing.expect(moved.approx(want, 1e-3));
    }
}
