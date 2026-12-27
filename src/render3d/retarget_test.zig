const anim = @import("anim.zig");
const anim_lod = @import("anim_lod.zig");
const Assets = @import("../Assets.zig");
const attach = @import("attach.zig");
const camera3d = @import("../camera3d.zig");
const clip_mod = @import("../anim/clip.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const glue = @import("retarget.zig");
const hum = @import("../anim/humanoid.zig");
const ik = @import("ik.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("model.zig");
const p3 = @import("../physics3d/physics3d.zig");
const pose_mod = @import("../anim/pose.zig");
const render = @import("render.zig");
const rt = @import("../anim/retarget.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Model = model_mod.Model;
const Role = hum.Role;
const Rows = pose_mod.Rows;
const Entity = ecs.Entity;
const Scratch = test_scratch.Scratch;
const dt: f32 = 1.0 / 60.0;

const Layer = enum { world };
const L = p3.Layers(Layer);

const Env = struct {
    loaded: *Assets,
    link: ecs.RunLink,

    fn begin() !Env {
        const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
        loaded.files.setRoot("examples/anim3d/assets");
        return .{ .loaded = loaded, .link = .{ .gpa = std.testing.allocator, .assets = loaded } };
    }

    fn end(e: *Env) void {
        e.link.deinit();
        e.loaded.destroy();
    }
};

fn newWorld(w: *ecs.World, link: *ecs.RunLink, workers: u32) !void {
    w.* = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = workers, .link = link });
    tr.install3D(w);
    camera3d.install(w);
    render.install(w);
    ik.install(w, L.mask(&.{.world}));
}

fn spawn(w: *ecs.World, mesh: []const u8, libraries: []const []const u8, clip: []const u8, pos: Vec3) Entity {
    return w.spawn(.{
        tr.Transform3D{ .pos = pos },
        tr.PrevTransform3D{},
        comps.Mesh3D{ .mesh = mesh, .cast_shadows = false },
        anim.Animator3D{ .clip = clip, .libraries = libraries },
    });
}

fn modelOf(w: *ecs.World, e: Entity) *const Model {
    return &Assets.of(w).?.models.get(w.get(comps.Mesh3D, e).?.rt.asset).model;
}

fn palette(w: *ecs.World, e: Entity) []const Rows {
    return anim.palettes.current(w.get(anim.Animator3D, e).?).?;
}

fn paletteBytes(w: *ecs.World, e: Entity) []const u8 {
    return std.mem.sliceAsBytes(palette(w, e));
}

fn jointPos(w: *ecs.World, e: Entity, j: usize) Vec3 {
    const md = modelOf(w, e);
    const bind = attach.invertRows(md.skeleton.?.inverse_bind[j]);
    const m = pose_mod.mulRows(f32, palette(w, e)[j], bind);
    return Vec3.v(m[3], m[7], m[11]);
}

fn v3(p: [3]f32) Vec3 {
    return Vec3.v(p[0], p[1], p[2]);
}

const ual = [_][]const u8{"character_clips.glb"};

const Rigged = struct {
    md: Model,
    arena: std.heap.ArenaAllocator,
    rig: rt.Rig,
    view: glue.Mapping,

    fn load(files: *const fileio.AssetFiles, path: []const u8) !*Rigged {
        const self = try std.testing.allocator.create(Rigged);
        self.md = try Model.load(.{ .gpa = std.testing.allocator, .files = files, .path = path });
        self.arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        const a = self.arena.allocator();
        self.rig = try glue.rigOfModel(a, &self.md);
        self.view = glue.mappingOf(a, files, &self.md).?;
        return self;
    }

    fn deinit(self: *Rigged) void {
        self.arena.deinit();
        self.md.deinit();
        std.testing.allocator.destroy(self);
    }

    fn map(self: *const Rigged) hum.BoneMap {
        return self.view.current.map;
    }

    fn joint(self: *const Rigged, r: Role) usize {
        return self.map().joint(r).?;
    }

    fn height(self: *const Rigged) f32 {
        return @floatCast(self.rig.hipsHeight(self.map()).?);
    }

    fn pos(self: *const Rigged, r: Role) Vec3 {
        return v3(self.rig.restPosition(self.joint(r)));
    }

    fn limb(self: *const Rigged, from: Role, to: Role) f32 {
        var total: f32 = 0;
        var j = self.joint(to);
        const top = self.joint(from);
        while (j != top) {
            const p: usize = @intCast(self.md.skeleton.?.parent[j]);
            total += v3(self.rig.restPosition(j)).sub(v3(self.rig.restPosition(p))).length();
            j = p;
        }
        return total;
    }
};

test "retarget: the name guess maps every humanoid role each rig has, with the left roles on the +x side" {
    var env = try Env.begin();
    defer env.end();
    const a = try Rigged.load(&env.loaded.files, "character.glb");
    defer a.deinit();
    const b = try Rigged.load(&env.loaded.files, "human.glb");
    defer b.deinit();
    try std.testing.expectEqual(hum.Scheme.ue, a.view.guessed.scheme);
    try std.testing.expectEqual(hum.Scheme.makehuman, b.view.guessed.scheme);
    const face = [_]Role{ .jaw, .eye_l, .eye_r };
    for (Role.all) |r| {
        const is_face = std.mem.findScalar(Role, &face, r) != null;
        try std.testing.expectEqual(!is_face, a.map().joint(r) != null);
        try std.testing.expectEqual(r != .root, b.map().joint(r) != null);
    }
    try std.testing.expectEqual(@as(usize, 0), a.view.current.issues().len);
    try std.testing.expectEqual(@as(usize, 0), b.view.current.issues().len);
    for ([_]*const Rigged{ a, b }) |rg| {
        for (Role.all) |r| {
            if (rg.map().joint(r) == null) continue;
            switch (r.side()) {
                .l => try std.testing.expect(rg.pos(r).x > 0.0),
                .r => try std.testing.expect(rg.pos(r).x < 0.0),
                .none => {},
            }
        }
    }
    try std.testing.expect(a.view.file == null);
    try std.testing.expect(b.view.file != null and !b.view.file.?.guess);
    for (Role.all) |r| try std.testing.expectEqual(b.view.guessed.map.joint(r), b.map().joint(r));
    try std.testing.expectEqualStrings("pelvis", a.rig.names[a.joint(.hips)]);
    try std.testing.expectEqualStrings("Head", a.rig.names[a.joint(.head)]);
    try std.testing.expectEqualStrings("upperarm_l", a.rig.names[a.joint(.upper_arm_l)]);
    try std.testing.expectEqualStrings("root", b.rig.names[b.joint(.hips)]);
    try std.testing.expectEqualStrings("wrist.R", b.rig.names[b.joint(.hand_r)]);
    try std.testing.expectEqualStrings("finger2-2.L", b.rig.names[b.joint(.index_intermediate_l)]);
}

const SchemeCase = struct { names: []const []const u8, scheme: hum.Scheme, roles: []const struct { role: Role, bone: []const u8 } };

test "retarget: the guess knows the naming of Mixamo, Rigify, MakeHuman and the Unreal mannequin (a table: the names of other tools cannot be reached through the example rigs)" {
    const cases = [_]SchemeCase{
        .{
            .scheme = .mixamo,
            .names = &.{ "mixamorig:Hips", "mixamorig:Spine", "mixamorig:Spine1", "mixamorig:Spine2", "mixamorig:Neck", "mixamorig:Head", "mixamorig:LeftShoulder", "mixamorig:LeftArm", "mixamorig:LeftForeArm", "mixamorig:LeftHand", "mixamorig:LeftHandIndex1", "mixamorig:LeftHandThumb2", "mixamorig:RightUpLeg", "mixamorig:RightLeg", "mixamorig:RightFoot", "mixamorig:RightToeBase", "mixamorig:LeftToe_End" },
            .roles = &.{
                .{ .role = .hips, .bone = "mixamorig:Hips" },
                .{ .role = .chest, .bone = "mixamorig:Spine1" },
                .{ .role = .upper_arm_l, .bone = "mixamorig:LeftArm" },
                .{ .role = .lower_arm_l, .bone = "mixamorig:LeftForeArm" },
                .{ .role = .index_proximal_l, .bone = "mixamorig:LeftHandIndex1" },
                .{ .role = .thumb_proximal_l, .bone = "mixamorig:LeftHandThumb2" },
                .{ .role = .upper_leg_r, .bone = "mixamorig:RightUpLeg" },
                .{ .role = .toes_r, .bone = "mixamorig:RightToeBase" },
            },
        },
        .{
            .scheme = .rigify,
            .names = &.{ "DEF-spine", "DEF-spine.001", "DEF-spine.002", "DEF-spine.003", "DEF-spine.004", "DEF-spine.005", "DEF-spine.006", "DEF-shoulder.L", "DEF-upper_arm.L", "DEF-upper_arm.L.001", "DEF-forearm.L", "DEF-hand.L", "DEF-f_index.01.L", "DEF-thumb.02.R", "DEF-thigh.R", "DEF-shin.R", "DEF-foot.R", "DEF-toe.R" },
            .roles = &.{
                .{ .role = .hips, .bone = "DEF-spine" },
                .{ .role = .spine, .bone = "DEF-spine.001" },
                .{ .role = .head, .bone = "DEF-spine.006" },
                .{ .role = .upper_arm_l, .bone = "DEF-upper_arm.L" },
                .{ .role = .lower_arm_l, .bone = "DEF-forearm.L" },
                .{ .role = .index_proximal_l, .bone = "DEF-f_index.01.L" },
                .{ .role = .thumb_proximal_r, .bone = "DEF-thumb.02.R" },
                .{ .role = .lower_leg_r, .bone = "DEF-shin.R" },
                .{ .role = .toes_r, .bone = "DEF-toe.R" },
            },
        },
        .{
            .scheme = .ue,
            .names = &.{ "root", "pelvis", "spine_01", "spine_02", "spine_03", "neck_01", "head", "clavicle_l", "upperarm_l", "lowerarm_l", "hand_l", "index_01_l", "thumb_03_r", "thigh_r", "calf_r", "foot_r", "ball_r" },
            .roles = &.{
                .{ .role = .root, .bone = "root" },
                .{ .role = .hips, .bone = "pelvis" },
                .{ .role = .upper_chest, .bone = "spine_03" },
                .{ .role = .shoulder_l, .bone = "clavicle_l" },
                .{ .role = .index_proximal_l, .bone = "index_01_l" },
                .{ .role = .thumb_distal_r, .bone = "thumb_03_r" },
                .{ .role = .lower_leg_r, .bone = "calf_r" },
                .{ .role = .toes_r, .bone = "ball_r" },
            },
        },
        .{
            .scheme = .makehuman,
            .names = &.{ "root", "spine03", "spine02", "spine01", "neck01", "head", "clavicle.L", "upperarm01.L", "lowerarm01.L", "wrist.L", "finger3-1.L", "finger1-1.R", "upperleg01.R", "lowerleg01.R", "foot.R", "toe3-1.R", "eye.L", "jaw" },
            .roles = &.{
                .{ .role = .hips, .bone = "root" },
                .{ .role = .upper_chest, .bone = "spine01" },
                .{ .role = .upper_arm_l, .bone = "upperarm01.L" },
                .{ .role = .middle_proximal_l, .bone = "finger3-1.L" },
                .{ .role = .thumb_metacarpal_r, .bone = "finger1-1.R" },
                .{ .role = .toes_r, .bone = "toe3-1.R" },
                .{ .role = .eye_l, .bone = "eye.L" },
                .{ .role = .jaw, .bone = "jaw" },
            },
        },
    };
    for (cases) |cs| {
        const g = hum.guess(cs.names);
        try std.testing.expectEqual(cs.scheme, g.scheme);
        for (cs.roles) |want| {
            const j = g.map.joint(want.role) orelse {
                log.err("{s}: no joint for {s}\n", .{ @tagName(cs.scheme), want.role.name() });
                return error.TestUnexpectedResult;
            };
            try std.testing.expectEqualStrings(want.bone, cs.names[j]);
        }
    }
}

test "retarget: a bone map file round trips, an explicit entry wins over the guess, and a wrong entry is reported" {
    var env = try Env.begin();
    defer env.end();
    const a = try Rigged.load(&env.loaded.files, "character.glb");
    defer a.deinit();
    const names = a.rig.names;
    const parents = a.md.skeleton.?.parent;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\.{
        \\    .guess = true,
        \\    .retarget = .always,
        \\    .map = .{
        \\        .{ .role = .hips, .joint = "spine_01" },
        \\        .{ .role = .spine, .joint = "pelvis" },
        \\        .{ .role = .hand_l, .joint = "hand_x" },
        \\        .{ .role = .upper_arm_l, .joint = "upperarm_r" },
        \\        .{ .role = .lower_leg_l, .joint = "Head" },
        \\    },
        \\    .keep_translation = .{ .jaw },
        \\    .hips_scale = 0.5,
        \\}
    ;
    var diag: [200]u8 = undefined;
    var n: usize = 0;
    const file = try hum.parse(arena.allocator(), "t.bonemap", text, &diag, &n);
    try std.testing.expectEqual(hum.Retarget.always, file.retarget);
    try std.testing.expectEqual(@as(?f32, 0.5), file.hips_scale);
    const res = hum.resolve(names, parents, file);
    try std.testing.expectEqual(a.joint(.hips), res.map.joint(.spine).?);
    try std.testing.expectEqualStrings("spine_01", names[res.map.joint(.hips).?]);
    try std.testing.expect(res.has(.unknown_joint, .hand_l));
    try std.testing.expect(res.has(.wrong_side, .upper_arm_l));
    try std.testing.expect(res.has(.not_in_chain, .lower_leg_l));
    try std.testing.expect(!res.has(.unknown_joint, .hips));
    try std.testing.expectEqual(a.joint(.hand_l), res.map.joint(.hand_l).?);

    var buf: [2048]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try hum.write(&w, file);
    const again_src = try arena.allocator().allocSentinel(u8, w.end, 0);
    @memcpy(again_src, w.buffered());
    const again = try hum.parse(arena.allocator(), "t.bonemap", again_src, &diag, &n);
    try std.testing.expectEqual(file.map.len, again.map.len);
    for (file.map, again.map) |x, y| {
        try std.testing.expectEqual(x.role, y.role);
        try std.testing.expectEqualStrings(x.joint, y.joint);
    }
    try std.testing.expectEqual(file.hips_scale, again.hips_scale);
    try std.testing.expectEqual(file.retarget, again.retarget);
    try std.testing.expectEqualSlices(Role, file.keep_translation, again.keep_translation);

    try std.testing.expectError(error.InvalidBoneMap, hum.parse(arena.allocator(), "bad.bonemap", ".{ .map = .{ .{ .role = .not_a_role, .joint = \"x\" } } }", &diag, &n));
    try std.testing.expect(std.mem.find(u8, diag[0..n], "bad.bonemap") != null);

    const off: hum.File = .{ .guess = false, .map = &.{.{ .role = .hips, .joint = "pelvis" }} };
    const only = hum.resolve(names, parents, off);
    try std.testing.expectEqual(@as(usize, 1), only.map.mapped());
}

pub const limb_bound: f32 = 0.03;
pub const hand_bound: f32 = 0.25;
pub const foot_head_bound: f32 = 0.12;

const Errors = struct {
    limb: [4]f32 = @splat(0),
    body: [5]f32 = @splat(0),
    arm_gap: f32 = 9,
    elbow_gap: f32 = 9,
};

fn measure(o: struct { w: *ecs.World, ea: Entity, a: *const Rigged, eb: Entity, b: *const Rigged, err: *Errors }) void {
    const eff = [_]Role{ .hand_l, .hand_r, .foot_l, .foot_r, .head };
    const tops = [_]Role{ .upper_arm_l, .upper_arm_r, .upper_leg_l, .upper_leg_r };
    const ha = o.a.height();
    const hb = o.b.height();
    for (eff, 0..) |r, k| {
        const qa = jointPos(o.w, o.ea, o.a.joint(r)).sub(o.a.pos(.hips)).scale(1 / ha);
        const qb = jointPos(o.w, o.eb, o.b.joint(r)).sub(o.b.pos(.hips)).scale(1 / hb);
        o.err.body[k] = @max(o.err.body[k], qa.sub(qb).length());
        if (k < 4) {
            const ra = jointPos(o.w, o.ea, o.a.joint(r)).sub(jointPos(o.w, o.ea, o.a.joint(tops[k]))).scale(1 / o.a.limb(tops[k], r));
            const rb = jointPos(o.w, o.eb, o.b.joint(r)).sub(jointPos(o.w, o.eb, o.b.joint(tops[k]))).scale(1 / o.b.limb(tops[k], r));
            o.err.limb[k] = @max(o.err.limb[k], ra.sub(rb).length());
        }
    }
    const hips = jointPos(o.w, o.eb, o.b.joint(.hips));
    o.err.arm_gap = @min(o.err.arm_gap, @abs(jointPos(o.w, o.eb, o.b.joint(.hand_l)).x - hips.x) / hb);
    o.err.elbow_gap = @min(o.err.elbow_gap, @abs(jointPos(o.w, o.eb, o.b.joint(.lower_arm_l)).x - hips.x) / hb);
}

test "retarget: a walk and clips with large arm motion play on the MakeHuman rig with the limbs where the UE rig puts them" {
    var env = try Env.begin();
    defer env.end();
    const a = try Rigged.load(&env.loaded.files, "character.glb");
    defer a.deinit();
    const b = try Rigged.load(&env.loaded.files, "human.glb");
    defer b.deinit();
    for ([_][]const u8{ "Walk_Loop", "Spell_Simple_Shoot", "Punch_Jab" }) |clip| {
        var w: ecs.World = undefined;
        try newWorld(&w, &env.link, 0);
        defer w.deinit();
        defer anim_lod.deinit();
        const ea = spawn(&w, "character.glb", &ual, clip, .{});
        const eb = spawn(&w, "human.glb", &ual, clip, .{ .x = 2 });
        var err: Errors = .{};
        for (0..120) |_| {
            w.update(dt);
            try std.testing.expectEqualStrings(clip, w.get(anim.Animator3D, eb).?.currentName(modelOf(&w, eb)));
            measure(.{ .w = &w, .ea = ea, .a = a, .eb = eb, .b = b, .err = &err });
        }
        for (err.limb) |e| try std.testing.expect(e <= limb_bound);
        for (err.body[0..2]) |e| try std.testing.expect(e <= hand_bound);
        for (err.body[2..]) |e| try std.testing.expect(e <= foot_head_bound);
    }
    try std.testing.expect(env.loaded.clips.stats.retargets >= 1);
}

test "retarget: the arms of the A-pose rig stay out of the body when the clip comes from a T-pose rig" {
    var env = try Env.begin();
    defer env.end();
    const a = try Rigged.load(&env.loaded.files, "character.glb");
    defer a.deinit();
    const b = try Rigged.load(&env.loaded.files, "human.glb");
    defer b.deinit();
    const rest_a = @abs(a.pos(.hand_l).x - a.pos(.hips).x) / a.height();
    const rest_b = @abs(b.pos(.hand_l).x - b.pos(.hips).x) / b.height();
    try std.testing.expect(rest_a > 0.8 and rest_b < 0.7);
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link, 0);
    defer w.deinit();
    defer anim_lod.deinit();
    const ea = spawn(&w, "character.glb", &ual, "Walk_Loop", .{});
    const eb = spawn(&w, "human.glb", &ual, "Walk_Loop", .{ .x = 2 });
    var err: Errors = .{};
    var source_gap: f32 = 9;
    for (0..120) |_| {
        w.update(dt);
        measure(.{ .w = &w, .ea = ea, .a = a, .eb = eb, .b = b, .err = &err });
        source_gap = @min(source_gap, @abs(jointPos(&w, ea, a.joint(.hand_l)).x - jointPos(&w, ea, a.joint(.hips)).x) / a.height());
    }
    try std.testing.expect(err.arm_gap > 0.16);
    try std.testing.expect(err.elbow_gap > 0.16);
    try std.testing.expect(@abs(err.arm_gap - source_gap) < 0.1);
}

