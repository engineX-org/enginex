//! GPU particles in 3D: the `GpuParticles3D` component (an emitter with a process material, see
//! `src/particles/process.zig`), the `ParticleCollider` component, and the `particles` stage that
//! simulates and draws them.
//!
//! A tick (`advance`, from the `.update` phase) only records what the emitter did: its clock, where it
//! stood, and how long the step was. The render (`run`, the `particles` stage) replays those steps on the
//! device, so a run depends on the ticks and not on the frame rate, and a frame without a tick draws the
//! same particles as the frame before, moved along their velocity (`back`: the last tick's state is the
//! newest one, so a frame between two ticks shows the state a fraction of a step earlier).
//!
//! The simulation runs in compute shaders (`particles_sim.glsl`). A device without them (OpenGL 4.1) runs
//! the same arithmetic on the CPU, for at most `sim.cpu_max_amount` particles per emitter.
//!
//! Particles are drawn as camera facing quads, alpha blended or added, after the meshes, against the
//! depth of the scene. They are not lit and take no fog. With `trail_enabled` every particle also draws a ribbon
//! behind it from the history of its positions (see `trail.zig`).
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const tr = @import("../transform.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const pl = @import("../rendergraph/plan.zig");
const process = @import("../particles/process.zig");
const cpu = @import("../particles/cpu.zig");
const simm = @import("../particles/sim.zig");
const ptrail = @import("../particles/trail.zig");
const trailm = @import("trail.zig");

const shd = @import("shd_particles");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const alloc = fileio.alloc;

pub const Process = process.Process;
pub const xfOf = process.xfOf;
pub const EmissionShape = process.EmissionShape;
pub const CollisionMode = process.CollisionMode;

/// A GPU particle emitter at the entity's `Transform3D`: 8 small soft dots that live a second, with no velocity and
/// gravity pulling them down.
pub const GpuParticles3D = struct {
    pub const scene_dims = .@"3d";

    pub const Blend = enum {
        /// Over the picture: smoke, dust.
        alpha,
        /// Added to the picture: fire, sparks, glow.
        additive,
    };

    pub const Billboard = enum {
        /// The quad faces the camera.
        camera,
        /// The quad faces the camera but stays upright (around the world's y axis).
        y_axis,
        /// The quad is long along the velocity: sparks, rain.
        stretched,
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
    /// The particles move with the emitter, not in the world.
    local_coords: bool = false,
    /// Makes two emitters different. The simulation hashes (this, the entity's index, the particle, its cycle),
    /// so the same scene gives the same particles in every run.
    seed: u32 = 0,
    /// False hides the particles but they go on being simulated.
    visible: bool = true,
    process: Process = .{},
    blend: Blend = .alpha,
    billboard: Billboard = .camera,
    /// Size of a particle in metres, before its scale.
    size: m.Vec2 = .{ .x = 0.25, .y = 0.25 },
    /// `stretched`: extra length of a particle per metre per second of its speed.
    stretch: f32 = 0.1,
    /// Sharpness of the edge of the dot: 0 is a hard disc, 1 fades from the middle.
    edge_softness: f32 = 0.5,
    /// Metres over which a particle fades out towards the surface it cuts into, so a quad does not show a line where it
    /// meets the floor or a wall. 0 turns it off. It needs a single-sample depth target in the stage's `reads`.
    softness: f32 = 0.25,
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
    /// Multiplies the colour: above 1 the particle is brighter than the screen's white and shows in glow.
    energy: f32 = 1,
    /// A ribbon behind every particle, from the last `trail_lifetime` seconds of its path. The ribbon takes the
    /// particle's colour and scale, and dissolves over the last `trail_lifetime` of the particle's life. It costs
    /// `trail_points` positions per particle on the device.
    trail_enabled: bool = false,
    /// Seconds of path a trail shows.
    trail_lifetime: f32 = 0.3,
    /// Positions kept per particle, 2 to 64. Fewer are kept for an emitter with very many particles (the
    /// history is at most 64 MiB), with a warning. A trail is at most `trail_points` steps of the simulation
    /// long: more points for a longer trail at a high rate.
    trail_points: u8 = 16,
    /// Width, colour and texture over the length of the ribbon.
    trail: trailm.Look = .{},

    pub const scene_hints = .{
        .amount = .{ .min = 1, .max = 4194304, .step = 1 },
        .lifetime = .{ .min = 0.01, .max = 600, .step = 0.05 },
        .preprocess = .{ .min = 0, .max = 10, .step = 0.1 },
        .speed_scale = .{ .min = 0, .max = 100, .step = 0.05 },
        .explosiveness = .{ .min = 0, .max = 1, .step = 0.01 },
        .randomness = .{ .min = 0, .max = 1, .step = 0.01 },
        .lifetime_randomness = .{ .min = 0, .max = 1, .step = 0.01 },
        .size = .{ .min = 0, .max = 100, .step = 0.01 },
        .stretch = .{ .min = 0, .max = 10, .step = 0.01 },
        .edge_softness = .{ .min = 0, .max = 1, .step = 0.01 },
        .softness = .{ .min = 0, .max = 10, .step = 0.01 },
        .texture = .{ .asset = .texture },
        .h_frames = .{ .min = 1, .max = 16, .step = 1 },
        .v_frames = .{ .min = 1, .max = 16, .step = 1 },
        .energy = .{ .min = 0, .max = 100, .step = 0.05 },
        .trail_lifetime = .{ .min = 0.01, .max = 60, .step = 0.05 },
        .trail_points = .{ .min = 2, .max = 64, .step = 1 },
    };
};

/// A solid shape that the particles of every emitter with `collision_mode` bounce off or die on, at the
/// entity's `Transform3D` (the first eight in the world count). A plane has the ground below its local
/// y axis, a box and a ball are as big as `size` times the entity's scale.
pub const ParticleCollider = struct {
    pub const scene_dims = .@"3d";
    pub const Shape = enum { plane, box, sphere };
    enabled: bool = true,
    shape: Shape = .plane,
    /// Box: the whole size. Ball: `x` is the diameter.
    size: Vec3 = .{ .x = 1, .y = 1, .z = 1 },

    pub const scene_hints = .{
        .size = .{ .min = 0.001, .max = 1000, .step = 0.05 },
    };
};

// ------------------------------------------------------------------------------ settings

/// Simulate on the CPU even where compute shaders exist (checks, and a way to compare the two).
pub var force_cpu = false;

/// Mixed into every emitter's seed. A game sets it from its own seed to make a run repeatable.
pub var global_seed: u32 = 0;

/// Steps a frame replays at most per emitter: a stall merges the older ones into one.
const max_pending = 16;
const pre_hz: f32 = 60;
const max_pre_steps = 600;
const max_colliders = process.max_colliders;

// ------------------------------------------------------------------------------ the emitters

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
    comp: GpuParticles3D = .{},
    cfg: process.Config = .{},
    hist: ?ptrail.History = null,
    /// The clock at the last point of the trails' history.
    rec_t: f32 = -1.0e30,
    trail_warned: bool = false,
    have_xf: bool = false,
    xf_prev: process.Xf = process.xf_identity,
    xf_cur: process.Xf = process.xf_identity,
    last_dt: f32 = 1.0 / 60.0,
    pending: [max_pending]process.Step = undefined,
    n_pending: u32 = 0,
    warned: bool = false,
};

var emitters: std.AutoArrayHashMapUnmanaged(u64, *Emitter) = .empty;
var colliders: [max_colliders]process.Collider = undefined;
var n_colliders: u32 = 0;

/// Ticks `advance` has seen, and the count at the last frame.
var ticks: u64 = 0;
var ticks_at_frame: u64 = 0;
var frame_alpha: f32 = 1;
var flushed = true;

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
    if (e.hist) |*h| h.destroy(alloc);
    if (e.sim) |*s| s.destroy(alloc);
    alloc.destroy(e);
}

