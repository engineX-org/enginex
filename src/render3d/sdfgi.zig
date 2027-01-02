//! Signed distance field global illumination, the `sdfgi` stage (`render.zig` calls `run` before the opaque
//! pass).
//!
//! Cascades. `Environment.sdfgi_cascades` grids of `cells` x (`cells` * `sdfgi_y_scale`) x `cells` cells follow
//! the camera. The first has cells of `sdfgi_min_cell_size` metres and each next has cells twice as large,
//! so it covers twice the extent. A grid moves in steps of one probe spacing when the camera has left its
//! middle; the cell with lattice coordinates L (whole cells, anchored at the world origin) lives at L modulo
//! the size of the grid, so only the cells the move uncovers are written again.
//!
//! Voxels. The meshes with `gi_mode == .static` are voxelised on the GPU: the CPU lists the world space
//! triangles that touch the cells to write (a mesh whose transform, asset, tint or visibility changed marks its
//! old and new bounds dirty, a moved grid the slab it uncovered), and one compute thread per triangle writes its
//! albedo (base colour times the average of the base colour texture and the mesh's `tint`, none for metal),
//! normal and emission into every cell it overlaps. Skinned meshes, blended primitives and `.dynamic` or `.disabled` meshes
//! never go in. The level 0 triangles of a visible terrain's chunks go in as patches, each with the colour of
//! its vertices; a chunk whose triangles, colours or transform changed marks its old and new bounds dirty.
//!
//! Distance field. After the cells of a cascade changed, jump flooding finds the nearest solid cell of
//! every cell; the field holds the distance to it in cells and the offset to it.
//!
//! Light. Each solid cell holds the radiance it leaves: albedo / pi times the sun and the lights that reach
//! it (shadowed by marching the distance fields, so lights and shadows work off screen and beyond the shadow
//! maps), plus its emission, plus `sdfgi_bounce_feedback` times the probes' irradiance times the albedo.
//!
//! Probes. Every cascade has a sparse lattice of probes, `probe_spacing` cells apart. A probe sees the voxel light along
//! `sdfgi_probe_ray_count` rays in every frame (all probes of all cascades, whatever changed), keeps what they found as
//! spherical harmonics of order 2 in one of `history_slots` slots, and shows the average of the slots as an octahedral
//! radiance map (8 x 8 directions in a tile with a border of one texel) and an irradiance map (6 x 6). The rays of slot s
//! are the directions s, s + slots, s + 2 slots ... of a spiral over the sphere that starts at an angle of its own for
//! each probe, so the slots together cover it evenly. A changed light moves the average one slot a frame, in steps that
//! are the same in every frame, and a light that does not change gives the same rays and the same slots again and again:
//! the picture does not move and the work does not depend on the light. The probe image shows a blend of the average into
//! what the probe showed (`display_blend`), so that a light that changes everywhere at once, a mesh that gives off light
//! and moves, fades in steps that shrink. A probe lives at its lattice index modulo the probe counts, so a moved grid keeps
//! the probes it still covers; the probes it uncovers, and a cascade that starts from nothing, run rounds of `history_slots`
//! slots in the frame (and a cascade whose voxels changed does the same, so that its light is in all slots at once).
//!
//! Voxel light. The direct light and the bounce of the cells are computed for a slab in every `cell_slices` of them in each
//! frame, so that a light that moves is followed in every frame at the same cost.
//!
//! Occlusion. Probes are far apart, so every cell of a cascade also stores how much each of the 8 probes of the probe
//! cube around it sees it (marched through the distance field when the field is built). The mesh passes
//! (`pbr.glsl`) weight the 8 probes around a point by their trilinear share times that visibility, blended between
//! the cells around the point, so light neither leaks through walls nor shows the lattice. Where none of them sees
//! the point it keeps a small share of the light without the test. The finest cascade that has the point blends into
//! the next at its edge, and rough reflections come from the radiance maps. Where no cascade reaches, the sky's
//! ambient light stays.
//!
//! Every volume is a 2D image of its slices side by side, as in
//! `volfog.zig`, because sokol's Vulkan backend rejects 3D storage image views.
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const assets = @import("assets.zig");
const envm = @import("environment.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const lights_mod = @import("lights.zig");
const m3 = @import("../math3d.zig");
const SurfaceMaterial = @import("components.zig").SurfaceMaterial;

const shd = @import("shd_sdfgi");

const Vec3 = m3.Vec3;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const alloc = fileio.alloc;

pub const GiParams = shd.GiParams;

/// Cells of a cascade along x and z (and along y at `sdfgi_y_scale` 1). The finest cascade has to reach the farthest
/// surface of a room, which at the default cell size is 9.6 m from the camera.
pub const cells: i32 = 96;
/// Cells between two probes.
pub const probe_spacing: i32 = 6;
pub const max_cascades = 8;
/// Lights (point and spot) that light the voxels, nearest the camera first.
pub const max_lights = 64;
/// Triangles one frame voxelises.
pub const max_tris: u32 = 1 << 20;

const tile_rad = 10;
const tile_irr = 8;
const tiles_per_row = 128;
const tri_w = 4096;
/// Frames of rays that a probe keeps, each as spherical harmonics (9 texels of 8 bytes): what the probe shows is their
/// average, so a changed light takes this many frames to arrive in full. 21 MB at the default 4 cascades.
pub const history_slots: u32 = 24;
/// The share of the light a probe shows that comes from the average of the slots in each frame. Less than 1, so that a
/// light that changes in all probes at once (a lamp that goes on, a mesh that moves) fades in steps that shrink.
const display_blend: f32 = 0.2;
/// Rays per probe in a frame, at most: the threads of a workgroup.
const max_rays: u32 = 64;
/// The direct light and the bounce of the voxels are computed for a share of the cells in each frame.
const cell_slices: u32 = 4;
/// A light that changes within this many frames of a warm-up warms up again.
const warm_grace: u32 = 6;
/// Rounds that write the first slot again and again before the slots are filled, for a cascade whose voxels changed or
/// that starts from nothing.
const bounce_rounds: u32 = 16;
/// Rounds that fill the history of the new probes of a moved grid; the frames after refresh the other slots.
const scroll_rounds: u32 = 12;
/// Grids whose middle is no farther than this many cells from the camera stay put.
const scroll_slack: i32 = probe_spacing / 2;

/// What a mesh looks like to the light: colour that bounces and light it gives off.
pub const Look = struct { albedo: [3]f32, emission: [3]f32 };

/// A mesh the voxels are made of.
pub const Static = struct {
    id: u32,
    asset: assets.Handle,
    world: Mat4,
    /// The material the mesh is drawn with: part of what its look depends on.
    effect: u16,
    /// The mesh's `Mesh3D.materials`: the surfaces they name draw with theirs instead of `effect`.
    surfaces: []const SurfaceMaterial = &.{},
    /// The mesh's `Mesh3D.hidden_nodes`: the instances below them are not in the field.
    hidden: []const []const u8 = &.{},
    /// The linear colour of the mesh's `Mesh3D.tint`, which multiplies its albedo.
    tint: [3]f32 = .{ 1, 1, 1 },
};

/// Triangles the voxels are made of that are not a model's: a chunk of a terrain. They give off no light.
pub const Patch = struct {
    id: u63,
    /// Differs whenever the triangles or their colours changed since a frame that had the patch.
    version: u64,
    world: Mat4,
    /// The box of the triangles in the world.
    bounds: Aabb,
    positions: []const Vec3,
    /// The linear colour that bounces off each position, 255 for 1.
    albedo: []const [4]u8,
    /// Three per triangle, counter-clockwise on its front, each counted from `first_vertex`.
    indices: []const u32,
    first_vertex: u32,
};

pub const Sky = struct {
    /// 0 two colours, 1 image, 2 flat colour, 3 none.
    mode: u8 = 0,
    scale: f32 = 1,
    top_mip: f32 = 0,
    color: [3]f32 = .{ 0, 0, 0 },
    ambient_sky: [3]f32 = .{ 0, 0, 0 },
    ambient_ground: [3]f32 = .{ 0, 0, 0 },
    view: sg.View = .{},
    sampler: sg.Sampler = .{},
};

pub const LookFn = *const fn (gx: *gfx.Gfx, effect: u16, prim: *const assets.Prim) Look;

pub const Run = struct {
    pass: *Pass,
    gfx: *gfx.Gfx,
    set: usize,
    env: *const envm.Environment,
    cam_pos: Vec3,
    statics: []const Static,
    patches: []const Patch,
    models: assets.Table,
    lights: []const lights_mod.Packed,
    sun_dir: ?Vec3,
    sun_color: [3]f32,
    sky: Sky,
    look: LookFn,
    cuts: u32,
    epoch: u32,

    /// Runs the passes for one view. Returns false (and leaves the view without SDFGI) for a camera or settings the
    /// grids cannot follow.
    pub fn run(r: Run) bool {
        const e = r.env;
        const s = &r.pass.sets[r.set];
        const ncas: u32 = std.math.clamp(e.sdfgi_cascades, 1, max_cascades);
        const cell0 = std.math.clamp(e.sdfgi_min_cell_size, 0.02, 8);
        const d = Dims.of(e.sdfgi_y_scale);
        const key = Key{ .cascades = ncas, .dims = d, .cell_bits = @bitCast(cell0) };
        if (!s.allocated or !std.meta.eql(s.key, key)) r.pass.allocate(s, key);
        const nc: i32 = @intCast(ncas);

        const fresh_start = !s.have_history;
        const reset = fresh_start or s.prev_epoch != r.epoch or s.prev_cuts != r.cuts;
        s.prev_epoch = r.epoch;
        s.prev_cuts = r.cuts;
        s.frame_no +%= 1;

        s.dirty.clearRetainingCapacity();
        trackStatics(s, &r);
        s.tri_data.clearRetainingCapacity();

        var p = std.mem.zeroes(GiParams);
        const pg = ProbeGeo.of(d, ncas);
        p.dims = .{ @floatFromInt(d.x), @floatFromInt(d.y), @floatFromInt(d.z), @floatFromInt(ncas) };
        p.atlas = .{ @floatFromInt(d.cols()), @floatFromInt(d.slabRows()), @floatFromInt(d.height()), 0 };
        p.probes = .{ @floatFromInt(pg.n[0]), @floatFromInt(pg.n[1]), @floatFromInt(pg.n[2]), probe_spacing };
        p.patlas = .{ tiles_per_row, @floatFromInt(pg.rows), tile_rad, tile_irr };
        p.pdim = .{ @floatFromInt(pg.w), @floatFromInt(pg.total()), @floatFromInt(pg.rad_h), @floatFromInt(pg.full()) };

        var any_job = false;
        var region: [max_cascades]Aabb = undefined;
        for (0..ncas) |ci| {
            const cs = cellSize(cell0, ci);
            const c = &s.casc[ci];
            if (fresh_start) {
                c.valid = false;
                c.valid_probes = false;
            }
            if (reset) c.warm = true;
            (s).scroll(.{ .ci = ci, .cam = r.cam_pos, .cs = cs, .d = d, .force_full = false });
            c.tri_count = 0;
            if (c.n_boxes > 0) {
                any_job = true;
                var lo = c.boxes[0].lo;
                var hi = c.boxes[0].hi;
                for (c.boxes[1..c.n_boxes]) |b| for (0..3) |i| {
                    lo[i] = @min(lo[i], b.lo[i]);
                    hi[i] = @max(hi[i], b.hi[i]);
                };
                region[ci] = .{
                    .min = Vec3.v(@as(f32, @floatFromInt(lo[0])) * cs, @as(f32, @floatFromInt(lo[1])) * cs, @as(f32, @floatFromInt(lo[2])) * cs),
                    .max = Vec3.v(@as(f32, @floatFromInt(hi[0])) * cs, @as(f32, @floatFromInt(hi[1])) * cs, @as(f32, @floatFromInt(hi[2])) * cs),
                };
                c.tri_first = @intCast(s.tri_data.items.len);
                c.tri_count = gatherTriangles(s, &r, region[ci]);
            }
            c.relit = c.n_boxes > 0;
        }

        if (s.tri_data.items.len > 0) {
            const total: u32 = @intCast(s.tri_data.items.len);
            const rows: u32 = (total * 4 + tri_w - 1) / tri_w;
            if (rows > s.tri_rows) {
                if (s.tri_img.id != 0) {
                    sg.destroyView(s.tri_view);
                    sg.destroyImage(s.tri_img);
                }
                var cap: u32 = 16;
                while (cap < rows) cap *= 2;
                s.tri_img = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = tri_w, .height = @intCast(cap), .pixel_format = .RGBA32F });
                s.tri_view = sg.makeView(.{ .texture = .{ .image = s.tri_img } });
                s.tri_rows = cap;
            }
            const pad: usize = @as(usize, rows) * (tri_w / 4) - s.tri_data.items.len;
            s.tri_data.appendNTimes(alloc, @as([16]f32, @splat(0)), pad) catch @panic("oom");
            sg.writeImageTransient(.{
                .src = .{ .data = .{ .ptr = s.tri_data.items.ptr, .size = s.tri_data.items.len * 64 }, .bytes_per_row = tri_w * 16 },
                .dst = .{ .image = s.tri_img },
                .size = .{ .width = tri_w, .height = @intCast(rows), .num_slices = 1 },
            });
        }

        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            const cs = cellSize(cell0, ci);
            p.cas[ci] = .{ @floatFromInt(c.origin[0]), @floatFromInt(c.origin[1]), @floatFromInt(c.origin[2]), cs };
            const pk = [3]i32{ @divExact(c.origin[0], probe_spacing), @divExact(c.origin[1], probe_spacing), @divExact(c.origin[2], probe_spacing) };
            p.casp[ci] = .{ @floatFromInt(pk[0]), @floatFromInt(pk[1]), @floatFromInt(pk[2]), 0 };
        }

        if (reset) {
            r.pass.clearImg(s.ring, .{ 0, 0, 0, 0 });
            r.pass.clearImg(s.shown[0], .{ 0, 0, 0, 0 });
            r.pass.clearImg(s.shown[1], .{ 0, 0, 0, 0 });
            r.pass.clearRows(s.probe, .{ 0, 0, 0, 0 }, pg.total());
        }

        if (any_job) for (0..ncas) |ci| {
            const c = &s.casc[ci];
            if (c.n_boxes == 0) continue;
            fillBoxes(&p, c);
            p.job[0] = @floatFromInt(ci);
            {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_vc_albedo] = s.vox_albedo.store;
                bind.views[shd.VIEW_vc_normal] = s.vox_normal.store;
                bind.views[shd.VIEW_vc_emit] = s.vox_emit.store;
                bind.views[shd.VIEW_vc_acc_t] = s.vox_acc_view;
                passFor(.{ .pipe = r.pass.pipe_voxel_clear, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = d.z });
            }
            if (c.tri_count > 0) {
                p.job[1] = @floatFromInt(c.tri_count);
                p.job[2] = @floatFromInt(c.tri_first);
                const g = (c.tri_count + 63) / 64;
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_tri_tex] = s.tri_view;
                bind.views[shd.VIEW_vx_albedo] = s.vox_albedo.store;
                bind.views[shd.VIEW_vx_normal] = s.vox_normal.store;
                bind.views[shd.VIEW_vx_acc_t] = s.vox_acc_view;
                bind.samplers[shd.SMP_vx_fetch] = r.pass.smp_fetch;
                passFor(.{ .pipe = r.pass.pipe_voxel, .bind = bind, .p = &p, .gx = @intCast(@min(g, 4096)), .gy = @intCast((g + 4095) / 4096), .gz = 1 });
                p.step_a[1] = 1;
                passFor(.{ .pipe = r.pass.pipe_voxel, .bind = bind, .p = &p, .gx = @intCast(@min(g, 4096)), .gy = @intCast((g + 4095) / 4096), .gz = 1 });
                p.step_a[1] = 0;
            }
            {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_ve_faces] = s.vox_faces.store;
                bind.views[shd.VIEW_ve_emit] = s.vox_emit.store;
                bind.views[shd.VIEW_ve_acc_t] = s.vox_acc_view;
                passFor(.{ .pipe = r.pass.pipe_voxel_emit, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = d.z });
            }
            {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_ji_vox] = s.vox_albedo.tex;
                bind.views[shd.VIEW_ji_seed] = s.jfa[0].store;
                bind.samplers[shd.SMP_ji_fetch] = r.pass.smp_fetch;
                passFor(.{ .pipe = r.pass.pipe_jfa_init, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = d.z });
            }
            var cur: u1 = 0;
            var step: i32 = 1;
            while (step * 2 < @max(d.x, @max(d.y, d.z))) step *= 2;
            var extra = true;
            while (step >= 1) {
                p.step_a[0] = @floatFromInt(step);
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_js_in] = s.jfa[cur].tex;
                bind.views[shd.VIEW_js_out] = s.jfa[cur ^ 1].store;
                bind.samplers[shd.SMP_js_fetch] = r.pass.smp_fetch;
                passFor(.{ .pipe = r.pass.pipe_jfa_step, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = d.z });
                cur ^= 1;
                if (step == 1 and extra) {
                    extra = false;
                    continue;
                }
                step = @divTrunc(step, 2);
            }
            {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_jf_in] = s.jfa[cur].tex;
                bind.views[shd.VIEW_jf_sdf] = s.sdf.store;
                bind.samplers[shd.SMP_jf_fetch] = r.pass.smp_fetch;
                passFor(.{ .pipe = r.pass.pipe_jfa_final, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = d.z });
            }
            {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_pl_sdf] = s.sdf.tex;
                bind.views[shd.VIEW_pl_out] = s.place.store;
                bind.samplers[shd.SMP_pl_fetch] = r.pass.smp_fetch;
                passFor(.{ .pipe = r.pass.pipe_place, .bind = bind, .p = &p, .gx = groups(tiles_per_row), .gy = groups(pg.rows), .gz = 1 });
            }
            {
                var bind = sg.Bindings{};
                bind.views[shd.VIEW_o_sdf] = s.sdf.tex;
                bind.views[shd.VIEW_o_place] = s.place.tex;
                bind.views[shd.VIEW_o_emit] = s.vox_emit.tex;
                bind.views[shd.VIEW_o_out] = s.probe.store;
                bind.samplers[shd.SMP_o_fetch] = r.pass.smp_fetch;
                passFor(.{ .pipe = r.pass.pipe_occlusion, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = d.z });
            }
        };
        p.job = @splat(0);
        p.box_lo = @splat(@splat(0));
        p.box_hi = @splat(@splat(0));
        p.step_a = @splat(0);

        var lights_buf: [max_lights * 4][4]f32 = undefined;
        @memset(std.mem.sliceAsBytes(&lights_buf), 0);
        const n_lights = @min(r.lights.len, max_lights);
        for (r.lights[0..n_lights], 0..) |l, i| {
            lights_buf[i * 4] = l.pos_range;
            lights_buf[i * 4 + 1] = l.color_kind;
            lights_buf[i * 4 + 2] = l.dir_cos_outer;
            lights_buf[i * 4 + 3] = l.cos_inner_shadow;
        }
        var hasher = std.hash.Wyhash.init(0);
        hasher.update(std.mem.sliceAsBytes(lights_buf[0 .. n_lights * 4]));
        const sun_on = r.sun_dir != null;
        const sd = r.sun_dir orelse Vec3.v(0, 1, 0);
        hasher.update(std.mem.asBytes(&[_]f32{ sd.x, sd.y, sd.z, r.sun_color[0], r.sun_color[1], r.sun_color[2], @floatFromInt(@intFromBool(sun_on)) }));
        hasher.update(std.mem.asBytes(&[_]f32{ r.sky.scale, r.sky.top_mip, r.sky.color[0], r.sky.color[1], r.sky.color[2], @floatFromInt(r.sky.mode), e.sdfgi_bounce_feedback, @floatFromInt(@intFromBool(e.sdfgi_read_sky_light)) }));
        const hash = hasher.final();
        const lights_changed = hash != s.light_hash or reset;
        s.light_hash = hash;
        s.warm_age +|= 1;
        const regrace = lights_changed and !reset and s.warm_age <= warm_grace;
        if (regrace) {
            for (0..ncas) |ci| {
                s.casc[ci].warm = true;
                s.casc[ci].valid_probes = false;
            }
        }

        const extent0 = cellSize(cell0, ncas - 1) * @as(f32, @floatFromInt(d.x));
        p.sun_dir = .{ sd.x, sd.y, sd.z, if (sun_on) 1 else 0 };
        p.sun_col = .{ r.sun_color[0], r.sun_color[1], r.sun_color[2], 0 };
        p.lights_n = .{ @floatFromInt(n_lights), 0, extent0, 1.25 };
        p.env_a = .{ @floatFromInt(r.sky.mode), r.sky.scale, r.sky.top_mip, r.sky.top_mip * 0.6 };
        p.env_col = .{ r.sky.color[0], r.sky.color[1], r.sky.color[2], 0 };
        p.amb_sky = .{ r.sky.ambient_sky[0], r.sky.ambient_sky[1], r.sky.ambient_sky[2], 0 };
        p.amb_gnd = .{ r.sky.ambient_ground[0], r.sky.ambient_ground[1], r.sky.ambient_ground[2], 0 };
        const feedback = std.math.clamp(e.sdfgi_bounce_feedback, 0, 4);
        p.cfg = .{ feedback, 0, 0, if (e.sdfgi_read_sky_light) 1 else 0 };
        p.step_a = .{ 0, 0, 0, if (e.sdfgi_use_occlusion) 1 else 0 };

        const slice: f32 = @floatFromInt(s.frame_no % cell_slices);
        var slabs: i32 = @divExact(d.z, @as(i32, cell_slices));
        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            const all = c.relit or c.warm or c.scrolled or c.changed;
            if (all) slabs = d.z;
            p.casp[ci][3] = 1;
            p.casq[ci] = .{ 1, if (all) 1 else @floatFromInt(cell_slices), 0, slice };
        }
        p.cfg[1] = @floatFromInt(slabs);
        sg.writeImageTransient(.{
            .src = .{ .data = .{ .ptr = &lights_buf, .size = @sizeOf(@TypeOf(lights_buf)) }, .bytes_per_row = max_lights * 4 * 16 },
            .dst = .{ .image = s.lights_img },
            .size = .{ .width = max_lights * 4, .height = 1, .num_slices = 1 },
        });
        {
            var bind = sg.Bindings{};
            bind.views[shd.VIEW_d_albedo] = s.vox_albedo.tex;
            bind.views[shd.VIEW_d_normal] = s.vox_normal.tex;
            bind.views[shd.VIEW_d_sdf] = s.sdf.tex;
            bind.views[shd.VIEW_d_lights] = s.lights_view;
            bind.views[shd.VIEW_d_out] = s.direct.store;
            bind.samplers[shd.SMP_d_fetch] = r.pass.smp_fetch;
            passFor(.{ .pipe = r.pass.pipe_direct, .bind = bind, .p = &p, .gx = groups(d.x), .gy = groups(d.y), .gz = slabs * nc });
        }
        r.pass.passCombine(s, &p, d, slabs * nc);

        const count: u32 = @intCast(pg.count);
        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            const first = ci * @as(usize, @intCast(s.ctl_stride));
            const slot = s.ctl.items[first..][0..count];
            @memset(slot, .{ 255, 0, 0, 0 });
            const new_origin = [3]i32{ @divExact(c.origin[0], probe_spacing), @divExact(c.origin[1], probe_spacing), @divExact(c.origin[2], probe_spacing) };
            if (reset or !c.valid_probes) {
                for (slot) |*t| t.* = .{ 255, 255, 0, 0 };
            } else if (!std.mem.eql(i32, &new_origin, &c.probe_origin)) {
                for (slot, 0..) |*t, pid| {
                    const ti = [3]i32{ @intCast(pid % @as(usize, @intCast(pg.n[0]))), @intCast((pid / @as(usize, @intCast(pg.n[0]))) % @as(usize, @intCast(pg.n[1]))), @intCast(pid / @as(usize, @intCast(pg.n[0] * pg.n[1]))) };
                    var moved = false;
                    for (0..3) |i| {
                        const kn = new_origin[i] + @mod(ti[i] - new_origin[i], pg.n[i]);
                        const ko = c.probe_origin[i] + @mod(ti[i] - c.probe_origin[i], pg.n[i]);
                        if (kn != ko) moved = true;
                    }
                    if (moved) t.* = .{ 255, 255, 0, 0 };
                }
            }
            c.probe_origin = new_origin;
            c.valid_probes = true;
        }
        sg.writeImageTransient(.{
            .src = .{ .data = .{ .ptr = s.ctl.items.ptr, .size = s.ctl.items.len * 4 }, .bytes_per_row = tiles_per_row * 4 },
            .dst = .{ .image = s.ctl_img },
            .size = .{ .width = tiles_per_row, .height = nc * pg.rows, .num_slices = 1 },
        });

        const wanted = std.math.clamp(e.sdfgi_warmup_sweeps, 0, 64);
        var rounds: u32 = 0;
        var need: [max_cascades]u32 = @splat(0);
        var lead: u32 = 0;
        var bounce = false;
        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            if (c.warm) {
                if (wanted > 0) lead = bounce_rounds;
            } else if (c.changed and !c.scrolled) lead = bounce_rounds;
            if (c.warm or c.changed) bounce = true;
        }
        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            if (c.warm) {
                need[ci] = @max(wanted, 1);
            } else if (c.scrolled) {
                need[ci] = @max(@min(wanted, scroll_rounds), 1);
            } else if (c.changed) {
                need[ci] = history_slots;
            }
            if (need[ci] > 0) need[ci] += lead;
            rounds = @max(rounds, need[ci]);
        }
        const rays = rayCount(e.sdfgi_probe_ray_count);
        p.cfg = .{ feedback, @floatFromInt(slabs), display_blend, if (e.sdfgi_read_sky_light) 1 else 0 };
        var it: u32 = 0;
        while (it < rounds) : (it += 1) {
            for (0..ncas) |ci| {
                const c = &s.casc[ci];
                const only_new: f32 = if (c.scrolled and !c.warm and !c.changed) 1 else 0;
                const fill = (it == 0 and (c.warm or c.scrolled)) or (it < lead and c.warm);
                p.casq[ci] = .{ if (it < need[ci]) 1 else 0, 1, if (fill) 1 else 0, only_new };
            }
            p.ring = .{ @floatFromInt(rays), 1, @floatFromInt(@max(it, lead) - lead), history_slots };
            p.cfg[1] = @floatFromInt(d.z);
            if (it > 0 and feedback > 0 and bounce) r.pass.passCombine(s, &p, d, d.z * nc);
            (s).passTrace(.{ .pass = r.pass, .p = &p, .pg = pg, .sky = r.sky, .ncas = ncas, .count = rays });
            r.pass.passIrradiance(s, &p, pg, ncas);
        }
        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            if (c.warm) {
                if (!regrace) s.warm_age = 0;
                c.warm = false;
            }
        }

        for (0..ncas) |ci| p.casq[ci] = .{ 1, 1, 0, 0 };
        p.cfg[1] = @floatFromInt(slabs);
        p.ring = .{ @floatFromInt(rays), 0, @floatFromInt(s.frame_no % history_slots), history_slots };
        (s).passTrace(.{ .pass = r.pass, .p = &p, .pg = pg, .sky = r.sky, .ncas = ncas, .count = rays });
        r.pass.passIrradiance(s, &p, pg, ncas);
        s.shown_idx ^= 1;

        s.look = .{
            .view = s.probe.tex,
            .f = .{ @floatFromInt(d.x), @floatFromInt(d.y), @floatFromInt(d.z), @floatFromInt(d.cols()) },
            .g = .{ @floatFromInt(pg.total()), @floatFromInt(d.height()), 0, 0 },
            .a = .{ 1, @max(e.sdfgi_energy, 0), @max(e.sdfgi_normal_bias, 0), 0 },
            .b = .{ @floatFromInt(ncas), if (e.sdfgi_use_occlusion) 1 else 0, 0, 0 },
            .c = .{ tiles_per_row, @floatFromInt(pg.rows), tile_rad, tile_irr },
            .d = .{ @floatFromInt(pg.w), @floatFromInt(pg.full()), @floatFromInt(pg.rad_h), 0 },
            .e = .{ @floatFromInt(pg.n[0]), @floatFromInt(pg.n[1]), @floatFromInt(pg.n[2]), probe_spacing },
            .cas = @splat(@splat(0)),
        };
        for (0..ncas) |ci| {
            const c = &s.casc[ci];
            s.look.cas[ci] = .{ @floatFromInt(@divExact(c.origin[0], probe_spacing)), @floatFromInt(@divExact(c.origin[1], probe_spacing)), @floatFromInt(@divExact(c.origin[2], probe_spacing)), cellSize(cell0, ci) };
        }
        s.have_history = true;
        s.ready = true;
        return true;
    }
};

