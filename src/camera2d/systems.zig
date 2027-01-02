//! The camera system: one exclusive system in `.post_update`, plus `snap`. Cameras are few, so it
//! runs on the calling thread; it allocates nothing.
//!
//! Per tick and per enabled camera, in this order:
//!
//!   1. `CameraShake2D`: decay the trauma, advance the phase, compute the offset.
//!   2. `CameraPath2D`: while it plays, set the position and skip steps 3 to 8.
//!   3. Find the `Region` of the `CameraConfiner2D` that contains the probe point.
//!   4. `CameraFollow2D`: desired = target position + offset (scaled by the region's `offset_scale`).
//!   5. `CameraLookAhead2D`: advance the lead and add it to desired.x.
//!   6. `CameraDeadZone2D`: hold desired where the camera already is, until the target leaves the zone.
//!   7. Region, `clamp = .target`: clamp desired into the region (or centre it), per axis,
//!      unless the axis is free.
//!   8. Damping: move the position toward desired. Region, `clamp = .view` (default): clamp the
//!      position instead.
//!   9. `CameraConfiner2D.limits`: clamp the position into the world limits.
//!
//! Then the brain picks the live camera of each output, blends, and stores prev and cur views.
const brain_mod = @import("brain.zig");
const comps = @import("components.zig");
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const phys = @import("../physics2d/components.zig");
const std = @import("std");

const Vec2 = m.Vec2;
const Entity = ecs.Entity;
const Camera2D = comps.Camera2D;
const CameraFollow2D = comps.CameraFollow2D;
const CameraLookAhead2D = comps.CameraLookAhead2D;
const CameraDeadZone2D = comps.CameraDeadZone2D;
const CameraConfiner2D = comps.CameraConfiner2D;
const CameraShake2D = comps.CameraShake2D;
const CameraPath2D = comps.CameraPath2D;
const Facing = comps.Facing;
const Transform2D = phys.Transform2D;
const tf = @import("../transform.zig");
const View2D = brain_mod.View2D;
const CameraBrain2D = brain_mod.CameraBrain2D;

const Cand = struct { e: Entity, priority: i32, tick: u32, blend: comps.Blend, view: View2D };

fn better(a: Cand, b: Cand) bool {
    if (a.priority != b.priority) return a.priority > b.priority;
    if (a.tick != b.tick) return a.tick > b.tick;
    return a.e.index < b.e.index;
}

pub fn brainOf(w: *ecs.World) *CameraBrain2D {
    return w.resource(CameraBrain2D) orelse @panic("camera2d: call camera2d.install first");
}

/// The system registered by `camera2d.install`.
pub fn update(w: *ecs.World) void {
    const brain = brainOf(w);
    brain.tick +%= 1;
    run(.{ .w = w, .brain = brain, .dt = w.time().dt, .snapping = false, .only = null });
}

/// Places cameras at where they want to be, without damping, dead zone or look-ahead movement, and
/// cuts every output to its live camera. `only` limits the placing to one camera.
pub fn snap(w: *ecs.World, only: ?Entity) void {
    run(.{ .w = w, .brain = brainOf(w), .dt = 0, .snapping = true, .only = only });
}

/// Where `posOf` reads a world position: the last propagation, or the local transforms as they are now,
/// for a snap between ticks that follows a target the game just moved.
pub const At = enum { propagated, now };

/// The world position of `e`, or null for no entity, a destroyed one or one without `Transform2D`.
pub fn posOf(w: *ecs.World, e: Entity, at: At) ?Vec2 {
    if (e.isNull() or !w.isAlive(e)) return null;
    const g = switch (at) {
        .propagated => tf.world2D(w, e),
        .now => tf.computeWorld2D(w, e),
    };
    return (g orelse return null).pos;
}

/// The region of `c` its probe point is in now, or null. `target` is the `CameraFollow2D` target, which
/// stands in for a null `probe`.
pub fn regionOf(w: *ecs.World, c: *const CameraConfiner2D, target: Entity, at: At) ?*const comps.Region {
    if (c.regions.len == 0) return null;
    const probe = (posOf(w, if (!c.probe.isNull()) c.probe else target, at) orelse return null).add(c.probe_offset);
    for (c.regions) |*r| {
        if (r.rect.hasPoint(probe)) return r;
    }
    return null;
}

