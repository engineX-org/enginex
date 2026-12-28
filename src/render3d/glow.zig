//! Glow (bloom), the `glow` stage (`render.zig` calls `run` or `copy` for it, after the temporal pass and before
//! the tonemap).
//!
//! The HDR image is filtered down into up to seven levels, the first half the size of the image and each
//! next one half the size of the last. A level is a 13 tap downsample of the one above and a 9 tap gaussian
//! along x and then y, at the level's own size. Before the first blur every tap is compressed by its luma
//! (`c / (1 + luma / cap)`) and the blur's result is expanded again, so that a small, very bright pixel (a
//! lamp seen across the room, a specular glint) is averaged with its surroundings instead of dominating the
//! level: it neither flickers as it crosses the pixel grid nor washes the screen out. The threshold comes
//! after that blur: a pixel glows by `smoothstep(threshold, threshold + scale, largest channel)`, and at
//! least `bloom`. Every level takes `strength` after its blur.
//!
//! The levels are then added to the image with the `Environment`'s weights, by its blend mode, in one pass.
//! The result is the stage's colour target, which the tonemap reads. Levels that have no weight are not
//! computed, and a scene whose `Environment` has glow off (or that has no weight at all) is copied.
//!
//! Everything runs in fragment shaders. Memory is 2 * 8 bytes per pixel at the
//! first level and a third of that for the rest, about 21 bytes per pixel of the image in total.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const Assets = @import("../Assets.zig");
const envm = @import("environment.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");

const shd = @import("shd_glow");

/// Levels of the chain.
pub const levels = 7;

const Img = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},

    fn make(w: i32, h: i32) Img {
        const img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = .RGBA16F });
        return .{ .img = img, .att = sg.makeView(.{ .color_attachment = .{ .image = img } }), .tex = sg.makeView(.{ .texture = .{ .image = img } }) };
    }

    fn destroy(i: *Img) void {
        if (i.img.id == 0) return;
        sg.destroyView(i.tex);
        sg.destroyView(i.att);
        sg.destroyImage(i.img);
        i.* = .{};
    }
};

/// What a view keeps: the levels and the images their blur goes through, sized for its scene.
const Set = struct {
    w: i32 = 0,
    h: i32 = 0,
    level: [levels]Img = @splat(.{}),
    tmp: [levels]Img = @splat(.{}),

    fn destroy(s: *Set) void {
        for (&s.level) |*i| i.destroy();
        for (&s.tmp) |*i| i.destroy();
        s.* = .{};
    }
};

fn fullscreen(gx: *gfx.Gfx, name: []const u8, comptime f: fn (sg.Backend) sg.ShaderDesc) sg.Pipeline {
    var d: sg.PipelineDesc = .{ .shader = gx.programShader(name, f), .color_count = 1 };
    d.colors[0].pixel_format = .RGBA16F;
    d.depth.pixel_format = .NONE;
    return sg.makePipeline(d);
}

fn levelSize(w: i32, h: i32, i: usize) m.Size {
    const sh: u5 = @intCast(i + 1);
    return .{ .w = @max(w >> sh, 1), .h = @max(h >> sh, 1) };
}

fn drawPass(att: sg.View, pipe: sg.Pipeline, bind: sg.Bindings, w: i32, h: i32) void {
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = .DONTCARE };
    var at = sg.Attachments{};
    at.colors[0] = att;
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, w, h, sg.queryFeatures().origin_top_left);
    sg.applyPipeline(pipe);
    sg.applyBindings(bind);
    const v = shd.VsParams{ .flip = if (sg.queryFeatures().origin_top_left) 0 else 1 };
    sg.applyUniforms(shd.UB_vs_params, sg.asRange(&v));
}

