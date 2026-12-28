//! Exposure and auto exposure, the `exposure` stage (`render.zig` calls `run` or `copy` for it, after the temporal pass
//! and before the glow stage and the tonemap).
//!
//! The stage multiplies the HDR scene by the exposure of the camera (`Camera3D.exposure`): its `multiplier`, and with
//! `auto` a factor that follows how bright the image is. It reads the scene as it is, before any exposure of its own,
//! so the measure does not depend on the factor it sets (there is no loop to ring), and the temporal pass before it
//! keeps a history that the exposure never changes. The glow and the tonemap after it see the exposed image, so the
//! glow threshold applies to what the camera exposes. The exposure of the tonemap material comes on top of it.
//!
//! The brightness of a frame is the mean over all pixels of the largest colour channel. It is measured in a chain of
//! passes, each reading 4 x 4 texels of the level above and writing one, in fragment shaders; every level is an image of its own, as Vulkan wants a mip chain that is read and
//! written to be. The chain ends in one texel, which is kept between the lowest and the highest brightness the camera
//! allows (its sensitivities). The state, one `rgba32f` texel, moves toward it by `1 - exp(-speed * dt)` of the way
//! each frame, `dt` the time of the frame, measured in stops (the log of the brightness) so that a jump of 16 x
//! changes the picture as much in each frame as one of 2 x, and the scene is multiplied by `scale / state`. A frame that cuts (the
//! first one, a camera cut, `resetHistory`, a resize, the stage coming back after it was off) takes the target at once.
//!
//! Memory is 16 bytes per texel of a chain that is a sixteenth of the image and a bit more, and two texels of state.
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const cam3d = @import("../camera3d.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");

const shd = @import("shd_exposure");

/// Levels a chain can have: 4^12 texels along a side.
const max_levels = 12;

/// Brightness per unit of sensitivity (ISO 100 reads 0.125).
pub const sensitivity_to_luminance: f32 = 0.125 / 100.0;
/// Brightness never goes below this, so a black image does not ask for an exposure of infinity.
const floor_luminance: f32 = 1e-4;

/// A camera that moves farther than this in one frame, or turns more than `cut_angle` radians, cuts.
const cut_distance: f32 = 5;
const cut_angle: f32 = 0.9;

const Img = struct {
    img: sg.Image = .{},
    att: sg.View = .{},
    tex: sg.View = .{},

    fn make(w: i32, h: i32) Img {
        const img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = .RGBA32F });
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

/// What a view keeps: the chain of levels, the state, and what the last frame looked like.
const Set = struct {
    w: i32 = 0,
    h: i32 = 0,
    n_levels: usize = 0,
    level: [max_levels]Img = @splat(.{}),
    state: [2]Img = @splat(.{}),
    /// The state that holds the last result.
    cur: usize = 0,
    /// The state holds a result of the last frame, so the next one may move from it.
    have: bool = false,
    cuts: u32 = 0,
    epoch: u32 = 0,
    pos: [3]f32 = .{ 0, 0, 0 },
    rot: [4]f32 = .{ 0, 0, 0, 1 },

    fn destroy(s: *Set) void {
        for (&s.level) |*i| i.destroy();
        for (&s.state) |*i| i.destroy();
        s.* = .{};
    }
};

fn fullscreen(gx: *gfx.Gfx, name: []const u8, comptime f: fn (sg.Backend) sg.ShaderDesc, format: sg.PixelFormat) sg.Pipeline {
    var d: sg.PipelineDesc = .{ .shader = gx.programShader(name, f), .color_count = 1 };
    d.colors[0].pixel_format = format;
    d.depth.pixel_format = .NONE;
    return sg.makePipeline(d);
}

