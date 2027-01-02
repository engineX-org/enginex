//! Trails: ribbons that follow a path and fade along it. Two sources make them, and both are drawn by the
//! `particles` stage of the render graph (after the particles, against the same depth), so a graph without
//! that stage draws no trails.
//!
//! - `Trail3D`: a component for a moving entity (a sword tip, a projectile). Every tick it records where the entity
//!   was, and a frame draws that history as a camera facing strip, from the entity back to `lifetime` seconds ago.
//! - Particle trails: a `GpuParticles3D` with `trail_enabled` keeps the last positions of every particle on the
//!   device (`src/particles/trail.zig`) and draws a strip behind each one with the same look.
//!
//! Both are measured in time, not in frames: the history has one point per tick (and so one per step of the
//! simulation), and a frame draws the head where the entity is between the last two ticks. A frame rate that
//! is lower than the tick rate does not thin the history: a fast swing is as round at 15 frames per second as at
//! 60. The pieces between two points are a curve through them that only looks back (it never changes once a
//! tick has made it), so a trail does not wobble as it grows.
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const Assets = @import("../Assets.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const particles = @import("particles.zig");
const pl = @import("../rendergraph/plan.zig");
const process = @import("../particles/process.zig");
const ptrail = @import("../particles/trail.zig");
const simm = @import("../particles/sim.zig");
const tr = @import("../transform.zig");

const shd = @import("shd_trails");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const alloc = fileio.alloc;

/// How a trail looks: shared by `Trail3D` and the trails of particles.
pub const Look = struct {
    pub const Blend = enum {
        /// Over the picture.
        alpha,
        /// Added to the picture: glow, sparks, light.
        additive,
    };

    /// Width of the ribbon at its head, in metres, before the curve. A particle's trail is as wide as this times the
    /// particle's own scale.
    width: f32 = 0.2,
    /// The width along the length, as four values at the head, a third, two thirds and the tail, joined by lines.
    /// The default narrows to a point.
    width_curve: [4]f32 = .{ 1, 0.7, 0.35, 0 },
    /// The colour along the length, in four steps like `width_curve`. The default is white that fades out.
    color_ramp: [4]m.Color = .{ .{ .a = 1 }, .{ .a = 0.7 }, .{ .a = 0.35 }, .{ .a = 0 } },
    /// Multiplies the colour: above 1 the trail is brighter than the screen's white and shows in glow.
    energy: f32 = 1,
    blend: Blend = .alpha,
    /// A PNG relative to the asset root, in place of the plain ribbon: its x runs from the head to the tail, its y
    /// across. Its alpha shapes the trail.
    texture: []const u8 = "",
    /// How many times the texture repeats over the length.
    texture_repeat: f32 = 1,
    /// Sharpness of the sides of a plain ribbon: 0 is hard, 1 fades from the middle.
    edge_softness: f32 = 0.5,
    /// Metres over which a trail fades out towards the surface it cuts into. 0 turns it off. It needs a
    /// single-sample depth target in the stage's `reads`, as for particles.
    softness: f32 = 0.25,

    pub const scene_hints = .{
        .width = .{ .min = 0, .max = 100, .step = 0.01 },
        .energy = .{ .min = 0, .max = 100, .step = 0.05 },
        .texture = .{ .asset = .texture },
        .texture_repeat = .{ .min = 0.01, .max = 100, .step = 0.1 },
        .edge_softness = .{ .min = 0, .max = 1, .step = 0.01 },
        .softness = .{ .min = 0, .max = 10, .step = 0.01 },
    };

    fn applyFragment(look: Look, o: struct { view: View, depth_view: ?sg.View, depth_ratio: [2]f32, velocity: bool, bind: *sg.Bindings }) shd.TlFs {
        const textured = look.texture.len > 0;
        var fs = std.mem.zeroes(shd.TlFs);
        fs.shape = .{ if (textured) 1 else 0, look.edge_softness, 0, 0 };
        fs.soft = .{ look.softness, o.view.near, o.view.far, if (o.depth_view != null) 1 else 0 };
        fs.depth_px = .{ o.depth_ratio[0], o.depth_ratio[1], 0, 0 };
        o.bind.views[shd.VIEW_tex] = if (textured) o.view.assets.texture(look.texture).view else o.view.gfx.white_tex.view;
        o.bind.samplers[shd.SMP_tex_smp] = o.view.pipes.smp_tex;
        if (!o.velocity) {
            o.bind.views[shd.VIEW_scene_depth] = o.depth_view orelse o.view.gfx.white_tex.view;
            o.bind.samplers[shd.SMP_depth_smp] = o.view.pipes.smp_depth;
        }
        return fs;
    }
};

/// A ribbon that follows the entity: the path of the point `offset` (in the entity's space) over the last `lifetime`
/// seconds, drawn camera facing, with width and colour over its length. It records at every tick, even
/// while hidden.
pub const Trail3D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"3d";

    /// Records the path. False leaves what is there to fade out, and a new start does not join the old path.
    emitting: bool = true,
    /// Seconds of path the trail shows, at most 60.
    lifetime: f32 = 0.5,
    /// The point of the entity that leaves the trail, in its space: the tip of a sword.
    offset: Vec3 = .{},
    /// A false value hides the trail but it goes on recording.
    visible: bool = true,
    /// Pieces drawn between two recorded points: 1 joins them with straight lines, more round the corners of a fast
    /// turn.
    smooth: u8 = 3,
    /// A jump of the entity longer than this, in metres, starts a new path (a teleport leaves no ribbon across the
    /// level). 0 joins everything.
    break_distance: f32 = 0,
    /// The width, colour, texture and blending of the ribbon.
    look: Look = .{},

    pub const scene_hints = .{
        .lifetime = .{ .min = 0.01, .max = 60, .step = 0.05 },
        .smooth = .{ .min = 1, .max = 8, .step = 1 },
        .break_distance = .{ .min = 0, .max = 1000, .step = 0.1 },
    };
};

