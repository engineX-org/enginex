//! Reflection probes: a box that captures the scene around its centre, and gives the surfaces inside it that picture
//! as their reflection and, when asked, as their ambient light.
//!
//!     world.spawn(.{ Transform3D{ .pos = .{ .y = 1.5 } }, render3d.ReflectionProbe3D{ .extents = Vec3.v(4, 1.5, 3), .box_projection = true } });
//!
//! Capture. A capture renders the six faces of a cube around the box's centre through the opaque pass of the graph: its
//! material, the lights, the shadow maps, the decals and, unless the probe is `interior`, the sky. It draws no
//! transparent mesh and no probe's reflection, so a probe never sees another probe's capture. Its shadow maps are its
//! own, whatever the camera sees: the sun's over the sphere around the box, and those of the lights that reach the box.
//!
//! When. `.once` captures when the probe appears and again when the probe or its transform changes; `.on_request` when
//! it appears and after each `requestCapture`; `.every_frame` every frame. At most `max_captures_per_frame` probes
//! capture in one frame, the ones without a capture first; the others wait for a later frame.
//!
//! Shading. A frame shades with at most `max_probes` probes, the ones nearest to the camera; the others are left out
//! and the first time this happens logs one `render3d:` warning. A surface inside a box takes the probe's reflection
//! with a weight that rises from 0 at the
//! box's faces to 1 at `blend_distance` inside it; going through the probes smallest first, each takes at most what
//! the ones before it left, and the environment gets the rest. Two boxes that overlap by `blend_distance` blend
//! without a seam, and a small box inside a large one wins inside it. Box projection moves the reflection vector to
//! where it meets the box, as seen from the centre, so that a room's reflection lines up with the room.
//!
//! Probes light meshes in a graph with a `sky` stage and an enabled `Environment`, like the environment's reflections,
//! and the `ssr` stage falls back to them where a ray misses.
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ibl = @import("ibl.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const sokol = @import("sokol");
const std = @import("std");
const tr = @import("../transform.zig");
const sg = sokol.gfx;

const shd_envfilter = @import("shd_envfilter");
const shd_probe = @import("shd_probe");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const alloc = fileio.alloc;

pub const max_probes = 16;
pub const max_captures_per_frame = 4;
pub const texels_per_probe = 10;
pub const map_w: i32 = 512;
pub const map_h: i32 = 256;
pub const levels: i32 = ibl.levels;
/// The layer of the array that holds the spherical harmonics coefficients: texel (k, slot) of its first level is
/// coefficient k of the probe in layer `slot`.
pub const sh_layer = max_probes;

pub const Capture = enum {
    /// When the probe appears, and again when the probe or its transform changes.
    once,
    /// When the probe appears, and after each `requestCapture`.
    on_request,
    /// Every frame.
    every_frame,
};

pub const Ambient = enum {
    /// The environment's ambient light, as if there were no probe.
    environment,
    /// `ambient_color` times `ambient_energy`.
    color,
    /// The diffuse light of the capture (spherical harmonics) times `ambient_energy`.
    captured,
};

/// A box whose surfaces reflect a capture of the scene around its centre.
pub const ReflectionProbe3D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"3d";
    enabled: bool = true,
    /// Half the size of the box along its local axes, in metres, before the entity's scale.
    extents: Vec3 = .{ .x = 5, .y = 3, .z = 5 },
    /// When the probe captures the scene.
    capture: Capture = .once,
    /// Turn the reflection vector to where it meets the box, as seen from the box's centre, so that the reflection
    /// of a room lines up with its walls. Off, the capture is taken as infinitely far, like the sky.
    box_projection: bool = false,
    /// Metres inside the box's faces over which the probe's share rises from nothing to all. 0 is a hard edge.
    blend_distance: f32 = 1,
    /// The capture draws no sky and lights the scene without the environment's ambient light and reflections, for a
    /// room the sky does not reach. With `ambient` `.color` the capture's own ambient light is that colour.
    interior: bool = false,
    /// The diffuse ambient light of the surfaces in the box.
    ambient: Ambient = .environment,
    /// sRGB; the ambient light with `ambient` `.color`.
    ambient_color: m.Color = .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 },
    /// Multiplies the ambient light of `.color` and of `.captured`.
    ambient_energy: f32 = 1,
    /// Multiplies the reflection.
    intensity: f32 = 1,
    /// Pixels along a side of each of the six faces of a capture, 32 to 1024. The prefiltered map is
    /// `map_w` x `map_h` whatever this is.
    resolution: u32 = 128,
    /// Metres from the centre the capture sees; farther meshes are not drawn.
    max_distance: f32 = 100,
    /// The capture draws a mesh when the two share a bit of this and the mesh's `layers`. Twenty bits.
    cull_mask: u32 = 0xfffff,
    rt: Runtime = .{},

    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .extents = .{ .min = 0.05, .max = 1000, .step = 0.05 },
        .blend_distance = .{ .min = 0, .max = 100, .step = 0.05 },
        .ambient_color = .{ .when = .{ .ambient = .{.color} } },
        .ambient_energy = .{ .min = 0, .max = 8, .step = 0.02 },
        .intensity = .{ .min = 0, .max = 8, .step = 0.02 },
        .resolution = .{ .min = 32, .max = 1024, .step = 32 },
        .max_distance = .{ .min = 0.5, .max = 5000, .step = 0.5 },
        .cull_mask = .{ .bits = @import("components.zig").mesh_bits },
    };

    pub const Runtime = struct {
        requests: u32 = 0,
    };

    /// Asks for a capture in the next frame, whatever `capture` is.
    pub fn requestCapture(p: *ReflectionProbe3D) void {
        p.rt.requests +%= 1;
    }
};

