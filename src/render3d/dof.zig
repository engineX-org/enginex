//! Depth of field, the `dof` stage (`render.zig` calls `run` or `copy` for it, after the temporal pass or FSR2 and
//! before the glow and the tonemap).
//!
//! The blur of a pixel comes from its distance to the camera (the stage reads a single-sample depth): beyond the
//! far distance it grows, over the far transition, to the largest blur, in front of the near distance the same over
//! the near transition (a negative transition asks for the physical blur of a lens, which has no end). The radius
//! rides in the alpha channel of a copy of the picture while the samples are gathered: a sample counts for a pixel
//! only as far as the smaller of the two radii reaches, so something sharp neither spreads over what is blurred
//! behind it nor takes its colour in.
//!
//! The bokeh is a box (two passes, along x and then along y), a hexagon (a vertical pass, then two diagonal
//! passes of which the smaller colour is kept) or a circle (a spiral of samples in one pass). The quality is the
//! number of samples (6, 12, 12 and 24 along a line; the spacing of the spiral) and, for the two lowest and the
//! circle, a blur at half the size of the picture, mixed with the sharp picture by the radius.
//!
//! It runs after the temporal pass and FSR2: the blur would not survive the history of either (the radius changes
//! with the focus, and a blurred pixel that is reprojected is blurred again), the depth the radius comes from is
//! the one of the render size and the colour the one of the window, and the sharpening of FSR2 would sharpen the
//! bokeh. It runs before the glow, so that the bright points of the bokeh bloom.
//!
//! Everything runs in fragment shaders. Memory is 8 bytes per pixel for the picture with
//! its radius, and for the box and the hexagon at full size another 8, otherwise 2 * 8 / 4 for the half size images.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const cam3d = @import("../camera3d.zig");
const gfx = @import("../gfx.zig");

const shd = @import("shd_dof");

/// Samples on each side of the centre, per quality, for the box and the hexagon.
const line_steps = [4]f32{ 6, 12, 12, 24 };
/// The spacing of the spiral of the circle, per quality (pixels of the picture).
const circle_scale = [4]f32{ 8, 4, 1, 0.5 };
/// The widest blur the physical radius is taken to, pixels.
const physical_cap: f32 = 32;
/// Colours the blur takes are compressed by their luma against this: a small, very bright pixel does not flicker as the
/// samples step over it. 0 leaves them as they are.
pub const luminance_cap: f32 = 0;

const Img = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},
    w: i32 = 0,
    h: i32 = 0,

    fn make(w: i32, h: i32) Img {
        const img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = .RGBA16F });
        return .{ .img = img, .att = sg.makeView(.{ .color_attachment = .{ .image = img } }), .tex = sg.makeView(.{ .texture = .{ .image = img } }), .w = w, .h = h };
    }

    fn destroy(i: *Img) void {
        if (i.img.id == 0) return;
        sg.destroyView(i.tex);
        sg.destroyView(i.att);
        sg.destroyImage(i.img);
        i.* = .{};
    }

    /// Makes the image when it is not there at this size.
    fn want(i: *Img, w: i32, h: i32) void {
        if (i.img.id != 0 and i.w == w and i.h == h) return;
        i.destroy();
        i.* = make(w, h);
    }
};

/// What a view keeps: the picture with its radius, and the images of the passes.
const Set = struct {
    base: Img = .{},
    /// The full size image between the two passes of a box or hexagon blur at full size.
    full: Img = .{},
    half_a: Img = .{},
    half_b: Img = .{},

    fn destroy(s: *Set) void {
        s.base.destroy();
        s.full.destroy();
        s.half_a.destroy();
        s.half_b.destroy();
    }
};

fn fullscreen(gx: *gfx.Gfx, name: []const u8, comptime f: fn (sg.Backend) sg.ShaderDesc) sg.Pipeline {
    var d: sg.PipelineDesc = .{ .shader = gx.programShader(name, f), .color_count = 1 };
    d.colors[0].pixel_format = .RGBA16F;
    d.depth.pixel_format = .NONE;
    return sg.makePipeline(d);
}