/// Where the behaviours of camera `e` put it when the view cuts to it, as `snap` does, in world pixels: on
/// its `CameraPath2D` while that plays, else at the aim of its `CameraFollow2D`, inside the regions and
/// limits of its `CameraConfiner2D`. It reads the transforms as they are now and writes nothing. Null when
/// `e` is no camera or holds none of the three.
pub fn rigPose(w: *ecs.World, e: Entity) ?Vec2 {
    const cam = w.get(Camera2D, e) orelse return null;
    const tr = w.get(Transform2D, e) orelse return null;
    const brain = w.resource(CameraBrain2D) orelse return null;
    const parts: Parts = .{ .follow = w.get(CameraFollow2D, e), .look = w.get(CameraLookAhead2D, e), .dead = w.get(CameraDeadZone2D, e), .conf = w.get(CameraConfiner2D, e), .shake = w.get(CameraShake2D, e), .path = w.get(CameraPath2D, e) };
    if (parts.follow == null and parts.conf == null and parts.path == null) return null;
    var wt: Transform2D = (tf.computeWorld2D(w, e) orelse tf.GlobalTransform2D.of(tr.*)).local();
    stepCamera(.{ .w = w, .view_size = brain.outputs[brain.outputIndex(cam.*)].view_size, .cam = cam, .tr = &wt, .p = parts, .dt = 0, .snapping = true });
    return wt.pos;
}

/// Whether a behaviour of camera `e` decides where it is, so that its `Transform2D` is not where it shows:
/// a `CameraPath2D` that plays, or a `CameraFollow2D` with a target. A confiner alone only keeps the
/// camera inside its regions and limits.
pub fn rigPlaces(w: *ecs.World, e: Entity) bool {
    if (!w.has(Camera2D, e)) return false;
    if (w.get(CameraPath2D, e)) |pa| if (pa.playing and pa.points.len > 0) return true;
    const follow = w.get(CameraFollow2D, e) orelse return false;
    return posOf(w, follow.target, .now) != null;
}

fn run(o: struct { w: *ecs.World, brain: *CameraBrain2D, dt: f32, snapping: bool, only: ?Entity }) void {
    const edit = o.w.editing();
    var best: [brain_mod.max_outputs]?Cand = @splat(null);
    const q = o.w.query(.{ *Camera2D, *Transform2D, ?*CameraFollow2D, ?*CameraLookAhead2D, ?CameraDeadZone2D, ?CameraConfiner2D, ?*CameraShake2D, ?*CameraPath2D });
    var it = q.chunks();
    while (it.next()) |ch| {
        const ents = ch.entities();
        const fs = ch.slice(CameraFollow2D);
        const ls = ch.slice(CameraLookAhead2D);
        const ds = ch.slice(CameraDeadZone2D);
        const cs = ch.slice(CameraConfiner2D);
        const ss = ch.slice(CameraShake2D);
        const ps = ch.slice(CameraPath2D);
        for (ch.slice(Camera2D), ch.slice(Transform2D), 0..) |*cam, *tr, i| {
            if (!cam.enabled) {
                cam.rt.was_enabled = false;
                continue;
            }
            if (!cam.rt.was_enabled) {
                cam.rt.was_enabled = true;
                cam.rt.enabled_tick = o.brain.tick;
            }
            const oi = o.brain.outputIndex(cam.*);
            const out = &o.brain.outputs[oi];
            // A camera under a parent keeps its Transform2D local to it; it is steered in world space.
            const pg: ?tf.GlobalTransform2D = if (o.w.get(tf.ChildOf, ents[i])) |co| (if (co.parent.isNull()) null else tf.computeWorld2D(o.w, co.parent)) else null;
            var wt: Transform2D = if (pg) |g| tr.under(g).local() else tr.*;
            const follow: ?*CameraFollow2D = if (fs.len > 0) &fs[i] else null;
            const shake: ?*CameraShake2D = if (ss.len > 0) &ss[i] else null;
            if (o.only == null or ents[i].eql(o.only.?)) {
                stepCamera(.{ .w = o.w, .view_size = out.view_size, .cam = cam, .tr = &wt, .p = .{
                    .follow = follow,
                    .look = if (ls.len > 0) &ls[i] else null,
                    .dead = if (ds.len > 0) &ds[i] else null,
                    .conf = if (cs.len > 0) &cs[i] else null,
                    .shake = shake,
                    .path = if (ps.len > 0) &ps[i] else null,
                }, .dt = o.dt, .snapping = o.snapping or edit });
            }
            if (!edit) {
                if (pg) |g| tr.* = tf.GlobalTransform2D.of(wt).relativeTo(g) else tr.* = wt;
            }
            const cand: Cand = .{
                .e = ents[i],
                .priority = cam.priority,
                .tick = cam.rt.enabled_tick,
                .blend = cam.blend_in,
                .view = .{ .center = wt.pos, .shake = if (shake) |s| s.offset else .{}, .zoom = cam.zoom, .mask = cam.mask },
            };
            if (best[oi] == null or better(cand, best[oi].?)) best[oi] = cand;
        }
    }
    for (o.brain.outputs[0..o.brain.output_count], 0..) |*out, oi| resolve(out, best[oi], o.dt, o.snapping or edit);
}