pub const Packed = extern struct {
    /// World position to the box: -1 to 1 along each axis inside it.
    row0: [4]f32,
    row1: [4]f32,
    row2: [4]f32,
    /// Half sizes of the box in metres, blend distance.
    extents: [4]f32,
    /// Where the capture was taken (the box's centre), layer of the array.
    center: [4]f32,
    /// Intensity, 1 with box projection, ambient (0 environment, 1 colour, 2 captured), ambient energy.
    params: [4]f32,
    /// The linear ambient colour times the ambient energy.
    color: [4]f32,
    /// The half axes of the box in the world; the first has the radius of the sphere around it.
    half_x: [4]f32,
    half_y: [4]f32,
    half_z: [4]f32,
};

comptime {
    std.debug.assert(@sizeOf(Packed) == texels_per_probe * 16);
}

pub fn pack(p: ReflectionProbe3D, world: Mat4, layer: u32) Packed {
    const ext = Vec3.v(@max(p.extents.x, 1e-3), @max(p.extents.y, 1e-3), @max(p.extents.z, 1e-3));
    const inv = world.inverseAffine().m;
    const hx = world.axis(0).scale(ext.x);
    const hy = world.axis(1).scale(ext.y);
    const hz = world.axis(2).scale(ext.z);
    const c = world.position();
    const amb = p.ambient_color.toLinear();
    const e = @max(p.ambient_energy, 0);
    const mode: f32 = switch (p.ambient) {
        .environment => 0,
        .color => 1,
        .captured => 2,
    };
    return .{
        .row0 = .{ inv[0] / ext.x, inv[4] / ext.x, inv[8] / ext.x, inv[12] / ext.x },
        .row1 = .{ inv[1] / ext.y, inv[5] / ext.y, inv[9] / ext.y, inv[13] / ext.y },
        .row2 = .{ inv[2] / ext.z, inv[6] / ext.z, inv[10] / ext.z, inv[14] / ext.z },
        .extents = .{ hx.length(), hy.length(), hz.length(), @max(p.blend_distance, 0) },
        .center = .{ c.x, c.y, c.z, @floatFromInt(layer) },
        .params = .{ @max(p.intensity, 0), if (p.box_projection) 1 else 0, mode, e },
        .color = .{ amb.r * e, amb.g * e, amb.b * e, 0 },
        .half_x = .{ hx.x, hx.y, hx.z, hx.add(hy).add(hz).length() },
        .half_y = .{ hy.x, hy.y, hy.z, 0 },
        .half_z = .{ hz.x, hz.y, hz.z, 0 },
    };
}

pub const Job = struct {
    slot: u8,
    pos: Vec3,
    res: u32,
    far: f32,
    interior: bool,
    ambient: [3]f32,
    mask: u32,
    box: m3.Aabb,
    radius: f32,
};

const no_key = std.math.maxInt(u64);

const Slot = struct {
    key: u64 = no_key,
    hash: u64 = 0,
    requests: u32 = 0,
    valid: bool = false,
};

const Candidate = struct {
    key: u64,
    probe: ReflectionProbe3D,
    world: Mat4,
    d2: f32,
    volume: f32,
    slot: u8 = 0,
};

