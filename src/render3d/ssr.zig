//! Screen space reflections, the half of the `ssr` stage that is not drawing meshes (`render.zig` draws
//! those into `beginGbuffer`'s images).
//!
//! The pixel's environment specular light is `prefiltered sky * w`, with `w` the weight `pbr.glsl`
//! multiplies it with. The stage keeps `w` and the pixel's normal and roughness in two images, marches
//! each glossy pixel's reflection ray through the depth of its own depth image, and writes
//! `scene + w * (reflection - confidence * prefiltered sky)`: where a ray hit, the reflection takes the
//! place of the environment's specular light, and where it did not (confidence 0) the scene is untouched.
//! Fresnel, roughness and occlusion stay the ones the lit passes used because `w` is theirs.
//!
//! The ray is marched in screen space, a stride of `ssr_max_steps`-th of its length on the screen, and
//! the segment where it crosses the depth is bisected. The colour of the hit comes from the lit scene or
//! one of four blurred copies of it (each half the size of the last, separate images), chosen by the
//! roughness and the length of the ray: a cone. Without a temporal pass the stride offset of a pixel is
//! fixed, so a still picture does not flicker; with one it changes every frame and the pass averages it.
//!
//! The hit or miss of the march follows the pixel grid of an unantialiased depth buffer, so the trace is
//! filtered along x and then y over the surface the pixel is on (weighted by the distance from its tangent
//! plane and the angle between normals) before the composite.
//!
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const gfx = @import("../gfx.zig");
const probe = @import("probe.zig");

const shd = @import("shd_ssr");

/// The lit scene and its blurred copies: level 0 is the scene.
pub const levels = 5;

const Img = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},

    fn color(w: i32, h: i32, fmt: sg.PixelFormat) Img {
        const img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = fmt });
        return .{ .img = img, .att = sg.makeView(.{ .color_attachment = .{ .image = img } }), .tex = sg.makeView(.{ .texture = .{ .image = img } }) };
    }

    fn depth(w: i32, h: i32) Img {
        const img = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = w, .height = h, .pixel_format = .DEPTH });
        return .{ .img = img, .att = sg.makeView(.{ .depth_stencil_attachment = .{ .image = img } }), .tex = sg.makeView(.{ .texture = .{ .image = img } }) };
    }

    fn destroy(i: *Img) void {
        if (i.img.id == 0) return;
        sg.destroyView(i.tex);
        sg.destroyView(i.att);
        sg.destroyImage(i.img);
        i.* = .{};
    }
};

/// What a view keeps: images sized for its scene.
const Set = struct {
    w: i32 = 0,
    h: i32 = 0,
    half: bool = false,
    /// World normal (octahedral, xy), roughness, 1 where a mesh drew.
    nr: Img = .{},
    /// The weight of the environment's specular light, 1 where a mesh drew.
    wt: Img = .{},
    depth: Img = .{},
    blur: [levels - 1]Img = @splat(.{}),
    trace: Img = .{},
    /// The trace filtered over the surface the pixel is on, at the size of the scene: along x, then along y.
    resolved: Img = .{},
    resolved2: Img = .{},

    fn destroy(s: *Set) void {
        s.nr.destroy();
        s.wt.destroy();
        s.depth.destroy();
        for (&s.blur) |*b| b.destroy();
        s.trace.destroy();
        s.resolved.destroy();
        s.resolved2.destroy();
        s.* = .{};
    }
};

fn fullscreen(gx: *gfx.Gfx, name: []const u8, comptime f: fn (sg.Backend) sg.ShaderDesc) sg.Pipeline {
    var d: sg.PipelineDesc = .{ .shader = gx.programShader(name, f), .color_count = 1 };
    d.colors[0].pixel_format = .RGBA16F;
    d.depth.pixel_format = .NONE;
    return sg.makePipeline(d);
}

/// The radius in pixels of the filter over the trace at roughness 0, and what each unit of roughness squared adds.
const filter_radius: f32 = 3;
const filter_radius_rough: f32 = 80;

