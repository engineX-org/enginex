//! The hero's scarf: two painted cloth tails driven by spring-based secondary animation.
//! Each tail is a chain of fixed-length segments described by angles,
//! eased toward where the "air" pushes the cloth.
const e = @import("enginex");
const m = e.math;
const gfx = e.gfx;
const Vec2 = m.Vec2;
const Color = m.Color;
const v2 = m.v2;

const segments = 10;
const root_stiff: f32 = 150.0;
const tip_stiff: f32 = 38.0;
const damping_ratio: f32 = 0.86;

const Tail = struct {
    angles: [segments]f32 = @splat(m.pi * 0.5),
    spins: [segments]f32 = @splat(0),
    root: Vec2 = .{},
    len: f32,
    width: f32,
    offset: Vec2,
    phase: f32,
    lag: f32,
};

pub const Scarf = struct {
    facing: f32 = 1,
    t: f32 = 0,
    origin: Vec2 = .{},
    tails: [2]Tail = .{
        .{ .len = 5.2, .width = 13.0, .offset = v2(0, 0), .phase = 0, .lag = 1.0 },
        .{ .len = 4.1, .width = 10.5, .offset = v2(2, 3), .phase = 1.3, .lag = 1.25 },
    },
    prev_vel: Vec2 = .{},
    accel: Vec2 = .{},
    wave_amp: f32 = 0,
    wave_phase: f32 = 0,

    pub fn reset(s: *Scarf, at: Vec2) void {
        s.origin = at.add(v2(6, 50));
        s.prev_vel = .{};
        s.accel = .{};
        s.wave_amp = 0;
        for (&s.tails) |*tail| {
            const down = m.pi * 0.5 + 0.25 * -s.facing;
            tail.angles = @splat(down);
            tail.spins = @splat(0);
            tail.root = at.add(tail.offset);
        }
    }

    pub fn step(s: *Scarf, o: struct { delta: f32, at: Vec2, vel: Vec2, face: f32, body: Vec2 }) void {
        s.t += o.delta;
        s.origin = o.body;
        s.facing = o.face;
        const raw_acc = o.vel.sub(s.prev_vel).scale(1.0 / @max(o.delta, 0.0001));
        s.prev_vel = o.vel;
        s.accel = s.accel.lerp(raw_acc.limitLength(6000.0), 1.0 - m.det.exp(-12.0 * o.delta));
        const speed = o.vel.length();
        const speed_k = m.clamp(speed / 360.0, 0.0, 1.2);
        s.wave_amp = m.lerp(s.wave_amp, 0.32 * m.clamp01(speed_k), 1.0 - m.det.exp(-4.0 * o.delta));
        s.wave_phase += o.delta * (5.0 + 6.0 * speed_k);

        const air = o.vel.scale(-1.0 / 260.0).sub(s.accel.scale(1.0 / 5200.0));
        const gravity = v2(0, 1);
        const drape = v2(-s.facing * 0.22, 0);
        const idle_sway = m.valueNoise1(s.t * 0.6 * 0.35 * 2.0, 11) * 0.16;
        const sum = air.add(gravity).add(drape);
        const want = if (sum.length() > 0.001) sum.normalized() else gravity;

        for (&s.tails) |*tail| {
            const base_target = want.angle();
            for (0..segments) |si| {
                const k = @as(f32, @floatFromInt(si)) / (segments - 1);
                const stiff = m.lerp(root_stiff, tip_stiff, k) / tail.lag;
                const damp = 2.0 * @sqrt(stiff) * damping_ratio;
                var target = if (si == 0) base_target else m.lerpAngle(base_target, tail.angles[si - 1], 0.55);
                target += m.det.sin(s.wave_phase + tail.phase - @as(f32, @floatFromInt(si)) * 0.7) * s.wave_amp * (0.25 + k);
                target += idle_sway * (0.3 + k) * (1.0 - m.clamp01(speed_k));
                const err = m.angleDifference(tail.angles[si], target);
                tail.spins[si] += (err * stiff - tail.spins[si] * damp) * o.delta;
                tail.angles[si] += tail.spins[si] * o.delta;
            }
            tail.root = o.at.add(tail.offset);
        }
    }

    fn points(tail: *const Tail, out: *[segments + 1]Vec2) void {
        var p = tail.root;
        out[0] = p;
        for (0..segments) |si| {
            p = p.add(Vec2.fromAngle(tail.angles[si]).scale(tail.len));
            out[si + 1] = p;
        }
    }

    /// Catmull-Rom smoothing, three samples per segment.
    fn smooth(pts: []const Vec2, out: []Vec2) usize {
        const n = pts.len;
        var o: usize = 0;
        for (0..n - 1) |i| {
            const p0 = pts[if (i == 0) 0 else i - 1];
            const p1 = pts[i];
            const p2 = pts[i + 1];
            const p3 = pts[@min(i + 2, n - 1)];
            for (0..3) |kk| {
                const u = @as(f32, @floatFromInt(kk)) / 3.0;
                const a = p1.scale(2.0);
                const b = p2.sub(p0).scale(u);
                const cc = p0.scale(2.0).sub(p1.scale(5.0)).add(p2.scale(4.0)).sub(p3).scale(u * u);
                const d = p0.neg().add(p1.scale(3.0)).sub(p2.scale(3.0)).add(p3).scale(u * u * u);
                out[o] = a.add(b).add(cc).add(d).scale(0.5);
                o += 1;
            }
        }
        out[o] = pts[n - 1];
        return o + 1;
    }

    /// Draws in world space; `body` is the interpolated body position this frame, so the
    /// cloth moves with the hero between physics ticks.
    pub fn draw(s: *const Scarf, assets: *e.Assets, cv: *gfx.Canvas, body: Vec2, tint_mul: Color) void {
        const tex_long = assets.texture("art/v3/scarf_long.png");
        const tex_short = assets.texture("art/v3/scarf_short.png");
        const order = [2]usize{ 1, 0 };
        for (order) |i| {
            const tail = &s.tails[i];
            const tex = if (i == 0) tex_long else tex_short;
            var raw: [segments + 1]Vec2 = undefined;
            points(tail, &raw);
            var c: [segments * 3 + 1]Vec2 = undefined;
            const n = smooth(&raw, &c);
            for (c[0..n]) |*p| p.* = p.sub(s.origin).add(body);
            const tint = (if (i == 1) Color.rgb(0.8, 0.74, 0.74) else Color.white).mul(tint_mul);
            var prev_l = Vec2{};
            var prev_r = Vec2{};
            for (0..n) |k| {
                const a = c[if (k == 0) 0 else k - 1];
                const b = c[@min(k + 1, n - 1)];
                const nrm = b.sub(a).normalized().orthogonal();
                const u = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n - 1));
                const half = tail.width * 0.5 * (1.0 - 0.3 * u);
                const l = c[k].add(nrm.scale(half));
                const r = c[k].sub(nrm.scale(half));
                if (k > 0) {
                    const uo = @as(f32, @floatFromInt(k - 1)) / @as(f32, @floatFromInt(n - 1));
                    cv.quad(.{ .tex = tex, .repeat = false, .p = .{ prev_l, l, r, prev_r }, .uv = .{ v2(uo, 0), v2(u, 0), v2(u, 1), v2(uo, 1) }, .col = .{ tint, tint, tint, tint } });
                }
                prev_l = l;
                prev_r = r;
            }
        }
    }
};
