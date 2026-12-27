//! The 3D renderer: collects what to draw from the ECS each frame, and runs the `scene3d` passes of
//! the render graph.
//!
//! Per frame, on the CPU (`beginFrame`, called by the game's render callback):
//!   1. The view comes from the camera brain. Lights are packed (point, spot, one sun) and culled
//!      against the view; the sun's cascades and the spot shadow matrices are fitted.
//!   2. Every `Mesh3D` is culled against the view frustum in parallel on the ECS workers.
//!   3. Draw lists are built without allocating (arrays keep their capacity): the camera's opaque
//!      and transparent lists, one list per cascade and per shadowing spot light. Opaque items are
//!      sorted by material and mesh, then front to back; items of one mesh and material become one
//!      instanced draw. Transparent items are sorted back to front.
//!
//! On the GPU (`runStep`, from `Gfx.endFrame`): depth prepass, shadow atlases, light binning, opaque
//! and transparent passes, in the order the graph says.
const log = @import("../log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const anim = @import("anim.zig");
const anim_graph = @import("anim_graph.zig");
const anim_lod = @import("anim_lod.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const attach = @import("attach.zig");
const cam3d = @import("../camera3d.zig");
const cluster = @import("cluster.zig");
const comps = @import("components.zig");
const decal = @import("decal.zig");
const distance = @import("distance.zig");
const dof = @import("dof.zig");
const ecs = @import("../ecs/ecs.zig");
const envm = @import("environment.zig");
const exposure = @import("exposure.zig");
const fileio = @import("../fileio.zig");
const fxm = @import("../rendergraph/effects.zig");
const gfx = @import("../gfx.zig");
const glow = @import("glow.zig");
const ibl = @import("ibl.zig");
const ik = @import("ik.zig");
const jobs = @import("../ecs/jobs.zig");
const lights_mod = @import("lights.zig");
const lod = @import("lod.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("model.zig");
const morph = @import("morph.zig");
const occlusion = @import("occlusion.zig");
const particles = @import("particles.zig");
const pl = @import("../rendergraph/plan.zig");
const prof = @import("../profiler.zig");
const sdfgi = @import("sdfgi.zig");
const shadow = @import("shadow.zig");
const ssil = @import("ssil.zig");
const ssr = @import("ssr.zig");
const tr = @import("../transform.zig");
const trail = @import("trail.zig");
const volfog = @import("volfog.zig");

const build_options = @import("build_options");
const shd_cluster = @import("shd_cluster");
const shd_depth = @import("shd_depth");
const shd_morph = @import("shd_morph");
const shd_pbr = @import("shd_pbr");
const shd_skin = @import("shd_skin");
const shd_ssr = @import("shd_ssr");
const shd_velocity = @import("shd_velocity");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Frustum = m3.Frustum;
const Mesh3D = comps.Mesh3D;
const Animator3D = anim.Animator3D;
const alloc = fileio.alloc;

// ------------------------------------------------------------------------------ settings

pub const Debug = enum(u8) { none, cascades, clusters, normals, sun_shadow, sun_atlas, ao, sdfgi, sdfgi_cascades };

pub const Settings = struct {
    debug: Debug = .none,
    /// Cascades and spot shadow maps can be turned off for comparison and benchmarks.
    shadows: bool = true,
    /// Point light shadows alone, for the same.
    point_shadows: bool = true,
    /// Cells of the volumetric fog grid in x, y and along the depth (see `volfog.zig`). A change
    /// reallocates the volumes and drops their history.
    volfog_grid: volfog.Grid = .{},
    /// Screen space roughness limiter, a specular antialiasing: where the normal of a surface changes fast across
    /// a pixel (a detailed normal map, a thin ridge), the roughness there is raised so that the highlight is
    /// wider than the pixel and does not shimmer. A setting of the renderer, not of a scene, so it is here and
    /// not in the `Environment` component.
    roughness_limiter: bool = true,
    /// How much the variance of the normal across a pixel widens the highlight. 0 to 4.
    roughness_limiter_amount: f32 = 0.25,
    /// The most the squared roughness grows by, 0 to 1.
    roughness_limiter_limit: f32 = 0.18,
    /// Occlusion culling (see `occlusion.zig`): the large opaque meshes of the view are rasterised into a small depth
    /// buffer on the CPU, and a mesh that they hide completely is not drawn. Off by default. Shadows keep their own culling: a hidden mesh still casts.
    occlusion_culling: bool = false,
    /// Texels across the depth buffer; the height follows the aspect. Smaller is faster and culls less.
    occlusion_width: u32 = 256,
    /// Triangles the occluders of one view may use. The nearest and largest meshes go first; a mesh that does not
    /// fit in what is left is not an occluder.
    occlusion_triangles: u32 = 30000,
    /// A mesh is an occluder when its bounds cover this share of the screen (0 to 1) or more.
    occlusion_min_screen_share: f32 = 0.004,
};
pub var settings: Settings = .{};

const ambient_sky: m.Color = .{ .r = 0.6012434, .g = 0.64995646, .b = 0.7353569, .a = 1 };
const ambient_ground: m.Color = .{ .r = 0.33183002, .g = 0.31330416, .b = 0.29337206, .a = 1 };

pub const Stats = struct {
    entities: u32 = 0,
    visible: u32 = 0,
    draws: u32 = 0,
    instances: u32 = 0,
    lights: u32 = 0,
    decals: u32 = 0,
    shadow_draws: u32 = 0,
    /// Point lights with a shadow slot, the faces of them that have casters, and the draws of those.
    point_lights: u32 = 0,
    point_faces: u32 = 0,
    point_draws: u32 = 0,
    /// Meshes the draw distance kept out of the view, meshes in the middle of a fade, and meshes whose shadow it dropped.
    range_culled: u32 = 0,
    faded: u32 = 0,
    shadow_culled: u32 = 0,
    /// Triangles submitted to the camera's lists and to the shadow maps' lists, after level of detail.
    triangles: u64 = 0,
    shadow_triangles: u64 = 0,
    /// Occlusion culling: meshes it kept out of the view, the meshes and triangles it rasterised as occluders.
    occlusion_culled: u32 = 0,
    occluders: u32 = 0,
    occluder_triangles: u32 = 0,
    palette_slots: u32 = 0,
    /// Skinned meshes the skin cache holds, the vertices it holds, and the meshes that shared another's skinned output.
    skin_meshes: u32 = 0,
    skin_vertices: u32 = 0,
    skin_shared: u32 = 0,
};
pub var stats: Stats = .{};
/// The counters of the last finished frame (`stats` restarts when a frame is built).
pub var last_stats: Stats = .{};

// ------------------------------------------------------------------------------ frame data

pub const max_cascades = shadow.max_cascades;
const no_effect: u16 = 0xffff;
const max_instances = 1 << 16;

const Item = struct {
    key: u64,
    dist: f32,
    id: u32,
    asset: u32,
    mesh: u16,
    prim: u16,
    effect: u16,
    skinned: bool,
    rows: [12]f32,
    /// Index into `prev_pool`: the rows of last frame's matrix (temporal antialiasing only).
    prev: u32 = 0,
    /// The mesh's `gi_mode` is `.disabled`: it takes no SDFGI light.
    gi_off: bool = false,
    /// How much of the mesh is drawn: below 1 the pixel shaders dither it (see `distance.zig`).
    fade: f32 = 1,
    /// The mesh's `layers`, which a decal's `mask` is tested against.
    layers: u32 = 1,
    /// The level of detail the item draws (`lod.zig`).
    lod: u8 = 0,
    morph: u32 = no_morph,
    skin: u32 = no_morph,
};

const no_morph = std.math.maxInt(u32);

/// Test hook of the rendered checks: the most influences per vertex the skinning shaders read. At 4 a mesh with 8 is drawn
/// with its first four.
pub var skin_influence_cap: u8 = 8;

const MorphJob = struct {
    asset: u32,
    mesh: u16,
    first: u32,
    count: u32,
    weights: [morph.max_weights]f32,
    prev_first: u32,
    key: [2]u64,
};
var morph_jobs: std.ArrayList(MorphJob) = .empty;
var morph_index: std.AutoHashMapUnmanaged([2]usize, u32) = .empty;
var morph_vertices: u32 = 0;
var morph_set: usize = 0;

const SkinJob = struct {
    asset: u32,
    mesh: u16,
    first: u32,
    count: u32,
    morph: u32,
    wide: bool,
    cur_off: u32,
    prev_off: u32,
    cur_rows: []const anim.Rows,
    prev_rows: []const anim.Rows,
    moved: bool,
    want_prev: bool,
    next: u32,
};
const no_palette = std.math.maxInt(u32);
var skin_jobs: std.ArrayList(SkinJob) = .empty;
var skin_index: std.AutoHashMapUnmanaged([2]usize, u32) = .empty;
var skin_shared: std.AutoHashMapUnmanaged(u64, u32) = .empty;
var skin_vertices: u32 = 0;
var adding_context = false;

const Batch = struct {
    /// First item of the batch: carries the mesh, primitive, material and bone palette.
    item: u32,
    count: u32,
    first_inst: u32,
    /// First of its instances in the previous-frame rows (the camera's opaque list when temporal
    /// antialiasing is on).
    first_prev: u32 = 0,
};

const DrawList = struct {
    items: std.ArrayList(Item) = .empty,
    batches: std.ArrayList(Batch) = .empty,

    fn reset(l: *DrawList) void {
        l.items.clearRetainingCapacity();
        l.batches.clearRetainingCapacity();
    }
};

const EntityDraw = struct {
    asset: u32,
    material: u16,
    id: u32,
    gen: u32 = 0,
    world: Mat4,
    bounds: Aabb,
    dist2: f32,
    anim: ?*const Animator3D,
    anim_mut: ?*Animator3D = null,
    cast: bool,
    visible: bool,
    /// The world matrix of the last frame this entity was drawn (this frame's when it is new).
    prev_world: Mat4 = Mat4.identity,
    gi_off: bool = false,
    /// The weights of `distance.zig` for the camera and for the shadow maps.
    fade: f32 = 1,
    shadow_fade: f32 = 1,
    layers: u32 = 1,
    /// The level of detail for the camera and for the shadow maps.
    lod: u8 = 0,
    shadow_lod: u8 = 0,
    morph: ?*const morph.MorphWeights = null,
};

pub const Sun = struct {
    /// Unit vector toward the sun.
    to_sun: Vec3,
    color: [3]f32,
    cascades: u32,
    depth_bias: f32,
    normal_bias: f32,
    /// The light's `volumetric_fog_energy`.
    fog_energy: f32 = 1,
    size: f32 = 0,
    vp: [max_cascades]Mat4,
    far: [4]f32,
    texel: [4]f32,
};

pub const Frame = struct {
    ready: bool = false,
    view: cam3d.View3D = .{},
    aspect: f32 = 1,
    view_m: Mat4 = Mat4.identity,
    /// Jittered when `taa_on`: everything drawn into the scene targets uses it.
    proj: Mat4 = Mat4.identity,
    vp: Mat4 = Mat4.identity,
    /// The projection without the jitter, for culling and for velocity.
    vp_still: Mat4 = Mat4.identity,
    /// The graph has an enabled temporal pass and this view uses it.
    taa_on: bool = false,
    /// The jitter in clip space.
    jitter: [2]f32 = .{ 0, 0 },
    frustum: Frustum = undefined,
    n_lights: u32 = 0,
    light_data: [lights_mod.max_lights]lights_mod.Packed = undefined,
    sun: ?Sun = null,
    /// The scene's `Environment` (the first enabled one), when it has one, with its colours converted
    /// to linear light.
    env: ?envm.Environment = null,
    fog_volumes: [volfog.max_volumes]volfog.Packed = undefined,
    n_fog_volumes: u32 = 0,
    decals: [decal.max_decals]decal.Packed = undefined,
    n_decals: u32 = 0,
    n_spot_shadows: u32 = 0,
    spot_vp: [lights_mod.max_spot_shadows]Mat4 = @splat(Mat4.identity),
    spot_bias: [4]f32 = @splat(0),
    spot_nf: [4][4]f32 = @splat(.{ 0, 0, 0, 0 }),
    n_point_shadows: u32 = 0,
    point_pos: [lights_mod.max_point_shadows]Vec3 = @splat(Vec3.v(0, 0, 0)),
    point_range: [lights_mod.max_point_shadows]f32 = @splat(0),
    /// Per slot and face: its matrix, and whether the view can see anything the face covers.
    point_vp: [lights_mod.max_point_shadows][shadow.faces_per_light]Mat4 = @splat(@splat(Mat4.identity)),
    point_face_on: [lights_mod.max_point_shadows][shadow.faces_per_light]bool = @splat(@splat(false)),
    assets: ?*Assets = null,
    models: []const ?*assets.Asset = &.{},
    lod: lod.Settings = .{},
};
pub var frame: Frame = .{};

var ents: []EntityDraw = &.{};
var ent_count = std.atomic.Value(u32).init(0);
var range_culled_count = std.atomic.Value(u32).init(0);
var shadow_culled_count = std.atomic.Value(u32).init(0);
var camera_opaque: DrawList = .{};
var camera_transparent: DrawList = .{};
/// What a context world adds to a view (`setContext`): drawn after the world's own, dimmed.
var context_ents: []EntityDraw = &.{};
var context_opaque: DrawList = .{};
var context_transparent: DrawList = .{};
var sun_lists: [max_cascades]DrawList = @splat(.{});
var spot_lists: [lights_mod.max_spot_shadows]DrawList = @splat(.{});
const max_point_faces = lights_mod.max_point_shadows * shadow.faces_per_light;
var point_lists: [max_point_faces]DrawList = @splat(.{});
/// Side of a tile of the point shadow target; set when the graph is activated.
var point_tile: u32 = 512;
var sun_tile: u32 = 2048;
var inst_rows: std.ArrayList([12]f32) = .empty;
/// Last frame's rows of the instances of the camera's opaque list (temporal antialiasing), in the
/// order of `inst_rows` for that list, and the pool the items point into while the frame is built.
var prev_inst_rows: std.ArrayList([12]f32) = .empty;
var prev_pool: std.ArrayList([12]f32) = .empty;
var cluster_view: cluster.View = undefined;
var dropped_instances: bool = false;

// ------------------------------------------------------------------------------ systems

/// Registers the systems of the 3D renderer: asset resolution (`.pre_update`, set `.assets`, after `.transform`) and the
/// animators (`.update`), the trails (`.post_update`, set `.view`, after the cameras), and the render hook that builds
/// the frame from the 3D camera's view (`camera3d.install` gives the world its camera; without one the frame is built
/// from the origin). Calling it again does nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.addRenderHook(.draw, frameHook);
    w.configureSet(.pre_update, .assets, .{ .after = &.{.transform} });
    w.addSystemIn(.pre_update, .assets, "render3d.resolve", resolveSystem);
    attach.install(w);
    w.addSystem(.update, animateSystem);
    w.addSystem(.update, particles.system);
    w.addSystemIn(.post_update, .view, "render3d.trail", trail.system);
}

fn resolveSystem(w: *ecs.World) void {
    resolve(w, gfx.Gfx.of(w), Assets.of(w) orelse return);
}

/// Loads what the models of `w` need into `loaded`. `gx` is the renderer that draws `w`. A world held only to be
/// drawn (the editor's context) names neither itself.
fn resolve(w: *ecs.World, gx: ?*gfx.Gfx, loaded: *Assets) void {
    const models = &loaded.models;
    loaded.streaming.update(w, if (gx) |g| g.view_h else null);
    // Models that are new load together, so their images decode in parallel.
    var want: std.ArrayList([]const u8) = .empty;
    defer want.deinit(alloc);
    var scan = w.query(.{Mesh3D}).chunks();
    while (scan.next()) |ch| {
        for (ch.slice(Mesh3D)) |mr| {
            if (!mr.rt.failed and mr.rt.asset == assets.invalid and mr.mesh.len > 0 and models.find(mr.mesh) == null and !loaded.streaming.holds(mr.mesh)) want.append(alloc, mr.mesh) catch return;
        }
    }
    if (want.items.len > 1) models.loadMany(w.pool, want.items);
    var it = w.query(.{*Mesh3D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Mesh3D)) |*mr| resolveOne(.{ .assets = loaded, .pool = w.pool, .gfx = gx, .mr = mr });
    }
}

/// Loads the model and the override material of a renderer that has not got them yet. The material needs the graphics
/// device of `gfx`, the renderer that draws the world (`Gfx.of`). Without one it stays unloaded.
pub fn resolveOne(o: struct { assets: *Assets, pool: ?*jobs.Pool, gfx: ?*gfx.Gfx, mr: *Mesh3D }) void {
    const mr = o.mr;
    if (mr.rt.failed) return;
    if (mr.rt.asset == assets.invalid and mr.mesh.len > 0 and !o.assets.streaming.holds(mr.mesh)) {
        mr.rt.asset = o.assets.models.load(o.pool, mr.mesh) catch {
            log.err("render3d: cannot load model '{s}'\n", .{mr.mesh});
            mr.rt.failed = true;
            return;
        };
    }
    const device = o.gfx orelse return;
    if (mr.rt.material == no_effect and mr.material.len > 0 and !device.headless) {
        mr.rt.material = device.ensureMaterial(mr.material) orelse blk: {
            mr.rt.failed = true;
            break :blk no_effect;
        };
    }
}

/// Seconds of the tick being animated; set by the exclusive system before the workers read it.
var anim_dt: f32 = 1.0 / 60.0;

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn animateFn(models: []const ?*assets.Asset, a: *Animator3D, mr: *const Mesh3D, xf: ?*tr.Transform3D, g: ?*anim_graph.graph.AnimGraph, mw: ?*morph.MorphWeights, rig: ?*const ik.IkRig) void {
    if (mr.rt.asset == assets.invalid) return;
    if (a.pal_tick != anim.palettes.epoch) return;
    const md = &models[mr.rt.asset].?.model;
    const plan = if (rig) |r| ik.planOf(r) else null;
    if (g) |gr| if (anim_graph.update(gr, md, anim_dt, anim.palettes.writable(a), plan)) return;
    (a).updateIk(.{ .md = md, .dt = anim_dt, .xf = xf, .out = anim.palettes.writable(a), .plan = plan });
    if (mw) |wts| anim.updateMorph(a, md, wts);
}

var assign_running: u32 = 0;
var reload_ticks: u32 = 0;

fn assignFn(w: *ecs.World, loaded: *Assets, a: *Animator3D, mr: *const Mesh3D) void {
    if (mr.rt.asset == assets.invalid) return;
    const md = &loaded.models.get(mr.rt.asset).model;
    anim.resolveClips(w, &loaded.clips, a, md);
    if (md.skeleton == null and !md.morph_clips) return;
    const joints: usize = if (md.skeleton) |sk| sk.joints else 0;
    anim.palettes.assign(a, joints, &assign_running);
}

fn animateSystem(w: *ecs.World) void {
    const t0 = anim_lod.nowNs();
    defer anim_lod.last_ns = anim_lod.nowNs() - t0;
    anim_dt = w.dt;
    const loaded = Assets.of(w) orelse return;
    const hot_reload = if (gfx.Gfx.of(w)) |gx| gx.hot_reload else false;
    if (hot_reload) {
        reload_ticks +%= 1;
        if (reload_ticks % 60 == 0) _ = loaded.clips.reloadChanged();
    }
    anim.palettes.begin();
    assign_running = 0;
    var assign_it = w.query(.{ *Animator3D, Mesh3D }).chunks();
    while (assign_it.next()) |ch| for (ch.slice(Animator3D), ch.slice(Mesh3D)) |*a, *mr| assignFn(w, loaded, a, mr);
    anim.palettes.reserve(assign_running);
    anim_graph.resolve(w);
    ik.gather(w, w.dt);
    if (anim_lod.of(w).active()) {
        anim_lod.tick(w, w.dt);
        return;
    }
    if (anim_lod.live()) anim_lod.release(w);
    anim_lod.stats = .{};
    w.query(.{ *Animator3D, Mesh3D, ?*tr.Transform3D, ?*anim_graph.graph.AnimGraph, ?*morph.MorphWeights, ?*const ik.IkRig }).parEachCtxMin(loaded.models.slots.items, animateFn, 4);
}

// ------------------------------------------------------------------------------ frame build

const CullCtx = struct {
    out: [*]EntityDraw,
    cap: u32,
    n: *std.atomic.Value(u32),
    fr: Frustum,
    eye: Vec3,
    alpha: f32,
    world: *ecs.World,
    range_culled: *std.atomic.Value(u32),
    shadow_culled: *std.atomic.Value(u32),
    /// Pixels a unit of length covers at one metre from the camera (everywhere for an orthographic view).
    lod_px: f32,
    lod_ortho: bool,
    tight_bounds: bool,

    /// The levels of detail a mesh draws at for the camera and for the shadow maps: the coarsest whose error,
    /// projected on the screen, stays within the threshold (`lod.zig`).
    fn pickLods(ctx: CullCtx, o: struct { mr: *Mesh3D, asset: *const assets.Asset, b: Aabb, dist2: f32, scale: Vec3 }) [2]u8 {
        const md = &o.asset.model;
        const errors = md.lod_error[0..md.lod_levels];
        const size = @max(@abs(o.scale.x), @max(@abs(o.scale.y), @abs(o.scale.z)));
        const px = if (ctx.lod_ortho) ctx.lod_px * size else ctx.lod_px * size / @max(@sqrt(o.dist2) - o.b.extents().length(), 0.1);
        const limit = frame.lod.threshold_px / @max(frame.lod.bias * o.mr.lod_bias, 0.001);
        const top: u8 = md.lod_levels - 1;
        const cam = @min(@max(frame.lod.choose(errors, px, limit, o.mr.rt.lod), o.asset.finest_lod), top);
        const sh = @max(frame.lod.choose(errors, px, limit * frame.lod.shadow_scale, o.mr.rt.shadow_lod), cam);
        o.mr.rt.lod = cam;
        o.mr.rt.shadow_lod = sh;
        return .{ cam, sh };
    }
};

fn rangeOf(mr: *const Mesh3D) distance.Range {
    return .{
        .begin = mr.visibility_range_begin,
        .begin_margin = mr.visibility_range_begin_margin,
        .end = mr.visibility_range_end,
        .end_margin = mr.visibility_range_end_margin,
        .mode = mr.visibility_range_fade_mode,
    };
}

/// How much of a mesh is left by the fade of the mesh it names as its `visibility_parent`.
fn parentWeight(ctx: CullCtx, parent: ecs.Entity) f32 {
    const pm = ctx.world.get(Mesh3D, parent) orelse return 1;
    if (pm.rt.asset == assets.invalid) return 1;
    const g = ctx.world.get(tr.GlobalTransform3D, parent) orelse return 1;
    const t = if (ctx.world.get(tr.PrevTransform3D, parent)) |p| tr.GlobalTransform3D.interpolate(p.*, g.*, ctx.alpha) else g.local();
    const b = frame.models[pm.rt.asset].?.model.bounds.transformed(Mat4.compose(t.pos, t.rot, t.scale));
    return distance.dependentWeight(rangeOf(pm), b.center().sub(ctx.eye).length());
}

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn cullOne(ctx: CullCtx, e: ecs.Entity, mr: *Mesh3D, g: tr.GlobalTransform3D, prev: ?tr.PrevTransform3D, a: ?*Animator3D, mw: ?*const morph.MorphWeights) void {
    if (mr.rt.asset == assets.invalid or (!mr.visible and !mr.cast_shadows)) return;
    const asset = frame.models[mr.rt.asset].?;
    const t = if (prev) |p| tr.GlobalTransform3D.interpolate(p, g, ctx.alpha) else g.local();
    const wm = Mat4.compose(t.pos, t.rot, t.scale);
    var b = asset.model.bounds.transformed(wm);
    if (asset.skinned()) {
        // Animation moves the mesh around its bind pose: pad the box.
        const ex = b.extents().scale(0.3);
        b.min = b.min.sub(ex);
        b.max = b.max.add(ex);
        if (ctx.tight_bounds) {
            const ab = anim_lod.animBox(&asset.model);
            if (!ab.isEmpty()) {
                const tb = ab.transformed(wm);
                b.min = b.min.min(tb.min);
                b.max = b.max.max(tb.max);
            }
        }
    }
    if (asset.model.morph_reach.len > 0) {
        var w: [morph.max_weights]f32 = undefined;
        for (asset.model.meshes) |*mesh| if (mesh.morph != null) {
            morph.weightsOf(mw, mesh, &w);
            break;
        };
        const r = morph.reachOf(&asset.model, &w) * @max(@abs(t.scale.x), @max(@abs(t.scale.y), @abs(t.scale.z)));
        b.min = b.min.sub(Vec3.v(r, r, r));
        b.max = b.max.add(Vec3.v(r, r, r));
    }
    const dist2 = b.center().sub(ctx.eye).lengthSq();
    // The draw distance. A mesh without limits takes none of these branches.
    var fade: f32 = 1;
    var shadow_fade: f32 = 1;
    const range = rangeOf(mr);
    const has_parent = !mr.visibility_parent.isNull();
    if (range.limited() or has_parent or mr.shadow_distance > 0) {
        const d = @sqrt(dist2);
        fade = distance.weight(range, d, &mr.rt.shown);
        if (has_parent) fade *= parentWeight(ctx, mr.visibility_parent);
        // A mesh outside its draw range casts no shadow either.
        shadow_fade = @min(fade, distance.shadowWeight(mr.shadow_distance, mr.shadow_distance_margin, d));
        if (mr.visible and fade <= 0) _ = ctx.range_culled.fetchAdd(1, .monotonic);
        if (mr.cast_shadows and shadow_fade <= 0 and fade > 0) _ = ctx.shadow_culled.fetchAdd(1, .monotonic);
    }
    const vis = mr.visible and fade > 0 and ctx.fr.intersectsAabb(b);
    const cast = mr.cast_shadows and shadow_fade > 0;
    if (!vis and !cast) return;
    const levels: [2]u8 = if (frame.lod.enabled and asset.model.lod_levels > 1) (ctx).pickLods(.{ .mr = mr, .asset = asset, .b = b, .dist2 = dist2, .scale = t.scale }) else .{ 0, 0 };
    const i = ctx.n.fetchAdd(1, .monotonic);
    if (i >= ctx.cap) return;
    ctx.out[i] = .{
        .asset = mr.rt.asset,
        .material = mr.rt.material,
        .id = e.index,
        .gen = e.generation,
        .world = wm,
        .bounds = b,
        .dist2 = dist2,
        .anim = if (asset.skinned()) a else null,
        .anim_mut = if (asset.skinned()) a else null,
        .cast = cast,
        .visible = vis,
        .prev_world = wm,
        .gi_off = mr.gi_mode == .disabled,
        .fade = fade,
        .shadow_fade = shadow_fade,
        .layers = mr.layers,
        .lod = levels[0],
        .shadow_lod = levels[1],
        .morph = mw,
    };
}

fn itemLess(_: void, a: Item, b: Item) bool {
    if (a.key != b.key) return a.key < b.key;
    if (a.layers != b.layers) return a.layers < b.layers;
    if (a.dist != b.dist) return a.dist < b.dist;
    return a.id < b.id;
}

fn itemBackToFront(_: void, a: Item, b: Item) bool {
    if (a.dist != b.dist) return a.dist > b.dist;
    if (a.key != b.key) return a.key < b.key;
    return a.id < b.id;
}

fn makeKey(effect: u16, skinned: bool, asset: u32, mesh: u16, prim: u16) u64 {
    return (@as(u64, effect) << 48) | (@as(u64, @intFromBool(skinned)) << 47) | (@as(u64, asset & 0x3fff) << 32) | (@as(u64, mesh & 0xff) << 24) | (@as(u64, prim & 0xff) << 16);
}

fn rowsOf(mat: Mat4) [12]f32 {
    return mat.rows3x4();
}

const Pass = enum { camera, shadow };

fn rowsHash(h: *std.hash.Wyhash, rows: []const anim.Rows) void {
    h.update(std.mem.sliceAsBytes(rows));
}

fn skinJob(e: *const EntityDraw, mesh_i: u16, morph_job: u32, want_prev: bool) u32 {
    const key = [2]usize{ @intFromPtr(e), mesh_i };
    if (skin_index.get(key)) |j| {
        if (want_prev) skin_jobs.items[j].want_prev = true;
        return j;
    }
    const asset = frame.models[e.asset].?;
    const mesh = &asset.model.meshes[mesh_i];
    var cur_off: u32 = no_palette;
    var cur_rows: []const anim.Rows = &.{};
    var prev_off: u32 = no_palette;
    var prev_rows: []const anim.Rows = &.{};
    var moved = false;
    if (e.anim) |a| {
        if (anim.palettes.current(a)) |rows| {
            cur_off = a.pal_off;
            cur_rows = rows;
        }
        prev_rows = cur_rows;
        if (frame.taa_on and pal_prev_ok) if (anim.palettes.previous(a)) |rows| {
            if (!std.mem.eql(u8, std.mem.sliceAsBytes(rows), std.mem.sliceAsBytes(cur_rows))) {
                prev_off = a.pal_prev;
                prev_rows = rows;
                moved = true;
            }
        };
    }
    const wide = skin_influence_cap > 4 and mesh.influences() == 8;
    var h = std.hash.Wyhash.init(0x5c1);
    h.update(std.mem.asBytes(&[_]u32{ e.asset, mesh_i, morph_job, @intFromBool(wide) }));
    rowsHash(&h, cur_rows);
    rowsHash(&h, prev_rows);
    const hash = h.final();
    var head: u32 = no_morph;
    if (morph_job == no_morph) {
        if (skin_shared.get(hash)) |first| {
            head = first;
            var j = first;
            while (j != no_morph) : (j = skin_jobs.items[j].next) {
                const c = &skin_jobs.items[j];
                if (c.asset == e.asset and c.mesh == mesh_i and c.morph == morph_job and c.wide == wide and std.mem.eql(u8, std.mem.sliceAsBytes(c.cur_rows), std.mem.sliceAsBytes(cur_rows)) and std.mem.eql(u8, std.mem.sliceAsBytes(c.prev_rows), std.mem.sliceAsBytes(prev_rows))) {
                    if (want_prev) c.want_prev = true;
                    skin_index.put(alloc, key, j) catch @panic("oom");
                    stats.skin_shared += 1;
                    return j;
                }
            }
        }
    }
    const idx: u32 = @intCast(skin_jobs.items.len);
    skin_jobs.append(alloc, .{
        .asset = e.asset,
        .mesh = mesh_i,
        .first = skin_vertices,
        .count = @intCast(mesh.vertices.len),
        .morph = morph_job,
        .wide = wide,
        .cur_off = cur_off,
        .prev_off = prev_off,
        .cur_rows = cur_rows,
        .prev_rows = prev_rows,
        .moved = moved,
        .want_prev = want_prev,
        .next = head,
    }) catch @panic("oom");
    skin_vertices += @intCast(mesh.vertices.len);
    if (morph_job == no_morph) skin_shared.put(alloc, hash, idx) catch @panic("oom");
    skin_index.put(alloc, key, idx) catch @panic("oom");
    return idx;
}

fn morphJob(e: *const EntityDraw, mesh_i: u16) u32 {
    const key = [2]usize{ @intFromPtr(e), mesh_i };
    if (morph_index.get(key)) |j| return j;
    const asset = frame.models[e.asset].?;
    const mesh = &asset.model.meshes[mesh_i];
    const ms = &morph_sets[morph_set];
    const slot_key = [2]u64{ @as(u64, e.id) | (@as(u64, e.gen) << 32), mesh_i };
    const prev: u32 = if (ms.prev_ok) ms.slots[ms.slot_cur ^ 1].get(slot_key) orelse no_morph else no_morph;
    var job: MorphJob = .{ .asset = e.asset, .mesh = mesh_i, .first = morph_vertices, .count = @intCast(mesh.vertices.len), .weights = undefined, .prev_first = prev, .key = slot_key };
    morph.weightsOf(e.morph, mesh, &job.weights);
    ms.slots[ms.slot_cur].put(alloc, slot_key, job.first) catch @panic("oom");
    morph_vertices += job.count;
    const idx: u32 = @intCast(morph_jobs.items.len);
    morph_jobs.append(alloc, job) catch @panic("oom");
    morph_index.put(alloc, key, idx) catch @panic("oom");
    return idx;
}

/// Expands one entity into the items of `list`: one per primitive of every mesh instance.
fn addEntity(list: *DrawList, e: *const EntityDraw, pass: Pass, transparent_list: ?*DrawList) void {
    const asset = frame.models[e.asset].?;
    const fade: f32 = if (pass == .camera) e.fade else e.shadow_fade;
    const level: u8 = if (pass == .camera) e.lod else e.shadow_lod;
    for (asset.model.instances) |inst| {
        const mesh = &asset.meshes[inst.mesh];
        const mat = e.world.mul(inst.offset);
        const skinned = asset.model.meshes[inst.mesh].skinned();
        const job: u32 = if (asset.model.meshes[inst.mesh].morph != null) morphJob(e, @intCast(inst.mesh)) else no_morph;
        const skin: u32 = if (skinned) skinJob(e, @intCast(inst.mesh), job, pass == .camera and !adding_context) else no_morph;
        for (mesh.prims, 0..) |prim, pi| {
            if (pass == .shadow and (prim.blend or prim.alpha_cutoff >= 0)) continue;
            const target = if (prim.blend and pass == .camera) (transparent_list orelse continue) else list;
            const tris: u64 = prim.range(level).index_count / 3;
            if (pass == .camera) stats.triangles += tris else stats.shadow_triangles += tris;
            var prev: u32 = 0;
            if (frame.taa_on and pass == .camera) {
                prev = @intCast(prev_pool.items.len);
                prev_pool.append(alloc, if (skinned) rowsOf(e.prev_world) else rowsOf(e.prev_world.mul(inst.offset))) catch @panic("oom");
            }
            target.items.append(alloc, .{
                .key = makeKey(e.material, skinned, e.asset, @intCast(inst.mesh), @intCast(pi)) | @intFromBool(e.gi_off) | (if (fade < 1) @as(u64, 2) else 0) | (@as(u64, level) << 4),
                .dist = e.dist2,
                .id = e.id,
                .asset = e.asset,
                .mesh = @intCast(inst.mesh),
                .prim = @intCast(pi),
                .effect = e.material,
                .skinned = skinned,
                .rows = if (skinned) rowsOf(e.world) else rowsOf(mat),
                .prev = prev,
                .gi_off = e.gi_off,
                .fade = fade,
                .layers = e.layers,
                .lod = level,
                .morph = job,
                .skin = skin,
            }) catch @panic("oom");
        }
    }
}

/// Sorts `list`, writes its instance rows into the frame's instance array and groups equal static
/// items into batches.
fn finishList(o: struct { list: *DrawList, transparent: bool, with_prev: bool }) void {
    if (o.list.items.items.len == 0) return;
    if (o.transparent) std.sort.pdq(Item, o.list.items.items, {}, itemBackToFront) else std.sort.pdq(Item, o.list.items.items, {}, itemLess);
    var i: u32 = 0;
    const n: u32 = @intCast(o.list.items.items.len);
    while (i < n) {
        const it = &o.list.items.items[i];
        var j = i + 1;
        if (!it.skinned and !o.transparent and it.fade >= 1 and it.morph == no_morph) {
            while (j < n and o.list.items.items[j].key == it.key and o.list.items.items[j].layers == it.layers) j += 1;
        }
        if (inst_rows.items.len + (j - i) > max_instances) {
            dropped_instances = true;
            return;
        }
        const first: u32 = @intCast(inst_rows.items.len);
        const first_prev: u32 = @intCast(prev_inst_rows.items.len);
        for (o.list.items.items[i..j]) |x| {
            inst_rows.append(alloc, x.rows) catch @panic("oom");
            if (o.with_prev) prev_inst_rows.append(alloc, prev_pool.items[x.prev]) catch @panic("oom");
        }
        o.list.batches.append(alloc, .{ .item = i, .count = j - i, .first_inst = first, .first_prev = first_prev }) catch @panic("oom");
        i = j;
    }
}

fn sunDirection(rot: Quat) Vec3 {
    return rot.rotate(Vec3.v(0, 0, 1)).normalized();
}

const LightCtx = struct { frustum: Frustum, count: *u32 };

/// Collects lights and the sun from the world. Called by `beginFrame`.
fn gatherLights(gx: *gfx.Gfx, worlds: []const *ecs.World, view: cam3d.View3D) void {
    frame.sun = null;
    frame.n_lights = 0;
    frame.n_spot_shadows = 0;
    frame.n_point_shadows = 0;
    var n: u32 = 0;
    var spot_ent: [lights_mod.max_spot_shadows]SpotPick = undefined;
    var n_spot: usize = 0;
    var point_pick = shadow.PointPicker{};

    for (worlds) |w| {
        gatherFrom(.{ .gfx = gx, .w = w, .view = view, .count = &n, .spot_ent = &spot_ent, .n_spot_p = &n_spot, .point_pick = &point_pick });
    }
    finishLights(&spot_ent, n_spot, &point_pick, n);
}

/// Collects the decals of the worlds the view shows. Every enabled decal's textures are loaded, in view or not, so that
/// turning the camera never rebuilds the texture array; only the ones that can reach the view are packed.
fn gatherDecals(loaded: *Assets, worlds: []const *ecs.World, view: cam3d.View3D) void {
    frame.n_decals = 0;
    if (!decal.available(loaded.device)) return;
    const layers = &loaded.decals;
    for (worlds) |w| {
        var it = w.query(.{ decal.Decal, tr.GlobalTransform3D }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(decal.Decal), ch.slice(tr.GlobalTransform3D)) |d, g| {
                if (!d.enabled) continue;
                const texs = [4]i32{ layers.of(d.texture_albedo), layers.of(d.texture_normal), layers.of(d.texture_orm), layers.of(d.texture_emission) };
                if (frame.n_decals >= decal.max_decals) continue;
                const pk = decal.pack(d, Mat4.compose(g.pos, g.rot, g.scale), view.pos, texs) orelse continue;
                if (!frame.frustum.intersectsSphere(Vec3.v(pk.center[0], pk.center[1], pk.center[2]), pk.center[3])) continue;
                frame.decals[frame.n_decals] = pk;
                frame.n_decals += 1;
            }
        }
    }
    stats.decals = frame.n_decals;
}