pub const Run = struct {
    set: usize,
    /// The lit scene (a texture), and the attachment of the image the stage writes.
    scene: sg.View,
    out: sg.View,
    /// P00, P11, P20 and P21 of the projection the scene was drawn with (the jitter is in them).
    proj: [4]f32,
    near: f32,
    far: f32,
    /// The three rows of the rotation of the view matrix.
    rot: [3][4]f32,
    steps: f32,
    tolerance: f32,
    fade_in: f32,
    fade_out: f32,
    roughness_cutoff: f32,
    /// 0 without a temporal pass, else the frame number: moves the stride offset of each pixel.
    noise_phase: f32,
    /// The environment's reflection scale and the top mip of its map.
    env_scale: f32,
    env_top_mip: f32,
    env_view: sg.View,
    env_smp: sg.Sampler,
    cam_pos: [3]f32,
    probes: u32,
    probe_row: u32,
    light_view: sg.View,
    probe_view: sg.View,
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

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_down: sg.Pipeline = .{},
    pipe_trace: sg.Pipeline = .{},
    pipe_resolve: sg.Pipeline = .{},
    pipe_comp: sg.Pipeline = .{},
    pipe_copy: sg.Pipeline = .{},
    smp_linear: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},

    /// Makes the pipelines and samplers; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.smp_linear.id == 0) {
            self.smp_linear = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
            self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        }
        if (self.pipe_down.id != 0) return;
        self.pipe_down = fullscreen(gx, "ssr_down", shd.ssrDownShaderDesc);
        self.pipe_trace = fullscreen(gx, "ssr_trace", shd.ssrTraceShaderDesc);
        self.pipe_resolve = fullscreen(gx, "ssr_resolve", shd.ssrResolveShaderDesc);
        self.pipe_comp = fullscreen(gx, "ssr_comp", shd.ssrCompShaderDesc);
        self.pipe_copy = fullscreen(gx, "ssr_copy", shd.ssrCopyShaderDesc);
    }

    /// The two images the mesh pass of the stage draws into, and its depth. Makes (or remakes) the images
    /// of view `set` for a scene of `w` x `h`.
    pub fn beginGbuffer(self: *Pass, set: usize, w: i32, h: i32, half: bool) void {
        const s = &self.sets[set];
        if (s.w != w or s.h != h or s.half != half or s.nr.img.id == 0) {
            s.destroy();
            s.w = w;
            s.h = h;
            s.half = half;
            s.nr = Img.color(w, h, .RGBA16F);
            s.wt = Img.color(w, h, .RGBA16F);
            s.depth = Img.depth(w, h);
            for (&s.blur, 1..) |*b, i| b.* = Img.color(@max(w >> @intCast(i), 1), @max(h >> @intCast(i), 1), .RGBA16F);
            s.trace = if (half) Img.color(@max((w + 1) >> 1, 1), @max((h + 1) >> 1, 1), .RGBA16F) else Img.color(w, h, .RGBA16F);
            s.resolved = Img.color(w, h, .RGBA16F);
            s.resolved2 = Img.color(w, h, .RGBA16F);
        }
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 0 } };
        pa.colors[1] = pa.colors[0];
        pa.depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 };
        var at = sg.Attachments{};
        at.colors[0] = s.nr.att;
        at.colors[1] = s.wt.att;
        at.depth_stencil = s.depth.att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyViewport(0, 0, w, h, sg.queryFeatures().origin_top_left);
    }

    /// After the mesh pass: the blurred copies of the scene, the trace and the composite into `r.out`.
    pub fn finish(self: *Pass, r: Run) void {
        const s = &self.sets[r.set];
        sg.endPass();
        const w: f32 = @floatFromInt(s.w);
        const h: f32 = @floatFromInt(s.h);

        var src = r.scene;
        var src_w = w;
        var src_h = h;
        for (&s.blur) |*b| {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_dn_src] = src;
            bind.samplers[shd.SMP_dn_smp] = self.smp_linear;
            drawPass(b.att, self.pipe_down, bind);
            const dp = shd.SsrDownParams{ .texel = .{ 1.0 / src_w, 1.0 / src_h, 0, 0 } };
            sg.applyUniforms(shd.UB_ssr_down_params, sg.asRange(&dp));
            sg.draw(0, 3, 1);
            sg.endPass();
            src = b.tex;
            src_w = @max(@floor(src_w / 2), 1);
            src_h = @max(@floor(src_h / 2), 1);
        }

        var tp = std.mem.zeroes(shd.SsrTraceParams);
        tp.proj = r.proj;
        tp.cam = .{ r.near, r.far, if (sg.queryFeatures().origin_top_left) 0 else 1, r.noise_phase };
        tp.rot0 = r.rot[0];
        tp.rot1 = r.rot[1];
        tp.rot2 = r.rot[2];
        tp.size = .{ w, h, 1.0 / w, 1.0 / h };
        tp.p0 = .{ r.steps, r.tolerance, r.fade_in, r.fade_out };
        tp.p1 = .{ r.roughness_cutoff, 0, 0, 0 };
        {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_tr_nr] = s.nr.tex;
            bind.views[shd.VIEW_tr_w] = s.wt.tex;
            bind.views[shd.VIEW_tr_depth] = s.depth.tex;
            bind.views[shd.VIEW_tr_c0] = r.scene;
            bind.views[shd.VIEW_tr_c1] = s.blur[0].tex;
            bind.views[shd.VIEW_tr_c2] = s.blur[1].tex;
            bind.views[shd.VIEW_tr_c3] = s.blur[2].tex;
            bind.views[shd.VIEW_tr_c4] = s.blur[3].tex;
            bind.samplers[shd.SMP_tr_fetch] = self.smp_fetch;
            bind.samplers[shd.SMP_tr_lin] = self.smp_linear;
            drawPass(s.trace.att, self.pipe_trace, bind);
            sg.applyUniforms(shd.UB_ssr_trace_params, sg.asRange(&tp));
            sg.draw(0, 3, 1);
            sg.endPass();
        }

        {
            var rp = std.mem.zeroes(shd.SsrResolveParams);
            rp.proj = r.proj;
            rp.cam = tp.cam;
            rp.rot0 = r.rot[0];
            rp.rot1 = r.rot[1];
            rp.rot2 = r.rot[2];
            rp.size = tp.size;
            rp.k = .{ r.roughness_cutoff, filter_radius, filter_radius_rough, 0 };
            const passes = [2]struct { src: sg.View, dst: Img, dir: [4]f32 }{
                .{ .src = s.trace.tex, .dst = s.resolved, .dir = .{ 1, 0, 0, 0 } },
                .{ .src = s.resolved.tex, .dst = s.resolved2, .dir = .{ 0, 1, 0, 0 } },
            };
            for (passes) |p| {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_rs_trace] = p.src;
                bind.views[shd.VIEW_rs_nr] = s.nr.tex;
                bind.views[shd.VIEW_rs_depth] = s.depth.tex;
                bind.samplers[shd.SMP_rs_fetch] = self.smp_fetch;
                bind.samplers[shd.SMP_rs_lin] = self.smp_linear;
                rp.dir = p.dir;
                drawPass(p.dst.att, self.pipe_resolve, bind);
                sg.applyUniforms(shd.UB_ssr_resolve_params, sg.asRange(&rp));
                sg.draw(0, 3, 1);
                sg.endPass();
            }
        }

        {
            var cp = std.mem.zeroes(shd.SsrCompParams);
            cp.rot0 = r.rot[0];
            cp.rot1 = r.rot[1];
            cp.rot2 = r.rot[2];
            cp.proj = r.proj;
            cp.cam = tp.cam;
            cp.size = tp.size;
            cp.env = .{ r.env_scale, r.env_top_mip, 0, 0 };
            cp.cam_pos = .{ r.cam_pos[0], r.cam_pos[1], r.cam_pos[2], 0 };
            cp.probe = .{ @floatFromInt(r.probes), @floatFromInt(r.probe_row), probe.texels_per_probe, 0 };
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_cm_scene] = r.scene;
            bind.views[shd.VIEW_cm_nr] = s.nr.tex;
            bind.views[shd.VIEW_cm_w] = s.wt.tex;
            bind.views[shd.VIEW_cm_depth] = s.depth.tex;
            bind.views[shd.VIEW_cm_trace] = s.resolved2.tex;
            bind.views[shd.VIEW_cm_env] = r.env_view;
            bind.views[shd.VIEW_cm_light] = r.light_view;
            bind.views[shd.VIEW_cm_probe] = r.probe_view;
            bind.samplers[shd.SMP_cm_fetch] = self.smp_fetch;
            bind.samplers[shd.SMP_cm_lin] = self.smp_linear;
            bind.samplers[shd.SMP_cm_env_smp] = r.env_smp;
            drawPass(r.out, self.pipe_comp, bind);
            sg.applyUniforms(shd.UB_ssr_comp_params, sg.asRange(&cp));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
    }

    /// The scene as it is: what the stage writes while it is off.
    pub fn copy(self: *Pass, scene: sg.View, out: sg.View) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_cp_src] = scene;
        bind.samplers[shd.SMP_cp_smp] = self.smp_fetch;
        drawPass(out, self.pipe_copy, bind);
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    pub fn invalidatePipelines(self: *Pass) void {
        for ([_]*sg.Pipeline{ &self.pipe_down, &self.pipe_trace, &self.pipe_resolve, &self.pipe_comp, &self.pipe_copy }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }
};
