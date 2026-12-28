//! Screen space indirect lighting, the `ssil` stage (`render.zig` calls `run` before the opaque pass).
//!
//! One bounce of diffuse light from what the camera sees. Each pixel takes points of a cosine weighted
//! hemisphere of `Environment.ssil_radius` metres above its surface. A point that lies behind the depth
//! buffer, within the radius of the pixel, is a surface that bounces light towards it and occludes the
//! sky: the light is the colour that surface had in the last frame (`capture` keeps the stage's `reads[1]`
//! at the end of every frame), moved to where the surface is now, and the occlusion is the share of points
//! that hit. The result is `rgb` = light, `a` = how open the hemisphere is, in the stage's `color`
//! target, and the opaque pass (`pbr.glsl`) adds `albedo * rgb * intensity * (1 - metallic)` to its
//! ambient diffuse light and multiplies the environment's ambient light with `a`.
//!
//! The source is last frame's colour because this frame's does not exist before the pass that applies
//! the light. A pixel of the last frame counts only where the depth it had matches where the surface
//! should have been (a surface that was hidden, left the picture or moved gives no light), so a moving
//! camera or object drops its history instead of smearing it. The sky is not a surface: it neither
//! bounces nor occludes. The light a pixel receives is in next frame's source, so it bounces again;
//! the colour taken from the picture is capped (`max_source`), which bounds the sum however high the
//! intensity is. A point at a random distance along its direction is behind a surface at distance `d`
//! with a chance that falls with `d`, so the light of a hit is weighed with its inverse (and fades out
//! at the radius): the sum is the light of the surfaces around the pixel whatever their distance.
//!
//! The passes: `geo` (normals from the depth), `trace` (at the size of the scene, or half of it), a
//! temporal blend with last frame's result that restarts at a camera cut or `resetHistory` (the frame
//! after a reset has the occlusion but no bounce: there is no picture to take it from), two passes of an
//! edge-aware filter and, at half size, a bilateral upsample into the target. A stage that was not
//! running in the last frame (switched on, or added to the graph) has no history either, and its result
//! fades in over `fade_frames` in the last pass, so the occlusion does not pop in before the bounce. Memory is 48 bytes per
//! pixel of the scene at full size (six `rgba16f` images of its size; the trace and blend images are a
//! quarter of that at half size).
//!
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const cam3d = @import("../camera3d.zig");
const gfx = @import("../gfx.zig");
const m3 = @import("../math3d.zig");

const shd = @import("shd_ssil");

/// Points taken per pixel and frame.
const samples: f32 = 8;
/// The brightest colour channel the stage takes from the picture (linear HDR).
pub const max_source: f32 = 16;
/// The share of the last frame's result that stays, at most. The first frames after a reset
/// average with `n / (n + 1)` instead.
const history_share: f32 = 0.9;
/// Frames over which the stage's result fades in when the stage appears (see `run`).
pub const fade_frames: u32 = 8;

const Img = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},

    /// An image that is written once now, so that a pass may sample it before the stage has drawn into it.
    fn make(w: i32, h: i32) Img {
        const img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = .RGBA16F });
        const i: Img = .{ .img = img, .att = sg.makeView(.{ .color_attachment = .{ .image = img } }), .tex = sg.makeView(.{ .texture = .{ .image = img } }) };
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
        var at = sg.Attachments{};
        at.colors[0] = i.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.endPass();
        return i;
    }

    fn destroy(i: *Img) void {
        if (i.img.id == 0) return;
        sg.destroyView(i.tex);
        sg.destroyView(i.att);
        sg.destroyImage(i.img);
        i.* = .{};
    }
};

/// A camera that moves farther than this in one frame, or turns more than `cut_angle`, cuts: the same limits as
/// the temporal antialiasing's.
const cut_distance: f32 = 5;
const cut_angle: f32 = 0.9;

