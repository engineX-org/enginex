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

var pipe_step: sg.Pipeline = .{};
var pipe_clear: sg.Pipeline = .{};
var smp_fetch: sg.Sampler = .{};

pub fn prepare() void {
    if (smp_fetch.id == 0) smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
}

fn pipelines(gx: *gfx.Gfx) void {
    prepare();
    if (pipe_step.id != 0) return;
    pipe_step = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("particles_step", shd.particlesStepShaderDesc) });
    pipe_clear = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("particles_clear", shd.particlesClearShaderDesc) });
}

/// Pipelines go when shaders reload.
pub fn invalidatePipelines() void {
    if (pipe_step.id != 0) {
        sg.destroyPipeline(pipe_step);
        sg.destroyPipeline(pipe_clear);
    }
    pipe_step = .{};
    pipe_clear = .{};
}

pub fn shutdown() void {
    invalidatePipelines();
    if (smp_fetch.id != 0) sg.destroySampler(smp_fetch);
    smp_fetch = .{};
}

pub fn sampler() sg.Sampler {
    prepare();
    return smp_fetch;
}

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

    pub fn init(gx: *gfx.Gfx, amount_: u32) Sim {
        const amount = @min(@max(amount_, 1), max_amount);
        const h = proc.stateHeight(amount, state_width);
        pipelines(gx);
        var g: Gpu = .{ .img = undefined, .tex = undefined, .store = undefined };
        for (0..2) |set| for (0..3) |k| {
            const img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = @intCast(state_width), .height = @intCast(h), .pixel_format = .RGBA32F });
            g.img[set][k] = img;
            g.tex[set][k] = sg.makeView(.{ .texture = .{ .image = img } });
            g.store[set][k] = sg.makeView(.{ .storage_image = .{ .image = img } });
        };
        var s: Sim = .{ .amount = amount, .height = h, .gpu = g };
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
        sg.applyPipeline(pipe_clear);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_clear_a] = g.store[set][0];
        bind.views[shd.VIEW_clear_b] = g.store[set][1];
        bind.views[shd.VIEW_clear_c] = g.store[set][2];
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd.PsClearParams);
        p.size = .{ @floatFromInt(state_width), @floatFromInt(s.height), 0, 0 };
        sg.applyUniforms(shd.UB_ps_clear_params, sg.asRange(&p));
        sg.dispatch(@intCast((state_width + 7) / 8), @intCast((s.height + 7) / 8), 1);
        sg.endPass();
    }

    /// Kills every particle: the next cycle starts from nothing.
    pub fn clear(s: *Sim) void {
        s.clearSet(s.gpu.cur);
    }

    /// Runs one step. The `StepParams` carries `amount` of the emitter, which `create` may have cut.
    pub fn step(s: *Sim, p: *proc.StepParams) void {
        p.p0[0] = @floatFromInt(s.amount);
        const g = &s.gpu;
        const src = g.cur;
        const dst = src ^ 1;
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(pipe_step);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_in_a] = g.tex[src][0];
        bind.views[shd.VIEW_in_b] = g.tex[src][1];
        bind.views[shd.VIEW_in_c] = g.tex[src][2];
        bind.views[shd.VIEW_out_a] = g.store[dst][0];
        bind.views[shd.VIEW_out_b] = g.store[dst][1];
        bind.views[shd.VIEW_out_c] = g.store[dst][2];
        bind.samplers[shd.SMP_fetch_smp] = smp_fetch;
        sg.applyBindings(bind);
        sg.applyUniforms(shd.UB_ps_params, sg.asRange(p.mainBytes()));
        sg.applyUniforms(shd.UB_ps_colliders, sg.asRange(p.colliderBytes()));
        sg.dispatch(@intCast((s.amount + 63) / 64), 1, 1);
        sg.endPass();
        g.cur = dst;
    }

    /// The three textures (position and age, velocity and cycle, life and random numbers) the draw reads.
    pub fn textures(s: *const Sim) [3]sg.View {
        return s.gpu.tex[s.gpu.cur];
    }
};
