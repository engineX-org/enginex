const anim = @import("anim.zig");
const anim_lod = @import("anim_lod.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const attach = @import("attach.zig");
const camera3d = @import("../camera3d.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const m3 = @import("../math3d.zig");
const render = @import("render.zig");
const report = @import("../report.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const JointAttachment = attach.JointAttachment;
const dt: f32 = 1.0 / 60.0;

const Env = struct {
    loaded: *Assets,
    link: ecs.RunLink,

    fn begin() !Env {
        return beginIn("src/testdata/models");
    }

    fn beginIn(dir: []const u8) !Env {
        const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
        loaded.files.setRoot(dir);
        return .{ .loaded = loaded, .link = .{ .gpa = std.testing.allocator, .assets = loaded } };
    }

    fn end(e: *Env) void {
        e.link.deinit();
        e.loaded.destroy();
    }
};

const Walker = struct { step: Vec3 = Vec3.v(0.05, 0, 0.02) };

fn walkFn(t: *tr.Transform3D, w: *Walker) void {
    t.pos = t.pos.add(w.step);
}

fn walkSystem(w: *ecs.World) void {
    w.query(.{ *tr.Transform3D, *Walker }).each(walkFn);
}

fn newWorld(w: *ecs.World, workers: u32, link: *ecs.RunLink) !void {
    w.* = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = workers, .link = link });
    tr.install3D(w);
    camera3d.install(w);
    render.install(w);
    w.addSystem(.update, walkSystem);
}

const Rig = struct { target: ecs.Entity, sword: ecs.Entity };

fn spawnRig(w: *ecs.World, joint: []const u8, clip: []const u8) Rig {
    return spawnModel(w, "rig.glb", joint, clip);
}

fn spawnModel(w: *ecs.World, mesh: []const u8, joint: []const u8, clip: []const u8) Rig {
    const target = w.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(2, 0.5, -4), .rot = Quat.fromEuler(0.1, 0.8, 0), .scale = Vec3.v(1.5, 1.5, 1.5) },
        comps.Mesh3D{ .mesh = mesh },
        Walker{},
        anim.Animator3D{ .clip = clip },
        tr.PrevTransform3D{},
    });
    const sword = w.spawn(.{
        tr.Transform3D{},
        JointAttachment{ .target = target, .joint = joint, .offset = .{ .pos = Vec3.v(0.1, 0.2, 0.3), .rot = Quat.fromEuler(0, 0.3, 0.1) } },
        tr.PrevTransform3D{},
    });
    return .{ .target = target, .sword = sword };
}

fn logicWorld(w: *ecs.World, r: Rig, joint: []const u8) tr.GlobalTransform3D {
    const j = attach.jointWorldLogic(w, r.target, joint).?;
    const off = w.get(JointAttachment, r.sword).?.offset;
    return off.under(j);
}

fn expectSame(want: tr.GlobalTransform3D, got: tr.GlobalTransform3D, eps: f32) !void {
    try std.testing.expect(want.pos.approx(got.pos, eps));
    try std.testing.expect(Quat.approx(want.rot, got.rot, 1e-3));
    try std.testing.expect(want.scale.approx(got.scale, eps));
}

fn runFollow(workers: u32, lod: anim_lod.Settings) !void {
    var env = try Env.begin();
    defer env.end();
    anim_lod.defaults = lod;
    defer anim_lod.defaults = .{};
    var w: ecs.World = undefined;
    try newWorld(&w, workers, &env.link);
    defer w.deinit();
    defer anim_lod.deinit();
    const r = spawnRig(&w, "Bone2", "Run-loop");
    var worst: f32 = 0;
    var moved: f32 = 0;
    var last = Vec3.v(0, 0, 0);
    for (0..90) |i| {
        w.update(dt);
        if (i < 2) continue;
        const got = w.get(tr.GlobalTransform3D, r.sword).?.*;
        const want = logicWorld(&w, r, "Bone2");
        worst = @max(worst, got.pos.sub(want.pos).length());
        try expectSame(want, got, 1e-4);
        moved += got.pos.sub(last).length();
        last = got.pos;
    }
    try std.testing.expect(moved > 0.5);
    try std.testing.expect(worst < 1e-4);
}

test "render3d: an attachment stays on its joint through a clip, with the level of detail defaults and off, for 0 and 4 workers" {
    try runFollow(0, .{});
    try runFollow(4, .{});
    try runFollow(0, anim_lod.off);
    try runFollow(4, anim_lod.off);
}