pub const View = struct {
    gfx: *gfx.Gfx,
    assets: *Assets,
    /// The trails and the emitters of the world the frame was built from, and what the renderer draws them with.
    trails: *Trails,
    emitters: *particles.Emitters,
    pipes: *Pipes,
    particle_pipes: *particles.Pipes,
    view_proj: Mat4,
    right: Vec3,
    up: Vec3,
    pos: Vec3,
    near: f32 = 0.1,
    far: f32 = 100,
    ortho: bool = false,
    /// The projections without the jitter, this frame's and the last frame's (for the velocity target).
    cur_vp: Mat4 = Mat4.identity,
    prev_vp: Mat4 = Mat4.identity,

    /// Draws the strips of the `Trail3D` components into the pass that is open (the stage's colour and depth, or the velocity
    /// target).
    pub fn drawRibbons(view: View, o: struct { fmt: sg.PixelFormat, samples: u8, depth_view: ?sg.View, depth_ratio: [2]f32, velocity: bool }) void {
        if (view.trails.draws.items.len == 0 or view.pipes.vbuf.id == 0) return;
        for (view.trails.draws.items) |d| {
            const look = d.hist.comp.look;
            sg.applyPipeline(view.pipes.pipeline(view.gfx, .{ .color = o.fmt, .samples = o.samples, .additive = look.blend == .additive, .velocity = o.velocity, .kind = .ribbon }));
            var vs = std.mem.zeroes(shd.TlVs);
            applyLook(&vs, look, view);
            var bind = sg.Bindings{};
            bind.vertex_buffers[0] = view.pipes.vbuf;
            bind.vertex_buffer_offsets[0] = @intCast(d.first * @sizeOf(Vertex));
            const fs = (look).applyFragment(.{ .view = view, .depth_view = o.depth_view, .depth_ratio = o.depth_ratio, .velocity = o.velocity, .bind = &bind });
            sg.applyBindings(bind);
            const u = &view.gfx.uniforms;
            u.apply(.{ .slot = shd.UB_tl_vs, .data = sg.asRange(&vs) });
            if (o.velocity) {
                var vv = std.mem.zeroes(shd.TlVel);
                vv.cur_vp = view.cur_vp.m;
                vv.prev_vp = view.prev_vp.m;
                u.apply(.{ .slot = shd.UB_tl_vel, .data = sg.asRange(&vv) });
            }
            u.apply(.{ .slot = shd.UB_tl_fs, .data = sg.asRange(&fs) });
            if (!u.drawable()) continue;
            sg.draw(0, @intCast(d.count), 1);
        }
        if (o.velocity) view.pipes.velocity_ribbons = @intCast(view.trails.draws.items.len);
    }
};

