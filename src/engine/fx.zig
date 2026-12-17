//! Tweens, delayed calls and CPU particles: the parts of Godot's Tween, SceneTreeTimer and
//! CPUParticles2D that the game uses.
const std = @import("std");
const m = @import("math.zig");
const gfx = @import("gfx.zig");
const fileio = @import("fileio.zig");
const Vec2 = m.Vec2;
const Color = m.Color;
const v2 = m.v2;
const alloc = fileio.alloc;

pub const Ease = enum { linear, quad_in, sine_in_out };

pub const Callback = struct {
    f: *const fn (ctx: *anyopaque, arg: u32) void,
    ctx: *anyopaque,
    arg: u32 = 0,
};

const Item = struct {
    target: ?*f32,
    from: f32 = 0,
    to: f32 = 0,
    delay: f32,
    dur: f32,
    t: f32 = 0,
    started: bool = false,
    ease: Ease = .linear,
    cb: ?Callback = null,
    real_time: bool = false,
};

/// Each entry waits `delay`, then animates `target` from its value at that moment to `to`
/// (Godot captures the start value when a tweener begins), or fires a callback.
pub const Tweens = struct {
    items: std.ArrayList(Item) = .empty,

    pub fn to(tw: *Tweens, target: *f32, value: f32, dur: f32, delay: f32) void {
        tw.items.append(alloc, .{ .target = target, .to = value, .dur = dur, .delay = delay }) catch @panic("oom");
    }
    pub fn toEase(tw: *Tweens, target: *f32, value: f32, dur: f32, delay: f32, ease: Ease) void {
        tw.items.append(alloc, .{ .target = target, .to = value, .dur = dur, .delay = delay, .ease = ease }) catch @panic("oom");
    }
    pub fn call(tw: *Tweens, delay: f32, cb: Callback) void {
        tw.items.append(alloc, .{ .target = null, .dur = 0, .delay = delay, .cb = cb }) catch @panic("oom");
    }
    /// Timer that ignores Engine.time_scale (Godot create_timer(..., ignore_time_scale=true)).
    pub fn callReal(tw: *Tweens, delay: f32, cb: Callback) void {
        tw.items.append(alloc, .{ .target = null, .dur = 0, .delay = delay, .cb = cb, .real_time = true }) catch @panic("oom");
    }
    pub fn cancelTarget(tw: *Tweens, target: *f32) void {
        var i: usize = 0;
        while (i < tw.items.items.len) {
            if (tw.items.items[i].target == target) _ = tw.items.orderedRemove(i) else i += 1;
        }
    }
    pub fn clear(tw: *Tweens) void {
        tw.items.clearRetainingCapacity();
    }

    pub fn update(tw: *Tweens, dt: f32, real_dt: f32) void {
        var i: usize = 0;
        while (i < tw.items.items.len) {
            var it = &tw.items.items[i];
            const step = if (it.real_time) real_dt else dt;
            // A paused clock leaves the target alone, so code may set it while paused.
            if (step <= 0) {
                i += 1;
                continue;
            }
            if (it.delay > 0) {
                it.delay -= step;
                if (it.delay > 0) {
                    i += 1;
                    continue;
                }
            }
            if (it.cb) |cb| {
                _ = tw.items.orderedRemove(i);
                cb.f(cb.ctx, cb.arg); // may append new items
                continue;
            }
            const target = it.target.?;
            if (!it.started) {
                it.started = true;
                it.from = target.*;
            }
            it.t += step;
            const k = if (it.dur <= 0) 1.0 else m.clamp01(it.t / it.dur);
            const e = switch (it.ease) {
                .linear => k,
                .quad_in => k * k,
                .sine_in_out => -(@cos(m.PI * k) - 1.0) * 0.5,
            };
            target.* = m.lerp(it.from, it.to, e);
            if (k >= 1.0) _ = tw.items.orderedRemove(i) else i += 1;
        }
    }
};

// ----------------------------------------------------------------------------- particles

pub const EmissionShape = union(enum) {
    point,
    rect: Vec2, // half extents
    sphere: f32, // radius
};

pub const ParticleParams = struct {
    amount: u32 = 8,
    lifetime: f32 = 1,
    one_shot: bool = false,
    explosiveness: f32 = 0,
    preprocess: f32 = 0,
    shape: EmissionShape = .point,
    direction: Vec2 = v2(1, 0),
    spread: f32 = 45, // degrees
    gravity: Vec2 = v2(0, 980),
    vel_min: f32 = 0,
    vel_max: f32 = 0,
    damping_min: f32 = 0,
    damping_max: f32 = 0,
    radial_min: f32 = 0,
    radial_max: f32 = 0,
    scale_min: f32 = 1,
    scale_max: f32 = 1,
    color: Color = .white,
    /// Optional colour ramp over the lifetime (up to three stops, Godot Gradient points).
    ramp: ?[3]struct { at: f32, c: Color } = null,
    ramp_n: u8 = 2,
    z: i32 = 0,
};