test "render3d: an unknown joint name leaves the entity at the target's origin and the Inspector says why; fixing the name re-resolves" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, 0, &env.link);
    defer w.deinit();
    const r = spawnRig(&w, "Elbow", "Run-loop");
    for (0..5) |_| w.update(dt);
    const att = w.get(JointAttachment, r.sword).?;
    try std.testing.expectEqual(attach.State.unknown_joint, att.rt.state);
    const tw = w.get(tr.GlobalTransform3D, r.target).?.*;
    const got = w.get(tr.GlobalTransform3D, r.sword).?.*;
    try expectSame(att.offset.under(tw), got, 1e-5);
    var notes: scene.Notes = .{};
    JointAttachment.sceneNotes(att, &w, r.sword, &notes);
    try std.testing.expect(!notes.all()[0].ok);
    const msg = notes.all()[0].message();
    try std.testing.expect(std.mem.find(u8, msg, "rig.glb") != null and std.mem.find(u8, msg, "Elbow") != null);
    try std.testing.expectEqual(@as(usize, 1), report.of(&w).total);
    const said = report.last(&w).?;
    try std.testing.expect(std.mem.find(u8, said, "rig.glb") != null and std.mem.find(u8, said, "'Elbow'") != null);

    att.joint = "Bone1";
    for (0..3) |_| w.update(dt);
    try std.testing.expectEqual(attach.State.ok, att.rt.state);
    try expectSame(logicWorld(&w, r, "Bone1"), w.get(tr.GlobalTransform3D, r.sword).?.*, 1e-4);
}

const Names = struct {
    n: usize = 0,
    first: [8][16]u8 = undefined,
    lens: [8]u8 = undefined,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const name = choice.name;
        const s: *Names = @ptrCast(@alignCast(ctx));
        if (s.n < 8) {
            @memcpy(s.first[s.n][0..name.len], name);
            s.lens[s.n] = @intCast(name.len);
        }
        s.n += 1;
    }
};

test "render3d: a reloaded or swapped model re-resolves the joint, and the picker lists the target's joints" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, 0, &env.link);
    defer w.deinit();
    const r = spawnRig(&w, "Bone2", "Run-loop");
    for (0..3) |_| w.update(dt);
    const att = w.get(JointAttachment, r.sword).?;
    try std.testing.expectEqual(attach.State.ok, att.rt.state);
    var names: Names = .{};
    const reg = scene.Registry.init(.{JointAttachment});
    const req = scene.pick.Request.of(&reg, &w, r.sword, "JointAttachment", "joint").?;
    try std.testing.expectEqual(scene.pick.Answer.listed, req.choices(.{ .ctx = &names, .add = Names.add }));
    try std.testing.expectEqual(@as(usize, 3), names.n);
    try std.testing.expectEqualStrings("Bone0", names.first[0][0..names.lens[0]]);

    env.loaded.models.unloadAll();
    const mr = w.get(comps.Mesh3D, r.target).?;
    mr.rt.asset = assets.invalid;
    mr.rt.failed = false;
    for (0..3) |_| w.update(dt);
    try std.testing.expectEqual(attach.State.ok, att.rt.state);
    try expectSame(logicWorld(&w, r, "Bone2"), w.get(tr.GlobalTransform3D, r.sword).?.*, 1e-4);

    mr.mesh = "morph_skinned.glb";
    mr.rt.asset = assets.invalid;
    for (0..3) |_| w.update(dt);
    try std.testing.expectEqual(attach.State.unknown_joint, att.rt.state);
    try std.testing.expectEqual(@as(usize, 1), report.of(&w).total);
    try std.testing.expect(std.mem.find(u8, report.last(&w).?, "morph_skinned.glb") != null);
}

test "render3d: the children of an attached entity follow it through the hierarchy" {
    var env = try Env.begin();
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, 0, &env.link);
    defer w.deinit();
    const r = spawnRig(&w, "Bone2", "Run-loop");
    const flame = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0.5, 0) }, tr.ChildOf{ .parent = r.sword }, tr.PrevTransform3D{} });
    const spark = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0.2, 0, 0) }, tr.ChildOf{ .parent = flame }, tr.PrevTransform3D{} });
    for (0..40) |_| {
        w.update(dt);
        const sg = w.get(tr.GlobalTransform3D, r.sword).?.*;
        const fg = w.get(tr.GlobalTransform3D, flame).?.*;
        const pg = w.get(tr.GlobalTransform3D, spark).?.*;
        const tf = (tr.Transform3D{ .pos = Vec3.v(0, 0.5, 0) }).under(sg);
        try expectSame(tf, fg, 1e-4);
        try expectSame((tr.Transform3D{ .pos = Vec3.v(0.2, 0, 0) }).under(fg), pg, 1e-4);
    }
}