// ------------------------------------------------------------------------------ the history

/// Samples one trail keeps at most (older ones are dropped): about 17 seconds at 60 ticks a second.
const max_samples = 1024;
const max_smooth = 8;
/// Vertices one frame draws at most; the rest of the trails are left out.
const max_verts: u32 = 1 << 21;
const missing_stage_warn_frames = 3;

const Sample = struct {
    pos: Vec3,
    /// Seconds on the trail's clock. Kept in double precision: a frame measures ages against it, and the picture must
    /// not depend on how long the game has been running.
    t: f64,
    /// A new path starts here: it does not join the sample before.
    brk: bool,
};

const Hist = struct {
    key: u64,
    seen: bool = false,
    comp: Trail3D = .{},
    samples: std.ArrayList(Sample) = .empty,
    /// The clock of the trail at the last tick and the one before.
    now: f64 = 0,
    prev_now: f64 = 0,
    was_emitting: bool = false,
    pending_break: bool = true,
    last_head: Vec3 = .{},
    have_head: bool = false,

    /// Builds the strips of the run `dense[a..b]` for the frame at time `r`. Returns false when there is nothing to draw.
    fn buildRun(h: *Hist, o: struct { trails: *Trails, a: usize, b: usize, r: f64, head_move: Vec3, is_newest: bool }) bool {
        const life: f64 = h.comp.lifetime;
        const raw_oldest = o.trails.dense.items[o.a].t;
        o.trails.run_pts.clearRetainingCapacity();
        var k = o.b;
        while (k > o.a) {
            k -= 1;
            const p = o.trails.dense.items[k];
            const age = o.r - p.t;
            if (age <= life) {
                if (o.trails.run_pts.items.len > 0 and o.trails.run_pts.items[o.trails.run_pts.items.len - 1].pos.sub(p.pos).lengthSq() < 1e-10) continue;
                o.trails.run_pts.append(alloc, p) catch @panic("oom");
            } else {
                if (o.trails.run_pts.items.len == 0) return false;
                const q = o.trails.run_pts.items[o.trails.run_pts.items.len - 1];
                const f: f32 = @floatCast(std.math.clamp((life - (o.r - q.t)) / @max(o.r - p.t - (o.r - q.t), 1e-9), 0, 1));
                o.trails.run_pts.append(alloc, .{ .pos = lerp3(q.pos, p.pos, f), .t = o.r - life }) catch @panic("oom");
                break;
            }
        }
        const np = o.trails.run_pts.items.len;
        if (np < 2) return false;
        const span = @max(@min(life, o.r - raw_oldest), 1e-4);
        for (o.trails.run_pts.items, 0..) |p, i| {
            const lo = o.trails.run_pts.items[if (i == 0) 0 else i - 1].pos;
            const hi = o.trails.run_pts.items[if (i + 1 == np) np - 1 else i + 1].pos;
            const t = lo.sub(hi);
            const u: f32 = @floatCast(std.math.clamp((o.r - p.t) / span, 0, 1));
            const mv = if (i == 0 and o.is_newest) o.head_move else Vec3{};
            o.trails.verts.append(alloc, vertexOf(p.pos, t, u, -1, mv)) catch @panic("oom");
            o.trails.verts.append(alloc, vertexOf(p.pos, t, u, 1, mv)) catch @panic("oom");
        }
        return true;
    }
};

fn destroyHist(h: *Hist) void {
    h.samples.deinit(alloc);
    alloc.destroy(h);
}