const Source = struct {
    md: Model,
    rig: rt.Rig,
    arena: std.heap.ArenaAllocator,
    map: hum.BoneMap,

    fn load(files: *const fileio.AssetFiles) !*Source {
        const self = try std.testing.allocator.create(Source);
        self.md = try Model.load(.{ .gpa = std.testing.allocator, .files = files, .path = "character_clips.glb" });
        self.arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        self.rig = try glue.rigOfModel(self.arena.allocator(), &self.md);
        self.map = hum.guess(self.rig.names).map;
        return self;
    }

    fn deinit(self: *Source) void {
        self.arena.deinit();
        self.md.deinit();
        std.testing.allocator.destroy(self);
    }
};

fn poseAt(rig: *const rt.Rig, clip: *const clip_mod.Clip, t: f32, out: []rt.Trs, groups: []pose_mod.Group) void {
    @memcpy(groups, rig.rest_groups);
    const p: pose_mod.Pose = .{ .groups = groups };
    clip.sample(p, t);
    for (out, 0..) |*o, j| o.* = p.joint(j);
}

fn clipNamed(md: *const Model, name: []const u8) *const model_mod.Clip {
    return &md.clips[md.clipIndex(name).?];
}

fn worldAt(rig: *const rt.Rig, clip: *const clip_mod.Clip, t: f32, out: []Rows) void {
    var groups: [pose_mod.max_groups]pose_mod.Group = undefined;
    var l: [pose_mod.max_joints]rt.Trs = undefined;
    const nj = rig.joints();
    poseAt(rig, clip, t, l[0..nj], groups[0..rig.rest_groups.len]);
    rig.world(l[0..nj], out[0..nj]);
}