fn gatherEnvironment(w: *ecs.World) void {
    frame.env = null;
    var it = w.query(.{envm.Environment}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(envm.Environment)) |e| {
            if (e.enabled and frame.env == null) frame.env = e.toLinear();
        }
    }
    frame.n_fog_volumes = 0;
    if (frame.env == null) return;
    var vit = w.query(.{ volfog.FogVolume, tr.GlobalTransform3D }).chunks();
    while (vit.next()) |ch| {
        for (ch.slice(volfog.FogVolume), ch.slice(tr.GlobalTransform3D)) |v, g| {
            if (!v.enabled or frame.n_fog_volumes >= volfog.max_volumes) continue;
            frame.fog_volumes[frame.n_fog_volumes] = volfog.packVolume(v, Mat4.compose(g.pos, g.rot, g.scale));
            frame.n_fog_volumes += 1;
        }
    }
}

fn gatherGi(w: *ecs.World, view: cam3d.View3D) void {
    gi_statics.clearRetainingCapacity();
    gi_lights.clearRetainingCapacity();
    gi_gathered = false;
    const e = frame.env orelse return;
    if (!sdfgi_stage or !e.enabled) return;
    gi_gathered = true;
    var it = w.query(.{ Mesh3D, tr.GlobalTransform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(Mesh3D), ch.slice(tr.GlobalTransform3D)) |ent, mr, g| {
            if (mr.gi_mode != .static or !mr.visible or mr.rt.failed or mr.rt.asset == assets.invalid) continue;
            const effect = if (mr.rt.material != no_effect) mr.rt.material else opaque_material;
            gi_statics.append(alloc, .{ .id = ent.index, .asset = mr.rt.asset, .world = Mat4.compose(g.pos, g.rot, g.scale), .effect = effect }) catch @panic("oom");
        }
    }
    const Near = struct { d2: f32, l: lights_mod.Packed };
    var near: std.ArrayList(Near) = .empty;
    defer near.deinit(alloc);
    var pit = w.query(.{ comps.PointLight3D, tr.GlobalTransform3D }).chunks();
    while (pit.next()) |ch| {
        for (ch.slice(comps.PointLight3D), ch.slice(tr.GlobalTransform3D)) |l, g| {
            if (!l.enabled) continue;
            near.append(alloc, .{ .d2 = g.pos.sub(view.pos).lengthSq(), .l = lights_mod.packPoint(g.pos, l, -1) }) catch @panic("oom");
        }
    }
    var sit = w.query(.{ comps.SpotLight3D, tr.GlobalTransform3D }).chunks();
    while (sit.next()) |ch| {
        for (ch.slice(comps.SpotLight3D), ch.slice(tr.GlobalTransform3D)) |l, g| {
            if (!l.enabled) continue;
            near.append(alloc, .{ .d2 = g.pos.sub(view.pos).lengthSq(), .l = lights_mod.packSpot(g.pos, g.rot.rotate(Vec3.forward).normalized(), l, -1) }) catch @panic("oom");
        }
    }
    std.sort.pdq(Near, near.items, {}, struct {
        fn less(_: void, a: Near, b: Near) bool {
            return a.d2 < b.d2;
        }
    }.less);
    for (near.items[0..@min(near.items.len, sdfgi.max_lights)]) |n| gi_lights.append(alloc, n.l) catch @panic("oom");
}

/// The colour and the emission of a primitive for SDFGI: what its pixel shader would give a surface with no
/// textures but the averages of its images.
fn giLook(gx: *gfx.Gfx, effect: u16, prim: *const assets.Prim) sdfgi.Look {
    if (effect == pl.none_effect or effect == no_effect) {
        return .{
            .albedo = .{ prim.bare.base_color[0] * prim.base_average[0], prim.bare.base_color[1] * prim.base_average[1], prim.bare.base_color[2] * prim.base_average[2] },
            .emission = .{ 0, 0, 0 },
        };
    }
    const ed = gx.effectDesc(effect);
    const mb = materialBlock(.{ .ed = ed, .prim = prim.*, .bare = false });
    var emissive_tex = prim.emissive_average;
    var base_tex = prim.base_average;
    for (ed.textures) |ts| if (ts.fixed.len > 0) {
        if (ts.view == shd_pbr.VIEW_emissive_tex) emissive_tex = .{ 1, 1, 1 };
        if (ts.view == shd_pbr.VIEW_base_tex) base_tex = .{ 1, 1, 1 };
    };
    const diffuse = 1 - std.math.clamp(mb.metallic, 0, 1);
    return .{
        .albedo = .{ mb.base_color[0] * base_tex[0] * diffuse, mb.base_color[1] * base_tex[1] * diffuse, mb.base_color[2] * base_tex[2] * diffuse },
        .emission = .{
            emissive_tex[0] * mb.emissive[0] * mb.emissive_strength,
            emissive_tex[1] * mb.emissive[1] * mb.emissive_strength,
            emissive_tex[2] * mb.emissive[2] * mb.emissive_strength,
        },
    };
}

/// A graph without a `point_shadows` pass gets none (a headless run keeps the choice, for checks).
fn pointShadowsWanted(gx: *gfx.Gfx) bool {
    return settings.shadows and settings.point_shadows and (point_slot != null or gx.headless);
}

const SpotPick = struct { idx: u32, d2: f32, bias: f32, outer: f32, range: f32, radius: f32 };

fn gatherFrom(o: struct { gfx: *gfx.Gfx, w: *ecs.World, view: cam3d.View3D, count: *u32, spot_ent: *[lights_mod.max_spot_shadows]SpotPick, n_spot_p: *usize, point_pick: *shadow.PointPicker }) void {
    var n = o.count.*;
    var n_spot = o.n_spot_p.*;
    defer {
        o.count.* = n;
        o.n_spot_p.* = n_spot;
    }
    var sit = o.w.query(.{ comps.DirectionalLight3D, tr.GlobalTransform3D }).chunks();
    while (sit.next()) |ch| {
        for (ch.slice(comps.DirectionalLight3D), ch.slice(tr.GlobalTransform3D)) |l, g| {
            if (!l.enabled or frame.sun != null) continue;
            const to_sun = sunDirection(g.rot);
            const lin = l.color.toLinear();
            frame.sun = .{
                .to_sun = to_sun,
                .color = .{ lin.r * l.intensity, lin.g * l.intensity, lin.b * l.intensity },
                .cascades = if (l.cast_shadows and settings.shadows) std.math.clamp(@as(u32, l.cascades), 1, max_cascades) else 0,
                .depth_bias = l.depth_bias,
                .normal_bias = l.normal_bias,
                .fog_energy = l.volumetric_fog_energy,
                .size = @tan(std.math.degreesToRadians(@max(l.angular_size_deg, 0))),
                .vp = @splat(Mat4.identity),
                .far = @splat(0),
                .texel = @splat(0),
            };
            if (frame.sun.?.cascades > 0) fitCascades(&frame.sun.?, l, o.view);
        }
    }

    const want_point = pointShadowsWanted(o.gfx);
    var pit = o.w.query(.{ comps.PointLight3D, tr.GlobalTransform3D }).chunks();
    while (pit.next()) |ch| {
        for (ch.slice(comps.PointLight3D), ch.slice(tr.GlobalTransform3D), ch.entities()) |l, g, ent| {
            if (!l.enabled or n >= lights_mod.max_lights) continue;
            if (!frame.frustum.intersectsSphere(g.pos, l.range)) continue;
            frame.light_data[n] = lights_mod.packPoint(g.pos, l, -1);
            if (l.cast_shadows and want_point and l.range > 0) {
                const dist = g.pos.sub(o.view.pos).length();
                o.point_pick.offer(.{ .score = dist / l.range, .id = ent.index, .order = n, .light = n });
            }
            n += 1;
        }
    }
    var spit = o.w.query(.{ comps.SpotLight3D, tr.GlobalTransform3D }).chunks();
    while (spit.next()) |ch| {
        for (ch.slice(comps.SpotLight3D), ch.slice(tr.GlobalTransform3D)) |l, g| {
            if (!l.enabled or n >= lights_mod.max_lights) continue;
            const dir = g.rot.rotate(Vec3.forward).normalized();
            const packed_l = lights_mod.packSpot(g.pos, dir, l, -1);
            const bs = lights_mod.boundingSphere(packed_l);
            if (!frame.frustum.intersectsSphere(bs.center, bs.radius)) continue;
            frame.light_data[n] = packed_l;
            if (l.cast_shadows and settings.shadows) {
                const d2 = g.pos.sub(o.view.pos).lengthSq();
                // The nearest shadowing spots get the maps.
                if (n_spot < lights_mod.max_spot_shadows) {
                    o.spot_ent[n_spot] = .{ .idx = n, .d2 = d2, .bias = l.depth_bias, .outer = l.outer_deg, .range = l.range, .radius = l.radius };
                    n_spot += 1;
                } else {
                    var worst: usize = 0;
                    for (o.spot_ent[0..n_spot], 0..) |s, k| if (s.d2 > o.spot_ent[worst].d2) {
                        worst = k;
                    };
                    if (d2 < o.spot_ent[worst].d2) o.spot_ent[worst] = .{ .idx = n, .d2 = d2, .bias = l.depth_bias, .outer = l.outer_deg, .range = l.range, .radius = l.radius };
                }
            }
            n += 1;
        }
    }
}