const Dims = struct {
    x: i32,
    y: i32,
    z: i32,

    fn of(y_scale: f32) Dims {
        const want = @as(f32, @floatFromInt(cells)) * std.math.clamp(y_scale, 0.5, 1);
        const q: i32 = @intFromFloat(@round(want / @as(f32, @floatFromInt(probe_spacing))));
        return .{ .x = cells, .y = @max(2 * probe_spacing, q * probe_spacing), .z = cells };
    }

    fn cols(d: Dims) i32 {
        return @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(d.z)))));
    }

    fn slabRows(d: Dims) i32 {
        return @divTrunc(d.z + d.cols() - 1, d.cols());
    }

    /// Texels across one cascade's image, and down it.
    fn width(d: Dims) i32 {
        return d.x * d.cols();
    }

    fn height(d: Dims) i32 {
        return d.y * d.slabRows();
    }

    fn probeCount(d: Dims) [3]i32 {
        return .{ @divTrunc(d.x, probe_spacing), @divTrunc(d.y, probe_spacing), @divTrunc(d.z, probe_spacing) };
    }

    fn eql(a: Dims, b: Dims) bool {
        return a.x == b.x and a.y == b.y and a.z == b.z;
    }
};

/// What an allocation depends on; a change reallocates and starts over.
const Key = struct {
    cascades: u32 = 0,
    dims: Dims = .{ .x = 0, .y = 0, .z = 0 },
    cell_bits: u32 = 0,
};

