//! Animation level of detail: fewer pose evaluations for the animated entities that are far away, hidden or
//! over the tick's budget, with the logic of every animator and graph running every tick.
//!
//! A tick has two parts. The logic (`anim.step`, `graph.step`: clip times, parameters, state machines, events,
//! root motion, the state hash) always runs for every entity, so gameplay and lockstep do not depend on anything
//! here. The pose (`anim.evaluate`, `graph.evaluateDetail`: sampling, blending, the palette) is what costs, and
//! this file decides which entities get one this tick:
//!
//!  - Update rate (`Settings.rate_lod`): an entity whose size on the screen is small is evaluated every 2nd, 4th or
//!    8th tick. Its palette in between is a blend of the pose before its last evaluation and the pose of it, so it
//!    moves each tick (`Settings.interpolate`), `lag` ticks behind the state. A far entity leaves out the layers of
//!    its graph (`Detail.base`).
//!  - Budget (`Settings.budget`): at most that many evaluations a tick; the entities that are over keep the pose
//!    they have, blended on towards the last one. The rank is the entity's size on the screen times the ticks since
//!    its last evaluation, ties by entity index, and an entity that has waited `max_defer` ticks (or has
//!    `Animator3D.lod_pin`) is evaluated whatever the budget, so none starves.
//!  - Shared poses (`Settings.share_poses`): entities of one model in the same pose state make one evaluation. The key
//!    is exactly what the evaluation reads, compared in full (see `sameKey`), so a match gives the same bytes.
//!  - Hidden (`Settings.skip_hidden`): an entity that no draw list of the last frame held (outside the view,
//!    occluded and out of every shadow map) is not evaluated. When the next frame draws it, `catchUp` makes its
//!    pose first.
//!
//! Morph weights are not part of the pose: every tick `planRow` writes the weights of the clip's `weights` channel into
//! the entity's own `MorphWeights` (`anim.updateMorph`), whatever the rate, the budget, a shared pose or hiding, since they
//! come from the clip time `step` has just advanced and cost a few samples.
//!
//! Every decision depends on the tick history, the entity's index and the positions of the entity and the camera,
//! and on nothing else: no wall time, no worker count, no thread order. The poses are presentation like all poses
//! (the state hash does not see them), but the same inputs give the same palettes on one machine.
//!
//! Update rate, shared poses and skipped hidden entities are on by default and the budget is off (0); with every switch
//! off (`off`) `render.animateSystem` evaluates every animator in full.
const anim = @import("anim.zig");
const anim_graph = @import("anim_graph.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const camera3d = @import("../camera3d.zig");
const clock = @import("../clock.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const ik = @import("ik.zig");
const m3 = @import("../math3d.zig");
const Mesh3D = @import("components.zig").Mesh3D;
const model_mod = @import("model.zig");
const morph = @import("morph.zig");
const std = @import("std");
const stm = @import("sokol").time;
const tr = @import("../transform.zig");

const graph = anim_graph.graph;
const Animator3D = anim.Animator3D;
const clip_library = @import("clip_library.zig");
const Rows = anim.Rows;
const prof = @import("../profiler.zig");
const Plan = anim.LodState.Plan;
const Vec3 = m3.Vec3;

pub const Detail = graph.Detail;

pub const Settings = struct {
    rate_lod: bool = true,
    interpolate: bool = true,
    /// The entity's size on the screen, as a share of the screen height, below which it is evaluated every 2nd,
    /// 4th and 8th tick. Size is the bounding sphere's diameter over the view's height at the entity's distance.
    half_below: f32 = 0.30,
    quarter_below: f32 = 0.12,
    eighth_below: f32 = 0.05,
    /// A rate changes only once the size is this far (a share of the threshold) past it, so an entity at a threshold does not
    /// flip between two rates.
    hysteresis: f32 = 0.15,
    /// Multiplies every entity's size before the thresholds: above 1 keeps the full rate longer.
    bias: f32 = 1,
    base_rate: u8 = 4,
    /// How fast the shown pose closes on the state after a switch to a finer rate: its gap shrinks over at least gap / `catch_up` ticks. 3
    /// keeps the largest step of a joint under 3 ticks of its motion; 1 is a jump.
    catch_up: f32 = 3,
    /// Most evaluations (shared ones count once) in a tick; 0 is no limit. An entity that has waited `max_defer` ticks
    /// is evaluated beyond it.
    budget: u32 = 0,
    max_defer: u32 = 16,
    share_poses: bool = true,
    skip_hidden: bool = true,

    pub fn active(s: Settings) bool {
        return s.rate_lod or s.budget > 0 or s.share_poses or s.skip_hidden;
    }

    fn needsCache(s: Settings) bool {
        return s.rate_lod or s.budget > 0;
    }

    /// The settings of `w`. Each world has its own, and starts with these defaults.
    pub fn of(w: *ecs.World) *Settings {
        if (w.resource(Settings)) |s| return s;
        w.insertResource(Settings{});
        return w.resource(Settings).?;
    }
};

/// Every switch off: `render.animateSystem` evaluates every animator in full.
pub const off: Settings = .{ .rate_lod = false, .share_poses = false, .skip_hidden = false, .budget = 0 };

/// The frames the renderer has built for a world. It counts `Render3d.beginFrame` calls, so all the views of an
/// editor frame share one number.
pub const Frames = struct {
    n: u32 = 0,

    pub fn of(w: *ecs.World) *Frames {
        if (w.resource(Frames)) |f| return f;
        w.insertResource(Frames{});
        return w.resource(Frames).?;
    }
};

pub const Stats = struct {
    animated: u32 = 0,
    evaluated: u32 = 0,
    shared: u32 = 0,
    deferred: u32 = 0,
    forced: u32 = 0,
    hidden: u32 = 0,
    base_only: u32 = 0,
    caught_up: u32 = 0,
};

pub fn nowNs() u64 {
    clock.ensure();
    return @intFromFloat(stm.ns(stm.now()));
}

pub fn beginFrame(w: *ecs.World) void {
    Frames.of(w).n +%= 1;
}

pub fn markDrawn(w: *ecs.World, a: *Animator3D) void {
    a.lod.drawn = Frames.of(w).n;
}

const Slot = struct { rows: []Rows = &.{}, seen: u32 = 0, owner: u32 = 0, used: bool = false };

const Cand = struct {
    a: *Animator3D,
    g: ?*const graph.AnimGraph,
    asset: assets.Handle,
    set: usize = 0,
    id: u32,
    key: u64,
    score: f32,
    leader: u32 = 0,
    plan: Plan = .pending,
    forced: bool,
    base_only: bool,
    plan_ik: ?*const ik.Plan,
};

const TableEntry = struct { key: u64 = 0, pos1: u32 = 0 };

const plan_terms = .{ *Animator3D, Mesh3D, ?*tr.Transform3D, ?*graph.AnimGraph, ?*const tr.GlobalTransform3D, ?*morph.MorphWeights, ?*const ik.IkRig };
const PlanQuery = ecs.Query(plan_terms);

const max_job_rows = 128;

const Job = struct { ch: PlanQuery.Chunk, lo: u32, hi: u32, base: u32 };

const JobOut = struct {
    n: u32 = 0,
    animated: u32 = 0,
    hidden: u32 = 0,
    seen: u32 = 0,
    need: u128 = 0,
    pad: [32]u8 = undefined,
    fn planRow(acc: *JobOut, o: struct { state: *State, base: u32, row: u32, e: ecs.Entity, a: *Animator3D, mr: *const Mesh3D, xf: ?*tr.Transform3D, g: ?*graph.AnimGraph, gt: ?*const tr.GlobalTransform3D, mw: ?*morph.MorphWeights, rig: ?*const ik.IkRig }) void {
        o.a.lod.plan = .none;
        const tc = &o.state.tc;
        if (o.mr.rt.asset == assets.invalid) return;
        const md = &tc.models.get(o.mr.rt.asset).model;
        const sk = if (md.skeleton) |*s| s else {
            if (!md.morph_clips or o.a.pal_tick != tc.palettes.?.epoch) return;
            (o.a).step(md, tc.dt, o.xf);
            if (o.mw) |wts| anim.updateMorph(o.a, md, wts);
            return;
        };
        const st = tc.st;
        if (st.needsCache()) {
            o.state.slotCheck(.{ .acc = acc, .row = o.row, .e = o.e, .a = o.a, .n = sk.joints });
        } else if (o.a.lod.slot != anim.FramePalettes.none) {
            o.a.lod.slot = anim.FramePalettes.none;
            o.a.lod.has = false;
        }
        if (o.a.pal_tick != tc.palettes.?.epoch) return;
        const use_graph = useGraph(o.g);
        if (use_graph) {
            (o.g.?).step(o.g.?.rt.compiled.?, o.g.?.rt.binding.?, tc.dt);
        } else {
            (o.a).step(md, tc.dt, o.xf);
            if (o.mw) |wts| anim.updateMorph(o.a, md, wts);
        }
        acc.animated += 1;
        o.a.lod.acc_dt += tc.dt;
        if (st.skip_hidden and !o.a.lod_pin and o.a.lod.drawn != tc.frame) {
            o.a.lod.plan = .hidden;
            o.a.lod.stale = true;
            o.a.lod.has = false;
            acc.hidden += 1;
            return;
        }
        if (o.a.lod.stale) {
            o.a.lod.stale = false;
            o.a.lod.has = false;
        }

        var rate: u8 = 1;
        var size: f32 = 1;
        var forced = o.a.lod_pin;
        if (!o.a.lod_pin and tc.have_cam) {
            const g3 = if (o.gt) |p| p.* else if (o.xf) |t| tr.GlobalTransform3D.of(t.*) else tr.GlobalTransform3D.of(.{});
            const bb = md.bounds;
            const sc = @max(@abs(g3.scale.x), @max(@abs(g3.scale.y), @abs(g3.scale.z)));
            const center = g3.pos.add(g3.rot.rotate(bb.center().mul(g3.scale)));
            const radius = bb.extents().length() * sc;
            size = if (tc.ortho) radius / tc.ortho_half else radius / (@max(center.sub(tc.eye).length(), 0.1) * tc.tan_half);
            size *= st.bias * o.a.lod_bias;
            if (st.rate_lod) rate = rateFor(st, size, o.a.lod.rate);
        }
        o.a.lod.rate = rate;
        o.a.lod.base_only = st.rate_lod and !o.a.lod_pin and rate >= st.base_rate;
        o.a.lod.age = if (o.a.lod.age < std.math.maxInt(u16)) o.a.lod.age + 1 else o.a.lod.age;
        const due = !o.a.lod.has or o.a.lod.age >= rate;
        if (!due) {
            o.a.lod.plan = .hold;
            return;
        }
        if (!o.a.lod.has) {
            o.a.lod.age = @intCast(o.e.index % rate);
        }
        forced = forced or !o.a.lod.has or (st.budget > 0 and o.a.lod.age >= st.max_defer);
        o.a.lod.plan = .pending;
        const pos = o.base + acc.n;
        acc.n += 1;
        o.a.lod.cand = pos;
        const plan_ik = ikPlan(o.a, o.rig);
        o.state.cands.items[pos] = .{
            .a = o.a,
            .g = if (use_graph) o.g else null,
            .asset = o.mr.rt.asset,
            .set = @intFromPtr(anim.setOf(o.a, md)),
            .id = o.e.index,
            .key = if (st.share_poses) keyOf(.{ .a = o.a, .g = o.g, .use_graph = use_graph, .asset = o.mr.rt.asset, .set = anim.setOf(o.a, md), .base = o.a.lod.base_only, .plan = plan_ik }) else 0,
            .score = size * @as(f32, @floatFromInt(o.a.lod.age)),
            .forced = forced,
            .base_only = o.a.lod.base_only,
            .plan_ik = plan_ik,
        };
    }
};

const TickCtx = struct {
    dt: f32 = 0,
    st: Settings = .{},
    have_cam: bool = false,
    eye: Vec3 = .{},
    tan_half: f32 = 1,
    ortho: bool = false,
    ortho_half: f32 = 1,
    frame: u32 = 0,
    models: assets.Table = .{},
    palettes: ?*anim.FramePalettes = null,
};

fn useGraph(g: ?*graph.AnimGraph) bool {
    const gr = g orelse return false;
    return gr.rt.binding != null and gr.rt.compiled != null;
}

fn levelOf(rate: u8) u2 {
    return switch (rate) {
        2 => 1,
        4 => 2,
        8 => 3,
        else => 0,
    };
}

fn rateFor(st: Settings, size: f32, prev: u8) u8 {
    const t = [3]f32{ st.half_below, st.quarter_below, st.eighth_below };
    const h = std.math.clamp(st.hysteresis, 0, 0.9);
    var coarse: u2 = 0;
    var fine: u2 = 0;
    for (t) |x| {
        if (size < x * (1 - h)) coarse += 1;
        if (size < x * (1 + h)) fine += 1;
    }
    const cur = levelOf(prev);
    const lvl: u2 = if (coarse > cur) coarse else if (fine < cur) fine else cur;
    return @as(u8, 1) << lvl;
}

fn ikPlan(a: *const Animator3D, rig: ?*const ik.IkRig) ?*const ik.Plan {
    if (a.lod.base_only) return null;
    return if (rig) |r| ik.planOf(r) else null;
}

fn keyOf(o: struct { a: *const Animator3D, g: ?*const graph.AnimGraph, use_graph: bool, asset: assets.Handle, set: ?*const clip_library.Set, base: bool, plan: ?*const ik.Plan }) u64 {
    var h = std.hash.Wyhash.init(@as(u32, @bitCast(o.asset)));
    h.update(std.mem.asBytes(&@intFromPtr(o.set)));
    h.update(&.{@intFromBool(o.base)});
    if (o.plan) |p| h.update(p.bytes());
    h.update(&.{@intFromBool(o.plan != null)});
    if (o.use_graph) {
        h.update(std.mem.asBytes(&graph.poseHash(o.g.?)));
    } else {
        h.update(std.mem.asBytes(&o.a.cur.clip));
        h.update(std.mem.asBytes(&bits(o.a.cur.time)));
        h.update(&.{@intFromBool(o.a.root_motion == .off)});
        h.update(o.a.root);
        const fading = o.a.fade_dur > 0;
        h.update(&.{@intFromBool(fading)});
        if (fading) {
            h.update(std.mem.asBytes(&bits(o.a.fade_dur)));
            h.update(std.mem.asBytes(&bits(o.a.fade_t)));
            h.update(std.mem.asBytes(&o.a.prev.clip));
            h.update(std.mem.asBytes(&bits(o.a.prev.time)));
        }
    }
    return h.final();
}

fn bits(x: f32) u32 {
    return @bitCast(x);
}

fn sameKey(x: *const Cand, y: *const Cand) bool {
    if (x.asset != y.asset or x.set != y.set or x.base_only != y.base_only) return false;
    if ((x.plan_ik == null) != (y.plan_ik == null)) return false;
    if (x.plan_ik) |px| if (!px.same(y.plan_ik.?)) return false;
    if (x.g != null and y.g != null) return graph.samePose(x.g.?, y.g.?);
    if (x.g != null or y.g != null) return false;
    const p = x.a;
    const q = y.a;
    const eq = struct {
        fn t(u: anim.Track, v: anim.Track) bool {
            return u.clip == v.clip and bits(u.time) == bits(v.time);
        }
    };
    if (!eq.t(p.cur, q.cur) or (p.root_motion == .off) != (q.root_motion == .off) or !std.mem.eql(u8, p.root, q.root)) return false;
    if ((p.fade_dur > 0) != (q.fade_dur > 0)) return false;
    if (p.fade_dur > 0) {
        if (bits(p.fade_dur) != bits(q.fade_dur) or bits(p.fade_t) != bits(q.fade_t) or !eq.t(p.prev, q.prev)) return false;
    }
    return true;
}

fn higher(cs: []const Cand, xp: u32, yp: u32) bool {
    const x = &cs[xp];
    const y = &cs[yp];
    if (x.forced != y.forced) return x.forced;
    if (x.score != y.score) return x.score > y.score;
    return x.id < y.id;
}

fn lerpRows(dst: []Rows, to: []const Rows, f: f32) void {
    const V = @Vector(12, f32);
    const k: V = @splat(f);
    for (dst, to) |*d, t| {
        const a: V = d.*;
        const b: V = t;
        d.* = a + (b - a) * k;
    }
}

fn mixRows(dst: []Rows, from: []const Rows, to: []const Rows, f: f32) void {
    const V = @Vector(12, f32);
    const k: V = @splat(f);
    for (dst, from, to) |*d, p, t| {
        const a: V = p;
        const b: V = t;
        d.* = a + (b - a) * k;
    }
}

/// The box of the skinned model's poses that the clips make for `animator`, whose `root` picks the root joint
/// (`Model.animBounds`), grown on every side by `model.anim_margin` times its extents, in model space.
pub fn animBox(o: struct { md: *const model_mod.Model, animator: ?*const Animator3D }) m3.Aabb {
    const ab = o.md.animBounds(if (o.animator) |an| an.rootJoint(o.md) else o.md.root_joint);
    if (ab.isEmpty()) return .{};
    const ex = ab.extents().scale(model_mod.anim_margin);
    return .{ .min = ab.min.sub(ex), .max = ab.max.add(ex) };
}

/// What the animation level of detail of one world keeps between ticks: the pose cache, the scratch lists of a tick and the counts of the last one.
pub const State = struct {
    stats: Stats = .{},
    last_ns: u64 = 0,
    tick_stats: Stats = .{},
    slots: std.ArrayList(Slot) = .empty,
    free_slots: std.ArrayList(u32) = .empty,
    stamp: u32 = 0,
    used_slots: u32 = 0,
    cands: std.ArrayList(Cand) = .empty,
    order: std.ArrayList(u32) = .empty,
    table: std.ArrayList(TableEntry) = .empty,
    jobs: std.ArrayList(Job) = .empty,
    outs: std.ArrayList(JobOut) = .empty,
    tc: TickCtx = .{},
    caught: Caught = .{},
    dirty: bool = false,

    const Caught = struct { n: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0) };

    pub fn of(w: *ecs.World) *State {
        if (w.resource(State)) |s| return s;
        w.insertResource(State{});
        return w.resource(State).?;
    }

    pub fn cacheRows(self: *State) usize {
        var n: usize = 0;
        for (self.slots.items) |s| n += s.rows.len;
        return n;
    }

    fn allocSlot(self: *State, n: usize) u32 {
        const gpa = fileio.alloc;
        const rows = gpa.alloc(Rows, 2 * n) catch @panic("oom (pose cache)");
        self.used_slots += 1;
        if (self.free_slots.pop()) |i| {
            self.slots.items[i] = .{ .rows = rows, .used = true };
            return i;
        }
        self.slots.append(gpa, .{ .rows = rows, .used = true }) catch @panic("oom (pose cache)");
        return @intCast(self.slots.items.len - 1);
    }

    fn releaseSlot(self: *State, i: u32) void {
        const s = &self.slots.items[i];
        if (!s.used) return;
        fileio.alloc.free(s.rows);
        s.* = .{};
        self.used_slots -= 1;
        self.free_slots.append(fileio.alloc, i) catch @panic("oom (pose cache)");
    }

    fn trimSlots(self: *State) void {
        while (self.slots.items.len > 0 and !self.slots.items[self.slots.items.len - 1].used) _ = self.slots.pop();
        var k: usize = 0;
        while (k < self.free_slots.items.len) {
            if (self.free_slots.items[k] >= self.slots.items.len) _ = self.free_slots.swapRemove(k) else k += 1;
        }
        if (self.slots.items.len == 0) {
            self.slots.clearAndFree(fileio.alloc);
            self.free_slots.clearAndFree(fileio.alloc);
        }
    }

    pub fn deinit(self: *State) void {
        const gpa = fileio.alloc;
        for (self.slots.items) |s| if (s.rows.len > 0) gpa.free(s.rows);
        self.slots.deinit(gpa);
        self.free_slots.deinit(gpa);
        self.cands.deinit(gpa);
        self.order.deinit(gpa);
        self.table.deinit(gpa);
        self.jobs.deinit(gpa);
        self.outs.deinit(gpa);
    }

    fn fromRows(self: *State, a: *const Animator3D, n: usize) []Rows {
        return self.slots.items[a.lod.slot].rows[0..n];
    }

    fn toRows(self: *State, a: *const Animator3D, n: usize) []Rows {
        return self.slots.items[a.lod.slot].rows[n .. 2 * n];
    }

    fn target(self: *State, a: *const Animator3D, n: usize) []Rows {
        if (a.lod.slot != anim.FramePalettes.none) return self.toRows(a, n);
        return self.tc.palettes.?.writable(a);
    }

    fn slotCheck(self: *State, o: struct { acc: *JobOut, row: u32, e: ecs.Entity, a: *Animator3D, n: usize }) void {
        if (o.a.lod.slot != anim.FramePalettes.none and o.a.lod.slot < self.slots.items.len) {
            const sl = &self.slots.items[o.a.lod.slot];
            if (sl.used and sl.owner == o.e.index and sl.rows.len == 2 * o.n) {
                sl.seen = self.stamp;
                o.acc.seen += 1;
                return;
            }
        }
        o.acc.need |= @as(u128, 1) << @intCast(o.row);
        o.a.lod.has = false;
    }

    fn assignSlots(self: *State) u32 {
        var seen: u32 = 0;
        for (self.jobs.items, 0..) |j, ji| {
            const o = self.outs.items[ji];
            seen += o.seen;
            var bits_left = o.need;
            while (bits_left != 0) {
                const row = j.lo + @ctz(bits_left);
                bits_left &= bits_left - 1;
                const a = &j.ch.slice(Animator3D)[row];
                const e = j.ch.entities()[row];
                const n: usize = self.tc.models.get(j.ch.slice(Mesh3D)[row].rt.asset).model.skeleton.?.joints;
                if (a.lod.slot != anim.FramePalettes.none and a.lod.slot < self.slots.items.len) {
                    const sl = &self.slots.items[a.lod.slot];
                    if (sl.used and sl.owner == e.index) self.releaseSlot(a.lod.slot);
                }
                a.lod.slot = self.allocSlot(n);
                a.lod.has = false;
                const sl = &self.slots.items[a.lod.slot];
                sl.seen = self.stamp;
                sl.owner = e.index;
                seen += 1;
            }
        }
        return seen;
    }

    fn select(self: *State, n: usize) void {
        const st = self.tc.st;
        const list = self.order.items[0..n];
        const cs = self.cands.items;
        const limited = st.budget > 0 and n > st.budget;
        if (limited) std.sort.pdq(u32, list, @as([]const Cand, cs), higher);
        var mask: usize = 0;
        if (st.share_poses) {
            const size = std.math.ceilPowerOfTwo(usize, @max(2 * n, 16)) catch @panic("anim lod: pose table size overflows");
            if (self.table.items.len < size) self.table.resize(fileio.alloc, size) catch @panic("oom (anim lod)");
            @memset(self.table.items[0..size], .{});
            mask = size - 1;
        }
        var used: u32 = 0;
        for (list) |pos| {
            const c = &cs[pos];
            var slot: usize = 0;
            if (st.share_poses) {
                slot = @as(usize, @truncate(c.key)) & mask;
                while (self.table.items[slot].pos1 != 0 and self.table.items[slot].key != c.key) slot = (slot + 1) & mask;
                const hit = self.table.items[slot].pos1;
                if (hit != 0) {
                    c.plan = .member;
                    c.leader = hit - 1;
                    self.tick_stats.shared += 1;
                    continue;
                }
            }
            if (limited and used >= st.budget) {
                if (c.forced) {
                    self.tick_stats.forced += 1;
                } else {
                    c.plan = .deferred;
                    self.tick_stats.deferred += 1;
                    continue;
                }
            }
            used += 1;
            c.plan = .leader;
            self.tick_stats.evaluated += 1;
            if (c.base_only) self.tick_stats.base_only += 1;
            if (st.share_poses) self.table.items[slot] = .{ .key = c.key, .pos1 = pos + 1 };
        }
    }

    fn beginEval(self: *State, a: *Animator3D, n: usize) bool {
        const st = self.tc.st;
        var first = !a.lod.has;
        if (a.lod.slot == anim.FramePalettes.none) {
            a.lod.has = true;
            a.lod.age = 0;
            return first;
        }
        if (first) {
            a.lod.gap = 0;
            a.lod.lag = 0;
            a.lod.span = 1;
        } else if (st.interpolate) {
            const f = @min(1.0, @as(f32, @floatFromInt(a.lod.age)) / @as(f32, @floatFromInt(a.lod.span)));
            lerpRows(self.fromRows(a, n), self.toRows(a, n), f);
            a.lod.gap = 1 + a.lod.lag;
            const need = @ceil(a.lod.gap / @max(st.catch_up, 1));
            a.lod.span = @intFromFloat(@min(@max(@as(f32, @floatFromInt(a.lod.rate)), need), 255));
        } else {
            a.lod.gap = 1 + a.lod.lag;
            a.lod.span = 1;
        }
        a.lod.has = true;
        a.lod.age = 0;
        first = first and true;
        return first;
    }

    fn leadFn(self: *State, a: *Animator3D, mr: *const Mesh3D, g: ?*graph.AnimGraph, rig: ?*const ik.IkRig) void {
        if (a.lod.plan != .leader) return;
        const md = &self.tc.models.get(mr.rt.asset).model;
        const sk = &md.skeleton.?;
        const n: usize = sk.joints;
        const first = self.beginEval(a, n);
        const out = self.target(a, n);
        const detail: Detail = if (a.lod.base_only) .base else .full;
        const plan = ikPlan(a, rig);
        if (useGraph(g)) {
            anim_graph.evaluateIk(.{ .g = g.?, .c = g.?.rt.compiled.?, .b = g.?.rt.binding.?, .sk = sk, .dt = a.lod.acc_dt, .out = out, .detail = detail, .plan = plan });
        } else {
            (a).evaluateIk(md, out, plan);
        }
        a.lod.acc_dt = 0;
        if (first and a.lod.slot != anim.FramePalettes.none) @memcpy(self.fromRows(a, n), self.toRows(a, n));
    }

    fn showFn(self: *State, a: *Animator3D, mr: *const Mesh3D) void {
        switch (a.lod.plan) {
            .none, .hidden, .pending => return,
            .hold, .leader, .member, .deferred => {},
        }
        const sk = &self.tc.models.get(mr.rt.asset).model.skeleton.?;
        const n: usize = sk.joints;
        if (a.lod.plan == .member) {
            a.lod.acc_dt = 0;
            const first = self.beginEval(a, n);
            const from_leader = self.target(a.lod.leader.?, n);
            @memcpy(self.target(a, n), from_leader);
            if (first and a.lod.slot != anim.FramePalettes.none) @memcpy(self.fromRows(a, n), self.toRows(a, n));
            if (a.lod.leader.?.lod.base_only) a.lod.base_only = true;
        }
        if (a.lod.slot == anim.FramePalettes.none) return;
        const out = self.tc.palettes.?.writable(a);
        const to = self.toRows(a, n);
        const age: f32 = @floatFromInt(a.lod.age);
        const span: f32 = @floatFromInt(a.lod.span);
        const f = @min(1.0, (age + 1) / span);
        if (!self.tc.st.interpolate or f >= 1) {
            @memcpy(out, to);
        } else {
            mixRows(out, self.fromRows(a, n), to, f);
        }
        a.lod.lag = if (self.tc.st.interpolate) age + a.lod.gap * (1 - f) else age;
    }

    fn buildJobs(self: *State, w: *ecs.World, q: PlanQuery) usize {
        self.jobs.clearRetainingCapacity();
        const threads: usize = w.pool.n_workers + 1;
        const job_rows: u32 = @intCast(std.math.clamp(q.count() / (threads * 6), 16, max_job_rows));
        var rows: u32 = 0;
        var it = q.chunks();
        while (it.next()) |ch| {
            var lo: u32 = 0;
            while (lo < ch.n) : (lo += job_rows) {
                const hi = @min(ch.n, lo + job_rows);
                self.jobs.append(fileio.alloc, .{ .ch = ch, .lo = lo, .hi = hi, .base = rows + lo }) catch @panic("oom (anim lod)");
            }
            rows += ch.n;
        }
        return rows;
    }

    fn runJobs(self: *State, w: *ecs.World, comptime f: fn (self: *State, j: *const Job, ji: usize) void) void {
        const Thunk = struct {
            fn run(ctx: *anyopaque, i: u32, _: u32) void {
                const state: *State = @ptrCast(@alignCast(ctx));
                f(state, &state.jobs.items[i], i);
            }
        };
        if (self.jobs.items.len == 0) return;
        w.lockIteration();
        defer w.unlockIteration();
        w.pool.run(@intCast(self.jobs.items.len), self, Thunk.run);
    }

    fn planJob(self: *State, j: *const Job, ji: usize) void {
        const ch = j.ch;
        const ents = ch.entities();
        const as = ch.slice(Animator3D);
        const mrs = ch.slice(Mesh3D);
        const xfs = ch.slice(tr.Transform3D);
        const gs = ch.slice(graph.AnimGraph);
        const gts = ch.slice(tr.GlobalTransform3D);
        const mws = ch.slice(morph.MorphWeights);
        const rgs = ch.slice(ik.IkRig);
        var acc: JobOut = .{};
        var i: usize = j.lo;
        while (i < j.hi) : (i += 1) {
            acc.planRow(.{ .state = self, .base = j.base, .row = @intCast(i - j.lo), .e = ents[i], .a = &as[i], .mr = &mrs[i], .xf = if (xfs.len > 0) &xfs[i] else null, .g = if (gs.len > 0) &gs[i] else null, .gt = if (gts.len > 0) &gts[i] else null, .mw = if (mws.len > 0) &mws[i] else null, .rig = if (rgs.len > 0) &rgs[i] else null });
        }
        self.outs.items[ji] = acc;
    }

    fn resolve(self: *State, a: *Animator3D) void {
        if (a.lod.plan != .pending) return;
        const c = &self.cands.items[a.lod.cand];
        a.lod.plan = c.plan;
        if (c.plan == .member) a.lod.leader = self.cands.items[c.leader].a;
    }

    fn evalJob(self: *State, j: *const Job, _: usize) void {
        const ch = j.ch;
        const as = ch.slice(Animator3D);
        const mrs = ch.slice(Mesh3D);
        const gs = ch.slice(graph.AnimGraph);
        const rgs = ch.slice(ik.IkRig);
        var i: usize = j.lo;
        while (i < j.hi) : (i += 1) {
            const a = &as[i];
            self.resolve(a);
            if (a.lod.plan == .member) continue;
            self.leadFn(a, &mrs[i], if (gs.len > 0) &gs[i] else null, if (rgs.len > 0) &rgs[i] else null);
            self.showFn(a, &mrs[i]);
        }
    }

    fn memberJob(self: *State, j: *const Job, _: usize) void {
        const as = j.ch.slice(Animator3D);
        const mrs = j.ch.slice(Mesh3D);
        var i: usize = j.lo;
        const gs = j.ch.slice(graph.AnimGraph);
        const rgs = j.ch.slice(ik.IkRig);
        while (i < j.hi) : (i += 1) {
            const a = &as[i];
            if (a.lod.plan != .member) continue;
            const c = &self.cands.items[a.lod.cand];
            if (!sameKey(&self.cands.items[c.leader], c)) {
                a.lod.plan = .leader;
                self.leadFn(a, &mrs[i], if (gs.len > 0) &gs[i] else null, if (rgs.len > 0) &rgs[i] else null);
            }
            self.showFn(a, &mrs[i]);
        }
    }

    /// The serial part of the tick must have run (`FramePalettes.assign`, `anim_graph.resolve`). Steps every animated
    /// entity's logic and evaluates the poses the settings call for. The result does not depend on the worker count.
    pub fn tick(self: *State, w: *ecs.World, dt: f32) void {
        self.tc.models = (Assets.of(w) orelse return).models.table();
        self.tc.palettes = anim.FramePalettes.of(w);
        self.dirty = true;
        const st = Settings.of(w).*;
        self.tc.frame = Frames.of(w).n;
        self.tc.dt = dt;
        self.tc.st = st;
        self.tc.have_cam = false;
        if (w.resource(camera3d.CameraBrain3D)) |b| if (b.valid) {
            const v = b.cur;
            self.tc.have_cam = true;
            self.tc.eye = v.pos;
            self.tc.ortho = v.ortho;
            self.tc.ortho_half = @max(v.ortho_half_h, 0.001);
            self.tc.tan_half = @max(@tan(v.fov * 0.5), 0.001);
        };
        self.stamp +%= 1;
        const total = blk: {
            const z = prof.zone("anim_lod.jobs");
            defer z.end();
            break :blk self.buildJobs(w, w.query(plan_terms));
        };
        if (self.cands.items.len < total) self.cands.resize(fileio.alloc, total + total / 4 + 16) catch @panic("oom (anim lod)");
        if (self.order.items.len < total) self.order.resize(fileio.alloc, total + total / 4 + 16) catch @panic("oom (anim lod)");
        if (self.outs.items.len < self.jobs.items.len) self.outs.resize(fileio.alloc, self.jobs.items.len + self.jobs.items.len / 4 + 16) catch @panic("oom (anim lod)");
        self.tick_stats = .{};
        {
            const z = prof.zone("anim_lod.plan");
            defer z.end();
            self.runJobs(w, planJob);
        }
        {
            const z = prof.zone("anim_lod.slots");
            defer z.end();
            const seen = self.assignSlots();
            if (seen != self.used_slots) {
                var i: usize = 0;
                while (i < self.slots.items.len) : (i += 1) {
                    const sl = &self.slots.items[i];
                    if (sl.used and sl.seen != self.stamp) self.releaseSlot(@intCast(i));
                }
            }
            if (self.free_slots.items.len > 0) self.trimSlots();
        }
        var n: usize = 0;
        {
            const z = prof.zone("anim_lod.select");
            defer z.end();
            for (self.jobs.items, 0..) |j, ji| {
                const o = self.outs.items[ji];
                var k: u32 = 0;
                while (k < o.n) : (k += 1) {
                    self.order.items[n] = j.base + k;
                    n += 1;
                }
                self.tick_stats.animated += o.animated;
                self.tick_stats.hidden += o.hidden;
            }
            self.select(n);
        }
        {
            const z = prof.zone("anim_lod.evaluate");
            defer z.end();
            self.runJobs(w, evalJob);
        }
        if (self.tick_stats.shared > 0) {
            const z = prof.zone("anim_lod.members");
            defer z.end();
            self.runJobs(w, memberJob);
        }
        self.tick_stats.caught_up = 0;
        self.stats = self.tick_stats;
    }

    fn catchFn(self: *State, a: *Animator3D, mr: *const Mesh3D, g: ?*graph.AnimGraph, rig: ?*const ik.IkRig) void {
        if (!a.lod.stale or a.lod.drawn != self.tc.frame) return;
        if (mr.rt.asset == assets.invalid or a.pal_tick != self.tc.palettes.?.epoch) return;
        const md = &self.tc.models.get(mr.rt.asset).model;
        const sk = if (md.skeleton) |*s| s else return;
        const n: usize = sk.joints;
        const out = self.target(a, n);
        const plan = if (rig) |r| ik.planOf(r) else null;
        if (useGraph(g)) {
            anim_graph.evaluateIk(.{ .g = g.?, .c = g.?.rt.compiled.?, .b = g.?.rt.binding.?, .sk = sk, .dt = a.lod.acc_dt, .out = out, .detail = .full, .plan = plan });
        } else {
            (a).evaluateIk(md, out, plan);
        }
        if (a.lod.slot != anim.FramePalettes.none) {
            @memcpy(self.fromRows(a, n), out);
            @memcpy(self.tc.palettes.?.writable(a), out);
        }
        a.lod.acc_dt = 0;
        a.lod.stale = false;
        a.lod.has = true;
        a.lod.age = 0;
        a.lod.span = 1;
        a.lod.gap = 0;
        a.lod.lag = 0;
        a.lod.base_only = false;
        a.pal_prev = anim.FramePalettes.none;
        _ = self.caught.n.fetchAdd(1, .monotonic);
    }

    /// Called by the renderer after it stamped the entities its lists hold: evaluates the pose of every entity that
    /// was hidden and is drawn now, so a frame never draws a stale pose.
    pub fn catchUp(self: *State, w: *ecs.World) void {
        if (!Settings.of(w).skip_hidden) return;
        if (self.stats.hidden == 0) {
            self.stats.caught_up = 0;
            return;
        }
        self.tc.models = (Assets.of(w) orelse return).models.table();
        self.tc.palettes = anim.FramePalettes.of(w);
        self.tc.frame = Frames.of(w).n;
        self.caught.n.store(0, .monotonic);
        ik.gatherDrawn(w, self.tc.frame);
        w.query(.{ *Animator3D, Mesh3D, ?*graph.AnimGraph, ?*const ik.IkRig }).parEachCtxMin(self, catchFn, 4);
        self.stats.caught_up = self.caught.n.load(.monotonic);
    }

    /// Gives the entity the pose a draw would give it if it was skipped as hidden, now: for code that needs the displayed pose of
    /// an entity before the frame's draw lists are known (a `JointAttachment` whose target comes back into view). Nothing
    /// happens for an entity that is not skipped.
    pub fn wake(self: *State, w: *ecs.World, e: ecs.Entity) void {
        const a = w.get(Animator3D, e) orelse return;
        if (!a.lod.stale) return;
        const mr = w.get(Mesh3D, e) orelse return;
        self.tc.models = (Assets.of(w) orelse return).models.table();
        self.tc.palettes = anim.FramePalettes.of(w);
        self.tc.frame = Frames.of(w).n;
        markDrawn(w, a);
        ik.gatherEntity(w, e);
        self.catchFn(a, mr, w.get(graph.AnimGraph, e), w.get(ik.IkRig, e));
    }

    fn releaseFn(self: *State, a: *Animator3D) void {
        if (a.lod.slot != anim.FramePalettes.none and a.lod.slot < self.slots.items.len) self.releaseSlot(a.lod.slot);
        a.lod = .{ .drawn = a.lod.drawn };
    }

    pub fn live(self: *State) bool {
        return self.dirty;
    }

    /// Called by the renderer on a tick where `w` has every switch off but its animators still hold state: frees the
    /// pose cache rows of `w`'s animators and clears their state, so the tick evaluates in full with nothing left over.
    pub fn release(self: *State, w: *ecs.World) void {
        self.dirty = false;
        w.query(.{*Animator3D}).eachCtx(self, releaseFn);
        self.trimSlots();
    }
};