const Parts = struct {
    follow: ?*CameraFollow2D,
    look: ?*CameraLookAhead2D,
    dead: ?*const CameraDeadZone2D,
    conf: ?*const CameraConfiner2D,
    shake: ?*CameraShake2D,
    path: ?*CameraPath2D,
};

fn stepCamera(o: struct { w: *ecs.World, view_size: Vec2, cam: *const Camera2D, tr: *Transform2D, p: Parts, dt: f32, snapping: bool }) void {
    if (o.p.shake) |s| {
        if (!o.snapping) {
            s.trauma = @max(s.trauma - o.dt * s.decay, 0);
            s.phase.x = m.det.mod(s.phase.x + s.frequency.x * o.dt, m.tau);
            s.phase.y = m.det.mod(s.phase.y + s.frequency.y * o.dt, m.tau);
            const sq = s.trauma * s.trauma;
            s.offset = .{ .x = m.det.sin(s.phase.x) * s.amplitude.x * sq, .y = m.det.cos(s.phase.y) * s.amplitude.y * sq };
        }
    }
    if (o.p.path) |pa| {
        if (pa.playing and pa.points.len > 0) {
            if (!o.snapping) advancePath(pa, o.dt);
            o.tr.pos = CameraPath2D.pointAt(pa.points, pathProgress(pa));
            return;
        }
    }

    const half = o.cam.viewHalf(o.view_size);
    const target: Entity = if (o.p.follow) |f| f.target else Entity.null_entity;
    const at: At = if (o.snapping) .now else .propagated;

    // 3. The region the probe is in.
    const region: ?*const comps.Region = if (o.p.conf) |c| regionOf(o.w, c, target, at) else null;

    // 4 and 5. CameraFollow2D and look-ahead.
    var want = o.tr.pos;
    if (o.p.follow) |f| {
        if (posOf(o.w, f.target, at)) |tp| {
            want = f.aim(tp, if (region) |r| r.offset_scale else .one);
            if (o.p.look) |l| {
                stepLookAhead(.{ .w = o.w, .l = l, .target = f.target, .tp = tp, .dt = if (o.snapping) 0 else o.dt, .snapping = o.snapping });
                want.x += l.value;
            }
        }
        // 6. Dead zone.
        if (o.p.dead) |d| {
            if (!o.snapping) want = d.hold(o.tr.pos, want);
        }
    }

    // 7. Region, on the target (`clamp = .target`) before damping, or on the view after it.
    const clamp_view = if (o.p.conf) |c| c.clamp == .view else false;
    if (region) |r| {
        if (!clamp_view) want = clampRegion(r, want, half);
    }

    // 8. Damping.
    const k: f32 = if (o.snapping) 1.0 else if (o.p.follow) |f| f.damping.factor(o.dt) else 1.0;
    o.tr.pos = if (k >= 1.0) want else o.tr.pos.add(want.sub(o.tr.pos).scale(k));
    if (region) |r| {
        if (clamp_view) o.tr.pos = clampRegion(r, o.tr.pos, half);
    }

    // 9. World limits.
    if (o.p.conf) |c| {
        if (c.limits) |lim| o.tr.pos = CameraConfiner2D.clampInto(lim, o.tr.pos, half);
    }
}