/// The settings of a frame, from the `Environment`.
pub const Params = struct {
    /// Weights of the levels, normalised if the environment asks for it.
    weights: [levels]f32,
    intensity: f32,
    strength: f32,
    mix: f32,
    bloom: f32,
    blend: envm.GlowBlend,
    threshold: f32,
    scale: f32,
    cap: f32,
    map: ?sg.View,
    map_strength: f32,

    pub fn of(e: *const envm.Environment, loaded: *Assets) Params {
        var w = [levels]f32{ e.glow_level_1, e.glow_level_2, e.glow_level_3, e.glow_level_4, e.glow_level_5, e.glow_level_6, e.glow_level_7 };
        for (&w) |*x| x.* = @max(x.*, 0);
        if (e.glow_normalized) {
            var sum: f32 = 0;
            for (w) |x| sum += x;
            if (sum > 0) for (&w) |*x| {
                x.* /= sum;
            };
        }
        return .{
            .weights = w,
            .intensity = e.glow_intensity,
            .strength = e.glow_strength,
            .mix = e.glow_mix,
            .bloom = e.glow_bloom,
            .blend = e.glow_blend_mode,
            .threshold = e.glow_hdr_threshold,
            .scale = e.glow_hdr_scale,
            .cap = e.glow_hdr_luminance_cap,
            .map = if (e.glow_map.len > 0 and e.glow_map_strength > 0.001) loaded.texture(e.glow_map).view else null,
            .map_strength = e.glow_map_strength,
        };
    }

    /// The last level that has a weight (0 based), or null when none has.
    pub fn lastLevel(p: Params) ?usize {
        var last: ?usize = null;
        for (p.weights, 0..) |w, i| if (w > 0.01) {
            last = i;
        };
        return last;
    }
};

pub const Run = struct {
    pass: *Pass,
    set: usize,
    /// The HDR scene (a texture), and the attachment of the image the stage writes.
    scene: sg.View,
    out: sg.View,
    w: i32,
    h: i32,
    p: Params,

    pub fn run(r: Run) void {
        const last = r.p.lastLevel() orelse {
            r.pass.copy(r.scene, r.out, r.w, r.h);
            return;
        };
        const s = r.pass.ensure(r.set, r.w, r.h);
        var src = r.scene;
        var src_w: f32 = @floatFromInt(r.w);
        var src_h: f32 = @floatFromInt(r.h);
        for (0..last + 1) |i| {
            const sz = levelSize(r.w, r.h, i);
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_dn_src] = src;
            bind.samplers[shd.SMP_dn_smp] = r.pass.smp_linear;
            drawPass(s.level[i].att, r.pass.pipe_down, bind, sz.w, sz.h);
            const dp = shd.GlowDownParams{ .texel = .{ 1.0 / src_w, 1.0 / src_h, if (i == 0) 1 else 0, r.p.cap }, .knee = .{ r.p.threshold, @max(r.p.scale, 1e-4), r.p.bloom, 0 } };
            sg.applyUniforms(shd.UB_glow_down_params, sg.asRange(&dp));
            sg.draw(0, 3, 1);
            sg.endPass();
            r.pass.blur(.{ .from = s.level[i].tex, .to = s.tmp[i], .sz = sz, .axis = .{ 1, 0 }, .first_v = false, .p = r.p });
            r.pass.blur(.{ .from = s.tmp[i].tex, .to = s.level[i], .sz = sz, .axis = .{ 0, 1 }, .first_v = i == 0, .p = r.p });
            src = s.level[i].tex;
            src_w = @floatFromInt(sz.w);
            src_h = @floatFromInt(sz.h);
        }
        r.pass.apply(r, s, @floatFromInt(@backingInt(r.p.blend)));
    }
};