const Img = struct {
    img: sg.Image = .{},
    tex: sg.View = .{},
    store: sg.View = .{},
    w: i32 = 0,
    h: i32 = 0,
    fmt: sg.PixelFormat = .RGBA16F,

    fn make(w: i32, h: i32, format: sg.PixelFormat) Img {
        const img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = w, .height = h, .pixel_format = format });
        return .{
            .img = img,
            .tex = sg.makeView(.{ .texture = .{ .image = img } }),
            .store = sg.makeView(.{ .storage_image = .{ .image = img } }),
            .w = w,
            .h = h,
            .fmt = format,
        };
    }

    fn destroy(i: *Img) void {
        if (i.img.id == 0) return;
        sg.destroyView(i.store);
        sg.destroyView(i.tex);
        sg.destroyImage(i.img);
        i.* = .{};
    }

    fn bytes(i: Img) usize {
        return @as(usize, @intCast(i.w)) * @as(usize, @intCast(i.h)) * (if (i.fmt == .RGBA8 or i.fmt == .R32UI) @as(usize, 4) else 8);
    }
};

const Entry = struct {
    asset: assets.Handle = assets.invalid,
    effect: u16 = 0,
    surfaces: u64 = 0,
    hidden: u64 = 0,
    tint: [3]f32 = .{ 1, 1, 1 },
    version: u64 = 0,
    rows: [12]f32,
    bounds: Aabb,
    seen: bool = true,
};