fn colliderLess(_: void, a: u64, b: u64) bool {
    return a < b;
}

fn gatherColliders(w: *ecs.World) void {
    n_colliders = 0;
    var keys: [max_colliders * 4]u64 = undefined;
    var datas: [max_colliders * 4]process.Collider = undefined;
    var n: usize = 0;
    var it = w.query(.{ ParticleCollider, tr.GlobalTransform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(ParticleCollider), ch.slice(tr.GlobalTransform3D)) |ent, c, g| {
            if (!c.enabled or n >= keys.len) continue;
            const inv = Mat4.compose(g.pos, g.rot, Vec3.one).inverseAffine();
            const half: [3]f32 = switch (c.shape) {
                .plane => .{ 0, 0, 0 },
                .box => .{ @abs(c.size.x * g.scale.x) * 0.5, @abs(c.size.y * g.scale.y) * 0.5, @abs(c.size.z * g.scale.z) * 0.5 },
                .sphere => .{ @abs(c.size.x * g.scale.x) * 0.5, 0, 0 },
            };
            keys[n] = ent.toBits();
            datas[n] = .{
                .kind = switch (c.shape) {
                    .plane => .plane,
                    .box => .box,
                    .sphere => .sphere,
                },
                .to_local = process.xfOf(inv),
                .half = half,
            };
            n += 1;
        }
    }
    // The first eight by entity, so which ones count does not depend on where the archetypes lie.
    var order: [max_colliders * 4]usize = undefined;
    for (0..n) |i| order[i] = i;
    std.mem.sort(usize, order[0..n], &keys, struct {
        fn less(k: *const [max_colliders * 4]u64, a: usize, b: usize) bool {
            return k[a] < k[b];
        }
    }.less);
    for (order[0..@min(n, max_colliders)]) |i| {
        colliders[n_colliders] = datas[i];
        n_colliders += 1;
    }
}