fn finishLights(spot_ent: *const [lights_mod.max_spot_shadows]SpotPick, n_spot: usize, point_pick: *const shadow.PointPicker, n: u32) void {
    frame.n_lights = n;
    for (point_pick.picked(), 0..) |c, slot| {
        const pk = &frame.light_data[c.light];
        pk.cos_inner_shadow[1] = @floatFromInt(slot);
        const pos = Vec3.v(pk.pos_range[0], pk.pos_range[1], pk.pos_range[2]);
        const range = pk.pos_range[3];
        frame.point_pos[slot] = pos;
        frame.point_range[slot] = range;
        for (0..shadow.faces_per_light) |f| {
            frame.point_vp[slot][f] = shadow.pointMatrix(pos, @intCast(f), range, point_tile);
            frame.point_face_on[slot][f] = shadow.pointFaceInView(frame.frustum, pos, @intCast(f), range);
        }
    }
    frame.n_point_shadows = @intCast(point_pick.picked().len);
    for (spot_ent[0..n_spot], 0..) |s, slot| {
        const pk = &frame.light_data[s.idx];
        pk.cos_inner_shadow[1] = @floatFromInt(slot);
        const pos = Vec3.v(pk.pos_range[0], pk.pos_range[1], pk.pos_range[2]);
        const dir = Vec3.v(pk.dir_cos_outer[0], pk.dir_cos_outer[1], pk.dir_cos_outer[2]);
        frame.spot_vp[slot] = shadow.spotMatrix(pos, dir, s.outer, s.range);
        frame.spot_bias[slot] = s.bias;
        const fov = std.math.degreesToRadians(@min(2 * s.outer + 4, 170));
        frame.spot_nf[slot] = .{ @max(0.05, s.range * 0.01), s.range, @max(s.radius, 0), @tan(fov * 0.5) };
    }
    frame.n_spot_shadows = @intCast(n_spot);
}

fn fitCascades(sun: *Sun, l: comps.DirectionalLight3D, view: cam3d.View3D) void {
    const near = view.near;
    const far = @min(l.shadow_distance, view.far);
    var splits: [max_cascades + 1]f32 = undefined;
    shadow.splits(near, far, sun.cascades, l.split_lambda, &splits);
    const half_y: f32 = if (view.ortho) view.ortho_half_h else @tan(view.fov * 0.5);
    const cam = shadow.CameraFrustum{ .world = view.worldMatrix(), .half_x = half_y * frame.aspect, .half_y = half_y, .ortho = view.ortho };
    const travel = sun.to_sun.neg();
    for (0..sun.cascades) |i| {
        const c = (cam).fitCascade(.{ .z_near = splits[i], .z_far = splits[i + 1], .dir = travel, .resolution = @floatFromInt(sun_tile), .caster_extension = 80 });
        sun.vp[i] = c.view_proj;
        sun.far[i] = splits[i + 1];
        sun.texel[i] = c.texel;
    }
}

/// The world, view and interpolation of the game's last `beginFrame`: an editor view builds the
/// frame again from the same world with a camera of its own (`prepareView`).
var game_world: ?*ecs.World = null;
var game_view: cam3d.View3D = .{};
var game_alpha: f32 = 1;

fn frameHook(w: *ecs.World, alpha: f32) void {
    if (w.resource(cam3d.CameraBrain3D) == null) return beginFrame(w, .{}, alpha);
    if (!cam3d.brain(w).valid) cam3d.snap(w);
    beginFrame(w, cam3d.viewAt(w, alpha), alpha);
}

/// Builds everything the passes of this frame draw from `view`. The render hook of `install` does it once per
/// frame; a check that builds a frame outside the app loop calls it itself.
pub fn beginFrame(w: *ecs.World, view: cam3d.View3D, alpha: f32) void {
    game_world = w;
    game_view = view;
    game_alpha = alpha;
    const gx = gfx.Gfx.of(w) orelse return;
    const loaded = Assets.of(w) orelse return;
    loaded.models.syncLod();
    placeAttachments(.{ .gfx = gx, .assets = loaded, .w = w, .view = view, .alpha = alpha });
    particles.beginFrame(gx, w, alpha);
    taa.frame_no +%= 1;
    anim_lod.beginFrame(w);
    buildFrame(w, view, alpha, null, 0);
}

fn placeAttachments(o: struct { gfx: *gfx.Gfx, assets: *Assets, w: *ecs.World, view: cam3d.View3D, alpha: f32 }) void {
    const gx = o.gfx;
    const w = o.w;
    const view = o.view;
    const alpha = o.alpha;
    if (w.query(.{attach.JointAttachment}).count() == 0) return;
    tr.ensureGlobals3D(w);
    resolve(w, gx, o.assets);
    const fb = gx.fbSize();
    const aspect = @as(f32, @floatFromInt(@max(fb.w, 1))) / @as(f32, @floatFromInt(@max(fb.h, 1)));
    const fr = Frustum.fromViewProj(view.projection(aspect).mul(view.viewMatrix()));
    attach.apply(w, alpha, &fr);
}

/// A world that an editor's Scene view draws around the game's: its models dimmed by `context_dim`,
/// its lights and sun lighting everything the view shows. It is never ticked and has no part in the
/// game's draw lists, so the game's own view (set 0) and a build without an editor never see it.
/// Pass null to take it away. The world must outlive the frames that draw it.
pub fn setContext(w: ?*ecs.World) void {
    context_world = w;
}

var context_world: ?*ecs.World = null;

/// How much the context is dimmed: 0 draws it like any entity, 1 as black and white at 40% brightness.
pub const context_dim: f32 = 0.6;

/// Draw items the last frame built from the context world (camera lists only).
pub fn contextDraws() usize {
    return context_opaque.items.items.len + context_transparent.items.items.len;
}

/// Draw items the last frame built from the game's own world, for the camera.
pub fn cameraDraws() usize {
    return camera_opaque.items.items.len + camera_transparent.items.items.len;
}

/// An editor view with a 3D scene: builds the frame for `view` (null: the game's camera) at the size of
/// the image `Gfx.fbSize` says, and uploads it into the resources of view `set`. Before the first
/// `beginFrame`, or without a 3D world, it does nothing.
pub fn prepareView(gx: *gfx.Gfx, set: usize, view: ?cam3d.View3D) void {
    const w = game_world orelse return;
    const loaded = Assets.of(w) orelse return;
    view_set = set;
    placeAttachments(.{ .gfx = gx, .assets = loaded, .w = w, .view = view orelse game_view, .alpha = game_alpha });
    // Only an editor's Scene view (set 1) shows the context.
    buildFrame(w, view orelse game_view, game_alpha, if (set == 1) context_world else null, set);
    uploadFrame(gx);
}

/// Culls the models of `w` against the frame's view into `buf` (grown as needed), in a stable order
/// whatever the thread timing was. `all` counts every model, `drawn` those that made it into `buf`.
fn extract(gx: *gfx.Gfx, w: *ecs.World, buf: *[]EntityDraw, view: cam3d.View3D, alpha: f32) struct { all: usize, drawn: u32 } {
    const q = w.query(.{ *Mesh3D, tr.GlobalTransform3D, ?tr.PrevTransform3D, ?*Animator3D, ?morph.MorphWeights });
    const total: usize = q.count();
    if (buf.len < total) {
        if (buf.len > 0) alloc.free(buf.*);
        buf.* = alloc.alloc(EntityDraw, @max(total * 2, 64)) catch @panic("oom");
    }
    ent_count.store(0, .monotonic);
    range_culled_count.store(0, .monotonic);
    shadow_culled_count.store(0, .monotonic);
    const fb_h: f32 = @floatFromInt(@max(gx.fbSize().h, 1));
    const lod_ortho = view.ortho;
    const lod_px = if (lod_ortho) fb_h / (2 * view.ortho_half_h) else fb_h / (2 * @tan(view.fov * 0.5));
    q.parEachCtx(CullCtx{ .tight_bounds = anim_lod.of(w).skip_hidden, .lod_px = lod_px, .lod_ortho = lod_ortho, .out = buf.ptr, .cap = @intCast(buf.len), .n = &ent_count, .fr = frame.frustum, .eye = view.pos, .alpha = alpha, .world = w, .range_culled = &range_culled_count, .shadow_culled = &shadow_culled_count }, cullOne);
    const n: u32 = @min(ent_count.load(.monotonic), @as(u32, @intCast(buf.len)));
    stats.range_culled += range_culled_count.load(.monotonic);
    stats.shadow_culled += shadow_culled_count.load(.monotonic);
    std.sort.pdq(EntityDraw, buf.*[0..n], {}, struct {
        fn less(_: void, a: EntityDraw, b: EntityDraw) bool {
            return a.id < b.id;
        }
    }.less);
    return .{ .all = total, .drawn = n };
}

/// Adds a shadow caster to the face lists of the point lights whose face it reaches.
fn addPointCasters(e: *const EntityDraw, frusta: *const [max_point_faces]Frustum) bool {
    var used = false;
    for (0..frame.n_point_shadows) |s| {
        if (!sphereReaches(frame.point_pos[s], frame.point_range[s], e.bounds)) continue;
        for (0..shadow.faces_per_light) |f| {
            const i = s * shadow.faces_per_light + f;
            if (frame.point_face_on[s][f] and frusta[i].intersectsAabb(e.bounds)) {
                addEntity(&point_lists[i], e, .shadow, null);
                used = true;
            }
        }
    }
    return used;
}

fn sphereReaches(c: Vec3, r: f32, b: Aabb) bool {
    const near = Vec3.v(std.math.clamp(c.x, b.min.x, b.max.x), std.math.clamp(c.y, b.min.y, b.max.y), std.math.clamp(c.z, b.min.z, b.max.z));
    return near.sub(c).lengthSq() <= r * r;
}

fn buildFrame(w: *ecs.World, view: cam3d.View3D, alpha: f32, ctx: ?*ecs.World, set: usize) void {
    const z = prof.zone("render3d.extract");
    defer z.end();
    // A frame is drawn from whatever exists now, not from what the last tick had time to prepare: the
    // render callback can run several times before the first tick (frames faster than ticks, a slow
    // first frame), and entities spawned since the last tick have no world transform or model yet.
    const gx = gfx.Gfx.of(w) orelse return;
    const loaded = Assets.of(w) orelse return;
    tr.ensureGlobals3D(w);
    resolve(w, gx, loaded);
    const fb = gx.fbSize();
    frame.aspect = @as(f32, @floatFromInt(@max(fb.w, 1))) / @as(f32, @floatFromInt(@max(fb.h, 1)));
    frame.view = view;
    frame.view_m = view.viewMatrix();
    frame.proj = view.projection(frame.aspect);
    frame.vp = frame.proj.mul(frame.view_m);
    frame.vp_still = frame.vp;
    frame.taa_on = false;
    frame.jitter = .{ 0, 0 };
    selectTaa(set);
    if (gx.taaConfig()) |cfg| {
        if (set == 0 or !cfg.fsr2) beginTaa(w, view, cfg) else endTaa();
    } else endTaa();
    frame.frustum = Frustum.fromViewProj(frame.vp_still);
    frame.ready = true;
    last_stats = stats;
    stats = .{};

    if (ctx) |cw| {
        tr.ensureGlobals3D(cw);
        resolve(cw, gx, loaded);
        gatherLights(gx, &.{ w, cw }, view);
    } else gatherLights(gx, &.{w}, view);
    frame.assets = loaded;
    frame.models = loaded.models.slots.items;
    frame.lod = loaded.models.lod;
    gatherDecals(loaded, if (ctx) |cw| &.{ w, cw } else &.{w}, view);
    gatherEnvironment(w);
    gatherGi(w, view);

    // Entities, culled in parallel.
    const total = extract(gx, w, &ents, view, alpha);
    const n_ents = total.drawn;
    stats.entities = @intCast(total.all);
    if (frame.taa_on) trackPoses(ents[0..n_ents]);
    if (settings.occlusion_culling) cullOccluded(ents[0..n_ents]);
    const ctx_drawn: u32 = if (ctx) |cw| extract(gx, cw, &context_ents, view, alpha).drawn else 0;

    inst_rows.clearRetainingCapacity();
    prev_inst_rows.clearRetainingCapacity();
    prev_pool.clearRetainingCapacity();
    morphBegin(set);
    skinBegin();
    dropped_instances = false;
    camera_opaque.reset();
    camera_transparent.reset();
    context_opaque.reset();
    context_transparent.reset();
    for (&sun_lists) |*l| l.reset();
    for (&spot_lists) |*l| l.reset();
    for (&point_lists) |*l| l.reset();

    var sun_frusta: [max_cascades]Frustum = undefined;
    const n_casc: usize = if (frame.sun) |s| s.cascades else 0;
    for (0..n_casc) |i| sun_frusta[i] = Frustum.fromViewProj(frame.sun.?.vp[i]);
    var spot_frusta: [lights_mod.max_spot_shadows]Frustum = undefined;
    for (0..frame.n_spot_shadows) |i| spot_frusta[i] = Frustum.fromViewProj(frame.spot_vp[i]);
    var point_frusta: [max_point_faces]Frustum = undefined;
    for (0..frame.n_point_shadows) |s| for (0..shadow.faces_per_light) |f| {
        point_frusta[s * shadow.faces_per_light + f] = Frustum.fromViewProj(frame.point_vp[s][f]);
    };

    for (ents[0..n_ents]) |*e| {
        var used = false;
        if (e.visible) {
            addEntity(&camera_opaque, e, .camera, &camera_transparent);
            stats.visible += 1;
            if (e.fade < 1) stats.faded += 1;
            used = true;
        }
        if (e.cast) {
            for (0..n_casc) |i| if (sun_frusta[i].intersectsAabb(e.bounds)) {
                addEntity(&sun_lists[i], e, .shadow, null);
                used = true;
            };
            for (0..frame.n_spot_shadows) |i| if (spot_frusta[i].intersectsAabb(e.bounds)) {
                addEntity(&spot_lists[i], e, .shadow, null);
                used = true;
            };
            if (addPointCasters(e, &point_frusta)) used = true;
        }
        if (used) if (e.anim_mut) |am| anim_lod.markDrawn(w, am);
    }
    anim_lod.catchUp(w);
    // The context is dimmed and casts shadows like the rest, but is not counted as the game's own.
    adding_context = true;
    defer adding_context = false;
    for (context_ents[0..ctx_drawn]) |*e| {
        if (e.visible) addEntity(&context_opaque, e, .camera, &context_transparent);
        if (!e.cast) continue;
        for (0..n_casc) |i| if (sun_frusta[i].intersectsAabb(e.bounds)) addEntity(&sun_lists[i], e, .shadow, null);
        for (0..frame.n_spot_shadows) |i| if (spot_frusta[i].intersectsAabb(e.bounds)) addEntity(&spot_lists[i], e, .shadow, null);
        _ = addPointCasters(e, &point_frusta);
    }
    finishList(.{ .list = &camera_opaque, .transparent = false, .with_prev = frame.taa_on });
    finishList(.{ .list = &camera_transparent, .transparent = true, .with_prev = frame.taa_on });
    finishList(.{ .list = &context_opaque, .transparent = false, .with_prev = false });
    finishList(.{ .list = &context_transparent, .transparent = true, .with_prev = false });
    for (0..n_casc) |i| finishList(.{ .list = &sun_lists[i], .transparent = false, .with_prev = false });
    for (0..frame.n_spot_shadows) |i| finishList(.{ .list = &spot_lists[i], .transparent = false, .with_prev = false });
    stats.point_lights = frame.n_point_shadows;
    for (0..frame.n_point_shadows * shadow.faces_per_light) |i| {
        finishList(.{ .list = &point_lists[i], .transparent = false, .with_prev = false });
        if (point_lists[i].items.items.len > 0) stats.point_faces += 1;
    }
    if (dropped_instances) log.warn("render3d: more than {d} instances in a frame, the rest are not drawn\n", .{max_instances});
    stats.lights = frame.n_lights;
    stats.skin_meshes = @intCast(skin_jobs.items.len);
    stats.skin_vertices = skin_vertices;

    // The cluster grid of this view; the CPU binning (when used) runs in `uploadFrame`.
    const half_y: f32 = if (view.ortho) view.ortho_half_h else @tan(view.fov * 0.5);
    cluster_view = .{ .view = frame.view_m, .near = view.near, .far = view.far, .half_x = half_y * frame.aspect, .half_y = half_y, .ortho = view.ortho };
}

// ------------------------------------------------------------------------------ occlusion culling

const Occluder = struct { share: f32, idx: u32, tris: u32 };

fn occluderLess(_: void, a: Occluder, b: Occluder) bool {
    if (a.share != b.share) return a.share > b.share;
    return a.idx < b.idx;
}

/// The triangles the opaque, one-sided or two-sided surface of an entity gives an occluder, 0 when it is none.
fn occluderTriangles(e: *const EntityDraw) u32 {
    if (!e.visible or e.fade < 1 or e.material != no_effect) return 0;
    const asset = frame.models[e.asset].?;
    if (asset.skinned()) return 0;
    for (asset.model.meshes) |mesh| if (mesh.morph != null) return 0;
    var n: u32 = 0;
    for (asset.model.instances) |inst| for (asset.meshes[inst.mesh].prims) |prim| {
        if (prim.blend or prim.alpha_cutoff >= 0) continue;
        n += prim.index_count / 3;
    };
    return n;
}

var occ_clip: std.ArrayList(occlusion.Clip) = .empty;
var occ_list: std.ArrayList(Occluder) = .empty;

fn rasteriseOccluder(e: *const EntityDraw, vp: Mat4) void {
    const asset = frame.models[e.asset].?;
    for (asset.model.instances) |inst| {
        const mesh = &asset.model.meshes[inst.mesh];
        const mvp = vp.mul(e.world.mul(inst.offset));
        occ_clip.resize(alloc, mesh.vertices.len) catch @panic("oom");
        for (mesh.vertices, occ_clip.items) |vtx, *out| {
            const x = vtx.pos[0];
            const y = vtx.pos[1];
            const z = vtx.pos[2];
            out.* = .{
                mvp.m[0] * x + mvp.m[4] * y + mvp.m[8] * z + mvp.m[12],
                mvp.m[1] * x + mvp.m[5] * y + mvp.m[9] * z + mvp.m[13],
                mvp.m[2] * x + mvp.m[6] * y + mvp.m[10] * z + mvp.m[14],
                mvp.m[3] * x + mvp.m[7] * y + mvp.m[11] * z + mvp.m[15],
            };
        }
        for (asset.meshes[inst.mesh].prims) |prim| {
            if (prim.blend or prim.alpha_cutoff >= 0) continue;
            const side: occlusion.Side = if (prim.double_sided) .both else .back;
            const idx = mesh.indices[prim.first_index..][0..prim.index_count];
            var t: usize = 0;
            while (t + 2 < idx.len) : (t += 3) {
                const a = occ_clip.items[idx[t]];
                const b = occ_clip.items[idx[t + 1]];
                const c = occ_clip.items[idx[t + 2]];
                occlusion.triangle(a, b, c, side);
            }
        }
    }
}

/// Takes the meshes the large opaque meshes of the view hide out of `list` (their `visible` flag; shadows keep
/// their own culling and an occluded mesh still casts).
fn cullOccluded(list: []EntityDraw) void {
    const z = prof.zone("render3d.occlusion");
    defer z.end();
    const w: u32 = std.math.clamp(settings.occlusion_width, 32, 2048);
    const h: u32 = @max(@as(u32, @intFromFloat(@ceil(@as(f32, @floatFromInt(w)) / frame.aspect))), 1);
    occlusion.begin(w, h, frame.view.ortho);
    const vp = frame.vp_still;
    occ_list.clearRetainingCapacity();
    for (list, 0..) |*e, i| {
        const tris = occluderTriangles(e);
        if (tris == 0) continue;
        const share = occlusion.screenShare(occlusion.projectBox(vp, e.bounds));
        if (share < settings.occlusion_min_screen_share) continue;
        occ_list.append(alloc, .{ .share = share, .idx = @intCast(i), .tris = tris }) catch @panic("oom");
    }
    std.sort.pdq(Occluder, occ_list.items, {}, occluderLess);
    var left = settings.occlusion_triangles;
    for (occ_list.items) |o| {
        if (o.tris > left) continue;
        left -= o.tris;
        rasteriseOccluder(&list[o.idx], vp);
        stats.occluders += 1;
        stats.occluder_triangles += o.tris;
    }
    if (stats.occluders == 0) return;
    occlusion.finish();
    for (list) |*e| {
        if (!e.visible) continue;
        if (occlusion.occluded(vp, e.bounds)) {
            e.visible = false;
            stats.occlusion_culled += 1;
        }
    }
}

// ------------------------------------------------------------------------------ temporal antialiasing

/// The state temporal antialiasing carries from frame to frame. It exists only while the graph has an
/// enabled temporal pass; a graph without one never touches it.
pub const Taa = struct {
    /// Rendered frames, counted by `beginFrame`. The jitter position is this modulo the phases, so a
    /// lockstep run draws the same sequence every time.
    frame_no: u32 = 0,
    /// The view-projection of the last game frame, without jitter, and the matrices and tan of the
    /// field of view the sky motion needs.
    vp: Mat4 = Mat4.identity,
    prev_vp: Mat4 = Mat4.identity,
    view_m: Mat4 = Mat4.identity,
    prev_view_m: Mat4 = Mat4.identity,
    tan: [2]f32 = .{ 1, 1 },
    prev_tan: [2]f32 = .{ 1, 1 },
    ortho: bool = false,
    /// A last frame exists to take motion from.
    have_prev: bool = false,
    was_on: bool = false,
    /// The frame whose first build rolled the matrices.
    stamp: u32 = 0,
    prev_view: cam3d.View3D = .{},
    cuts: u32 = 0,
    reset: bool = false,
};
pub var taa: Taa = .{};

var taa_saved: [view_sets]Taa = @splat(.{});
var taa_set: usize = 0;

fn selectTaa(set: usize) void {
    if (set == taa_set) return;
    const n = taa.frame_no;
    taa_saved[taa_set] = taa;
    taa = taa_saved[set];
    taa.frame_no = n;
    taa_set = set;
}

fn taaOf(set: usize) *Taa {
    return if (set == taa_set) &taa else &taa_saved[set];
}

/// A camera that moves farther than this in one frame, or turns more than `cut_angle`, cuts.
const cut_distance: f32 = 5;
const cut_angle: f32 = 0.9;

/// Frames over which the light of the `ssil` stage fades in after the stage is switched on or added to the graph.
pub const ssil_fade_frames = ssil.fade_frames;

/// Asks the temporal pass to forget its history on the next frame: call it when the game moves the
/// camera or the scene somewhere else at once. Cuts of the camera brain and big jumps of the view do it
/// by themselves.
pub fn resetHistory() void {
    taa.reset = true;
    for (&taa_saved) |*t| t.reset = true;
    reset_epoch +%= 1;
}