/// Drops the samples that no frame can reach any more: a frame draws from `prev_now` on, and a segment that ends before
/// `lifetime` is not needed.
fn dropOld(h: *Hist) void {
    const s = &h.samples;
    var drop: usize = 0;
    while (drop + 1 < s.items.len and s.items[drop + 1].t < h.prev_now - h.comp.lifetime) drop += 1;
    if (s.items.len - drop > max_samples) drop = s.items.len - max_samples;
    if (drop > 0) {
        std.mem.copyForwards(Sample, s.items[0 .. s.items.len - drop], s.items[drop..]);
        s.items.len -= drop;
        if (s.items.len > 0) s.items[0].brk = true;
    }
}

/// The system of the `.post_update` phase: the entities' world places are final there.
pub fn system(w: *ecs.World) void {
    Trails.of(w).advance(w, w.time().dt);
}

pub const Info = struct {
    /// Samples the history holds.
    samples: u32,
    /// The clock of the trail in seconds: the sum of the steps its ticks took.
    time: f64,
};

// ------------------------------------------------------------------------------ the strips

/// A vertex of a strip, as `trails.glsl` takes it.
const Vertex = extern struct {
    /// xyz the point of the path, w how far along it is (0 at the head, 1 at the tail).
    pos: [4]f32,
    /// xyz the way the path runs, w the side of the strip: -1 or 1.
    dir: [4]f32,
    /// xyz how far the point moved since the last frame.
    move: [4]f32 = .{ 0, 0, 0, 0 },
};

const Draw = struct { hist: *Hist, first: u32, count: u32 };

const Pt = struct { pos: Vec3, t: f64 };

fn lerp3(a: Vec3, b: Vec3, s: f32) Vec3 {
    return a.add(b.sub(a).scale(s));
}

/// The point at `s` (0 to 1) of the piece from `p1` to `p2`, a Hermite curve that leaves `p1` along `m1` and arrives
/// along `m2`.
fn hermite(p1: Vec3, m1: Vec3, p2: Vec3, m2: Vec3, s: f32) Vec3 {
    const s2 = s * s;
    const s3 = s2 * s;
    const h00 = 2 * s3 - 3 * s2 + 1;
    const h10 = s3 - 2 * s2 + s;
    const h01 = -2 * s3 + 3 * s2;
    const h11 = s3 - s2;
    return p1.scale(h00).add(m1.scale(h10)).add(p2.scale(h01)).add(m2.scale(h11));
}

fn vertexOf(p: Vec3, dir: Vec3, u: f32, side: f32, mv: Vec3) Vertex {
    return .{ .pos = .{ p.x, p.y, p.z, u }, .dir = .{ dir.x, dir.y, dir.z, side }, .move = .{ mv.x, mv.y, mv.z, 0 } };
}

fn lessHist(_: void, a: *Hist, b: *Hist) bool {
    return a.key < b.key;
}

// ------------------------------------------------------------------------------ pipelines and draws

pub const Kind = enum { ribbon, particles };
const PipeKey = struct { color: sg.PixelFormat, samples: u8, additive: bool, velocity: bool, kind: Kind };
const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };

fn applyLook(vs: *shd.TlVs, look: Look, view: View) void {
    vs.view_proj = view.view_proj.m;
    vs.cam_pos = .{ view.pos.x, view.pos.y, view.pos.z, if (view.ortho) 1 else 0 };
    vs.cam_right = .{ view.right.x, view.right.y, view.right.z, 0 };
    const fwd = view.up.cross(view.right);
    vs.cam_fwd = .{ fwd.x, fwd.y, fwd.z, 0 };
    vs.look = .{ look.width, look.energy, look.texture_repeat, 0 };
    vs.curve = look.width_curve;
    for (0..4) |k| {
        const c = look.color_ramp[k].toLinear();
        vs.ramp[k] = .{ c.r, c.g, c.b, c.a };
    }
}