fn effectiveSeed(comp_seed: u32, entity_index: u32) u32 {
    return process.mixSeed(comp_seed ^ global_seed, entity_index);
}

/// The configuration the simulation takes from a component.
pub fn configOf(p: GpuParticles3D, entity_index: u32, amount: u32) process.Config {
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
        .width = simm.state_width,
    };
}

fn restartEmitter(e: *Emitter, p: *const GpuParticles3D) void {
    e.restart = true;
    e.n_pending = 0;
    e.steps_total = 0;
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

/// Moves every emitter of `w` on by `dt` seconds: its clock, its place, and a step for the render to replay.
/// No device calls here, so a headless run does it too.
pub fn advance(w: *ecs.World, dt: f32) void {
    ticks += 1;
    for (emitters.values()) |e| e.seen = false;
    gatherColliders(w);
    var it = w.query(.{ GpuParticles3D, tr.GlobalTransform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(GpuParticles3D), ch.slice(tr.GlobalTransform3D)) |ent, *p, g| {
            const e = getEmitter(ent.toBits());
            e.seen = true;
            const backend = wantBackend();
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
            const cur = process.xfOf(Mat4.compose(g.pos, g.rot, g.scale));
            const prev = if (e.have_xf) e.xf_cur else cur;
            e.have_xf = true;
            e.xf_prev = prev;
            e.xf_cur = cur;
            const h = @max(dt, 0) * @max(p.speed_scale, 0);
            pushStep(e, .{ .t0 = e.t, .t1 = e.t + h, .dt = h, .prev = prev, .cur = cur });
            e.t += h;
            e.last_dt = h;
            e.steps_total += 1;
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

/// For `render.beginFrame`: a frame draws the emitters at `alpha` of the way from the last but one tick to
/// the last. A world that is not ticking (the editor outside play mode) shows its particles moving anyway,
/// in real time.
pub fn beginFrame(w: *ecs.World, alpha: f32) void {
    trailm.beginFrame(w, alpha);
    frame_alpha = std.math.clamp(alpha, 0, 1);
    flushed = false;
    if (alpha >= 1 and ticks == ticks_at_frame) advance(w, std.math.clamp(gfx.frame_dt, 0, 0.1));
    ticks_at_frame = ticks;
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
};

pub fn info(entity: ecs.Entity) ?Info {
    const e = emitters.get(entity.toBits()) orelse return null;
    return .{ .time = e.t, .steps = e.steps_total, .amount = e.amount, .on_gpu = e.backend == .gpu };
}

/// The state the CPU reference makes of `p` after the preprocess steps and `steps` steps of `dt` with the emitter
/// standing at `xf` all the time, as the render would after that many ticks of an emitter that does not move.
/// The caller frees it. `colliders_in` are the colliders of the world.
pub fn replay(a: std.mem.Allocator, p: GpuParticles3D, entity_index: u32, xf: process.Xf, steps: u32, dt: f32, colliders_in: []const process.Collider) !cpu.State {
    const amount = std.math.clamp(p.amount, 1, simm.cpu_max_amount);
    const cfg = configOf(p, entity_index, amount);
    var st = try cpu.State.init(a, amount, simm.state_width);
    errdefer st.deinit(a);
    var t: f32 = 0;
    const pre: u32 = if (p.emitting) @intFromFloat(std.math.clamp(@round(p.preprocess * pre_hz), 0, max_pre_steps)) else 0;
    for (0..pre) |_| {
        const sp = process.pack(&p.process, cfg, .{ .t0 = t, .t1 = t + 1.0 / pre_hz, .dt = 1.0 / pre_hz, .prev = xf, .cur = xf }, colliders_in);
        cpu.step(&st, &sp);
        t += 1.0 / pre_hz;
    }
    const h = dt * p.speed_scale;
    for (0..steps) |_| {
        const sp = process.pack(&p.process, cfg, .{ .t0 = t, .t1 = t + h, .dt = h, .prev = xf, .cur = xf }, colliders_in);
        cpu.step(&st, &sp);
        t += h;
    }
    return st;
}

/// The colliders of the last tick, for `replay`.
pub fn currentColliders() []const process.Collider {
    return colliders[0..n_colliders];
}

// ------------------------------------------------------------------------------ the device side

fn flush() void {
    if (flushed) return;
    flushed = true;
    for (emitters.values()) |e| {
        if (e.sim) |*s| {
            if (s.backend != e.backend or s.amount != e.amount) {
                s.destroy(alloc);
                e.sim = null;
                e.restart = true;
            }
        }
        var fresh = false;
        if (e.sim == null) {
            e.sim = simm.Sim.create(alloc, e.backend, e.amount) catch {
                std.debug.print("gfx: warning: cannot allocate particles\n", .{});
                continue;
            };
            e.restart = false;
            fresh = true;
        } else if (e.restart) {
            e.sim.?.clear();
            e.restart = false;
            fresh = true;
        }
        const s = &e.sim.?;
        syncHistory(e, fresh);
        const xf = e.xf_cur;
        var k: u32 = 0;
        while (k < e.pre_steps) : (k += 1) {
            const t0 = @as(f32, @floatFromInt(k)) / pre_hz;
            var sp = process.pack(&e.comp.process, e.cfg, .{ .t0 = t0, .t1 = t0 + 1.0 / pre_hz, .dt = 1.0 / pre_hz, .prev = xf, .cur = xf }, colliders[0..n_colliders]);
            s.step(&sp);
            record(e, s, t0 + 1.0 / pre_hz);
        }
        e.pre_steps = 0;
        for (e.pending[0..e.n_pending]) |st| {
            var sp = process.pack(&e.comp.process, e.cfg, st, colliders[0..n_colliders]);
            s.step(&sp);
            record(e, s, st.t1);
        }
        e.n_pending = 0;
        s.upload();
        if (e.hist) |*h| h.upload();
    }
}

/// Makes, resizes or drops the position history of the trails of `e` to what its component asks for.
fn syncHistory(e: *Emitter, fresh: bool) void {
    const want: u32 = if (e.comp.trail_enabled) ptrail.pointsFor(e.amount, e.comp.trail_points) else 0;
    if (e.comp.trail_enabled and want == 0 and !e.trail_warned) {
        e.trail_warned = true;
        std.debug.print("gfx: warning: a particle emitter with {d} particles has no room for trails\n", .{e.amount});
    } else if (want != 0 and want < @min(@max(e.comp.trail_points, ptrail.min_points), ptrail.max_points) and !e.trail_warned) {
        e.trail_warned = true;
        std.debug.print("gfx: warning: a particle emitter with {d} particles keeps {d} points per trail, not {d}\n", .{ e.amount, want, e.comp.trail_points });
    }
    if (e.hist) |*h| {
        if (want == 0 or h.points != want or h.amount != e.amount or h.backend != e.backend) {
            h.destroy(alloc);
            e.hist = null;
        }
    }
    if (e.hist == null and want != 0) {
        e.hist = ptrail.History.create(alloc, e.backend, e.amount, want) catch {
            std.debug.print("gfx: warning: cannot allocate particle trails\n", .{});
            return;
        };
        e.rec_t = -1.0e30;
    } else if (fresh) {
        if (e.hist) |*h| h.clear();
        e.rec_t = -1.0e30;
    }
}

/// After a step that ended at clock `t1`: takes the positions into the history when a point is due.
fn record(e: *Emitter, s: *const simm.Sim, t1: f32) void {
    const h = &(e.hist orelse return);
    const interval = @max(e.comp.trail_lifetime, 0.01) / @as(f32, @floatFromInt(h.points - 1));
    if (t1 - e.rec_t < interval * 0.999) return;
    h.record(s, t1);
    e.rec_t = t1;
}

const PipeKey = struct { color: sg.PixelFormat, samples: u8, additive: bool, velocity: bool = false };
const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };
var pipes: std.ArrayList(PipeEntry) = .empty;
var smp_tex: sg.Sampler = .{};

fn pipeline(key: PipeKey) sg.Pipeline {
    for (pipes.items) |p| if (std.meta.eql(p.key, key)) return p.pipe;
    var d: sg.PipelineDesc = .{
        .shader = if (key.velocity) gfx.programShader("particles_velocity", shd.particlesVelocityShaderDesc) else gfx.programShader("particles_draw", shd.particlesDrawShaderDesc),
        .cull_mode = .NONE,
        .sample_count = key.samples,
    };
    d.color_count = 1;
    d.colors[0].pixel_format = key.color;
    d.colors[0].blend = .{
        .enabled = true,
        .src_factor_rgb = .SRC_ALPHA,
        .dst_factor_rgb = if (key.additive and !key.velocity) .ONE else .ONE_MINUS_SRC_ALPHA,
        .src_factor_alpha = .ZERO,
        .dst_factor_alpha = .ONE,
    };
    d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = false };
    const pipe = sg.makePipeline(d);
    pipes.append(alloc, .{ .key = key, .pipe = pipe }) catch @panic("oom");
    return pipe;
}

/// Makes what the draw needs when the graph is activated on this device.
pub fn prepare(plan: *const pl.Plan, ss: pl.Scene3DStep) void {
    stage_present = true;
    simm.prepare();
    if (smp_tex.id == 0) smp_tex = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    const cu = ss.color.?;
    const fmt = gfx.slotFormat(plan, cu.slot);
    const samples = gfx.slotSamples(plan, cu.slot);
    _ = pipeline(.{ .color = fmt, .samples = samples, .additive = false });
    _ = pipeline(.{ .color = fmt, .samples = samples, .additive = true });
    trailm.prepare(fmt, samples);
    trailm.preparePipelines(fmt, samples);
}

pub fn invalidatePipelines() void {
    trailm.invalidatePipelines();
    for (pipes.items) |p| sg.destroyPipeline(p.pipe);
    pipes.clearRetainingCapacity();
    simm.invalidatePipelines();
}

pub fn shutdown() void {
    invalidatePipelines();
    pipes.deinit(alloc);
    pipes = .empty;
    if (smp_tex.id != 0) sg.destroySampler(smp_tex);
    smp_tex = .{};
    for (emitters.values()) |e| destroyEmitter(e);
    emitters.deinit(alloc);
    emitters = .empty;
    trailm.shutdown();
    simm.shutdown();
}

/// What the draw needs of the view.
pub const View = trailm.View;

/// True while the graph has a particles stage: only then do the emitters simulate on the device.
var stage_present = false;

/// Emitters drawn into the velocity target by the last velocity pass that ran (for checks).
pub var velocity_draws: u32 = 0;

/// For `render.beginPrepare`: the graph is about to be activated again.
pub fn beginPrepare() void {
    stage_present = false;
    trailm.beginPrepare();
}

/// Replays the steps of the ticks since the last frame on the device, before a pass that draws the particles (the
/// velocity stage may come before the particles stage). Not inside a pass.
pub fn flushFrame() void {
    if (stage_present) {
        flush();
        trailm.flushFrame();
    }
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

/// The `particles` stage: replays the steps of the ticks since the last frame on the device, then draws the emitters
/// into the colour and depth of the plan step. The pass runs with nothing to draw too: it may be the one
/// that resolves the multisampled colour.
pub fn run(plan: *const pl.Plan, ss: pl.Scene3DStep, view: View) void {
    flush();
    trailm.flushFrame();
    var depth_view: ?sg.View = null;
    var depth_ratio = [2]f32{ 1, 1 };
    if (ss.n_reads > 0 and !view.ortho) {
        depth_view = gfx.slotTexture(ss.reads[0]);
        const ds = gfx.slotSize(ss.reads[0]);
        const cs = gfx.slotSize(ss.color.?.slot);
        depth_ratio = .{ @as(f32, @floatFromInt(ds[0])) / @as(f32, @floatFromInt(cs[0])), @as(f32, @floatFromInt(ds[1])) / @as(f32, @floatFromInt(cs[1])) };
    }
    const cu = ss.color.?;
    const du = ss.depth.?;
    const size = gfx.slotSize(cu.slot);
    const samples = gfx.slotSamples(plan, cu.slot);
    var pa = sg.PassAction{};
    pa.colors[0] = if (cu.clear) |cc| .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } } else .{ .load_action = .LOAD };
    pa.depth = if (du.clear) |cv|
        .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = cv[0] }
    else
        .{ .load_action = .LOAD, .store_action = .STORE };
    var at = sg.Attachments{};
    at.colors[0] = gfx.slotAttachment(cu.slot);
    if (samples > 1 and cu.resolve) {
        at.resolves[0] = gfx.slotResolve(cu.slot);
        pa.colors[0].store_action = .DONTCARE;
    }
    at.depth_stencil = gfx.slotAttachment(du.slot);
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, size[0], size[1], gfx.originTopLeft());

    var order: std.ArrayList(*Emitter) = .empty;
    defer order.deinit(alloc);
    for (emitters.values()) |e| {
        if (e.sim != null and e.comp.visible and e.n_pending == 0) order.append(alloc, e) catch @panic("oom");
    }
    std.mem.sort(*Emitter, order.items, {}, lessKey);
    const fmt = gfx.slotFormat(plan, cu.slot);
    trailm.drawRibbons(view, fmt, samples, depth_view, depth_ratio, false);
    for (order.items) |e| drawEmitter(e, view, fmt, samples, depth_view, depth_ratio, false);
    sg.endPass();
}

