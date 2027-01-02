//! The state of one emitter's particles on the device and the way a step is run on it.
//!
//! The three state images are storage images that `particles_sim.glsl` reads and writes, swapped every step.
//! The draw reads them as textures.
//!
//! Nothing here knows about 3D: a 2D emitter makes a `Sim` the same way and draws the textures its own way.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const gfx = @import("../gfx.zig");
const proc = @import("process.zig");

const shd = @import("shd_particles_sim");

/// The most particles one emitter takes: the dispatch of a step is one group per 64 of them.
pub const max_amount: u32 = 1 << 22;

/// Texels across the state images.
pub const state_width: u32 = 1024;

pub const Pipes = struct {
    step: sg.Pipeline = .{},
    clear: sg.Pipeline = .{},
    trail_record: sg.Pipeline = .{},
    trail_clear: sg.Pipeline = .{},
    fetch: sg.Sampler = .{},

    fn ensure(self: *Pipes, gx: *gfx.Gfx) void {
        if (self.fetch.id == 0) self.fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        if (self.step.id != 0) return;
        self.step = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("particles_step", shd.particlesStepShaderDesc) });
        self.clear = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("particles_clear", shd.particlesClearShaderDesc) });
    }

    pub fn invalidate(self: *Pipes) void {
        inline for (.{ &self.step, &self.clear, &self.trail_record, &self.trail_clear }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }
};

const Gpu = struct {
    img: [2][3]sg.Image,
    tex: [2][3]sg.View,
    store: [2][3]sg.View,
    /// The set the draw reads and the next step reads from.
    cur: u1 = 0,
};

pub const Sim = struct {
    amount: u32,
    height: u32,
    gpu: Gpu,
    pipes: *const Pipes,
    uniforms: *gfx.Uniforms,
    /// The sets whose clear did not fit the frame's uniforms; the next step clears them first.
    uncleared: [2]bool = .{ false, false },

    pub fn init(gx: *gfx.Gfx, amount_: u32) Sim {
        const amount = @min(@max(amount_, 1), max_amount);
        const h = proc.stateHeight(amount, state_width);
        gx.particle_pipes.ensure(gx);
        var g: Gpu = .{ .img = undefined, .tex = undefined, .store = undefined };
        for (0..2) |set| for (0..3) |k| {
            const img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = @intCast(state_width), .height = @intCast(h), .pixel_format = .RGBA32F });
            g.img[set][k] = img;
            g.tex[set][k] = sg.makeView(.{ .texture = .{ .image = img } });
            g.store[set][k] = sg.makeView(.{ .storage_image = .{ .image = img } });
        };
        var s: Sim = .{ .amount = amount, .height = h, .gpu = g, .pipes = &gx.particle_pipes, .uniforms = &gx.uniforms };
        // Vulkan: every image is written before it is sampled.
        s.clearSet(0);
        s.clearSet(1);
        return s;
    }

    pub fn destroy(s: *Sim) void {
        for (0..2) |set| for (0..3) |k| {
            sg.destroyView(s.gpu.store[set][k]);
            sg.destroyView(s.gpu.tex[set][k]);
            sg.destroyImage(s.gpu.img[set][k]);
        };
        s.* = undefined;
    }

    fn clearSet(s: *Sim, set: u1) void {
        const g = &s.gpu;
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(s.pipes.clear);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_clear_a] = g.store[set][0];
        bind.views[shd.VIEW_clear_b] = g.store[set][1];
        bind.views[shd.VIEW_clear_c] = g.store[set][2];
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd.PsClearParams);
        p.size = .{ @floatFromInt(state_width), @floatFromInt(s.height), 0, 0 };
        s.uniforms.apply(.{ .slot = shd.UB_ps_clear_params, .data = sg.asRange(&p) });
        s.uncleared[set] = !s.uniforms.drawable();
        if (!s.uncleared[set]) sg.dispatch(@intCast((state_width + 7) / 8), @intCast((s.height + 7) / 8), 1);
        sg.endPass();
    }

    /// Kills every particle: the next cycle starts from nothing.
    pub fn clear(s: *Sim) void {
        s.clearSet(s.gpu.cur);
    }

    /// Runs one step. The `StepParams` carries `amount` of the emitter, which `create` may have cut.
    pub fn step(s: *Sim, p: *proc.StepParams) void {
        for (0..2) |set| if (s.uncleared[set]) s.clearSet(@intCast(set));
        if (s.uncleared[0] or s.uncleared[1]) return;
        p.p0[0] = @floatFromInt(s.amount);
        const g = &s.gpu;
        const src = g.cur;
        const dst = src ^ 1;
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(s.pipes.step);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_in_a] = g.tex[src][0];
        bind.views[shd.VIEW_in_b] = g.tex[src][1];
        bind.views[shd.VIEW_in_c] = g.tex[src][2];
        bind.views[shd.VIEW_out_a] = g.store[dst][0];
        bind.views[shd.VIEW_out_b] = g.store[dst][1];
        bind.views[shd.VIEW_out_c] = g.store[dst][2];
        bind.samplers[shd.SMP_fetch_smp] = s.pipes.fetch;
        sg.applyBindings(bind);
        s.uniforms.apply(.{ .slot = shd.UB_ps_params, .data = sg.asRange(p.mainBytes()) });
        s.uniforms.apply(.{ .slot = shd.UB_ps_colliders, .data = sg.asRange(p.colliderBytes()) });
        const fits = s.uniforms.drawable();
        if (fits) sg.dispatch(@intCast((s.amount + 63) / 64), 1, 1);
        sg.endPass();
        if (fits) g.cur = dst;
    }

    /// The three textures (position and age, velocity and cycle, life and random numbers) the draw reads.
    pub fn textures(s: *const Sim) [3]sg.View {
        return s.gpu.tex[s.gpu.cur];
    }
};