/// Counts the requests of `resetHistory`: a temporal effect that is not the temporal pass compares it
/// with the value it saw last.
var reset_epoch: u32 = 0;

/// For `Gfx.endFrame`: whether the history of view `set` has to be dropped now, and clears the request.
pub fn takeHistoryReset(set: usize) bool {
    const t = taaOf(set);
    const r = t.reset;
    t.reset = false;
    return r;
}

/// Element `i` (from 1) of the Halton sequence in `base`, in [0, 1).
pub fn halton(i: u32, base: u32) f32 {
    var f: f32 = 1;
    var r: f32 = 0;
    var n = i;
    const b: f32 = @floatFromInt(base);
    while (n > 0) {
        f /= b;
        r += f * @as(f32, @floatFromInt(n % base));
        n /= base;
    }
    return r;
}

/// The jitter the frame being drawn moved the picture by, in clip space (zero without a temporal pass).
pub fn jitterNdc() [2]f32 {
    return frame.jitter;
}

/// The jitter of frame `frame_no`, in pixels (-0.5 to 0.5 on each axis), for a sequence of `phases`.
pub fn jitterPixels(frame_no: u32, phases: u32) [2]f32 {
    if (phases <= 1) return .{ 0, 0 };
    const i = frame_no % phases + 1;
    return .{ halton(i, 2) - 0.5, halton(i, 3) - 0.5 };
}

/// `proj` with the picture moved by `ndc` in clip space (x and y), whatever the projection is.
pub fn jitterProjection(proj: Mat4, ndc: [2]f32) Mat4 {
    var r = proj;
    inline for (0..4) |c| {
        r.m[c * 4 + 0] += ndc[0] * proj.m[c * 4 + 3];
        r.m[c * 4 + 1] += ndc[1] * proj.m[c * 4 + 3];
    }
    return r;
}

fn tanOf(v: cam3d.View3D) [2]f32 {
    const half_y: f32 = if (v.ortho) v.ortho_half_h else @tan(v.fov * 0.5);
    return .{ half_y * frame.aspect, half_y };
}

/// Sets up the frame for the temporal pass: the jittered projection, and the matrices of last frame and
/// the cut detection. The first build of a game frame moves this frame's matrices to last frame's; every
/// build of the frame (an editor view is built again at the size of its panel) sets this frame's.
fn beginTaa(w: *ecs.World, view: cam3d.View3D, cfg: gfx.TaaConfig) void {
    frame.taa_on = true;
    const px = jitterPixels(taa.frame_no, cfg.phases);
    frame.jitter = .{ 2 * px[0] / @as(f32, @floatFromInt(@max(cfg.size.w, 1))), 2 * px[1] / @as(f32, @floatFromInt(@max(cfg.size.h, 1))) };
    frame.proj = jitterProjection(frame.proj, frame.jitter);
    frame.vp = frame.proj.mul(frame.view_m);
    if (taa.stamp != taa.frame_no or !taa.was_on) {
        const cuts = cam3d.brain(w).cuts;
        var cut = !taa.was_on or !taa.have_prev or cuts != taa.cuts or taa.stamp +% 1 != taa.frame_no;
        if (!cut) {
            const a = taa.prev_view;
            const angle = 2 * std.math.acos(std.math.clamp(@abs(a.rot.dot(view.rot)), 0, 1));
            if (a.pos.sub(view.pos).length() > cut_distance or angle > cut_angle or a.ortho != view.ortho) cut = true;
        }
        if (cut) taa.reset = true;
        taa.cuts = cuts;
        taa.was_on = true;
        taa.stamp = taa.frame_no;
        taa.prev_vp = if (cut) frame.vp_still else taa.vp;
        taa.prev_view_m = if (cut) frame.view_m else taa.view_m;
        taa.prev_tan = if (cut) tanOf(view) else taa.tan;
        taa.prev_view = view;
    }
    taa.vp = frame.vp_still;
    taa.view_m = frame.view_m;
    taa.tan = tanOf(view);
    taa.ortho = view.ortho;
    taa.have_prev = true;
}

/// Turns the temporal state off when the graph stops using it, so the next time it starts clean.
pub fn endTaa() void {
    taa.was_on = false;
    taa.have_prev = false;
}

const no_gen = std.math.maxInt(u32);
const Pose = struct { cur: Mat4 = Mat4.identity, prev: Mat4 = Mat4.identity, stamp: u32 = 0, gen: u32 = no_gen };
var poses: std.ArrayList(Pose) = .empty;
var pal_last_frame: u32 = std.math.maxInt(u32);
var pal_last_epoch: u32 = 0;
var pal_prev_ok = false;

fn trackPoses(list: []EntityDraw) void {
    const now = taa.frame_no;
    notePaletteFrame(now);
    for (list) |*e| {
        const id: usize = e.id;
        if (id >= poses.items.len) {
            const old = poses.items.len;
            poses.resize(alloc, id + 1) catch @panic("oom");
            @memset(poses.items[old..], .{});
        }
        const p = &poses.items[id];
        if (p.gen != e.gen) p.* = .{ .cur = e.world, .prev = e.world, .stamp = now -% 100, .gen = e.gen };
        if (p.stamp != now) {
            p.prev = if (p.stamp +% 1 == now) p.cur else e.world;
            p.cur = e.world;
            p.stamp = now;
        }
        e.prev_world = p.prev;
    }
}

fn notePaletteFrame(now: u32) void {
    if (pal_last_frame == now) return;
    pal_prev_ok = pal_last_frame +% 1 == now and anim.palettes.epoch != pal_last_epoch;
    pal_last_frame = now;
    pal_last_epoch = anim.palettes.epoch;
    anim.palettes.consume();
}

const pal_ident_slots: i32 = anim.max_joints;

var pal_buf: [view_sets]sg.Buffer = @splat(.{});
var pal_view: [view_sets]sg.View = @splat(.{});
var pal_cap: [view_sets]u32 = @splat(0);
var pal_stage: std.ArrayList(anim.Rows) = .empty;
var pal_base_cur: i32 = pal_ident_slots;
var pal_base_prev: i32 = pal_ident_slots;

fn uploadPalettes() void {
    const fp = &anim.palettes;
    const ncur: usize = fp.used[fp.cur];
    const nprev: usize = if (frame.taa_on and pal_prev_ok) fp.used[fp.cur ^ 1] else 0;
    const ident: usize = @intCast(pal_ident_slots);
    const slots = ident + ncur + nprev;
    pal_stage.resize(alloc, slots) catch @panic("oom");
    const st = pal_stage.items;
    @memset(st[0..ident], anim.identity_rows);
    @memcpy(st[ident..][0..ncur], fp.bufs[fp.cur][0..ncur]);
    if (nprev > 0) @memcpy(st[ident + ncur ..][0..nprev], fp.bufs[fp.cur ^ 1][0..nprev]);
    stats.palette_slots = @intCast(slots);
    pal_base_cur = pal_ident_slots;
    pal_base_prev = pal_ident_slots + @as(i32, @intCast(ncur));
    const v = view_set;
    if (pal_cap[v] < slots) {
        if (pal_buf[v].id != 0) {
            sg.destroyView(pal_view[v]);
            sg.destroyBuffer(pal_buf[v]);
        }
        const cap: u32 = @intCast(@max(slots, 2 * pal_cap[v], 1024));
        pal_buf[v] = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true, .write_transient = true }, .size = @as(usize, cap) * 48 });
        pal_view[v] = sg.makeView(.{ .storage_buffer = .{ .buffer = pal_buf[v] } });
        pal_cap[v] = cap;
    }
    sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = st.ptr, .size = slots * 48 } }, .dst = .{ .buffer = pal_buf[v] }, .size = slots * 48 });
}

const MorphSet = struct {
    buf: [2]sg.Buffer = .{ .{}, .{} },
    view: [2]sg.View = .{ .{}, .{} },
    cap: u32 = 0,
    cur: u1 = 0,
    built: u32 = std.math.maxInt(u32),
    ran: u32 = std.math.maxInt(u32),
    prev_ok: bool = false,
    slots: [2]std.AutoHashMapUnmanaged([2]u64, u32) = .{ .empty, .empty },
    slot_cur: u1 = 0,
};
var morph_sets: [view_sets]MorphSet = @splat(.{});
/// Off, the velocity pass takes a morphed vertex to have stayed where it is.
pub var morph_prev_enabled = true;
/// Off, the blend leaves the normal deltas out.
pub var morph_normals_enabled = true;

pub var morph_last: struct { meshes: u32 = 0, vertices: u32 = 0 } = .{};

const Vertex = assets.Vertex;

fn morphBegin(set: usize) void {
    morph_jobs.clearRetainingCapacity();
    morph_index.clearRetainingCapacity();
    morph_vertices = 0;
    morph_set = set;
    const ms = &morph_sets[set];
    if (ms.built != taa.frame_no) {
        ms.built = taa.frame_no;
        ms.slot_cur ^= 1;
        ms.slots[ms.slot_cur].clearRetainingCapacity();
        ms.prev_ok = ms.ran +% 1 == taa.frame_no;
    }
}

fn bindVb(bind: *sg.Bindings, vb: sg.Buffer, it: *const Item) void {
    if (it.skin != no_morph) {
        const ss = &skin_sets[view_set];
        bind.vertex_buffers[0] = ss.buf;
        bind.vertex_buffer_offsets[0] = @intCast(skin_jobs.items[it.skin].first * skin_vertex_stride);
        bind.vertex_buffers[2] = vb;
        return;
    }
    if (it.morph == no_morph) {
        bind.vertex_buffers[0] = vb;
        return;
    }
    const ms = &morph_sets[view_set];
    bind.vertex_buffers[0] = ms.buf[ms.cur];
    bind.vertex_buffer_offsets[0] = @intCast(morph_jobs.items[it.morph].first * @sizeOf(Vertex));
}

fn bindPrevVb(bind: *sg.Bindings, vb: sg.Buffer, it: *const Item) void {
    if (it.skin != no_morph) {
        const ss = &skin_sets[view_set];
        bind.vertex_buffers[4] = ss.prev;
        bind.vertex_buffer_offsets[4] = @intCast(skin_jobs.items[it.skin].first * skin_prev_stride);
        return;
    }
    if (it.morph == no_morph) {
        bind.vertex_buffers[4] = vb;
        return;
    }
    const ms = &morph_sets[view_set];
    const job = &morph_jobs.items[it.morph];
    if (morph_prev_enabled and frame.taa_on and ms.prev_ok and job.prev_first != no_morph) {
        bind.vertex_buffers[4] = ms.buf[ms.cur ^ 1];
        bind.vertex_buffer_offsets[4] = @intCast(job.prev_first * @sizeOf(Vertex));
    } else {
        bind.vertex_buffers[4] = ms.buf[ms.cur];
        bind.vertex_buffer_offsets[4] = @intCast(job.first * @sizeOf(Vertex));
    }
}

const skin_vertex_stride = 40;
const skin_prev_stride = 12;

const SkinSet = struct {
    buf: sg.Buffer = .{},
    prev: sg.Buffer = .{},
    view: sg.View = .{},
    prev_view: sg.View = .{},
    cap: u32 = 0,
    prev_cap: u32 = 0,
};
var skin_prev_none: sg.Buffer = .{};
var skin_prev_none_view: sg.View = .{};
var skin_sets: [view_sets]SkinSet = @splat(.{});

pub var skin_last: struct { meshes: u32 = 0, vertices: u32 = 0 } = .{};

fn skinBegin() void {
    skin_jobs.clearRetainingCapacity();
    skin_index.clearRetainingCapacity();
    skin_shared.clearRetainingCapacity();
    skin_vertices = 0;
}

fn runSkin(gx: *gfx.Gfx) void {
    if (skin_jobs.items.len == 0) return;
    const z = prof.zone("render3d.skin");
    defer z.end();
    skin_last = .{ .meshes = @intCast(skin_jobs.items.len), .vertices = skin_vertices };
    const v = view_set;
    const ss = &skin_sets[v];
    if (ss.cap < skin_vertices) {
        if (ss.buf.id != 0) {
            sg.destroyView(ss.view);
            sg.destroyBuffer(ss.buf);
        }
        const cap = @max(skin_vertices, ss.cap * 2, 1024);
        ss.buf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = true }, .size = @as(usize, cap) * skin_vertex_stride });
        ss.view = sg.makeView(.{ .storage_buffer = .{ .buffer = ss.buf } });
        ss.cap = cap;
    }
    if (!velocity_stage and ss.prev.id != 0) {
        sg.destroyView(ss.prev_view);
        sg.destroyBuffer(ss.prev);
        ss.prev = .{};
        ss.prev_view = .{};
        ss.prev_cap = 0;
    }
    if (velocity_stage and ss.prev_cap < skin_vertices) {
        if (ss.prev.id != 0) {
            sg.destroyView(ss.prev_view);
            sg.destroyBuffer(ss.prev);
        }
        const cap = @max(skin_vertices, ss.prev_cap * 2, 1024);
        ss.prev = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = true }, .size = @as(usize, cap) * skin_prev_stride });
        ss.prev_view = sg.makeView(.{ .storage_buffer = .{ .buffer = ss.prev } });
        ss.prev_cap = cap;
    }
    if (skin_prev_none.id == 0) {
        skin_prev_none = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .size = 256 });
        skin_prev_none_view = sg.makeView(.{ .storage_buffer = .{ .buffer = skin_prev_none } });
    }
    if (gpu.skin_pipe.id == 0) {
        const sh = gx.programShader("skin", shd_skin.skinShaderDesc);
        gpu.skin_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
    }
    const ms = &morph_sets[v];
    skin_order.clearRetainingCapacity();
    for (skin_jobs.items, 0..) |job, i| if (job.morph == no_morph) skin_order.append(alloc, @intCast(i)) catch @panic("oom");
    std.sort.pdq(u32, skin_order.items, {}, skinJobLess);
    sg.beginPass(.{ .compute = true });
    sg.applyPipeline(gpu.skin_pipe);
    var p = std.mem.zeroes(shd_skin.SkParams);
    var at: usize = 0;
    while (at < skin_order.items.len) {
        const head = skin_jobs.items[skin_order.items[at]];
        const sk = frame.models[head.asset].?.meshes[head.mesh].skin orelse {
            at += 1;
            continue;
        };
        var n: usize = 0;
        while (at + n < skin_order.items.len and n < skin_pose_chunk) {
            const job = &skin_jobs.items[skin_order.items[at + n]];
            if (job.asset != head.asset or job.mesh != head.mesh or job.wide != head.wide) break;
            skinPose(.{ .p = &p, .k = n, .job = job, .src_cur = sk.vb_view, .src_prev = sk.vb_view, .first_cur = 0, .first_prev = 0 });
            n += 1;
        }
        at += n;
        dispatchSkin(.{ .p = &p, .ss = ss, .sk = sk, .job = head, .n = n, .src_cur = sk.vb_view, .src_prev = sk.vb_view });
    }
    for (skin_jobs.items) |*job| {
        if (job.morph == no_morph) continue;
        const sk = frame.models[job.asset].?.meshes[job.mesh].skin orelse continue;
        const mj = &morph_jobs.items[job.morph];
        var src_prev = ms.view[ms.cur];
        var first_prev = mj.first;
        if (morph_prev_enabled and frame.taa_on and ms.prev_ok and mj.prev_first != no_morph) {
            src_prev = ms.view[ms.cur ^ 1];
            first_prev = mj.prev_first;
        }
        skinPose(.{ .p = &p, .k = 0, .job = job, .src_cur = ms.view[ms.cur], .src_prev = src_prev, .first_cur = mj.first, .first_prev = first_prev });
        dispatchSkin(.{ .p = &p, .ss = ss, .sk = sk, .job = job.*, .n = 1, .src_cur = ms.view[ms.cur], .src_prev = src_prev });
    }
    sg.endPass();
}

const skin_pose_chunk = 128;
var skin_order: std.ArrayList(u32) = .empty;

fn skinJobLess(_: void, a: u32, b: u32) bool {
    const x = &skin_jobs.items[a];
    const y = &skin_jobs.items[b];
    if (x.asset != y.asset) return x.asset < y.asset;
    if (x.mesh != y.mesh) return x.mesh < y.mesh;
    if (x.wide != y.wide) return !x.wide;
    return x.first < y.first;
}

fn skinPose(o: struct { p: *shd_skin.SkParams, k: usize, job: *const SkinJob, src_cur: sg.View, src_prev: sg.View, first_cur: u32, first_prev: u32 }) void {
    const base_cur: i32 = if (o.job.cur_off == no_palette) 0 else pal_base_cur + @as(i32, @intCast(o.job.cur_off));
    const base_prev: i32 = if (o.job.moved) pal_base_prev + @as(i32, @intCast(o.job.prev_off)) else base_cur;
    const same = base_prev == base_cur and o.src_prev.id == o.src_cur.id and o.first_prev == o.first_cur;
    const prev_mode: i32 = if (!velocity_stage) 0 else if (o.job.want_prev and frame.taa_on and !same) 1 else 2;
    o.p.pose[2 * o.k] = .{ @intCast(o.job.first), @intCast(o.first_cur), @intCast(o.first_prev), prev_mode };
    o.p.pose[2 * o.k + 1] = .{ base_cur, base_prev, 0, 0 };
}

fn dispatchSkin(o: struct { p: *shd_skin.SkParams, ss: *const SkinSet, sk: assets.SkinGpu, job: SkinJob, n: usize, src_cur: sg.View, src_prev: sg.View }) void {
    var bind = sg.Bindings{};
    bind.views[shd_skin.VIEW_sk_src_t] = o.src_cur;
    bind.views[shd_skin.VIEW_sk_src_prev_t] = o.src_prev;
    bind.views[shd_skin.VIEW_sk_pal_t] = pal_view[view_set];
    bind.views[shd_skin.VIEW_sk_inf0_t] = o.sk.inf_view;
    bind.views[shd_skin.VIEW_sk_inf1_t] = o.sk.inf1_view;
    bind.views[shd_skin.VIEW_sk_out_t] = o.ss.view;
    bind.views[shd_skin.VIEW_sk_out_prev_t] = if (velocity_stage) o.ss.prev_view else skin_prev_none_view;
    sg.applyBindings(bind);
    o.p.info = .{ @intCast(o.job.count), if (o.job.wide) 8 else 4, @intCast(o.n), 0 };
    sg.applyUniforms(shd_skin.UB_sk_params, sg.asRange(o.p));
    sg.dispatch(@intCast((o.job.count + 63) / 64), @intCast(o.n), 1);
}

fn runMorph(gx: *gfx.Gfx) void {
    if (morph_jobs.items.len == 0) return;
    const z = prof.zone("render3d.morph");
    defer z.end();
    morph_last = .{ .meshes = @intCast(morph_jobs.items.len), .vertices = morph_vertices };
    const v = view_set;
    const ms = &morph_sets[v];
    if (ms.ran != taa.frame_no) {
        ms.cur ^= 1;
        ms.ran = taa.frame_no;
    }
    if (ms.cap < morph_vertices) {
        for (0..2) |i| if (ms.buf[i].id != 0) {
            if (ms.view[i].id != 0) sg.destroyView(ms.view[i]);
            sg.destroyBuffer(ms.buf[i]);
        };
        const cap = @max(morph_vertices, ms.cap * 2, 1024);
        const size: usize = @as(usize, cap) * @sizeOf(Vertex);
        for (0..2) |i| {
            ms.buf[i] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = true }, .size = size });
            ms.view[i] = sg.makeView(.{ .storage_buffer = .{ .buffer = ms.buf[i] } });
        }
        ms.cap = cap;
        ms.prev_ok = false;
    }
    if (gpu.morph_pipe.id == 0) {
        const sh = gx.programShader("morph", shd_morph.morphShaderDesc);
        gpu.morph_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
    }
    sg.beginPass(.{ .compute = true });
    sg.applyPipeline(gpu.morph_pipe);
    for (morph_jobs.items) |job| {
        const mg = frame.models[job.asset].?.meshes[job.mesh].morph orelse continue;
        var bind = sg.Bindings{};
        bind.views[shd_morph.VIEW_mp_base_t] = mg.base_view;
        bind.views[shd_morph.VIEW_mp_offs_t] = mg.offsets_view;
        bind.views[shd_morph.VIEW_mp_ents_t] = mg.entries_view;
        bind.views[shd_morph.VIEW_mp_out_t] = ms.view[ms.cur];
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd_morph.MpParams);
        p.info = .{ @intCast(job.count), @intCast(job.first), if (morph_normals_enabled) 0 else 1, 0 };
        for (0..16) |i| p.wt[i] = job.weights[i * 4 ..][0..4].*;
        sg.applyUniforms(shd_morph.UB_mp_params, sg.asRange(&p));
        sg.dispatch(@intCast((job.count + 63) / 64), 1, 1);
    }
    sg.endPass();
}

// ------------------------------------------------------------------------------ GPU resources

const Gpu = struct {
    ready: bool = false,
    // One set per view the editor draws in a frame: a transient resource is written once per frame.
    inst_buf: [view_sets]sg.Buffer = @splat(.{}),
    /// Last frame's instance rows of the camera's opaque list; made when temporal antialiasing first needs them.
    prev_buf: [view_sets]sg.Buffer = @splat(.{}),
    light_img: [view_sets]sg.Image = @splat(.{}),
    light_texels: [light_tex_w * (1 + decal.max_rows)][4]f32 = undefined,
    light_view: [view_sets]sg.View = @splat(.{}),
    // Light and decal lists (`cluster.list_width` by twice the clusters) as written by the CPU...
    // ...and as written by the compute shader.
    gpu_list_img: sg.Image = .{},
    gpu_list_tex: sg.View = .{},
    gpu_list_store: sg.View = .{},
    /// A triangle over the whole target, for passes without a texture to bind.
    tri_buf: sg.Buffer = .{},
    smp_material: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},
    smp_shadow: sg.Sampler = .{},
    dummy_depth: sg.Image = .{},
    dummy_depth_view: sg.View = .{},
    compute_pipe: sg.Pipeline = .{},
    morph_pipe: sg.Pipeline = .{},
    skin_pipe: sg.Pipeline = .{},
};
var gpu: Gpu = .{};
/// The set of GPU resources the current view reads and writes.
var view_set: usize = 0;
const view_sets = gfx.max_views;

const light_tex_w: i32 = lights_mod.max_lights * lights_mod.texels_per_light;
comptime {
    std.debug.assert(decal.decals_per_row * decal.texels_per_decal <= light_tex_w);
}

fn ensureGpu() void {
    if (gpu.ready) return;
    gpu.ready = true;
    for (0..view_sets) |i| {
        gpu.inst_buf[i] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_instances * 48 });
        gpu.light_img[i] = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = light_tex_w, .height = 1 + decal.max_rows, .pixel_format = .RGBA32F });
        gpu.light_view[i] = sg.makeView(.{ .texture = .{ .image = gpu.light_img[i] } });
    }
    gpu.gpu_list_img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = cluster.list_width, .height = 2 * cluster.clusters, .pixel_format = .R32UI });
    gpu.gpu_list_tex = sg.makeView(.{ .texture = .{ .image = gpu.gpu_list_img } });
    gpu.gpu_list_store = sg.makeView(.{ .storage_image = .{ .image = gpu.gpu_list_img } });
    const tri = [_]f32{ -1, -1, 3, -1, -1, 3 };
    gpu.tri_buf = sg.makeBuffer(.{ .data = sg.asRange(&tri) });
    gpu.smp_material = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .REPEAT, .max_anisotropy = 8 });
    gpu.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    gpu.smp_shadow = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE, .compare = .LESS_EQUAL });
    gpu.dummy_depth = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = 4, .height = 4, .pixel_format = .DEPTH, .sample_count = 1 });
    gpu.dummy_depth_view = sg.makeView(.{ .texture = .{ .image = gpu.dummy_depth } });
}