pub const Probes = struct {
    slots: [max_probes]Slot = @splat(.{}),
    candidates: std.ArrayList(Candidate) = .empty,
    packed_list: [max_probes]Packed = undefined,
    n_packed: u32 = 0,
    jobs: [max_captures_per_frame]Job = undefined,
    n_jobs: u32 = 0,
    frame: u32 = std.math.maxInt(u32),
    done: bool = true,
    cursor: u32 = 0,
    warned: bool = false,

    pub fn plan(self: *Probes, o: struct { w: *ecs.World, eye: Vec3, frame: u32, headless: bool }) void {
        if (o.frame == self.frame) return;
        self.frame = o.frame;
        self.done = false;
        self.n_jobs = 0;
        self.n_packed = 0;
        self.candidates.clearRetainingCapacity();
        var it = o.w.query(.{ ReflectionProbe3D, tr.GlobalTransform3D }).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(ReflectionProbe3D), ch.slice(tr.GlobalTransform3D)) |ent, p, g| {
                if (!p.enabled) continue;
                const world = Mat4.compose(g.pos, g.rot, g.scale);
                const ext = Vec3.v(world.axis(0).length() * p.extents.x, world.axis(1).length() * p.extents.y, world.axis(2).length() * p.extents.z);
                const reach = @max(g.pos.sub(o.eye).length() - ext.length(), 0);
                self.candidates.append(alloc, .{
                    .key = @as(u32, @bitCast(ent)),
                    .probe = p,
                    .world = world,
                    .d2 = reach * reach,
                    .volume = ext.x * ext.y * ext.z,
                }) catch @panic("oom");
            }
        }
        const all = self.candidates.items;
        if (all.len > max_probes) {
            std.sort.pdq(Candidate, all, {}, nearer);
            if (!self.warned) log.warn("render3d: more than {d} reflection probes, the farthest from the camera are not used\n", .{max_probes});
            self.warned = true;
        }
        const kept = all[0..@min(all.len, max_probes)];
        var used = std.bit_set.Integer(max_probes).empty;
        for (kept) |*cd| {
            cd.slot = no_slot;
            for (self.slots, 0..) |s, i| {
                if (s.key != cd.key) continue;
                cd.slot = @intCast(i);
                used.set(i);
                break;
            }
        }
        for (kept) |*cd| {
            if (cd.slot != no_slot) continue;
            for (0..max_probes) |i| {
                if (used.isSet(i)) continue;
                used.set(i);
                cd.slot = @intCast(i);
                self.slots[i] = .{ .key = cd.key };
                break;
            }
        }
        for (0..max_probes) |i| {
            if (!used.isSet(i)) self.slots[i] = .{};
        }
        self.schedule(kept, o.headless);
        std.sort.pdq(Candidate, kept, {}, smaller);
        for (kept) |cd| {
            if (!self.slots[cd.slot].valid and !self.scheduled(cd.slot)) continue;
            self.packed_list[self.n_packed] = pack(cd.probe, cd.world, cd.slot);
            self.n_packed += 1;
        }
    }

    const no_slot: u8 = 0xff;

    fn schedule(self: *Probes, kept: []Candidate, headless: bool) void {
        if (kept.len == 0) return;
        var order: [max_probes]u8 = undefined;
        var n: usize = 0;
        for ([_]bool{ true, false }) |first_capture| for (0..kept.len) |k| {
            const i = (k + self.cursor) % kept.len;
            if (self.slots[kept[i].slot].valid == !first_capture) {
                order[n] = @intCast(i);
                n += 1;
            }
        };
        self.cursor +%= 1;
        for (order[0..n]) |i| {
            if (self.n_jobs >= max_captures_per_frame) break;
            const cd = &kept[i];
            const s = &self.slots[cd.slot];
            const h = hashOf(cd.probe, cd.world);
            const due = !s.valid or s.requests != cd.probe.rt.requests or switch (cd.probe.capture) {
                .once => s.hash != h,
                .on_request => false,
                .every_frame => true,
            };
            if (!due) continue;
            s.hash = h;
            s.requests = cd.probe.rt.requests;
            if (headless) s.valid = true;
            const amb = cd.probe.ambient_color.toLinear();
            const e = @max(cd.probe.ambient_energy, 0);
            const hx = cd.world.axis(0).scale(cd.probe.extents.x);
            const hy = cd.world.axis(1).scale(cd.probe.extents.y);
            const hz = cd.world.axis(2).scale(cd.probe.extents.z);
            const reach = Vec3.v(@abs(hx.x) + @abs(hy.x) + @abs(hz.x), @abs(hx.y) + @abs(hy.y) + @abs(hz.y), @abs(hx.z) + @abs(hy.z) + @abs(hz.z));
            const c = cd.world.position();
            self.jobs[self.n_jobs] = .{
                .slot = cd.slot,
                .pos = cd.world.position(),
                .res = std.math.clamp(cd.probe.resolution, 32, 1024),
                .far = @max(cd.probe.max_distance, 0.5),
                .interior = cd.probe.interior,
                .ambient = if (cd.probe.ambient == .color) .{ amb.r * e, amb.g * e, amb.b * e } else .{ 0, 0, 0 },
                .mask = cd.probe.cull_mask & 0xfffff,
                .box = .{ .min = c.sub(reach), .max = c.add(reach) },
                .radius = hx.add(hy).add(hz).length(),
            };
            self.n_jobs += 1;
        }
    }

    fn scheduled(self: *const Probes, slot: u8) bool {
        for (self.jobs[0..self.n_jobs]) |j| if (j.slot == slot) return true;
        return false;
    }

    pub fn pending(self: *const Probes) []const Job {
        return if (self.done) &.{} else self.jobs[0..self.n_jobs];
    }

    pub fn taken(self: *Probes) void {
        for (self.jobs[0..self.n_jobs]) |j| self.slots[j.slot].valid = true;
        self.done = true;
    }

    pub fn list(self: *const Probes) []const Packed {
        return self.packed_list[0..self.n_packed];
    }

    pub fn deinit(self: *Probes) void {
        self.candidates.deinit(alloc);
    }
};