/// Draws the particles into the velocity target of the pass that is open, with their own motion, weighted by their alpha. The
/// target is single-sample and its depth holds the opaque meshes, which the particles are tested against.
pub fn drawVelocity(view: View, fmt: sg.PixelFormat) void {
    if (!stage_present) return;
    var order: std.ArrayList(*Emitter) = .empty;
    defer order.deinit(alloc);
    for (emitters.values()) |e| {
        if (e.sim != null and e.comp.visible) order.append(alloc, e) catch @panic("oom");
    }
    std.mem.sort(*Emitter, order.items, {}, lessKey);
    trailm.drawRibbons(view, fmt, 1, null, .{ 1, 1 }, true);
    for (order.items) |e| drawEmitter(e, view, fmt, 1, null, .{ 1, 1 }, true);
    velocity_draws = @intCast(order.items.len);
}

fn drawEmitter(e: *Emitter, view: View, fmt: sg.PixelFormat, samples: u8, depth_view: ?sg.View, depth_ratio: [2]f32, velocity: bool) void {
    const p = &e.comp;
    const s = &e.sim.?;
    drawTrails(e, view, fmt, samples, depth_view, depth_ratio, velocity);
    sg.applyPipeline(pipeline(.{ .color = fmt, .samples = samples, .additive = p.blend == .additive, .velocity = velocity }));
    var vs = std.mem.zeroes(shd.PdVs);
    vs.view_proj = view.view_proj.m;
    vs.cam_right = .{ view.right.x, view.right.y, view.right.z, @floatFromInt(simm.state_width) };
    vs.cam_up = .{ view.up.x, view.up.y, view.up.z, @floatFromInt(s.amount) };
    vs.cam_pos = .{ view.pos.x, view.pos.y, view.pos.z, e.last_dt * (1 - frame_alpha) };
    const xf = if (p.local_coords) lerpXf(e.xf_prev, e.xf_cur, frame_alpha) else process.xf_identity;
    vs.xf0 = xf[0];
    vs.xf1 = xf[1];
    vs.xf2 = xf[2];
    const pr = &p.process;
    vs.size = .{ p.size.x, p.size.y, pr.scale_min, pr.scale_max };
    vs.scale_curve = pr.scale_curve;
    for (0..4) |k| {
        const c = pr.color_ramp[k].toLinear();
        vs.ramp[k] = .{ c.r, c.g, c.b, c.a };
    }
    vs.spin = .{ rad(pr.angle_min), rad(pr.angle_max), rad(pr.angular_velocity_min), rad(pr.angular_velocity_max) };
    const textured = p.texture.len > 0;
    vs.mode = .{ @floatFromInt(@backingInt(p.billboard)), p.stretch, @floatFromInt(@max(p.h_frames, 1)), @floatFromInt(@max(p.v_frames, 1)) };
    vs.anim = .{ p.anim_speed, p.anim_offset, p.energy, if (textured) 1 else 0 };
    var fs = std.mem.zeroes(shd.PdFs);
    fs.shape = .{ if (textured) 2 else if (p.square) 1 else 0, p.edge_softness, 0, 0 };
    fs.soft = .{ p.softness, view.near, view.far, if (depth_view != null) 1 else 0 };
    fs.depth_px = .{ depth_ratio[0], depth_ratio[1], 0, 0 };
    var bind = sg.Bindings{};
    const tx = s.textures();
    bind.views[shd.VIEW_st_a] = tx[0];
    bind.views[shd.VIEW_st_b] = tx[1];
    bind.views[shd.VIEW_st_c] = tx[2];
    bind.views[shd.VIEW_tex] = if (textured) gfx.texture(p.texture).view else gfx.white_tex.view;
    bind.samplers[shd.SMP_st_smp] = simm.sampler();
    bind.samplers[shd.SMP_tex_smp] = smp_tex;
    if (!velocity) {
        bind.views[shd.VIEW_scene_depth] = depth_view orelse gfx.white_tex.view;
        bind.samplers[shd.SMP_depth_smp] = simm.sampler();
    }
    sg.applyBindings(bind);
    sg.applyUniforms(shd.UB_pd_vs, sg.asRange(&vs));
    if (velocity) {
        var vv = std.mem.zeroes(shd.PdVel);
        vv.cur_vp = view.cur_vp.m;
        vv.prev_vp = view.prev_vp.m;
        vv.move = .{ @max(gfx.frame_dt, 0) * @max(p.speed_scale, 0), 0, 0, 0 };
        sg.applyUniforms(shd.UB_pd_vel, sg.asRange(&vv));
    }
    sg.applyUniforms(shd.UB_pd_fs, sg.asRange(&fs));
    sg.draw(0, 6, @intCast(s.amount));
}