// ------------------------------------------------------------------------------ pipelines

const PipeKey = struct {
    kind: enum { depth, pbr, velocity, velocity_sky, ssr_gbuf },
    effect: u16 = 0,
    skinned: bool = false,
    cull: fxm.Cull,
    blend: bool = false,
    shadow: bool = false,
    fade: bool = false,
    cut: bool = false,
    color: sg.PixelFormat = .NONE,
    samples: u8 = 1,
    limiter: bool = false,
};
const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };
var pipes: std.ArrayList(PipeEntry) = .empty;
var shader_depth_static: sg.Shader = .{};
var shader_depth_static_fade: sg.Shader = .{};
var shader_vel_static_fade: sg.Shader = .{};
var shader_vel_static: sg.Shader = .{};
var shader_vel_static_cut: sg.Shader = .{};
var shader_vel_sky: sg.Shader = .{};
var shader_ssr_static: sg.Shader = .{};
var shader_pbr_limiter: sg.Shader = .{};

fn pbrShader(gx: *gfx.Gfx, key: PipeKey) sg.Shader {
    if (key.limiter) {
        const program = gx.effectDesc(key.effect).programName();
        if (std.mem.eql(u8, program, "pbr")) {
            if (shader_pbr_limiter.id == 0) shader_pbr_limiter = gx.programShader("pbr_limiter", shd_pbr.pbrLimiterShaderDesc);
            return shader_pbr_limiter;
        }
    }
    return gx.effectShader(key.effect);
}

pub fn invalidatePipelines() void {
    for (pipes.items) |e| sg.destroyPipeline(e.pipe);
    pipes.clearRetainingCapacity();
    for ([_]*sg.Shader{ &shader_depth_static, &shader_depth_static_fade, &shader_vel_static_fade, &shader_vel_static, &shader_vel_static_cut, &shader_vel_sky, &shader_ssr_static, &shader_pbr_limiter }) |sh| {
        if (sh.id != 0) sg.destroyShader(sh.*);
        sh.* = .{};
    }
    ibl.invalidatePipelines();
    volfog.invalidatePipelines();
    ssr.invalidatePipelines();
    ssil.invalidatePipelines();
    glow.invalidatePipelines();
    dof.invalidatePipelines();
    exposure.invalidatePipelines();
    sdfgi.invalidatePipelines();
    particles.invalidatePipelines();
    if (gpu.compute_pipe.id != 0) {
        sg.destroyPipeline(gpu.compute_pipe);
        gpu.compute_pipe = .{};
    }
}

fn cullMode(c: fxm.Cull) sg.CullMode {
    return switch (c) {
        .back => .BACK,
        .front => .FRONT,
        .none => .NONE,
    };
}

fn meshLayout(o: struct { skinned: bool, full: bool }) sg.VertexLayoutState {
    var l = sg.VertexLayoutState{};
    l.buffers[0].stride = if (o.skinned) skin_vertex_stride else @sizeOf(assets.Vertex);
    l.buffers[1] = .{ .stride = 48, .step_func = .PER_INSTANCE };
    l.attrs[0] = .{ .format = .FLOAT3, .offset = @offsetOf(assets.Vertex, "pos"), .buffer_index = 0 };
    var inst: usize = 1;
    if (o.full) {
        l.attrs[1] = .{ .format = .FLOAT3, .offset = @offsetOf(assets.Vertex, "normal"), .buffer_index = 0 };
        l.attrs[2] = .{ .format = .FLOAT4, .offset = @offsetOf(assets.Vertex, "tangent"), .buffer_index = 0 };
        l.attrs[3] = .{ .format = .FLOAT2, .offset = @offsetOf(assets.Vertex, "uv"), .buffer_index = if (o.skinned) 2 else 0 };
        if (o.skinned) l.buffers[2].stride = @sizeOf(assets.Vertex);
        inst = 4;
    }
    l.attrs[inst] = .{ .format = .FLOAT4, .offset = 0, .buffer_index = 1 };
    l.attrs[inst + 1] = .{ .format = .FLOAT4, .offset = 16, .buffer_index = 1 };
    l.attrs[inst + 2] = .{ .format = .FLOAT4, .offset = 32, .buffer_index = 1 };
    return l;
}

fn velocityLayout(skinned: bool, cut: bool) sg.VertexLayoutState {
    var l = sg.VertexLayoutState{};
    l.buffers[0].stride = if (skinned) skin_vertex_stride else @sizeOf(assets.Vertex);
    l.buffers[1] = .{ .stride = 48, .step_func = .PER_INSTANCE };
    l.buffers[3] = .{ .stride = 48, .step_func = .PER_INSTANCE };
    l.buffers[4].stride = if (skinned) skin_prev_stride else @sizeOf(assets.Vertex);
    l.attrs[0] = .{ .format = .FLOAT3, .offset = @offsetOf(assets.Vertex, "pos"), .buffer_index = 0 };
    inline for (0..3) |k| {
        l.attrs[1 + k] = .{ .format = .FLOAT4, .offset = @intCast(16 * k), .buffer_index = 1 };
        l.attrs[4 + k] = .{ .format = .FLOAT4, .offset = @intCast(16 * k), .buffer_index = 3 };
    }
    if (cut) l.attrs[7] = .{ .format = .FLOAT2, .offset = @offsetOf(assets.Vertex, "uv"), .buffer_index = if (skinned) 2 else 0 };
    if (cut and skinned) l.buffers[2].stride = @sizeOf(assets.Vertex);
    l.attrs[@as(usize, 7) + @intFromBool(cut)] = .{ .format = .FLOAT3, .offset = 0, .buffer_index = 4 };
    return l;
}

fn pipeFor(gx: *gfx.Gfx, key: PipeKey) sg.Pipeline {
    for (pipes.items) |e| if (std.meta.eql(e.key, key)) return e.pipe;
    var d: sg.PipelineDesc = .{ .index_type = .UINT32, .cull_mode = cullMode(key.cull), .face_winding = .CCW, .sample_count = key.samples };
    switch (key.kind) {
        .depth => {
            if (shader_depth_static.id == 0) shader_depth_static = gx.programShader("depth_static", shd_depth.depthStaticShaderDesc);
            if (key.fade and shader_depth_static_fade.id == 0) shader_depth_static_fade = gx.programShader("depth_static_fade", shd_depth.depthStaticFadeShaderDesc);
            d.shader = if (key.fade) shader_depth_static_fade else shader_depth_static;
            d.layout = meshLayout(.{ .skinned = key.skinned, .full = false });
            d.color_count = 0;
            d.colors[0].pixel_format = .NONE;
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
            if (key.shadow) {
                d.depth.bias = 1.5;
                d.depth.bias_slope_scale = 2.0;
            }
        },
        .velocity => {
            if (shader_vel_static.id == 0) shader_vel_static = gx.programShader("velocity_static", shd_velocity.velocityStaticShaderDesc);
            if (key.fade and shader_vel_static_fade.id == 0) shader_vel_static_fade = gx.programShader("velocity_static_fade", shd_velocity.velocityStaticFadeShaderDesc);
            if (key.cut and shader_vel_static_cut.id == 0) shader_vel_static_cut = gx.programShader("velocity_static_cut", shd_velocity.velocityStaticCutShaderDesc);
            d.shader = if (key.cut) shader_vel_static_cut else if (key.fade) shader_vel_static_fade else shader_vel_static;
            d.layout = velocityLayout(key.skinned, key.cut);
            d.color_count = 1;
            d.colors[0].pixel_format = key.color;
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.blend };
        },
        .velocity_sky => {
            if (shader_vel_sky.id == 0) shader_vel_sky = gx.programShader("velocity_sky", shd_velocity.velocitySkyShaderDesc);
            d.shader = shader_vel_sky;
            d.index_type = .NONE;
            d.layout.attrs[0] = .{ .format = .FLOAT2 };
            d.color_count = 1;
            d.colors[0].pixel_format = key.color;
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = false };
        },
        .ssr_gbuf => {
            if (shader_ssr_static.id == 0) shader_ssr_static = gx.programShader("ssr_gbuf_static", shd_ssr.ssrGbufStaticShaderDesc);
            d.shader = shader_ssr_static;
            d.layout = meshLayout(.{ .skinned = key.skinned, .full = true });
            d.color_count = 2;
            d.colors[0].pixel_format = .RGBA16F;
            d.colors[1].pixel_format = .RGBA16F;
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
        },
        .pbr => {
            d.shader = pbrShader(gx, key);
            d.layout = meshLayout(.{ .skinned = key.skinned, .full = true });
            d.color_count = 1;
            d.colors[0].pixel_format = key.color;
            if (key.blend) d.colors[0].blend = .{
                .enabled = true,
                .src_factor_rgb = .SRC_ALPHA,
                .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
                .src_factor_alpha = .ONE,
                .dst_factor_alpha = .ONE_MINUS_SRC_ALPHA,
            };
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.blend };
        },
    }
    const p = sg.makePipeline(d);
    pipes.append(alloc, .{ .key = key, .pipe = p }) catch @panic("oom");
    return p;
}

var sun_slot: ?u16 = null;
var spot_slot: ?u16 = null;
var point_slot: ?u16 = null;
/// True when the active graph has a `sky` stage: only then does an `Environment` light the meshes.
var sky_stage = false;
var volfog_stage = false;
var sdfgi_stage = false;
var sdfgi_logged = false;
var ssr_stage = false;
var velocity_stage = false;
/// What the stage voxelises and lights with this frame: the static meshes, and the lights of the world nearest the
/// camera (not culled to the view).
var gi_statics: std.ArrayList(sdfgi.Static) = .empty;
var gi_lights: std.ArrayList(lights_mod.Packed) = .empty;
var gi_gathered = false;
/// The materials of the opaque pass: the `ssr` stage draws the same meshes with the same parameters.
var opaque_material: u16 = pl.none_effect;
var transparent_material: u16 = pl.none_effect;
var color_slot_format: sg.PixelFormat = .RGBA16F;
var color_slot_samples: u8 = 1;
/// Samples of the depth image the running depth pass draws into.
var depth_pass_samples: u8 = 1;

pub fn beginPrepare() void {
    sun_slot = null;
    sun_tile = 2048;
    spot_slot = null;
    point_slot = null;
    sky_stage = false;
    volfog_stage = false;
    particles.beginPrepare();
    sdfgi_stage = false;
    ssr_stage = false;
    velocity_stage = false;
    opaque_material = pl.none_effect;
    transparent_material = pl.none_effect;
}

/// Builds the pipelines of one `scene3d` step when the graph is activated.
pub fn prepareStep(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, on: bool) void {
    if (gx.headless) return;
    ensureGpu();
    switch (ss.stage) {
        .sun_shadow => {
            sun_slot = ss.depth.?.slot;
            const fb = gx.fbSize();
            const size = plan.slots[sun_slot.?].size.pixels(fb.w, fb.h);
            sun_tile = @max(1, @as(u32, @intCast(size.w)) / 2);
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true, .fade = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true, .fade = true });
        },
        .spot_shadows => {
            spot_slot = ss.depth.?.slot;
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true, .fade = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true, .fade = true });
        },
        .point_shadows => {
            point_slot = ss.depth.?.slot;
            const fb = gx.fbSize();
            const size = plan.slots[point_slot.?].size.pixels(fb.w, fb.h);
            point_tile = shadow.pointTile(@intCast(size.w), @intCast(size.h));
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true, .fade = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
            _ = pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true, .fade = true });
        },
        .depth_prepass => {
            const n = gx.slotSamples(plan, ss.depth.?.slot);
            for ([_]bool{ false, true }) |skinned| {
                _ = pipeFor(gx, .{ .kind = .depth, .skinned = skinned, .cull = .back, .samples = n });
                _ = pipeFor(gx, .{ .kind = .depth, .skinned = skinned, .cull = .back, .samples = n, .fade = true });
            }
        },
        .velocity => {
            velocity_stage = on;
            const fmt = gfx.slotFormat(plan, ss.color.?.slot);
            for ([_]fxm.Cull{ .back, .none }) |c| for ([_]bool{ false, true }) |skinned| {
                _ = pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt });
                _ = pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .fade = true });
                _ = pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .cut = true });
                _ = pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .cut = true, .blend = true });
            };
            _ = pipeFor(gx, .{ .kind = .velocity_sky, .cull = .none, .color = fmt });
        },
        .volumetric_fog => {
            volfog_stage = on;
            volfog.prepare(gx);
        },
        .light_binning => {
            if (gpu.compute_pipe.id == 0) {
                const sh = gx.programShader("cluster_bin", shd_cluster.clusterBinShaderDesc);
                gpu.compute_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
            }
        },
        .sky => {
            sky_stage = true;
            ibl.ensureResources();
            volfog.ensureResources();
            _ = ibl.skyPipeline(gx, gfx.slotFormat(plan, ss.color.?.slot), gx.slotSamples(plan, ss.color.?.slot));
        },
        .ssr => {
            ssr_stage = on;
            ibl.ensureResources();
            volfog.ensureResources();
            ssr.prepare(gx);
            for ([_]bool{ false, true }) |skinned| for ([_]fxm.Cull{ .back, .none }) |c| {
                _ = pipeFor(gx, .{ .kind = .ssr_gbuf, .skinned = skinned, .cull = c });
            };
        },
        .ssil => {
            ssil.prepare(gx);
        },
        .glow => glow.prepare(gx),
        .dof => dof.prepare(gx),
        .exposure => exposure.prepare(gx),
        .particles => particles.prepare(gx, plan, ss),
        .sdfgi => {
            if (on and gx.sdfgiUnsupported() != null) {
                if (!sdfgi_logged) log.warn("gfx: {s}: scenes render without it\n", .{gx.sdfgiUnsupported().?});
                sdfgi_logged = true;
            } else {
                sdfgi_stage = on;
                ibl.ensureResources();
                sdfgi.prepare(gx);
            }
        },
        .opaque_pass, .transparent_pass => {
            if (ss.stage == .opaque_pass) {
                opaque_material = ss.material;
            } else {
                transparent_material = ss.material;
            }
            ibl.ensureResources();
            volfog.ensureResources();
            sdfgi.ensureResources();
            const fmt = gfx.slotFormat(plan, ss.color.?.slot);
            color_slot_format = fmt;
            color_slot_samples = gx.slotSamples(plan, ss.color.?.slot);
            const blend = ss.stage == .transparent_pass;
            if (ss.material != pl.none_effect) {
                const ed = gx.effectDesc(ss.material);
                for ([_]bool{ false, true }) |skinned| for ([_]fxm.Cull{ ed.cull, .none }) |c| {
                    _ = pipeFor(gx, .{ .kind = .pbr, .effect = ss.material, .skinned = skinned, .cull = c, .blend = blend, .color = fmt, .samples = color_slot_samples, .limiter = settings.roughness_limiter });
                };
            }
        },
    }
}

// ------------------------------------------------------------------------------ per frame upload

pub fn uploadFrame(gx: *gfx.Gfx) void {
    if (!frame.ready or gx.headless) return;
    const loaded = frame.assets orelse return;
    frame.models = loaded.models.slots.items;
    ensureGpu();
    const z = prof.zone("render3d.upload");
    defer z.end();
    volfog.beginView(view_set);
    ssil.beginView(view_set);
    sdfgi.beginView(view_set);
    ibl.sync(gx, loaded, if (sky_stage) (if (frame.env) |*e| e else null) else null);
    if (inst_rows.items.len > 0) {
        const bytes = inst_rows.items.len * 48;
        sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = inst_rows.items.ptr, .size = bytes } }, .dst = .{ .buffer = gpu.inst_buf[view_set] }, .size = bytes });
    }
    uploadPalettes();
    runMorph(gx);
    runSkin(gx);
    if (frame.taa_on and prev_inst_rows.items.len > 0) {
        if (gpu.prev_buf[view_set].id == 0) gpu.prev_buf[view_set] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_instances * 48 });
        const bytes = prev_inst_rows.items.len * 48;
        sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = prev_inst_rows.items.ptr, .size = bytes } }, .dst = .{ .buffer = gpu.prev_buf[view_set] }, .size = bytes });
    }
    // Lights: always the whole first row, so stale lights never show; the decals' rows follow when there are decals.
    const texels = &gpu.light_texels;
    const decal_rows: usize = if (frame.n_decals == 0) 0 else (frame.n_decals + decal.decals_per_row - 1) / decal.decals_per_row;
    const rows = 1 + decal_rows;
    @memset(std.mem.sliceAsBytes(texels[0 .. rows * light_tex_w]), 0);
    for (frame.light_data[0..frame.n_lights], 0..) |l, i| {
        texels[i * 4] = l.pos_range;
        texels[i * 4 + 1] = l.color_kind;
        texels[i * 4 + 2] = l.dir_cos_outer;
        texels[i * 4 + 3] = l.cos_inner_shadow;
    }
    for (frame.decals[0..frame.n_decals], 0..) |d, i| {
        const at = (1 + i / decal.decals_per_row) * light_tex_w + (i % decal.decals_per_row) * decal.texels_per_decal;
        @memcpy(std.mem.sliceAsBytes(texels[at..][0..decal.texels_per_decal]), std.mem.asBytes(&d));
    }
    loaded.decals.sync();
    sg.writeImageTransient(.{
        .src = .{ .data = .{ .ptr = texels, .size = rows * light_tex_w * 16 }, .bytes_per_row = light_tex_w * 16 },
        .dst = .{ .image = gpu.light_img[view_set] },
        .size = .{ .width = light_tex_w, .height = @intCast(rows), .num_slices = 1 },
    });
}

// ------------------------------------------------------------------------------ running passes

fn applyViewportTile(gx: *gfx.Gfx, x: i32, y: i32, w: i32, h: i32) void {
    sg.applyViewport(x, y, w, h, gx.origin_top_left);
    sg.applyScissorRect(x, y, w, h, gx.origin_top_left);
}

fn drawDepthList(o: struct { gfx: *gfx.Gfx, list: *const DrawList, vp: Mat4, cull: fxm.Cull, shadow_pass: bool = true }) void {
    var cur_key: ?PipeKey = null;
    var vsf: shd_depth.SysVsFrame = undefined;
    vsf.view_proj = o.vp.m;
    for (o.list.batches.items) |b| {
        const it = &o.list.items.items[b.item];
        const a = frame.models[it.asset].?;
        const mesh = &a.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const fading = it.fade < 1;
        const key = PipeKey{ .kind = .depth, .skinned = it.skinned, .cull = o.cull, .shadow = o.shadow_pass, .fade = fading };
        if (cur_key == null or !std.meta.eql(cur_key.?, key)) {
            sg.applyPipeline(pipeFor(o.gfx, key));
            sg.applyUniforms(shd_depth.UB_sys_vs_frame, sg.asRange(&vsf));
            cur_key = key;
        }
        if (fading) applyDepthFade(it.fade);
        var bind = sg.Bindings{};
        bindVb(&bind, mesh.vb, it);
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        sg.applyBindings(bind);
        const rg = prim.range(it.lod);
        sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
        stats.draws += 1;
    }
}

fn depthAction(du: pl.AttachUse) sg.PassAction {
    var pa = sg.PassAction{};
    // Depth is kept after the pass (sokol's default throws it away): the shadow maps are sampled and
    // the prepass depth is tested against by the next pass.
    pa.depth = if (du.clear) |cv|
        .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = cv[0] }
    else
        .{ .load_action = .LOAD, .store_action = .STORE };
    return pa;
}

fn fieldDefault(ed: *const fxm.EffectDesc, name: []const u8) [4]f32 {
    for (ed.blocks) |b| for (b.fields) |f| if (std.mem.eql(u8, f.name, name)) return f.default;
    return .{ 1, 1, 1, 1 };
}

/// The parameters of the draw's effect times the factors of the primitive's material, or, for a draw
/// without a material of its own (`bare`), times the primitive's bare look.
fn materialBlock(o: struct { ed: *const fxm.EffectDesc, prim: assets.Prim, bare: bool }) shd_pbr.FsMaterial {
    var out = std.mem.zeroes(shd_pbr.FsMaterial);
    const base_color = if (o.bare) o.prim.bare.base_color else o.prim.base_color;
    const bc = fieldDefault(o.ed, "base_color");
    out.base_color = .{ base_color[0] * bc[0], base_color[1] * bc[1], base_color[2] * bc[2], base_color[3] * bc[3] };
    const em = fieldDefault(o.ed, "emissive");
    out.emissive = .{ o.prim.emissive[0] + em[0], o.prim.emissive[1] + em[1], o.prim.emissive[2] + em[2] };
    out.emissive_strength = fieldDefault(o.ed, "emissive_strength")[0];
    out.metallic = (if (o.bare) o.prim.bare.metallic else o.prim.metallic) * fieldDefault(o.ed, "metallic")[0];
    out.roughness = (if (o.bare) o.prim.bare.roughness else o.prim.roughness) * fieldDefault(o.ed, "roughness")[0];
    out.normal_scale = o.prim.normal_scale * fieldDefault(o.ed, "normal_scale")[0];
    out.occlusion = fieldDefault(o.ed, "occlusion")[0];
    return out;
}

/// The fog of the scene's `Environment` as the shaders take it, or null for none. The sun tint and
/// scatter are 0 without a directional light.
fn fogOf() ?ibl.Fog {
    const e = frame.env orelse return null;
    if (!e.enabled or !e.fog or e.fog_density <= 0) return null;
    const col = envm.fogColor(&e, if (ibl.active) ibl.sh else null);
    var out = ibl.Fog{
        .a = .{ e.fog_density, e.fog_start, e.fog_height, e.fog_height_falloff },
        .b = .{ col[0], col[1], col[2], e.fog_sun_scatter },
        .c = .{ 0, 1, 0, 0 },
        .d = .{ 0, 0, 0, e.fog_sky_affect },
    };
    if (frame.sun) |s| {
        const top = @max(s.color[0], @max(s.color[1], @max(s.color[2], 1e-4)));
        out.c = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
        out.d = .{ s.color[0] / top, s.color[1] / top, s.color[2] / top, e.fog_sky_affect };
    }
    return out;
}

/// tan of the half field of view in x and y, near and far of the camera of the frame, for passes that
/// rebuild view space positions from depth (`sys_camera`). Zeros for an orthographic or missing camera.
pub fn cameraParams() [4]f32 {
    if (!frame.ready or frame.view.ortho) return .{ 0, 0, 0, 0 };
    return .{ 1.0 / frame.proj.m[0], 1.0 / frame.proj.m[5], frame.view.near, frame.view.far };
}

/// The tonemap of the scene's `Environment` for a pass's `sys_tonemap`: the curve number and the white point, zeros
/// (the default curve) without an environment.
pub fn tonemapParams() [4]f32 {
    const e = frame.env orelse return .{ 0, 0, 0, 0 };
    if (!frame.ready or !e.enabled) return .{ 0, 0, 0, 0 };
    return .{ @floatFromInt(@backingInt(e.tonemap)), e.tonemap_white, 0, 0 };
}

pub fn debugMode() f32 {
    return @floatFromInt(@backingInt(settings.debug));
}

/// The colour a pass clears its target to: white while the occlusion view draws, so the picture holds
/// nothing but the occlusion (1 where there is no mesh).
fn clearColor(cc: [4]f32) [4]f32 {
    return if (settings.debug == .ao) .{ 1, 1, 1, 1 } else cc;
}