/// What a particle emitter gives the draw of its trails.
pub const ParticleStrips = struct {
    sim: *const simm.Sim,
    hist: *const ptrail.History,
    look: Look,
    /// The time of the frame on the emitter's clock, and the clock after its last step.
    time: f32,
    clock: f32,
    lifetime: f32,
    /// Seconds the head is drawn back along its velocity (smooth motion between ticks).
    back: f32,
    /// Seconds the head moved since the last frame, for the velocity target.
    move_dt: f32,
    xf: process.Xf,
    scale_min: f32,
    scale_max: f32,
    scale_curve: [4]f32,
    ramp: [4]m.Color,

    /// Draws the strips behind the particles of one emitter into the pass that is open.
    pub fn drawParticles(p: ParticleStrips, o: struct { view: View, fmt: sg.PixelFormat, samples: u8, depth_view: ?sg.View, depth_ratio: [2]f32, velocity: bool }) void {
        const s = p.sim;
        const k = p.hist.points;
        sg.applyPipeline(o.view.pipes.pipeline(o.view.gfx, .{ .color = o.fmt, .samples = o.samples, .additive = p.look.blend == .additive, .velocity = o.velocity, .kind = .particles }));
        var vs = std.mem.zeroes(shd.TlVs);
        applyLook(&vs, p.look, o.view);
        var tp = std.mem.zeroes(shd.TpVs);
        tp.state = .{ @floatFromInt(simm.state_width), @floatFromInt(s.amount), @floatFromInt(k), @floatFromInt(p.hist.headSlot()) };
        tp.clock = .{ p.time, p.clock, p.lifetime, @floatFromInt(ptrail.width) };
        tp.xf0 = p.xf[0];
        tp.xf1 = p.xf[1];
        tp.xf2 = p.xf[2];
        tp.scale = .{ p.scale_min, p.scale_max, 0, p.back };
        tp.scale_curve = p.scale_curve;
        for (0..4) |i| {
            const c = p.ramp[i].toLinear();
            tp.pramp[i] = .{ c.r, c.g, c.b, c.a };
        }
        var bind = sg.Bindings{};
        const tx = s.textures();
        bind.views[shd.VIEW_st_a] = tx[0];
        bind.views[shd.VIEW_st_b] = tx[1];
        bind.views[shd.VIEW_st_c] = tx[2];
        bind.views[shd.VIEW_hist] = p.hist.tex;
        bind.samplers[shd.SMP_st_smp] = s.pipes.fetch;
        const fs = (p.look).applyFragment(.{ .view = o.view, .depth_view = o.depth_view, .depth_ratio = o.depth_ratio, .velocity = o.velocity, .bind = &bind });
        sg.applyBindings(bind);
        const u = &o.view.gfx.uniforms;
        u.apply(.{ .slot = shd.UB_tl_vs, .data = sg.asRange(&vs) });
        u.apply(.{ .slot = shd.UB_tp_vs, .data = sg.asRange(&tp) });
        if (o.velocity) {
            var vv = std.mem.zeroes(shd.TlVel);
            vv.cur_vp = o.view.cur_vp.m;
            vv.prev_vp = o.view.prev_vp.m;
            u.apply(.{ .slot = shd.UB_tl_vel, .data = sg.asRange(&vv) });
            var mv = std.mem.zeroes(shd.TpMove);
            mv.move = .{ p.move_dt, 0, 0, 0 };
            u.apply(.{ .slot = shd.UB_tp_move, .data = sg.asRange(&mv) });
        }
        u.apply(.{ .slot = shd.UB_tl_fs, .data = sg.asRange(&fs) });
        if (!u.drawable()) return;
        sg.draw(0, @intCast(2 * (k + 1)), @intCast(s.amount));
    }
};