fn nearer(_: void, a: Candidate, b: Candidate) bool {
    if (a.d2 != b.d2) return a.d2 < b.d2;
    return a.key < b.key;
}

fn smaller(_: void, a: Candidate, b: Candidate) bool {
    if (a.volume != b.volume) return a.volume < b.volume;
    return a.key < b.key;
}

fn hashOf(p: ReflectionProbe3D, world: Mat4) u64 {
    var h = std.hash.Wyhash.init(0x9e0be);
    inline for (@typeInfo(ReflectionProbe3D).@"struct".field_names) |name| {
        if (comptime !std.mem.eql(u8, name, "rt")) h.update(std.mem.asBytes(&@field(p, name)));
    }
    h.update(std.mem.asBytes(&world.m));
    return h.final();
}

const Work = struct {
    res: u32 = 0,
    faces: [6]sg.Image = @splat(.{}),
    face_att: [6]sg.View = @splat(.{}),
    face_tex: [6]sg.View = @splat(.{}),
    depth: sg.Image = .{},
    depth_att: sg.View = .{},
    src: sg.Image = .{},
    src_tex: sg.View = .{},
    src_att: [max_src_mips]sg.View = @splat(.{}),
    src_w: i32 = 0,
    src_h: i32 = 0,
    src_mips: i32 = 0,

    fn make(res: u32) Work {
        var wk: Work = .{ .res = res };
        const r: i32 = @intCast(res);
        for (0..6) |f| {
            wk.faces[f] = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = r, .height = r, .pixel_format = .RGBA16F });
            wk.face_att[f] = sg.makeView(.{ .color_attachment = .{ .image = wk.faces[f] } });
            wk.face_tex[f] = sg.makeView(.{ .texture = .{ .image = wk.faces[f] } });
        }
        wk.depth = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = r, .height = r, .pixel_format = .DEPTH });
        wk.depth_att = sg.makeView(.{ .depth_stencil_attachment = .{ .image = wk.depth } });
        wk.src_w = 4 * r;
        wk.src_h = 2 * r;
        wk.src_mips = @min(@as(i32, std.math.log2_int(u32, @intCast(wk.src_h))) + 1, max_src_mips);
        wk.src = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = wk.src_w, .height = wk.src_h, .num_mipmaps = wk.src_mips, .pixel_format = .RGBA16F });
        wk.src_tex = sg.makeView(.{ .texture = .{ .image = wk.src } });
        for (0..@intCast(wk.src_mips)) |k| wk.src_att[k] = sg.makeView(.{ .color_attachment = .{ .image = wk.src, .mip_level = @intCast(k) } });
        return wk;
    }

    fn destroy(wk: *Work) void {
        if (wk.res == 0) return;
        for (0..6) |f| {
            sg.destroyView(wk.face_att[f]);
            sg.destroyView(wk.face_tex[f]);
            sg.destroyImage(wk.faces[f]);
        }
        sg.destroyView(wk.depth_att);
        sg.destroyImage(wk.depth);
        for (wk.src_att[0..@intCast(wk.src_mips)]) |v| sg.destroyView(v);
        sg.destroyView(wk.src_tex);
        sg.destroyImage(wk.src);
        wk.* = .{};
    }
};

