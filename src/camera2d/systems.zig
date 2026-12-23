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
const std = @import("std");
const m = @import("../math.zig");
const ecs = @import("../ecs/ecs.zig");
const phys = @import("../physics2d/components.zig");
const comps = @import("components.zig");
const brain_mod = @import("brain.zig");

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
    run(w, brain, w.dt, false, null);
}

/// Places cameras at where they want to be, without damping, dead zone or look-ahead movement, and
/// cuts every output to its live camera. `only` limits the placing to one camera.
pub fn snap(w: *ecs.World, only: ?Entity) void {
    run(w, brainOf(w), 0, true, only);
}

fn targetPos(w: *ecs.World, e: Entity) ?Vec2 {
    if (e.isNull() or !w.isAlive(e)) return null;
    return (tf.world2D(w, e) orelse return null).pos;
}

fn run(w: *ecs.World, brain: *CameraBrain2D, dt: f32, snapping: bool, only: ?Entity) void {
    var best: [brain_mod.max_outputs]?Cand = @splat(null);
    const q = w.query(.{ *Camera2D, *Transform2D, ?*CameraFollow2D, ?*CameraLookAhead2D, ?CameraDeadZone2D, ?CameraConfiner2D, ?*CameraShake2D, ?*CameraPath2D });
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
                cam.rt.enabled_tick = brain.tick;
            }
            const oi = @min(cam.output, brain.output_count - 1);
            const out = &brain.outputs[oi];
            // A camera under a parent keeps its Transform2D local to it; it is steered in world space.
            const pg: ?tf.GlobalTransform2D = if (w.get(tf.ChildOf, ents[i])) |co| (if (co.parent.isNull()) null else tf.computeWorld2D(w, co.parent)) else null;
            var wt: Transform2D = if (pg) |g| tr.under(g).local() else tr.*;
            const follow: ?*CameraFollow2D = if (fs.len > 0) &fs[i] else null;
            const shake: ?*CameraShake2D = if (ss.len > 0) &ss[i] else null;
            if (only == null or ents[i].eql(only.?)) {
                stepCamera(w, out.view_size, cam, &wt, .{
                    .follow = follow,
                    .look = if (ls.len > 0) &ls[i] else null,
                    .dead = if (ds.len > 0) &ds[i] else null,
                    .conf = if (cs.len > 0) &cs[i] else null,
                    .shake = shake,
                    .path = if (ps.len > 0) &ps[i] else null,
                }, dt, snapping);
            }
            if (pg) |g| tr.* = tf.GlobalTransform2D.of(wt).relativeTo(g) else tr.* = wt;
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
    for (brain.outputs[0..brain.output_count], 0..) |*out, oi| resolve(out, best[oi], dt, snapping);
}

const Parts = struct {
    follow: ?*CameraFollow2D,
    look: ?*CameraLookAhead2D,
    dead: ?*const CameraDeadZone2D,
    conf: ?*const CameraConfiner2D,
    shake: ?*CameraShake2D,
    path: ?*CameraPath2D,
};

fn stepCamera(w: *ecs.World, view_size: Vec2, cam: *const Camera2D, tr: *Transform2D, p: Parts, dt: f32, snapping: bool) void {
    if (p.shake) |s| {
        if (!snapping) {
            s.trauma = @max(s.trauma - dt * s.decay, 0);
            s.phase.x = m.det.mod(s.phase.x + s.frequency.x * dt, m.TAU);
            s.phase.y = m.det.mod(s.phase.y + s.frequency.y * dt, m.TAU);
            const sq = s.trauma * s.trauma;
            s.offset = .{ .x = m.det.sin(s.phase.x) * s.amplitude.x * sq, .y = m.det.cos(s.phase.y) * s.amplitude.y * sq };
        }
    }
    if (p.path) |pa| {
        if (pa.playing and pa.points.len > 0) {
            if (!snapping) advancePath(pa, dt);
            tr.pos = CameraPath2D.pointAt(pa.points, pathProgress(pa));
            return;
        }
    }

    const half = view_size.scale(0.5 / cam.zoom);
    const target: Entity = if (p.follow) |f| f.target else Entity.null_entity;

    // 3. The region the probe is in.
    var region: ?*const comps.Region = null;
    if (p.conf) |c| {
        if (c.regions.len > 0) {
            const probe_e = if (!c.probe.isNull()) c.probe else target;
            if (targetPos(w, probe_e)) |pp| {
                const probe = pp.add(c.probe_offset);
                for (c.regions) |*r| {
                    if (r.rect.hasPoint(probe)) {
                        region = r;
                        break;
                    }
                }
            }
        }
    }

    // 4 and 5. CameraFollow2D and look-ahead.
    var want = tr.pos;
    if (p.follow) |f| {
        if (targetPos(w, f.target)) |tp| {
            const scale: Vec2 = if (region) |r| r.offset_scale else .one;
            want = tp.add(f.offset.mul(scale));
            if (p.look) |l| {
                stepLookAhead(w, l, f.target, tp, if (snapping) 0 else dt, snapping);
                want.x += l.value;
            }
        }
        // 6. Dead zone.
        if (p.dead) |d| {
            if (!snapping) {
                const delta = want.sub(tr.pos);
                want = tr.pos.add(.{ .x = outside(delta.x, d.half_size.x), .y = outside(delta.y, d.half_size.y) });
            }
        }
    }

    // 7. Region, on the target (`clamp = .target`) before damping, or on the view after it.
    const clamp_view = if (p.conf) |c| c.clamp == .view else false;
    if (region) |r| {
        if (!clamp_view) want = clampRegion(r, want, half);
    }

    // 8. Damping.
    const k: f32 = if (snapping) 1.0 else if (p.follow) |f| f.damping.factor(dt) else 1.0;
    tr.pos = if (k >= 1.0) want else tr.pos.add(want.sub(tr.pos).scale(k));
    if (region) |r| {
        if (clamp_view) tr.pos = clampRegion(r, tr.pos, half);
    }

    // 9. World limits.
    if (p.conf) |c| {
        if (c.limits) |lim| tr.pos = CameraConfiner2D.clampInto(lim, tr.pos, half);
    }
}

fn clampRegion(r: *const comps.Region, p: Vec2, half: Vec2) Vec2 {
    const end = r.rect.end();
    return .{
        .x = if (r.free_x) p.x else CameraConfiner2D.clampAxis(p.x, r.rect.pos.x, end.x, half.x),
        .y = if (r.free_y) p.y else CameraConfiner2D.clampAxis(p.y, r.rect.pos.y, end.y, half.y),
    };
}

/// How far `delta` is beyond `half`, with its sign; 0 inside.
fn outside(delta: f32, half: f32) f32 {
    if (@abs(delta) <= half) return 0;
    return delta - m.sign(delta) * half;
}

fn stepLookAhead(w: *ecs.World, l: *CameraLookAhead2D, target: Entity, tp: Vec2, dt: f32, snapping: bool) void {
    var vel: Vec2 = .{};
    if (w.get(phys.Body2D, target)) |b| {
        vel = b.velocity;
    } else if (l.rt.have_last and dt > 0) {
        vel = tp.sub(l.rt.last_pos).scale(1.0 / dt);
    }
    if (!snapping) {
        l.rt.last_pos = tp;
        l.rt.have_last = true;
    }
    if (dt <= 0) return;
    const dir: f32 = if (w.get(Facing, target)) |f| f.dir else m.sign(vel.x);
    const goal = if (@abs(vel.x) > l.min_speed) dir * l.distance else l.value;
    l.value = m.lerp(l.value, goal, 1.0 - m.det.exp(-l.rate * dt));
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
