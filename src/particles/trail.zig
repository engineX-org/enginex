//! The position history behind particle trails: for every particle of a `Sim`, a ring of its last `points`
//! positions, each with the emitter's clock at the moment it was taken. A trail is drawn from the ring by
//! `src/shaders/trails.glsl`.
//!
//! The ring is a storage image that `particles_trail.glsl` writes after a step. The draw reads it as one
//! RGBA32F texture: texel `i * points + slot` is particle `i`'s point in `slot`, xyz in
//! the space of the particles (like the state), w the clock, or a hugely negative number when there is no
//! point.
//!
//! Nothing here knows about 3D: a 2D emitter can keep a history the same way.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const gfx = @import("../gfx.zig");
const proc = @import("process.zig");
const simm = @import("sim.zig");

const shd = @import("shd_particles_trail");

/// The most texels (points of all particles) one emitter's history takes: 64 MiB.
pub const max_texels: u32 = 1 << 22;

/// The fewest and the most points a trail keeps per particle.
pub const min_points: u32 = 2;
pub const max_points: u32 = 64;

/// Texels across the history image.
pub const width: u32 = simm.state_width;

/// The clock stamped on a point that does not exist.
pub const none: f32 = -1.0e9;

/// How many points per particle an emitter of `amount` particles can keep when `want` are asked for. Zero when
/// even the fewest do not fit.
pub fn pointsFor(amount: u32, want: u32) u32 {
    const fit = max_texels / @max(amount, 1);
    if (fit < min_points) return 0;
    return @min(@max(want, min_points), @min(fit, max_points));
}

var pipe_record: sg.Pipeline = .{};
var pipe_clear: sg.Pipeline = .{};

fn pipelines(gx: *gfx.Gfx) void {
    simm.prepare();
    if (pipe_record.id != 0) return;
    pipe_record = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("particles_trail_record", shd.particlesTrailRecordShaderDesc) });
    pipe_clear = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("particles_trail_clear", shd.particlesTrailClearShaderDesc) });
}

pub fn invalidatePipelines() void {
    if (pipe_record.id != 0) {
        sg.destroyPipeline(pipe_record);
        sg.destroyPipeline(pipe_clear);
    }
    pipe_record = .{};
    pipe_clear = .{};
}

pub const History = struct {
    amount: u32,
    points: u32,
    height: u32,
    /// Points recorded since the last `clear`.
    count: u32 = 0,
    img: sg.Image,
    tex: sg.View,
    store: sg.View,

    pub fn init(gx: *gfx.Gfx, amount: u32, points: u32) History {
        const texels = @as(u64, amount) * points;
        const height: u32 = @intCast((texels + width - 1) / width);
        pipelines(gx);
        const img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = @intCast(width), .height = @intCast(height), .pixel_format = .RGBA32F });
        var h: History = .{
            .amount = amount,
            .points = points,
            .height = height,
            .img = img,
            .tex = sg.makeView(.{ .texture = .{ .image = img } }),
            .store = sg.makeView(.{ .storage_image = .{ .image = img } }),
        };
        h.clear();
        return h;
    }

    pub fn destroy(h: *History) void {
        sg.destroyView(h.store);
        sg.destroyView(h.tex);
        sg.destroyImage(h.img);
        h.* = undefined;
    }

    /// Forgets every point.
    pub fn clear(h: *History) void {
        h.count = 0;
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(pipe_clear);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_clear_h] = h.store;
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd.PtClearParams);
        p.size = .{ @floatFromInt(width), @floatFromInt(h.height), 0, 0 };
        sg.applyUniforms(shd.UB_pt_clear_params, sg.asRange(&p));
        sg.dispatch(@intCast((width + 7) / 8), @intCast((h.height + 7) / 8), 1);
        sg.endPass();
    }

    /// Takes the positions of the particles of `s` as they are after the step that ended at clock `t`.
    pub fn record(h: *History, s: *const simm.Sim, t: f32) void {
        const slot = h.count % h.points;
        h.count += 1;
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(pipe_record);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_in_a] = s.textures()[0];
        bind.views[shd.VIEW_out_h] = h.store;
        bind.samplers[shd.SMP_fetch_smp] = simm.sampler();
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd.PtParams);
        p.p0 = .{ @floatFromInt(h.amount), @floatFromInt(slot), t, @floatFromInt(h.points) };
        p.ip = .{ @intCast(simm.state_width), @intCast(width), 0, 0 };
        sg.applyUniforms(shd.UB_pt_params, sg.asRange(&p));
        sg.dispatch(@intCast((h.amount + 63) / 64), 1, 1);
        sg.endPass();
    }

    /// The slot of the newest point (the first of a trail read newest first).
    pub fn headSlot(h: *const History) u32 {
        return (h.count + h.points - 1) % h.points;
    }
};