fn begin(att: sg.View, pipe: sg.Pipeline, bind: sg.Bindings, w: i32, h: i32) void {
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

/// The camera of a frame and its depth of field.
pub const Params = struct {
    dof: cam3d.Dof,
    near: f32,
    far: f32,
    ortho: bool,
};

pub const Run = struct {
    pass: *Pass,
    set: usize,
    /// The HDR scene (a texture), the single-sample depth of the render size, and the attachment of the image the
    /// stage writes.
    scene: sg.View,
    depth: sg.View,
    out: sg.View,
    w: i32,
    h: i32,
    depth_w: i32,
    depth_h: i32,
    p: Params,

    pub fn run(r: Run) void {
        const d = r.p.dof;
        const s = &r.pass.sets[r.set];
        s.base.want(r.w, r.h);

        var cp = std.mem.zeroes(shd.DofCocParams);
        cp.cam = .{ r.p.near, r.p.far, if (r.p.ortho) 1 else 0, 0 };
        cp.far_ = sideUniform(.{ .s = d.far, .far = true });
        cp.near_ = sideUniform(.{ .s = d.near, .far = false });
        cp.misc = .{ @floatFromInt(r.depth_w), @floatFromInt(r.depth_h), 0, 0 };
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_co_scene] = r.scene;
        bind.views[shd.VIEW_co_depth] = r.depth;
        bind.samplers[shd.SMP_co_fetch] = r.pass.smp_fetch;
        begin(s.base.att, r.pass.pipe_coc, bind, r.w, r.h);
        sg.applyUniforms(shd.UB_dof_coc_params, sg.asRange(&cp));
        sg.draw(0, 3, 1);
        sg.endPass();

        const q: usize = @backingInt(d.quality);
        const blur = gatherSize(d);
        const circle = d.shape == .circle;
        const half = circle or d.quality == .very_low or d.quality == .low;
        if (!half) {
            s.full.want(r.w, r.h);
            const steps = line_steps[q];
            const dirs = if (d.shape == .box) [4]f32{ 1, 0, 0, 0 } else [4]f32{ 0, 1, 0, 0 };
            r.pass.linePass(.{ .src = s.base.tex, .dst = s.full, .w = r.w, .h = r.h, .steps = steps, .blur = blur, .dirs = dirs, .ratio = 1, .last = false, .first = true });
            const dir2 = if (d.shape == .box) [4]f32{ 0, 1, 0, 0 } else blk: {
                const a = dirOf(1, 0.577350269189626);
                const b = dirOf(-1, 0.577350269189626);
                break :blk [4]f32{ a[0], a[1], b[0], b[1] };
            };
            r.pass.linePass(.{ .src = s.full.tex, .dst = .{ .att = r.out, .w = r.w, .h = r.h }, .w = r.w, .h = r.h, .steps = steps, .blur = blur, .dirs = dir2, .ratio = 1, .last = true, .first = false });
            return;
        }
        const hw = halfOf(r.w);
        const hh = halfOf(r.h);
        s.half_a.want(hw, hh);
        if (circle) {
            var bc = sg.Bindings{};
            bc.views[shd.VIEW_ci_src] = s.base.tex;
            bc.samplers[shd.SMP_ci_smp] = r.pass.smp_linear;
            begin(s.half_a.att, r.pass.pipe_circle, bc, hw, hh);
            const cc = shd.DofCircleParams{
                .texel = .{ 1.0 / @as(f32, @floatFromInt(hw)), 1.0 / @as(f32, @floatFromInt(hh)), blur, circle_scale[q] },
                .mode = .{ 0, luminance_cap, 0, 0 },
            };
            sg.applyUniforms(shd.UB_dof_circle_params, sg.asRange(&cc));
            sg.draw(0, 3, 1);
            sg.endPass();
            r.mixOut(s.base.tex, s.half_a.tex, hw, hh);
            return;
        }
        s.half_b.want(hw, hh);
        const steps = line_steps[q];
        const dirs = if (d.shape == .box) [4]f32{ 1, 0, 0, 0 } else [4]f32{ 0, 1, 0, 0 };
        r.pass.linePass(.{ .src = s.base.tex, .dst = s.half_a, .w = hw, .h = hh, .steps = steps, .blur = blur * 0.5, .dirs = dirs, .ratio = 0.5, .last = false, .first = true });
        const dir2 = if (d.shape == .box) [4]f32{ 0, 1, 0, 0 } else blk: {
            const a = dirOf(1, 0.577350269189626);
            const b = dirOf(-1, 0.577350269189626);
            break :blk [4]f32{ a[0], a[1], b[0], b[1] };
        };
        r.pass.linePass(.{ .src = s.half_a.tex, .dst = s.half_b, .w = hw, .h = hh, .steps = steps, .blur = blur * 0.5, .dirs = dir2, .ratio = 0.5, .last = false, .first = false });
        r.mixOut(s.base.tex, s.half_b.tex, hw, hh);
    }

    fn mixOut(r: Run, base: sg.View, bokeh: sg.View, hw: i32, hh: i32) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_ou_base] = base;
        bind.views[shd.VIEW_ou_bokeh] = bokeh;
        bind.samplers[shd.SMP_ou_fetch] = r.pass.smp_fetch;
        begin(r.out, r.pass.pipe_out, bind, r.w, r.h);
        const op = shd.DofOutParams{
            .size = .{ @floatFromInt(r.w), @floatFromInt(r.h), @floatFromInt(hw), @floatFromInt(hh) },
            .misc = .{ luminance_cap, 0, 0, 0 },
        };
        sg.applyUniforms(shd.UB_dof_out_params, sg.asRange(&op));
        sg.draw(0, 3, 1);
        sg.endPass();
    }
};