fn at(m: Rows) Vec3 {
    return Vec3.v(m[3], m[7], m[11]);
}

test "retarget: a clip retargeted from the UE rig to the MakeHuman rig and back comes back within a centimetre" {
    var env = try Env.begin();
    defer env.end();
    const src = try Source.load(&env.loaded.files);
    defer src.deinit();
    const b = try Rigged.load(&env.loaded.files, "human.glb");
    defer b.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const there = try rt.plan(.{ .a = a, .src = &src.rig, .src_map = src.map, .tgt = &b.rig, .tgt_map = b.map() });
    const back = try rt.plan(.{ .a = a, .src = &b.rig, .src_map = b.map(), .tgt = &src.rig, .tgt_map = src.map });
    try std.testing.expect(@abs(there.ratio * back.ratio - 1) < 1e-9);
    var w1: [pose_mod.max_joints]Rows = undefined;
    var w2: [pose_mod.max_joints]Rows = undefined;
    for ([_][]const u8{ "Walk_Loop", "Punch_Jab", "Jump_Start" }) |name| {
        const cl = clipNamed(&src.md, name);
        const there_clip = try there.bake(a, &cl.baked, cl.duration);
        const back_clip = try back.bake(a, &there_clip, cl.duration);
        var worst: f32 = 0;
        const frames = 40;
        for (0..frames + 1) |i| {
            const t = cl.duration * @as(f32, @floatFromInt(i)) / frames;
            worldAt(&src.rig, &cl.baked, t, &w1);
            worldAt(&src.rig, &back_clip, t, &w2);
            for (Role.all) |r| {
                const j = src.map.joint(r) orelse continue;
                worst = @max(worst, at(w1[j]).sub(at(w2[j])).length());
            }
        }
        try std.testing.expect(worst < 0.01);
    }
}

