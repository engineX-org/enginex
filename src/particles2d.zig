//! GPU particles in 2D: the `GpuParticles2D` component (an emitter with a process material, see
//! `src/particles/process.zig`) and the canvas draw that simulates and draws them. Exported as `enginex.particles2d`.
//!
//! A game installs the tick once and draws the emitters of a world into a canvas once per frame:
//!
//!     particles2d.install(&world);                         // the `.update` system
//!     particles2d.draw(&world, gfx.layer("world"), alpha); // from the render callback
//!
//! and registers `particles2d.GpuParticles2D` in its scene registry so scenes and the editor's inspector have it.
//!
//! The simulation is the one of the 3D particles (`src/particles`), run in the x y plane (`Config.planar`): a shape is a
//! disc, a rectangle or an annulus, the cone of velocities is a fan of angles, tangential acceleration turns around
//! the z axis. Units are the canvas's: a velocity is canvas units per second, gravity is units per second squared
//! (the default is 98 down, y grows downwards). Collision is not part of the 2D emitter.
//!
//! A tick (`advance`, from the `.update` phase) only records what the emitter did: its clock, where it stood, how long
//! the step was. The next frame replays those steps on the device before its passes begin (`gfx` calls `prepare` of every
//! draw it holds), so a run depends on the ticks and not on the frame rate, and a frame between two ticks draws the
//! particles moved back along their velocity. Compute shaders run the steps; a device without them (OpenGL 4.1) runs the
//! same arithmetic on the CPU, for at most `sim.cpu_max_amount` particles per emitter.
//!
//! The draw is one instanced call per emitter, at the emitter's `z` in the canvas's draw order, textured quads (a sprite
//! sheet plays over a life), alpha blended or added. Each emitter hands the canvas the rectangle its particles can reach
//! (`bounds`); the canvas keeps the draw for the views that see it and leaves it out of the others, like a sprite. Particles are not lit unless the emitter says
//! `lit` and the canvas is lit: then an alpha blended particle takes the diffuse light of the scene lights like a sprite
//! without a normal map. Additive particles are never lit.
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;
const ecs = @import("ecs/ecs.zig");
const m = @import("math.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const pl = @import("rendergraph/plan.zig");
const transform = @import("transform.zig");
const reflect = @import("scene/reflect.zig");
const process = @import("particles/process.zig");
const cpu = @import("particles/cpu.zig");
const simm = @import("particles/sim.zig");

const shd = @import("shd_particles2d");

const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;
const alloc = fileio.alloc;

/// The state of an emitter's particles as the CPU reference holds it (see `replay`).
pub const State = cpu.State;
pub const Process = process.Process;
pub const EmissionShape = process.EmissionShape;

/// A GPU particle emitter at the entity's `Transform2D`: 8 small soft dots that live a second, with no velocity and
/// gravity pulling them down. Needs `Transform2D`.
pub const GpuParticles2D = struct {
    pub const scene_dims = .@"2d";

    pub const Blend = enum {
        /// Over the picture: smoke, dust.
        alpha,
        /// Added to the picture: fire, sparks, glow.
        additive,
    };

    /// Starting it again from nothing (a change from false to true restarts it). With `one_shot`, a burst.
    emitting: bool = true,
    /// Particles alive at once, at most 4194304 (100000 without compute shaders).
    amount: u32 = 8,
    /// Seconds a particle lives.
    lifetime: f32 = 1,
    /// Emit one cycle, then no more until `emitting` goes false and true again.
    one_shot: bool = false,
    /// Seconds of simulation to run before the first frame, as 60 steps per second, at most 10.
    preprocess: f32 = 0,
    /// The emitter's clock runs at this speed: 0 pauses it.
    speed_scale: f32 = 1,
    /// 0 spreads the births evenly over the lifetime, 1 makes them all at once (a burst every lifetime).
    explosiveness: f32 = 0,
    /// 0 to 1: scatters the birth times from the even spread.
    randomness: f32 = 0,
    /// 0 to 1: a particle lives up to this share less than `lifetime`.
    lifetime_randomness: f32 = 0,
    /// The particles move with the emitter, not in the canvas.
    local_coords: bool = false,
    /// Makes two emitters different. The simulation hashes (this, the entity's index, the particle, its cycle),
    /// so the same scene gives the same particles in every run.
    seed: u32 = 0,
    /// False hides the particles but they go on being simulated.
    visible: bool = true,
    /// Where particles start and how they move. Only the x and y parts count. Collision is not used in 2D.
    process: Process = .{ .gravity = .{ .x = 0, .y = 98, .z = 0 } },
    blend: Blend = .alpha,
    /// Size of a particle in canvas units, before its scale.
    size: m.Vec2 = .{ .x = 8, .y = 8 },
    /// Sharpness of the edge of the dot: 0 is a hard disc, 1 fades from the middle.
    edge_softness: f32 = 0.5,
    /// A square of the colour in place of the dot.
    square: bool = false,
    /// A PNG relative to the asset root, in place of the dot. Its alpha shapes the particle.
    texture: []const u8 = "",
    /// The texture is a sheet this many frames across and down: a particle plays it over its life.
    h_frames: u8 = 1,
    v_frames: u8 = 1,
    /// Plays through the sheet this many times over a life.
    anim_speed: f32 = 1,
    /// 0 starts every particle on the first frame, 1 scatters them over the sheet.
    anim_offset: f32 = 0,
    /// Turns the particle so its x axis follows its velocity.
    align_to_velocity: bool = false,
    /// Multiplies the colour: above 1 the particle is brighter than the screen's white and shows in glow.
    energy: f32 = 1,
    /// Multiplies the colour and alpha (on top of the process material's colour over life).
    modulate: Color = .white,
    /// The draw order in the canvas, like a sprite's.
    z: i32 = 0,
    /// Lights touch it while the canvas is lit (alpha blended particles only).
    lit: bool = false,
    /// Bits 0 to 7 that a light's `cull_mask` is tested against; 0 is every light.
    light_mask: u8 = 0,

    pub const scene_hints = .{
        .amount = .{ .min = 1, .max = 4194304, .step = 1 },
        .lifetime = .{ .min = 0.01, .max = 600, .step = 0.05 },
        .preprocess = .{ .min = 0, .max = 10, .step = 0.1 },
        .speed_scale = .{ .min = 0, .max = 100, .step = 0.05 },
        .explosiveness = .{ .min = 0, .max = 1, .step = 0.01 },
        .randomness = .{ .min = 0, .max = 1, .step = 0.01 },
        .lifetime_randomness = .{ .min = 0, .max = 1, .step = 0.01 },
        .size = .{ .min = 0, .max = 4096, .step = 0.5 },
        .edge_softness = .{ .min = 0, .max = 1, .step = 0.01 },
        .texture = .{ .asset = .texture },
        .h_frames = .{ .min = 1, .max = 16, .step = 1 },
        .v_frames = .{ .min = 1, .max = 16, .step = 1 },
        .energy = .{ .min = 0, .max = 100, .step = 0.05 },
        .light_mask = .{ .min = 0, .max = 255, .step = 1 },
    };
};

comptime {
    reflect.validate(GpuParticles2D, "GpuParticles2D");
}

// ------------------------------------------------------------------------------ settings

/// Simulate on the CPU even where compute shaders exist (checks, and a way to compare the two).
pub var force_cpu = false;

/// Mixed into every emitter's seed. A game sets it from its own seed to make a run repeatable.
pub var global_seed: u32 = 0;

/// Emitters the last frame drew. The canvas leaves an emitter out of a view whose rectangle misses its bounds, so it
/// does not count there (`gfx.cull_stats` counts the ones left out).
pub var drawn: u32 = 0;

/// Steps a frame replays at most per emitter: a stall merges the older ones into one.
const max_pending = 16;
const pre_hz: f32 = 60;
const max_pre_steps = 600;

/// Time slices the history of the emitter's place is kept in: the rectangle its particles can be in is the union of the
/// places of the last lifetime.
const hist_slices = 16;
const hist_cap = hist_slices + 2;

// ------------------------------------------------------------------------------ the emitters

const Hist = struct { idx: i64, lo: [2]f32, hi: [2]f32 };

const Emitter = struct {
    key: u64,
    seen: bool = false,
    created: bool = false,
    sim: ?simm.Sim = null,
    backend: simm.Backend = .gpu,
    amount: u32 = 0,
    local: bool = false,
    t: f32 = 0,
    was_emitting: bool = false,
    /// The device state has to be cleared (and made, if it is not there) before the next step.
    restart: bool = true,
    pre_steps: u32 = 0,
    steps_total: u32 = 0,
    comp: GpuParticles2D = .{},
    cfg: process.Config = .{},
    have_xf: bool = false,
    xf_prev: process.Xf = process.xf_identity,
    xf_cur: process.Xf = process.xf_identity,
    last_dt: f32 = 1.0 / 60.0,
    pending: [max_pending]process.Step = undefined,
    n_pending: u32 = 0,
    warned: bool = false,
    hist: [hist_cap]Hist = undefined,
    n_hist: u32 = 0,
    hist_life: f32 = 0,
    /// What the canvas looked like when the draw was recorded.
    canvas_xf: gfx.Xform = .{},
    modulate: Color = .white,
    lit: f32 = 0,
    /// The rectangle of the particles in the canvas, as the draw handed it over.
    canvas_bounds: Rect = .{},
};

var emitters: std.AutoArrayHashMapUnmanaged(u64, *Emitter) = .empty;

/// Ticks `advance` has seen, and the count at the last frame.
var ticks: u64 = 0;
var ticks_at_frame: u64 = 0;
var frame_stamp: u64 = std.math.maxInt(u64);
var frame_alpha: f32 = 1;
var warned_cpu = false;

fn wantBackend() simm.Backend {
    return if (pl.has_compute and !force_cpu) .gpu else .cpu;
}

fn getEmitter(key: u64) *Emitter {
    const gop = emitters.getOrPut(alloc, key) catch @panic("oom");
    if (!gop.found_existing) {
        const e = alloc.create(Emitter) catch @panic("oom");
        e.* = .{ .key = key };
        gop.value_ptr.* = e;
    }
    return gop.value_ptr.*;
}

fn destroyEmitter(e: *Emitter) void {
    if (e.sim) |*s| s.destroy(alloc);
    alloc.destroy(e);
}

fn effectiveSeed(comp_seed: u32, entity_index: u32) u32 {
    return process.mixSeed(comp_seed ^ global_seed, entity_index);
}

/// The configuration the simulation takes from a component.
pub fn configOf(p: GpuParticles2D, entity_index: u32, amount: u32) process.Config {
    return .{
        .amount = amount,
        .lifetime = p.lifetime,
        .explosiveness = p.explosiveness,
        .randomness = p.randomness,
        .lifetime_randomness = p.lifetime_randomness,
        .one_shot = p.one_shot,
        .local_coords = p.local_coords,
        .emitting = p.emitting,
        .seed = effectiveSeed(p.seed, entity_index),
        .planar = true,
        .width = simm.state_width,
    };
}

/// The process material as the 2D simulation takes it: nothing collides.
fn processOf(p: GpuParticles2D) Process {
    var pr = p.process;
    pr.collision_mode = .disabled;
    return pr;
}

/// A 2D transform as the 3x4 matrix of the simulation: the plane's rotation and scale, z untouched.
pub fn xfOf(g: transform.GlobalTransform2D) process.Xf {
    const cs = @cos(g.rot);
    const sn = @sin(g.rot);
    return .{
        .{ cs * g.scale.x, -sn * g.scale.y, 0, g.pos.x },
        .{ sn * g.scale.x, cs * g.scale.y, 0, g.pos.y },
        .{ 0, 0, 1, 0 },
    };
}

fn restartEmitter(e: *Emitter, p: *const GpuParticles2D) void {
    e.restart = true;
    e.n_pending = 0;
    e.steps_total = 0;
    e.n_hist = 0;
    const steps: u32 = if (p.emitting) @intFromFloat(std.math.clamp(@round(p.preprocess * pre_hz), 0, max_pre_steps)) else 0;
    e.pre_steps = steps;
    e.t = @as(f32, @floatFromInt(steps)) / pre_hz;
    e.steps_total = steps;
}

fn pushStep(e: *Emitter, s: process.Step) void {
    if (e.n_pending == max_pending) {
        // The oldest two become one longer step.
        const a = e.pending[0];
        const b = e.pending[1];
        e.pending[0] = .{ .t0 = a.t0, .t1 = b.t1, .dt = a.dt + b.dt, .prev = a.prev, .cur = b.cur };
        std.mem.copyForwards(process.Step, e.pending[1 .. max_pending - 1], e.pending[2..max_pending]);
        e.n_pending -= 1;
    }
    e.pending[e.n_pending] = s;
    e.n_pending += 1;
}

/// Writes down where the emitter stood at its time `t`.
fn noteHistory(e: *Emitter, t: f32, x: f32, y: f32) void {
    const life = @max(e.comp.lifetime, 0.01);
    if (life != e.hist_life) {
        e.hist_life = life;
        e.n_hist = 0;
    }
    const idx: i64 = @intFromFloat(@floor(t / (life / hist_slices)));
    while (e.n_hist > 0 and e.hist[0].idx < idx - hist_slices) {
        std.mem.copyForwards(Hist, e.hist[0 .. e.n_hist - 1], e.hist[1..e.n_hist]);
        e.n_hist -= 1;
    }
    if (e.n_hist > 0 and e.hist[e.n_hist - 1].idx == idx) {
        const h = &e.hist[e.n_hist - 1];
        h.lo = .{ @min(h.lo[0], x), @min(h.lo[1], y) };
        h.hi = .{ @max(h.hi[0], x), @max(h.hi[1], y) };
        return;
    }
    if (e.n_hist == hist_cap) {
        std.mem.copyForwards(Hist, e.hist[0 .. hist_cap - 1], e.hist[1..hist_cap]);
        e.n_hist -= 1;
    }
    e.hist[e.n_hist] = .{ .idx = idx, .lo = .{ x, y }, .hi = .{ x, y } };
    e.n_hist += 1;
}

fn maxScale(x: process.Xf) f32 {
    const sx = @sqrt(x[0][0] * x[0][0] + x[1][0] * x[1][0]);
    const sy = @sqrt(x[0][1] * x[0][1] + x[1][1] * x[1][1]);
    return @max(sx, sy);
}

/// The farthest a particle gets from where its emitter stood, in the emitter's own units, plus the reach of its quad:
/// the shape, the speed it starts with and every acceleration it can have, over a lifetime. A bound, not a fit.
pub fn reach(p: GpuParticles2D) f32 {
    const pr = &p.process;
    const e = pr.emission_extents;
    const shape: f32 = switch (pr.emission_shape) {
        .point => 0,
        .sphere, .sphere_surface, .ring => @abs(e.x),
        .box => @sqrt(e.x * e.x + e.y * e.y),
    };
    const off = @sqrt(pr.emission_offset.x * pr.emission_offset.x + pr.emission_offset.y * pr.emission_offset.y);
    const v0 = @max(@abs(pr.initial_velocity_min), @abs(pr.initial_velocity_max));
    const g = @sqrt(pr.gravity.x * pr.gravity.x + pr.gravity.y * pr.gravity.y);
    const accel = g + @max(@abs(pr.linear_accel_min), @abs(pr.linear_accel_max)) + @max(@abs(pr.radial_accel_min), @abs(pr.radial_accel_max)) + @max(@abs(pr.tangential_accel_min), @abs(pr.tangential_accel_max)) + @abs(pr.turbulence_strength) * 1.5;
    const life = @max(p.lifetime, 0);
    const travel = v0 * life + 0.5 * accel * life * life;
    var sc = @max(@abs(pr.scale_min), @abs(pr.scale_max));
    var curve: f32 = 0;
    for (pr.scale_curve) |c| curve = @max(curve, @abs(c));
    sc *= curve;
    const quad = 0.5 * @sqrt(p.size.x * p.size.x + p.size.y * p.size.y) * sc;
    return shape + off + travel + quad;
}

/// The rectangle the particles of `e` can be in, in the canvas's coordinates before the canvas transform.
fn boundsOf(e: *const Emitter) Rect {
    const s = maxScale(e.xf_cur);
    const r = reach(e.comp) * s;
    var lo = [2]f32{ e.xf_cur[0][3], e.xf_cur[1][3] };
    var hi = lo;
    if (e.local) {
        lo = .{ @min(lo[0], e.xf_prev[0][3]), @min(lo[1], e.xf_prev[1][3]) };
        hi = .{ @max(hi[0], e.xf_prev[0][3]), @max(hi[1], e.xf_prev[1][3]) };
    } else for (e.hist[0..e.n_hist]) |h| {
        lo = .{ @min(lo[0], h.lo[0]), @min(lo[1], h.lo[1]) };
        hi = .{ @max(hi[0], h.hi[0]), @max(hi[1], h.hi[1]) };
    }
    return .{ .pos = v2(lo[0] - r, lo[1] - r), .size = v2(hi[0] - lo[0] + 2 * r, hi[1] - lo[1] + 2 * r) };
}

/// Moves every emitter of `w` on by `dt` seconds: its clock, its place, and a step for the render to replay.
/// No device calls here, so a headless run does it too.
pub fn advance(w: *ecs.World, dt: f32) void {
    ticks += 1;
    for (emitters.values()) |e| e.seen = false;
    const G = transform.GlobalTransform2D;
    var it = w.query(.{ G, GpuParticles2D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(G), ch.slice(GpuParticles2D)) |ent, g, *p| {
            const e = getEmitter(ent.toBits());
            e.seen = true;
            const backend = wantBackend();
            if (backend == .cpu and !force_cpu and !warned_cpu) {
                warned_cpu = true;
                std.debug.print("gfx: warning: GPU particles need compute shaders, which this graphics backend or context does not have: the particles are simulated on the CPU, at most {d} per emitter\n", .{simm.cpu_max_amount});
            }
            const cap: u32 = if (backend == .gpu) simm.max_amount else simm.cpu_max_amount;
            if (p.amount > cap and !e.warned) {
                e.warned = true;
                std.debug.print("gfx: warning: a particle emitter asks for {d} particles and gets {d}{s}\n", .{ p.amount, cap, if (backend == .cpu) " (the simulation runs on the CPU without compute shaders)" else "" });
            }
            const amount = std.math.clamp(p.amount, 1, cap);
            e.comp = p.*;
            e.cfg = configOf(p.*, ent.index, amount);
            if (!e.created or e.amount != amount or e.backend != backend or e.local != p.local_coords or (p.emitting and !e.was_emitting)) {
                if (e.amount != amount or e.backend != backend) e.n_pending = 0;
                e.amount = amount;
                e.backend = backend;
                e.local = p.local_coords;
                e.created = true;
                restartEmitter(e, p);
            }
            e.was_emitting = p.emitting;
            const cur = xfOf(g);
            const prev = if (e.have_xf) e.xf_cur else cur;
            e.have_xf = true;
            e.xf_prev = prev;
            e.xf_cur = cur;
            const h = @max(dt, 0) * @max(p.speed_scale, 0);
            pushStep(e, .{ .t0 = e.t, .t1 = e.t + h, .dt = h, .prev = prev, .cur = cur });
            e.t += h;
            e.last_dt = h;
            e.steps_total += 1;
            noteHistory(e, e.t, cur[0][3], cur[1][3]);
        }
    }
    var i: usize = 0;
    while (i < emitters.count()) {
        const e = emitters.values()[i];
        if (e.seen) {
            i += 1;
            continue;
        }
        destroyEmitter(e);
        emitters.swapRemoveAt(i);
    }
}

/// The system of the `.update` phase.
pub fn system(w: *ecs.World) void {
    advance(w, w.dt);
}

/// Adds the tick of the emitters to `w`.
pub fn install(w: *ecs.World) void {
    w.addSystem(.update, system);
}

/// Starts the emitter of `entity` again: its particles go and the cycle begins.
pub fn restart(entity: ecs.Entity) void {
    if (emitters.get(entity.toBits())) |e| {
        e.was_emitting = false;
    }
}

pub const Info = struct {
    /// The clock of the emitter in seconds, after the steps taken so far.
    time: f32,
    /// Steps since the last restart, the preprocess ones included.
    steps: u32,
    /// Particles the simulation holds (the amount, cut to what the device takes).
    amount: u32,
    on_gpu: bool,
    /// The rectangle its particles can be in, as the last draw handed it to the canvas (after the canvas transform).
    bounds: Rect,
};

pub fn info(entity: ecs.Entity) ?Info {
    const e = emitters.get(entity.toBits()) orelse return null;
    return .{ .time = e.t, .steps = e.steps_total, .amount = e.amount, .on_gpu = e.backend == .gpu, .bounds = e.canvas_bounds };
}

/// The state the CPU reference makes of `p` after the preprocess steps and `steps` steps of `dt` with the emitter
/// standing at `xf` all the time, as the render would after that many ticks of an emitter that does not move.
/// The caller frees it.
pub fn replay(a: std.mem.Allocator, p: GpuParticles2D, entity_index: u32, xf: process.Xf, steps: u32, dt: f32) !cpu.State {
    const amount = std.math.clamp(p.amount, 1, simm.cpu_max_amount);
    const cfg = configOf(p, entity_index, amount);
    const pr = processOf(p);
    var st = try cpu.State.init(a, amount, simm.state_width);
    errdefer st.deinit(a);
    var t: f32 = 0;
    const pre: u32 = if (p.emitting) @intFromFloat(std.math.clamp(@round(p.preprocess * pre_hz), 0, max_pre_steps)) else 0;
    for (0..pre) |_| {
        const sp = process.pack(&pr, cfg, .{ .t0 = t, .t1 = t + 1.0 / pre_hz, .dt = 1.0 / pre_hz, .prev = xf, .cur = xf }, &.{});
        cpu.step(&st, &sp);
        t += 1.0 / pre_hz;
    }
    const h = dt * p.speed_scale;
    for (0..steps) |_| {
        const sp = process.pack(&pr, cfg, .{ .t0 = t, .t1 = t + h, .dt = h, .prev = xf, .cur = xf }, &.{});
        cpu.step(&st, &sp);
        t += h;
    }
    return st;
}

// ------------------------------------------------------------------------------ the device side

/// Before the passes of the frame: replays the steps since the last frame on the device.
fn prepare(key: u64) void {
    const e = emitters.get(key) orelse return;
    if (e.sim) |*s| {
        if (s.backend != e.backend or s.amount != e.amount) {
            s.destroy(alloc);
            e.sim = null;
            e.restart = true;
        }
    }
    if (e.sim == null) {
        e.sim = simm.Sim.create(alloc, e.backend, e.amount) catch {
            std.debug.print("gfx: warning: cannot allocate particles\n", .{});
            return;
        };
        e.restart = false;
    } else if (e.restart) {
        e.sim.?.clear();
        e.restart = false;
    }
    const s = &e.sim.?;
    const pr = processOf(e.comp);
    const xf = e.xf_cur;
    var k: u32 = 0;
    while (k < e.pre_steps) : (k += 1) {
        const t0 = @as(f32, @floatFromInt(k)) / pre_hz;
        var sp = process.pack(&pr, e.cfg, .{ .t0 = t0, .t1 = t0 + 1.0 / pre_hz, .dt = 1.0 / pre_hz, .prev = xf, .cur = xf }, &.{});
        s.step(&sp);
    }
    e.pre_steps = 0;
    for (e.pending[0..e.n_pending]) |st| {
        var sp = process.pack(&pr, e.cfg, st, &.{});
        s.step(&sp);
    }
    e.n_pending = 0;
    s.upload();
}

const PipeKey = struct { target: gfx.CustomTarget, additive: bool };
const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };
var pipes: std.ArrayList(PipeEntry) = .empty;
var sh_plain: sg.Shader = .{};
var sh_mrt: sg.Shader = .{};
var smp_tex: sg.Sampler = .{};