const Box = struct { lo: [3]i32, hi: [3]i32 };

const Cascade = struct {
    origin: [3]i32 = .{ 0, 0, 0 },
    /// The voxels of the cascade exist (it was filled once since the last allocation).
    valid: bool = false,
    /// The lattice of the first probe the last frame the probes were chosen.
    probe_origin: [3]i32 = .{ 0, 0, 0 },
    valid_probes: bool = false,
    boxes: [8]Box = undefined,
    n_boxes: u32 = 0,
    tri_first: u32 = 0,
    tri_count: u32 = 0,
    relit: bool = false,
    /// The probes start from nothing (a fresh start, a reset or a jump of the grid): warm them up in this frame.
    warm: bool = false,
    /// This frame's boxes: a slab the grid uncovered, and cells of a mesh that changed.
    scrolled: bool = false,
    changed: bool = false,
};

const Set = struct {
    key: Key = .{},
    allocated: bool = false,
    vox_albedo: Img = .{},
    vox_normal: Img = .{},
    vox_emit: Img = .{},
    vox_faces: Img = .{},
    vox_acc: sg.Buffer = .{},
    vox_acc_view: sg.View = .{},
    vox_acc_bytes: usize = 0,
    sdf: Img = .{},
    place: Img = .{},
    direct: Img = .{},
    light: Img = .{},
    jfa: [2]Img = @splat(.{}),
    ring: Img = .{},
    /// What the probes showed in the last frame and the frame before, as spherical harmonics.
    shown: [2]Img = @splat(.{}),
    shown_idx: u1 = 0,
    probe: Img = .{},
    tri_img: sg.Image = .{},
    tri_view: sg.View = .{},
    tri_rows: u32 = 0,
    lights_img: sg.Image = .{},
    lights_view: sg.View = .{},
    ctl_img: sg.Image = .{},
    ctl_view: sg.View = .{},
    ctl_stride: i32 = 0,
    ctl: std.ArrayList([4]u8) = .empty,
    casc: [max_cascades]Cascade = @splat(.{}),
    table: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
    dirty: std.ArrayList(Aabb) = .empty,
    tri_data: std.ArrayList([16]f32) = .empty,
    light_hash: u64 = 0,
    have_history: bool = false,
    ready: bool = false,
    frame_no: u32 = 0,
    prev_epoch: u32 = 0,
    prev_cuts: u32 = 0,
    /// Frames since a cascade last warmed up.
    warm_age: u32 = 100,
    warned_tris: bool = false,
    /// What the lit passes read this frame.
    look: Lookup = undefined,

    fn track(s: *Set, key: u64, now: Entry) void {
        if (s.table.getPtr(key)) |e| {
            if (e.asset == now.asset and e.effect == now.effect and e.surfaces == now.surfaces and e.hidden == now.hidden and std.mem.eql(f32, &e.tint, &now.tint) and e.version == now.version and std.mem.eql(f32, &e.rows, &now.rows)) {
                e.seen = true;
                return;
            }
            s.dirty.append(alloc, e.bounds) catch @panic("oom");
            s.dirty.append(alloc, now.bounds) catch @panic("oom");
            e.* = now;
        } else {
            s.dirty.append(alloc, now.bounds) catch @panic("oom");
            s.table.put(alloc, key, now) catch @panic("oom");
        }
    }

    fn bytes(s: *const Set) usize {
        var n: usize = 0;
        for ([_]Img{ s.vox_albedo, s.vox_normal, s.vox_emit, s.vox_faces, s.sdf, s.place, s.direct, s.light, s.jfa[0], s.jfa[1], s.ring, s.shown[0], s.shown[1], s.probe }) |i| n += i.bytes();
        return n + s.vox_acc_bytes;
    }

    fn passTrace(s: *Set, o: struct { pass: *const Pass, p: *GiParams, pg: ProbeGeo, sky: Sky, ncas: u32, count: u32 }) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_t_sdf] = s.sdf.tex;
        bind.views[shd.VIEW_t_light] = s.light.tex;
        bind.views[shd.VIEW_t_ctl] = s.ctl_view;
        bind.views[shd.VIEW_t_env] = if (o.sky.view.id != 0) o.sky.view else o.pass.dummy_view;
        bind.views[shd.VIEW_t_normal] = s.vox_normal.tex;
        bind.views[shd.VIEW_t_place] = s.place.tex;
        bind.views[shd.VIEW_t_emit] = s.vox_emit.tex;
        bind.views[shd.VIEW_t_faces] = s.vox_faces.tex;
        bind.views[shd.VIEW_t_out] = s.ring.store;
        bind.samplers[shd.SMP_t_fetch] = o.pass.smp_fetch;
        bind.samplers[shd.SMP_t_env_smp] = if (o.sky.sampler.id != 0) o.sky.sampler else o.pass.smp_linear;
        const slot = o.p.ring[2];
        for (0..o.ncas) |ci| {
            if (o.p.casq[ci][0] < 0.5) continue;
            const rays = raysOf(o.count, ci);
            o.p.ring[0] = @floatFromInt(rays);
            o.p.lights_n[1] = @floatFromInt(ci);
            const threads: i32 = @as(i32, @intCast(rays)) * tiles_per_row * o.pg.rows;
            passFor(.{ .pipe = o.pass.pipe_trace, .bind = bind, .p = o.p, .gx = @divTrunc(threads + 63, 64), .gy = 1, .gz = 1 });
        }
        o.p.lights_n[1] = 0;
        o.p.ring[2] = slot;
    }

    fn scroll(s: *Set, o: struct { ci: usize, cam: Vec3, cs: f32, d: Dims, force_full: bool }) void {
        const c = &s.casc[o.ci];
        c.n_boxes = 0;
        c.scrolled = false;
        c.changed = false;
        const dd = [3]i32{ o.d.x, o.d.y, o.d.z };
        const camc = [3]f32{ o.cam.x, o.cam.y, o.cam.z };
        var target: [3]i32 = undefined;
        for (0..3) |i| target[i] = @as(i32, @intFromFloat(@floor(camc[i] / o.cs))) - @divTrunc(dd[i], 2);
        var full = o.force_full or !c.valid;
        var next = c.origin;
        if (!c.valid) {
            for (0..3) |i| next[i] = floorDiv(target[i], probe_spacing) * probe_spacing;
        } else {
            for (0..3) |i| {
                const diff = target[i] - c.origin[i];
                if (@abs(diff) > scroll_slack) next[i] = c.origin[i] + floorDiv(diff + @divTrunc(probe_spacing, 2), probe_spacing) * probe_spacing;
            }
        }
        const old = c.origin;
        c.origin = next;
        if (!full) {
            for (0..3) |i| if (@abs(next[i] - old[i]) >= dd[i]) {
                full = true;
            };
        }
        if (full) {
            c.valid = true;
            c.warm = true;
            c.scrolled = true;
            c.changed = true;
            c.valid_probes = false;
            addBox(c, .{ .lo = next, .hi = .{ next[0] + o.d.x, next[1] + o.d.y, next[2] + o.d.z } });
            return;
        }
        for (0..3) |i| {
            if (next[i] == old[i]) continue;
            var b = Box{ .lo = next, .hi = .{ next[0] + o.d.x, next[1] + o.d.y, next[2] + o.d.z } };
            if (next[i] > old[i]) {
                b.lo[i] = old[i] + dd[i];
                b.hi[i] = next[i] + dd[i];
            } else {
                b.lo[i] = next[i];
                b.hi[i] = old[i];
            }
            addBox(c, b);
            c.scrolled = true;
        }
        for (s.dirty.items) |bb| if (boxOf(c, o.d, o.cs, bb)) |b| {
            addBox(c, b);
            c.changed = true;
        };
    }
};

