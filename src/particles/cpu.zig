//! The particle simulation on the CPU: the fallback on a device without compute shaders, and the
//! reference the GPU's result is checked against. It is `src/shaders/particles_sim.glsl` line by line,
//! on the same `StepParams`, so a change to one is a change to the other.
const std = @import("std");
const proc = @import("process.zig");

const StepParams = proc.StepParams;
const V4 = [4]f32;
const V3 = @Vector(3, f32);

/// The three state images of a simulation, texel by texel (see the shader for what they hold).
pub const State = struct {
    width: u32,
    a: []V4,
    b: []V4,
    c: []V4,

    pub fn init(alloc: std.mem.Allocator, amount: u32, width: u32) !State {
        const n = @as(usize, proc.stateHeight(amount, width)) * width;
        const a = try alloc.alloc(V4, n);
        errdefer alloc.free(a);
        const b = try alloc.alloc(V4, n);
        errdefer alloc.free(b);
        const c = try alloc.alloc(V4, n);
        var s: State = .{ .width = width, .a = a, .b = b, .c = c };
        s.clear();
        return s;
    }

    pub fn deinit(s: *State, alloc: std.mem.Allocator) void {
        alloc.free(s.a);
        alloc.free(s.b);
        alloc.free(s.c);
        s.* = undefined;
    }

    /// Every particle dead, none spawned.
    pub fn clear(s: *State) void {
        @memset(s.a, .{ 0, 0, 0, -1 });
        @memset(s.b, .{ 0, 0, 0, -1 });
        @memset(s.c, .{ 1, 0, 0, 0 });
    }
};

fn pcg(v: u32) u32 {
    const s = v *% 747796405 +% 2891336453;
    const w = ((s >> @intCast((s >> 28) +% 4)) ^ s) *% 277803737;
    return (w >> 22) ^ w;
}

fn rnd(seed: u32, i: u32, c: u32, ch: u32) f32 {
    var h = pcg(seed ^ pcg(i +% 0x9e3779b9 *% (ch +% 1)));
    h = pcg(h +% c *% 0x85ebca6b);
    return @as(f32, @floatFromInt(h >> 8)) * (1.0 / 16777216.0);
}