fn hipsPath(rig: *const rt.Rig, map: hum.BoneMap, clip: *const clip_mod.Clip, duration: f32) f32 {
    var wr: [pose_mod.max_joints]Rows = undefined;
    const h = map.joint(.hips).?;
    var prev: ?Vec3 = null;
    var total: f32 = 0;
    const frames = 120;
    for (0..frames + 1) |i| {
        worldAt(rig, clip, duration * @as(f32, @floatFromInt(i)) / frames, &wr);
        const p = at(wr[h]);
        if (prev) |q| total += p.sub(q).length();
        prev = p;
    }
    return total;
}

fn scaledRig(a: std.mem.Allocator, r: *const rt.Rig, k: f32) !rt.Rig {
    const base = try a.alloc(Rows, r.joints());
    const rest = try a.alloc(rt.Trs, r.joints());
    for (base, r.base) |*o, x| {
        o.* = x;
        o[3] *= k;
        o[7] *= k;
        o[11] *= k;
    }
    for (rest, r.rest) |*o, x| {
        o.* = x;
        o.t = .{ x.t[0] * k, x.t[1] * k, x.t[2] * k };
    }
    return rt.Rig.init(a, r.names, r.parent, base, rest);
}

test "retarget: the hips travel in proportion to the leg length of the target" {
    var env = try Env.begin();
    defer env.end();
    const src = try Source.load(&env.loaded.files);
    defer src.deinit();
    const b = try Rigged.load(&env.loaded.files, "human.glb");
    defer b.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cl = clipNamed(&src.md, "Jog_Fwd_Loop");
    const own = hipsPath(&src.rig, src.map, &cl.baked, cl.duration);
    try std.testing.expect(own > 0.2);
    for ([_]f32{ 0.5, 1.5, 2.0 }) |k| {
        const big = try scaledRig(a, &src.rig, k);
        const p = try rt.plan(.{ .a = a, .src = &src.rig, .src_map = src.map, .tgt = &big, .tgt_map = src.map });
        try std.testing.expectApproxEqAbs(k, @as(f32, @floatCast(p.ratio)), 1e-4);
        const baked = try p.bake(a, &cl.baked, cl.duration);
        const moved = hipsPath(&big, src.map, &baked, cl.duration);
        try std.testing.expectApproxEqRel(own * k, moved, 0.02);
    }
    const p = try rt.plan(.{ .a = a, .src = &src.rig, .src_map = src.map, .tgt = &b.rig, .tgt_map = b.map() });
    const baked = try p.bake(a, &cl.baked, cl.duration);
    const moved = hipsPath(&b.rig, b.map(), &baked, cl.duration);
    try std.testing.expect(p.ratio < 1 and p.ratio > 0.9);
    try std.testing.expectApproxEqRel(own * @as(f32, @floatCast(p.ratio)), moved, 0.05);
    const forced = try rt.plan(.{ .a = a, .src = &src.rig, .src_map = src.map, .tgt = &b.rig, .tgt_map = b.map(), .ratio = 2 });
    const doubled = try forced.bake(a, &cl.baked, cl.duration);
    try std.testing.expectApproxEqRel(own * 2, hipsPath(&b.rig, b.map(), &doubled, cl.duration), 0.05);
}