fn levelSize(size: m.Size) m.Size {
    return .{ .w = @divTrunc(size.w + 3, 4), .h = @divTrunc(size.h + 3, 4) };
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

/// The settings of a frame, from the camera.
pub const Params = struct {
    multiplier: f32,
    auto: bool,
    speed: f32,
    scale: f32,
    /// The lowest and the highest brightness the image is taken to have.
    min_luminance: f32,
    max_luminance: f32,

    pub fn of(e: cam3d.Exposure) Params {
        const lo = @max(e.min_sensitivity * sensitivity_to_luminance, floor_luminance);
        return .{
            .multiplier = @max(e.multiplier, 0),
            .auto = e.auto,
            .speed = @max(e.speed, 0),
            .scale = @max(e.scale, 1e-4),
            .min_luminance = lo,
            .max_luminance = @max(e.max_sensitivity * sensitivity_to_luminance, lo),
        };
    }

    /// Whether the stage changes the picture.
    pub fn active(p: Params) bool {
        return p.auto or p.multiplier != 1;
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
    /// Seconds since the last frame.
    dt: f32,
    /// The camera cuts counter, the renderer's request counter for dropping all history, and the view.
    cuts: u32,
    epoch: u32,
    pos: [3]f32,
    rot: [4]f32,

    pub fn run(r: Run) void {
        if (r.p.auto and !r.pass.measure_ok and !r.pass.warned) {
            r.pass.warned = true;
            log.warn("gfx: warning: auto exposure needs rgba32f render targets, which this device does not have: only the camera's exposure multiplier applies\n", .{});
        }
        if (!r.p.auto or !r.pass.measure_ok) {
            r.pass.idle(r.set);
            r.pass.apply(r, r.scene, r.p.multiplier, 0);
            return;
        }
        const s = r.pass.ensure(r.set, r.w, r.h);

        var reset = !s.have or s.cuts != r.cuts or s.epoch != r.epoch;
        if (!reset) {
            const dx = r.pos[0] - s.pos[0];
            const dy = r.pos[1] - s.pos[1];
            const dz = r.pos[2] - s.pos[2];
            const dot = r.rot[0] * s.rot[0] + r.rot[1] * s.rot[1] + r.rot[2] * s.rot[2] + r.rot[3] * s.rot[3];
            const angle = 2 * std.math.acos(std.math.clamp(@abs(dot), 0, 1));
            if (@sqrt(dx * dx + dy * dy + dz * dz) > cut_distance or angle > cut_angle) reset = true;
        }
        s.cuts = r.cuts;
        s.epoch = r.epoch;
        s.pos = r.pos;
        s.rot = r.rot;

        var src = r.scene;
        var src_size: m.Size = .{ .w = r.w, .h = r.h };
        for (0..s.n_levels) |i| {
            const sz = levelSize(src_size);
            r.pass.reduce(.{ .from = src, .to = s.level[i], .size = sz, .src_size = src_size, .scene = i == 0 });
            src = s.level[i].tex;
            src_size = sz;
        }

        const next = 1 - s.cur;
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_ad_target] = src;
        bind.views[shd.VIEW_ad_prev] = s.state[s.cur].tex;
        bind.samplers[shd.SMP_ad_fetch] = r.pass.smp_fetch;
        drawPass(s.state[next].att, r.pass.pipe_adapt, bind, 1, 1);
        const share = 1 - @exp(-r.p.speed * std.math.clamp(r.dt, 0, 1));
        const ap = shd.ExpAdaptParams{ .limits = .{ r.p.min_luminance, r.p.max_luminance, share, if (reset) 1 else 0 } };
        sg.applyUniforms(shd.UB_exp_adapt_params, sg.asRange(&ap));
        sg.draw(0, 3, 1);
        sg.endPass();
        s.cur = next;
        s.have = true;

        r.pass.apply(r, s.state[s.cur].tex, r.p.multiplier, r.p.scale);
    }
};

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_reduce: sg.Pipeline = .{},
    pipe_adapt: sg.Pipeline = .{},
    pipe_apply: sg.Pipeline = .{},
    smp_fetch: sg.Sampler = .{},
    /// The device can render to `rgba32f`, which the measure needs; without it auto exposure is off (the camera's
    /// multiplier still works) and the first frame that asks says so.
    measure_ok: bool = true,
    warned: bool = false,

    /// Makes the pipelines and the sampler; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.smp_fetch.id == 0) {
            self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        }
        if (self.pipe_reduce.id != 0) return;
        self.measure_ok = sg.queryPixelformat(.RGBA32F).render;
        self.pipe_reduce = fullscreen(gx, "exp_reduce", shd.expReduceShaderDesc, .RGBA32F);
        self.pipe_adapt = fullscreen(gx, "exp_adapt", shd.expAdaptShaderDesc, .RGBA32F);
        self.pipe_apply = fullscreen(gx, "exp_apply", shd.expApplyShaderDesc, .RGBA16F);
    }

    fn ensure(self: *Pass, set: usize, w: i32, h: i32) *Set {
        const s = &self.sets[set];
        if (s.w == w and s.h == h and s.state[0].img.id != 0) return s;
        s.destroy();
        s.w = w;
        s.h = h;
        var size: m.Size = .{ .w = w, .h = h };
        while (s.n_levels < max_levels) {
            size = levelSize(size);
            s.level[s.n_levels] = Img.make(size.w, size.h);
            s.n_levels += 1;
            if (size.w == 1 and size.h == 1) break;
        }
        for (&s.state) |*st| {
            st.* = Img.make(1, 1);
            var pa = sg.PassAction{};
            pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 1, .g = 0, .b = 0, .a = 1 } };
            var at = sg.Attachments{};
            at.colors[0] = st.att;
            sg.beginPass(.{ .action = pa, .attachments = at });
            sg.endPass();
        }
        return s;
    }

    fn reduce(self: *Pass, o: struct { from: sg.View, to: Img, size: m.Size, src_size: m.Size, scene: bool }) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_rd_src] = o.from;
        bind.samplers[shd.SMP_rd_fetch] = self.smp_fetch;
        drawPass(o.to.att, self.pipe_reduce, bind, o.size.w, o.size.h);
        const rp = shd.ExpReduceParams{ .src = .{ @floatFromInt(o.src_size.w), @floatFromInt(o.src_size.h), if (o.scene) 1 else 0, 0 } };
        sg.applyUniforms(shd.UB_exp_reduce_params, sg.asRange(&rp));
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    fn apply(self: *Pass, r: Run, state: sg.View, mult: f32, scale: f32) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_ap_scene] = r.scene;
        bind.views[shd.VIEW_ap_state] = state;
        bind.samplers[shd.SMP_ap_fetch] = self.smp_fetch;
        drawPass(r.out, self.pipe_apply, bind, r.w, r.h);
        const ap = shd.ExpApplyParams{ .k = .{ mult, scale, 0, 0 } };
        sg.applyUniforms(shd.UB_exp_apply_params, sg.asRange(&ap));
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    /// The stage is not measuring: the next measure starts from the target again.
    pub fn idle(self: *Pass, set: usize) void {
        self.sets[set].have = false;
    }

    /// The scene as it is: what the stage writes while it is off.
    pub fn copy(self: *Pass, o: struct { set: usize, scene: sg.View, out: sg.View, w: i32, h: i32 }) void {
        self.idle(o.set);
        self.apply(.{ .pass = self, .set = o.set, .scene = o.scene, .out = o.out, .w = o.w, .h = o.h, .p = undefined, .dt = 0, .cuts = 0, .epoch = 0, .pos = undefined, .rot = undefined }, o.scene, 1, 0);
    }

    pub fn invalidatePipelines(self: *Pass) void {
        for ([_]*sg.Pipeline{ &self.pipe_reduce, &self.pipe_adapt, &self.pipe_apply }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }
};