const clear_texel = [4]u16{ 0, 0, 0, 0 };

fn makePipe(gx: *gfx.Gfx, name: []const u8, desc: anytype) sg.Pipeline {
    return sg.makePipeline(.{ .compute = true, .shader = gx.programShader(name, desc) });
}

/// What the lit passes need to read the probes of view `set`: the probe image and the numbers `pbr.glsl`
/// takes as `gi_a` (1, energy, normal bias in cells, 0), `gi_b` (cascades, occlusion, 0, 0),
/// `gi_c` (probe tiles per row, tile rows per cascade, radiance tile size, irradiance tile size), `gi_d` (size
/// of the image, first row of the irradiance tiles), `gi_e` (probes per cascade in x, y and z, spacing in
/// cells), `gi_f` (cells of a cascade in x, y and z, cell columns of an image of slices) and `gi_g` (the first row of
/// the cells' visibility in the probe image, rows of a cascade of it); `cas` holds each cascade's first probe lattice and cell size.
pub const Lookup = struct {
    view: sg.View,
    f: [4]f32,
    g: [4]f32,
    a: [4]f32,
    b: [4]f32,
    c: [4]f32,
    d: [4]f32,
    e: [4]f32,
    cas: [max_cascades][4]f32,
};

fn destroyAll(s: *Set) void {
    for ([_]*Img{ &s.vox_albedo, &s.vox_normal, &s.vox_emit, &s.vox_faces, &s.sdf, &s.place, &s.direct, &s.light, &s.jfa[0], &s.jfa[1], &s.ring, &s.shown[0], &s.shown[1], &s.probe }) |i| i.destroy();
    if (s.vox_acc.id != 0) {
        sg.destroyView(s.vox_acc_view);
        sg.destroyBuffer(s.vox_acc);
        s.vox_acc = .{};
        s.vox_acc_view = .{};
        s.vox_acc_bytes = 0;
    }
    if (s.ctl_img.id != 0) {
        sg.destroyView(s.ctl_view);
        sg.destroyImage(s.ctl_img);
        s.ctl_img = .{};
        s.ctl_view = .{};
    }
    s.allocated = false;
}

