//! Volumetric fog on a froxel grid, and the `FogVolume` component that adds local fog to it.
//!
//! The grid is aligned to the camera frustum: x and y across the screen, z along the planar view
//! depth, which is `length * t^spread` for the z coordinate `t` in 0..1 (slice `i` is centred on
//! `t = (i + 0.5) / depth`). It is stored as a 2D image with the depth slices side by side (an
//! "atlas"), `Grid.columns` across: sokol's Vulkan backend makes a 2D view of a 3D storage image,
//! which Vulkan rejects, and a 2D image works the same on every backend. A lookup blends the two
//! nearest slices by hand. Each frame three compute passes run: `inject` writes into
//! every froxel the light the fog scatters towards the camera and its extinction (blended with the
//! last frame's froxel at the same place in the world), `integrate` sums each column front to back
//! into the light and transmittance up to each depth, and the lit passes and the sky read that
//! volume with one filtered lookup per pixel (`vf_lookup` in `pbr.glsl` and `sky.glsl`).
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const cam3d = @import("../camera3d.zig");
const envm = @import("environment.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");

const shd = @import("shd_volfog");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;

pub const VfParams = shd.VfParams;

/// Fog volumes the grid takes per frame.
pub const max_volumes = 32;

/// Local fog: a box or an ellipsoid of the entity's `Transform3D` (its scale multiplies `size`) that
/// adds density to the volumetric fog of the `Environment`. In a graph without the
/// stage, or with the stage off, it does nothing.
pub const FogVolume = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"3d";
    pub const Shape = enum { box, ellipsoid };
    enabled: bool = true,
    /// `.box` or `.ellipsoid`, inside the box that `size` spans.
    shape: Shape = .box,
    /// Extent along each local axis, in metres.
    size: Vec3 = .{ .x = 4, .y = 4, .z = 4 },
    /// Per metre. A negative value takes fog away from the global density and the other volumes.
    density: f32 = 0.2,
    /// sRGB, converted to linear when packed: the colour of the light the fog scatters.
    albedo: m.Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    /// sRGB (converted to linear when packed) light the fog gives off per metre at density 1,
    /// whatever lights it.
    emission: m.Color = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
    /// Share of the half extent over which the density falls to zero at the edge, 0 to 1.
    edge_fade: f32 = 0.2,

    pub const scene_hints = .{
        .size = .{ .min = 0.01, .max = 500, .step = 0.05 },
        .density = .{ .min = -2, .max = 5, .step = 0.005 },
        .edge_fade = .{ .min = 0, .max = 1, .step = 0.01 },
    };
};

/// A volume as the shader takes it.
pub const Packed = struct {
    row0: [4]f32,
    row1: [4]f32,
    row2: [4]f32,
    a: [4]f32,
    albedo: [4]f32,
    emit: [4]f32,
};

/// `world` is the entity's world matrix.
pub fn packVolume(v: FogVolume, world: Mat4) Packed {
    const inv = world.inverseAffine().m;
    const albedo = v.albedo.toLinear();
    const emission = v.emission.toLinear();
    const sx = 1.0 / @max(v.size.x, 1e-4);
    const sy = 1.0 / @max(v.size.y, 1e-4);
    const sz = 1.0 / @max(v.size.z, 1e-4);
    return .{
        .row0 = .{ inv[0] * sx, inv[4] * sx, inv[8] * sx, inv[12] * sx },
        .row1 = .{ inv[1] * sy, inv[5] * sy, inv[9] * sy, inv[13] * sy },
        .row2 = .{ inv[2] * sz, inv[6] * sz, inv[10] * sz, inv[14] * sz },
        .a = .{ v.density, if (v.shape == .box) 0 else 1, std.math.clamp(v.edge_fade, 0, 1), 0 },
        .albedo = .{ albedo.r, albedo.g, albedo.b, 0 },
        .emit = .{ emission.r, emission.g, emission.b, 0 },
    };
}

/// Cells of the grid in x, y and along the depth.
pub const Grid = struct {
    w: u32 = 160,
    h: u32 = 90,
    d: u32 = 64,

    fn clamped(g: Grid) Grid {
        return .{ .w = std.math.clamp(g.w, 8, 512), .h = std.math.clamp(g.h, 8, 512), .d = std.math.clamp(g.d, 8, 256) };
    }

    /// Slices across the image, and down it.
    fn columns(g: Grid) u32 {
        return @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(g.d)))));
    }

    fn rows(g: Grid) u32 {
        return (g.d + g.columns() - 1) / g.columns();
    }

    fn eql(a: Grid, b: Grid) bool {
        return a.w == b.w and a.h == b.h and a.d == b.d;
    }
};