fn pipeline(key: PipeKey) sg.Pipeline {
    for (pipes.items) |p| if (std.meta.eql(p.key, key)) return p.pipe;
    const t = key.target;
    if (sh_plain.id == 0) {
        sh_plain = gfx.programShader("particles2d", shd.particles2dShaderDesc);
        sh_mrt = gfx.programShader("particles2d_mrt", shd.particles2dMrtShaderDesc);
    }
    var d: sg.PipelineDesc = .{ .shader = if (t.n == 2) sh_mrt else sh_plain, .color_count = t.n };
    const blend: sg.BlendState = if (key.additive) .{
        .enabled = true,
        .src_factor_rgb = .SRC_ALPHA,
        .dst_factor_rgb = .ONE,
        .src_factor_alpha = .ZERO,
        .dst_factor_alpha = .ONE,
    } else .{
        .enabled = true,
        .src_factor_rgb = .SRC_ALPHA,
        .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
        .src_factor_alpha = .ONE,
        .dst_factor_alpha = .ONE_MINUS_SRC_ALPHA,
    };
    for (0..t.n) |i| d.colors[i].blend = blend;
    if (!t.swapchain) {
        d.sample_count = t.samples;
        d.depth.pixel_format = .NONE;
        for (0..t.n) |i| d.colors[i].pixel_format = t.fmt[i];
    }
    const pipe = sg.makePipeline(d);
    pipes.append(alloc, .{ .key = key, .pipe = pipe }) catch @panic("oom");
    return pipe;
}