const ProbeGeo = struct {
    n: [3]i32,
    count: i32,
    rows: i32,
    w: i32,
    rad_h: i32,
    irr_h: i32,
    /// Rows for the visibility of the cells, below the irradiance tiles (see `cs_occlusion`): `height` of a cascade each.
    occ_h: i32,

    fn total(g: ProbeGeo) i32 {
        return g.rad_h + g.irr_h;
    }

    fn full(g: ProbeGeo) i32 {
        return g.total() + g.occ_h;
    }

    fn of(d: Dims, ncas: u32) ProbeGeo {
        const n = d.probeCount();
        const count = n[0] * n[1] * n[2];
        const rows = @divTrunc(count + tiles_per_row - 1, tiles_per_row);
        const nc: i32 = @intCast(ncas);
        return .{ .n = n, .count = count, .rows = rows, .w = @max(tiles_per_row * tile_rad, d.width()), .rad_h = nc * rows * tile_rad, .irr_h = nc * rows * tile_irr, .occ_h = nc * d.height() };
    }
};

fn floorDiv(a: i32, b: i32) i32 {
    return @divFloor(a, b);
}

fn cellSize(cell0: f32, c: usize) f32 {
    return cell0 * @as(f32, @floatFromInt(@as(u32, 1) << @intCast(c)));
}

// ------------------------------------------------------------------------------ the statics

fn trackStatics(s: *Set, r: *const Run) void {
    var it = s.table.valueIterator();
    while (it.next()) |e| e.seen = false;
    for (r.statics) |st| {
        const a = r.models.get(st.asset);
        if (a.skinned()) continue;
        var surfaces: u64 = 0;
        if (st.surfaces.len > 0) {
            var h = std.hash.Wyhash.init(0);
            for (0..a.model.materials.len) |i| h.update(std.mem.asBytes(&SurfaceMaterial.effectOf(st.surfaces, .{ .gx = r.gfx, .model = &a.model, .surface = i, .default = st.effect })));
            surfaces = h.final();
        }
        var hidden: u64 = 0;
        if (st.hidden.len > 0) {
            var h = std.hash.Wyhash.init(0);
            for (a.model.instances) |inst| h.update(&.{@intFromBool(a.model.hides(st.hidden, inst.node))});
            hidden = h.final();
        }
        s.track(st.id, .{ .asset = st.asset, .effect = st.effect, .surfaces = surfaces, .hidden = hidden, .tint = st.tint, .rows = st.world.rows3x4(), .bounds = a.model.bounds.transformed(st.world) });
    }
    for (r.patches) |pa| s.track(@as(u64, 1) << 63 | pa.id, .{ .version = pa.version, .rows = pa.world.rows3x4(), .bounds = pa.bounds });
    var gone: std.ArrayList(u64) = .empty;
    defer gone.deinit(alloc);
    var it2 = s.table.iterator();
    while (it2.next()) |kv| if (!kv.value_ptr.seen) {
        s.dirty.append(alloc, kv.value_ptr.bounds) catch @panic("oom");
        gone.append(alloc, kv.key_ptr.*) catch @panic("oom");
    };
    for (gone.items) |k| _ = s.table.remove(k);
    if (s.dirty.items.len > 64) {
        var u = s.dirty.items[0];
        for (s.dirty.items[1..]) |b| {
            u.min = u.min.min(b.min);
            u.max = u.max.max(b.max);
        }
        s.dirty.clearRetainingCapacity();
        s.dirty.append(alloc, u) catch @panic("oom");
    }
}

fn addBox(c: *Cascade, b: Box) void {
    if (c.n_boxes < c.boxes.len) {
        c.boxes[c.n_boxes] = b;
        c.n_boxes += 1;
        return;
    }
    const last = &c.boxes[c.boxes.len - 1];
    for (0..3) |i| {
        last.lo[i] = @min(last.lo[i], b.lo[i]);
        last.hi[i] = @max(last.hi[i], b.hi[i]);
    }
}

/// The cells of cascade `c` (cell size `cs`) the world box `b` touches, a cell more around it, within the grid.
fn boxOf(c: *const Cascade, d: Dims, cs: f32, b: Aabb) ?Box {
    const dd = [3]i32{ d.x, d.y, d.z };
    const lo_w = [3]f32{ b.min.x, b.min.y, b.min.z };
    const hi_w = [3]f32{ b.max.x, b.max.y, b.max.z };
    var out: Box = undefined;
    for (0..3) |i| {
        const lo = @as(i32, @intFromFloat(@floor(lo_w[i] / cs))) - 1;
        const hi = @as(i32, @intFromFloat(@floor(hi_w[i] / cs))) + 2;
        out.lo[i] = @max(lo, c.origin[i]);
        out.hi[i] = @min(hi, c.origin[i] + dd[i]);
        if (out.hi[i] <= out.lo[i]) return null;
    }
    return out;
}