fn clampRegion(r: *const comps.Region, p: Vec2, half: Vec2) Vec2 {
    const end = r.rect.end();
    return .{
        .x = if (r.free_x) p.x else CameraConfiner2D.clampAxis(p.x, r.rect.pos.x, end.x, half.x),
        .y = if (r.free_y) p.y else CameraConfiner2D.clampAxis(p.y, r.rect.pos.y, end.y, half.y),
    };
}

fn stepLookAhead(o: struct { w: *ecs.World, l: *CameraLookAhead2D, target: Entity, tp: Vec2, dt: f32, snapping: bool }) void {
    var vel: Vec2 = .{};
    if (o.w.get(phys.Body2D, o.target)) |b| {
        vel = b.velocity;
    } else if (o.l.rt.have_last and o.dt > 0) {
        vel = o.tp.sub(o.l.rt.last_pos).scale(1.0 / o.dt);
    }
    if (!o.snapping) {
        o.l.rt.last_pos = o.tp;
        o.l.rt.have_last = true;
    }
    if (o.dt <= 0) return;
    const dir: f32 = if (o.w.get(Facing, o.target)) |f| f.dir else m.sign(vel.x);
    const goal = if (@abs(vel.x) > o.l.min_speed) dir * o.l.distance else o.l.value;
    o.l.value = m.lerp(o.l.value, goal, 1.0 - m.det.exp(-o.l.rate * o.dt));
}

fn advancePath(pa: *CameraPath2D, dt: f32) void {
    pa.t += dt;
    if (pa.duration <= 0) {
        pa.t = 0;
        pa.playing = pa.mode != .once;
        return;
    }
    switch (pa.mode) {
        // A hair of slack so a duration that is a whole number of ticks ends on that tick even
        // though the sum of the tick lengths is a little short.
        .once => if (pa.t >= pa.duration * (1.0 - 1e-5)) {
            pa.t = pa.duration;
            pa.playing = false;
        },
        .loop => pa.t = m.det.mod(pa.t, pa.duration),
        .pingpong => pa.t = m.det.mod(pa.t, pa.duration * 2),
    }
}

/// 0..1 along the path, after the easing curve.
fn pathProgress(pa: *const CameraPath2D) f32 {
    if (pa.duration <= 0) return 1;
    var u = pa.t / pa.duration;
    if (pa.mode == .pingpong and u > 1) u = 2 - u;
    return pa.ease.apply(u);
}

fn resolve(out: *brain_mod.Output, cand: ?Cand, dt: f32, snapping: bool) void {
    const c = cand orelse {
        out.live = Entity.null_entity;
        out.prev = out.cur;
        return;
    };
    var cut = snapping or !out.valid;
    var started = false;
    if (!out.live.eql(c.e)) {
        if (!cut) switch (c.blend) {
            .cut => cut = true,
            .ease => |b| if (b.seconds > 0) {
                out.blend = .{ .active = true, .from = out.cur, .t = 0, .seconds = b.seconds, .curve = b.curve };
                started = true;
            } else {
                cut = true;
            },
        };
        out.live = c.e;
    }
    if (cut) out.blend.active = false;
    var final = c.view;
    if (out.blend.active) {
        if (!started) out.blend.t += dt;
        if (out.blend.t >= out.blend.seconds) {
            out.blend.active = false;
        } else {
            final = View2D.mix(out.blend.from, c.view, out.blend.curve.apply(out.blend.t / out.blend.seconds));
        }
    }
    out.prev = if (cut) final else out.cur;
    out.cur = final;
    out.valid = true;
}