test "retarget: a map that swaps left and right puts the hands on the other side" {
    var env = try Env.begin();
    defer env.end();
    const src = try Source.load(&env.loaded.files);
    defer src.deinit();
    const b = try Rigged.load(&env.loaded.files, "human.glb");
    defer b.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cl = clipNamed(&src.md, "Punch_Jab");
    var wa: [pose_mod.max_joints]Rows = undefined;
    var wb: [pose_mod.max_joints]Rows = undefined;
    const good = try rt.plan(.{ .a = a, .src = &src.rig, .src_map = src.map, .tgt = &b.rig, .tgt_map = b.map() });
    const swapped = try rt.plan(.{ .a = a, .src = &src.rig, .src_map = src.map, .tgt = &b.rig, .tgt_map = b.map().mirrored() });
    const clips = [_]clip_mod.Clip{ try good.bake(a, &cl.baked, cl.duration), try swapped.bake(a, &cl.baked, cl.duration) };
    var err: [2]f32 = .{ 0, 0 };
    const sh = src.map.joint(.hand_l).?;
    const sh_hips = src.map.joint(.hips).?;
    const hs: f32 = @floatCast(src.rig.hipsHeight(src.map).?);
    for (0..30) |i| {
        const t = cl.duration * @as(f32, @floatFromInt(i)) / 29;
        worldAt(&src.rig, &cl.baked, t, &wa);
        const rel_s = at(wa[sh]).sub(v3(src.rig.restPosition(sh_hips))).scale(1 / hs);
        for (&clips, &err) |*c, *e| {
            worldAt(&b.rig, c, t, &wb);
            const rel_t = at(wb[b.joint(.hand_l)]).sub(b.pos(.hips)).scale(1 / b.height());
            e.* = @max(e.*, rel_s.sub(rel_t).length());
        }
    }
    try std.testing.expect(err[0] < 0.25);
    try std.testing.expect(err[1] > 0.4);
}