fn gatherTriangles(s: *Set, r: *const Run, region: Aabb) u32 {
    const first = s.tri_data.items.len;
    for (r.statics) |st| {
        const a = r.models.get(st.asset);
        if (a.skinned()) continue;
        const wb = a.model.bounds.transformed(st.world);
        if (wb.max.x < region.min.x or wb.min.x > region.max.x) continue;
        if (wb.max.y < region.min.y or wb.min.y > region.max.y) continue;
        if (wb.max.z < region.min.z or wb.min.z > region.max.z) continue;
        for (a.model.instances) |inst| {
            if (a.model.hides(st.hidden, inst.node)) continue;
            const mesh = &a.model.meshes[inst.mesh];
            const gpu_mesh = &a.meshes[inst.mesh];
            const mat = st.world.mul(inst.offset);
            const flip = det3(mat) < 0;
            for (mesh.primitives, 0..) |prim, pi| {
                if (pi >= gpu_mesh.prims.len) continue;
                const gp = &gpu_mesh.prims[pi];
                if (gp.blend) continue;
                const effect = SurfaceMaterial.effectOf(st.surfaces, .{ .gx = r.gfx, .model = &a.model, .surface = prim.material, .default = st.effect });
                const lk = r.look(r.gfx, effect, gp);
                var t: u32 = 0;
                while (t + 2 < prim.index_count) : (t += 3) {
                    const ia = mesh.indices[prim.first_index + t];
                    const ib = mesh.indices[prim.first_index + t + (if (flip) @as(u32, 2) else 1)];
                    const ic = mesh.indices[prim.first_index + t + (if (flip) @as(u32, 1) else 2)];
                    const p0 = mat.transformPoint(vecOf(mesh.vertices[ia].pos));
                    const p1 = mat.transformPoint(vecOf(mesh.vertices[ib].pos));
                    const p2 = mat.transformPoint(vecOf(mesh.vertices[ic].pos));
                    const lo = p0.min(p1).min(p2);
                    const hi = p0.max(p1).max(p2);
                    if (hi.x < region.min.x or lo.x > region.max.x or hi.y < region.min.y or lo.y > region.max.y or hi.z < region.min.z or lo.z > region.max.z) continue;
                    if (s.tri_data.items.len - first >= max_tris) {
                        if (!s.warned_tris) {
                            s.warned_tris = true;
                            log.warn("sdfgi: more than {d} triangles in the cells to fill, the rest are left out\n", .{max_tris});
                        }
                        return @intCast(s.tri_data.items.len - first);
                    }
                    s.tri_data.append(alloc, .{
                        p0.x,           p0.y,           p0.z,           lk.albedo[0] * st.tint[0],
                        p1.x,           p1.y,           p1.z,           lk.albedo[1] * st.tint[1],
                        p2.x,           p2.y,           p2.z,           lk.albedo[2] * st.tint[2],
                        lk.emission[0], lk.emission[1], lk.emission[2], 0,
                    }) catch @panic("oom");
                }
            }
        }
    }
    for (r.patches) |pa| {
        const wb = pa.bounds;
        if (wb.max.x < region.min.x or wb.min.x > region.max.x) continue;
        if (wb.max.y < region.min.y or wb.min.y > region.max.y) continue;
        if (wb.max.z < region.min.z or wb.min.z > region.max.z) continue;
        const flip = det3(pa.world) < 0;
        var t: usize = 0;
        while (t + 2 < pa.indices.len) : (t += 3) {
            const ia = pa.first_vertex + pa.indices[t];
            const ib = pa.first_vertex + pa.indices[t + (if (flip) @as(usize, 2) else 1)];
            const ic = pa.first_vertex + pa.indices[t + (if (flip) @as(usize, 1) else 2)];
            const p0 = pa.world.transformPoint(pa.positions[ia]);
            const p1 = pa.world.transformPoint(pa.positions[ib]);
            const p2 = pa.world.transformPoint(pa.positions[ic]);
            const lo = p0.min(p1).min(p2);
            const hi = p0.max(p1).max(p2);
            if (hi.x < region.min.x or lo.x > region.max.x or hi.y < region.min.y or lo.y > region.max.y or hi.z < region.min.z or lo.z > region.max.z) continue;
            if (s.tri_data.items.len - first >= max_tris) {
                if (!s.warned_tris) {
                    s.warned_tris = true;
                    log.warn("sdfgi: more than {d} triangles in the cells to fill, the rest are left out\n", .{max_tris});
                }
                return @intCast(s.tri_data.items.len - first);
            }
            var col: [3]f32 = undefined;
            for (&col, 0..) |*c, k| {
                const sum = @as(f32, @floatFromInt(pa.albedo[ia][k])) + @as(f32, @floatFromInt(pa.albedo[ib][k])) + @as(f32, @floatFromInt(pa.albedo[ic][k]));
                c.* = sum / (3 * 255);
            }
            s.tri_data.append(alloc, .{
                p0.x, p0.y, p0.z, col[0],
                p1.x, p1.y, p1.z, col[1],
                p2.x, p2.y, p2.z, col[2],
                0,    0,    0,    0,
            }) catch @panic("oom");
        }
    }
    return @intCast(s.tri_data.items.len - first);
}

fn vecOf(p: [3]f32) Vec3 {
    return Vec3.v(p[0], p[1], p[2]);
}

fn det3(a: Mat4) f32 {
    const x = a.axis(0);
    const y = a.axis(1);
    const z = a.axis(2);
    return x.x * (y.y * z.z - y.z * z.y) - x.y * (y.x * z.z - y.z * z.x) + x.z * (y.x * z.y - y.y * z.x);
}

// ------------------------------------------------------------------------------ the frame

fn fillBoxes(p: *GiParams, c: *const Cascade) void {
    for (0..8) |i| {
        if (i < c.n_boxes) {
            p.box_lo[i] = .{ @floatFromInt(c.boxes[i].lo[0]), @floatFromInt(c.boxes[i].lo[1]), @floatFromInt(c.boxes[i].lo[2]), 0 };
            p.box_hi[i] = .{ @floatFromInt(c.boxes[i].hi[0]), @floatFromInt(c.boxes[i].hi[1]), @floatFromInt(c.boxes[i].hi[2]), 0 };
        } else {
            p.box_lo[i] = @splat(0);
            p.box_hi[i] = @splat(0);
        }
    }
    p.job[3] = @floatFromInt(c.n_boxes);
}

fn passFor(o: struct { pipe: sg.Pipeline, bind: sg.Bindings, p: *const GiParams, gx: i32, gy: i32, gz: i32 }) void {
    sg.beginPass(.{ .compute = true });
    sg.applyPipeline(o.pipe);
    sg.applyBindings(o.bind);
    sg.applyUniforms(shd.UB_gi_params, sg.asRange(o.p));
    sg.dispatch(@intCast(o.gx), @intCast(o.gy), @intCast(o.gz));
    sg.endPass();
}

/// Rays per probe and frame of the finest cascade: a power of two from 1 to 64, so that the rays of whole probes fill a
/// workgroup of 64 threads.
fn rayCount(n: u32) u32 {
    var k: u32 = 1;
    while (k * 2 <= @min(n, max_rays)) k *= 2;
    return k;
}

/// Rays per probe and frame of cascade `c`: a quarter as many for each coarser one, at least 4 (or all of `count` when it is
/// less). The finest cascade lights what is near the camera and shows most; a coarse one lights what is far away, and its
/// light changes slowly and shows in few pixels, so it gets what a probe of it needs to keep a few rays in each slot.
fn raysOf(count: u32, c: usize) u32 {
    const n = rayCount(count);
    return @max(n >> @intCast(@min(2 * c, 6)), @min(n, 4));
}

fn groups(n: i32) i32 {
    return @divTrunc(n + 7, 8);
}