/// The slot of the ambient occlusion map a mesh pass reads: an `r8` target among its reads.
fn aoSlotOf(plan: *const pl.Plan, ss: pl.Scene3DStep) ?u16 {
    for (ss.reads[0..ss.n_reads]) |r| {
        if (gfx.slotFormat(plan, r) == .R8) return r;
    }
    return null;
}

/// The slot of the indirect light a mesh pass reads: an `rgba16f` target among its reads.
fn ssilSlotOf(plan: *const pl.Plan, ss: pl.Scene3DStep) ?u16 {
    for (ss.reads[0..ss.n_reads]) |r| {
        if (gfx.slotFormat(plan, r) == .RGBA16F) return r;
    }
    return null;
}

fn frameBlock(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, color_size: m.Size) shd_pbr.SysFsFrame {
    var f = std.mem.zeroes(shd_pbr.SysFsFrame);
    const v = frame.view;
    f.cam_pos = .{ v.pos.x, v.pos.y, v.pos.z, if (gx.origin_top_left) 1 else 0 };
    f.viewport = .{ @floatFromInt(color_size.w), @floatFromInt(color_size.h), 1.0 / @as(f32, @floatFromInt(color_size.w)), 1.0 / @as(f32, @floatFromInt(color_size.h)) };
    const vm = frame.view_m.m;
    f.view_z = .{ vm[2], vm[6], vm[10], vm[14] };
    f.cluster = .{ v.near, v.far, @log(v.far / v.near), @floatFromInt(frame.n_lights) };
    f.decal_a = .{ @floatFromInt(frame.n_decals), decal.texels_per_decal, decal.decals_per_row, 0 };
    f.shadow_a = .{ if (frame.taa_on) @floatFromInt(taa.frame_no % 16 + 1) else 0, if (frame.sun) |s| s.size else 0, 0, 0 };
    const amb_sky = ambient_sky.toLinear();
    const amb_ground = ambient_ground.toLinear();
    f.ambient_sky = .{ amb_sky.r, amb_sky.g, amb_sky.b, 1 };
    f.ambient_ground = .{ amb_ground.r, amb_ground.g, amb_ground.b, 1 };
    if (ibl.active) if (frame.env) |e| {
        const mode: f32 = switch (e.ambient) {
            .sky => 1,
            .color => 2,
            .off => 3,
        };
        f.env_mode = .{ mode, if (e.reflections) e.energy * e.reflection_energy else 0, @floatFromInt(ibl.levels - 1), 0 };
        const k = e.energy * e.ambient_energy;
        f.env_color = .{ e.ambient_color.r * e.ambient_energy, e.ambient_color.g * e.ambient_energy, e.ambient_color.b * e.ambient_energy, 0 };
        for (0..9) |i| f.env_sh[i] = .{ ibl.sh[i][0] * k, ibl.sh[i][1] * k, ibl.sh[i][2] * k, 0 };
    };
    if (fogOf()) |fg| {
        f.fog_a = fg.a;
        f.fog_b = fg.b;
        f.fog_c = fg.c;
        f.fog_d = fg.d;
    }
    if (aoSlotOf(plan, ss) != null) f.ao_params = .{ 1, 0, 0, 0 };
    if (ssilSlotOf(plan, ss) != null) if (ssil.intensity(view_set)) |k| {
        f.ssil_params = .{ 1, k, 0, 0 };
    };
    if (volfog.lookup(view_set)) |l| {
        f.vf_a = l.a;
        f.vf_b = l.b;
        f.vf_c = l.c;
    }
    if (sdfgi.lookup(view_set)) |l| {
        f.gi_a = l.a;
        f.gi_b = l.b;
        f.gi_c = l.c;
        f.gi_d = l.d;
        f.gi_e = l.e;
        f.gi_f = l.f;
        f.gi_g = l.g;
        for (0..sdfgi.max_cascades) |i| f.gi_cas[i] = l.cas[i];
        // Reflections from the probes take over where the screen space ones give out.
        const cut: f32 = if (frame.env) |e| (if (ssr_stage) std.math.clamp(e.ssr_roughness_cutoff, 0.05, 1) else 0.65) else 0.65;
        f.gi_b[2] = cut * 0.7;
        f.gi_b[3] = cut;
    }
    if (settings.roughness_limiter) f.rough_limit = .{ 1, std.math.clamp(settings.roughness_limiter_amount, 0, 4), std.math.clamp(settings.roughness_limiter_limit, 0, 1), 0 };
    f.sun_dir = .{ 0, 1, 0, 0 };
    f.sun_params = .{ 0.0005, 1.5, 4096, @floatFromInt(@backingInt(settings.debug)) };
    if (frame.sun) |s| {
        f.sun_dir = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
        const have_map = sun_slot != null and blk: {
            for (ss.reads[0..ss.n_reads]) |r| if (r == sun_slot.?) break :blk true;
            break :blk false;
        };
        f.sun_color = .{ s.color[0], s.color[1], s.color[2], if (have_map) @floatFromInt(s.cascades) else 0 };
        for (0..max_cascades) |i| f.cascade_vp[i] = s.vp[i].m;
        f.cascade_far = s.far;
        f.cascade_texel = s.texel;
        f.sun_params[0] = s.depth_bias;
        f.sun_params[1] = s.normal_bias;
        if (sun_slot) |sl| {
            const sz = gx.slotSize(sl);
            f.sun_params[2] = @floatFromInt(sz.w);
        }
    }
    for (0..lights_mod.max_spot_shadows) |i| f.spot_vp[i] = frame.spot_vp[i].m;
    f.spot_bias = frame.spot_bias;
    for (0..lights_mod.max_spot_shadows) |i| f.spot_nf[i] = frame.spot_nf[i];
    f.spot_params = .{ 2048, 0, 0, 0 };
    if (spot_slot) |sl| f.spot_params[0] = @floatFromInt(gx.slotSize(sl).w);
    if (point_slot) |sl| {
        const have_map = for (ss.reads[0..ss.n_reads]) |r| {
            if (r == sl) break true;
        } else false;
        const sz = gx.slotSize(sl);
        if (have_map) f.point_params = .{ @floatFromInt(point_tile), @floatFromInt(sz.w), @floatFromInt(sz.h), shadow.pointTanHalf(point_tile) };
    }
    return f;
}

fn runDepthPass(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, stage: @TypeOf(ss.stage)) void {
    const du = ss.depth.?;
    var at = sg.Attachments{};
    at.depth_stencil = gx.slotAttachment(du.slot);
    const size = gx.slotSize(du.slot);
    depth_pass_samples = gx.slotSamples(plan, du.slot);
    sg.beginPass(.{ .action = depthAction(du), .attachments = at });
    switch (stage) {
        .depth_prepass => {
            sg.applyViewport(0, 0, size.w, size.h, gx.origin_top_left);
            const start = stats.draws;
            // Masked and blended primitives are left out: they need the pixel shader.
            drawOpaqueDepth(gx, &camera_opaque, frame.vp);
            drawOpaqueDepth(gx, &context_opaque, frame.vp);
            _ = start;
        },
        .sun_shadow => {
            if (frame.sun) |s| for (0..s.cascades) |i| {
                const r = shadow.atlasRect(@intCast(i), @intCast(size.w));
                applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                const before = stats.draws;
                drawDepthList(.{ .gfx = gx, .list = &sun_lists[i], .vp = s.vp[i], .cull = .none });
                stats.shadow_draws += stats.draws - before;
            };
        },
        .spot_shadows => {
            for (0..frame.n_spot_shadows) |i| {
                const r = shadow.atlasRect(@intCast(i), @intCast(size.w));
                applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                const before = stats.draws;
                drawDepthList(.{ .gfx = gx, .list = &spot_lists[i], .vp = frame.spot_vp[i], .cull = .none });
                stats.shadow_draws += stats.draws - before;
            }
        },
        .point_shadows => {
            const z = prof.zone("render3d.point_shadows");
            defer z.end();
            for (0..frame.n_point_shadows) |s| for (0..shadow.faces_per_light) |f| {
                const list = &point_lists[s * shadow.faces_per_light + f];
                if (list.batches.items.len == 0) continue;
                const r = shadow.pointRect(@intCast(s), @intCast(f), point_tile);
                applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                const before = stats.draws;
                drawDepthList(.{ .gfx = gx, .list = list, .vp = frame.point_vp[s][f], .cull = .none });
                stats.point_draws += stats.draws - before;
            };
        },
        else => unreachable,
    }
    sg.endPass();
}

fn applyDepthFade(fade: f32) void {
    const fb = shd_depth.SysFsFade{ .fade = .{ fade, 0, 0, 0 } };
    sg.applyUniforms(shd_depth.UB_sys_fs_fade, sg.asRange(&fb));
}

/// The prepass skips masked primitives (they discard in the pixel shader).
fn drawOpaqueDepth(gx: *gfx.Gfx, list: *const DrawList, vp: Mat4) void {
    var cur_key: ?PipeKey = null;
    var vsf: shd_depth.SysVsFrame = undefined;
    vsf.view_proj = vp.m;
    for (list.batches.items) |b| {
        const it = &list.items.items[b.item];
        const a = frame.models[it.asset].?;
        const mesh = &a.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        if (prim.alpha_cutoff >= 0) continue;
        const fading = it.fade < 1;
        const key = PipeKey{ .kind = .depth, .skinned = it.skinned, .cull = .back, .samples = depth_pass_samples, .fade = fading };
        if (cur_key == null or !std.meta.eql(cur_key.?, key)) {
            sg.applyPipeline(pipeFor(gx, key));
            sg.applyUniforms(shd_depth.UB_sys_vs_frame, sg.asRange(&vsf));
            cur_key = key;
        }
        if (fading) applyDepthFade(it.fade);
        var bind = sg.Bindings{};
        bindVb(&bind, mesh.vb, it);
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        sg.applyBindings(bind);
        const rg = prim.range(it.lod);
        sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
        stats.draws += 1;
    }
}

fn runBinning() void {
    sg.beginPass(.{ .compute = true });
    sg.applyPipeline(gpu.compute_pipe);
    var bind = sg.Bindings{};
    bind.views[shd_cluster.VIEW_light_tex] = gpu.light_view[view_set];
    bind.views[shd_cluster.VIEW_out_list] = gpu.gpu_list_store;
    bind.samplers[shd_cluster.SMP_fetch_smp] = gpu.smp_fetch;
    sg.applyBindings(bind);
    var p = std.mem.zeroes(shd_cluster.CsParams);
    p.view = frame.view_m.m;
    p.proj = .{ cluster_view.half_x, cluster_view.half_y, if (cluster_view.ortho) 1 else 0, @floatFromInt(frame.n_lights) };
    p.zp = .{ cluster_view.near, cluster_view.far, cluster_view.far / cluster_view.near, 0 };
    p.dec = .{ @floatFromInt(frame.n_decals), decal.texels_per_decal, decal.decals_per_row, 0 };
    sg.applyUniforms(shd_cluster.UB_cs_params, sg.asRange(&p));
    sg.dispatch((cluster.clusters + 63) / 64, 1, 1);
    sg.endPass();
}

/// Bytes of the images SDFGI keeps for the view of the last frame, for reports.
pub fn sdfgiMemoryBytes() usize {
    return sdfgi.memoryBytes(view_set);
}

fn runSdfgi(gx: *gfx.Gfx) void {
    if (!sdfgi_stage or !gi_gathered) return;
    const e = frame.env orelse return;
    if (!e.enabled or !ibl.active or frame.view.ortho) return;
    var sky = sdfgi.Sky{
        .scale = e.energy * e.ambient_energy,
        .top_mip = @floatFromInt(ibl.levels - 1),
        .view = ibl.mapView(),
        .sampler = ibl.mapSampler(),
        .color = .{ e.ambient_color.r * e.ambient_energy, e.ambient_color.g * e.ambient_energy, e.ambient_color.b * e.ambient_energy },
    };
    sky.mode = switch (e.ambient) {
        .sky => 1,
        .color => 2,
        .off => 3,
    };
    _ = (sdfgi.Run{
        .gfx = gx,
        .set = view_set,
        .env = &e,
        .cam_pos = frame.view.pos,
        .statics = gi_statics.items,
        .models = frame.models,
        .lights = gi_lights.items,
        .sun_dir = if (frame.sun) |s| s.to_sun else null,
        .sun_color = if (frame.sun) |s| s.color else .{ 0, 0, 0 },
        .sky = sky,
        .look = giLook,
        .cuts = if (game_world) |gw| cam3d.brain(gw).cuts else 0,
        .epoch = reset_epoch,
    }).run();
}

fn runVolfog(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
    _ = plan;
    if (!volfog_stage) return;
    const e = frame.env orelse return;
    if (e.volumetric_fog_density <= 0 and frame.n_fog_volumes == 0) return;
    var p = std.mem.zeroes(volfog.VfParams);
    p.cam_pos = .{ frame.view.pos.x, frame.view.pos.y, frame.view.pos.z, 0 };
    p.cluster = .{ cluster_view.near, cluster_view.far, @log(cluster_view.far / cluster_view.near), @floatFromInt(frame.n_lights) };
    var sun_view = gpu.dummy_depth_view;
    var spot_view = gpu.dummy_depth_view;
    var point_view = gpu.dummy_depth_view;
    for (ss.reads[0..ss.n_reads]) |r| {
        if (sun_slot != null and r == sun_slot.?) sun_view = gx.slotTexture(r);
        if (spot_slot != null and r == spot_slot.?) spot_view = gx.slotTexture(r);
        if (point_slot != null and r == point_slot.?) {
            point_view = gx.slotTexture(r);
            const sz = gx.slotSize(r);
            p.point_params = .{ @floatFromInt(point_tile), @floatFromInt(sz.w), @floatFromInt(sz.h), shadow.pointTanHalf(point_tile) };
        }
    }
    p.sun_dir = .{ 0, 1, 0, 0 };
    if (frame.sun) |s| {
        p.sun_dir = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
        const have_map = sun_view.id != gpu.dummy_depth_view.id;
        p.sun_color = .{ s.color[0] * s.fog_energy, s.color[1] * s.fog_energy, s.color[2] * s.fog_energy, if (have_map) @floatFromInt(s.cascades) else 0 };
        for (0..max_cascades) |i| p.cascade_vp[i] = s.vp[i].m;
        p.cascade_far = s.far;
        p.cascade_texel = s.texel;
        p.sun_params = .{ s.depth_bias, s.size, if (sun_slot) |sl| @floatFromInt(gx.slotSize(sl).w) else 4096, 0 };
    }
    for (0..lights_mod.max_spot_shadows) |i| p.spot_vp[i] = frame.spot_vp[i].m;
    p.spot_bias = frame.spot_bias;
    for (0..lights_mod.max_spot_shadows) |i| p.spot_nf[i] = frame.spot_nf[i];
    p.spot_params = .{ if (spot_slot) |sl| @floatFromInt(gx.slotSize(sl).w) else 2048, 0, 0, 0 };
    if (e.volumetric_fog_ambient_inject > 0) {
        const k = e.volumetric_fog_ambient_inject;
        var amb = [3]f32{ 0, 0, 0 };
        if (!ibl.active) {
            const sky_lin = ambient_sky.toLinear();
            const ground_lin = ambient_ground.toLinear();
            amb = .{
                (sky_lin.r + ground_lin.r) * 0.5,
                (sky_lin.g + ground_lin.g) * 0.5,
                (sky_lin.b + ground_lin.b) * 0.5,
            };
        } else switch (e.ambient) {
            .sky => for (0..3) |c| {
                amb[c] = ibl.sh[0][c] * 0.282095 * e.energy * e.ambient_energy;
            },
            .color => amb = .{ e.ambient_color.r * e.ambient_energy, e.ambient_color.g * e.ambient_energy, e.ambient_color.b * e.ambient_energy },
            .off => {},
        }
        p.ambient = .{ amb[0] * k, amb[1] * k, amb[2] * k, 0 };
    }
    const cuts: u32 = if (game_world) |gw| cam3d.brain(gw).cuts else 0;
    _ = (volfog.Run{
        .set = view_set,
        .env = &e,
        .view = frame.view,
        .view_m = frame.view_m,
        .tan = .{ 1.0 / frame.proj.m[0], 1.0 / frame.proj.m[5] },
        .grid = settings.volfog_grid,
        .cuts = cuts,
        .epoch = reset_epoch,
        .params = &p,
        .bindings = .{
            .light = gpu.light_view[view_set],
            .clusters = gpu.gpu_list_tex,
            .sun_shadow = sun_view,
            .spot_shadow = spot_view,
            .point_shadow = point_view,
            .fetch = gpu.smp_fetch,
            .shadow = gpu.smp_shadow,
        },
        .volumes = frame.fog_volumes[0..frame.n_fog_volumes],
    }).run();
}

fn runMeshPass(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, lists: [2]*const DrawList, color_size: m.Size) void {
    const cu = ss.color.?;
    const du = ss.depth.?;
    const samples = gx.slotSamples(plan, cu.slot);
    var pa = sg.PassAction{};
    pa.colors[0] = if (cu.clear) |cc0| blk: {
        const cc = clearColor(cc0);
        break :blk .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } };
    } else .{ .load_action = .LOAD };
    pa.depth = depthAction(du).depth;
    var at = sg.Attachments{};
    at.colors[0] = gx.slotAttachment(cu.slot);
    if (samples > 1 and cu.resolve) {
        at.resolves[0] = gx.slotResolve(cu.slot);
        pa.colors[0].store_action = .DONTCARE;
    }
    at.depth_stencil = gx.slotAttachment(du.slot);
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, color_size.w, color_size.h, gx.origin_top_left);
    const blend = ss.stage == .transparent_pass;

    const fsf = frameBlock(gx, plan, ss, color_size);
    const ao_slot = aoSlotOf(plan, ss);
    const ssil_slot = ssilSlotOf(plan, ss);
    const vf_lookup = volfog.lookup(view_set);
    const gi_lookup = sdfgi.lookup(view_set);
    var cur_pipe: u32 = 0;
    var cur_key: ?PipeKey = null;
    for (lists, 0..) |list, li| for (list.batches.items) |b| {
        // The second list is the context: the same shaders, dimmed.
        const dim: f32 = if (li == 1) context_dim else 0;
        const it = &list.items.items[b.item];
        const a = frame.models[it.asset].?;
        const mesh = &a.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const effect: u16 = if (it.effect != no_effect) it.effect else ss.material;
        if (effect == pl.none_effect) continue;
        const ed = gx.effectDesc(effect);
        const cull: fxm.Cull = if (prim.double_sided) .none else ed.cull;
        const key = PipeKey{ .kind = .pbr, .effect = effect, .skinned = it.skinned, .cull = cull, .blend = blend, .color = color_slot_format, .samples = samples, .limiter = settings.roughness_limiter };
        if (cur_key == null or !std.meta.eql(cur_key.?, key)) {
            const p = pipeFor(gx, key);
            sg.applyPipeline(p);
            cur_key = key;
            cur_pipe += 1;
            var vsf: shd_pbr.SysVsFrame = undefined;
            vsf.view_proj = frame.vp.m;
            sg.applyUniforms(shd_pbr.UB_sys_vs_frame, sg.asRange(&vsf));
            sg.applyUniforms(shd_pbr.UB_sys_fs_frame, sg.asRange(&fsf));
        }
        var bind = sg.Bindings{};
        bindVb(&bind, mesh.vb, it);
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        bind.views[shd_pbr.VIEW_base_tex] = prim.views[0];
        bind.views[shd_pbr.VIEW_normal_tex] = prim.views[1];
        bind.views[shd_pbr.VIEW_orm_tex] = prim.views[2];
        bind.views[shd_pbr.VIEW_emissive_tex] = if (it.effect == no_effect) prim.bare.emissive_view else prim.views[3];
        for (ed.textures) |ts| if (ts.fixed.len > 0) {
            bind.views[ts.view] = frame.assets.?.models.fileTexture(ts.fixed, ts.view == shd_pbr.VIEW_base_tex or ts.view == shd_pbr.VIEW_emissive_tex);
        };
        bind.views[shd_pbr.VIEW_sys_light_tex] = gpu.light_view[view_set];
        bind.views[shd_pbr.VIEW_sys_cl_tex] = gpu.gpu_list_tex;
        bind.views[shd_pbr.VIEW_sys_decal_tex] = decal.view();
        bind.samplers[shd_pbr.SMP_sys_decal_smp] = decal.sampler();
        bind.views[shd_pbr.VIEW_sys_sun_shadow] = gpu.dummy_depth_view;
        bind.views[shd_pbr.VIEW_sys_spot_shadow] = gpu.dummy_depth_view;
        bind.views[shd_pbr.VIEW_sys_point_shadow] = gpu.dummy_depth_view;
        for (ss.reads[0..ss.n_reads]) |r| {
            if (sun_slot != null and r == sun_slot.?) bind.views[shd_pbr.VIEW_sys_sun_shadow] = gx.slotTexture(r);
            if (spot_slot != null and r == spot_slot.?) bind.views[shd_pbr.VIEW_sys_spot_shadow] = gx.slotTexture(r);
            if (point_slot != null and r == point_slot.?) bind.views[shd_pbr.VIEW_sys_point_shadow] = gx.slotTexture(r);
        }
        bind.views[shd_pbr.VIEW_sys_ao_tex] = if (ao_slot) |sl| gx.slotTexture(sl) else ibl.dummyView();
        bind.views[shd_pbr.VIEW_sys_vf_tex] = if (vf_lookup) |l| l.view else volfog.dummyView();
        bind.views[shd_pbr.VIEW_sys_gi_tex] = if (gi_lookup) |l| l.view else sdfgi.dummyView();
        bind.views[shd_pbr.VIEW_sys_ssil_tex] = if (ssil_slot) |sl| gx.slotTexture(sl) else ibl.dummyView();
        bind.views[shd_pbr.VIEW_sys_env_tex] = ibl.mapView();
        bind.views[shd_pbr.VIEW_sys_brdf_tex] = ibl.lutView();
        bind.samplers[shd_pbr.SMP_sys_env_smp] = ibl.mapSampler();
        bind.samplers[shd_pbr.SMP_sys_lut_smp] = ibl.lutSampler();
        bind.samplers[shd_pbr.SMP_sys_vf_smp] = volfog.lookupSampler();
        bind.samplers[shd_pbr.SMP_smp] = gpu.smp_material;
        bind.samplers[shd_pbr.SMP_sys_fetch_smp] = gpu.smp_fetch;
        bind.samplers[shd_pbr.SMP_sys_shadow_smp] = gpu.smp_shadow;
        sg.applyBindings(bind);
        const mb = materialBlock(.{ .ed = ed, .prim = prim, .bare = it.effect == no_effect });
        sg.applyUniforms(shd_pbr.UB_fs_material, sg.asRange(&mb));
        var draw_block = std.mem.zeroes(shd_pbr.SysFsDraw);
        draw_block.draw = .{ prim.alpha_cutoff, dim, if (it.gi_off) 0 else 1, if (it.fade < 1) it.fade else 0 };
        draw_block.draw_b = .{ @floatFromInt(it.layers & 0xfffff), 0, 0, 0 };
        sg.applyUniforms(shd_pbr.UB_sys_fs_draw, sg.asRange(&draw_block));
        const rg = prim.range(it.lod);
        sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
        stats.draws += 1;
        stats.instances += b.count;
    };
    sg.endPass();
}

fn rotationOnly(view_m: Mat4) Mat4 {
    var r = view_m;
    r.m[12] = 0;
    r.m[13] = 0;
    r.m[14] = 0;
    return r;
}