fn armRig(slot: *[1]ik.Constraint, target: Entity) ik.IkRig {
    slot.* = .{.{ .kind = .two_bone, .root = "upperarm02.R", .mid = "lowerarm01.R", .tip = "lowerarm02.R", .soft = 0, .target = target }};
    return .{ .constraints = slot };
}

const Crowd = struct { pals: [4][]u8, shared: u32, hand: Vec3, attached: Vec3 };

fn runCrowd(env: *Env, workers: u32, reach: ?Vec3) !Crowd {
    var arm: [1]ik.Constraint = undefined;
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link, workers);
    defer w.deinit();
    defer anim_lod.deinit();
    _ = w.spawn(.{ tr.Transform3D{ .pos = .{ .z = -0.5 } }, comps.Camera3D{ .fov_deg = 55, .far = 200 } });
    const walkers = [_]Entity{
        spawn(&w, "human.glb", &ual, "Walk_Loop", .{ .z = -3 }),
        spawn(&w, "human.glb", &ual, "Walk_Loop", .{ .z = -3, .x = 0.5 }),
        spawn(&w, "human.glb", &ual, "Walk_Loop", .{ .z = -80, .x = 3 }),
        spawn(&w, "human.glb", &ual, "Jog_Fwd_Loop", .{ .z = -3, .x = -1 }),
    };
    if (reach) |goal| {
        const target = w.spawn(.{ tr.Transform3D{ .pos = goal }, tr.PrevTransform3D{} });
        w.add(walkers[0], armRig(&arm, target));
    }
    const sword = w.spawn(.{ tr.Transform3D{}, tr.PrevTransform3D{}, attach.JointAttachment{ .target = walkers[1], .joint = "wrist.L" } });
    for (0..90) |_| w.update(dt);
    var out: Crowd = .{ .pals = undefined, .shared = anim_lod.stats.shared, .hand = .{}, .attached = w.get(tr.GlobalTransform3D, sword).?.pos };
    for (walkers, &out.pals) |e, *p| p.* = try std.testing.allocator.dupe(u8, paletteBytes(&w, e));
    const md = modelOf(&w, walkers[0]);
    const j = attach.jointIndex(md, "lowerarm02.R").?;
    const g = w.get(tr.GlobalTransform3D, walkers[0]).?.*;
    out.hand = g.pos.add(g.rot.rotate(jointPos(&w, walkers[0], j).mul(g.scale)));
    return out;
}