const undefined_params: Params = .{
    .weights = @splat(0),
    .intensity = 0,
    .strength = 1,
    .mix = 0,
    .bloom = 0,
    .blend = .screen,
    .threshold = 1,
    .scale = 2,
    .cap = 12,
    .map = null,
    .map_strength = 0,
};

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_down: sg.Pipeline = .{},
    pipe_blur: sg.Pipeline = .{},
    pipe_apply: sg.Pipeline = .{},
    smp_linear: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},

    /// Makes the pipelines and the sampler; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.smp_linear.id == 0) {
            self.smp_linear = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
            self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        }
        if (self.pipe_down.id != 0) return;
        self.pipe_down = fullscreen(gx, "glow_down", shd.glowDownShaderDesc);
        self.pipe_blur = fullscreen(gx, "glow_blur", shd.glowBlurShaderDesc);
        self.pipe_apply = fullscreen(gx, "glow_apply", shd.glowApplyShaderDesc);
    }

    fn ensure(self: *Pass, set: usize, w: i32, h: i32) *Set {
        const s = &self.sets[set];
        if (s.w != w or s.h != h or s.level[0].img.id == 0) {
            s.destroy();
            s.w = w;
            s.h = h;
            for (0..levels) |i| {
                const sz = levelSize(w, h, i);
                s.level[i] = Img.make(sz.w, sz.h);
                s.tmp[i] = Img.make(sz.w, sz.h);
            }
        }
        return s;
    }

    fn blur(self: *Pass, o: struct { from: sg.View, to: Img, sz: m.Size, axis: [2]f32, first_v: bool, p: Params }) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_bl_src] = o.from;
        bind.samplers[shd.SMP_bl_smp] = self.smp_linear;
        drawPass(o.to.att, self.pipe_blur, bind, o.sz.w, o.sz.h);
        const bp = shd.GlowBlurParams{
            .dir = .{ o.axis[0] / @as(f32, @floatFromInt(o.sz.w)), o.axis[1] / @as(f32, @floatFromInt(o.sz.h)), if (o.first_v) 1 else 0, o.p.strength },
            .first = .{ 0, 0, 0, o.p.cap },
        };
        sg.applyUniforms(shd.UB_glow_blur_params, sg.asRange(&bp));
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    fn apply(self: *Pass, r: Run, s: ?*const Set, mode: f32) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_ap_scene] = r.scene;
        const fallback: sg.View = if (s) |ss| ss.level[0].tex else r.scene;
        const names = [levels]usize{ shd.VIEW_ap_g1, shd.VIEW_ap_g2, shd.VIEW_ap_g3, shd.VIEW_ap_g4, shd.VIEW_ap_g5, shd.VIEW_ap_g6, shd.VIEW_ap_g7 };
        const last = r.p.lastLevel() orelse 0;
        for (names, 0..) |slot, i| bind.views[slot] = if (s != null and i <= last) s.?.level[i].tex else fallback;
        bind.views[shd.VIEW_ap_map] = r.p.map orelse fallback;
        bind.samplers[shd.SMP_ap_smp] = self.smp_linear;
        bind.samplers[shd.SMP_ap_fetch] = self.smp_fetch;
        drawPass(r.out, self.pipe_apply, bind, r.w, r.h);
        const k: f32 = if (r.p.blend == .mix) r.p.mix else r.p.intensity;
        var ap = std.mem.zeroes(shd.GlowApplyParams);
        for (0..4) |i| ap.w0[i] = if (i <= last) r.p.weights[i] * k else 0;
        for (0..3) |i| ap.w1[i] = if (i + 4 <= last) r.p.weights[i + 4] * k else 0;
        ap.w1[3] = mode;
        ap.misc = .{ if (r.p.map != null) r.p.map_strength else 0, if (sg.queryFeatures().origin_top_left) 0 else 1, r.p.mix, 0 };
        sg.applyUniforms(shd.UB_glow_apply_params, sg.asRange(&ap));
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    /// The scene as it is: what the stage writes while it is off.
    pub fn copy(self: *Pass, scene: sg.View, out: sg.View, w: i32, h: i32) void {
        self.apply(.{ .pass = self, .set = 0, .scene = scene, .out = out, .w = w, .h = h, .p = undefined_params }, null, -1);
    }

    pub fn invalidatePipelines(self: *Pass) void {
        for ([_]*sg.Pipeline{ &self.pipe_down, &self.pipe_blur, &self.pipe_apply }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }
};
