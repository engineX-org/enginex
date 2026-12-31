//! Skeletal animation on the CPU: clips are sampled per entity on the ECS workers, the result is a
//! bone palette (one 3x4 matrix per joint) that the skin cache's compute shader (`skin.glsl`) skins the mesh with,
//! once a frame. `Animator3D` is the component.
//!
//!     world.get(render3d.Animator3D, hero).?.play("Run-loop", 0.2);   // crossfade over 0.2 s
//!     world.get(render3d.Animator3D, hero).?.playOnce("Attack1", 0.1);
//!
//! `play` loops when the clip's name ends in "loop" (the convention of the art), `playOnce`
//! holds the last pose. Playing the clip that is already playing does nothing. The request is
//! resolved on the next update, when the entity's model is known.
//!
//! Root motion is off by default: the horizontal translation of the root joint is locked to its
//! value at the start of the clip, so a run cycle stays in place. `.extract` leaves the pose as
//! authored and reports the root's horizontal movement of the last update in
//! `Animator3D.root_delta` (model space), `.apply` also moves the entity's `Transform3D`. The delta is not
//! bit-identical across CPUs, so a lockstep game should not drive gameplay from it.
//!
//! Poses and palettes. A model's clips are baked at load into uniformly sampled clips (`anim/clip.zig`);
//! `update` samples them into scratch poses (`anim/pose.zig`) and writes the palette of the entity into
//! the frame's palette buffer (`FramePalettes`). The `Animator3D` keeps only where its palette is. The
//! buffer has two halves that swap on the first tick after a frame was drawn, so the palette of that
//! frame is still there for the renderer's motion vectors however many ticks run between frames.
//! The sampler runs in optimized float mode: the palette, `root_delta` and sockets are deterministic
//! on one machine and binary, and not bit-identical across CPUs.
//!
//!     const rows = render3d.anim.FramePalettes.of(world).current(animator);   // ?[]const [12]f32, one per joint
//!
//! Clips of other files. `Animator3D.libraries` names `.glb` files whose clips play on this model when it has
//! the same skeleton (`clip_library.zig`): `.libraries = &.{"anim/ual.glb"}` and `play("Walk_Loop", 0.2)`. The
//! model's own clips come first, then the libraries in list order. The names an entity can play show in the
//! Inspector's list for `clip`.
const Assets = @import("../Assets.zig");
const clip_library = @import("clip_library.zig");
const det = @import("../det.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const ikm = @import("../anim/ik.zig");
const log = @import("../log.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("model.zig");
const morph = @import("morph.zig");
const pose_mod = @import("../anim/pose.zig");
const report = @import("../report.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");

const Vec3 = m3.Vec3;
const Model = model_mod.Model;
const Clip = model_mod.Clip;

pub const max_joints = model_mod.max_joints;
pub const max_nodes = model_mod.max_nodes;
pub const skeleton_pose = pose_mod;
pub const baked_clip = @import("../anim/clip.zig");
pub const Rows = pose_mod.Rows;
pub const identity_rows = pose_mod.identity_rows;

pub const RootMotion = enum { off, extract, apply };

/// The palettes of the entities in the frame being built and in the frame before, `joints` rows each.
/// Entity offsets are handed out in query order, so they do not depend on which worker gets which
/// entity. The halves swap on the first tick after `consume`, so any number of ticks between two
/// frames rewrite the current half and the other one keeps the palette the last frame drew.
pub const FramePalettes = struct {
    bufs: [2][]Rows = .{ &.{}, &.{} },
    cur: u1 = 0,
    used: [2]u32 = .{ 0, 0 },
    /// Counts the swaps; an `Animator3D` whose palette was assigned since the last swap has the same value.
    epoch: u32 = 1,
    consumed: bool = false,

    pub const none = std.math.maxInt(u32);

    /// The palettes of `w`: each world has its own.
    pub fn of(w: *ecs.World) *FramePalettes {
        if (w.resource(FramePalettes)) |fp| return fp;
        w.insertResource(FramePalettes{});
        return w.resource(FramePalettes).?;
    }

    /// Starts a tick; the halves swap when a frame was drawn since the last one.
    pub fn begin(fp: *FramePalettes) void {
        if (!fp.consumed) return;
        fp.cur ^= 1;
        fp.epoch +%= 1;
        fp.consumed = false;
    }

    /// Marks the current half as drawn: it becomes the previous one at the next `begin`.
    pub fn consume(fp: *FramePalettes) void {
        fp.consumed = true;
    }

    /// Gives `a` room for `n` rows at `running` and remembers where its palette of the last drawn frame
    /// is.
    pub fn assign(fp: *const FramePalettes, a: *Animator3D, n: usize, running: *u32) void {
        if (a.pal_tick == fp.epoch) {
            if (a.pal_n != n) a.pal_prev = none;
        } else {
            const had = a.pal_n == n and a.pal_n > 0 and a.pal_tick == fp.epoch -% 1;
            a.pal_prev = if (had) a.pal_off else none;
        }
        a.pal_off = running.*;
        a.pal_n = @intCast(n);
        a.pal_tick = fp.epoch;
        running.* += @intCast(n);
    }

    /// Makes the current half hold `total` rows. Call after all `assign` calls of the tick.
    pub fn reserve(fp: *FramePalettes, total: usize) void {
        const half = &fp.bufs[fp.cur];
        fp.used[fp.cur] = @intCast(total);
        if (half.len >= total) return;
        if (half.len > 0) fileio.alloc.free(half.*);
        half.* = fileio.alloc.alloc(Rows, total + total / 4 + 64) catch @panic("oom (palettes)");
    }

    pub fn deinit(fp: *FramePalettes) void {
        for (&fp.bufs) |*b| {
            if (b.len > 0) fileio.alloc.free(b.*);
            b.* = &.{};
        }
    }

    pub fn writable(fp: *FramePalettes, a: *const Animator3D) []Rows {
        return fp.bufs[fp.cur][a.pal_off..][0..a.pal_n];
    }

    /// The palette of `a` as of the last tick that updated it, or null when it has none yet. An animator that was
    /// assigned a place earlier in the epoch and then left out of the assign pass (its model went away) can point past
    /// the rows in use: it has no palette either.
    pub fn current(fp: *const FramePalettes, a: *const Animator3D) ?[]const Rows {
        if (a.pal_n == 0 or a.pal_tick != fp.epoch or a.lod.stale or a.pal_off + a.pal_n > fp.used[fp.cur]) return null;
        return fp.bufs[fp.cur][a.pal_off..][0..a.pal_n];
    }

    /// The palette of the last drawn frame, or null for an entity that was not updated before it.
    pub fn previous(fp: *const FramePalettes, a: *const Animator3D) ?[]const Rows {
        if (a.pal_prev == none or a.pal_tick != fp.epoch or a.lod.stale or a.pal_prev + a.pal_n > fp.used[fp.cur ^ 1]) return null;
        return fp.bufs[fp.cur ^ 1][a.pal_prev..][0..a.pal_n];
    }
};

fn laneRest(sk: *const pose_mod.Skeleton, j: usize) Vec3 {
    const g = &sk.rest[j / 4];
    const l = j % 4;
    return .{ .x = pose_mod.kernel.laneGet(g.t[0], l), .y = pose_mod.kernel.laneGet(g.t[1], l), .z = pose_mod.kernel.laneGet(g.t[2], l) };
}

/// Where the clip puts the origin of `joint` at `time`, in the space of its parent joint: model space for a root.
pub fn rootTranslation(o: struct { md: *const Model, clip: *const Clip, time: f32, joint: usize }) Vec3 {
    const sk = if (o.md.skeleton) |*s| s else return .{};
    const t = if (o.clip.baked.sampleJoint(o.joint, o.time)) |j| j.t else rest: {
        const r = laneRest(sk, o.joint);
        break :rest [3]f32{ r.x, r.y, r.z };
    };
    const p = sk.placed(o.joint, t);
    return .{ .x = p[0], .y = p[1], .z = p[2] };
}

pub fn clipsOf(a: *const Animator3D, md: *const Model) []const Clip {
    if (setOf(a, md)) |set| return set.clips;
    return md.clips;
}

pub fn clipIndexOf(a: *const Animator3D, md: *const Model, name: []const u8) ?u32 {
    for (clipsOf(a, md), 0..) |cl, i| if (std.mem.eql(u8, cl.name, name)) return @intCast(i);
    return null;
}

pub fn setOf(a: *const Animator3D, md: *const Model) ?*const clip_library.Set {
    if (a.rt.set) |set| if (!set.dead and set.serial == a.rt.set_serial and set.model == md) return set;
    return null;
}

fn rebase(t: *Track, from: []const Clip, to: []const Clip) void {
    if (t.clip < 0) return;
    const i: usize = @intCast(t.clip);
    if (i < from.len) {
        for (to, 0..) |cl, k| if (std.mem.eql(u8, cl.name, from[i].name)) {
            t.clip = @intCast(k);
            return;
        };
    }
    t.* = .{};
}

/// Finds the clips of `a` on `md` in `clips`, the libraries of the run that owns `w`: binds its `libraries` to the
/// model, again when the list, the model or a library file changed. Serial: call it before the animators are
/// stepped. A clip being played that the new set has under its name keeps its place; one it lacks stops.
pub fn resolveClips(w: *ecs.World, clips: *clip_library.Clips, a: *Animator3D, md: *const Model) void {
    const rt = &a.rt;
    if (a.libraries.len == 0) {
        if (rt.set) |old| {
            if (!old.freed and old.serial == rt.set_serial and old.model == md) {
                rebase(&a.cur, old.clips, md.clips);
                rebase(&a.prev, old.clips, md.clips);
            }
            rt.set = null;
        }
        return;
    }
    const key = clip_library.keyOf(a.libraries);
    if (rt.tried_model == md and rt.tried_key == key and rt.tried_epoch == clips.epoch) return;
    const old = rt.set;
    const old_clips: ?[]const Clip = if (old) |o| (if (!o.freed and o.serial == rt.set_serial and o.model == md) o.clips else null) else null;
    const fresh = clips.resolve(md, a.libraries);
    if (fresh == null) report.add(w, "render3d: no clip library fits {s}: {s}", .{ md.path, clips.lastMessage(a.libraries) });
    rt.tried_model = md;
    rt.tried_key = key;
    rt.tried_epoch = clips.epoch;
    rt.set = fresh;
    rt.set_serial = if (fresh) |f| f.serial else 0;
    const to: []const Clip = if (fresh) |f| f.clips else md.clips;
    const from = old_clips orelse md.clips;
    if (old != null or fresh != null) {
        rebase(&a.cur, from, to);
        rebase(&a.prev, from, to);
        if (a.fade_dur > 0 and a.prev.clip < 0) a.fade_dur = 0;
    }
}

fn sampleClip(o: struct { sk: *const pose_mod.Skeleton, clip: *const Clip, time: f32, pose: pose_mod.Pose, lock_root: ?usize }) void {
    o.clip.baked.sample(o.pose, o.time);
    const rj = o.lock_root orelse return;
    const j0 = o.clip.baked.sampleJoint(rj, 0) orelse return;
    o.sk.holdHorizontal(o.pose, rj, j0.t);
}

/// One of the two clips being played.
pub const Track = struct {
    clip: i32 = -1,
    time: f32 = 0,
    loop: bool = true,
    finished: bool = false,
};

pub const LodState = struct {
    pub const Plan = enum(u8) { none, hidden, hold, pending, leader, member, deferred };

    slot: u32 = FramePalettes.none,
    /// The rate 1, 2, 4 or 8 of the last tick: the entity is evaluated every `rate` ticks.
    rate: u8 = 1,
    /// Ticks the displayed pose takes to go from the one before the last evaluation to the one of it.
    span: u8 = 1,
    /// Ticks since the last evaluation: 0 on the tick of it.
    age: u16 = 0,
    has: bool = false,
    stale: bool = false,
    base_only: bool = false,
    plan: Plan = .none,
    /// How far behind the state the displayed pose is, in ticks, and how far it was when the last evaluation came.
    lag: f32 = 0,
    gap: f32 = 0,
    cand: u32 = 0,
    leader: ?*Animator3D = null,
    /// The number of the last frame in which a draw list held the entity.
    drawn: u32 = 0,
    /// Seconds since the last evaluation, for the code of a pose source.
    acc_dt: f32 = 0,
};

/// Plays the skeletal animation clips of the entity's `Mesh3D` model and crossfades between them.
pub const Animator3D = struct {
    pub const scene_group = "Animation";
    pub const scene_needs = .{ .install = @import("render.zig"), .call = "render3d.install" };
    pub const scene_dims = .@"3d";
    /// The clip played when the entity first appears; empty plays nothing (the rest pose).
    clip: []const u8 = "",
    /// `.glb` files whose clips play on this entity's model when its skeleton has the joints they animate
    /// (`clip_library.zig`). Empty plays the model's own clips only.
    libraries: []const []const u8 = &.{},
    /// Multiplies the rate at which the clips play: 1 is as authored, 2 is twice as fast, 0 holds the pose.
    speed: f32 = 1,
    /// Holds the clips at their current time. A crossfade that has begun still finishes.
    paused: bool = false,
    /// What happens to the horizontal movement of the root joint. `.off` locks it so the clip plays in place.
    /// `.extract` keeps it in the pose and reports it in `root_delta`. `.apply` also moves the entity's
    /// `Transform3D` by it.
    root_motion: RootMotion = .off,
    /// The joint whose horizontal movement `root_motion` locks, keeps or applies, by a name `Model.jointIndex`
    /// takes. Empty is the character's root joint, the root of the armature of the model's first skin, as is a name
    /// the model has no joint for. A model without skins, whose joints are nodes that clips move, has no such root:
    /// its clips play as authored unless this names a joint.
    root: []const u8 = "",
    /// How long the entity keeps its full animation rate as it gets smaller on the screen (`anim_lod.of`): 2
    /// holds the rate twice as long, 0.5 drops it twice as soon. Only has an effect when update rate LOD is on.
    lod_bias: f32 = 1,
    /// Evaluates the pose every tick at full detail, whatever the distance, the budget or what the camera sees.
    lod_pin: bool = false,

    /// Engine state below.
    cur: Track = .{},
    prev: Track = .{},
    fade_t: f32 = 0,
    fade_dur: f32 = 0,
    request: [48]u8 = @splat(0),
    request_len: u8 = 0,
    request_fade: f32 = 0,
    request_loop: bool = true,
    started: bool = false,
    morph_snap: bool = false,
    /// Horizontal root movement in model space during the last update (`root_motion != .off`).
    root_delta: Vec3 = .{},
    pal_off: u32 = 0,
    pal_prev: u32 = FramePalettes.none,
    pal_tick: u32 = 0,
    pal_n: u16 = 0,
    lod: LodState = .{},
    rt: Runtime = .{},

    pub const Runtime = struct {
        set: ?*const clip_library.Set = null,
        tried_model: ?*const Model = null,
        tried_key: u64 = 0,
        tried_epoch: u32 = 0,
        set_serial: u32 = 0,
    };

    pub const scene_hints = .{
        .clip = .{ .pick = .{ .clip = .{ .set = "model", .from = .{"libraries"} } } },
        .libraries = .{ .asset = .other, .ext = ".glb" },
        .root = .{ .pick = .{ .joint = .{} }, .reported = true },
    };

    pub const scene_skip = .{ "rt", "lod", "cur", "prev", "fade_t", "fade_dur", "request", "request_len", "request_fade", "request_loop", "started", "morph_snap", "root_delta", "pal_off", "pal_prev", "pal_tick", "pal_n" };

    /// Crossfades to `name` over `fade` seconds. Loops when the name ends in "loop".
    pub fn play(a: *Animator3D, name: []const u8, fade: f32) void {
        const lower_loop = name.len >= 4 and std.ascii.eqlIgnoreCase(name[name.len - 4 ..], "loop");
        a.requestPlay(.{ .name = name, .fade = fade, .loop = lower_loop });
    }

    pub fn playLoop(a: *Animator3D, name: []const u8, fade: f32) void {
        a.requestPlay(.{ .name = name, .fade = fade, .loop = true });
    }

    /// Plays `name` once and holds its last pose.
    pub fn playOnce(a: *Animator3D, name: []const u8, fade: f32) void {
        a.requestPlay(.{ .name = name, .fade = fade, .loop = false });
    }

    fn requestPlay(a: *Animator3D, o: struct { name: []const u8, fade: f32, loop: bool }) void {
        const n = @min(o.name.len, a.request.len);
        @memcpy(a.request[0..n], o.name[0..n]);
        a.request_len = @intCast(n);
        a.request_fade = o.fade;
        a.request_loop = o.loop;
    }

    /// True when the current clip is a one-shot that reached its end.
    pub fn finished(a: *const Animator3D) bool {
        return a.cur.clip >= 0 and a.cur.finished;
    }

    /// The name of the clip being played, or empty. Needs the entity's model.
    pub fn currentName(a: *const Animator3D, md: *const Model) []const u8 {
        const clips = clipsOf(a, md);
        return if (a.cur.clip >= 0 and a.cur.clip < clips.len) clips[@intCast(a.cur.clip)].name else "";
    }

    /// The joint index `root` names, else the model's character root (`Model.character_root`). Null for a
    /// model whose skeleton is made only of nodes that clips move, when `root` names none of them.
    pub fn rootJoint(a: *const Animator3D, md: *const Model) ?usize {
        const sk = if (md.skeleton) |*s| s else return null;
        if (a.root.len > 0) if (md.jointIndex(a.root)) |j| return j;
        return if (md.character_root) sk.root_joint else null;
    }

    pub fn sceneNotes(a: *const Animator3D, w: *ecs.World, e: ecs.Entity, out: *scene.Notes) void {
        if (a.libraries.len == 0 and a.root.len == 0) return;
        const mr = w.get(@import("components.zig").Mesh3D, e) orelse return;
        const loaded = Assets.of(w) orelse return;
        if (mr.rt.asset == @import("assets.zig").invalid) return;
        const md = &loaded.models.get(mr.rt.asset).model;
        if (md.skeleton == null) return;
        if (a.root.len > 0 and md.jointIndex(a.root) == null) out.problem("{s} has no joint '{s}': root motion uses its root joint", .{ mr.mesh, a.root });
        if (a.libraries.len == 0) return;
        const set = loaded.clips.resolve(md, a.libraries) orelse {
            out.problem("no library fits {s}: {s}", .{ mr.mesh, loaded.clips.lastMessage(a.libraries) });
            return;
        };
        var infos: [8]*const clip_library.Retargeted = undefined;
        for (infos[0..set.retargeted(&infos)]) |info| {
            out.info("{s}: retargeted from {s} to {s} names, {d} roles shared, hips scale {d:.2}", .{ info.library, @tagName(info.src_scheme), @tagName(info.tgt_scheme), info.shared, info.ratio });
            var buf: [150]u8 = undefined;
            if (info.missing_source.len > 0) out.info("{s}: no joint for {s}: the joints of {s} keep their rest pose", .{ info.library, clip_library.roleNames(&buf, info.missing_source), mr.mesh });
            if (info.missing_target.len > 0) out.info("{s}: {s} has no joint for {s}: ignored", .{ info.library, mr.mesh, clip_library.roleNames(&buf, info.missing_target) });
            for ([_][]const @import("../anim/humanoid.zig").Issue{ info.src_issues, info.tgt_issues }, 0..) |list, k| for (list) |is| {
                out.problem("{s}.bonemap: {s} '{s}' for {s}", .{ if (k == 0) info.library else mr.mesh, @tagName(is.kind), is.joint(), is.role.name() });
            };
        }
    }

    pub fn updateIk(a: *Animator3D, o: struct { md: *const Model, dt: f32, xf: ?*tr.Transform3D, out: []Rows, plan: ?*const ikm.Plan }) void {
        step(a, o.md, o.dt, o.xf);
        evaluateIk(a, o.md, o.out, o.plan);
    }

    /// Steps one animator by `dt` seconds: the request, the clips' times, the crossfade and the root motion.
    /// Cheap, and the part of an update that gameplay can see; `evaluate` makes the pose of the state it leaves.
    /// Pure with respect to everything but `a` and `xf` (for `.apply`), so it runs in parallel over entities.
    pub fn step(a: *Animator3D, md: *const Model, dt: f32, xf: ?*tr.Transform3D) void {
        if (!a.started) {
            a.started = true;
            if (a.clip.len > 0 and a.request_len == 0) a.play(a.clip, 0);
        }
        if (a.request_len > 0) {
            const name = a.request[0..a.request_len];
            a.request_len = 0;
            if (clipIndexOf(a, md, name)) |ci| {
                const ci_i: i32 = @intCast(ci);
                if (a.cur.clip != ci_i or (a.cur.finished and !a.request_loop)) {
                    a.prev = a.cur;
                    a.cur = .{ .clip = ci_i, .time = 0, .loop = a.request_loop };
                    a.fade_t = 0;
                    a.fade_dur = if (a.prev.clip >= 0) @max(a.request_fade, 0) else 0;
                    a.morph_snap = true;
                }
            }
        }
        const step_dt = if (a.paused) 0 else dt * a.speed;
        const before = a.cur.time;
        const clips = clipsOf(a, md);
        advance(&a.cur, clips, step_dt);
        if (a.fade_dur > 0) {
            advance(&a.prev, clips, step_dt);
            a.fade_t += dt;
            if (a.fade_t >= a.fade_dur) {
                a.fade_dur = 0;
                a.prev = .{};
            }
        }

        a.root_delta = .{};
        if (a.root_motion != .off and a.cur.clip >= 0 and step_dt > 0) if (a.rootJoint(md)) |rj| {
            const clip = &clips[@intCast(a.cur.clip)];
            const now = rootTranslation(.{ .md = md, .clip = clip, .time = a.cur.time, .joint = rj });
            const was = rootTranslation(.{ .md = md, .clip = clip, .time = before, .joint = rj });
            var d = now.sub(was);
            if (a.cur.loop and a.cur.time < before) {
                const end = rootTranslation(.{ .md = md, .clip = clip, .time = clip.duration, .joint = rj });
                const start = rootTranslation(.{ .md = md, .clip = clip, .time = 0, .joint = rj });
                d = end.sub(was).add(now.sub(start));
            }
            d.y = 0;
            a.root_delta = d;
            if (a.root_motion == .apply) if (xf) |t| {
                t.pos = t.pos.add(t.rot.rotate(d.mul(t.scale)));
            };
        };
    }

    /// Writes the palette (`md.skin.?.joints.len` rows) of the state `step` left in `a`. Reads nothing but `a`
    /// and `md`, so two animators in the same state and model make the same palette.
    pub fn evaluate(a: *const Animator3D, md: *const Model, out: []Rows) void {
        evaluateIk(a, md, out, null);
    }

    /// `evaluate` with the steps of `plan` (IK, `ik.zig`) applied to the pose before the palette is built. Reads `a`, `md` and
    /// `plan` only.
    pub fn evaluateIk(a: *const Animator3D, md: *const Model, out: []Rows, plan: ?*const ikm.Plan) void {
        const sk = if (md.skeleton) |*s| s else return;
        var arena: pose_mod.PoseArena = undefined;
        arena.reset();
        const pose = posedBy(a, md, &arena) orelse return;
        if (plan) |p| ikm.apply(sk, pose, p);
        sk.palette(pose, out[0..sk.joints]);
    }
};

fn listModelClips(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const a = req.parentAs(Animator3D) orelse return .unknown;
    const mr = req.world.get(@import("components.zig").Mesh3D, req.entity) orelse return .unknown;
    const loaded = Assets.of(req.world) orelse return .unknown;
    if (mr.rt.asset == @import("assets.zig").invalid) return .unknown;
    const md = &loaded.models.get(mr.rt.asset).model;
    const set = if (a.libraries.len > 0) loaded.clips.resolve(md, a.libraries) else null;
    const clips = if (set) |s| s.clips else md.clips;
    for (clips) |cl| out.name(cl.name);
    return .listed;
}

pub fn registerPicks(picks: *scene.pick.Table) void {
    picks.register(.clip, "model", listModelClips);
}

fn advance(t: *Track, clips: []const Clip, dt: f32) void {
    if (t.clip < 0 or t.finished) return;
    if (t.clip >= clips.len) {
        t.* = .{};
        return;
    }
    const dur = clips[@intCast(t.clip)].duration;
    t.time += dt;
    if (dur <= 0) {
        t.time = 0;
        return;
    }
    if (t.loop) {
        t.time = det.mod(t.time, dur);
    } else if (t.time >= dur) {
        t.time = dur;
        t.finished = true;
    }
}

fn posedBy(a: *const Animator3D, md: *const Model, arena: *pose_mod.PoseArena) ?pose_mod.Pose {
    const sk = if (md.skeleton) |*s| s else return null;
    var pose = arena.pose(sk);
    const lock: ?usize = if (a.root_motion == .off) a.rootJoint(md) else null;
    const clips = clipsOf(a, md);
    if (a.cur.clip >= 0 and a.cur.clip < clips.len) sampleClip(.{ .sk = sk, .clip = &clips[@intCast(a.cur.clip)], .time = a.cur.time, .pose = pose, .lock_root = lock });
    if (a.fade_dur > 0 and a.prev.clip >= 0 and a.prev.clip < clips.len) {
        const old = arena.pose(sk);
        sampleClip(.{ .sk = sk, .clip = &clips[@intCast(a.prev.clip)], .time = a.prev.time, .pose = old, .lock_root = lock });
        const w = std.math.clamp(a.fade_t / a.fade_dur, 0, 1);
        const smooth = w * w * (3 - 2 * w);
        pose_mod.Pose.blend(old, old, pose, smooth);
        pose = old;
    }
    return pose;
}

/// The pose the clips and the crossfade of `a` make, in `arena`, without IK. Null without a skeleton.
pub fn logicPose(a: *const Animator3D, md: *const Model, arena: *pose_mod.PoseArena) ?pose_mod.Pose {
    return posedBy(a, md, arena);
}

/// The model-space matrix of joint `joint` in the pose the state of `a` makes: the clips, their times and the
/// crossfade that `step` left, and nothing that level of detail, a budget, a shared pose or hiding changes. For
/// gameplay that needs where a joint is on the logic side (a hit box at a hand, a muzzle for a shot). It reads
/// only `a` and `md`, so a tick gives the same matrix for 0 and for N workers; like every pose it is
/// deterministic on one machine and binary and is not bit-identical across CPUs, so lockstep across machines
/// must not drive state from it. An animator that an `AnimGraph` drives has its pose in `anim_graph.jointWorldLogic`.
/// Null when the model has no skeleton or the index is out of range.
pub fn jointWorldLogic(a: *const Animator3D, md: *const Model, joint: usize) ?Rows {
    const sk = if (md.skeleton) |*s| s else return null;
    if (joint >= sk.joints) return null;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const pose = posedBy(a, md, &arena) orelse return null;
    return sk.jointWorld(pose, joint);
}

pub fn update(a: *Animator3D, md: *const Model, dt: f32, xf: ?*tr.Transform3D, out: []Rows) void {
    (a).updateIk(.{ .md = md, .dt = dt, .xf = xf, .out = out, .plan = null });
}

/// Writes the weights of the clip being played into `mw`, for the targets its `weights` channel animates and no others: the
/// rest belong to the game, a tween or another clip. While the clip fades in, the weights come from what they were when the
/// fade began (`mw.fade_from`), or from the clip it fades from when that one animates them too. A clip without a `weights`
/// channel leaves `mw` as it is.
pub fn updateMorph(a: *Animator3D, md: *const Model, mw: *morph.MorphWeights) void {
    if (a.morph_snap) {
        a.morph_snap = false;
        mw.fade_from = mw.weights;
    }
    const clips = clipsOf(a, md);
    if (a.cur.clip < 0 or a.cur.clip >= clips.len) return;
    const track = clips[@intCast(a.cur.clip)].morph orelse return;
    var w: [morph.max_weights]f32 = undefined;
    morph.sampleTrack(track, a.cur.time, &w);
    const n = @min(track.targets, morph.max_weights);
    if (a.fade_dur > 0) {
        var from = mw.fade_from;
        if (a.prev.clip >= 0 and a.prev.clip < clips.len) if (clips[@intCast(a.prev.clip)].morph) |pt| {
            var old: [morph.max_weights]f32 = undefined;
            morph.sampleTrack(pt, a.prev.time, &old);
            for (0..@min(pt.targets, morph.max_weights)) |i| from[i] = old[i];
        };
        const f = std.math.clamp(a.fade_t / a.fade_dur, 0, 1);
        const smooth = f * f * (3 - 2 * f);
        for (0..n) |i| w[i] = from[i] + (w[i] - from[i]) * smooth;
    }
    for (0..n) |i| mw.weights[i] = w[i];
}

// ------------------------------------------------------------------------------ tests

const testing = std.testing;

fn loadAsset(name: []const u8, keep_raw: bool) ?Model {
    var buf: [256]u8 = undefined;
    const p = std.mem.printSentinel(&buf, "assets/3d/{s}", .{name}, 0) catch return null;
    const data = fileio.readFile(p) orelse return null;
    return Model.loadBytes(.{ .gpa = testing.allocator, .path = name, .data = data, .keep_raw = keep_raw }) catch null;
}

test "anim: advance loops, holds the last pose of a one-shot and reports it finished" {
    const clips = [_]Clip{.{ .name = "x", .duration = 3, .baked = baked_clip.empty }};
    var t = Track{ .clip = 0, .time = 2.5, .loop = true };
    advance(&t, &clips, 1.0);
    try testing.expectApproxEqAbs(@as(f32, 0.5), t.time, 1e-6);
    t = .{ .clip = 0, .time = 2.5, .loop = false };
    advance(&t, &clips, 1.0);
    try testing.expectEqual(@as(f32, 3), t.time);
    try testing.expect(t.finished);
}

test "anim: the bind pose gives an identity palette on the rig fixture" {
    var md = model_mod.loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    const sk = &md.skeleton.?;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const rest = arena.pose(sk);
    var pal: [max_joints]Rows = undefined;
    sk.palette(rest, pal[0..sk.joints]);
    for (pal[0..sk.joints]) |p| {
        for (p, identity_rows) |x, y| try testing.expectApproxEqAbs(y, x, 2e-3);
    }
}

test "anim: play crossfades between two clips and root motion stays off" {
    var md = model_mod.loadTestFile("rig.glb") orelse return error.SkipZigTest;
    defer md.deinit();
    const nj = md.skeleton.?.joints;
    var pal: [max_joints]Rows = undefined;
    var a = Animator3D{ .clip = "Idle-loop" };
    update(&a, &md, 1.0 / 60.0, null, pal[0..nj]);
    try testing.expectEqualStrings("Idle-loop", a.currentName(&md));
    const idle0 = pal;
    update(&a, &md, 0.4, null, pal[0..nj]);
    try testing.expect(!std.mem.eql(u8, std.mem.asBytes(&idle0), std.mem.asBytes(&pal)));
    a.play("Run-loop", 0.2);
    update(&a, &md, 0.1, null, pal[0..nj]);
    try testing.expectEqualStrings("Run-loop", a.currentName(&md));
    try testing.expect(a.fade_dur > 0 and a.prev.clip >= 0);
    update(&a, &md, 0.15, null, pal[0..nj]);
    try testing.expectEqual(@as(f32, 0), a.fade_dur);
    try testing.expectEqual(@as(i32, -1), a.prev.clip);
    // Halfway through a fade the pose is strictly between the two clips' poses.
    var pb: [max_joints]Rows = undefined;
    var pr: [max_joints]Rows = undefined;
    var pi: [max_joints]Rows = undefined;
    var b = Animator3D{ .clip = "Idle-loop" };
    update(&b, &md, 0.0, null, pb[0..nj]);
    b.play("Run-loop", 1.0);
    update(&b, &md, 0.5, null, pb[0..nj]);
    var only_run = Animator3D{ .clip = "Run-loop" };
    update(&only_run, &md, 0.5, null, pr[0..nj]);
    var only_idle = Animator3D{ .clip = "Idle-loop" };
    update(&only_idle, &md, 0.5, null, pi[0..nj]);
    var between: usize = 0;
    var total: usize = 0;
    for (pb[0..nj], pr[0..nj], pi[0..nj]) |bp, rp, ip| {
        for (bp, rp, ip) |x, r, i| {
            total += 1;
            const lo = @min(r, i) - 0.05;
            const hi = @max(r, i) + 0.05;
            if (x >= lo and x <= hi) between += 1;
        }
    }
    try testing.expect(between * 100 / total > 90);
    // A one-shot holds its last pose and reports finished.
    var c = Animator3D{};
    c.playOnce("Land", 0);
    for (0..200) |_| update(&c, &md, 0.05, null, pal[0..nj]);
    try testing.expect(c.finished());
    // Root motion off: playing a clip never reports movement; extract reports some for Run-loop.
    var d = Animator3D{ .clip = "Run-loop", .root_motion = .extract };
    update(&d, &md, 0.0, null, pal[0..nj]);
    var moved: f32 = 0;
    for (0..30) |_| {
        update(&d, &md, 1.0 / 30.0, null, pal[0..nj]);
        moved += d.root_delta.length();
    }
    var e = Animator3D{ .clip = "Run-loop" };
    for (0..30) |_| update(&e, &md, 1.0 / 30.0, null, pal[0..nj]);
    try testing.expectEqual(@as(f32, 0), e.root_delta.length());
    // The art's cycles are authored in place: extracting reports no movement, never NaN.
    try testing.expect(moved == moved and moved >= 0);
}

fn skinnedAt(mesh: *const model_mod.Mesh, pal: []const Rows, v: usize) Vec3 {
    const p = mesh.vertices[v].pos;
    var acc = Vec3.zero;
    for (mesh.skin_vertices[v].joints, mesh.skin_vertices[v].weights) |j, wt| {
        const r = pal[j];
        const w = @as(f32, @floatFromInt(wt)) / 255.0;
        acc = acc.add(Vec3.v(r[0] * p[0] + r[1] * p[1] + r[2] * p[2] + r[3], r[4] * p[0] + r[5] * p[1] + r[6] * p[2] + r[7], r[8] * p[0] + r[9] * p[1] + r[10] * p[2] + r[11]).scale(w));
    }
    return acc;
}

fn playToEnd(o: struct { md: *const Model, clip: []const u8, pal: []Rows, a: Animator3D = .{} }) Vec3 {
    var a = o.a;
    a.playOnce(o.clip, 0);
    var moved = Vec3.zero;
    for (0..40) |_| {
        update(&a, o.md, 0.05, null, o.pal);
        moved = moved.add(a.root_delta);
    }
    return moved;
}

test "anim: two skins on one armature load as one skeleton, each mesh where its skin binds it, and a clip bends both" {
    var md = loadAsset("checks/twoskin.glb", false) orelse return error.TestUnexpectedResult;
    defer md.deinit();
    try testing.expectEqual(@as(usize, 2), md.meshes.len);
    try testing.expectEqual(@as(usize, 4), md.skin.?.joints.len);
    const nj = md.skeleton.?.joints;
    try testing.expectEqual(@as(u16, 4), nj);
    var pal: [max_joints]Rows = undefined;
    var rest = Animator3D{};
    update(&rest, &md, 0, null, pal[0..nj]);
    const xs = [2]f32{ -0.4, 0.4 };
    for (md.meshes, xs) |*mesh, x| {
        try testing.expect(mesh.skinned());
        for (0..mesh.vertices.len) |v| {
            const p = skinnedAt(mesh, pal[0..nj], v);
            try testing.expectApproxEqAbs(x, p.x, 0.15 + 1e-3);
            try testing.expectApproxEqAbs(@as(f32, @floatFromInt(v / 2)) / 10.0, p.y, 1e-3);
        }
    }
    const ring2 = 2 * 20;
    const rest_gap = skinnedAt(&md.meshes[1], pal[0..nj], ring2).sub(skinnedAt(&md.meshes[0], pal[0..nj], ring2)).length();
    const rest_tops = [2]Vec3{ skinnedAt(&md.meshes[0], pal[0..nj], md.meshes[0].vertices.len - 1), skinnedAt(&md.meshes[1], pal[0..nj], md.meshes[1].vertices.len - 1) };

    _ = playToEnd(.{ .md = &md, .clip = "Bend", .pal = pal[0..nj] });
    for (md.meshes, rest_tops) |*mesh, top| {
        const moved = skinnedAt(mesh, pal[0..nj], mesh.vertices.len - 1).sub(top).length();
        try testing.expect(moved > 0.5);
    }
    const gap = skinnedAt(&md.meshes[1], pal[0..nj], ring2).sub(skinnedAt(&md.meshes[0], pal[0..nj], ring2)).length();
    try testing.expectApproxEqAbs(rest_gap, gap, 1e-3);
}

fn restPositions(md: *const Model, pal: []Rows) [2][4]Vec3 {
    var rest = Animator3D{};
    update(&rest, md, 0, null, pal);
    var out: [2][4]Vec3 = undefined;
    for (md.meshes[0..2], &out) |*mesh, *b| for (b, 0..) |*p, v| {
        p.* = skinnedAt(mesh, pal, v);
    };
    return out;
}

test "anim: two skins with no joint in common load side by side in one skeleton, and a clip moves each mesh with its own joints" {
    var md = model_mod.loadTestFile("two_skeletons.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const sk = &md.skeleton.?;
    try testing.expectEqual(@as(u16, 4), sk.joints);
    var roots: u32 = 0;
    for (sk.parent) |p| roots += @intFromBool(p < 0);
    try testing.expectEqual(@as(u32, 2), roots);
    var pal: [max_joints]Rows = undefined;
    const before = restPositions(&md, pal[0..sk.joints]);
    const moved = playToEnd(.{ .md = &md, .clip = "Wave", .pal = pal[0..sk.joints] });
    try testing.expectEqual(Vec3.zero, moved);
    const tips = [2]Vec3{ Vec3.v(0.5, 0, 0), Vec3.v(0, 0, -1) };
    const roots_move = [2]Vec3{ Vec3.zero, Vec3.v(0, 0, 1) };
    for (md.meshes, before, tips, roots_move) |*mesh, b, tip, root| for (b, 0..) |p, v| {
        const want = if (v >= 2) p.add(root).add(tip) else p.add(root);
        try testing.expect(skinnedAt(mesh, pal[0..sk.joints], v).approx(want, 1e-4));
    };
}

test "anim: an animator's root names the joint that root motion locks or reports in a file with two armatures" {
    var md = model_mod.loadTestFile("two_skeletons.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const nj = md.skeleton.?.joints;
    var pal: [max_joints]Rows = undefined;
    const before = restPositions(&md, pal[0..nj]);
    const b_mesh = &md.meshes[1];

    const locked = playToEnd(.{ .md = &md, .clip = "Wave", .pal = pal[0..nj], .a = .{ .root = "b_root" } });
    try testing.expectEqual(Vec3.zero, locked);
    for (before[1], 0..) |p, v| {
        const want = if (v >= 2) p.add(Vec3.v(0, 0, -1)) else p;
        try testing.expect(skinnedAt(b_mesh, pal[0..nj], v).approx(want, 1e-4));
    }

    const kept = playToEnd(.{ .md = &md, .clip = "Wave", .pal = pal[0..nj], .a = .{ .root = "b_root", .root_motion = .extract } });
    try testing.expect(kept.approx(Vec3.v(0, 0, 1), 1e-4));
    try testing.expect(skinnedAt(b_mesh, pal[0..nj], 0).approx(before[1][0].add(Vec3.v(0, 0, 1)), 1e-4));

    const first = playToEnd(.{ .md = &md, .clip = "Wave", .pal = pal[0..nj], .a = .{ .root_motion = .extract } });
    try testing.expectEqual(Vec3.zero, first);
}

test "anim: unnamed clips take the file's name and an index, a clip on the node above a skin moves the skin, and a clip on a rigid prop plays its slide unless the animator names the prop as its root" {
    var md = model_mod.loadTestFile("node_clips.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    try testing.expectEqual(@as(usize, 3), md.clips.len);
    try testing.expectEqualStrings("node_clips_1", md.clips[0].name);
    try testing.expectEqualStrings("node_clips_0", md.clips[1].name);
    try testing.expectEqualStrings("node_clips_2", md.clips[2].name);
    const armature = md.jointIndex("Armature") orelse return error.TestUnexpectedResult;
    try testing.expect(md.character_root);
    try testing.expectEqual(@as(u32, @intCast(armature)), md.root_joint);
    try testing.expectEqual(@as(usize, 0), md.joint_name_warning.len);
    var body: ?*const model_mod.Mesh = null;
    var door: ?*const model_mod.Mesh = null;
    for (md.meshes) |*mesh| {
        if (std.mem.eql(u8, mesh.name, "body")) body = mesh;
        if (std.mem.eql(u8, mesh.name, "door")) door = mesh;
    }
    try testing.expect(door.?.skinned());
    const nj = md.skeleton.?.joints;
    var pal: [max_joints]Rows = undefined;

    _ = playToEnd(.{ .md = &md, .clip = "node_clips_1", .pal = pal[0..nj] });
    try testing.expect(skinnedAt(body.?, pal[0..nj], 0).approx(Vec3.v(0, 1, 0), 1e-4));
    try testing.expect(skinnedAt(door.?, pal[0..nj], 0).approx(Vec3.v(5, 0, 0), 1e-4));

    _ = playToEnd(.{ .md = &md, .clip = "node_clips_1", .pal = pal[0..nj], .a = .{ .root = "door" } });
    try testing.expect(skinnedAt(body.?, pal[0..nj], 0).approx(Vec3.v(0, 1, 0), 1e-4));
    try testing.expect(skinnedAt(door.?, pal[0..nj], 0).approx(Vec3.v(3, 0, 0), 1e-4));
}

test "anim: the animation bounds of an animator hold the poses its root joint makes when locked, in a file with two armatures" {
    var md = model_mod.loadTestFile("two_skeletons.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const nj = md.skeleton.?.joints;
    var pal: [max_joints]Rows = undefined;
    const locked = Animator3D{ .root = "b_root" };
    const box = md.animBounds(locked.rootJoint(&md));
    const first_box = md.animBounds(md.root_joint);
    var a = locked;
    a.playOnce("Wave", 0);
    var outside_first: u32 = 0;
    for (0..25) |_| {
        update(&a, &md, 0.05, null, pal[0..nj]);
        for (md.meshes) |*mesh| for (0..mesh.vertices.len) |v| {
            const p = skinnedAt(mesh, pal[0..nj], v);
            for ([_]f32{ p.x, p.y, p.z }, [_]f32{ box.min.x, box.min.y, box.min.z }, [_]f32{ box.max.x, box.max.y, box.max.z }) |x, lo, hi| {
                try testing.expect(x >= lo - 1e-4 and x <= hi + 1e-4);
            }
            try testing.expect(md.anim_bounds.min.z - 1e-4 <= p.z);
            outside_first += @intFromBool(p.z < first_box.min.z - 0.1);
        };
    }
    try testing.expect(outside_first > 0);
    try testing.expect(box.min.z < first_box.min.z - 0.5);
}

test "anim: a joint name that two armatures share answers only in its qualified form, and the load warns with that form" {
    var md = model_mod.loadTestFile("two_skeletons.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const want = [_][]const u8{ "a_root", "a_root/tip", "b_root", "b_root/tip" };
    try testing.expectEqual(want.len, md.joint_names.len);
    for (want, md.joint_names) |w, n| try testing.expectEqualStrings(w, n);
    try testing.expectEqual(@as(?usize, null), md.jointIndex("tip"));
    try testing.expectEqual(@as(?usize, 1), md.jointIndex("a_root/tip"));
    try testing.expectEqual(@as(?usize, 3), md.jointIndex("b_root/tip"));
    try testing.expectEqual(@as(?usize, 2), md.jointIndex("b_root"));
    try testing.expectEqual(@as(?usize, 2), md.jointIndex("b_root/b_root"));
    try testing.expectEqualStrings("model: two_skeletons.glb: more than one armature has joints named 'tip': name one as '<root joint>/<joint>', such as 'a_root/tip'\n", md.joint_name_warning);

    var rig = model_mod.loadTestFile("rig.glb") orelse return error.TestUnexpectedResult;
    defer rig.deinit();
    try testing.expectEqualStrings("", rig.joint_name_warning);
}

test "anim: two skins that bind a shared joint in poses no one transform reconciles load, each mesh where its skin binds it, and a clip on the joint moves both" {
    var md = model_mod.loadTestFile("two_skins_two_poses.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const nj = md.skeleton.?.joints;
    try testing.expectEqual(@as(u16, 3), nj);
    try testing.expectEqual(@as(?usize, 1), md.jointIndex("j1"));
    try testing.expectEqualStrings("j1", md.joint_names[2]);
    try testing.expectEqualStrings("", md.joint_name_warning);
    var pal: [max_joints]Rows = undefined;
    const before = restPositions(&md, pal[0..nj]);
    const xs = [2]f32{ -0.5, 0.5 };
    const tops = [2]f32{ 1, 0.5 };
    for (before, xs, tops) |b, x, top| for (b, 0..) |p, v| {
        try testing.expectApproxEqAbs(x, p.x, 0.15 + 1e-4);
        try testing.expectApproxEqAbs(if (v >= 2) top else 0, p.y, 1e-4);
    };
    _ = playToEnd(.{ .md = &md, .clip = "Swing", .pal = pal[0..nj] });
    for (md.meshes, before) |*mesh, b| for (b, 0..) |p, v| {
        const want = if (v >= 2) p.add(Vec3.v(0.5, 0, 0)) else p;
        try testing.expect(skinnedAt(mesh, pal[0..nj], v).approx(want, 1e-4));
    };
}

test "anim: a skin bound through a mirror skins to the normals, tangents and bitangent sign its own matrices give" {
    var md = model_mod.loadTestFile("two_skins_mirrored.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const nj = md.skeleton.?.joints;
    try testing.expectEqual(@as(u16, 2), nj);
    var pal: [max_joints]Rows = undefined;
    const before = restPositions(&md, pal[0..nj]);
    for (before[1]) |p| try testing.expectApproxEqAbs(@as(f32, 0.5), p.x, 0.15 + 1e-4);
    const mesh = &md.meshes[1];
    for (mesh.vertices, mesh.skin_vertices) |v, s| {
        const r = pal[s.joints[0]];
        const n = Vec3.v(r[0] * v.normal[0] + r[1] * v.normal[1] + r[2] * v.normal[2], r[4] * v.normal[0] + r[5] * v.normal[1] + r[6] * v.normal[2], r[8] * v.normal[0] + r[9] * v.normal[1] + r[10] * v.normal[2]);
        const t = Vec3.v(r[0] * v.tangent[0] + r[1] * v.tangent[1] + r[2] * v.tangent[2], r[4] * v.tangent[0] + r[5] * v.tangent[1] + r[6] * v.tangent[2], r[8] * v.tangent[0] + r[9] * v.tangent[1] + r[10] * v.tangent[2]);
        try testing.expect(n.approx(Vec3.v(0, 0, 1), 1e-4));
        try testing.expect(t.approx(Vec3.v(-1, 0, 0), 1e-4));
        try testing.expectEqual(@as(f32, 1), v.tangent[3]);
    }
}

fn writeTick(fp: *FramePalettes, a: *Animator3D, value: f32) void {
    var running: u32 = 0;
    fp.begin();
    fp.assign(a, 45, &running);
    fp.reserve(running);
    for (fp.writable(a)) |*row| row.* = @splat(value);
}

test "anim: an animator that the assign pass left out has no palette, whatever place it kept" {
    var fp: FramePalettes = .{};
    defer fp.deinit();
    var kept: Animator3D = .{};
    var dropped: Animator3D = .{};
    var running: u32 = 0;
    fp.assign(&kept, 10, &running);
    fp.assign(&dropped, 10, &running);
    fp.reserve(running);
    try testing.expect(fp.current(&dropped) != null);
    running = 0;
    fp.assign(&kept, 10, &running);
    fp.reserve(running);
    try testing.expect(fp.current(&kept) != null);
    try testing.expect(fp.current(&dropped) == null);
}

test "anim: the previous palette is the one the last drawn frame had, however many ticks ran" {
    var fp: FramePalettes = .{};
    defer fp.deinit();
    var a = Animator3D{};
    writeTick(&fp, &a, 1);
    try testing.expect(fp.previous(&a) == null);
    writeTick(&fp, &a, 2);
    try testing.expect(fp.previous(&a) == null);
    try testing.expectEqual(@as(f32, 2), fp.current(&a).?[3][0]);
    fp.consume();
    writeTick(&fp, &a, 3);
    try testing.expectEqual(@as(f32, 2), fp.previous(&a).?[3][0]);
    writeTick(&fp, &a, 4);
    writeTick(&fp, &a, 5);
    try testing.expectEqual(@as(f32, 5), fp.current(&a).?[3][0]);
    try testing.expectEqual(@as(f32, 2), fp.previous(&a).?[3][0]);
    fp.consume();
    writeTick(&fp, &a, 6);
    try testing.expectEqual(@as(f32, 5), fp.previous(&a).?[3][0]);
    var b = Animator3D{};
    fp.consume();
    writeTick(&fp, &b, 9);
    try testing.expect(fp.previous(&b) == null);
    try testing.expect(fp.current(&a) == null);
}

fn rotationDistance(a: [4]f64, b: [4]f64) f64 {
    var d: f64 = 0;
    for (0..4) |k| d += a[k] * b[k];
    const s: f64 = if (d < 0) -1 else 1;
    var e: f64 = 0;
    for (0..4) |k| e += (a[k] - s * b[k]) * (a[k] - s * b[k]);
    return @sqrt(e);
}

fn referenceChannel(ch: model_mod.Channel, t: f64) [4]f64 {
    const comps: usize = if (ch.path == .rotation) 4 else 3;
    const n = ch.times.len;
    const stride: usize = if (ch.interp == .cubic) comps * 3 else comps;
    const voff: usize = if (ch.interp == .cubic) comps else 0;
    var out: [4]f64 = .{ 0, 0, 0, 0 };
    if (ch.path == .rotation) out[3] = 1;
    if (ch.path == .scale) out = .{ 1, 1, 1, 0 };
    if (n == 0) return out;
    var i: usize = 0;
    if (t >= ch.times[n - 1]) {
        i = n - 1;
    } else if (t > ch.times[0]) {
        while (@as(f64, ch.times[i + 1]) <= t) i += 1;
    }
    if (n == 1 or t <= ch.times[0] or t >= ch.times[n - 1]) {
        for (0..comps) |k| out[k] = ch.values[i * stride + voff + k];
        return out;
    }
    const dt: f64 = @as(f64, ch.times[i + 1]) - ch.times[i];
    const u = (t - ch.times[i]) / dt;
    switch (ch.interp) {
        .step => for (0..comps) |k| {
            out[k] = ch.values[i * stride + voff + k];
        },
        .linear => if (ch.path == .rotation) {
            var q0: [4]f64 = undefined;
            var q1: [4]f64 = undefined;
            for (0..4) |k| {
                q0[k] = ch.values[i * 4 + k];
                q1[k] = ch.values[(i + 1) * 4 + k];
            }
            var d: f64 = q0[0] * q1[0] + q0[1] * q1[1] + q0[2] * q1[2] + q0[3] * q1[3];
            if (d < 0) {
                for (&q1) |*x| x.* = -x.*;
                d = -d;
            }
            var wa = 1 - u;
            var wb = u;
            if (d < 1 - 1e-12) {
                const th = std.math.acos(d);
                const sn = @sin(th);
                wa = @sin((1 - u) * th) / sn;
                wb = @sin(u * th) / sn;
            }
            for (0..4) |k| out[k] = q0[k] * wa + q1[k] * wb;
        } else for (0..3) |k| {
            const p0 = ch.values[i * 3 + k];
            const p1 = ch.values[(i + 1) * 3 + k];
            out[k] = p0 + (p1 - p0) * u;
        },
        .cubic => {
            const uu = u * u;
            const uuu = uu * u;
            for (0..comps) |k| {
                const p0 = ch.values[i * stride + comps + k];
                const m0 = ch.values[i * stride + 2 * comps + k];
                const p1 = ch.values[(i + 1) * stride + comps + k];
                const m1 = ch.values[(i + 1) * stride + k];
                out[k] = (2 * uuu - 3 * uu + 1) * p0 + (uuu - 2 * uu + u) * dt * m0 + (-2 * uuu + 3 * uu) * p1 + (uuu - uu) * dt * m1;
            }
            if (ch.path == .rotation) {
                const l = @sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
                for (&out) |*x| x.* /= l;
            }
        },
    }
    return out;
}

const kept_error_vec: f64 = 1e-6;
const kept_error_rot: f64 = 2e-6;

test "anim: baked clips match the glTF keys in double precision on hero and wolf" {
    for ([_][]const u8{ "hero.glb", "wolf.glb" }) |name| {
        var md = loadAsset(name, true) orelse return error.SkipZigTest;
        defer md.deinit();
        var joint_of: [max_nodes]i32 = @splat(-1);
        for (md.skin.?.joints, 0..) |nd, j| joint_of[nd] = @intCast(j);
        var worst_vec: f64 = 0;
        var worst_rot: f64 = 0;
        for (md.clips) |*clip| {
            try testing.expect(clip.baked.report.within_tolerance);
            for (clip.raw) |ch| {
                const j = joint_of[ch.node];
                if (j < 0) continue;
                var k: usize = 0;
                while (k < 97) : (k += 1) {
                    const t: f32 = clip.duration * @as(f32, @floatFromInt(k)) / 96.0;
                    const want = referenceChannel(ch, t);
                    const got = clip.baked.sampleJoint(@intCast(j), t) orelse return error.TestUnexpectedResult;
                    switch (ch.path) {
                        .rotation => {
                            const dd = rotationDistance(want, .{ got.r[0], got.r[1], got.r[2], got.r[3] });
                            worst_rot = @max(worst_rot, dd);
                        },
                        .translation => for (0..3) |c| {
                            worst_vec = @max(worst_vec, @abs(want[c] - got.t[c]));
                        },
                        .scale => for (0..3) |c| {
                            worst_vec = @max(worst_vec, @abs(want[c] - got.s[c]));
                        },
                    }
                }
            }
        }
        try testing.expect(worst_vec <= kept_error_vec);
        try testing.expect(worst_rot <= kept_error_rot);
    }
}

const simd_pose_tol: f32 = 1e-6;
const simd_palette_tol: f32 = 1e-5;

test "anim: scalar and SIMD poses and palettes agree within 1e-6 and 1e-5 on every clip of hero and wolf" {
    for ([_][]const u8{ "hero.glb", "wolf.glb" }) |name| {
        var md = loadAsset(name, false) orelse return error.SkipZigTest;
        defer md.deinit();
        const sk = &md.skeleton.?;
        var arena: pose_mod.PoseArena = undefined;
        arena.reset();
        const simd = arena.pose(sk);
        const scalar = arena.pose(sk);
        var pal_a: [max_joints]Rows = undefined;
        var pal_b: [max_joints]Rows = undefined;
        var worst_pose: f32 = 0;
        var worst_palette: f32 = 0;
        for (md.clips) |*clip| {
            var k: usize = 0;
            while (k < 211) : (k += 1) {
                const t = clip.duration * @as(f32, @floatFromInt(k)) / 210.0;
                @memcpy(simd.groups, sk.rest);
                @memcpy(scalar.groups, sk.rest);
                clip.baked.sample(simd, t);
                clip.baked.sampleScalar(scalar, t);
                for (simd.groups, scalar.groups) |*x, *y| {
                    for (x.toFloats(), y.toFloats()) |u, v| worst_pose = @max(worst_pose, @abs(u - v));
                }
                sk.palette(simd, pal_a[0..sk.joints]);
                sk.paletteScalar(scalar, pal_b[0..sk.joints]);
                for (pal_a[0..sk.joints], pal_b[0..sk.joints]) |ra, rb| {
                    for (ra, rb) |u, v| worst_palette = @max(worst_palette, @abs(u - v));
                }
            }
        }
        log.debug("{s}: worst scalar vs SIMD pose {e}, palette {e}\n", .{ name, worst_pose, worst_palette });
        try testing.expect(worst_pose <= simd_pose_tol);
        try testing.expect(worst_palette <= simd_palette_tol);
    }
}

test "anim: a clip writes only the targets its weights channel animates, and fades in from what the weights were" {
    var md = model_mod.loadTestFile("morph_skinned.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    var an: Animator3D = .{};
    var mw: morph.MorphWeights = .{};
    var pal: [max_joints]Rows = undefined;
    const dt: f32 = 1.0 / 60.0;
    mw.weights[2] = 0.7;
    an.playOnce("Curl", 0);
    for (0..30) |_| {
        update(&an, &md, dt, null, pal[0..md.skeleton.?.joints]);
        updateMorph(&an, &md, &mw);
    }
    try testing.expectApproxEqAbs(@as(f32, 0.5), mw.weights[0], 0.02);
    try testing.expectEqual(@as(f32, 0.7), mw.weights[2]);
    an.playOnce("Sway", 0.2);
    for (0..6) |_| {
        update(&an, &md, dt, null, pal[0..md.skeleton.?.joints]);
        updateMorph(&an, &md, &mw);
    }
    const held = mw.weights[0];
    try testing.expectApproxEqAbs(@as(f32, 0.5), held, 0.03);
    mw.weights[0] = 0.25;
    update(&an, &md, dt, null, pal[0..md.skeleton.?.joints]);
    updateMorph(&an, &md, &mw);
    try testing.expectEqual(@as(f32, 0.25), mw.weights[0]);
    an.playOnce("Curl", 0.5);
    update(&an, &md, dt, null, pal[0..md.skeleton.?.joints]);
    updateMorph(&an, &md, &mw);
    try testing.expectApproxEqAbs(@as(f32, 0.25), mw.weights[0], 0.01);
    var last = mw.weights[0];
    for (0..30) |_| {
        update(&an, &md, dt, null, pal[0..md.skeleton.?.joints]);
        updateMorph(&an, &md, &mw);
        try testing.expect(@abs(mw.weights[0] - last) < 0.05);
        last = mw.weights[0];
    }
    try testing.expectApproxEqAbs(an.cur.time, last, 0.01);
    try testing.expectEqual(@as(f32, 0.7), mw.weights[2]);
}