const max_src_mips = 12;

const sh_source_w = 64;

pub const Gpu = struct {
    array: sg.Image = .{},
    array_tex: sg.View = .{},
    array_att: [max_probes + 1][@intCast(levels)]sg.View = undefined,
    dummy: sg.Image = .{},
    dummy_tex: sg.View = .{},
    smp: sg.Sampler = .{},
    work: Work = .{},
    equirect_pipe: sg.Pipeline = .{},
    sh_pipe: sg.Pipeline = .{},
    filter_pipe: sg.Pipeline = .{},
    list: sg.Image = .{},
    list_tex: sg.View = .{},
    list_store: sg.View = .{},
    captured: bool = false,

    pub fn view(self: *Gpu) sg.View {
        if (self.captured) return self.array_tex;
        if (self.dummy.id == 0) {
            const black = [4]u8{ 0, 0, 0, 255 };
            self.dummy = sg.makeImage(.{ .type = .ARRAY, .width = 1, .height = 1, .num_slices = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &black, .size = 4 } });
            self.dummy_tex = sg.makeView(.{ .texture = .{ .image = self.dummy } });
        }
        return self.dummy_tex;
    }

    fn ensureArray(self: *Gpu) void {
        if (self.array.id != 0) return;
        self.array = sg.makeImage(.{
            .type = .ARRAY,
            .usage = .{ .color_attachment = true },
            .width = map_w,
            .height = map_h,
            .num_slices = max_probes + 1,
            .num_mipmaps = levels,
            .pixel_format = .RGBA16F,
        });
        self.array_tex = sg.makeView(.{ .texture = .{ .image = self.array } });
        for (0..max_probes + 1) |l| for (0..@intCast(levels)) |k| {
            self.array_att[l][k] = sg.makeView(.{ .color_attachment = .{ .image = self.array, .mip_level = @intCast(k), .slice = @intCast(l) } });
        };
    }

    pub fn begin(self: *Gpu, o: struct { res: u32, list_w: i32, list_h: i32 }) *const Work {
        self.ensureArray();
        if (self.work.res != o.res) {
            self.work.destroy();
            self.work = Work.make(o.res);
        }
        if (self.list.id == 0) {
            self.list = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = o.list_w, .height = o.list_h, .pixel_format = .R32UI });
            self.list_tex = sg.makeView(.{ .texture = .{ .image = self.list } });
            self.list_store = sg.makeView(.{ .storage_image = .{ .image = self.list } });
        }
        if (self.smp.id == 0) self.smp = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        return &self.work;
    }

    fn pipe(slot: *sg.Pipeline, shader: sg.Shader) sg.Pipeline {
        if (slot.id != 0) return slot.*;
        var d: sg.PipelineDesc = .{ .shader = shader, .cull_mode = .NONE };
        d.color_count = 1;
        d.colors[0].pixel_format = .RGBA16F;
        d.depth.pixel_format = .NONE;
        slot.* = sg.makePipeline(d);
        return slot.*;
    }

    pub fn finish(self: *Gpu, gx: *gfx.Gfx, slot: u8) void {
        const wk = &self.work;
        const top_left = sg.queryFeatures().origin_top_left;
        const eq_pipe = pipe(&self.equirect_pipe, gx.programShader("probe_equirect", shd_probe.probeEquirectShaderDesc));
        for (0..@intCast(wk.src_mips)) |k| {
            const w: i32 = @max(wk.src_w >> @intCast(k), 1);
            const h: i32 = @max(wk.src_h >> @intCast(k), 1);
            beginTarget(.{ .att = wk.src_att[k], .keep = k > 0 });
            sg.applyPipeline(eq_pipe);
            sg.applyViewport(0, 0, w, h, top_left);
            var bind = sg.Bindings{};
            inline for (.{ shd_probe.VIEW_face0, shd_probe.VIEW_face1, shd_probe.VIEW_face2, shd_probe.VIEW_face3, shd_probe.VIEW_face4, shd_probe.VIEW_face5 }, 0..) |v, f| bind.views[v] = wk.face_tex[f];
            bind.samplers[shd_probe.SMP_face_smp] = self.smp;
            sg.applyBindings(bind);
            const taps: f32 = @floatFromInt(std.math.clamp(@as(i32, 1) << @intCast(@min(k, 4)), 1, 16));
            const p = shd_probe.ProbeEquirectParams{ .p0 = .{ @floatFromInt(w), @floatFromInt(h), taps, if (top_left) 1 else 0 } };
            sg.applyUniforms(shd_probe.UB_probe_equirect_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }

        var sh_mip: i32 = 0;
        while (sh_mip + 1 < wk.src_mips and (wk.src_w >> @intCast(sh_mip)) > sh_source_w) sh_mip += 1;
        const sh_pipe = pipe(&self.sh_pipe, gx.programShader("probe_sh", shd_probe.probeShShaderDesc));
        beginTarget(.{ .att = self.array_att[sh_layer][0], .keep = true });
        sg.applyPipeline(sh_pipe);
        sg.applyViewport(0, 0, map_w, map_h, top_left);
        var sb = sg.Bindings{};
        sb.views[shd_probe.VIEW_sh_src] = wk.src_tex;
        sb.samplers[shd_probe.SMP_sh_smp] = self.smp;
        sg.applyBindings(sb);
        const sp = shd_probe.ProbeShParams{ .p0 = .{ @floatFromInt(@max(wk.src_w >> @intCast(sh_mip), 1)), @floatFromInt(@max(wk.src_h >> @intCast(sh_mip), 1)), @floatFromInt(sh_mip), @floatFromInt(slot) } };
        sg.applyUniforms(shd_probe.UB_probe_sh_params, sg.asRange(&sp));
        sg.draw(0, 3, 1);
        sg.endPass();

        defer self.captured = true;
        const filter = pipe(&self.filter_pipe, gx.programShader("env_filter", shd_envfilter.envFilterShaderDesc));
        for (0..@intCast(levels)) |k| {
            const w: i32 = @max(map_w >> @intCast(k), 1);
            const h: i32 = @max(map_h >> @intCast(k), 1);
            beginTarget(.{ .att = self.array_att[slot][k], .keep = true });
            sg.applyPipeline(filter);
            sg.applyViewport(0, 0, w, h, top_left);
            var bind = sg.Bindings{};
            bind.views[shd_envfilter.VIEW_src] = wk.src_tex;
            bind.samplers[shd_envfilter.SMP_smp] = self.smp;
            sg.applyBindings(bind);
            var p = std.mem.zeroes(shd_envfilter.FsParams);
            p.p0 = .{ @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(levels - 1)), 0, @floatFromInt(wk.src_w), @floatFromInt(wk.src_h) };
            p.p1 = .{ @floatFromInt(w), @floatFromInt(h), @floatFromInt(wk.src_mips), 0 };
            sg.applyUniforms(shd_envfilter.UB_fs_params, sg.asRange(&p));
            sg.draw(0, 3, 1);
            sg.endPass();
        }
    }

    pub fn invalidatePipelines(self: *Gpu) void {
        for ([_]*sg.Pipeline{ &self.equirect_pipe, &self.sh_pipe, &self.filter_pipe }) |p| if (p.id != 0) {
            sg.destroyPipeline(p.*);
            p.* = .{};
        };
    }
};

/// A pass into one level of an image with mips or layers. `o.keep` loads it: sokol on Vulkan tracks one access state
/// per image, so a pass that does not load drops every level and layer, not only its own.
fn beginTarget(o: struct { att: sg.View, keep: bool }) void {
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = if (o.keep) .LOAD else .DONTCARE, .store_action = .STORE };
    var at = sg.Attachments{};
    at.colors[0] = o.att;
    sg.beginPass(.{ .action = pa, .attachments = at });
}

pub const faces = @import("shadow.zig").point_faces;

pub fn faceView(pos: Vec3, f: usize) Mat4 {
    return Mat4.lookAt(pos, pos.add(faces[f].fwd), faces[f].up);
}

pub fn nearOf(far: f32) f32 {
    return std.math.clamp(far * 0.0005, 0.02, 0.5);
}

pub fn faceProjection(far: f32) Mat4 {
    return Mat4.perspective(std.math.pi / 2.0, 1, nearOf(far), far);
}