/// The renderer rebuilds its pipelines (the shaders were recompiled).
pub fn invalidate() void {
    for (pipes.items) |p| sg.destroyPipeline(p.pipe);
    pipes.clearRetainingCapacity();
    if (sh_plain.id != 0) {
        sg.destroyShader(sh_plain);
        sg.destroyShader(sh_mrt);
    }
    sh_plain = .{};
    sh_mrt = .{};
    simm.invalidatePipelines();
}

fn lerpXf(a: process.Xf, b: process.Xf, s: f32) process.Xf {
    var o: process.Xf = undefined;
    for (0..3) |r| for (0..4) |c| {
        o[r][c] = a[r][c] + (b[r][c] - a[r][c]) * s;
    };
    return o;
}

fn rad(deg: f32) f32 {
    return deg * (std.math.pi / 180.0);
}

fn lessKey(_: void, a: *Emitter, b: *Emitter) bool {
    return a.key < b.key;
}

/// Records the emitters of `w` in `cv`, each at its `z`. Call it once per frame from the render callback with the render
/// alpha. A world whose ticks do not run (the editor outside play mode) shows its particles moving anyway, in real time.
pub fn draw(w: *ecs.World, cv: *gfx.Canvas, alpha: f32) void {
    if (frame_stamp != gfx.frame_count) {
        frame_stamp = gfx.frame_count;
        frame_alpha = std.math.clamp(alpha, 0, 1);
        drawn = 0;
        if (alpha >= 1 and ticks == ticks_at_frame) advance(w, std.math.clamp(gfx.frame_dt, 0, 0.1));
        ticks_at_frame = ticks;
    }
    var order: std.ArrayList(*Emitter) = .empty;
    defer order.deinit(alloc);
    for (emitters.values()) |e| {
        if (e.seen and e.comp.visible and e.have_xf) order.append(alloc, e) catch @panic("oom");
    }
    std.mem.sort(*Emitter, order.items, {}, lessKey);
    const was_z = cv.z;
    const was_mod = cv.modulate;
    for (order.items) |e| {
        const p = &e.comp;
        e.canvas_xf = cv.xf;
        e.modulate = cv.modulate.mul(p.modulate);
        e.lit = if (cv.lit and p.lit and p.blend == .alpha) (if (p.light_mask == 0) 1 else 1 + @as(f32, @floatFromInt(p.light_mask))) else 0;
        cv.z = p.z;
        cv.custom(.{ .data = e.key, .bounds = boundsOf(e), .prepare = prepare, .draw = drawEmitter });
        const b = cv.customs.items[cv.customs.items.len - 1].bounds;
        e.canvas_bounds = b;
    }
    cv.z = was_z;
    cv.modulate = was_mod;
}