const P = struct {
    pos: Vec2 = .{},
    vel: Vec2 = .{},
    age: f32 = 0,
    scale: f32 = 1,
    damp: f32 = 0,
    radial: f32 = 0,
    origin: Vec2 = .{},
    alive: bool = false,
};

pub const Emitter = struct {
    p: ParticleParams,
    pos: Vec2 = .{},
    emitting: bool = true,
    parts: []P = &.{},
    cycle_t: f32 = 0,
    finished: bool = false,
    /// Particles alive after the last update (read by the profiler counter).
    live: u32 = 0,
    rng: m.Rng,

    pub fn create(params: ParticleParams, at: Vec2, seed: u64) Emitter {
        var e = Emitter{ .p = params, .pos = at, .rng = m.Rng.init(seed) };
        e.parts = alloc.alloc(P, params.amount) catch @panic("oom");
        @memset(e.parts, .{});
        if (params.preprocess > 0) {
            var t: f32 = 0;
            while (t < params.preprocess) : (t += 1.0 / 30.0) e.update(1.0 / 30.0);
        }
        return e;
    }

    pub fn deinit(e: *Emitter) void {
        alloc.free(e.parts);
    }

    fn spawn(e: *Emitter, q: *P) void {
        const pp = e.p;
        var off = Vec2{};
        switch (pp.shape) {
            .point => {},
            .rect => |h| off = v2(e.rng.range(-h.x, h.x), e.rng.range(-h.y, h.y)),
            .sphere => |r| {
                const a = e.rng.range(0, m.TAU);
                off = Vec2.fromAngle(a).scale(r * @sqrt(e.rng.randf()));
            },
        }
        const base = pp.direction.angle();
        const ang = base + std.math.degreesToRadians(e.rng.range(-pp.spread, pp.spread));
        q.* = .{
            .pos = e.pos.add(off),
            .vel = Vec2.fromAngle(ang).scale(e.rng.range(pp.vel_min, pp.vel_max)),
            .scale = e.rng.range(pp.scale_min, pp.scale_max),
            .damp = e.rng.range(pp.damping_min, pp.damping_max),
            .radial = e.rng.range(pp.radial_min, pp.radial_max),
            .origin = e.pos,
            .alive = true,
        };
    }

    pub fn update(e: *Emitter, dt: f32) void {
        const pp = e.p;
        const n: f32 = @floatFromInt(pp.amount);
        const prev = e.cycle_t;
        e.cycle_t += dt;
        // Spawn each slot at its phase within the cycle; explosiveness compresses the phases.
        for (e.parts, 0..) |*q, i| {
            const phase = @as(f32, @floatFromInt(i)) / n * pp.lifetime * (1.0 - pp.explosiveness);
            const crossed = (prev <= phase and e.cycle_t > phase) or (prev == 0 and phase == 0);
            if (crossed and e.emitting and !e.finished) e.spawn(q);
        }
        if (e.cycle_t >= pp.lifetime) {
            e.cycle_t -= pp.lifetime;
            if (pp.one_shot) e.finished = true;
        }
        var live: u32 = 0;
        defer e.live = live;
        for (e.parts) |*q| {
            if (!q.alive) continue;
            q.age += dt;
            if (q.age >= pp.lifetime) {
                q.alive = false;
                continue;
            }
            live += 1;
            var acc = pp.gravity;
            if (q.radial != 0) acc = acc.add(q.pos.sub(q.origin).normalized().scale(q.radial));
            q.vel = q.vel.add(acc.scale(dt));
            if (q.damp > 0) {
                const s = q.vel.length();
                if (s > 0) q.vel = q.vel.scale(@max(s - q.damp * dt, 0) / s);
            }
            q.pos = q.pos.add(q.vel.scale(dt));
        }
    }

    pub fn alive(e: *const Emitter) bool {
        if (!e.finished) return true;
        for (e.parts) |q| if (q.alive) return true;
        return false;
    }

    fn colorAt(e: *const Emitter, k: f32) Color {
        const r = e.p.ramp orelse return e.p.color;
        const n = e.p.ramp_n;
        if (k <= r[0].at) return r[0].c.mul(e.p.color);
        var i: usize = 0;
        while (i + 1 < n) : (i += 1) {
            if (k <= r[i + 1].at) {
                const t = (k - r[i].at) / @max(r[i + 1].at - r[i].at, 0.0001);
                return r[i].c.lerp(r[i + 1].c, t).mul(e.p.color);
            }
        }
        return r[n - 1].c.mul(e.p.color);
    }

    pub fn draw(e: *const Emitter, cv: *gfx.Canvas) void {
        const z = cv.z;
        cv.z = e.p.z;
        for (e.parts) |q| {
            if (!q.alive) continue;
            const col = e.colorAt(q.age / e.p.lifetime);
            const h = q.scale * 0.5;
            cv.rect(.{ .pos = q.pos.sub(v2(h, h)), .size = v2(q.scale, q.scale) }, col);
        }
        cv.z = z;
    }
};