test "render3d: a frame places the attachment where the skin is at that alpha, and the next tick does not see it" {
    var env = try Env.begin();
    defer env.end();
    anim_lod.defaults = anim_lod.off;
    defer anim_lod.defaults = .{};
    var a: ecs.World = undefined;
    try newWorld(&a, 0, &env.link);
    defer a.deinit();
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = env.loaded };
    defer link.deinit();
    var b: ecs.World = undefined;
    try newWorld(&b, 0, &link);
    defer b.deinit();
    defer anim_lod.deinit();
    const ra = spawnRig(&a, "Bone2", "Run-loop");
    const rb = spawnRig(&b, "Bone2", "Run-loop");
    for (&[2]*JointAttachment{ a.get(JointAttachment, ra.sword).?, b.get(JointAttachment, rb.sword).? }) |att| att.offset = .{};
    for (0..30) |i| {
        a.update(dt);
        b.update(dt);
        if (i < 3) continue;
        render.beginFrame(&b, camera3d.current(&b), 0.4);
        const rows = anim.palettes.current(b.get(anim.Animator3D, rb.target).?).?;
        const md = &env.loaded.models.get(b.get(comps.Mesh3D, rb.target).?.rt.asset).model;
        const j = attach.jointIndex(md, "Bone2").?;
        const tw = tr.GlobalTransform3D.interpolate(b.get(tr.PrevTransform3D, rb.target).?.*, b.get(tr.GlobalTransform3D, rb.target).?.*, 0.4);
        var arena: anim.skeleton_pose.PoseArena = undefined;
        arena.reset();
        const jr = md.skeleton.?.jointWorld(arena.pose(&md.skeleton.?), j);
        const m = rows[j];
        const skinned = Vec3.v(
            m[0] * jr[3] + m[1] * jr[7] + m[2] * jr[11] + m[3],
            m[4] * jr[3] + m[5] * jr[7] + m[6] * jr[11] + m[7],
            m[8] * jr[3] + m[9] * jr[7] + m[10] * jr[11] + m[11],
        );
        const want = tw.pos.add(tw.rot.rotate(skinned.mul(tw.scale)));
        const in_frame = b.get(tr.GlobalTransform3D, rb.sword).?.*;
        try std.testing.expect(in_frame.pos.approx(want, 1e-4));
        try std.testing.expect(b.get(tr.PrevTransform3D, rb.sword).?.pos.approx(in_frame.pos, 1e-6));
    }
    a.update(dt);
    b.update(dt);
    const sa = a.get(tr.GlobalTransform3D, ra.sword).?.*;
    const sb = b.get(tr.GlobalTransform3D, rb.sword).?.*;
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&sa), std.mem.asBytes(&sb));
}

const Counter = struct {
    n: usize = 0,
    has_wrist: bool = false,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const name = choice.name;
        const s: *Counter = @ptrCast(@alignCast(ctx));
        s.n += 1;
        if (std.mem.eql(u8, name, "wrist.R")) s.has_wrist = true;
    }
};

test "render3d: a joint of a rig with 163 joints is listed and followed" {
    var env = try Env.beginIn("examples/anim3d/assets");
    defer env.end();
    var w: ecs.World = undefined;
    try newWorld(&w, 0, &env.link);
    defer w.deinit();
    const r = spawnModel(&w, "human.glb", "wrist.R", "Idle_Loop");
    var worst: f32 = 0;
    var moved: f32 = 0;
    var first: ?Vec3 = null;
    for (0..60) |i| {
        w.update(dt);
        if (i < 2) continue;
        const got = w.get(tr.GlobalTransform3D, r.sword).?.*;
        worst = @max(worst, got.pos.sub(logicWorld(&w, r, "wrist.R").pos).length());
        if (first) |f0| moved = @max(moved, got.pos.sub(f0).length()) else first = got.pos;
    }
    try std.testing.expect(worst < 1e-4);
    try std.testing.expect(moved > 1e-3);
    var counter: Counter = .{};
    const reg = scene.Registry.init(.{JointAttachment});
    const req = scene.pick.Request.of(&reg, &w, r.sword, "JointAttachment", "joint").?;
    _ = req.choices(.{ .ctx = &counter, .add = Counter.add });
    try std.testing.expectEqual(@as(usize, 163), counter.n);
    try std.testing.expect(counter.has_wrist);
}
