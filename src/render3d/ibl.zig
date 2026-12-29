//! Image based lighting on the GPU: uploads the baked sky (`environment.zig`), prefilters it into
//! an equirect image whose mip levels are the sky blurred for growing roughness, owns the split-sum
//! BRDF table, and draws the sky pass. It runs again only when the settings that change the baked
//! image change (`environment.sameBake`); brightness settings are uniforms.
//!
//! Storage: the sky and the prefiltered map are 2D equirect images with mips, not cube maps. The
//! source is equirect already, so one draw per roughness level replaces six per face and level;
//! lookups use an explicit mip, so the longitude seam needs no care; and a render target of a
//! cube face has a different orientation on each backend, an equirect image has none (v = 0 is the
//! first row everywhere, which is `gl_FragCoord.y = 0` while rendering). The price is stretched
//! texels near the poles.
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const Assets = @import("../Assets.zig");
const envm = @import("environment.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const m3 = @import("../math3d.zig");

const shd_envfilter = @import("shd_envfilter");
const shd_sky = @import("shd_sky");

const alloc = fileio.alloc;
const Environment = envm.Environment;

/// Size of the prefiltered map and its number of roughness levels. Level k has roughness
/// k / (levels - 1).
pub const map_w: i32 = 1024;
pub const map_h: i32 = 512;
pub const levels: i32 = 7;

const Gpu = struct {
    base_ready: bool = false,
    dummy: sg.Image = .{},
    dummy_view: sg.View = .{},
    smp_map: sg.Sampler = .{},
    smp_sky: sg.Sampler = .{},
    smp_lut: sg.Sampler = .{},
    lut: sg.Image = .{},
    lut_view: sg.View = .{},
    src: sg.Image = .{},
    src_view: sg.View = .{},
    src_w: u32 = 0,
    src_h: u32 = 0,
    src_mips: u32 = 0,
    src_yaw: f32 = 0,
    map: sg.Image = .{},
    map_view: sg.View = .{},
    map_att: [levels]sg.View = @splat(.{}),
    filter_pipe: sg.Pipeline = .{},
    have_sky: bool = false,
};

/// The settings the baked sky comes from, with an owned copy of the panorama path.
pub const Baked = struct {
    env: ?Environment = null,
    path: []u8 = &.{},

    pub fn deinit(b: *Baked) void {
        if (b.path.len > 0) alloc.free(b.path);
        b.* = .{};
    }

    /// Forgets the bake when its panorama is the file `rel` or a file below the folder `rel`, so the
    /// sky is baked from the disk again.
    pub fn forget(b: *Baked, rel: []const u8) void {
        if (b.path.len > 0 and fileio.isOrBelow(b.path, rel)) b.deinit();
    }

    fn remember(b: *Baked, e: *const Environment) void {
        const path = alloc.dupe(u8, e.panorama) catch return;
        if (b.path.len > 0) alloc.free(b.path);
        b.path = path;
        b.env = e.*;
        b.env.?.panorama = path;
    }
};

// ------------------------------------------------------------------------------ the sky pass

const SkyKey = struct { color: sg.PixelFormat, samples: u8 };
const SkyPipe = struct { key: SkyKey, pipe: sg.Pipeline };

pub const SkyView = struct {
    right: m3.Vec3,
    up: m3.Vec3,
    forward: m3.Vec3,
    tan_x: f32,
    tan_y: f32,
    /// Size of the target in pixels.
    width: f32 = 1,
    height: f32,
    /// The offset of the projection in clip space, when the frame is jittered.
    jitter: [2]f32 = .{ 0, 0 },
};

pub const Sun = struct { to_sun: m3.Vec3, color: [3]f32 };

/// The fog uniforms the mesh shader and the sky share (see `pbr.glsl`): density, start, reference
/// height and falloff; colour and sun scatter; direction of the sun (w = 1 when there is one); the
/// sun's colour as a tint and, for the sky, how much of the fog it takes.
pub const Fog = struct { a: [4]f32, b: [4]f32, c: [4]f32, d: [4]f32 };

/// Where the camera is and how far the sky lies, for fogging the sky.
pub const SkyFog = struct { fog: Fog, cam: [4]f32 };

/// The volumetric fog volume the sky reads (see `volfog.zig`): `a`, `b` and `c` are the `vf_a`, `vf_b`
/// and `vf_c` vectors of `sky.glsl`, minus the size of the target, which `drawSky` fills. `a[0]` 0 leaves the volume unused.
pub const SkyVf = struct { view: sg.View, sampler: sg.Sampler, a: [4]f32, b: [4]f32, c: [4]f32 };

pub const Pass = struct {
    /// True while the frame's passes light meshes from an environment.
    active: bool = false,
    /// The ambient light of the current sky, as `environment.evalSh` takes it.
    sh: envm.Sh = @splat(@splat(0)),
    g: Gpu = .{},
    sky_pipes: std.ArrayList(SkyPipe) = .empty,

    fn ensureBase(self: *Pass) void {
        if (self.g.base_ready) return;
        self.g.base_ready = true;
        const white = [4]u8{ 255, 255, 255, 255 };
        self.g.dummy = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &white, .size = 4 } });
        self.g.dummy_view = sg.makeView(.{ .texture = .{ .image = self.g.dummy } });
        self.g.smp_map = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .CLAMP_TO_EDGE });
        self.g.smp_sky = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .CLAMP_TO_EDGE, .max_anisotropy = 16 });
        self.g.smp_lut = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    }

    fn ensureLut(self: *Pass) void {
        if (self.g.lut.id != 0) return;
        const table = envm.buildBrdfTable(alloc) catch return;
        defer alloc.free(table);
        self.g.lut = sg.makeImage(.{ .width = envm.brdf_size, .height = envm.brdf_size, .pixel_format = .RG16F, .data = .{ .ptr = table.ptr, .size = table.len * 2 } });
        self.g.lut_view = sg.makeView(.{ .texture = .{ .image = self.g.lut } });
    }

    fn ensureMap(self: *Pass) void {
        if (self.g.map.id != 0) return;
        self.g.map = sg.makeImage(.{
            .usage = .{ .color_attachment = true },
            .width = map_w,
            .height = map_h,
            .num_mipmaps = levels,
            .pixel_format = .RGBA16F,
        });
        self.g.map_view = sg.makeView(.{ .texture = .{ .image = self.g.map } });
        for (0..levels) |k| self.g.map_att[k] = sg.makeView(.{ .color_attachment = .{ .image = self.g.map, .mip_level = @intCast(k) } });
    }

    fn filterPipe(self: *Pass, gx: *gfx.Gfx) sg.Pipeline {
        if (self.g.filter_pipe.id != 0) return self.g.filter_pipe;
        var d: sg.PipelineDesc = .{ .shader = gx.programShader("env_filter", shd_envfilter.envFilterShaderDesc), .cull_mode = .NONE };
        d.color_count = 1;
        d.colors[0].pixel_format = .RGBA16F;
        d.depth.pixel_format = .NONE;
        self.g.filter_pipe = sg.makePipeline(d);
        return self.g.filter_pipe;
    }

    fn uploadSource(self: *Pass, src: envm.Source) void {
        if (self.g.src.id != 0) {
            sg.destroyView(self.g.src_view);
            sg.destroyImage(self.g.src);
        }
        self.g.src = sg.makeImage(.{
            .width = @intCast(src.w),
            .height = @intCast(src.h),
            .num_mipmaps = @intCast(src.mips),
            .pixel_format = .RGBA16F,
            .data = .{ .ptr = src.rgba16.ptr, .size = src.rgba16.len * 2 },
        });
        self.g.src_view = sg.makeView(.{ .texture = .{ .image = self.g.src } });
        self.g.src_w = src.w;
        self.g.src_h = src.h;
        self.g.src_mips = src.mips;
        self.g.src_yaw = src.yaw;
    }

    /// One draw per level of the prefiltered map. Vulkan tracks one access state per image, and a pass
    /// that does not load discards every level, so the later levels load to keep the earlier ones.
    fn prefilter(self: *Pass, gx: *gfx.Gfx) void {
        self.ensureMap();
        const pipe = self.filterPipe(gx);
        for (0..levels) |k| {
            const w: i32 = @max(map_w >> @intCast(k), 1);
            const h: i32 = @max(map_h >> @intCast(k), 1);
            var pa = sg.PassAction{};
            const keep = k > 0 and sg.queryBackend() == .VULKAN;
            pa.colors[0] = .{ .load_action = if (keep) .LOAD else .DONTCARE, .store_action = .STORE };
            var at = sg.Attachments{};
            at.colors[0] = self.g.map_att[k];
            sg.beginPass(.{ .action = pa, .attachments = at });
            sg.applyPipeline(pipe);
            sg.applyViewport(0, 0, w, h, sg.queryFeatures().origin_top_left);
            var bind = sg.Bindings{};
            bind.views[shd_envfilter.VIEW_src] = self.g.src_view;
            bind.samplers[shd_envfilter.SMP_smp] = self.g.smp_map;
            sg.applyBindings(bind);
            var p = std.mem.zeroes(shd_envfilter.FsParams);
            p.p0 = .{ @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(levels - 1)), self.g.src_yaw, @floatFromInt(self.g.src_w), @floatFromInt(self.g.src_h) };
            p.p1 = .{ @floatFromInt(w), @floatFromInt(h), @floatFromInt(self.g.src_mips), 0 };
            sg.applyUniforms(shd_envfilter.UB_fs_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
    }

    /// Makes the baked sky match `e` and sets `active` and `sh`. Call before the frame's passes begin. A null or
    /// disabled environment switches the lighting off but keeps what was baked. `loaded` reads the panorama and keeps
    /// the settings of the bake.
    pub fn sync(self: *Pass, gx: *gfx.Gfx, loaded: *Assets, e: ?*const Environment) void {
        self.active = false;
        const env = e orelse return;
        if (!env.enabled) return;
        self.ensureBase();
        const baked = &loaded.sky;
        if (!self.g.have_sky or baked.env == null or !envm.sameBake(&baked.env.?, env)) {
            const src = envm.bake(alloc, &loaded.files, env) orelse envm.bake(alloc, &loaded.files, &(Environment{}).toLinear()) orelse return;
            defer src.deinit(alloc);
            self.uploadSource(src);
            self.prefilter(gx);
            self.sh = src.sh;
            self.g.have_sky = true;
            baked.remember(env);
        }
        if (!self.g.have_sky) return;
        self.ensureLut();
        self.active = self.g.lut.id != 0;
    }

    /// The prefiltered map for the mesh shader (a dummy while no sky is active).
    pub fn mapView(self: *Pass) sg.View {
        return if (self.active) self.g.map_view else self.g.dummy_view;
    }

    /// The baked sky, the image the sky pass draws, for a material's `builtin:sky`: a 1 x 1 white texel while no
    /// sky is active.
    pub fn skyTexture(self: *Pass) gfx.Texture {
        if (!self.active) return .{ .img = self.g.dummy, .view = self.g.dummy_view };
        return .{ .img = self.g.src, .view = self.g.src_view, .w = @floatFromInt(self.g.src_w), .h = @floatFromInt(self.g.src_h) };
    }

    /// `energy`, the rotation of the sky in radians, its mip levels and 1, as the sky pass reads `skyTexture`.
    pub fn skyParams(self: *Pass, energy: f32) [4]f32 {
        return .{ energy, self.g.src_yaw, @floatFromInt(self.g.src_mips), 1 };
    }

    pub fn lutView(self: *Pass) sg.View {
        return if (self.active) self.g.lut_view else self.g.dummy_view;
    }

    pub fn mapSampler(self: *Pass) sg.Sampler {
        return self.g.smp_map;
    }

    pub fn lutSampler(self: *Pass) sg.Sampler {
        return self.g.smp_lut;
    }

    /// A white 1 x 1 image for a mesh pass without an ambient occlusion map.
    pub fn dummyView(self: *Pass) sg.View {
        return self.g.dummy_view;
    }

    /// Resources a mesh pass binds even without an environment (`mapView` is a dummy then).
    pub fn ensureResources(self: *Pass) void {
        self.ensureBase();
    }

    pub fn skyPipeline(self: *Pass, gx: *gfx.Gfx, color: sg.PixelFormat, samples: u8) sg.Pipeline {
        const key = SkyKey{ .color = color, .samples = samples };
        for (self.sky_pipes.items) |p| if (std.meta.eql(p.key, key)) return p.pipe;
        var d: sg.PipelineDesc = .{
            .shader = gx.programShader("sky", shd_sky.skyShaderDesc),
            .cull_mode = .NONE,
            .sample_count = samples,
        };
        d.color_count = 1;
        d.colors[0].pixel_format = color;
        d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = false };
        const pipe = sg.makePipeline(d);
        self.sky_pipes.append(alloc, .{ .key = key, .pipe = pipe }) catch @panic("oom");
        return pipe;
    }

    /// Draws the sky into the pass that is open. Does nothing without an active environment.
    pub fn drawSky(self: *Pass, o: struct { env: *const Environment, view: SkyView, sun: ?Sun, fog: ?SkyFog, vf: SkyVf }) void {
        const e = o.env;
        const v = o.view;
        const sun = o.sun;
        const fog = o.fog;
        const vf = o.vf;
        if (!self.active) return;
        var vs = std.mem.zeroes(shd_sky.SkyVs);
        vs.cam_right = .{ v.right.x, v.right.y, v.right.z, v.tan_x };
        vs.cam_up = .{ v.up.x, v.up.y, v.up.z, v.tan_y };
        vs.cam_fwd = .{ v.forward.x, v.forward.y, v.forward.z, 0 };
        vs.jitter = .{ v.jitter[0], v.jitter[1], 0, 0 };
        var fs = std.mem.zeroes(shd_sky.SkyFs);
        fs.vf_a = vf.a;
        fs.vf_c = vf.c;
        fs.vf_b = .{ vf.b[0], if (sg.queryFeatures().origin_top_left) 1 else 0, v.width, v.height };
        fs.sun_dir = .{ 0, 1, 0, 2 };
        fs.params = .{ e.energy, self.g.src_yaw, 0, 1 };
        if (fog) |fg| {
            fs.fog_a = fg.fog.a;
            fs.fog_b = fg.fog.b;
            fs.fog_c = fg.fog.c;
            fs.fog_d = fg.fog.d;
            fs.fog_cam = fg.cam;
        }
        if (sun) |s| if (e.sky == .procedural and e.sun_size_deg > 0 and e.sun_energy > 0) {
            const r = std.math.degreesToRadians(e.sun_size_deg);
            fs.sun_dir = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, @cos(r) };
            fs.sun_color = .{ s.color[0] * e.sun_energy, s.color[1] * e.sun_energy, s.color[2] * e.sun_energy, 0 };
            fs.params[3] = @cos(r * 1.35);
        };
        sg.applyUniforms(shd_sky.UB_sky_vs, sg.asRange(&vs));
        sg.applyUniforms(shd_sky.UB_sky_fs, sg.asRange(&fs));
        var bind = sg.Bindings{};
        bind.views[shd_sky.VIEW_sky_tex] = self.g.src_view;
        bind.views[shd_sky.VIEW_vf_tex] = vf.view;
        bind.samplers[shd_sky.SMP_sky_smp] = self.g.smp_sky;
        bind.samplers[shd_sky.SMP_vf_smp] = vf.sampler;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
    }

    /// Pipelines depend on shaders, which reload; the images stay.
    pub fn invalidatePipelines(self: *Pass) void {
        for (self.sky_pipes.items) |p| sg.destroyPipeline(p.pipe);
        self.sky_pipes.clearRetainingCapacity();
        if (self.g.filter_pipe.id != 0) sg.destroyPipeline(self.g.filter_pipe);
        self.g.filter_pipe = .{};
    }

    /// Frees the memory of the pipeline list. The device objects end with the device.
    pub fn deinit(self: *Pass) void {
        self.sky_pipes.deinit(alloc);
    }
};