/// The trails of one world: the path every `Trail3D` has recorded, and the strips the last frame built from them.
pub const Trails = struct {
    hists: std.array_hash_map.Auto(u64, *Hist) = .empty,
    ticks: u64 = 0,
    ticks_at_frame: u64 = 0,
    frame_alpha: f32 = 1,
    flushed: bool = true,
    verts: std.ArrayList(Vertex) = .empty,
    draws: std.ArrayList(Draw) = .empty,
    dense: std.ArrayList(Pt) = .empty,
    run_pts: std.ArrayList(Pt) = .empty,

    pub fn of(w: *ecs.World) *Trails {
        if (w.resource(Trails)) |t| return t;
        w.insertResource(Trails{});
        return w.resource(Trails).?;
    }

    pub fn deinit(self: *Trails) void {
        for (self.hists.values()) |h| destroyHist(h);
        self.hists.deinit(alloc);
        self.verts.deinit(alloc);
        self.draws.deinit(alloc);
        self.dense.deinit(alloc);
        self.run_pts.deinit(alloc);
    }

    fn getHist(self: *Trails, key: u64) *Hist {
        const gop = self.hists.getOrPut(alloc, key) catch @panic("oom");
        if (!gop.found_existing) {
            const h = alloc.create(Hist) catch @panic("oom");
            h.* = .{ .key = key };
            gop.value_ptr.* = h;
        }
        return gop.value_ptr.*;
    }

    /// Moves every `Trail3D` of `w` on by `dt` seconds: records where its point is. No device calls here, so a headless
    /// run does it too.
    pub fn advance(self: *Trails, w: *ecs.World, dt: f32) void {
        self.ticks += 1;
        for (self.hists.values()) |h| h.seen = false;
        var it = w.query(.{ Trail3D, tr.GlobalTransform3D }).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(Trail3D), ch.slice(tr.GlobalTransform3D)) |ent, *c, g| {
                const h = self.getHist(ent.toBits());
                h.seen = true;
                h.comp = c.*;
                h.comp.lifetime = std.math.clamp(c.lifetime, 0.01, 60);
                h.comp.smooth = std.math.clamp(c.smooth, 1, max_smooth);
                h.prev_now = h.now;
                h.now += @max(dt, 0);
                const pos = g.matrix().transformPoint(c.offset);
                if (c.emitting) {
                    if (!h.was_emitting) h.pending_break = true;
                    const n = h.samples.items.len;
                    if (n > 0 and !h.pending_break and c.break_distance > 0 and h.samples.items[n - 1].pos.sub(pos).length() > c.break_distance) h.pending_break = true;
                    if (n > 0 and h.samples.items[n - 1].t >= h.now and !h.pending_break) {
                        h.samples.items[n - 1].pos = pos;
                    } else {
                        h.samples.append(alloc, .{ .pos = pos, .t = h.now, .brk = h.pending_break or n == 0 }) catch @panic("oom");
                        h.pending_break = false;
                    }
                }
                h.was_emitting = c.emitting;
                dropOld(h);
            }
        }
        var i: usize = 0;
        while (i < self.hists.count()) {
            const h = self.hists.values()[i];
            if (h.seen) {
                i += 1;
                continue;
            }
            destroyHist(h);
            self.hists.swapRemoveAt(i);
        }
    }

    /// For `Render3d.beginFrame`: a frame draws the trails at `alpha` of the way from the last but one tick to the last. A
    /// world that is not ticking (the editor outside play mode) records in real time.
    pub fn beginFrame(self: *Trails, gx: *gfx.Gfx, w: *ecs.World, alpha: f32) void {
        const pipes = &gx.r3d.trails;
        self.frame_alpha = std.math.clamp(alpha, 0, 1);
        self.flushed = false;
        if (alpha >= 1 and self.ticks == self.ticks_at_frame) self.advance(w, std.math.clamp(gx.frame_dt, 0, 0.1));
        self.ticks_at_frame = self.ticks;
        if (self.hists.count() > 0 and !pipes.stage_present) {
            pipes.frames_no_stage += 1;
            if (pipes.frames_no_stage == missing_stage_warn_frames and !pipes.warned_no_stage) {
                pipes.warned_no_stage = true;
                log.warn("gfx: warning: a Trail3D is drawn by the particles stage of the render graph, which is missing or switched off\n", .{});
            }
        } else pipes.frames_no_stage = 0;
    }

    /// Forgets the path of `entity` and starts its clock again: the trail starts from where it is.
    pub fn reset(self: *Trails, entity: ecs.Entity) void {
        if (self.hists.get(entity.toBits())) |h| {
            h.samples.clearRetainingCapacity();
            h.pending_break = true;
            h.have_head = false;
            h.now = 0;
            h.prev_now = 0;
        }
    }

    pub fn info(self: *Trails, entity: ecs.Entity) ?Info {
        const h = self.hists.get(entity.toBits()) orelse return null;
        return .{ .samples = @intCast(h.samples.items.len), .time = h.now };
    }

    fn densePath(self: *Trails, h: *const Hist, alpha: f32, breaks: *std.ArrayList(usize)) void {
        self.dense.clearRetainingCapacity();
        breaks.clearRetainingCapacity();
        const sm: u32 = h.comp.smooth;
        const s = h.samples.items;
        const n = s.len;
        if (n == 0) return;
        const stop_into: bool = alpha < 1 and n >= 2 and !s[n - 1].brk and s[n - 1].t >= h.now and s[n - 2].t >= h.prev_now;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            if (s[i].brk) breaks.append(alloc, self.dense.items.len) catch @panic("oom");
            if (i + 1 == n or s[i + 1].brk) {
                self.dense.append(alloc, .{ .pos = s[i].pos, .t = s[i].t }) catch @panic("oom");
                continue;
            }
            const p1 = s[i].pos;
            const p2 = s[i + 1].pos;
            const m1 = if (i > 0 and !s[i].brk) p1.sub(s[i - 1].pos) else p2.sub(p1);
            const m2 = p2.sub(p1);
            const last = stop_into and i + 2 == n;
            var j: u32 = 0;
            while (j < sm) : (j += 1) {
                const f = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(sm));
                if (last and f >= alpha) break;
                self.dense.append(alloc, .{ .pos = if (sm == 1) p1 else hermite(p1, m1, p2, m2, f), .t = s[i].t + (s[i + 1].t - s[i].t) * @as(f64, f) }) catch @panic("oom");
            }
            if (last) {
                const hp = if (sm == 1) lerp3(p1, p2, alpha) else hermite(p1, m1, p2, m2, alpha);
                self.dense.append(alloc, .{ .pos = hp, .t = s[i].t + (s[i + 1].t - s[i].t) * @as(f64, alpha) }) catch @panic("oom");
                break;
            }
        }
    }

    fn buildStrips(self: *Trails, pipes: *Pipes) void {
        self.verts.clearRetainingCapacity();
        self.draws.clearRetainingCapacity();
        pipes.stats = .{};
        var order: std.ArrayList(*Hist) = .empty;
        defer order.deinit(alloc);
        for (self.hists.values()) |h| order.append(alloc, h) catch @panic("oom");
        std.mem.sort(*Hist, order.items, {}, lessHist);
        var breaks: std.ArrayList(usize) = .empty;
        defer breaks.deinit(alloc);
        for (order.items) |h| {
            if (h.samples.items.len == 0) continue;
            const r = h.prev_now + (h.now - h.prev_now) * @as(f64, self.frame_alpha);
            self.densePath(h, self.frame_alpha, &breaks);
            if (self.dense.items.len == 0) continue;
            const head = self.dense.items[self.dense.items.len - 1].pos;
            const head_move = if (h.have_head) head.sub(h.last_head) else Vec3{};
            h.last_head = head;
            h.have_head = true;
            if (!h.comp.visible or h.comp.look.width <= 0) continue;
            var drew = false;
            var run = breaks.items.len;
            var end = self.dense.items.len;
            while (run > 0) {
                run -= 1;
                const start = breaks.items[run];
                if (self.verts.items.len + 2 * (end - start) + 2 > max_verts) break;
                const first: u32 = @intCast(self.verts.items.len);
                if ((h).buildRun(.{ .trails = self, .a = start, .b = end, .r = r, .head_move = head_move, .is_newest = run + 1 == breaks.items.len })) {
                    self.draws.append(alloc, .{ .hist = h, .first = first, .count = @as(u32, @intCast(self.verts.items.len)) - first }) catch @panic("oom");
                    pipes.stats.runs += 1;
                    drew = true;
                }
                end = start;
            }
            if (drew) pipes.stats.trails += 1;
        }
        pipes.stats.verts = @intCast(self.verts.items.len);
        if (self.verts.items.len == 0) return;
        const need: u32 = @intCast(self.verts.items.len);
        if (need > pipes.vbuf_cap) {
            if (pipes.vbuf.id != 0) sg.destroyBuffer(pipes.vbuf);
            pipes.vbuf_cap = std.math.ceilPowerOfTwo(u32, @max(need, 1024)) catch need;
            pipes.vbuf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = pipes.vbuf_cap * @sizeOf(Vertex) });
        }
        const bytes = need * @sizeOf(Vertex);
        sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = self.verts.items.ptr, .size = bytes } }, .dst = .{ .buffer = pipes.vbuf }, .size = bytes });
    }

    /// Before the passes that draw trails (the velocity stage may come before the particles stage). Not inside a pass.
    pub fn flushFrame(self: *Trails, pipes: *Pipes) void {
        if (self.flushed) return;
        self.flushed = true;
        self.buildStrips(pipes);
    }
};