test "retarget: a retargeted clip is an ordinary clip: level of detail, shared poses, IK and attachments, the same for 0 and 4 workers" {
    var env = try Env.begin();
    defer env.end();
    var plain: [2]Crowd = undefined;
    for ([_]u32{ 0, 4 }, 0..) |workers, i| plain[i] = try runCrowd(&env, workers, null);
    defer for (plain) |c| for (c.pals) |p| std.testing.allocator.free(p);
    for (plain[0].pals, plain[1].pals) |x, y| try std.testing.expectEqualSlices(u8, x, y);
    try std.testing.expect(plain[0].shared >= 1);
    try std.testing.expectEqualSlices(u8, plain[0].pals[0], plain[0].pals[1]);
    try std.testing.expect(!std.mem.eql(u8, plain[0].pals[0], plain[0].pals[3]));
    try std.testing.expect(!std.mem.eql(u8, plain[0].pals[0], plain[0].pals[2]));
    try std.testing.expect(plain[0].attached.sub(plain[1].attached).length() < 1e-6);
    try std.testing.expect(plain[0].attached.y > 0.5 and plain[0].attached.y < 1.8);
    const goal = plain[0].hand.add(Vec3.v(-0.04, 0.07, 0.05));

    var with: [2]Crowd = undefined;
    for ([_]u32{ 0, 4 }, 0..) |workers, i| with[i] = try runCrowd(&env, workers, goal);
    defer for (with) |c| for (c.pals) |p| std.testing.allocator.free(p);
    for (with[0].pals, with[1].pals) |x, y| try std.testing.expectEqualSlices(u8, x, y);
    try std.testing.expect(with[0].hand.sub(goal).length() < 0.02);
    try std.testing.expect(!std.mem.eql(u8, with[0].pals[0], plain[0].pals[0]));
    try std.testing.expectEqualSlices(u8, with[0].pals[3], plain[0].pals[3]);
}