/// What a view keeps from frame to frame.
const Set = struct {
    w: i32 = 0,
    h: i32 = 0,
    half: bool = false,
    /// Normal, view distance and depth slope of this frame and of the last, at the size of the scene.
    geo: [2]Img = @splat(.{}),
    /// The trace, and the filtered result at half size, at the size of the trace.
    raw: Img = .{},
    tmp: Img = .{},
    /// The blended result of this frame and of the last, at the size of the trace.
    accum: [2]Img = @splat(.{}),
    /// The lit scene as the last frame ended, at the size of the scene (`capture`).
    scene: Img = .{},
    scene_valid: bool = false,
    /// The image the next frame writes; the other holds the last frame's.
    cur: u1 = 0,
    have_history: bool = false,
    ready: bool = false,
    /// Frames since the history started: the first ones average instead of keeping a fixed share.
    age: u32 = 0,
    /// Frames since the stage appeared (see `fade_frames`); it saturates.
    fade_age: u32 = 0,
    /// The stage did not run in the frame before this one (`beginView`).
    absent: bool = true,
    frame_no: u32 = 0,
    prev_view_m: m3.Mat4 = m3.Mat4.identity,
    prev_proj: [4]f32 = .{ 1, 1, 0, 0 },
    prev_pos: m3.Vec3 = .{},
    prev_rot: m3.Quat = .{},
    prev_cuts: u32 = 0,
    prev_epoch: u32 = 0,
    /// The view of the picture the stage read: another one is another image, which has no history.
    prev_scene: u32 = 0,
    intensity: f32 = 1,

    fn destroy(s: *Set) void {
        for (&s.geo) |*g| g.destroy();
        s.raw.destroy();
        s.tmp.destroy();
        for (&s.accum) |*a| a.destroy();
        s.scene.destroy();
        s.* = .{};
    }
};

fn fullscreen(gx: *gfx.Gfx, name: []const u8, comptime f: fn (sg.Backend) sg.ShaderDesc) sg.Pipeline {
    var d: sg.PipelineDesc = .{ .shader = gx.programShader(name, f), .color_count = 1 };
    d.colors[0].pixel_format = .RGBA16F;
    d.depth.pixel_format = .NONE;
    return sg.makePipeline(d);
}