/// What a renderer keeps to draw trails: the pipelines, the samplers and the vertex buffer of the strips.
pub const Pipes = struct {
    warned_no_stage: bool = false,
    frames_no_stage: u32 = 0,
    vbuf: sg.Buffer = .{},
    vbuf_cap: u32 = 0,
    /// Trails the last frame drew and their vertices (for checks and benches).
    stats: struct { trails: u32 = 0, runs: u32 = 0, verts: u32 = 0 } = .{},
    list: std.ArrayList(PipeEntry) = .empty,
    smp_tex: sg.Sampler = .{},
    smp_depth: sg.Sampler = .{},
    /// True while the graph has a particles stage: set by the stage's `prepare`.
    stage_present: bool = false,
    /// Strips the last velocity pass drew (for checks).
    velocity_ribbons: u32 = 0,

    /// Frees the memory of the pipeline list. The device objects end with the device.
    pub fn deinit(self: *Pipes) void {
        self.list.deinit(alloc);
    }

    fn pipeline(self: *Pipes, gx: *gfx.Gfx, key: PipeKey) sg.Pipeline {
        for (self.list.items) |p| if (std.meta.eql(p.key, key)) return p.pipe;
        const rib = key.kind == .ribbon;
        const shader = switch (key.kind) {
            .ribbon => if (key.velocity) gx.programShader("trail_ribbon_velocity", shd.trailRibbonVelocityShaderDesc) else gx.programShader("trail_ribbon", shd.trailRibbonShaderDesc),
            .particles => if (key.velocity) gx.programShader("trail_particles_velocity", shd.trailParticlesVelocityShaderDesc) else gx.programShader("trail_particles", shd.trailParticlesShaderDesc),
        };
        var d: sg.PipelineDesc = .{
            .shader = shader,
            .primitive_type = .TRIANGLE_STRIP,
            .cull_mode = .NONE,
            .sample_count = key.samples,
        };
        if (rib) {
            d.layout.buffers[0] = .{ .stride = @sizeOf(Vertex) };
            d.layout.attrs[0] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "pos"), .buffer_index = 0 };
            d.layout.attrs[1] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "dir"), .buffer_index = 0 };
            d.layout.attrs[2] = .{ .format = .FLOAT4, .offset = @offsetOf(Vertex, "move"), .buffer_index = 0 };
        }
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
        self.list.append(alloc, .{ .key = key, .pipe = pipe }) catch @panic("oom");
        return pipe;
    }

    /// Makes what the draw needs when the graph is activated on this device.
    pub fn prepare(self: *Pipes, gx: *gfx.Gfx, fmt: sg.PixelFormat, samples: u8) void {
        self.stage_present = true;
        if (self.smp_tex.id == 0) self.smp_tex = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        if (self.smp_depth.id == 0) self.smp_depth = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        for ([_]bool{ false, true }) |add| _ = self.pipeline(gx, .{ .color = fmt, .samples = samples, .additive = add, .velocity = false, .kind = .ribbon });
    }

    /// For `Render3d.beginPrepare`: the graph is about to be activated again.
    pub fn beginPrepare(self: *Pipes) void {
        self.stage_present = false;
    }

    pub fn invalidatePipelines(self: *Pipes) void {
        for (self.list.items) |p| sg.destroyPipeline(p.pipe);
        self.list.clearRetainingCapacity();
    }

    /// Makes the pipelines of the strips of particles for a colour format, when the graph is activated.
    pub fn preparePipelines(self: *Pipes, gx: *gfx.Gfx, fmt: sg.PixelFormat, samples: u8) void {
        for ([_]bool{ false, true }) |add| _ = self.pipeline(gx, .{ .color = fmt, .samples = samples, .additive = add, .velocity = false, .kind = .particles });
    }
};