pub const Pass = struct {
    sets: [gfx.max_views]Set = @splat(.{}),
    pipe_voxel_clear: sg.Pipeline = .{},
    pipe_voxel: sg.Pipeline = .{},
    pipe_voxel_emit: sg.Pipeline = .{},
    pipe_jfa_init: sg.Pipeline = .{},
    pipe_jfa_step: sg.Pipeline = .{},
    pipe_jfa_final: sg.Pipeline = .{},
    pipe_place: sg.Pipeline = .{},
    pipe_occlusion: sg.Pipeline = .{},
    pipe_direct: sg.Pipeline = .{},
    pipe_combine: sg.Pipeline = .{},
    pipe_trace: sg.Pipeline = .{},
    pipe_irradiance: sg.Pipeline = .{},
    pipe_clear: sg.Pipeline = .{},
    smp_fetch: sg.Sampler = .{},
    smp_linear: sg.Sampler = .{},
    dummy: sg.Image = .{},
    dummy_view: sg.View = .{},

    /// Makes the pipelines and shared resources; call when the graph is activated.
    pub fn prepare(self: *Pass, gx: *gfx.Gfx) void {
        if (self.pipe_voxel.id == 0) {
            self.pipe_voxel_clear = makePipe(gx, "sdfgi_voxel_clear", shd.sdfgiVoxelClearShaderDesc);
            self.pipe_voxel = makePipe(gx, "sdfgi_voxel", shd.sdfgiVoxelShaderDesc);
            self.pipe_voxel_emit = makePipe(gx, "sdfgi_voxel_emit", shd.sdfgiVoxelEmitShaderDesc);
            self.pipe_jfa_init = makePipe(gx, "sdfgi_jfa_init", shd.sdfgiJfaInitShaderDesc);
            self.pipe_jfa_step = makePipe(gx, "sdfgi_jfa_step", shd.sdfgiJfaStepShaderDesc);
            self.pipe_jfa_final = makePipe(gx, "sdfgi_jfa_final", shd.sdfgiJfaFinalShaderDesc);
            self.pipe_place = makePipe(gx, "sdfgi_place", shd.sdfgiPlaceShaderDesc);
            self.pipe_occlusion = makePipe(gx, "sdfgi_occlusion", shd.sdfgiOcclusionShaderDesc);
            self.pipe_direct = makePipe(gx, "sdfgi_direct", shd.sdfgiDirectShaderDesc);
            self.pipe_combine = makePipe(gx, "sdfgi_combine", shd.sdfgiCombineShaderDesc);
            self.pipe_trace = makePipe(gx, "sdfgi_trace", shd.sdfgiTraceShaderDesc);
            self.pipe_irradiance = makePipe(gx, "sdfgi_irradiance", shd.sdfgiIrradianceShaderDesc);
            self.pipe_clear = makePipe(gx, "sdfgi_clear", shd.sdfgiClearShaderDesc);
        }
        self.ensureResources();
    }

    /// The samplers and the 1 x 1 image the lit passes bind whether SDFGI runs or not.
    pub fn ensureResources(self: *Pass) void {
        if (self.smp_fetch.id != 0) return;
        self.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.smp_linear = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.dummy = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .RGBA16F, .data = sg.asRange(&clear_texel) });
        self.dummy_view = sg.makeView(.{ .texture = .{ .image = self.dummy } });
    }

    /// A 1 x 1 image for passes that bind the probe image without having one.
    pub fn dummyView(self: *Pass) sg.View {
        self.ensureResources();
        return self.dummy_view;
    }

    pub fn lookupSampler(self: *Pass) sg.Sampler {
        self.ensureResources();
        return self.smp_linear;
    }

    /// Null when the stage did not run for this view this frame.
    pub fn lookup(self: *Pass, set: usize) ?Lookup {
        const s = &self.sets[set];
        if (!s.ready) return null;
        return s.look;
    }

    /// Called when a view starts a frame: the probes of the last frame are not what the passes read, and a frame in
    /// which the stage did not run leaves no history for the next.
    pub fn beginView(self: *Pass, set: usize) void {
        const s = &self.sets[set];
        if (!s.ready) s.have_history = false;
        s.ready = false;
    }

    /// Bytes of the images of view `set`, for reports.
    pub fn memoryBytes(self: *Pass, set: usize) usize {
        return self.sets[set].bytes();
    }

    fn clearImg(self: *Pass, i: Img, value: [4]f32) void {
        self.clearRows(i, value, i.h);
    }

    fn clearRows(self: *Pass, i: Img, value: [4]f32, rows: i32) void {
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(self.pipe_clear);
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_out_clear] = i.store;
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd.GiClearParams);
        p.size = .{ @floatFromInt(i.w), @floatFromInt(rows), 0, 0 };
        p.value = value;
        sg.applyUniforms(shd.UB_gi_clear_params, sg.asRange(&p));
        sg.dispatch(@intCast(@divTrunc(i.w + 7, 8)), @intCast(@divTrunc(rows + 7, 8)), 1);
        sg.endPass();
    }

    fn makeCleared(self: *Pass, w: i32, h: i32) Img {
        const i = Img.make(w, h, .RGBA16F);
        self.clearImg(i, .{ 0, 0, 0, 0 });
        return i;
    }

    fn allocate(self: *Pass, s: *Set, key: Key) void {
        destroyAll(s);
        s.key = key;
        const d = key.dims;
        const nc: i32 = @intCast(key.cascades);
        const w = d.width();
        const h = d.height();
        s.vox_albedo = self.makeCleared(w, h * nc);
        s.vox_normal = self.makeCleared(w, h * nc);
        s.vox_emit = self.makeCleared(w, h * nc);
        s.vox_faces = Img.make(w, h * nc, .R32UI);
        s.vox_acc_bytes = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 20;
        s.vox_acc = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .size = s.vox_acc_bytes });
        s.vox_acc_view = sg.makeView(.{ .storage_buffer = .{ .buffer = s.vox_acc } });
        s.sdf = self.makeCleared(w, h * nc);
        s.direct = self.makeCleared(w, h * nc);
        s.light = self.makeCleared(w, h * nc);
        s.jfa[0] = self.makeCleared(w, h);
        s.jfa[1] = self.makeCleared(w, h);
        const pg = ProbeGeo.of(d, key.cascades);
        s.ring = self.makeCleared(tiles_per_row * 9, nc * pg.rows * @as(i32, history_slots));
        s.shown[0] = self.makeCleared(tiles_per_row * 9, nc * pg.rows);
        s.shown[1] = self.makeCleared(tiles_per_row * 9, nc * pg.rows);
        s.place = self.makeCleared(tiles_per_row, nc * pg.rows);
        s.probe = self.makeCleared(pg.w, pg.full());
        s.ctl_stride = pg.rows * tiles_per_row;
        s.ctl_img = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = tiles_per_row, .height = nc * pg.rows, .pixel_format = .RGBA8 });
        s.ctl_view = sg.makeView(.{ .texture = .{ .image = s.ctl_img } });
        s.ctl.resize(alloc, @intCast(s.ctl_stride * nc)) catch @panic("oom");
        @memset(s.ctl.items, .{ 0, 0, 0, 0 });
        if (s.lights_img.id == 0) {
            s.lights_img = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = max_lights * 4, .height = 1, .pixel_format = .RGBA32F });
            s.lights_view = sg.makeView(.{ .texture = .{ .image = s.lights_img } });
        }
        s.casc = @splat(.{});
        s.table.clearRetainingCapacity();
        s.dirty.clearRetainingCapacity();
        s.light_hash = 0;
        s.have_history = false;
        s.allocated = true;
    }

    fn passCombine(self: *Pass, s: *Set, p: *const GiParams, d: Dims, depth: i32) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_c_albedo] = s.vox_albedo.tex;
        bind.views[shd.VIEW_c_normal] = s.vox_normal.tex;
        bind.views[shd.VIEW_c_direct] = s.direct.tex;
        bind.views[shd.VIEW_c_probe] = s.probe.tex;
        bind.views[shd.VIEW_c_out] = s.light.store;
        bind.samplers[shd.SMP_c_fetch] = self.smp_fetch;
        bind.samplers[shd.SMP_c_lin] = self.smp_linear;
        passFor(.{ .pipe = self.pipe_combine, .bind = bind, .p = p, .gx = groups(d.x), .gy = groups(d.y), .gz = depth });
    }

    fn passIrradiance(self: *Pass, s: *Set, p: *const GiParams, pg: ProbeGeo, ncas: u32) void {
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_r_ring] = s.ring.tex;
        bind.views[shd.VIEW_r_prev] = s.shown[s.shown_idx].tex;
        bind.views[shd.VIEW_r_ctl] = s.ctl_view;
        bind.views[shd.VIEW_r_out] = s.probe.store;
        bind.views[shd.VIEW_r_shown] = s.shown[s.shown_idx ^ 1].store;
        bind.samplers[shd.SMP_r_fetch] = self.smp_fetch;
        passFor(.{ .pipe = self.pipe_irradiance, .bind = bind, .p = p, .gx = tiles_per_row, .gy = pg.rows * @as(i32, @intCast(ncas)), .gz = 1 });
    }

    /// Frees the pipelines (shutdown, tests). Pipelines also go when shaders reload.
    pub fn invalidatePipelines(self: *Pass) void {
        for ([_]*sg.Pipeline{ &self.pipe_voxel_clear, &self.pipe_voxel, &self.pipe_jfa_init, &self.pipe_jfa_step, &self.pipe_jfa_final, &self.pipe_place, &self.pipe_occlusion, &self.pipe_direct, &self.pipe_combine, &self.pipe_trace, &self.pipe_irradiance, &self.pipe_clear }) |p| {
            if (p.id != 0) sg.destroyPipeline(p.*);
            p.* = .{};
        }
    }

    /// Frees the memory the stage holds. Its device objects end with the device.
    pub fn deinit(self: *Pass) void {
        for (&self.sets) |*s| {
            s.ctl.deinit(alloc);
            s.table.deinit(alloc);
            s.dirty.deinit(alloc);
            s.tri_data.deinit(alloc);
        }
    }
};