/// Whether the settings ask for any blur.
pub fn active(p: Params) bool {
    return p.dof.active();
}

fn halfOf(n: i32) i32 {
    return @max((n + 1) >> 1, 1);
}

fn sideUniform(o: struct { s: cam3d.DofSide, far: bool }) [4]f32 {
    if (!o.s.on or o.s.size <= 0.001) return .{ 0, 0, 0, 0 };
    const physical: f32 = if (o.s.transition < 0) 1 else 0;
    if (o.far) return .{ o.s.distance, o.s.distance + @max(o.s.transition, 1e-3), o.s.size, physical };
    return .{ o.s.distance, o.s.distance - @max(o.s.transition, 1e-3), o.s.size, physical };
}

/// The blur of the sides that are on, for the reach of the passes: the physical blur of every side that is on
/// has no end, so it is cut at `physical_cap`.
fn gatherSize(d: cam3d.Dof) f32 {
    var size: f32 = 0;
    var all_physical = true;
    for ([_]cam3d.DofSide{ d.far, d.near }) |s| {
        if (!s.on or s.size <= 0.001) continue;
        size = @max(size, s.size);
        if (s.transition >= 0) all_physical = false;
    }
    return if (all_physical) @min(size, physical_cap) else size;
}

fn dirOf(x: f32, y: f32) [2]f32 {
    const l = @sqrt(x * x + y * y);
    return .{ x / l, y / l };
}

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_copy: sg.Pipeline = .{},
    pipe_coc: sg.Pipeline = .{},
    pipe_line: sg.Pipeline = .{},
    pipe_circle: sg.Pipeline = .{},
    pipe_out: sg.Pipeline = .{},
    smp_linear: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},

    /// Makes the pipelines and the samplers; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.smp_linear.id == 0) {
            self.smp_linear = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
            self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        }
        if (self.pipe_copy.id != 0) return;
        self.pipe_copy = fullscreen(gx, "dof_copy", shd.dofCopyShaderDesc);
        self.pipe_coc = fullscreen(gx, "dof_coc", shd.dofCocShaderDesc);
        self.pipe_line = fullscreen(gx, "dof_line", shd.dofLineShaderDesc);
        self.pipe_circle = fullscreen(gx, "dof_circle", shd.dofCircleShaderDesc);
        self.pipe_out = fullscreen(gx, "dof_out", shd.dofOutShaderDesc);
    }

    fn linePass(self: *Pass, o: struct { src: sg.View, dst: Img, w: i32, h: i32, steps: f32, blur: f32, dirs: [4]f32, ratio: f32, last: bool, first: bool }) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_ln_src] = o.src;
        bind.samplers[shd.SMP_ln_smp] = self.smp_linear;
        begin(o.dst.att, self.pipe_line, bind, o.w, o.h);
        const lp = shd.DofLineParams{
            .texel = .{ 1.0 / @as(f32, @floatFromInt(o.w)), 1.0 / @as(f32, @floatFromInt(o.h)), o.steps, o.blur },
            .dir = o.dirs,
            .mode = .{ o.ratio, if (o.last) 1 else 0, luminance_cap, if (o.first) 1 else 0 },
        };
        sg.applyUniforms(shd.UB_dof_line_params, sg.asRange(&lp));
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    /// The scene as it is: what the stage writes while it is off.
    pub fn copy(self: *Pass, scene: sg.View, out: sg.View, w: i32, h: i32) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_cp_scene] = scene;
        bind.samplers[shd.SMP_cp_fetch] = self.smp_fetch;
        begin(out, self.pipe_copy, bind, w, h);
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    pub fn invalidatePipelines(self: *Pass) void {
        for ([_]*sg.Pipeline{ &self.pipe_copy, &self.pipe_coc, &self.pipe_line, &self.pipe_circle, &self.pipe_out }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }
};