const blend_velocity_alpha: f32 = 0.5;

const VelocityKind = enum { opaque_, masked, blended };

fn drawVelocity(o: struct { gfx: *gfx.Gfx, list: *const DrawList, fmt: sg.PixelFormat, vsf: *const shd_velocity.SysVsFrame, prev: bool, kind: VelocityKind }) void {
    var cur_key: ?PipeKey = null;
    for (o.list.batches.items) |b| {
        const it = &o.list.items.items[b.item];
        const mesh = &frame.models[it.asset].?.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const this: VelocityKind = if (prim.blend) .blended else if (prim.alpha_cutoff >= 0) .masked else .opaque_;
        if (this != o.kind) continue;
        const cut = o.kind != .opaque_;
        const key = PipeKey{ .kind = .velocity, .skinned = it.skinned, .cull = if (prim.double_sided) .none else .back, .color = o.fmt, .fade = !cut and it.fade < 1, .cut = cut, .blend = o.kind == .blended };
        if (cur_key == null or !std.meta.eql(cur_key.?, key)) {
            sg.applyPipeline(pipeFor(o.gfx, key));
            sg.applyUniforms(shd_velocity.UB_sys_vs_frame, sg.asRange(o.vsf));
            cur_key = key;
        }
        if (key.fade) {
            const fb = shd_velocity.SysFsFade{ .fade = .{ it.fade, 0, 0, 0 } };
            sg.applyUniforms(shd_velocity.UB_sys_fs_fade, sg.asRange(&fb));
        }
        var bind = sg.Bindings{};
        bindVb(&bind, mesh.vb, it);
        bindPrevVb(&bind, mesh.vb, it);
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.vertex_buffers[3] = if (o.prev) gpu.prev_buf[view_set] else gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[3] = @intCast((if (o.prev) b.first_prev else b.first_inst) * 48);
        bind.index_buffer = mesh.ib;
        if (cut) {
            const effect: u16 = if (it.effect != no_effect) it.effect else if (o.kind == .blended) transparent_material else opaque_material;
            if (effect == pl.none_effect) continue;
            const alpha = materialBlock(.{ .ed = o.gfx.effectDesc(effect), .prim = prim, .bare = it.effect == no_effect }).base_color[3];
            const fc = shd_velocity.SysFsCut{ .cut = .{ if (o.kind == .blended) blend_velocity_alpha else prim.alpha_cutoff, if (it.fade < 1) it.fade else 1, alpha, 0 } };
            sg.applyUniforms(shd_velocity.UB_sys_fs_cut, sg.asRange(&fc));
            bind.views[shd_velocity.VIEW_base_tex] = prim.views[0];
            bind.samplers[shd_velocity.SMP_smp] = gpu.smp_material;
        }
        sg.applyBindings(bind);
        const rg = prim.range(it.lod);
        sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
    }
}

/// The velocity stage: the opaque meshes of the camera, then the sky's motion where no mesh is. Without
/// temporal antialiasing the frame has no previous state and the motion is zero; the pass still fills its
/// depth, which other passes of the graph may read.
fn runVelocityPass(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
    const cu = ss.color.?;
    const du = ss.depth.?;
    const size = gx.slotSize(cu.slot);
    const fmt = gfx.slotFormat(plan, cu.slot);
    var pa = sg.PassAction{};
    pa.colors[0] = if (cu.clear) |cc|
        .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } }
    else
        .{ .load_action = .LOAD };
    pa.depth = depthAction(du).depth;
    var at = sg.Attachments{};
    at.colors[0] = gx.slotAttachment(cu.slot);
    at.depth_stencil = gx.slotAttachment(du.slot);
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, size.w, size.h, gx.origin_top_left);

    var vsf: shd_velocity.SysVsFrame = undefined;
    vsf.view_proj = frame.vp.m;
    vsf.cur_vp = if (frame.taa_on) taa.vp.m else frame.vp.m;
    vsf.prev_vp = if (frame.taa_on) taa.prev_vp.m else frame.vp.m;
    drawVelocity(.{ .gfx = gx, .list = &camera_opaque, .fmt = fmt, .vsf = &vsf, .prev = frame.taa_on, .kind = .opaque_ });
    drawVelocity(.{ .gfx = gx, .list = &camera_opaque, .fmt = fmt, .vsf = &vsf, .prev = frame.taa_on, .kind = .masked });
    if (frame.taa_on) {
        drawVelocity(.{ .gfx = gx, .list = &context_opaque, .fmt = fmt, .vsf = &vsf, .prev = false, .kind = .opaque_ });
        drawVelocity(.{ .gfx = gx, .list = &context_opaque, .fmt = fmt, .vsf = &vsf, .prev = false, .kind = .masked });
    }

    sg.applyPipeline(pipeFor(gx, .{ .kind = .velocity_sky, .cull = .none, .color = fmt }));
    var sm = std.mem.zeroes(shd_velocity.SkyMotion);
    if (!frame.taa_on or taa.ortho) {
        sm.turn = Mat4.identity.m;
        const t = if (frame.taa_on) taa.tan else tanOf(frame.view);
        sm.tans = .{ t[0], t[1], t[0], t[1] };
    } else {
        sm.turn = rotationOnly(taa.prev_view_m).mul(rotationOnly(taa.view_m).transposed()).m;
        sm.tans = .{ taa.tan[0], taa.tan[1], taa.prev_tan[0], taa.prev_tan[1] };
    }
    sg.applyUniforms(shd_velocity.UB_sky_motion, sg.asRange(&sm));
    var tri = sg.Bindings{};
    tri.vertex_buffers[0] = gpu.tri_buf;
    sg.applyBindings(tri);
    sg.draw(0, 3, 1);
    if (frame.taa_on) {
        drawVelocity(.{ .gfx = gx, .list = &camera_transparent, .fmt = fmt, .vsf = &vsf, .prev = true, .kind = .blended });
        drawVelocity(.{ .gfx = gx, .list = &context_transparent, .fmt = fmt, .vsf = &vsf, .prev = false, .kind = .blended });
    }
    particles.drawVelocity(particleView(gx, vsf.cur_vp, vsf.prev_vp), fmt);
    sg.endPass();
}

fn runSsrPass(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, enabled: bool) void {
    _ = plan;
    const cu = ss.color.?;
    const scene = gx.slotTexture(ss.reads[0]);
    const out = gx.slotAttachment(cu.slot);
    const e = frame.env orelse {
        ssr.copy(scene, out);
        return;
    };
    if (!enabled or !e.enabled or !ibl.active or frame.view.ortho) {
        ssr.copy(scene, out);
        return;
    }
    const size = gx.slotSize(cu.slot);
    ssr.beginGbuffer(view_set, size.w, size.h, e.ssr_half_resolution);

    var fsf = std.mem.zeroes(shd_ssr.SsrGFrame);
    const v = frame.view;
    fsf.cam_pos = .{ v.pos.x, v.pos.y, v.pos.z, if (gx.origin_top_left) 1 else 0 };
    fsf.viewport = .{ @floatFromInt(size.w), @floatFromInt(size.h), 1.0 / @as(f32, @floatFromInt(size.w)), 1.0 / @as(f32, @floatFromInt(size.h)) };
    const vm = frame.view_m.m;
    fsf.view_z = .{ vm[2], vm[6], vm[10], vm[14] };
    if (fogOf()) |fg| fsf.fog_a = fg.a;
    const ao_view: ?sg.View = if (ss.n_reads > 1) gx.slotTexture(ss.reads[1]) else null;
    if (ao_view != null) fsf.ao_params = .{ 1, 0, 0, 0 };
    const vf_lookup = volfog.lookup(view_set);
    if (vf_lookup) |l| {
        fsf.vf_a = l.a;
        fsf.vf_c = l.c;
    }
    var vsf: shd_ssr.SysVsFrame = undefined;
    vsf.view_proj = frame.vp.m;

    var cur_key: ?PipeKey = null;
    for (camera_opaque.batches.items) |b| {
        const it = &camera_opaque.items.items[b.item];
        const mesh = &frame.models[it.asset].?.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const effect: u16 = if (it.effect != no_effect) it.effect else opaque_material;
        if (effect == pl.none_effect) continue;
        const ed = gx.effectDesc(effect);
        const key = PipeKey{ .kind = .ssr_gbuf, .skinned = it.skinned, .cull = if (prim.double_sided) .none else ed.cull };
        if (cur_key == null or !std.meta.eql(cur_key.?, key)) {
            sg.applyPipeline(pipeFor(gx, key));
            cur_key = key;
            sg.applyUniforms(shd_ssr.UB_sys_vs_frame, sg.asRange(&vsf));
            sg.applyUniforms(shd_ssr.UB_ssr_g_frame, sg.asRange(&fsf));
        }
        var bind = sg.Bindings{};
        bindVb(&bind, mesh.vb, it);
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        bind.views[shd_ssr.VIEW_base_tex] = prim.views[0];
        bind.views[shd_ssr.VIEW_normal_tex] = prim.views[1];
        bind.views[shd_ssr.VIEW_orm_tex] = prim.views[2];
        for (ed.textures) |ts| if (ts.fixed.len > 0 and ts.view <= shd_ssr.VIEW_orm_tex) {
            bind.views[ts.view] = frame.assets.?.models.fileTexture(ts.fixed, ts.view == shd_pbr.VIEW_base_tex);
        };
        bind.views[shd_ssr.VIEW_g_brdf_tex] = ibl.lutView();
        bind.views[shd_ssr.VIEW_g_ao_tex] = ao_view orelse ibl.dummyView();
        bind.views[shd_ssr.VIEW_g_vf_tex] = if (vf_lookup) |l| l.view else volfog.dummyView();
        bind.samplers[shd_ssr.SMP_smp] = gpu.smp_material;
        bind.samplers[shd_ssr.SMP_g_lut_smp] = ibl.lutSampler();
        bind.samplers[shd_ssr.SMP_g_vf_smp] = volfog.lookupSampler();
        sg.applyBindings(bind);
        const mb = materialBlock(.{ .ed = ed, .prim = prim, .bare = it.effect == no_effect });
        comptime std.debug.assert(@sizeOf(@TypeOf(mb)) == @sizeOf(shd_ssr.FsMaterial));
        sg.applyUniforms(shd_ssr.UB_fs_material, sg.asRange(&mb));
        var draw_block = std.mem.zeroes(shd_ssr.SsrGDraw);
        draw_block.draw = .{ prim.alpha_cutoff, 0, 0, if (it.fade < 1) it.fade else 0 };
        sg.applyUniforms(shd_ssr.UB_ssr_g_draw, sg.asRange(&draw_block));
        const rg = prim.range(it.lod);
        sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
    }

    const pm = frame.proj.m;
    ssr.finish(.{
        .set = view_set,
        .scene = scene,
        .out = out,
        .proj = .{ pm[0], pm[5], pm[8], pm[9] },
        .near = v.near,
        .far = v.far,
        .rot = .{ .{ vm[0], vm[4], vm[8], 0 }, .{ vm[1], vm[5], vm[9], 0 }, .{ vm[2], vm[6], vm[10], 0 } },
        .steps = @floatFromInt(std.math.clamp(e.ssr_max_steps, 8, 256)),
        .tolerance = @max(e.ssr_depth_tolerance, 0.001),
        .fade_in = @max(e.ssr_fade_in, 0),
        .fade_out = @max(e.ssr_fade_out, 0),
        .roughness_cutoff = std.math.clamp(e.ssr_roughness_cutoff, 0.05, 1),
        .noise_phase = if (frame.taa_on) @floatFromInt(taa.frame_no % 16 + 1) else 0,
        .env_scale = if (e.reflections) e.energy * e.reflection_energy else 0,
        .env_top_mip = @floatFromInt(ibl.levels - 1),
        .env_view = ibl.mapView(),
        .env_smp = ibl.mapSampler(),
    });
}

/// The slot of the lit scene the `ssil` stage of this frame reads, which `endView` keeps for the next frame.
var ssil_scene_slot: ?u16 = null;

pub fn endView(gx: *gfx.Gfx) void {
    if (ssil_scene_slot) |sl| ssil.capture(view_set, gx.slotTexture(sl));
    ssil_scene_slot = null;
}

fn runSsilPass(gx: *gfx.Gfx, ss: pl.Scene3DStep) void {
    const e = frame.env orelse return;
    if (!e.enabled or frame.view.ortho) return;
    const cu = ss.color.?;
    const size = gx.slotSize(cu.slot);
    const pm = frame.proj.m;
    ssil_scene_slot = ss.reads[1];
    (ssil.Run{
        .set = view_set,
        .depth = gx.slotTexture(ss.reads[0]),
        .scene = gx.slotTexture(ss.reads[1]),
        .out = gx.slotAttachment(cu.slot),
        .proj = .{ pm[0], pm[5], pm[8], pm[9] },
        .view_m = frame.view_m,
        .view = frame.view,
        .w = size.w,
        .h = size.h,
        .near = frame.view.near,
        .far = frame.view.far,
        .radius = e.ssil_radius,
        .intensity = e.ssil_intensity,
        .sharpness = e.ssil_sharpness,
        .normal_rejection = e.ssil_normal_rejection,
        .half = e.ssil_half_resolution,
        .cuts = if (game_world) |gw| cam3d.brain(gw).cuts else 0,
        .epoch = reset_epoch,
    }).run();
}

fn runGlowPass(gx: *gfx.Gfx, ss: pl.Scene3DStep, enabled: bool) void {
    const cu = ss.color.?;
    const scene = gx.slotTexture(ss.reads[0]);
    const out = gx.slotAttachment(cu.slot);
    const size = gx.slotSize(cu.slot);
    const e = frame.env orelse {
        glow.copy(scene, out, size.w, size.h);
        return;
    };
    if (!enabled or !e.enabled) {
        glow.copy(scene, out, size.w, size.h);
        return;
    }
    (glow.Run{ .set = view_set, .scene = scene, .out = out, .w = size.w, .h = size.h, .p = glow.Params.of(&e, frame.assets.?) }).run();
}

/// The `exposure` stage (see `exposure.zig`): the HDR scene times the exposure of the camera, into the stage's colour
/// target. While the stage is off, or the camera neither scales nor asks for auto exposure, the target gets a copy.
fn runExposurePass(gx: *gfx.Gfx, ss: pl.Scene3DStep, enabled: bool) void {
    const cu = ss.color.?;
    const scene = gx.slotTexture(ss.reads[0]);
    const out = gx.slotAttachment(cu.slot);
    const size = gx.slotSize(cu.slot);
    const p = exposure.Params.of(frame.view.exposure);
    if (!enabled or !p.active()) {
        exposure.copy(view_set, scene, out, size.w, size.h);
        return;
    }
    const q = frame.view.rot;
    (exposure.Run{
        .set = view_set,
        .scene = scene,
        .out = out,
        .w = size.w,
        .h = size.h,
        .p = p,
        .dt = gx.frame_dt,
        .cuts = if (game_world) |gw| cam3d.brain(gw).cuts else 0,
        .epoch = reset_epoch,
        .pos = .{ frame.view.pos.x, frame.view.pos.y, frame.view.pos.z },
        .rot = .{ q.x, q.y, q.z, q.w },
    }).run();
}

/// The `dof` stage (see `dof.zig`): the HDR scene blurred by the distance of its pixels, as the live camera's `Camera3D.dof`
/// asks, into the stage's colour target. While the stage is off, or the camera asks for no blur, the target gets a copy.
fn runDofPass(gx: *gfx.Gfx, ss: pl.Scene3DStep, enabled: bool) void {
    const cu = ss.color.?;
    const scene = gx.slotTexture(ss.reads[0]);
    const out = gx.slotAttachment(cu.slot);
    const size = gx.slotSize(cu.slot);
    const v = frame.view;
    if (!enabled or !v.dof.active()) {
        dof.copy(scene, out, size.w, size.h);
        return;
    }
    const dsize = gx.slotSize(ss.reads[1]);
    (dof.Run{
        .set = view_set,
        .scene = scene,
        .depth = gx.slotTexture(ss.reads[1]),
        .out = out,
        .w = size.w,
        .h = size.h,
        .depth_w = dsize.w,
        .depth_h = dsize.h,
        .p = .{ .dof = v.dof, .near = v.near, .far = v.far, .ortho = v.ortho },
    }).run();
}

/// Draws the sky behind what the mesh passes drew. Without an active environment the pass runs only
/// when it clears a target or carries the multisample resolve.
fn runSkyPass(gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
    const cu = ss.color.?;
    const du = ss.depth.?;
    const env_ptr: ?*const envm.Environment = if (ibl.active and frame.env != null and settings.debug != .ao) &frame.env.? else null;
    if (env_ptr == null and cu.clear == null and du.clear == null and !cu.resolve) return;
    const size = gx.slotSize(cu.slot);
    const samples = gx.slotSamples(plan, cu.slot);
    var pa = sg.PassAction{};
    pa.colors[0] = if (cu.clear) |cc0| blk: {
        const cc = clearColor(cc0);
        break :blk .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } };
    } else .{ .load_action = .LOAD };
    pa.depth = depthAction(du).depth;
    var at = sg.Attachments{};
    at.colors[0] = gx.slotAttachment(cu.slot);
    if (samples > 1 and cu.resolve) {
        at.resolves[0] = gx.slotResolve(cu.slot);
        pa.colors[0].store_action = .DONTCARE;
    }
    at.depth_stencil = gx.slotAttachment(du.slot);
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, size.w, size.h, gx.origin_top_left);
    if (env_ptr) |e| {
        sg.applyPipeline(ibl.skyPipeline(gx, gfx.slotFormat(plan, cu.slot), samples));
        const vm = frame.view_m.m;
        ibl.drawSky(e, .{
            .right = Vec3.v(vm[0], vm[4], vm[8]),
            .up = Vec3.v(vm[1], vm[5], vm[9]),
            .forward = Vec3.v(-vm[2], -vm[6], -vm[10]),
            .tan_x = 1.0 / frame.proj.m[0],
            .tan_y = 1.0 / frame.proj.m[5],
            .width = @floatFromInt(size.w),
            .height = @floatFromInt(size.h),
            .jitter = frame.jitter,
        }, if (frame.sun) |s| .{ .to_sun = s.to_sun, .color = s.color } else null, if (fogOf()) |fg| .{
            .fog = fg,
            .cam = .{ frame.view.pos.x, frame.view.pos.y, frame.view.pos.z, frame.view.far },
        } else null, if (volfog.lookup(view_set)) |l| .{ .view = l.view, .sampler = volfog.lookupSampler(), .a = l.a, .b = l.b, .c = l.c } else .{ .view = volfog.dummyView(), .sampler = volfog.lookupSampler(), .a = @splat(0), .b = @splat(0), .c = @splat(1) });
    }
    sg.endPass();
}

pub fn runStep(o: struct { gfx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, on: bool }) void {
    const gx = o.gfx;
    const plan = o.plan;
    const ss = o.ss;
    const enabled = o.on;
    if (!frame.ready or gx.headless) return;
    switch (ss.stage) {
        .depth_prepass, .sun_shadow, .spot_shadows, .point_shadows => runDepthPass(gx, plan, ss, ss.stage),
        .light_binning => runBinning(),
        .volumetric_fog => runVolfog(gx, plan, ss),
        .opaque_pass => {
            const size = gx.slotSize(ss.color.?.slot);
            runMeshPass(gx, plan, ss, .{ &camera_opaque, &context_opaque }, size);
        },
        .transparent_pass => {
            const size = gx.slotSize(ss.color.?.slot);
            runMeshPass(gx, plan, ss, .{ &camera_transparent, &context_transparent }, size);
        },
        .sky => runSkyPass(gx, plan, ss),
        .velocity => {
            particles.flushFrame(gx);
            runVelocityPass(gx, plan, ss);
        },
        .ssr => runSsrPass(gx, plan, ss, enabled),
        .ssil => runSsilPass(gx, ss),
        .glow => runGlowPass(gx, ss, enabled),
        .dof => runDofPass(gx, ss, enabled),
        .exposure => runExposurePass(gx, ss, enabled),
        .sdfgi => runSdfgi(gx),
        .particles => particles.run(plan, ss, particleView(gx, if (frame.taa_on) taa.vp.m else frame.vp.m, if (frame.taa_on) taa.prev_vp.m else frame.vp.m)),
    }
}

/// The hook of the debug line pass (`debug_pass.zig`): the projection of the view being drawn, without
/// the jitter. With `depth`, the depth of the view's opaque meshes is drawn into that attachment
/// (`w` x `h` pixels) first, with the same projection. Null before the first frame. Not inside a pass.
pub fn debugView(gx: *gfx.Gfx, depth: ?sg.View, w: i32, h: i32) ?Mat4 {
    if (!frame.ready) return null;
    if (depth) |att| {
        var at = sg.Attachments{};
        at.depth_stencil = att;
        var pa = sg.PassAction{};
        pa.depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 };
        const draws = stats.draws;
        depth_pass_samples = 1;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyViewport(0, 0, w, h, gx.origin_top_left);
        drawOpaqueDepth(gx, &camera_opaque, frame.vp_still);
        drawOpaqueDepth(gx, &context_opaque, frame.vp_still);
        sg.endPass();
        stats.draws = draws;
    }
    return frame.vp_still;
}

/// What the particles take of the view. `cur` and `prev` are the unjittered projections of this frame and the last.
fn particleView(gx: *gfx.Gfx, cur: [16]f32, prev: [16]f32) particles.View {
    return .{
        .gfx = gx,
        .assets = frame.assets.?,
        .view_proj = frame.vp,
        .right = Vec3.v(frame.view_m.m[0], frame.view_m.m[4], frame.view_m.m[8]),
        .up = Vec3.v(frame.view_m.m[1], frame.view_m.m[5], frame.view_m.m[9]),
        .pos = frame.view.pos,
        .near = frame.view.near,
        .far = frame.view.far,
        .ortho = frame.view.ortho,
        .cur_vp = .{ .m = cur },
        .prev_vp = .{ .m = prev },
    };
}

/// Frees what the renderer allocated (tests, shutdown). What the run loaded stays: its `Assets` owns it.
pub fn shutdown() void {
    invalidatePipelines();
    ibl.shutdown();
    volfog.shutdown();
    ssr.shutdown();
    ssil.shutdown();
    glow.shutdown();
    dof.shutdown();
    exposure.shutdown();
    sdfgi.shutdown();
    particles.shutdown();
    occlusion.shutdown();
    anim_lod.deinit();
    occ_clip.deinit(alloc);
    occ_clip = .empty;
    occ_list.deinit(alloc);
    occ_list = .empty;
    gi_statics.deinit(alloc);
    gi_statics = .empty;
    gi_lights.deinit(alloc);
    gi_lights = .empty;
    camera_opaque.items.deinit(alloc);
    camera_opaque.batches.deinit(alloc);
    camera_transparent.items.deinit(alloc);
    camera_transparent.batches.deinit(alloc);
    for (&sun_lists) |*l| {
        l.items.deinit(alloc);
        l.batches.deinit(alloc);
    }
    for (&spot_lists) |*l| {
        l.items.deinit(alloc);
        l.batches.deinit(alloc);
    }
    for (&point_lists) |*l| {
        l.items.deinit(alloc);
        l.batches.deinit(alloc);
    }
    context_opaque.items.deinit(alloc);
    context_opaque.batches.deinit(alloc);
    context_transparent.items.deinit(alloc);
    context_transparent.batches.deinit(alloc);
    inst_rows.deinit(alloc);
    prev_inst_rows.deinit(alloc);
    prev_pool.deinit(alloc);
    poses.deinit(alloc);
    anim.palettes.deinit();
    anim.palettes = .{};
    if (ents.len > 0) alloc.free(ents);
    ents = &.{};
    if (context_ents.len > 0) alloc.free(context_ents);
    context_ents = &.{};
    frame.assets = null;
    frame.models = &.{};
}