const Vol = struct {
    img: sg.Image = .{},
    tex: sg.View = .{},
    store: sg.View = .{},

    fn make(g: Grid) Vol {
        const img = sg.makeImage(.{
            .usage = .{ .storage_image = true },
            .width = @intCast(g.w * g.columns()),
            .height = @intCast(g.h * g.rows()),
            .pixel_format = .RGBA16F,
        });
        return .{
            .img = img,
            .tex = sg.makeView(.{ .texture = .{ .image = img } }),
            .store = sg.makeView(.{ .storage_image = .{ .image = img } }),
        };
    }

    fn destroy(v: *Vol) void {
        if (v.img.id == 0) return;
        sg.destroyView(v.store);
        sg.destroyView(v.tex);
        sg.destroyImage(v.img);
        v.* = .{};
    }
};

/// What a view keeps from frame to frame.
const Set = struct {
    grid: Grid = .{ .w = 0, .h = 0, .d = 0 },
    scatter: [2]Vol = @splat(.{}),
    integrated: Vol = .{},
    /// The `scatter` image the next frame writes; the other holds the last frame's.
    cur: u1 = 0,
    have_history: bool = false,
    ready: bool = false,
    frame_no: u32 = 0,
    prev_view_m: Mat4 = Mat4.identity,
    prev_geom: [4]f32 = .{ 1, 1, 1, 1 },
    prev_pos: Vec3 = .{},
    prev_rot: m3.Quat = .{},
    prev_cuts: u32 = 0,
    prev_epoch: u32 = 0,
    /// What the lit passes read this frame.
    length: f32 = 64,
    spread: f32 = 2,
    sky_affect: f32 = 1,
};

/// The bytes of one RGBA16F texel (0, 0, 0, 1): no light, full transmittance.
const clear_texel = [4]u16{ 0, 0, 0, 0x3c00 };

/// What the lit passes and the sky need to apply the fog of view `set`: the volume and the uniform
/// vectors `vf_a` (1, length, 1 / spread, number of slices), `vf_b` (how much of the fog the sky takes)
/// and `vf_c` (width and height of a slice, slices across and down the image). Null when the stage did
/// not run for this view this frame.
pub const Lookup = struct { view: sg.View, a: [4]f32, b: [4]f32, c: [4]f32 };

/// The textures and samplers `inject` reads, which the renderer owns.
pub const Bindings = struct {
    light: sg.View,
    /// The cluster lists of the lights (see `cluster.zig` for the layout).
    clusters: sg.View,
    sun_shadow: sg.View,
    spot_shadow: sg.View,
    point_shadow: sg.View,
    fetch: sg.Sampler,
    shadow: sg.Sampler,
};