/// The ribbons behind the particles of `e`, before its quads.
fn drawTrails(e: *Emitter, view: View, fmt: sg.PixelFormat, samples: u8, depth_view: ?sg.View, depth_ratio: [2]f32, velocity: bool) void {
    const p = &e.comp;
    if (!p.trail_enabled) return;
    const h = &(e.hist orelse return);
    const back = e.last_dt * (1 - frame_alpha);
    const pr = &p.process;
    trailm.drawParticles(.{
        .sim = &e.sim.?,
        .hist = h,
        .look = p.trail,
        .time = e.t - back,
        .clock = e.t,
        .lifetime = @max(p.trail_lifetime, 0.01),
        .back = back,
        .move_dt = @max(gfx.frame_dt, 0) * @max(p.speed_scale, 0),
        .xf = if (p.local_coords) lerpXf(e.xf_prev, e.xf_cur, frame_alpha) else process.xf_identity,
        .scale_min = pr.scale_min,
        .scale_max = pr.scale_max,
        .scale_curve = pr.scale_curve,
        .ramp = pr.color_ramp,
    }, view, fmt, samples, depth_view, depth_ratio, velocity);
}

/// Points per particle of the trails of `entity` (0 without trails), for checks.
pub fn trailPoints(entity: ecs.Entity) u32 {
    const e = emitters.get(entity.toBits()) orelse return 0;
    return if (e.hist) |h| h.points else 0;
}