fn drawEmitter(key: u64, env: *const gfx.CustomEnv) void {
    const e = emitters.get(key) orelse return;
    const s = if (e.sim) |*sm| sm else return;
    drawn += 1;
    const p = &e.comp;
    sg.applyPipeline(pipeline(.{ .target = env.target, .additive = p.blend == .additive }));
    var vs = std.mem.zeroes(shd.PqVs);
    vs.xform = env.xform;
    const cx = e.canvas_xf;
    vs.cxf0 = .{ cx.ax, cx.bx, cx.ox, 0 };
    vs.cxf1 = .{ cx.ay, cx.by, cx.oy, 0 };
    const xf = if (p.local_coords) lerpXf(e.xf_prev, e.xf_cur, frame_alpha) else process.xf_identity;
    vs.exf0 = .{ xf[0][0], xf[0][1], xf[0][3], 0 };
    vs.exf1 = .{ xf[1][0], xf[1][1], xf[1][3], 0 };
    vs.dims = .{ @floatFromInt(simm.state_width), @floatFromInt(s.amount), e.last_dt * (1 - frame_alpha), 0 };
    const pr = &p.process;
    vs.size = .{ p.size.x, p.size.y, pr.scale_min, pr.scale_max };
    vs.scale_curve = pr.scale_curve;
    for (0..4) |k| {
        const c = pr.color_ramp[k];
        vs.ramp[k] = .{ c.r, c.g, c.b, c.a };
    }
    vs.spin = .{ rad(pr.angle_min), rad(pr.angle_max), rad(pr.angular_velocity_min), rad(pr.angular_velocity_max) };
    const textured = p.texture.len > 0;
    vs.sheet = .{ @floatFromInt(@max(p.h_frames, 1)), @floatFromInt(@max(p.v_frames, 1)), p.anim_speed, p.anim_offset };
    vs.flags = .{ if (textured) 1 else 0, p.energy, if (p.align_to_velocity) 1 else 0, 0 };
    vs.modulate = .{ e.modulate.r, e.modulate.g, e.modulate.b, e.modulate.a };
    var fs = std.mem.zeroes(shd.PqFs);
    fs.shape = .{ if (textured) 2 else if (p.square) 1 else 0, p.edge_softness, e.lit, 0 };
    if (smp_tex.id == 0) smp_tex = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    var bind = sg.Bindings{};
    const tx = s.textures();
    bind.views[shd.VIEW_st_a] = tx[0];
    bind.views[shd.VIEW_st_b] = tx[1];
    bind.views[shd.VIEW_st_c] = tx[2];
    bind.views[shd.VIEW_tex] = if (textured) gfx.texture(p.texture).view else gfx.white_tex.view;
    bind.samplers[shd.SMP_st_smp] = simm.sampler();
    bind.samplers[shd.SMP_tex_smp] = smp_tex;
    sg.applyBindings(bind);
    sg.applyUniforms(shd.UB_pq_vs, sg.asRange(&vs));
    sg.applyUniforms(shd.UB_pq_fs, sg.asRange(&fs));
    sg.draw(0, 6, @intCast(s.amount));
}