test "render3d: sort keys group by material, skinning, asset, mesh and primitive" {
    const a = makeKey(1, false, 3, 2, 1);
    const b = makeKey(1, false, 3, 2, 2);
    const c = makeKey(2, false, 0, 0, 0);
    const d = makeKey(1, true, 0, 0, 0);
    try std.testing.expect(a < b);
    try std.testing.expect(b < c);
    try std.testing.expect(b < d);
}

fn testWorld(w: *ecs.World, link: *ecs.RunLink) !void {
    w.* = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 2, .link = link });
    tr.install3D(w);
    cam3d.install(w);
    install(w);
}

test "render3d: extraction culls, sorts front to back and groups equal meshes into one instanced draw" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    // Camera at the origin looking down -z.
    const cam = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    _ = cam;
    var in_front: u32 = 0;
    for (0..30) |i| {
        const z: f32 = -5 - @as(f32, @floatFromInt(i)) * 2;
        _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, z) }, Mesh3D{ .mesh = "builtin:cube" } });
        in_front += 1;
    }
    // Behind the camera, and far off to the side: culled from the view.
    for (0..10) |i| _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, 10 + @as(f32, @floatFromInt(i))) }, Mesh3D{ .mesh = "builtin:cube", .cast_shadows = false } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(900, 0, -20) }, Mesh3D{ .mesh = "builtin:cube", .cast_shadows = false } });
    // A sun with two cascades, one point light in view, one far behind the camera.
    _ = w.spawn(.{ tr.Transform3D{ .rot = Quat.fromEuler(-1.0, 0.5, 0) }, comps.DirectionalLight3D{ .cascades = 2 } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(1, 2, -10) }, comps.PointLight3D{ .range = 4 } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, 500) }, comps.PointLight3D{ .range = 4 } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 41), stats.entities);
    try std.testing.expectEqual(in_front, stats.visible);
    try std.testing.expectEqual(@as(u32, 1), frame.n_lights);
    try std.testing.expect(frame.sun != null and frame.sun.?.cascades == 2);
    // One mesh, one material: a single batch of all visible instances.
    try std.testing.expectEqual(@as(usize, 1), camera_opaque.batches.items.len);
    try std.testing.expectEqual(in_front, camera_opaque.batches.items[0].count);
    // Front to back inside the batch.
    var prev: f32 = 0;
    for (camera_opaque.items.items) |it| {
        try std.testing.expect(it.dist >= prev);
        prev = it.dist;
    }
    // Casters are collected for the cascades even when they are not in view (behind the camera
    // does not reach the near cascade, but the visible ones do).
    try std.testing.expect(sun_lists[0].items.items.len > 0);
    // Running it again gives the same lists (no state leaks, no allocation growth in the lists).
    const cap = camera_opaque.items.capacity;
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(in_front, camera_opaque.batches.items[0].count);
    try std.testing.expectEqual(cap, camera_opaque.items.capacity);
}

test "render3d: a draw distance leaves far meshes out and fades the ones in the margin, shadows included" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 200 } });
    _ = w.spawn(.{ tr.Transform3D{ .rot = Quat.fromEuler(-1.0, 0.5, 0) }, comps.DirectionalLight3D{ .cascades = 2 } });
    const limit = 40;
    // In the range, in the fade, and past it; all with the same range.
    for ([_]f32{ 10, 35, 45 }) |z| _ = w.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 0, -z) },
        Mesh3D{ .mesh = "builtin:cube", .visibility_range_end = limit, .visibility_range_end_margin = 10, .visibility_range_fade_mode = .self },
    });
    // Two meshes that are always drawn: one with a shadow distance past its place, one before it.
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(3, 0, -20) }, Mesh3D{ .mesh = "builtin:cube", .shadow_distance = 60 } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(-3, 0, -20) }, Mesh3D{ .mesh = "builtin:cube", .shadow_distance = 15 } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    beginFrame(&w, cam3d.current(&w), 1);
    // The mesh at 45 m is not drawn (a count of what the camera sees), and the one at 35 m is half there.
    try std.testing.expectEqual(@as(u32, 4), stats.visible);
    try std.testing.expectEqual(@as(u32, 1), stats.range_culled);
    try std.testing.expectEqual(@as(u32, 1), stats.faded);
    var solid: u32 = 0;
    var half: u32 = 0;
    for (camera_opaque.items.items) |it| {
        if (it.fade >= 1) solid += 1 else if (@abs(it.fade - 0.5) < 1e-3) half += 1;
    }
    try std.testing.expectEqual(@as(u32, 3), solid);
    try std.testing.expectEqual(@as(u32, 1), half);
    // A faded mesh is its own draw: the three solid cubes make one batch and the faded one another.
    try std.testing.expectEqual(@as(usize, 2), camera_opaque.batches.items.len);
    // The shadow of the mesh with a distance of 15 m is gone at 20 m (it is in the margin: gone since the margin is 2 m).
    try std.testing.expectEqual(@as(u32, 1), stats.shadow_culled);
    var cast_half = false;
    var cast_solid: u32 = 0;
    for (sun_lists[0..2]) |l| for (l.items.items) |it| {
        if (@abs(it.fade - 0.5) < 1e-3) cast_half = true else if (it.fade >= 1) cast_solid += 1;
    };
    try std.testing.expect(cast_half);
    try std.testing.expect(cast_solid >= 2);
    // Fades follow the camera, not the order of the entities: a second build gives the same lists.
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 4), stats.visible);
    try std.testing.expectEqual(@as(usize, 2), camera_opaque.batches.items.len);
}

test "render3d: occlusion culling leaves out what a wall hides and nothing else, and is off by default" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    defer settings.occlusion_culling = false;
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2, 0) }, comps.Camera3D{ .far = 200 } });
    _ = w.spawn(.{ tr.Transform3D{ .rot = Quat.fromEuler(-1.0, 0.5, 0) }, comps.DirectionalLight3D{ .cascades = 2 } });
    // A wall 8 m wide and 4 m high (its base on the ground), 10 m ahead of a camera at its middle height.
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -10), .scale = Vec3.v(8, 4, 1) }, Mesh3D{ .mesh = "builtin:cube" } });
    // Behind it and hidden: three.
    for ([_][2]f32{ .{ 0, 0 }, .{ 3, 1 }, .{ -6, -2 } }) |p| _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(p[0], p[1], -25) }, Mesh3D{ .mesh = "builtin:cube" } });
    // Behind it and showing: above the wall, and past its side.
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 9, -25) }, Mesh3D{ .mesh = "builtin:cube" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(11, 0, -25) }, Mesh3D{ .mesh = "builtin:cube" } });
    // In front of it, and reaching through it.
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -5) }, Mesh3D{ .mesh = "builtin:cube" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(2, 0, -10), .scale = Vec3.v(3, 3, 3) }, Mesh3D{ .mesh = "builtin:cube" } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 8), stats.visible);
    try std.testing.expectEqual(@as(u32, 0), stats.occlusion_culled);
    const drawn_off = camera_opaque.items.items.len;
    var casters_off: usize = 0;
    for (sun_lists[0..2]) |l| casters_off += l.items.items.len;
    settings.occlusion_culling = true;
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 3), stats.occlusion_culled);
    try std.testing.expectEqual(@as(u32, 5), stats.visible);
    try std.testing.expect(stats.occluders >= 1);
    try std.testing.expectEqual(drawn_off - 3, camera_opaque.items.items.len);
    // Shadows keep their own culling: the hidden meshes still cast.
    var casters: usize = 0;
    for (sun_lists[0..2]) |l| casters += l.items.items.len;
    try std.testing.expectEqual(casters_off, casters);
}

test "render3d: a one-sided surface occludes from its front only" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    defer settings.occlusion_culling = false;
    settings.occlusion_culling = true;
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    // Looking forward from below a ground at a cube above it: the ground is not drawn from there, so it hides nothing.
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, -3, 0) }, comps.Camera3D{ .far = 200 } });
    _ = w.spawn(.{ tr.Transform3D{ .scale = Vec3.v(100, 1, 100) }, Mesh3D{ .mesh = "builtin:ground" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 1, -12) }, Mesh3D{ .mesh = "builtin:cube" } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 0), stats.occlusion_culled);
    try std.testing.expectEqual(@as(u32, 2), stats.visible);
}

test "render3d: a one-sided ground hides a cube below it from above" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    defer settings.occlusion_culling = false;
    settings.occlusion_culling = true;
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 3, 0), .rot = Quat.fromEuler(-0.3, 0, 0) }, comps.Camera3D{ .far = 200 } });
    _ = w.spawn(.{ tr.Transform3D{ .scale = Vec3.v(100, 1, 100) }, Mesh3D{ .mesh = "builtin:ground" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, -3, -12) }, Mesh3D{ .mesh = "builtin:cube" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 1, -12) }, Mesh3D{ .mesh = "builtin:cube" } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 1), stats.occlusion_culled);
    try std.testing.expectEqual(@as(u32, 2), stats.visible);
}

/// True when the ray from `o` along `d` reaches `b` (slab test).
fn rayHitsBox(o: Vec3, d: Vec3, b: Aabb) ?f32 {
    var t0: f32 = 0;
    var t1: f32 = std.math.inf(f32);
    inline for (.{ "x", "y", "z" }) |ax| {
        const oo = @field(o, ax);
        const dd = @field(d, ax);
        const lo = @field(b.min, ax);
        const hi = @field(b.max, ax);
        if (@abs(dd) < 1e-9) {
            if (oo < lo or oo > hi) return null;
        } else {
            var a = (lo - oo) / dd;
            var c = (hi - oo) / dd;
            if (a > c) std.mem.swap(f32, &a, &c);
            t0 = @max(t0, a);
            t1 = @min(t1, c);
            if (t0 > t1) return null;
        }
    }
    return t0;
}

test "render3d: occlusion culling never leaves out a box that has a point in view, at the edges of the wall and of the screen" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    defer settings.occlusion_culling = false;
    gx.setHeadlessSize(1600, 900);
    settings.occlusion_culling = true;
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    const camera = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2.5, 16) }, comps.Camera3D{ .far = 200 } });
    const wall = w.spawn(.{ tr.Transform3D{ .scale = Vec3.v(24, 8, 1.5) }, Mesh3D{ .mesh = "builtin:cube" } });
    // A wall near the camera that reaches past the edge of the screen, like a slider seen from the side.
    const near_wall = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(3.65, 0, 8), .scale = Vec3.v(8, 5, 1) }, Mesh3D{ .mesh = "builtin:cube" } });
    const prop = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, -3), .scale = Vec3.v(1.5, 3, 1.5) }, Mesh3D{ .mesh = "builtin:cube" } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    const occluders = [_]Aabb{
        .{ .min = Vec3.v(-12, 0, -0.75), .max = Vec3.v(12, 8, 0.75) },
        .{ .min = Vec3.v(-0.35, 0, 7.5), .max = Vec3.v(7.65, 5, 8.5) },
    };
    _ = wall;
    _ = near_wall;
    var culled_steps: u32 = 0;
    var shown_steps: u32 = 0;
    // The camera looks straight ahead, so the outlines of the walls are vertical on the screen. It moves a little between sweeps: where an outline falls in a texel changes with it.
    for ([_]f32{ 0, 0.31, 0.52, 0.77, 1.13 }) |cam_x| {
        const cam_pos = Vec3.v(cam_x, 2.5, 16);
        if (w.get(tr.Transform3D, camera)) |t| t.pos = cam_pos;
        var x: f32 = 8;
        while (x < 26) : (x += 0.08) {
            for ([_]f32{ -3, -9 }) |z| {
                if (w.get(tr.Transform3D, prop)) |t| t.pos = Vec3.v(x, 0, z);
                w.update(1.0 / 60.0);
                beginFrame(&w, cam3d.current(&w), 1);
                var culled = false;
                for (ents[0..stats.entities]) |e| if (e.id == prop.index and !e.visible) {
                    culled = true;
                };
                if (!culled) {
                    shown_steps += 1;
                    continue;
                }
                culled_steps += 1;
                // Every point of the box's surface that the camera can see through the frame must be behind a wall.
                const b = Aabb{ .min = Vec3.v(x - 0.75, 0, z - 0.75), .max = Vec3.v(x + 0.75, 3, z + 0.75) };
                var i: u32 = 0;
                while (i <= 36) : (i += 1) {
                    var j: u32 = 0;
                    while (j <= 36) : (j += 1) {
                        const u: f32 = @as(f32, @floatFromInt(i)) / 36.0;
                        const v: f32 = @as(f32, @floatFromInt(j)) / 36.0;
                        const pts = [_]Vec3{
                            Vec3.v(b.min.x + 1.5 * u, b.min.y + 3 * v, b.min.z),
                            Vec3.v(b.min.x + 1.5 * u, b.min.y + 3 * v, b.max.z),
                            Vec3.v(b.min.x, b.min.y + 3 * v, b.min.z + 1.5 * u),
                            Vec3.v(b.max.x, b.min.y + 3 * v, b.min.z + 1.5 * u),
                            Vec3.v(b.min.x + 1.5 * u, b.max.y, b.min.z + 1.5 * v),
                        };
                        for (pts) |p| {
                            const clip = frame.vp_still;
                            const cw = clip.m[3] * p.x + clip.m[7] * p.y + clip.m[11] * p.z + clip.m[15];
                            const cx = (clip.m[0] * p.x + clip.m[4] * p.y + clip.m[8] * p.z + clip.m[12]) / cw;
                            const cy = (clip.m[1] * p.x + clip.m[5] * p.y + clip.m[9] * p.z + clip.m[13]) / cw;
                            if (cw <= 0 or @abs(cx) > 1 or @abs(cy) > 1) continue;
                            const dir = p.sub(cam_pos);
                            const len = dir.length();
                            const d = dir.scale(1 / len);
                            var blocked = false;
                            for (occluders) |o| if (rayHitsBox(cam_pos, d, o)) |t| {
                                if (t < len - 0.01) blocked = true;
                            };
                            if (!blocked) {
                                log.err("occlusion culled a box at x {d:.3} z {d:.1} with a point in view at {d:.3} {d:.3} {d:.3}\n", .{ x, z, p.x, p.y, p.z });
                                return error.CulledAVisibleBox;
                            }
                        }
                    }
                }
            }
        }
    }
    // The sweep covers both: boxes the walls hide, and boxes that show.
    try std.testing.expect(culled_steps > 40);
    try std.testing.expect(shown_steps > 40);
}

test "render3d: a margin without a fade keeps a mesh from flickering at its limit, and a dependent fades against its parent" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 200 } });
    // Drawn from 20 m, with 4 m of hysteresis: it appears at 24 m and goes at 16 m, whichever way the camera comes.
    const rock = w.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(0, 0, -22) },
        Mesh3D{ .mesh = "builtin:cube", .visibility_range_begin = 20, .visibility_range_begin_margin = 4 },
    });
    // A far proxy that fades its dependents between 50 m and 60 m, and a detailed mesh that follows it.
    const proxy = w.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(4, 0, -55) },
        Mesh3D{ .mesh = "builtin:cube", .visibility_range_begin = 50, .visibility_range_begin_margin = 10, .visibility_range_fade_mode = .dependencies },
    });
    _ = w.spawn(.{
        tr.Transform3D{ .pos = Vec3.v(-4, 0, -55) },
        Mesh3D{ .mesh = "builtin:cube", .visibility_parent = proxy },
    });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    const Step = struct { z: f32, shown: bool };
    // Starts inside the plain range: shown. Then the margin decides.
    for ([_]Step{ .{ .z = -22, .shown = true }, .{ .z = -18, .shown = true }, .{ .z = -14, .shown = false }, .{ .z = -22, .shown = false }, .{ .z = -25, .shown = true } }) |st| {
        w.get(tr.Transform3D, rock).?.pos.z = st.z;
        w.update(1.0 / 60.0);
        beginFrame(&w, cam3d.current(&w), 1);
        var rock_drawn = false;
        for (camera_opaque.items.items) |it| {
            if (@abs(it.rows[11] - st.z) < 1e-3) rock_drawn = true;
        }
        try std.testing.expectEqual(st.shown, rock_drawn);
    }
    // At 55 m the proxy is halfway through its margin: it is drawn whole and the detailed mesh half.
    var proxy_fade: f32 = -1;
    var detail_fade: f32 = -1;
    for (camera_opaque.items.items) |it| {
        if (@abs(it.rows[3] - 4) < 1e-3) proxy_fade = it.fade;
        if (@abs(it.rows[3] + 4) < 1e-3) detail_fade = it.fade;
    }
    try std.testing.expectEqual(@as(f32, 1), proxy_fade);
    try std.testing.expect(@abs(detail_fade - 0.5) < 0.02);
}

test "render3d: a frame built before the first tick draws everything that exists, from the camera's place" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    const hero = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(0, 0, -20) }});
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{}, cam3d.ThirdPersonOrbit{ .target = hero, .distance = 6, .pitch = 0, .yaw = 0, .pivot_offset = Vec3.v(0, 1, 0) } });
    // Spawned after install and never ticked: no GlobalTransform3D, no model resolved yet.
    for (0..20) |i| _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(@as(f32, @floatFromInt(i)) - 10, 0, -20) }, Mesh3D{ .mesh = "builtin:cube" } });
    // The render callback runs before any tick, as the first frames of a window do.
    cam3d.snap(&w);
    const view = cam3d.viewAt(&w, 0.5);
    try std.testing.expect(view.pos.z > -20 and view.pos.z < -10);
    beginFrame(&w, view, 0.5);
    try std.testing.expectEqual(@as(u32, 20), stats.entities);
    try std.testing.expect(stats.visible >= 10);
}

test "render3d: point shadows go to the nearest shadowed lights, at most the budget, the same every frame" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    defer link.deinit();
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    // Six shadowed lights, each farther from the camera than the one before, and a nearer one that
    // does not cast.
    const n_shadowed = 6;
    for (0..n_shadowed) |i| {
        const z = -3 - 2 * @as(f32, @floatFromInt(i));
        _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2, z) }, comps.PointLight3D{ .range = 20, .cast_shadows = true } });
        // A caster under each light.
        _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0.5, 0.5, z), .scale = Vec3.v(0.5, 0.5, 0.5) }, Mesh3D{ .mesh = "builtin:cube" } });
    }
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2, -1.5) }, comps.PointLight3D{ .range = 20, .cast_shadows = false } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);

    for (0..3) |_| {
        beginFrame(&w, cam3d.current(&w), 1);
        try std.testing.expectEqual(@as(u32, n_shadowed + 1), frame.n_lights);
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), frame.n_point_shadows);
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), stats.point_lights);
        // Slot k holds the (k+1)-th nearest shadowed light.
        var seen: u32 = 0;
        for (frame.light_data[0..frame.n_lights]) |l| {
            const slot = l.cos_inner_shadow[1];
            if (slot < 0) continue;
            seen += 1;
            const k: f32 = @floor(slot);
            try std.testing.expectEqual(-3 - 2 * k, l.pos_range[2]);
        }
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), seen);
        // The caster under slot 0's light is in the face that looks down, not in the one that looks up.
        try std.testing.expect(point_lists[3].items.items.len > 0);
        try std.testing.expectEqual(@as(usize, 0), point_lists[2].items.items.len);
    }
    // Switched off, no light gets a slot.
    settings.point_shadows = false;
    defer settings.point_shadows = true;
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 0), frame.n_point_shadows);
    for (frame.light_data[0..frame.n_lights]) |l| try std.testing.expect(l.cos_inner_shadow[1] < 0);
}

test "render3d: the jitter walks Halton 2, 3 inside one pixel, repeats every phase count, and is off for one phase" {
    try std.testing.expectEqual([2]f32{ 0, 0 }, jitterPixels(5, 1));
    for ([_]u32{ 8, 16 }) |phases| {
        var seen: [16][2]f32 = undefined;
        var mean = [2]f32{ 0, 0 };
        for (0..phases) |i| {
            const j = jitterPixels(@intCast(i), phases);
            try std.testing.expect(@abs(j[0]) <= 0.5 and @abs(j[1]) <= 0.5);
            for (seen[0..i]) |o| try std.testing.expect(o[0] != j[0] or o[1] != j[1]);
            seen[i] = j;
            mean[0] += j[0] / @as(f32, @floatFromInt(phases));
            mean[1] += j[1] / @as(f32, @floatFromInt(phases));
            // Frame i + phases is the same position again.
            try std.testing.expectEqual(j, jitterPixels(@intCast(i + phases), phases));
        }
        // The positions are spread over the pixel, not bunched at one side.
        try std.testing.expect(@abs(mean[0]) < 0.1 and @abs(mean[1]) < 0.1);
    }
    try std.testing.expectEqual(@as(f32, 0.5), halton(1, 2));
    try std.testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), halton(1, 3), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), halton(3, 2), 1e-6);
}

test "render3d: a jittered projection moves the picture by the offset in clip space and nothing else" {
    const off = [2]f32{ 0.01, -0.02 };
    const p = Vec3.v(0.7, -0.3, -5);
    const persp = Mat4.perspective(1.0, 1.6, 0.1, 100);
    const ortho = Mat4.orthographic(.{ .l = -8, .r_ = 8, .b = -5, .t = 5, .near = 0.1, .far = 100 });
    for ([_]Mat4{ persp, ortho }) |proj| {
        const a = proj.transform4(p);
        const b = jitterProjection(proj, off).transform4(p);
        try std.testing.expectApproxEqAbs(a.x / a.w + off[0], b.x / b.w, 1e-5);
        try std.testing.expectApproxEqAbs(a.y / a.w + off[1], b.y / b.w, 1e-5);
        try std.testing.expectApproxEqAbs(a.z / a.w, b.z / b.w, 1e-6);
        try std.testing.expectEqual(a.w, b.w);
    }
}

test "render3d: an entity's previous matrix is the one of the frame before, and an entity that was away starts still" {
    var list = [_]EntityDraw{.{
        .asset = 0,
        .material = no_effect,
        .id = 7,
        .world = Mat4.translation(Vec3.v(1, 0, 0)),
        .bounds = .{ .min = Vec3.v(0, 0, 0), .max = Vec3.v(1, 1, 1) },
        .dist2 = 0,
        .anim = null,
        .cast = true,
        .visible = true,
    }};
    defer poses.clearAndFree(alloc);
    taa.frame_no = 10;
    trackPoses(&list);
    // First time seen: no motion.
    try std.testing.expectEqual(list[0].world.m, list[0].prev_world.m);
    taa.frame_no = 11;
    list[0].world = Mat4.translation(Vec3.v(2, 0, 0));
    trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 1), list[0].prev_world.m[12]);
    // A second build of the same frame (an editor view) sees the same previous matrix.
    list[0].world = Mat4.translation(Vec3.v(2, 0, 0));
    trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 1), list[0].prev_world.m[12]);
    // Not drawn for a frame: the next time it has no motion either.
    taa.frame_no = 13;
    list[0].world = Mat4.translation(Vec3.v(5, 0, 0));
    trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 5), list[0].prev_world.m[12]);
    taa.frame_no = 14;
    list[0].world = Mat4.translation(Vec3.v(9, 0, 0));
    list[0].gen = 1;
    trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 9), list[0].prev_world.m[12]);
}
