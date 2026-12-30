const Assets = @import("../Assets.zig");
const cam3d = @import("../camera3d.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const m3 = @import("../math3d.zig");
const probe = @import("probe.zig");
const render = @import("render.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Probe = probe.ReflectionProbe3D;
const testing = std.testing;

const Rig = struct {
    gx: *gfx.Gfx,
    loaded: *Assets,
    link: ecs.RunLink,
    w: ecs.World,

    fn create(o: struct { gpa: std.mem.Allocator }) !*Rig {
        const r = try o.gpa.create(Rig);
        errdefer o.gpa.destroy(r);
        r.gx = try gfx.Gfx.create(.{ .gpa = o.gpa, .headless = true });
        r.loaded = try Assets.create(.{ .gpa = o.gpa });
        r.link = .{ .gpa = o.gpa, .gfx = r.gx, .assets = r.loaded };
        r.w = try ecs.World.init(.{ .gpa = o.gpa, .threads = 2, .link = &r.link });
        tr.install3D(&r.w);
        cam3d.install(&r.w);
        render.install(&r.w);
        _ = r.w.spawn(.{ tr.Transform3D{}, cam3d.Camera3D{ .far = 300 } });
        return r;
    }

    fn destroy(r: *Rig) void {
        r.w.deinit();
        r.link.deinit();
        r.loaded.destroy();
        r.gx.destroy();
        testing.allocator.destroy(r);
    }

    fn frame(r: *Rig) [2]u32 {
        r.w.update(1.0 / 60.0);
        render.Render3d.beginFrame(&r.w, cam3d.current(&r.w), 1);
        return .{ r.gx.r3d.stats.reflection_probes, r.gx.r3d.stats.probe_captures };
    }
};

test "render3d: a .once probe captures when it appears and when it moves, an .on_request probe only on request, an .every_frame probe every frame" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const once = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -10) }, Probe{} });
    try testing.expectEqual([2]u32{ 1, 1 }, r.frame());
    try testing.expectEqual([2]u32{ 1, 0 }, r.frame());
    r.w.get(tr.Transform3D, once).?.pos.x = 2;
    try testing.expectEqual([2]u32{ 1, 1 }, r.frame());
    try testing.expectEqual([2]u32{ 1, 0 }, r.frame());
    r.w.get(Probe, once).?.requestCapture();
    try testing.expectEqual([2]u32{ 1, 1 }, r.frame());
    r.w.get(Probe, once).?.enabled = false;
    try testing.expectEqual([2]u32{ 0, 0 }, r.frame());

    const asked = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -30) }, Probe{ .capture = .on_request } });
    try testing.expectEqual([2]u32{ 1, 1 }, r.frame());
    r.w.get(tr.Transform3D, asked).?.pos.x = 5;
    r.w.get(Probe, asked).?.intensity = 2;
    try testing.expectEqual([2]u32{ 1, 0 }, r.frame());
    r.w.get(Probe, asked).?.requestCapture();
    try testing.expectEqual([2]u32{ 1, 1 }, r.frame());
    try testing.expectEqual([2]u32{ 1, 0 }, r.frame());

    _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -60) }, Probe{ .capture = .every_frame } });
    for (0..3) |_| try testing.expectEqual([2]u32{ 2, 1 }, r.frame());
}

test "render3d: at most max_captures_per_frame probes capture in a frame, and the rest capture in the next" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    const n = probe.max_captures_per_frame + 2;
    for (0..n) |i| _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(@floatFromInt(i * 12), 0, -10) }, Probe{} });
    try testing.expectEqual([2]u32{ probe.max_captures_per_frame, probe.max_captures_per_frame }, r.frame());
    try testing.expectEqual([2]u32{ n, 2 }, r.frame());
    try testing.expectEqual([2]u32{ n, 0 }, r.frame());
}

test "render3d: a frame takes the max_probes probes nearest the camera, and one that comes into them captures" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    for (0..probe.max_probes) |i| _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -20 * @as(f32, @floatFromInt(i + 1))) }, Probe{ .extents = Vec3.v(2, 2, 2), .capture = .on_request } });
    const far = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, 2000) }, Probe{ .extents = Vec3.v(2, 2, 2), .capture = .on_request } });
    var taken: u32 = 0;
    for (0..probe.max_probes) |_| taken += r.frame()[1];
    try testing.expectEqual(@as(u32, probe.max_probes), taken);
    try testing.expectEqual([2]u32{ probe.max_probes, 0 }, r.frame());
    r.w.get(tr.Transform3D, far).?.pos = Vec3.v(0, 0, -5);
    try testing.expectEqual([2]u32{ probe.max_probes, 1 }, r.frame());
    try testing.expectEqual([2]u32{ probe.max_probes, 0 }, r.frame());
}

test "render3d: a second plan with the same frame number keeps the first plan's captures and list" {
    const r = try Rig.create(.{ .gpa = testing.allocator });
    defer r.destroy();
    for (0..3) |i| _ = r.w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(@floatFromInt(i * 12), 0, -10) }, Probe{} });
    r.w.update(1.0 / 60.0);
    const probes = &r.gx.r3d.probes;
    probes.plan(.{ .w = &r.w, .eye = Vec3.zero, .frame = 1000, .headless = true });
    const jobs = try testing.allocator.dupe(probe.Job, probes.pending());
    defer testing.allocator.free(jobs);
    const packed_list = try testing.allocator.dupe(probe.Packed, probes.list());
    defer testing.allocator.free(packed_list);
    try testing.expectEqual(3, jobs.len);
    probes.plan(.{ .w = &r.w, .eye = Vec3.zero, .frame = 1000, .headless = true });
    try testing.expectEqualDeep(jobs, probes.pending());
    try testing.expectEqualDeep(packed_list, probes.list());
}

test "render3d: the capture faces are the ones face_tap of probe.glsl samples" {
    const want = [_][2]Vec3{
        .{ Vec3.v(1, 0, 0), Vec3.v(0, 1, 0) },
        .{ Vec3.v(-1, 0, 0), Vec3.v(0, 1, 0) },
        .{ Vec3.v(0, 1, 0), Vec3.v(0, 0, -1) },
        .{ Vec3.v(0, -1, 0), Vec3.v(0, 0, 1) },
        .{ Vec3.v(0, 0, 1), Vec3.v(0, 1, 0) },
        .{ Vec3.v(0, 0, -1), Vec3.v(0, 1, 0) },
    };
    try testing.expectEqual(want.len, probe.faces.len);
    for (want, probe.faces) |w, f| {
        try testing.expectEqual(w[0], f.fwd);
        try testing.expectEqual(w[1], f.up);
    }
}