pub const Run = struct {
    pass: *Pass,
    set: usize,
    env: *const envm.Environment,
    view: cam3d.View3D,
    view_m: Mat4,
    /// tan of half the field of view in x and y.
    tan: [2]f32,
    grid: Grid,
    /// The camera cuts counter, and the renderer's request counter for dropping all history.
    cuts: u32,
    epoch: u32,
    /// Light and shadow fields already filled by the renderer (sun, lights, shadows, cluster).
    params: *VfParams,
    bindings: Bindings,
    volumes: []const Packed,

    /// Runs the three passes for one view. Returns false (and leaves the view without fog) for a
    /// camera the grid cannot follow.
    pub fn run(r: Run) bool {
        if (r.view.ortho) return false;
        const s = &r.pass.sets[r.set];
        const e = r.env;
        const g = r.grid.clamped();
        if (!s.grid.eql(g)) r.pass.allocate(s, g);

        const length = @max(e.volumetric_fog_length, 1);
        const spread = std.math.clamp(e.volumetric_fog_detail_spread, 0.25, 8);
        var reset = !s.have_history or s.prev_epoch != r.epoch or s.prev_cuts != r.cuts or !e.volumetric_fog_reprojection;
        if (!reset) {
            const angle = 2 * std.math.acos(std.math.clamp(@abs(s.prev_rot.dot(r.view.rot)), 0, 1));
            if (s.prev_pos.sub(r.view.pos).length() > 5 or angle > 0.9) reset = true;
        }
        s.prev_epoch = r.epoch;
        s.prev_cuts = r.cuts;

        s.frame_no +%= 1;
        const geom = [4]f32{ r.tan[0], r.tan[1], length, spread };
        const p = r.params;
        p.view_inv = r.view_m.inverseAffine().m;
        p.prev_view = s.prev_view_m.m;
        const jitter: f32 = if (e.volumetric_fog_reprojection) @mod(@as(f32, @floatFromInt(s.frame_no)) * 0.6180339887, 1.0) else 0;
        p.grid = .{ @floatFromInt(g.w), @floatFromInt(g.h), @floatFromInt(g.d), jitter };
        p.geom = geom;
        p.atlas = .{ @floatFromInt(g.columns()), @floatFromInt(g.rows()), 0, 0 };
        p.prev_geom = s.prev_geom;
        p.temporal = .{ if (reset) 0 else std.math.clamp(e.volumetric_fog_temporal_amount, 0, 0.99), if (sg.queryFeatures().origin_top_left) 1 else 0, 0, 0 };
        p.fog_a = .{ e.volumetric_fog_density, e.fog_height_falloff, e.fog_height, e.volumetric_fog_anisotropy };
        p.fog_albedo = .{ e.volumetric_fog_albedo.r, e.volumetric_fog_albedo.g, e.volumetric_fog_albedo.b, 0 };
        p.fog_emit = .{ e.volumetric_fog_emission.r, e.volumetric_fog_emission.g, e.volumetric_fog_emission.b, 0 };
        const nv = @min(r.volumes.len, max_volumes);
        p.counts = .{ @floatFromInt(nv), 0, 0, 0 };
        for (r.volumes[0..nv], 0..) |v, i| {
            p.vol_row0[i] = v.row0;
            p.vol_row1[i] = v.row1;
            p.vol_row2[i] = v.row2;
            p.vol_a[i] = v.a;
            p.vol_albedo[i] = v.albedo;
            p.vol_emit[i] = v.emit;
        }

        const hist = s.scatter[s.cur ^ 1];
        const out = s.scatter[s.cur];
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(r.pass.pipe_inject);
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_light_tex] = r.bindings.light;
            bind.views[shd.VIEW_cl_tex] = r.bindings.clusters;
            bind.views[shd.VIEW_sun_shadow_tex] = r.bindings.sun_shadow;
            bind.views[shd.VIEW_spot_shadow_tex] = r.bindings.spot_shadow;
            bind.views[shd.VIEW_point_shadow_tex] = r.bindings.point_shadow;
            bind.views[shd.VIEW_history_tex] = hist.tex;
            bind.views[shd.VIEW_out_scatter] = out.store;
            bind.samplers[shd.SMP_fetch_smp] = r.bindings.fetch;
            bind.samplers[shd.SMP_shadow_smp] = r.bindings.shadow;
            bind.samplers[shd.SMP_history_smp] = r.pass.smp_lookup;
            sg.applyBindings(bind);
            sg.applyUniforms(shd.UB_vf_params, sg.asRange(p));
            sg.dispatch(@intCast((g.w + 7) / 8), @intCast((g.h + 7) / 8), @intCast(g.d));
            sg.endPass();
        }
        {
            sg.beginPass(.{ .compute = true });
            sg.applyPipeline(r.pass.pipe_integrate);
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_scatter_tex] = out.tex;
            bind.views[shd.VIEW_out_volume] = s.integrated.store;
            bind.samplers[shd.SMP_int_fetch_smp] = r.pass.smp_fetch;
            sg.applyBindings(bind);
            var ip = std.mem.zeroes(shd.VfIntParams);
            ip.grid = p.grid;
            ip.geom = geom;
            ip.atlas = p.atlas;
            sg.applyUniforms(shd.UB_vf_int_params, sg.asRange(&ip));
            sg.dispatch(@intCast((g.w + 7) / 8), @intCast((g.h + 7) / 8), 1);
            sg.endPass();
        }

        s.cur ^= 1;
        s.have_history = true;
        s.prev_view_m = r.view_m;
        s.prev_geom = geom;
        s.prev_pos = r.view.pos;
        s.prev_rot = r.view.rot;
        s.length = length;
        s.spread = spread;
        s.sky_affect = std.math.clamp(e.volumetric_fog_sky_affect, 0, 1);
        s.ready = true;
        return true;
    }
};

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_inject: sg.Pipeline = .{},
    pipe_integrate: sg.Pipeline = .{},
    pipe_clear: sg.Pipeline = .{},
    smp_lookup: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},
    dummy: sg.Image = .{},
    dummy_view: sg.View = .{},

    /// Makes the pipelines and shared resources; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.pipe_inject.id == 0) {
            self.pipe_inject = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("volfog_inject", shd.volfogInjectShaderDesc) });
            self.pipe_integrate = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("volfog_integrate", shd.volfogIntegrateShaderDesc) });
            self.pipe_clear = sg.makePipeline(.{ .compute = true, .shader = gx.programShader("volfog_clear", shd.volfogClearShaderDesc) });
        }
        self.ensureResources();
    }

    /// The sampler and the dummy volume the lit passes bind whether the fog runs or not.
    pub fn ensureResources(self: *Pass) void {
        if (self.smp_lookup.id != 0) return;
        self.smp_lookup = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.dummy = sg.makeImage(.{
            .width = 1,
            .height = 1,
            .pixel_format = .RGBA16F,
            .data = sg.asRange(&clear_texel),
        });
        self.dummy_view = sg.makeView(.{ .texture = .{ .image = self.dummy } });
    }

    /// A 1 x 1 image for passes that bind the fog without having any.
    pub fn dummyView(self: *Pass) sg.View {
        self.ensureResources();
        return self.dummy_view;
    }

    pub fn lookupSampler(self: *Pass) sg.Sampler {
        self.ensureResources();
        return self.smp_lookup;
    }

    pub fn lookup(self: *Pass, set: usize) ?Lookup {
        const s = &self.sets[set];
        if (!s.ready) return null;
        return .{
            .view = s.integrated.tex,
            .a = .{ 1, s.length, 1.0 / s.spread, @floatFromInt(s.grid.d) },
            .b = .{ s.sky_affect, 0, 0, 0 },
            .c = .{ @floatFromInt(s.grid.w), @floatFromInt(s.grid.h), @floatFromInt(s.grid.columns()), @floatFromInt(s.grid.rows()) },
        };
    }

    /// Called when a view starts a frame: the fog of the last frame is not the one the passes read, and a
    /// frame in which the stage did not run leaves no history for the next.
    pub fn beginView(self: *Pass, set: usize) void {
        const s = &self.sets[set];
        if (!s.ready) s.have_history = false;
        s.ready = false;
    }

    fn clearVolume(self: *Pass, v: Vol, g: Grid, value: [4]f32) void {
        const w = g.w * g.columns();
        const h = g.h * g.rows();
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(self.pipe_clear);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_out_clear] = v.store;
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd.VfClearParams);
        p.size = .{ @floatFromInt(w), @floatFromInt(h), 0, 0 };
        p.value = value;
        sg.applyUniforms(shd.UB_vf_clear_params, sg.asRange(&p));
        sg.dispatch(@intCast((w + 7) / 8), @intCast((h + 7) / 8), 1);
        sg.endPass();
    }

    fn allocate(self: *Pass, s: *Set, g: Grid) void {
        s.scatter[0].destroy();
        s.scatter[1].destroy();
        s.integrated.destroy();
        s.grid = g;
        s.scatter[0] = Vol.make(g);
        s.scatter[1] = Vol.make(g);
        s.integrated = Vol.make(g);
        self.clearVolume(s.scatter[0], g, .{ 0, 0, 0, 0 });
        self.clearVolume(s.scatter[1], g, .{ 0, 0, 0, 0 });
        self.clearVolume(s.integrated, g, .{ 0, 0, 0, 1 });
        s.cur = 0;
        s.have_history = false;
    }

    pub fn invalidatePipelines(self: *Pass) void {
        if (self.pipe_inject.id != 0) {
            sg.destroyPipeline(self.pipe_inject);
            sg.destroyPipeline(self.pipe_integrate);
            sg.destroyPipeline(self.pipe_clear);
        }
        self.pipe_inject = .{};
        self.pipe_integrate = .{};
        self.pipe_clear = .{};
    }
};