test "retarget: the Inspector notes name the roles and the bone map entries that are missing or wrong, and a changed bone map rebakes the library" {
    var env = try Env.begin();
    defer env.end();
    var s = try Scratch.init();
    defer s.deinit();
    inline for (.{ "human.glb", "character_clips.glb" }) |name| {
        const data = fileio.readFile("examples/anim3d/assets/" ++ name) orelse return error.SkipZigTest;
        defer fileio.alloc.free(data);
        try s.write(name, data);
    }
    try s.write("human.bonemap", ".{}");
    env.loaded.files.setRoot(s.path());
    var w: ecs.World = undefined;
    try newWorld(&w, &env.link, 0);
    defer w.deinit();
    defer anim_lod.deinit();
    const e = spawn(&w, "human.glb", &ual, "Walk_Loop", .{});
    for (0..5) |_| w.update(dt);
    var notes: scene.Notes = .{};
    anim.Animator3D.sceneNotes(w.get(anim.Animator3D, e).?, &w, e, &notes);
    try std.testing.expect(notes.len >= 2);
    try std.testing.expect(notes.all()[0].ok);
    try std.testing.expect(std.mem.find(u8, notes.all()[0].message(), "retargeted from ue to makehuman") != null);
    try std.testing.expect(std.mem.find(u8, notes.all()[1].message(), "jaw") != null);
    for (notes.all()) |n| try std.testing.expect(n.ok);
    const before = env.loaded.clips.stats.retargets;
    const walk_before = try std.testing.allocator.dupe(u8, paletteBytes(&w, e));
    defer std.testing.allocator.free(walk_before);

    try s.write("human.bonemap",
        \\.{
        \\    .guess = true,
        \\    .map = .{
        \\        .{ .role = .hand_l, .joint = "wrist.Q" },
        \\        .{ .role = .upper_arm_r, .joint = "upperarm01.L" },
        \\        .{ .role = .upper_arm_l, .joint = "upperarm01.R" },
        \\    },
        \\    .hips_scale = 1.0,
        \\}
    );
    try std.testing.expect(env.loaded.clips.reloadChanged());
    for (0..5) |_| w.update(dt);
    try std.testing.expectEqual(before + 1, env.loaded.clips.stats.retargets);
    notes = .{};
    anim.Animator3D.sceneNotes(w.get(anim.Animator3D, e).?, &w, e, &notes);
    var saw_unknown = false;
    var saw_side = false;
    for (notes.all()) |n| {
        if (n.ok) continue;
        if (std.mem.find(u8, n.message(), "unknown_joint 'wrist.Q' for hand_l") != null) saw_unknown = true;
        if (std.mem.find(u8, n.message(), "wrong_side 'upperarm01.L' for upper_arm_r") != null) saw_side = true;
    }
    try std.testing.expect(saw_unknown and saw_side);
    try std.testing.expect(!std.mem.eql(u8, walk_before, paletteBytes(&w, e)));
}