fn lattice(x: i32, y: i32, z: i32, seed: u32) f32 {
    const h = pcg((@as(u32, @bitCast(x)) *% 73856093) ^ (@as(u32, @bitCast(y)) *% 19349663) ^ (@as(u32, @bitCast(z)) *% 83492791) ^ seed);
    return @as(f32, @floatFromInt(h >> 8)) * (2.0 / 16777216.0) - 1.0;
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

fn noise3(p: V3, seed: u32) f32 {
    const f = @floor(p);
    const t = p - f;
    const u = t * t * (@as(V3, @splat(3)) - @as(V3, @splat(2)) * t);
    const x: i32 = @intFromFloat(f[0]);
    const y: i32 = @intFromFloat(f[1]);
    const z: i32 = @intFromFloat(f[2]);
    const c000 = lattice(x, y, z, seed);
    const c100 = lattice(x + 1, y, z, seed);
    const c010 = lattice(x, y + 1, z, seed);
    const c110 = lattice(x + 1, y + 1, z, seed);
    const c001 = lattice(x, y, z + 1, seed);
    const c101 = lattice(x + 1, y, z + 1, seed);
    const c011 = lattice(x, y + 1, z + 1, seed);
    const c111 = lattice(x + 1, y + 1, z + 1, seed);
    const x00 = mix(c000, c100, u[0]);
    const x10 = mix(c010, c110, u[0]);
    const x01 = mix(c001, c101, u[0]);
    const x11 = mix(c011, c111, u[0]);
    return mix(mix(x00, x10, u[1]), mix(x01, x11, u[1]), u[2]);
}

fn v3(x: f32, y: f32, z: f32) V3 {
    return .{ x, y, z };
}

fn dot(a: V3, b: V3) f32 {
    const p = a * b;
    return p[0] + p[1] + p[2];
}

fn len(a: V3) f32 {
    return @sqrt(dot(a, a));
}

fn splat(x: f32) V3 {
    return @splat(x);
}

fn cross(a: V3, b: V3) V3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn normalize(a: V3) V3 {
    return a / splat(len(a));
}

fn xfPoint(r: [3]V4, p: V3) V3 {
    return .{
        r[0][0] * p[0] + r[0][1] * p[1] + r[0][2] * p[2] + r[0][3],
        r[1][0] * p[0] + r[1][1] * p[1] + r[1][2] * p[2] + r[1][3],
        r[2][0] * p[0] + r[2][1] * p[1] + r[2][2] * p[2] + r[2][3],
    };
}

fn xfDir(r: [3]V4, d: V3) V3 {
    return .{
        r[0][0] * d[0] + r[0][1] * d[1] + r[0][2] * d[2],
        r[1][0] * d[0] + r[1][1] * d[1] + r[1][2] * d[2],
        r[2][0] * d[0] + r[2][1] * d[1] + r[2][2] * d[2],
    };
}

fn mixRows(a: [3]V4, b: [3]V4, s: f32) [3]V4 {
    var o: [3]V4 = undefined;
    for (0..3) |r| for (0..4) |c| {
        o[r][c] = mix(a[r][c], b[r][c], s);
    };
    return o;
}

fn sampleShape(p: *const StepParams, r0: f32, r1: f32, r2: f32) V3 {
    const kind: i32 = @intFromFloat(p.p3[0] + 0.5);
    const e = v3(p.ext[0], p.ext[1], p.ext[2]);
    if (p.vel[3] > 0.5) {
        if (kind == 1 or kind == 2) {
            const ang = 6.2831853 * r0;
            const r = e[0] * (if (kind == 1) @sqrt(r2) else 1.0);
            return v3(@cos(ang) * r, @sin(ang) * r, 0.0);
        }
        if (kind == 3) return v3(r0 * 2.0 - 1.0, r1 * 2.0 - 1.0, 0.0) * v3(e[0], e[1], 0.0);
        if (kind == 4) {
            const ang = 6.2831853 * r0;
            const inner = @min(p.p3[1], e[0]);
            const r = @sqrt(mix(inner * inner, e[0] * e[0], r1));
            return v3(@cos(ang) * r, @sin(ang) * r, 0.0);
        }
        return splat(0);
    }
    if (kind == 1 or kind == 2) {
        const z = 2.0 * r0 - 1.0;
        const phi = 6.2831853 * r1;
        const s = @sqrt(@max(0.0, 1.0 - z * z));
        const r = e[0] * (if (kind == 1) std.math.pow(f32, r2, 1.0 / 3.0) else 1.0);
        return v3(s * @cos(phi), z, s * @sin(phi)) * splat(r);
    }
    if (kind == 3) return v3(r0 * 2.0 - 1.0, r1 * 2.0 - 1.0, r2 * 2.0 - 1.0) * e;
    if (kind == 4) {
        const ang = 6.2831853 * r0;
        const inner = @min(p.p3[1], e[0]);
        const r = @sqrt(mix(inner * inner, e[0] * e[0], r1));
        return v3(@cos(ang) * r, (r2 * 2.0 - 1.0) * e[1], @sin(ang) * r);
    }
    return splat(0);
}

fn sampleCone(d: V3, spread: f32, flatness: f32, r1: f32, r2: f32, planar: bool) V3 {
    if (planar) {
        const ang = std.math.atan2(d[1], d[0]) + (r1 * 2.0 - 1.0) * spread;
        return v3(@cos(ang), @sin(ang), 0.0);
    }
    const cs = 1.0 - r1 * (1.0 - @cos(spread));
    const sn = @sqrt(@max(0.0, 1.0 - cs * cs));
    const phi = 6.2831853 * r2;
    const up = if (@abs(d[1]) < 0.99) v3(0, 1, 0) else v3(1, 0, 0);
    const t1 = normalize(cross(up, d));
    const t2 = cross(d, t1);
    return normalize(d * splat(cs) + t1 * splat(sn * @cos(phi)) + t2 * splat(sn * @sin(phi) * (1.0 - flatness)));
}

fn integrate(p: *const StepParams, pos: *V3, vlc: *V3, h: f32, seed: u32, i: u32, c: u32, time: f32) bool {
    const lin = mix(p.acc0[0], p.acc0[1], rnd(seed, i, c, 7));
    const rad = mix(p.acc0[2], p.acc0[3], rnd(seed, i, c, 8));
    const tan_a = mix(p.acc1[0], p.acc1[1], rnd(seed, i, c, 9));
    const damp = mix(p.acc1[2], p.acc1[3], rnd(seed, i, c, 10));
    const planar = p.vel[3] > 0.5;
    var force = v3(p.grav[0], p.grav[1], p.grav[2]);
    const speed = len(vlc.*);
    if (lin != 0.0 and speed > 1e-6) force += vlc.* / splat(speed) * splat(lin);
    const away = pos.* - v3(p.origin[0], p.origin[1], p.origin[2]);
    const dist = len(away);
    if (dist > 1e-6) {
        const r = away / splat(dist);
        force += r * splat(rad);
        const t = if (planar) cross(v3(0, 0, 1), r) else cross(r, v3(0, 1, 0));
        const tl = len(t);
        if (tl > 1e-6) force += t / splat(tl) * splat(tan_a);
    }
    if (p.turb[0] != 0.0) {
        const q = pos.* * splat(p.turb[1]) + splat(time * p.turb[2]);
        var n = v3(noise3(q, seed), noise3(q + v3(31.4, 17.3, 47.9), seed), noise3(q + v3(-23.1, 61.7, 5.3), seed));
        if (planar) n[2] = 0.0;
        force += n * splat(p.turb[0] * p.turb[3]);
    }
    vlc.* += force * splat(h);
    if (damp > 0.0) {
        const s = len(vlc.*);
        if (s > 1e-6) vlc.* *= splat(@max(s - damp * h, 0.0) / s);
    }
    pos.* += vlc.* * splat(h);
    const mode: i32 = @intFromFloat(p.p2[3] + 0.5);
    if (mode != 0 and p.p2[2] < 0.5) {
        const n: usize = @intFromFloat(p.off[3] + 0.5);
        const radius = p.ext[3];
        for (0..n) |k| {
            const rows = [3]V4{ p.col0[k], p.col1[k], p.col2[k] };
            const lp = xfPoint(rows, pos.*);
            const kind: i32 = @intFromFloat(p.colp[k][0] + 0.5);
            var sd: f32 = undefined;
            var nl: V3 = undefined;
            if (kind == 0) {
                sd = lp[1];
                nl = v3(0, 1, 0);
            } else if (kind == 1) {
                const l = len(lp);
                sd = l - p.colp[k][1];
                nl = if (l > 1e-6) lp / splat(l) else v3(0, 1, 0);
            } else {
                const hx = v3(p.colp[k][1], p.colp[k][2], p.colp[k][3]);
                const q = @abs(lp) - hx;
                const s = v3(if (lp[0] < 0) -1 else 1, if (lp[1] < 0) -1 else 1, if (lp[2] < 0) -1 else 1);
                if (@max(q[0], @max(q[1], q[2])) < 0.0) {
                    sd = @max(q[0], @max(q[1], q[2]));
                    if (q[0] >= q[1] and q[0] >= q[2]) {
                        nl = v3(s[0], 0, 0);
                    } else if (q[1] >= q[2]) {
                        nl = v3(0, s[1], 0);
                    } else {
                        nl = v3(0, 0, s[2]);
                    }
                } else {
                    const o = @max(q, splat(0));
                    sd = len(o);
                    nl = if (sd > 1e-6) o * s / splat(sd) else v3(0, 1, 0);
                }
            }
            if (sd < radius) {
                if (mode == 2) return false;
                const nw = splat(nl[0]) * v3(rows[0][0], rows[0][1], rows[0][2]) + splat(nl[1]) * v3(rows[1][0], rows[1][1], rows[1][2]) + splat(nl[2]) * v3(rows[2][0], rows[2][1], rows[2][2]);
                pos.* += nw * splat(radius - sd);
                const vn = dot(vlc.*, nw);
                if (vn < 0.0) {
                    vlc.* -= splat((1.0 + p.p3[2]) * vn) * nw;
                    const vt = vlc.* - nw * splat(dot(vlc.*, nw));
                    vlc.* -= vt * splat(p.p3[3]);
                }
            }
        }
    }
    return true;
}

/// Runs one step on every particle of `state`, reading and writing it in place.
pub fn step(state: *State, p: *const StepParams) void {
    const amount = p.p0[0];
    const n: u32 = @intFromFloat(amount);
    const seed: u32 = @bitCast(p.ip[0]);
    var i: u32 = 0;
    while (i < n) : (i += 1) stepOne(state, p, amount, seed, i);
}

fn stepOne(state: *State, p: *const StepParams, amount: f32, seed: u32, i: u32) void {
    const at: usize = i;
    const t1 = p.p0[2];
    const dt = p.p0[3];
    const life_time = p.p1[0];
    const phase = mix(@as(f32, @floatFromInt(i)) / amount, rnd(seed, i, 0, 15), p.p1[3]);
    const delay = (1.0 - p.p1[1]) * life_time * phase;
    const cyc: f32 = if (t1 >= delay) @floor((t1 - delay) / life_time) else -1.0;
    var pos = v3(state.a[at][0], state.a[at][1], state.a[at][2]);
    var age = state.a[at][3];
    var vlc = v3(state.b[at][0], state.b[at][1], state.b[at][2]);
    var stored = state.b[at][3];
    var life = state.c[at][0];
    var rands = v3(state.c[at][1], state.c[at][2], state.c[at][3]);
    const emitting = p.p2[0] > 0.5;
    const one_shot = p.p2[1] > 0.5;
    const local = p.p2[2] > 0.5;

    if (cyc > stored) {
        stored = cyc;
        age = -1.0;
        if (emitting and (!one_shot or cyc < 0.5)) {
            const c: u32 = @intFromFloat(cyc);
            const elapsed = std.math.clamp(t1 - (delay + cyc * life_time), 0.0, dt);
            const s: f32 = if (dt > 0.0) 1.0 - elapsed / dt else 1.0;
            const rows = mixRows(p.prev, p.cur, s);
            const lp = sampleShape(p, rnd(seed, i, c, 1), rnd(seed, i, c, 2), rnd(seed, i, c, 3)) + v3(p.off[0], p.off[1], p.off[2]);
            const d = sampleCone(v3(p.dir[0], p.dir[1], p.dir[2]), p.dir[3], p.vel[0], rnd(seed, i, c, 4), rnd(seed, i, c, 5), p.vel[3] > 0.5);
            const v = d * splat(mix(p.vel[1], p.vel[2], rnd(seed, i, c, 6)));
            if (local) {
                pos = lp;
                vlc = v;
            } else {
                pos = xfPoint(rows, lp);
                vlc = xfDir(rows, v);
            }
            life = life_time * (1.0 - p.p1[2] * rnd(seed, i, c, 0));
            rands = v3(rnd(seed, i, c, 11), rnd(seed, i, c, 12), rnd(seed, i, c, 13));
            age = 0.0;
            if (elapsed > 0.0) {
                age = if (integrate(p, &pos, &vlc, elapsed, seed, i, c, t1)) elapsed else -1.0;
            }
        }
    } else if (age >= 0.0) {
        const c: u32 = @intFromFloat(@max(stored, 0.0));
        if (integrate(p, &pos, &vlc, dt, seed, i, c, t1)) {
            age += dt;
        } else age = life;
    }
    if (age >= life) age = -1.0;

    state.a[at] = .{ pos[0], pos[1], pos[2], age };
    state.b[at] = .{ vlc[0], vlc[1], vlc[2], stored };
    state.c[at] = .{ life, rands[0], rands[1], rands[2] };
}

fn testParams(proc_: proc.Process, cfg: proc.Config, t0: f32, t1: f32) StepParams {
    return proc.pack(&proc_, cfg, .{ .t0 = t0, .t1 = t1, .dt = t1 - t0 }, &.{});
}

test "particles: a burst with gravity lands where the parabola says" {
    const alloc = std.testing.allocator;
    var s = try State.init(alloc, 64, 64);
    defer s.deinit(alloc);
    const pr: proc.Process = .{
        .direction = .{ .x = 0, .y = 1, .z = 0 },
        .spread = 0,
        .initial_velocity_min = 5,
        .initial_velocity_max = 5,
    };
    const cfg: proc.Config = .{ .amount = 64, .lifetime = 4, .explosiveness = 1, .one_shot = true, .width = 64 };
    const dt: f32 = 1.0 / 60.0;
    var t: f32 = 0;
    for (0..60) |_| {
        step(&s, &testParams(pr, cfg, t, t + dt));
        t += dt;
    }
    // After a second: y = v t - g t^2 / 2 with the half step of the semi-implicit scheme added.
    const expect = 5.0 * t - 9.8 * t * t / 2.0 - 9.8 * t * dt / 2.0;
    for (s.a[0..64]) |a| {
        try std.testing.expect(a[3] > 0.9);
        try std.testing.expectApproxEqAbs(expect, a[1], 0.02);
        try std.testing.expectApproxEqAbs(@as(f32, 0), a[0], 1e-4);
    }
}

test "particles: the same steps give the same bits" {
    const alloc = std.testing.allocator;
    var s1 = try State.init(alloc, 500, 128);
    defer s1.deinit(alloc);
    var s2 = try State.init(alloc, 500, 128);
    defer s2.deinit(alloc);
    const pr: proc.Process = .{ .emission_shape = .sphere, .spread = 180, .initial_velocity_min = 1, .initial_velocity_max = 3, .turbulence_strength = 2 };
    const cfg: proc.Config = .{ .amount = 500, .lifetime = 2, .width = 128, .seed = 7 };
    var t: f32 = 0;
    for (0..90) |_| {
        const p = testParams(pr, cfg, t, t + 1.0 / 60.0);
        step(&s1, &p);
        step(&s2, &p);
        t += 1.0 / 60.0;
    }
    try std.testing.expectEqualSlices(V4, s1.a, s2.a);
    var alive: usize = 0;
    for (s1.a) |a| {
        if (a[3] >= 0) alive += 1;
    }
    try std.testing.expect(alive > 200);
}