pub const Run = struct {
    pass: *Pass,
    set: usize,
    /// The single-sample depth of the scene, the lit scene (only its identity is used: another image has
    /// no history; the picture is the one `capture` kept) and the attachment of the image the stage writes.
    depth: sg.View,
    scene: sg.View,
    out: sg.View,
    /// P00, P11, P20 and P21 of the projection the scene is drawn with (the jitter is in them).
    proj: [4]f32,
    view_m: m3.Mat4,
    view: cam3d.View3D,
    /// The size of the scene.
    w: i32,
    h: i32,
    near: f32,
    far: f32,
    radius: f32,
    intensity: f32,
    sharpness: f32,
    normal_rejection: f32,
    half: bool,
    /// The camera cuts counter, and the renderer's request counter for dropping all history.
    cuts: u32,
    epoch: u32,

    /// Computes the light of view `r.set` for this frame into `r.out` (`rgb` light, `a` openness), and keeps
    /// the history for the next.
    pub fn run(r: Run) void {
        const s = &r.pass.sets[r.set];
        const w = r.w;
        const h = r.h;
        const ww: i32 = if (r.half) (w + 1) >> 1 else w;
        const wh: i32 = if (r.half) (h + 1) >> 1 else h;
        if (s.w != w or s.h != h or s.half != r.half or s.raw.img.id == 0) {
            const absent = s.absent;
            const fade_age = s.fade_age;
            s.destroy();
            s.absent = absent;
            s.fade_age = fade_age;
            s.w = w;
            s.h = h;
            s.half = r.half;
            for (&s.geo) |*g| g.* = Img.make(w, h);
            s.scene = Img.make(w, h);
            s.raw = Img.make(ww, wh);
            if (r.half) s.tmp = Img.make(ww, wh);
            for (&s.accum) |*a| a.* = Img.make(ww, wh);
        }

        const appeared = s.absent;
        var reset = !s.have_history or !s.scene_valid or s.prev_scene != r.scene.id or s.prev_epoch != r.epoch or s.prev_cuts != r.cuts;
        if (!reset) {
            const angle = 2 * std.math.acos(std.math.clamp(@abs(s.prev_rot.dot(r.view.rot)), 0, 1));
            if (s.prev_pos.sub(r.view.pos).length() > cut_distance or angle > cut_angle) reset = true;
        }
        s.prev_epoch = r.epoch;
        s.prev_cuts = r.cuts;
        s.prev_scene = r.scene.id;
        if (reset) s.age = 0;
        if (appeared) s.fade_age = 0;
        s.frame_no +%= 1;

        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        const fww: f32 = @floatFromInt(ww);
        const fwh: f32 = @floatFromInt(wh);
        const ratio: f32 = if (r.half) 2 else 1;
        const bottom_left: f32 = if (sg.queryFeatures().origin_top_left) 0 else 1;
        const proj: [4]f32 = r.proj;
        const cam: [4]f32 = .{ r.near, r.far, bottom_left, @floatFromInt(s.frame_no % 4096) };
        const size: [4]f32 = .{ fw, fh, 1.0 / fw, 1.0 / fh };
        const work: [4]f32 = .{ fww, fwh, ratio, samples };
        const cur_to_prev = rows(s.prev_view_m.mul(r.view_m.inverseAffine()));
        const valid: f32 = if (reset) 0 else 1;
        const age: f32 = @floatFromInt(s.age);
        const share: f32 = if (reset) 0 else @min(history_share, age / (age + 1));

        const geo = &s.geo[s.cur];
        const pgeo = &s.geo[s.cur ^ 1];
        const accum = &s.accum[s.cur];
        const paccum = &s.accum[s.cur ^ 1];

        {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_geo_depth] = r.depth;
            bind.samplers[shd.SMP_geo_smp] = r.pass.smp_fetch;
            drawPass(geo.att, r.pass.pipe_geo, bind);
            var p = std.mem.zeroes(shd.SsilGeoParams);
            p.proj = proj;
            p.cam = cam;
            p.size = size;
            sg.applyUniforms(shd.UB_ssil_geo_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
        {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_tr_depth] = r.depth;
            bind.views[shd.VIEW_tr_geo] = geo.tex;
            bind.views[shd.VIEW_tr_pgeo] = pgeo.tex;
            bind.views[shd.VIEW_tr_scene] = s.scene.tex;
            bind.samplers[shd.SMP_tr_fetch] = r.pass.smp_fetch;
            bind.samplers[shd.SMP_tr_lin] = r.pass.smp_linear;
            drawPass(s.raw.att, r.pass.pipe_trace, bind);
            var p = std.mem.zeroes(shd.SsilTraceParams);
            p.proj = proj;
            p.cam = cam;
            p.size = size;
            p.work = work;
            p.prm = .{ @max(r.radius, 0.01), max_source, valid, 0 };
            p.prev_proj = s.prev_proj;
            p.m0 = cur_to_prev[0];
            p.m1 = cur_to_prev[1];
            p.m2 = cur_to_prev[2];
            sg.applyUniforms(shd.UB_ssil_trace_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
        {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_tp_raw] = s.raw.tex;
            bind.views[shd.VIEW_tp_geo] = geo.tex;
            bind.views[shd.VIEW_tp_pgeo] = pgeo.tex;
            bind.views[shd.VIEW_tp_hist] = paccum.tex;
            bind.samplers[shd.SMP_tp_fetch] = r.pass.smp_fetch;
            bind.samplers[shd.SMP_tp_lin] = r.pass.smp_linear;
            drawPass(accum.att, r.pass.pipe_temporal, bind);
            var p = std.mem.zeroes(shd.SsilTemporalParams);
            p.proj = proj;
            p.cam = cam;
            p.size = size;
            p.work = work;
            p.prm = .{ share, valid, 0, 0 };
            p.prev_proj = s.prev_proj;
            p.m0 = cur_to_prev[0];
            p.m1 = cur_to_prev[1];
            p.m2 = cur_to_prev[2];
            sg.applyUniforms(shd.UB_ssil_temporal_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
        const shown = fadeIn(s.fade_age);
        const flt: [4]f32 = .{ tolerance(r.sharpness), std.math.clamp(r.normal_rejection, 0, 8) * 8, 1, 0 };
        var flt_out = flt;
        flt_out[2] = shown;
        const blurs = [2]struct { src: *Img, dst: sg.View, dir: [4]f32, flt: [4]f32 }{
            .{ .src = accum, .dst = s.raw.att, .dir = .{ 1, 0, 0, 0 }, .flt = flt },
            .{ .src = &s.raw, .dst = if (r.half) s.tmp.att else r.out, .dir = .{ 0, 1, 0, 0 }, .flt = if (r.half) flt else flt_out },
        };
        for (blurs) |b| {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_bl_src] = b.src.tex;
            bind.views[shd.VIEW_bl_geo] = geo.tex;
            bind.samplers[shd.SMP_bl_fetch] = r.pass.smp_fetch;
            drawPass(b.dst, r.pass.pipe_blur, bind);
            var p = std.mem.zeroes(shd.SsilBlurParams);
            p.proj = proj;
            p.cam = cam;
            p.size = size;
            p.work = work;
            p.dir = b.dir;
            p.flt = b.flt;
            sg.applyUniforms(shd.UB_ssil_blur_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
        if (r.half) {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_up_src] = s.tmp.tex;
            bind.views[shd.VIEW_up_geo] = geo.tex;
            bind.samplers[shd.SMP_up_fetch] = r.pass.smp_fetch;
            drawPass(r.out, r.pass.pipe_up, bind);
            var p = std.mem.zeroes(shd.SsilUpParams);
            p.proj = proj;
            p.cam = cam;
            p.size = size;
            p.work = work;
            p.flt = flt_out;
            sg.applyUniforms(shd.UB_ssil_up_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }

        s.cur ^= 1;
        s.have_history = true;
        s.age += 1;
        s.fade_age +|= 1;
        s.prev_view_m = r.view_m;
        s.prev_proj = proj;
        s.prev_pos = r.view.pos;
        s.prev_rot = r.view.rot;
        s.intensity = @max(r.intensity, 0);
        s.ready = true;
    }
};

fn flip() shd.VsParams {
    return .{ .flip = if (sg.queryFeatures().origin_top_left) 0 else 1 };
}

fn drawPass(att: sg.View, pipe: sg.Pipeline, bind: sg.Bindings) void {
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = .DONTCARE };
    var at = sg.Attachments{};
    at.colors[0] = att;
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyPipeline(pipe);
    sg.applyBindings(bind);
    const v = flip();
    sg.applyUniforms(shd.UB_vs_params, sg.asRange(&v));
}

/// Rows of the 3 x 4 matrix `a` (column major, as `Mat4`).
fn rows(a: m3.Mat4) [3][4]f32 {
    var r: [3][4]f32 = undefined;
    for (0..3) |i| r[i] = .{ a.m[i], a.m[4 + i], a.m[8 + i], a.m[12 + i] };
    return r;
}

/// The width of the filter kernel's depth tolerance (a share of the view distance) for a sharpness of 0 to 1.
fn tolerance(sharpness: f32) f32 {
    return 0.004 + 0.3 * std.math.pow(f32, 1 - std.math.clamp(sharpness, 0, 1), 1.2);
}

/// How much of the result shows `age` frames after the stage appeared: 0 in the first frame, 1 after `fade_frames`.
fn fadeIn(age: u32) f32 {
    if (age >= fade_frames) return 1;
    return @as(f32, @floatFromInt(age)) / @as(f32, @floatFromInt(fade_frames));
}

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_geo: sg.Pipeline = .{},
    pipe_trace: sg.Pipeline = .{},
    pipe_temporal: sg.Pipeline = .{},
    pipe_blur: sg.Pipeline = .{},
    pipe_up: sg.Pipeline = .{},
    pipe_copy: sg.Pipeline = .{},
    smp_linear: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},

    /// Makes the pipelines and samplers; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.smp_linear.id == 0) {
            self.smp_linear = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
            self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        }
        if (self.pipe_geo.id != 0) return;
        self.pipe_geo = fullscreen(gx, "ssil_geo", shd.ssilGeoShaderDesc);
        self.pipe_trace = fullscreen(gx, "ssil_trace", shd.ssilTraceShaderDesc);
        self.pipe_temporal = fullscreen(gx, "ssil_temporal", shd.ssilTemporalShaderDesc);
        self.pipe_blur = fullscreen(gx, "ssil_blur", shd.ssilBlurShaderDesc);
        self.pipe_up = fullscreen(gx, "ssil_up", shd.ssilUpShaderDesc);
        self.pipe_copy = fullscreen(gx, "ssil_copy", shd.ssilCopyShaderDesc);
    }

    /// Called when a view starts a frame: a frame in which the stage did not run leaves no history for the next.
    pub fn beginView(self: *Pass, set: usize) void {
        const s = &self.sets[set];
        if (!s.ready) s.have_history = false;
        s.absent = !s.ready;
        s.ready = false;
    }

    /// What the opaque pass of view `set` needs this frame: the intensity to scale the light with, or null
    /// when the stage did not run for this view.
    pub fn intensity(self: *Pass, set: usize) ?f32 {
        const s = &self.sets[set];
        return if (s.ready) s.intensity else null;
    }

    /// Keeps the lit scene (the stage's `reads[1]`) at the end of the frame, for the next frame's trace. Call after the
    /// passes of view `set` ran, when the stage ran in it.
    pub fn capture(self: *Pass, set: usize, scene: sg.View) void {
        const s = &self.sets[set];
        if (!s.ready or s.scene.img.id == 0) return;
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_cp_src] = scene;
        bind.samplers[shd.SMP_cp_smp] = self.smp_fetch;
        drawPass(s.scene.att, self.pipe_copy, bind);
        sg.draw(0, 3, 1);
        sg.endPass();
        s.scene_valid = true;
    }

    pub fn invalidatePipelines(self: *Pass) void {
        for ([_]*sg.Pipeline{ &self.pipe_geo, &self.pipe_trace, &self.pipe_temporal, &self.pipe_blur, &self.pipe_up, &self.pipe_copy }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }
};
