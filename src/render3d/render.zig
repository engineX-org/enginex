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
const fsr2 = @import("fsr2.zig");
const fxm = @import("../rendergraph/effects.zig");
const gfx = @import("../gfx.zig");
const glow = @import("glow.zig");
const ibl = @import("ibl.zig");
const ik = @import("ik.zig");
const jobs = @import("../ecs/jobs.zig");
const lights_mod = @import("lights.zig");
const line = @import("line.zig");
const lod = @import("lod.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("model.zig");
const morph = @import("morph.zig");
const occlusion = @import("occlusion.zig");
const particles = @import("particles.zig");
const pl = @import("../rendergraph/plan.zig");
const probe = @import("probe.zig");
const prof = @import("../profiler.zig");
const sdfgi = @import("sdfgi.zig");
const shadow = @import("shadow.zig");
const ssil = @import("ssil.zig");
const ssr = @import("ssr.zig");
const terrain = @import("terrain.zig");
const terrain_draw = @import("terrain_draw.zig");
const tr = @import("../transform.zig");
const trail = @import("trail.zig");
const volfog = @import("volfog.zig");

const build_options = @import("build_options");
const shd_cluster = @import("shd_cluster");
const shd_depth = @import("shd_depth");
const shd_depth_resolve = @import("shd_depth_resolve");
const shd_morph = @import("shd_morph");
const shd_pbr = @import("shd_pbr");
const shd_scene_copy = @import("shd_scene_copy");
const shd_skin = @import("shd_skin");
const shd_ssr = @import("shd_ssr");
const shd_terrain = @import("shd_terrain");
const shd_velocity = @import("shd_velocity");

const Vec3 = m3.Vec3;
const Stage3D = @FieldType(pl.Scene3DStep, "stage");
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Frustum = m3.Frustum;
const Mesh3D = comps.Mesh3D;
const SurfaceMaterial = comps.SurfaceMaterial;
const Animator3D = anim.Animator3D;
const alloc = fileio.alloc;

// ------------------------------------------------------------------------------ settings

pub const Debug = enum(u8) { none, cascades, clusters, normals, sun_shadow, sun_atlas, ao, sdfgi, sdfgi_cascades, unlit };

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

const ambient_sky: m.Color = .{ .r = 0.6012434, .g = 0.64995646, .b = 0.7353569, .a = 1 };
const ambient_ground: m.Color = .{ .r = 0.33183002, .g = 0.31330416, .b = 0.29337206, .a = 1 };

pub const Stats = struct {
    entities: u32 = 0,
    visible: u32 = 0,
    draws: u32 = 0,
    instances: u32 = 0,
    lights: u32 = 0,
    decals: u32 = 0,
    /// Reflection probes the frame shades with (those that have a capture), and the ones it captures.
    reflection_probes: u32 = 0,
    probe_captures: u32 = 0,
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
    /// Bytes of uniforms the counted draws of each stage asked for (`gfx.Uniforms`).
    uniform_bytes: std.EnumArray(Stage3D, u64) = .initFill(0),
};

// ------------------------------------------------------------------------------ frame data

pub const max_cascades = shadow.max_cascades;
const no_effect: u16 = 0xffff;
const max_instances = 1 << 16;

const Item = struct {
    key: u64,
    dist: f32,
    id: u32,
    asset: assets.Handle,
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
    terrain: u16 = no_terrain,
    first_vertex: u32 = 0,
    look: Look = .{},
};

/// The second per-instance stream of a mesh draw, vertex buffer `look_slot`: the entity's `Mesh3D.tint` (linear) and
/// `Mesh3D.params`, at the shader inputs `inst_tint` (location 9) and `inst_params` (location 10).
const Look = extern struct {
    tint: m.Color = .white,
    params: [4]f32 = .{ 0, 0, 0, 0 },
};
const look_slot = 5;

const no_terrain = terrain_draw.no_terrain;

const no_morph = std.math.maxInt(u32);

const MorphJob = struct {
    asset: assets.Handle,
    mesh: u16,
    first: u32,
    count: u32,
    weights: [morph.max_weights]f32,
    prev_first: u32,
    key: [2]u64,
};

const SkinJob = struct {
    asset: assets.Handle,
    mesh: u16,
    first: u32,
    count: u32,
    morph: u32,
    wide: bool,
    cur_off: u32,
    rest: bool,
    prev_off: u32,
    cur_rows: []const anim.Rows,
    prev_rows: []const anim.Rows,
    moved: bool,
    want_prev: bool,
    next: u32,
};
const no_palette = std.math.maxInt(u32);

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

    fn deinit(l: *DrawList) void {
        l.items.deinit(alloc);
        l.batches.deinit(alloc);
    }
};

const SurfaceFx = struct { effect: u16, blend: bool, occludes: bool };

const EntityDraw = struct {
    asset: assets.Handle,
    material: u16,
    blend: bool = false,
    surfaces: []const SurfaceMaterial = &.{},
    surface_first: u32 = 0,
    surface_count: u32 = 0,
    hidden: []const []const u8 = &.{},
    hidden_first: u32 = 0,
    hidden_count: u32 = 0,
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
    terrain: u16 = no_terrain,
    first_vertex: u32 = 0,
    look: Look = .{},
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

const LightCast = struct { cast: bool = false, bias: f32 = 0, outer: f32 = 0, range: f32 = 0, radius: f32 = 0 };

const CaptureShadows = struct {
    sun: bool = false,
    sun_vp: Mat4 = Mat4.identity,
    sun_texel: f32 = 0,
    n_spot: u32 = 0,
    spot_light: [lights_mod.max_spot_shadows]u32 = @splat(0),
    spot_vp: [lights_mod.max_spot_shadows]Mat4 = @splat(Mat4.identity),
    spot_bias: [4]f32 = @splat(0),
    spot_nf: [4][4]f32 = @splat(.{ 0, 0, 0, 0 }),
    n_point: u32 = 0,
    point_light: [lights_mod.max_point_shadows]u32 = @splat(0),
    point_vp: [lights_mod.max_point_shadows][shadow.faces_per_light]Mat4 = @splat(@splat(Mat4.identity)),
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
    light_cast: [lights_mod.max_lights]LightCast = undefined,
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
    models: assets.Table = .{},
    lod: lod.Settings = .{},
};
const ExtractCounts = struct {
    ents: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0),
    range_culled: std.atomic.Value(u32) = .init(0),
    shadow_culled: std.atomic.Value(u32) = .init(0),
};
const max_point_faces = lights_mod.max_point_shadows * shadow.faces_per_light;

// ------------------------------------------------------------------------------ systems

/// Registers the systems of the 3D renderer: asset resolution (`.pre_update`, set `.assets`, after `.transform`) and the
/// animators (`.update`), the trails and the ribbons of `Line3D` (`.post_update`, set `.view`, after the cameras), and the render hook that builds
/// the frame from the 3D camera's view (`camera3d.install` gives the world its camera; without one the frame is built
/// from the origin). Calling it again does nothing.
pub fn install(w: *ecs.World) void {
    if (!w.firstInstall(@This())) return;
    w.addRenderHook(.draw, frameHook);
    w.insertResource(FrameSource{ .w = w });
    w.configureSet(.pre_update, .assets, .{ .after = &.{.transform} });
    w.addSystemWith(.pre_update, .{ .set = .assets, .name = "render3d.resolve", .edit = true }, resolveSystem);
    attach.install(w);
    w.addSystem(.update, animateSystem);
    w.addSystem(.update, particles.system);
    w.configureSet(.post_update, .view, .{ .after = &.{.transform} });
    w.addSystemIn(.post_update, .view, "render3d.trail", trail.system);
    w.addSystemIn(.post_update, .view, "render3d.line", line.update);
}

const FrameSource = struct {
    w: *ecs.World,

    pub fn deinit(self: *FrameSource) void {
        const gx = gfx.Gfx.of(self.w) orelse return;
        gx.r3d.forget(self.w);
    }
};

fn resolveSystem(w: *ecs.World) void {
    resolve(w, gfx.Gfx.of(w), Assets.of(w) orelse return);
}

/// Loads what the models of `w` need into `loaded`. `gx` is the renderer that draws `w`. A world held only to be
/// drawn (the editor's context) names neither itself.
fn resolve(w: *ecs.World, gx: ?*gfx.Gfx, loaded: *Assets) void {
    const models = &loaded.models;
    if (!w.resource(ecs.EditMode).?.on) loaded.streaming.update(w, if (gx) |g| g.frame.canvas.y else null);
    // Models that are new load together, so their images decode in parallel.
    var want: std.ArrayList([]const u8) = .empty;
    defer want.deinit(alloc);
    var scan = w.query(.{Mesh3D}).chunks();
    while (scan.next()) |ch| {
        for (ch.slice(Mesh3D)) |mr| {
            if (!mr.rt.failed and mr.rt.asset == assets.invalid and mr.mesh.len > 0 and !std.mem.startsWith(u8, mr.mesh, model_mod.runtime_prefix) and models.find(mr.mesh) == null and !loaded.streaming.holds(mr.mesh)) want.append(alloc, mr.mesh) catch return;
        }
    }
    if (want.items.len > 1) models.loadMany(w.pool, want.items);
    var it = w.query(.{*Mesh3D}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(Mesh3D)) |*mr| resolveOne(.{ .assets = loaded, .pool = w.pool, .gfx = gx, .mr = mr });
    }
}

/// Loads the model and the override material of a renderer that has not got them yet. The material needs the graphics
/// device of `gfx`, the renderer that draws the world (`Gfx.of`). Without one it stays unloaded. A `runtime:` model
/// that the game has not made yet is not an error: the mesh shows once `Models.fromVertices` makes it. A handle to a
/// model that was unloaded is dropped and the model resolved again from `mesh`.
pub fn resolveOne(o: struct { assets: *Assets, pool: ?*jobs.Pool, gfx: ?*gfx.Gfx, mr: *Mesh3D }) void {
    const mr = o.mr;
    if (mr.rt.failed) {
        if (mr.rt.failed_at == o.assets.models.forgets) return;
        mr.rt.failed = false;
    }
    if (mr.rt.asset != assets.invalid and !o.assets.models.alive(mr.rt.asset)) mr.rt.asset = assets.invalid;
    if (mr.rt.asset == assets.invalid and std.mem.startsWith(u8, mr.mesh, model_mod.runtime_prefix)) {
        mr.rt.asset = o.assets.models.find(mr.mesh) orelse return;
    } else if (mr.rt.asset == assets.invalid and mr.mesh.len > 0 and !o.assets.streaming.holds(mr.mesh)) {
        mr.rt.asset = o.assets.models.load(o.pool, mr.mesh) catch {
            mr.rt.failed = true;
            mr.rt.failed_at = o.assets.models.forgets;
            return;
        };
    }
    const device = o.gfx orelse return;
    if (mr.rt.material == no_effect and mr.material.len > 0 and !device.headless) {
        mr.rt.material = device.ensureMaterial(mr.material) orelse blk: {
            mr.rt.failed = true;
            mr.rt.failed_at = o.assets.models.forgets;
            break :blk no_effect;
        };
        if (mr.rt.material != no_effect) mr.rt.blend = device.effectDesc(mr.rt.material).blend != .none;
    }
    if ((mr.rt.surfaces_loaded.ptr != mr.materials.ptr or mr.rt.surfaces_loaded.len != mr.materials.len) and !device.headless) {
        for (mr.materials) |sm| if (sm.material.len > 0) {
            _ = device.ensureMaterial(sm.material);
        };
        mr.rt.surfaces_loaded = mr.materials;
    }
}

/// The box of a model: in the model's own space, after its import settings, and around it where an entity puts it.
pub const ModelBounds = struct { local: Aabb, world: Aabb };

/// The box of the model of entity `e`'s `Mesh3D` in its bind pose, after the model's import settings
/// (`model_import.zig`), in the model's space and at the entity's world transform. Loads the model when the renderer
/// has not yet. Null when `e` has no `Mesh3D`, no `Transform3D` or a model that does not load, or while a streamed
/// model is still loading.
pub fn modelBounds(o: struct { w: *ecs.World, e: ecs.Entity }) ?ModelBounds {
    const mr = o.w.get(Mesh3D, o.e) orelse return null;
    const loaded = Assets.of(o.w) orelse return null;
    resolveOne(.{ .assets = loaded, .pool = o.w.pool, .gfx = null, .mr = mr });
    if (mr.rt.asset == assets.invalid) return null;
    const local = loaded.models.get(mr.rt.asset).model.shownBounds(mr.hidden_nodes);
    const g = tr.computeWorld3D(o.w, o.e) orelse return null;
    return .{ .local = local, .world = local.transformed(g.matrix()) };
}

const AnimateCtx = struct { models: assets.Table, palettes: *anim.FramePalettes, dt: f32 };

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn animateFn(ctx: AnimateCtx, a: *Animator3D, mr: *const Mesh3D, xf: ?*tr.Transform3D, g: ?*anim_graph.graph.AnimGraph, mw: ?*morph.MorphWeights, rig: ?*const ik.IkRig) void {
    if (mr.rt.asset == assets.invalid) return;
    if (a.pal_tick != ctx.palettes.epoch) return;
    const md = &ctx.models.get(mr.rt.asset).model;
    const plan = if (rig) |r| ik.planOf(r) else null;
    if (g) |gr| if (anim_graph.update(gr, md, ctx.dt, ctx.palettes.writable(a), plan)) return;
    (a).updateIk(.{ .md = md, .dt = ctx.dt, .xf = xf, .out = ctx.palettes.writable(a), .plan = plan });
    if (mw) |wts| anim.updateMorph(a, md, wts);
}

const AssignCtx = struct { w: *ecs.World, assets: *Assets, palettes: *const anim.FramePalettes, running: *u32 };

fn assignFn(ctx: AssignCtx, a: *Animator3D, mr: *const Mesh3D) void {
    const loaded = ctx.assets;
    if (mr.rt.asset == assets.invalid) return;
    const md = &loaded.models.get(mr.rt.asset).model;
    anim.resolveClips(ctx.w, &loaded.clips, a, md);
    if (md.skeleton == null and !md.morph_clips) return;
    const joints: usize = if (md.skeleton) |sk| sk.joints else 0;
    ctx.palettes.assign(a, joints, ctx.running);
}

const ReloadPoll = struct { poll: fileio.Poll = .{ .period = 1 } };

fn animateSystem(w: *ecs.World) void {
    const lod_state = anim_lod.State.of(w);
    const t0 = anim_lod.nowNs();
    defer lod_state.last_ns = anim_lod.nowNs() - t0;
    const loaded = Assets.of(w) orelse return;
    const hot_reload = if (gfx.Gfx.of(w)) |gx| gx.hot_reload else false;
    if (hot_reload) {
        if (w.resource(ReloadPoll) == null) w.insertResource(ReloadPoll{});
        if (w.resource(ReloadPoll).?.poll.due(w.time().dt)) _ = loaded.clips.reloadChanged();
    }
    const fp = anim.FramePalettes.of(w);
    fp.begin();
    var running: u32 = 0;
    const assign: AssignCtx = .{ .w = w, .assets = loaded, .palettes = fp, .running = &running };
    var assign_it = w.query(.{ *Animator3D, Mesh3D }).chunks();
    while (assign_it.next()) |ch| for (ch.slice(Animator3D), ch.slice(Mesh3D)) |*a, *mr| assignFn(assign, a, mr);
    fp.reserve(running);
    anim_graph.resolve(w);
    ik.gather(w, w.time().dt);
    if (anim_lod.Settings.of(w).active()) {
        lod_state.tick(w, w.time().dt);
        return;
    }
    if (lod_state.live()) lod_state.release(w);
    lod_state.stats = .{};
    w.query(.{ *Animator3D, Mesh3D, ?*tr.Transform3D, ?*anim_graph.graph.AnimGraph, ?*morph.MorphWeights, ?*const ik.IkRig }).parEachCtxMin(AnimateCtx{ .models = loaded.models.table(), .palettes = fp, .dt = w.time().dt }, animateFn, 4);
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
    models: assets.Table,
    lod: *const lod.Settings,

    /// The levels of detail a mesh draws at for the camera and for the shadow maps: the coarsest whose error,
    /// projected on the screen, stays within the threshold (`lod.zig`).
    fn pickLods(ctx: CullCtx, o: struct { mr: *Mesh3D, asset: *const assets.Asset, b: Aabb, dist2: f32, scale: Vec3 }) [2]u8 {
        const md = &o.asset.model;
        const errors = md.lod_error[0..md.lod_levels];
        const size = @max(@abs(o.scale.x), @max(@abs(o.scale.y), @abs(o.scale.z)));
        const px = if (ctx.lod_ortho) ctx.lod_px * size else ctx.lod_px * size / @max(@sqrt(o.dist2) - o.b.extents().length(), 0.1);
        const limit = ctx.lod.threshold_px / @max(ctx.lod.bias * o.mr.lod_bias, 0.001);
        const top: u8 = md.lod_levels - 1;
        const cam = @min(@max(ctx.lod.choose(errors, px, limit, o.mr.rt.lod), o.asset.finest_lod), top);
        const sh = @max(ctx.lod.choose(errors, px, limit * ctx.lod.shadow_scale, o.mr.rt.shadow_lod), cam);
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
    if (!ctx.models.alive(pm.rt.asset)) return 1;
    const g = ctx.world.get(tr.GlobalTransform3D, parent) orelse return 1;
    const t = if (ctx.world.get(tr.PrevTransform3D, parent)) |p| tr.GlobalTransform3D.interpolate(p.*, g.*, ctx.alpha) else g.local();
    const b = ctx.models.get(pm.rt.asset).model.shownBounds(pm.hidden_nodes).transformed(Mat4.compose(t.pos, t.rot, t.scale));
    return distance.dependentWeight(rangeOf(pm), b.center().sub(ctx.eye).length());
}

// zlinter-disable-next-line max_positional_args - an ECS system takes one parameter per component it reads
fn cullOne(ctx: CullCtx, e: ecs.Entity, mr: *Mesh3D, g: tr.GlobalTransform3D, prev: ?tr.PrevTransform3D, a: ?*Animator3D, mw: ?*const morph.MorphWeights) void {
    if (!ctx.models.alive(mr.rt.asset) or (!mr.visible and !mr.cast_shadows)) return;
    const asset = ctx.models.get(mr.rt.asset);
    const t = if (prev) |p| tr.GlobalTransform3D.interpolate(p, g, ctx.alpha) else g.local();
    const wm = Mat4.compose(t.pos, t.rot, t.scale);
    const shown = asset.model.shownBounds(mr.hidden_nodes);
    if (shown.isEmpty()) return;
    var b = shown.transformed(wm);
    if (asset.skinned()) {
        // Animation moves the mesh around its bind pose: pad the box.
        const ex = b.extents().scale(0.3);
        b.min = b.min.sub(ex);
        b.max = b.max.add(ex);
        if (ctx.tight_bounds) {
            const ab = anim_lod.animBox(.{ .md = &asset.model, .animator = a });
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
    const levels: [2]u8 = if (ctx.lod.enabled and asset.model.lod_levels > 1) (ctx).pickLods(.{ .mr = mr, .asset = asset, .b = b, .dist2 = dist2, .scale = t.scale }) else .{ 0, 0 };
    const i = ctx.n.fetchAdd(1, .monotonic);
    if (i >= ctx.cap) return;
    ctx.out[i] = .{
        .asset = mr.rt.asset,
        .material = mr.rt.material,
        .blend = mr.rt.blend,
        .surfaces = mr.materials,
        .hidden = mr.hidden_nodes,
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
        .look = .{ .tint = mr.tint.toLinear(), .params = mr.params },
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

const Pass = enum { camera, shadow, probe };

fn rowsHash(h: *std.hash.Wyhash, rows: []const anim.Rows) void {
    h.update(std.mem.sliceAsBytes(rows));
}

fn sunDirection(rot: Quat) Vec3 {
    return rot.rotate(Vec3.v(0, 0, 1)).normalized();
}

const LightCtx = struct { frustum: Frustum, count: *u32 };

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
    if (!usesGameProgram(ed)) for (ed.textures) |ts| if (ts.fixed.len > 0) {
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

const SpotPick = struct { idx: u32, d2: f32, bias: f32, outer: f32, range: f32, radius: f32 };

fn frameHook(w: *ecs.World, alpha: f32) void {
    if (w.resource(cam3d.CameraBrain3D) == null) return Render3d.beginFrame(w, .{}, alpha);
    if (!cam3d.brain(w).valid) cam3d.snap(w);
    Render3d.beginFrame(w, cam3d.viewAt(w, alpha), alpha);
}

fn placeAttachments(o: struct { gfx: *gfx.Gfx, assets: *Assets, w: *ecs.World, view: cam3d.View3D, alpha: f32 }) void {
    const gx = o.gfx;
    const w = o.w;
    const view = o.view;
    const alpha = o.alpha;
    if (w.query(.{attach.JointAttachment}).count() == 0) return;
    resolve(w, gx, o.assets);
    const fb = gx.fbSize();
    const aspect = @as(f32, @floatFromInt(@max(fb.w, 1))) / @as(f32, @floatFromInt(@max(fb.h, 1)));
    const fr = Frustum.fromViewProj(view.projection(aspect).mul(view.viewMatrix()));
    attach.apply(w, alpha, &fr);
}

/// How much the context is dimmed: 0 draws it like any entity, 1 as black and white at 40% brightness.
pub const context_dim: f32 = 0.6;

fn sphereReaches(c: Vec3, r: f32, b: Aabb) bool {
    const near = Vec3.v(std.math.clamp(c.x, b.min.x, b.max.x), std.math.clamp(c.y, b.min.y, b.max.y), std.math.clamp(c.z, b.min.z, b.max.z));
    return near.sub(c).lengthSq() <= r * r;
}

// ------------------------------------------------------------------------------ occlusion culling

const Occluder = struct { share: f32, idx: u32, tris: u32 };

fn occluderLess(_: void, a: Occluder, b: Occluder) bool {
    if (a.share != b.share) return a.share > b.share;
    return a.idx < b.idx;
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
    eye: Vec3 = .{},
    prev_eye: Vec3 = .{},
    cuts: u32 = 0,
    reset: bool = false,
};

/// A camera that moves farther than this in one frame, or turns more than `cut_angle`, cuts.
const cut_distance: f32 = 5;
const cut_angle: f32 = 0.9;

/// Frames over which the light of the `ssil` stage fades in after the stage is switched on or added to the graph.
pub const ssil_fade_frames = ssil.fade_frames;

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

const no_gen = std.math.maxInt(u32);
const Pose = struct { cur: Mat4 = Mat4.identity, prev: Mat4 = Mat4.identity, stamp: u32 = 0, gen: u32 = no_gen };

const pal_ident_slots: i32 = anim.max_joints;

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

const Vertex = assets.Vertex;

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

const skin_pose_chunk = 128;

fn skinJobLess(all: []const SkinJob, a: u32, b: u32) bool {
    const x = &all[a];
    const y = &all[b];
    if (x.asset != y.asset) return x.asset.index < y.asset.index;
    if (x.mesh != y.mesh) return x.mesh < y.mesh;
    if (x.wide != y.wide) return !x.wide;
    return x.first < y.first;
}

// ------------------------------------------------------------------------------ GPU resources

const Gpu = struct {
    ready: bool = false,
    // One set per view the editor draws in a frame: a transient resource is written once per frame.
    inst_buf: [view_sets]sg.Buffer = @splat(.{}),
    look_buf: [view_sets]sg.Buffer = @splat(.{}),
    /// Last frame's instance rows of the camera's opaque list; made when temporal antialiasing first needs them.
    prev_buf: [view_sets]sg.Buffer = @splat(.{}),
    light_img: [view_sets]sg.Image = @splat(.{}),
    light_texels: [light_tex_w * light_rows][4]f32 = undefined,
    capture_light_img: [probe.max_captures_per_frame]sg.Image = @splat(.{}),
    capture_light_view: [probe.max_captures_per_frame]sg.View = @splat(.{}),
    capture_texels: [light_tex_w * light_rows][4]f32 = undefined,
    light_view: [view_sets]sg.View = @splat(.{}),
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
    scene_color_fallback: sg.Image = .{},
    scene_color_fallback_view: sg.View = .{},
    scene_depth_fallback: sg.Image = .{},
    scene_depth_fallback_view: sg.View = .{},
    scene_copy_pipe: sg.Pipeline = .{},
    depth_resolve_pipe: sg.Pipeline = .{},
    depth_copy_pipe: sg.Pipeline = .{},
    compute_pipe: sg.Pipeline = .{},
    morph_pipe: sg.Pipeline = .{},
    skin_pipe: sg.Pipeline = .{},
};
const view_sets = gfx.max_views;

const SceneCopyResult = enum { copied, multisampled, size_mismatch };

const SceneCopy = struct {
    w: i32 = 0,
    h: i32 = 0,
    color: sg.Image = .{},
    depth: sg.Image = .{},
    color_att: sg.View = .{},
    depth_att: sg.View = .{},
    color_tex: sg.View = .{},
    depth_tex: sg.View = .{},

    fn resize(sc: *SceneCopy, w: i32, h: i32) void {
        if (sc.w == w and sc.h == h and sc.color.id != 0) return;
        if (sc.color.id != 0) {
            for ([_]sg.View{ sc.color_att, sc.depth_att, sc.color_tex, sc.depth_tex }) |v| sg.destroyView(v);
            sg.destroyImage(sc.color);
            sg.destroyImage(sc.depth);
        }
        sc.* = .{ .w = w, .h = h };
        sc.color = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = .RGBA16F });
        sc.depth = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = w, .height = h, .pixel_format = .R32F });
        sc.color_att = sg.makeView(.{ .color_attachment = .{ .image = sc.color } });
        sc.depth_att = sg.makeView(.{ .color_attachment = .{ .image = sc.depth } });
        sc.color_tex = sg.makeView(.{ .texture = .{ .image = sc.color } });
        sc.depth_tex = sg.makeView(.{ .texture = .{ .image = sc.depth } });
    }
};

const mesh_fade_slot = shd_velocity.UB_sys_fs_fade;

fn usesGameProgram(ed: *const fxm.EffectDesc) bool {
    return !std.mem.eql(u8, ed.programName(), "builtin:pbr");
}

const light_tex_w: i32 = lights_mod.max_lights * lights_mod.texels_per_light;
const probe_row = 1 + decal.max_rows;
const light_rows = probe_row + 1;
comptime {
    std.debug.assert(decal.decals_per_row * decal.texels_per_decal <= light_tex_w);
    std.debug.assert(probe.max_probes * probe.texels_per_probe <= light_tex_w);
    std.debug.assert(probe.max_probes <= cluster.max_per_cluster);
}

// ------------------------------------------------------------------------------ pipelines

const PipeKey = struct {
    kind: enum { depth, depth_mesh, pbr, velocity, velocity_mesh, velocity_sky, ssr_gbuf, terrain, terrain_depth, terrain_velocity, terrain_ssr },
    effect: u16 = 0,
    skinned: bool = false,
    cull: fxm.Cull,
    blend: bool = false,
    blend_mode: fxm.BlendMode = .none,
    shadow: bool = false,
    fade: bool = false,
    cut: bool = false,
    color: sg.PixelFormat = .NONE,
    samples: u8 = 1,
    limiter: bool = false,
    prepassed: bool = false,
};

const Run = struct {
    key: ?PipeKey = null,
    terrain: u16 = no_terrain,
    shared: bool,
    asset: assets.Handle = assets.invalid,
    first_inst: u32 = 0,

    fn of() Run {
        const f = sg.queryFeatures();
        return .{ .shared = f.draw_base_vertex and f.draw_base_instance };
    }

    fn begin(run: *Run, key: PipeKey) bool {
        if (run.key != null and std.meta.eql(run.key.?, key)) return false;
        run.* = .{ .key = key, .shared = run.shared };
        return true;
    }

    fn enter(run: *Run, index: u16) bool {
        if (run.terrain == index) return false;
        run.terrain = index;
        run.asset = assets.invalid;
        return true;
    }

    /// Whether the draw of batch `b` applies its bindings. The chunks of one terrain model after the first share the
    /// bindings of that first chunk where the backend draws from a base vertex and instance: those bindings start the
    /// model's vertices at 0 and the instances at the first chunk's row.
    fn binds(run: *Run, it: *const Item, b: Batch) bool {
        if (it.terrain == no_terrain) return true;
        if (run.shared and run.asset == it.asset) return false;
        run.asset = it.asset;
        run.first_inst = b.first_inst;
        return true;
    }

    fn vertexOffset(run: *const Run, it: *const Item, offset: i32) i32 {
        return if (run.shared and it.terrain != no_terrain) 0 else offset;
    }

    fn draw(run: *const Run, it: *const Item, b: Batch, rg: model_mod.LodRange) void {
        if (!run.shared or it.terrain == no_terrain) return sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
        sg.drawEx(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count), @intCast(it.first_vertex), @intCast(b.first_inst - run.first_inst));
    }
};

/// The depth bias of a draw over the depth the prepass wrote for it, in the depth's smallest steps. The two
/// vertex stages compute the position apart and may round it a few steps apart; the bias keeps the draw from
/// failing its depth test against its own prepass depth.
const prepass_bias: f32 = -4;
const max_prepass_slots = 256;

const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };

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
        l.attrs[7] = .{ .format = .FLOAT2, .offset = @offsetOf(assets.Vertex, "uv1"), .buffer_index = if (o.skinned) 2 else 0 };
        l.attrs[8] = .{ .format = .USHORT4N, .offset = @offsetOf(assets.Vertex, "color"), .buffer_index = if (o.skinned) 2 else 0 };
        if (o.skinned) l.buffers[2].stride = @sizeOf(assets.Vertex);
        l.buffers[look_slot] = .{ .stride = @sizeOf(Look), .step_func = .PER_INSTANCE };
        l.attrs[9] = .{ .format = .FLOAT4, .offset = @offsetOf(Look, "tint"), .buffer_index = look_slot };
        l.attrs[10] = .{ .format = .FLOAT4, .offset = @offsetOf(Look, "params"), .buffer_index = look_slot };
        inst = 4;
    }
    l.attrs[inst] = .{ .format = .FLOAT4, .offset = 0, .buffer_index = 1 };
    l.attrs[inst + 1] = .{ .format = .FLOAT4, .offset = 16, .buffer_index = 1 };
    l.attrs[inst + 2] = .{ .format = .FLOAT4, .offset = 32, .buffer_index = 1 };
    return l;
}

fn velocityMeshLayout(skinned: bool) sg.VertexLayoutState {
    var l = meshLayout(.{ .skinned = skinned, .full = true });
    l.buffers[3] = .{ .stride = 48, .step_func = .PER_INSTANCE };
    l.buffers[4].stride = if (skinned) skin_prev_stride else @sizeOf(assets.Vertex);
    inline for (0..3) |k| l.attrs[11 + k] = .{ .format = .FLOAT4, .offset = @intCast(16 * k), .buffer_index = 3 };
    l.attrs[14] = .{ .format = .FLOAT3, .offset = 0, .buffer_index = 4 };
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
    if (cut) {
        const vb: u8 = if (skinned) 2 else 0;
        l.attrs[7] = .{ .format = .FLOAT2, .offset = @offsetOf(assets.Vertex, "uv"), .buffer_index = vb };
        l.attrs[8] = .{ .format = .FLOAT2, .offset = @offsetOf(assets.Vertex, "uv1"), .buffer_index = vb };
        l.attrs[9] = .{ .format = .USHORT4N, .offset = @offsetOf(assets.Vertex, "color"), .buffer_index = vb };
    }
    if (cut and skinned) l.buffers[2].stride = @sizeOf(assets.Vertex);
    l.attrs[if (cut) 10 else 7] = .{ .format = .FLOAT3, .offset = 0, .buffer_index = 4 };
    if (cut) {
        l.buffers[look_slot] = .{ .stride = @sizeOf(Look), .step_func = .PER_INSTANCE };
        l.attrs[11] = .{ .format = .FLOAT4, .offset = @offsetOf(Look, "tint"), .buffer_index = look_slot };
    }
    return l;
}

// ------------------------------------------------------------------------------ running passes

fn applyViewportTile(gx: *gfx.Gfx, x: i32, y: i32, w: i32, h: i32) void {
    sg.applyViewport(x, y, w, h, gx.origin_top_left);
    sg.applyScissorRect(x, y, w, h, gx.origin_top_left);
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
    for (ed.blocks) |b| for (b.fields) |f| if (std.mem.eql(u8, f.name, name)) {
        var v = [4]f32{ 0, 0, 0, 0 };
        const n = @min(f.default.len, 4);
        @memcpy(v[0..n], f.default[0..n]);
        return v;
    };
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
    out.detail_scale = fieldDefault(o.ed, "detail_scale")[0];
    out.detail_uv = fieldDefault(o.ed, "detail_uv")[0];
    const fade = fieldDefault(o.ed, "detail_fade");
    out.detail_fade = .{ fade[0], fade[1] };
    return out;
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

fn rotationOnly(view_m: Mat4) Mat4 {
    var r = view_m;
    r.m[12] = 0;
    r.m[13] = 0;
    r.m[14] = 0;
    return r;
}

const blend_velocity_alpha: f32 = 0.5;

const VelocityKind = enum { opaque_, masked, blended };

fn testWorld(w: *ecs.World, link: *ecs.RunLink) !void {
    w.* = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 2, .link = link });
    tr.install3D(w);
    cam3d.install(w);
    install(w);
}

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

/// The 3D renderer of a run: a field of `Gfx` (`gx.r3d`).
pub const Render3d = struct {
    settings: Settings = .{},
    stats: Stats = .{},
    /// The counters of the last finished frame (`stats` restarts when a frame is built).
    last_stats: Stats = .{},
    /// Test hook of the rendered checks: the most influences per vertex the skinning shaders read. At 4 a mesh with 8 is drawn
    /// with its first four.
    skin_influence_cap: u8 = 8,
    /// Test hook of the rendered checks: off, the vertices of a terrain do not slide between its levels of detail, so
    /// a chunk pops when it changes level and gaps open where it meets a coarser one.
    terrain_geomorph: bool = true,
    morph_jobs: std.ArrayList(MorphJob) = .empty,
    morph_index: std.AutoHashMapUnmanaged([2]usize, u32) = .empty,
    morph_vertices: u32 = 0,
    morph_set: usize = 0,
    skin_jobs: std.ArrayList(SkinJob) = .empty,
    skin_index: std.AutoHashMapUnmanaged([2]usize, u32) = .empty,
    skin_shared: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    skin_vertices: u32 = 0,
    adding_context: bool = false,
    frame: Frame = .{},
    time_now: f32 = 0,
    time_prev: f32 = 0,
    ents: []EntityDraw = &.{},
    surface_fx: std.ArrayList(SurfaceFx) = .empty,
    instance_hidden: std.ArrayList(bool) = .empty,
    extract_order: std.ArrayList(u64) = .empty,
    extract_counts: ExtractCounts = .{},
    camera_opaque: DrawList = .{},
    camera_transparent: DrawList = .{},
    context_ents: []EntityDraw = &.{},
    context_opaque: DrawList = .{},
    context_transparent: DrawList = .{},
    sun_lists: [max_cascades]DrawList = @splat(.{}),
    spot_lists: [lights_mod.max_spot_shadows]DrawList = @splat(.{}),
    point_lists: [max_point_faces]DrawList = @splat(.{}),
    point_tile: u32 = 512,
    sun_tile: u32 = 2048,
    inst_rows: std.ArrayList([12]f32) = .empty,
    inst_looks: std.ArrayList(Look) = .empty,
    prev_inst_rows: std.ArrayList([12]f32) = .empty,
    prev_pool: std.ArrayList([12]f32) = .empty,
    cluster_view: cluster.View = undefined,
    dropped_instances: bool = false,
    game_world: ?*ecs.World = null,
    game_view: cam3d.View3D = .{},
    game_alpha: f32 = 1,
    context_world: ?*ecs.World = null,
    occ_clip: std.ArrayList(occlusion.Clip) = .empty,
    occ_list: std.ArrayList(Occluder) = .empty,
    taa: Taa = .{},
    taa_saved: [view_sets]Taa = @splat(.{}),
    taa_set: usize = 0,
    reset_epoch: u32 = 0,
    poses: std.ArrayList(Pose) = .empty,
    palettes: ?*anim.FramePalettes = null,
    pal_last_frame: u32 = std.math.maxInt(u32),
    pal_last_epoch: u32 = 0,
    pal_prev_ok: bool = false,
    pal_buf: [view_sets]sg.Buffer = @splat(.{}),
    pal_view: [view_sets]sg.View = @splat(.{}),
    pal_cap: [view_sets]u32 = @splat(0),
    pal_stage: std.ArrayList(anim.Rows) = .empty,
    pal_rest: std.ArrayList(anim.Rows) = .empty,
    pal_rest_at: std.AutoHashMapUnmanaged(assets.Handle, u32) = .empty,
    pal_base_rest: i32 = pal_ident_slots,
    pal_base_cur: i32 = pal_ident_slots,
    pal_base_prev: i32 = pal_ident_slots,
    morph_sets: [view_sets]MorphSet = @splat(.{}),
    /// Off, the velocity pass takes a morphed vertex to have stayed where it is.
    morph_prev_enabled: bool = true,
    /// Off, the blend leaves the normal deltas out.
    morph_normals_enabled: bool = true,
    morph_last: struct { meshes: u32 = 0, vertices: u32 = 0 } = .{},
    skin_prev_none: sg.Buffer = .{},
    skin_prev_none_view: sg.View = .{},
    skin_sets: [view_sets]SkinSet = @splat(.{}),
    skin_last: struct { meshes: u32 = 0, vertices: u32 = 0 } = .{},
    skin_order: std.ArrayList(u32) = .empty,
    gpu: Gpu = .{},
    view_set: usize = 0,
    view_unlit: bool = false,
    pipes: std.ArrayList(PipeEntry) = .empty,
    shader_depth_static: sg.Shader = .{},
    shader_depth_static_fade: sg.Shader = .{},
    shader_vel_static_fade: sg.Shader = .{},
    shader_vel_static: sg.Shader = .{},
    shader_vel_static_cut: sg.Shader = .{},
    shader_vel_sky: sg.Shader = .{},
    shader_ssr_static: sg.Shader = .{},
    shader_pbr_limiter: sg.Shader = .{},
    scene_copies: [view_sets]SceneCopy = @splat(.{}),
    sun_slot: ?u16 = null,
    spot_slot: ?u16 = null,
    point_slot: ?u16 = null,
    sky_stage: bool = false,
    volfog_stage: bool = false,
    sdfgi_stage: bool = false,
    sdfgi_logged: bool = false,
    ssr_stage: bool = false,
    velocity_stage: bool = false,
    gi_statics: std.ArrayList(sdfgi.Static) = .empty,
    gi_patches: std.ArrayList(sdfgi.Patch) = .empty,
    gi_lights: std.ArrayList(lights_mod.Packed) = .empty,
    gi_gathered: bool = false,
    opaque_material: u16 = pl.none_effect,
    transparent_material: u16 = pl.none_effect,
    color_slot_format: sg.PixelFormat = .RGBA16F,
    color_slot_samples: u8 = 1,
    depth_pass_samples: u8 = 1,
    prepass_depth: std.bit_set.Static(max_prepass_slots) = .empty,
    scene_depth: std.bit_set.Static(max_prepass_slots) = .empty,
    ssil_scene_slot: ?u16 = null,
    occlusion: occlusion.Buffer = .{},
    particles: particles.Pipes = .{},
    trails: trail.Pipes = .{},
    ibl: ibl.Pass = .{},
    decal: decal.Atlas = .{},
    probes: probe.Probes = .{},
    probe_gpu: probe.Gpu = .{},
    probe_ents: std.ArrayList(EntityDraw) = .empty,
    probe_masks: std.ArrayList(u8) = .empty,
    probe_lists: [probe.max_captures_per_frame]DrawList = @splat(.{}),
    capture_shadows: [probe.max_captures_per_frame]CaptureShadows = @splat(.{}),
    probe_sun_lists: [probe.max_captures_per_frame]DrawList = @splat(.{}),
    probe_spot_lists: [probe.max_captures_per_frame][lights_mod.max_spot_shadows]DrawList = @splat(@splat(.{})),
    probe_point_lists: [probe.max_captures_per_frame][max_point_faces]DrawList = @splat(@splat(.{})),
    fsr2: fsr2.Shared = .{},
    volfog: volfog.Pass = .{},
    ssr: ssr.Pass = .{},
    ssil: ssil.Pass = .{},
    glow: glow.Pass = .{},
    dof: dof.Pass = .{},
    exposure: exposure.Pass = .{},
    sdfgi: sdfgi.Pass = .{},
    terrains: terrain_draw.Set = .{},
    terrain_frame: u64 = 0,
    shader_terrain: sg.Shader = .{},
    shader_terrain_depth: sg.Shader = .{},
    shader_terrain_velocity: sg.Shader = .{},
    shader_terrain_ssr: sg.Shader = .{},
    smp_terrain_layer: sg.Sampler = .{},
    smp_terrain_grid: sg.Sampler = .{},

    fn skinJob(self: *Render3d, e: *const EntityDraw, mesh_i: u16, morph_job: u32, want_prev: bool) u32 {
        const key = [2]usize{ @intFromPtr(e), mesh_i };
        if (self.skin_index.get(key)) |j| {
            if (want_prev) self.skin_jobs.items[j].want_prev = true;
            return j;
        }
        const asset = self.frame.models.get(e.asset);
        const mesh = &asset.model.meshes[mesh_i];
        var cur_off: u32 = no_palette;
        var cur_rows: []const anim.Rows = &.{};
        var prev_off: u32 = no_palette;
        var prev_rows: []const anim.Rows = &.{};
        var moved = false;
        if (e.anim) |a| {
            const fp = self.palettes.?;
            if (fp.current(a)) |rows| {
                cur_off = a.pal_off;
                cur_rows = rows;
            }
            prev_rows = cur_rows;
            if (self.frame.taa_on and self.pal_prev_ok) if (fp.previous(a)) |rows| {
                if (!std.mem.eql(u8, std.mem.sliceAsBytes(rows), std.mem.sliceAsBytes(cur_rows))) {
                    prev_off = a.pal_prev;
                    prev_rows = rows;
                    moved = true;
                }
            };
        }
        var rest = false;
        if (cur_rows.len == 0 and asset.model.rest_palette.len > 0) {
            cur_rows = asset.model.rest_palette;
            if (!moved) prev_rows = cur_rows;
            const at = self.pal_rest_at.getOrPut(alloc, e.asset) catch @panic("oom");
            if (!at.found_existing) {
                at.value_ptr.* = @intCast(self.pal_rest.items.len);
                self.pal_rest.appendSlice(alloc, cur_rows) catch @panic("oom");
            }
            cur_off = at.value_ptr.*;
            rest = true;
        }
        const wide = self.skin_influence_cap > 4 and mesh.influences() == 8;
        var h = std.hash.Wyhash.init(0x5c1);
        h.update(std.mem.asBytes(&[_]u32{ @bitCast(e.asset), mesh_i, morph_job, @intFromBool(wide) }));
        rowsHash(&h, cur_rows);
        rowsHash(&h, prev_rows);
        const hash = h.final();
        var head: u32 = no_morph;
        if (morph_job == no_morph) {
            if (self.skin_shared.get(hash)) |first| {
                head = first;
                var j = first;
                while (j != no_morph) : (j = self.skin_jobs.items[j].next) {
                    const c = &self.skin_jobs.items[j];
                    if (c.asset == e.asset and c.mesh == mesh_i and c.morph == morph_job and c.wide == wide and std.mem.eql(u8, std.mem.sliceAsBytes(c.cur_rows), std.mem.sliceAsBytes(cur_rows)) and std.mem.eql(u8, std.mem.sliceAsBytes(c.prev_rows), std.mem.sliceAsBytes(prev_rows))) {
                        if (want_prev) c.want_prev = true;
                        self.skin_index.put(alloc, key, j) catch @panic("oom");
                        self.stats.skin_shared += 1;
                        return j;
                    }
                }
            }
        }
        const idx: u32 = @intCast(self.skin_jobs.items.len);
        self.skin_jobs.append(alloc, .{
            .asset = e.asset,
            .mesh = mesh_i,
            .first = self.skin_vertices,
            .count = @intCast(mesh.vertices.len),
            .morph = morph_job,
            .wide = wide,
            .cur_off = cur_off,
            .rest = rest,
            .prev_off = prev_off,
            .cur_rows = cur_rows,
            .prev_rows = prev_rows,
            .moved = moved,
            .want_prev = want_prev,
            .next = head,
        }) catch @panic("oom");
        self.skin_vertices += @intCast(mesh.vertices.len);
        if (morph_job == no_morph) self.skin_shared.put(alloc, hash, idx) catch @panic("oom");
        self.skin_index.put(alloc, key, idx) catch @panic("oom");
        return idx;
    }

    fn morphJob(self: *Render3d, e: *const EntityDraw, mesh_i: u16) u32 {
        const key = [2]usize{ @intFromPtr(e), mesh_i };
        if (self.morph_index.get(key)) |j| return j;
        const asset = self.frame.models.get(e.asset);
        const mesh = &asset.model.meshes[mesh_i];
        const ms = &self.morph_sets[self.morph_set];
        const slot_key = [2]u64{ @as(u64, e.id) | (@as(u64, e.gen) << 32), mesh_i };
        const prev: u32 = if (ms.prev_ok) ms.slots[ms.slot_cur ^ 1].get(slot_key) orelse no_morph else no_morph;
        var job: MorphJob = .{ .asset = e.asset, .mesh = mesh_i, .first = self.morph_vertices, .count = @intCast(mesh.vertices.len), .weights = undefined, .prev_first = prev, .key = slot_key };
        morph.weightsOf(e.morph, mesh, &job.weights);
        ms.slots[ms.slot_cur].put(alloc, slot_key, job.first) catch @panic("oom");
        self.morph_vertices += job.count;
        const idx: u32 = @intCast(self.morph_jobs.items.len);
        self.morph_jobs.append(alloc, job) catch @panic("oom");
        self.morph_index.put(alloc, key, idx) catch @panic("oom");
        return idx;
    }

    fn resolveParts(self: *Render3d, gx: *gfx.Gfx, ents: []EntityDraw) void {
        for (ents) |*e| {
            if (e.hidden.len == 0 or e.terrain != no_terrain) continue;
            const md = &self.frame.models.get(e.asset).model;
            e.hidden_first = @intCast(self.instance_hidden.items.len);
            e.hidden_count = @intCast(md.instances.len);
            for (md.instances) |inst| self.instance_hidden.append(alloc, md.hides(e.hidden, inst.node)) catch @panic("oom");
        }
        if (gx.headless) return;
        for (ents) |*e| {
            if ((e.surfaces.len == 0 and e.material == no_effect) or e.terrain != no_terrain) continue;
            const md = &self.frame.models.get(e.asset).model;
            e.surface_first = @intCast(self.surface_fx.items.len);
            e.surface_count = @intCast(md.materials.len);
            for (0..md.materials.len) |i| {
                const effect = SurfaceMaterial.effectOf(e.surfaces, .{ .gx = gx, .model = md, .surface = i, .default = e.material });
                const blend = if (effect == e.material) e.blend else effect != no_effect and gx.effectDesc(effect).blend != .none;
                const moves = effect != no_effect and usesGameProgram(gx.effectDesc(effect));
                self.surface_fx.append(alloc, .{ .effect = effect, .blend = blend, .occludes = !blend and !moves }) catch @panic("oom");
            }
        }
    }

    fn addEntity(self: *Render3d, list: *DrawList, e: *const EntityDraw, pass: Pass, transparent_list: ?*DrawList) void {
        const asset = self.frame.models.get(e.asset);
        const fade: f32 = switch (pass) {
            .camera => e.fade,
            .shadow => e.shadow_fade,
            .probe => 1,
        };
        const level: u8 = if (pass == .shadow) e.shadow_lod else e.lod;
        const with_prev = self.frame.taa_on and pass == .camera;
        var tris: u64 = 0;
        defer switch (pass) {
            .camera => self.stats.triangles += tris,
            .shadow => self.stats.shadow_triangles += tris,
            .probe => {},
        };
        for (asset.model.instances, 0..) |inst, ii| {
            if (e.hidden_count > 0 and self.instance_hidden.items[e.hidden_first + ii]) continue;
            const mesh = &asset.meshes[inst.mesh];
            if (asset.has_gpu and (mesh.parts[0].ib.id == 0 or (asset.runtime != null and asset.runtime.?.waiting))) continue;
            const mat = e.world.mul(inst.offset);
            const skinned = asset.model.meshes[inst.mesh].skinned();
            const job: u32 = if (asset.model.meshes[inst.mesh].morph != null) self.morphJob(e, @intCast(inst.mesh)) else no_morph;
            const skin: u32 = if (skinned) self.skinJob(e, @intCast(inst.mesh), job, pass == .camera and !self.adding_context) else no_morph;
            for (mesh.prims, 0..) |prim, pi| {
                const fx: SurfaceFx = if (e.surface_count > 0) self.surface_fx.items[e.surface_first + asset.model.meshes[inst.mesh].primitives[pi].material] else .{ .effect = e.material, .blend = e.blend, .occludes = e.material == no_effect };
                const blended = prim.blend or fx.blend;
                if (pass == .shadow and (blended or prim.alpha_cutoff >= 0)) continue;
                if (pass == .probe and blended) continue;
                const target = if (blended and pass == .camera) (transparent_list orelse continue) else list;
                tris += prim.range(level).index_count / 3;
                var prev: u32 = 0;
                if (with_prev) {
                    prev = @intCast(self.prev_pool.items.len);
                    self.prev_pool.append(alloc, if (skinned) rowsOf(e.prev_world) else rowsOf(e.prev_world.mul(inst.offset))) catch @panic("oom");
                }
                target.items.append(alloc, .{
                    .key = makeKey(fx.effect, skinned, e.asset.index, @intCast(inst.mesh), @intCast(pi)) | @intFromBool(e.gi_off) | (if (fade < 1) @as(u64, 2) else 0) | (@as(u64, level) << 4),
                    .dist = e.dist2,
                    .id = e.id,
                    .asset = e.asset,
                    .mesh = @intCast(inst.mesh),
                    .prim = @intCast(pi),
                    .effect = fx.effect,
                    .skinned = skinned,
                    .rows = if (skinned) rowsOf(e.world) else rowsOf(mat),
                    .prev = prev,
                    .gi_off = e.gi_off,
                    .fade = fade,
                    .layers = e.layers,
                    .lod = level,
                    .morph = job,
                    .skin = skin,
                    .terrain = e.terrain,
                    .first_vertex = e.first_vertex,
                    .look = e.look,
                }) catch @panic("oom");
            }
        }
    }

    fn finishList(self: *Render3d, o: struct { list: *DrawList, transparent: bool, with_prev: bool }) void {
        if (o.list.items.items.len == 0) return;
        if (o.transparent) std.sort.pdq(Item, o.list.items.items, {}, itemBackToFront) else std.sort.pdq(Item, o.list.items.items, {}, itemLess);
        var inst_rows = self.inst_rows;
        var inst_looks = self.inst_looks;
        var prev_inst_rows = self.prev_inst_rows;
        defer {
            self.inst_rows = inst_rows;
            self.inst_looks = inst_looks;
            self.prev_inst_rows = prev_inst_rows;
        }
        const prev_pool = self.prev_pool.items;
        const items = o.list.items.items;
        var batches = o.list.batches;
        defer o.list.batches = batches;
        var i: u32 = 0;
        const n: u32 = @intCast(items.len);
        while (i < n) {
            const it = &items[i];
            var j = i + 1;
            if (!it.skinned and !o.transparent and it.fade >= 1 and it.morph == no_morph and it.terrain == no_terrain) {
                while (j < n and items[j].key == it.key and items[j].layers == it.layers) j += 1;
            }
            if (inst_rows.items.len + (j - i) > max_instances) {
                self.dropped_instances = true;
                return;
            }
            const first: u32 = @intCast(inst_rows.items.len);
            const first_prev: u32 = @intCast(prev_inst_rows.items.len);
            for (items[i..j]) |x| {
                inst_rows.append(alloc, x.rows) catch @panic("oom");
                inst_looks.append(alloc, x.look) catch @panic("oom");
                if (o.with_prev) prev_inst_rows.append(alloc, prev_pool[x.prev]) catch @panic("oom");
            }
            batches.append(alloc, .{ .item = i, .count = j - i, .first_inst = first, .first_prev = first_prev }) catch @panic("oom");
            i = j;
        }
    }

    fn gatherLights(self: *Render3d, gx: *gfx.Gfx, worlds: []const *ecs.World, view: cam3d.View3D) void {
        self.frame.sun = null;
        self.frame.n_lights = 0;
        self.frame.n_spot_shadows = 0;
        self.frame.n_point_shadows = 0;
        var n: u32 = 0;
        var spot_ent: [lights_mod.max_spot_shadows]SpotPick = undefined;
        var n_spot: usize = 0;
        var point_pick = shadow.PointPicker{};

        for (worlds) |w| {
            self.gatherFrom(.{ .gfx = gx, .w = w, .view = view, .count = &n, .spot_ent = &spot_ent, .n_spot_p = &n_spot, .point_pick = &point_pick });
        }
        self.finishLights(&spot_ent, n_spot, &point_pick, n);
    }

    fn gatherDecals(self: *Render3d, loaded: *Assets, worlds: []const *ecs.World, view: cam3d.View3D) void {
        self.frame.n_decals = 0;
        if (!self.decal.available(loaded.device)) return;
        const layers = &loaded.decals;
        for (worlds) |w| {
            var it = w.query(.{ decal.Decal, tr.GlobalTransform3D }).chunks();
            while (it.next()) |ch| {
                for (ch.slice(decal.Decal), ch.slice(tr.GlobalTransform3D)) |d, g| {
                    if (!d.enabled) continue;
                    const texs = [4]i32{ layers.of(d.texture_albedo), layers.of(d.texture_normal), layers.of(d.texture_orm), layers.of(d.texture_emission) };
                    if (self.frame.n_decals >= decal.max_decals) continue;
                    const pk = decal.pack(d, Mat4.compose(g.pos, g.rot, g.scale), view.pos, texs) orelse continue;
                    if (!self.frame.frustum.intersectsSphere(Vec3.v(pk.center[0], pk.center[1], pk.center[2]), pk.center[3])) continue;
                    self.frame.decals[self.frame.n_decals] = pk;
                    self.frame.n_decals += 1;
                }
            }
        }
        self.stats.decals = self.frame.n_decals;
    }

    fn gatherEnvironment(self: *Render3d, w: *ecs.World) void {
        self.frame.env = null;
        var it = w.query(.{envm.Environment}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(envm.Environment)) |e| {
                if (e.enabled and self.frame.env == null) self.frame.env = e.toLinear();
            }
        }
        self.frame.n_fog_volumes = 0;
        if (self.frame.env == null) return;
        var vit = w.query(.{ volfog.FogVolume, tr.GlobalTransform3D }).chunks();
        while (vit.next()) |ch| {
            for (ch.slice(volfog.FogVolume), ch.slice(tr.GlobalTransform3D)) |v, g| {
                if (!v.enabled or self.frame.n_fog_volumes >= volfog.max_volumes) continue;
                self.frame.fog_volumes[self.frame.n_fog_volumes] = volfog.packVolume(v, Mat4.compose(g.pos, g.rot, g.scale));
                self.frame.n_fog_volumes += 1;
            }
        }
    }

    fn gatherGi(self: *Render3d, w: *ecs.World, view: cam3d.View3D) void {
        self.gi_statics.clearRetainingCapacity();
        self.gi_patches.clearRetainingCapacity();
        self.gi_lights.clearRetainingCapacity();
        self.gi_gathered = false;
        const e = self.frame.env orelse return;
        if (!self.sdfgi_stage or !e.enabled) return;
        self.gi_gathered = true;
        const models = &(Assets.of(w) orelse return).models;
        var it = w.query(.{ Mesh3D, tr.GlobalTransform3D }).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(Mesh3D), ch.slice(tr.GlobalTransform3D)) |ent, mr, g| {
                if (mr.gi_mode != .static or !mr.visible or mr.rt.failed or !models.alive(mr.rt.asset) or models.madeByGame(mr.rt.asset)) continue;
                const effect = if (mr.rt.material != no_effect) mr.rt.material else self.opaque_material;
                const tint = mr.tint.toLinear();
                self.gi_statics.append(alloc, .{ .id = ent.index, .asset = mr.rt.asset, .world = Mat4.compose(g.pos, g.rot, g.scale), .effect = effect, .surfaces = mr.materials, .hidden = mr.hidden_nodes, .tint = .{ tint.r, tint.g, tint.b } }) catch @panic("oom");
            }
        }
        var tit = self.terrains.of(w);
        while (tit.next()) |t| {
            const en = t.entry;
            if (!en.terrain.visible) continue;
            const wm = en.at.matrix();
            for (en.chunks, 0..) |ch, ci| self.gi_patches.append(alloc, .{
                .id = @as(u63, en.entity.index) << 32 | @as(u32, @intCast(ci)),
                .version = ch.built_frame,
                .world = wm,
                .bounds = ch.bounds.transformed(wm),
                .positions = en.positions.items,
                .albedo = en.albedo.items,
                .indices = en.indices.items[0..en.levels[0].indices],
                .first_vertex = ch.first_vertex,
            }) catch @panic("oom");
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
        for (near.items[0..@min(near.items.len, sdfgi.max_lights)]) |n| self.gi_lights.append(alloc, n.l) catch @panic("oom");
    }

    fn pointShadowsWanted(self: *Render3d, gx: *gfx.Gfx) bool {
        return self.settings.shadows and self.settings.point_shadows and (self.point_slot != null or gx.headless);
    }

    fn gatherFrom(self: *Render3d, o: struct { gfx: *gfx.Gfx, w: *ecs.World, view: cam3d.View3D, count: *u32, spot_ent: *[lights_mod.max_spot_shadows]SpotPick, n_spot_p: *usize, point_pick: *shadow.PointPicker }) void {
        var n = o.count.*;
        var n_spot = o.n_spot_p.*;
        defer {
            o.count.* = n;
            o.n_spot_p.* = n_spot;
        }
        var sit = o.w.query(.{ comps.DirectionalLight3D, tr.GlobalTransform3D }).chunks();
        while (sit.next()) |ch| {
            for (ch.slice(comps.DirectionalLight3D), ch.slice(tr.GlobalTransform3D)) |l, g| {
                if (!l.enabled or self.frame.sun != null) continue;
                const to_sun = sunDirection(g.rot);
                const lin = l.color.toLinear();
                self.frame.sun = .{
                    .to_sun = to_sun,
                    .color = .{ lin.r * l.intensity, lin.g * l.intensity, lin.b * l.intensity },
                    .cascades = if (l.cast_shadows and self.settings.shadows) std.math.clamp(@as(u32, l.cascades), 1, max_cascades) else 0,
                    .depth_bias = l.depth_bias,
                    .normal_bias = l.normal_bias,
                    .fog_energy = l.volumetric_fog_energy,
                    .size = @tan(std.math.degreesToRadians(@max(l.angular_size_deg, 0))),
                    .vp = @splat(Mat4.identity),
                    .far = @splat(0),
                    .texel = @splat(0),
                };
                if (self.frame.sun.?.cascades > 0) self.fitCascades(&self.frame.sun.?, l, o.view);
            }
        }

        const want_point = self.pointShadowsWanted(o.gfx);
        var pit = o.w.query(.{ comps.PointLight3D, tr.GlobalTransform3D }).chunks();
        while (pit.next()) |ch| {
            for (ch.slice(comps.PointLight3D), ch.slice(tr.GlobalTransform3D), ch.entities()) |l, g, ent| {
                if (!l.enabled or n >= lights_mod.max_lights) continue;
                if (!self.lightWanted(g.pos, l.range)) continue;
                self.frame.light_data[n] = lights_mod.packPoint(g.pos, l, -1);
                self.frame.light_cast[n] = .{ .cast = l.cast_shadows, .range = l.range };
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
                if (!self.lightWanted(bs.center, bs.radius)) continue;
                self.frame.light_data[n] = packed_l;
                self.frame.light_cast[n] = .{ .cast = l.cast_shadows, .bias = l.depth_bias, .outer = l.outer_deg, .range = l.range, .radius = l.radius };
                if (l.cast_shadows and self.settings.shadows) {
                    const d2 = g.pos.sub(o.view.pos).lengthSq();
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

    fn lightWanted(self: *Render3d, c: Vec3, r: f32) bool {
        if (self.frame.frustum.intersectsSphere(c, r)) return true;
        for (self.probes.pending()) |j| {
            if (c.sub(j.pos).length() <= r + j.far) return true;
        }
        return false;
    }

    fn buildProbeLists(self: *Render3d, gx: *gfx.Gfx, w: *ecs.World) void {
        for (&self.probe_lists) |*l| l.reset();
        for (&self.probe_sun_lists) |*l| l.reset();
        for (&self.probe_spot_lists) |*ls| for (ls) |*l| l.reset();
        for (&self.probe_point_lists) |*ls| for (ls) |*l| l.reset();
        self.probe_ents.clearRetainingCapacity();
        self.probe_masks.clearRetainingCapacity();
        const captures = self.probes.pending();
        if (captures.len == 0 or gx.headless) return;
        var shadowed = false;
        for (captures, 0..) |j, k| {
            self.capture_shadows[k] = self.planCaptureShadows(gx, j);
            const cs = &self.capture_shadows[k];
            if (cs.sun or cs.n_spot > 0 or cs.n_point > 0) shadowed = true;
        }
        var it = w.query(.{ Mesh3D, tr.GlobalTransform3D }).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(Mesh3D), ch.slice(tr.GlobalTransform3D)) |ent, mr, g| {
                if (!self.frame.models.alive(mr.rt.asset)) continue;
                const asset = self.frame.models.get(mr.rt.asset);
                const wm = Mat4.compose(g.pos, g.rot, g.scale);
                const shown = asset.model.shownBounds(mr.hidden_nodes);
                if (shown.isEmpty()) continue;
                var b = shown.transformed(wm);
                if (asset.skinned()) {
                    const ex = b.extents().scale(0.3);
                    b.min = b.min.sub(ex);
                    b.max = b.max.add(ex);
                }
                var mask: u8 = 0;
                if (mr.visible) for (captures, 0..) |j, k| {
                    if ((mr.layers & j.mask) != 0 and sphereReaches(j.pos, j.far, b)) mask |= @as(u8, 1) << @intCast(k);
                };
                const cast = mr.cast_shadows and shadowed;
                if (mask == 0 and !cast) continue;
                const a = w.get(Animator3D, ent);
                self.probe_ents.append(alloc, .{
                    .asset = mr.rt.asset,
                    .material = mr.rt.material,
                    .blend = mr.rt.blend,
                    .surfaces = mr.materials,
                    .hidden = mr.hidden_nodes,
                    .id = ent.index,
                    .gen = ent.generation,
                    .world = wm,
                    .bounds = b,
                    .dist2 = b.center().sub(captures[if (mask == 0) 0 else @ctz(mask)].pos).lengthSq(),
                    .anim = if (asset.skinned()) a else null,
                    .cast = cast,
                    .visible = mask != 0,
                    .prev_world = wm,
                    .gi_off = mr.gi_mode == .disabled,
                    .layers = mr.layers,
                    .lod = asset.finest_lod,
                    .shadow_lod = asset.finest_lod,
                    .morph = w.get(morph.MorphWeights, ent),
                }) catch @panic("oom");
                self.probe_masks.append(alloc, mask) catch @panic("oom");
            }
        }
        var tit = self.terrains.of(w);
        while (tit.next()) |t| {
            const en = t.entry;
            const tc = en.terrain;
            const wm = en.at.matrix();
            const eye = self.frame.view.pos;
            for (en.chunks) |ch| {
                const b = ch.bounds.transformed(wm);
                var mask: u8 = 0;
                if (tc.visible) for (captures, 0..) |j, k| {
                    if ((tc.render_layers & j.mask) != 0 and sphereReaches(j.pos, j.far, b)) mask |= @as(u8, 1) << @intCast(k);
                };
                const cast = tc.cast_shadows and shadowed;
                if (mask == 0 and !cast) continue;
                const level = en.levelOf(eye, b);
                self.probe_ents.append(alloc, .{
                    .asset = en.pages.items[ch.page].model,
                    .material = no_effect,
                    .id = en.entity.index,
                    .gen = en.entity.generation,
                    .world = wm,
                    .bounds = b,
                    .dist2 = b.center().sub(captures[if (mask == 0) 0 else @ctz(mask)].pos).lengthSq(),
                    .anim = null,
                    .cast = cast,
                    .visible = mask != 0,
                    .prev_world = wm,
                    .layers = tc.render_layers,
                    .lod = level,
                    .shadow_lod = level,
                    .terrain = t.index,
                    .first_vertex = ch.page_vertex,
                }) catch @panic("oom");
                self.probe_masks.append(alloc, mask) catch @panic("oom");
            }
        }
        self.resolveParts(gx, self.probe_ents.items);
        for (self.probe_ents.items, self.probe_masks.items) |*e, mask| {
            for (0..captures.len) |k| {
                if (mask & (@as(u8, 1) << @intCast(k)) != 0) self.addEntity(&self.probe_lists[k], e, .probe, null);
                if (e.cast) self.addCaptureCaster(e, k);
            }
        }
        for (0..captures.len) |k| {
            self.finishList(.{ .list = &self.probe_lists[k], .transparent = false, .with_prev = false });
            self.finishList(.{ .list = &self.probe_sun_lists[k], .transparent = false, .with_prev = false });
            for (&self.probe_spot_lists[k]) |*l| self.finishList(.{ .list = l, .transparent = false, .with_prev = false });
            for (&self.probe_point_lists[k]) |*l| self.finishList(.{ .list = l, .transparent = false, .with_prev = false });
        }
    }

    fn planCaptureShadows(self: *Render3d, gx: *gfx.Gfx, j: probe.Job) CaptureShadows {
        var cs: CaptureShadows = .{};
        if (self.frame.sun) |sun| if (sun.cascades > 0 and self.sun_slot != null) {
            const c = shadow.Cascade.around(.{ .center = j.pos, .radius = j.radius, .dir = sun.to_sun.neg(), .resolution = @floatFromInt(self.sun_tile), .caster_extension = 80 });
            cs.sun = true;
            cs.sun_vp = c.view_proj;
            cs.sun_texel = c.texel;
        };
        const Near = struct { d2: f32, i: u32 };
        var spots: [lights_mod.max_spot_shadows]Near = undefined;
        var points: [lights_mod.max_point_shadows]Near = undefined;
        var n_spot: usize = 0;
        var n_point: usize = 0;
        const want_spot = self.settings.shadows and self.spot_slot != null;
        const want_point = self.pointShadowsWanted(gx);
        for (self.frame.light_data[0..self.frame.n_lights], self.frame.light_cast[0..self.frame.n_lights], 0..) |l, lc, i| {
            if (!lc.cast) continue;
            const spot = l.color_kind[3] > 0.5;
            if ((spot and !want_spot) or (!spot and !want_point)) continue;
            const bs = lights_mod.boundingSphere(l);
            if (!sphereReaches(bs.center, bs.radius, j.box)) continue;
            const cand = Near{ .d2 = bs.center.sub(j.pos).lengthSq(), .i = @intCast(i) };
            const list: []Near = if (spot) &spots else &points;
            const n: *usize = if (spot) &n_spot else &n_point;
            if (n.* < list.len) {
                list[n.*] = cand;
                n.* += 1;
                continue;
            }
            var worst: usize = 0;
            for (list, 0..) |x, k| if (x.d2 > list[worst].d2) {
                worst = k;
            };
            if (cand.d2 < list[worst].d2) list[worst] = cand;
        }
        for (spots[0..n_spot], 0..) |sp, slot| {
            const l = self.frame.light_data[sp.i];
            const lc = self.frame.light_cast[sp.i];
            const pos = Vec3.v(l.pos_range[0], l.pos_range[1], l.pos_range[2]);
            const dir = Vec3.v(l.dir_cos_outer[0], l.dir_cos_outer[1], l.dir_cos_outer[2]);
            cs.spot_light[slot] = sp.i;
            cs.spot_vp[slot] = shadow.spotMatrix(pos, dir, lc.outer, lc.range);
            cs.spot_bias[slot] = lc.bias;
            const fov = std.math.degreesToRadians(@min(2 * lc.outer + 4, 170));
            cs.spot_nf[slot] = .{ @max(0.05, lc.range * 0.01), lc.range, @max(lc.radius, 0), @tan(fov * 0.5) };
        }
        cs.n_spot = @intCast(n_spot);
        for (points[0..n_point], 0..) |pt, slot| {
            const l = self.frame.light_data[pt.i];
            const pos = Vec3.v(l.pos_range[0], l.pos_range[1], l.pos_range[2]);
            cs.point_light[slot] = pt.i;
            for (0..shadow.faces_per_light) |f| cs.point_vp[slot][f] = shadow.pointMatrix(pos, @intCast(f), l.pos_range[3], self.point_tile);
        }
        cs.n_point = @intCast(n_point);
        return cs;
    }

    fn addCaptureCaster(self: *Render3d, e: *const EntityDraw, k: usize) void {
        const cs = &self.capture_shadows[k];
        if (cs.sun and Frustum.fromViewProj(cs.sun_vp).intersectsAabb(e.bounds)) self.addEntity(&self.probe_sun_lists[k], e, .shadow, null);
        for (0..cs.n_spot) |s| {
            if (Frustum.fromViewProj(cs.spot_vp[s]).intersectsAabb(e.bounds)) self.addEntity(&self.probe_spot_lists[k][s], e, .shadow, null);
        }
        for (0..cs.n_point) |s| {
            const l = self.frame.light_data[cs.point_light[s]];
            if (!sphereReaches(Vec3.v(l.pos_range[0], l.pos_range[1], l.pos_range[2]), l.pos_range[3], e.bounds)) continue;
            for (0..shadow.faces_per_light) |f| {
                if (Frustum.fromViewProj(cs.point_vp[s][f]).intersectsAabb(e.bounds)) self.addEntity(&self.probe_point_lists[k][s * shadow.faces_per_light + f], e, .shadow, null);
            }
        }
    }

    fn finishLights(self: *Render3d, spot_ent: *const [lights_mod.max_spot_shadows]SpotPick, n_spot: usize, point_pick: *const shadow.PointPicker, n: u32) void {
        self.frame.n_lights = n;
        for (point_pick.picked(), 0..) |c, slot| {
            const pk = &self.frame.light_data[c.light];
            pk.cos_inner_shadow[1] = @floatFromInt(slot);
            const pos = Vec3.v(pk.pos_range[0], pk.pos_range[1], pk.pos_range[2]);
            const range = pk.pos_range[3];
            self.frame.point_pos[slot] = pos;
            self.frame.point_range[slot] = range;
            for (0..shadow.faces_per_light) |f| {
                self.frame.point_vp[slot][f] = shadow.pointMatrix(pos, @intCast(f), range, self.point_tile);
                self.frame.point_face_on[slot][f] = shadow.pointFaceInView(self.frame.frustum, pos, @intCast(f), range);
            }
        }
        self.frame.n_point_shadows = @intCast(point_pick.picked().len);
        for (spot_ent[0..n_spot], 0..) |s, slot| {
            const pk = &self.frame.light_data[s.idx];
            pk.cos_inner_shadow[1] = @floatFromInt(slot);
            const pos = Vec3.v(pk.pos_range[0], pk.pos_range[1], pk.pos_range[2]);
            const dir = Vec3.v(pk.dir_cos_outer[0], pk.dir_cos_outer[1], pk.dir_cos_outer[2]);
            self.frame.spot_vp[slot] = shadow.spotMatrix(pos, dir, s.outer, s.range);
            self.frame.spot_bias[slot] = s.bias;
            const fov = std.math.degreesToRadians(@min(2 * s.outer + 4, 170));
            self.frame.spot_nf[slot] = .{ @max(0.05, s.range * 0.01), s.range, @max(s.radius, 0), @tan(fov * 0.5) };
        }
        self.frame.n_spot_shadows = @intCast(n_spot);
    }

    fn fitCascades(self: *Render3d, sun: *Sun, l: comps.DirectionalLight3D, view: cam3d.View3D) void {
        const near = view.near;
        const far = @min(l.shadow_distance, view.far);
        var splits: [max_cascades + 1]f32 = undefined;
        shadow.splits(near, far, sun.cascades, l.split_lambda, &splits);
        const half_y: f32 = if (view.ortho) view.ortho_half_h else @tan(view.fov * 0.5);
        const cam = shadow.CameraFrustum{ .world = view.worldMatrix(), .half_x = half_y * self.frame.aspect, .half_y = half_y, .ortho = view.ortho };
        const travel = sun.to_sun.neg();
        for (0..sun.cascades) |i| {
            const c = (cam).fitCascade(.{ .z_near = splits[i], .z_far = splits[i + 1], .dir = travel, .resolution = @floatFromInt(self.sun_tile), .caster_extension = 80 });
            sun.vp[i] = c.view_proj;
            sun.far[i] = splits[i + 1];
            sun.texel[i] = c.texel;
        }
    }

    /// Builds everything the passes of this frame draw from `view`. The render hook of `install` does it once per
    /// frame; a check that builds a frame outside the app loop calls it itself.
    pub fn beginFrame(w: *ecs.World, view: cam3d.View3D, alpha: f32) void {
        const gx = gfx.Gfx.of(w) orelse return;
        const self = &gx.r3d;
        self.game_world = w;
        self.game_view = view;
        self.game_alpha = alpha;
        const loaded = Assets.of(w) orelse return;
        loaded.models.syncLod();
        placeAttachments(.{ .gfx = gx, .assets = loaded, .w = w, .view = view, .alpha = alpha });
        particles.Emitters.of(w).beginFrame(gx, w, alpha);
        self.taa.frame_no +%= 1;
        self.time_prev = self.time_now;
        self.time_now = gx.time;
        anim_lod.beginFrame(w);
        self.buildFrame(.{ .w = w, .view = view, .alpha = alpha });
    }

    /// A world that an editor's Scene view draws around the game's: its models dimmed by `context_dim`,
    /// its lights and sun lighting everything the view shows. It is never ticked and has no part in the
    /// game's draw lists, so the game's own view (set 0) and a build without an editor never see it.
    /// Pass null to take it away. The world must outlive the frames that draw it.
    pub fn setContext(self: *Render3d, w: ?*ecs.World) void {
        self.context_world = w;
    }

    /// Draw items the last frame built from the context world (camera lists only).
    pub fn contextDraws(self: *Render3d) usize {
        return self.context_opaque.items.items.len + self.context_transparent.items.items.len;
    }

    /// Draw items the last frame built from the game's own world, for the camera.
    pub fn cameraDraws(self: *Render3d) usize {
        return self.camera_opaque.items.items.len + self.camera_transparent.items.items.len;
    }

    /// An editor view with a 3D scene: builds the frame for `view` (null: the game's camera) at the size of
    /// the image `Gfx.fbSize` says, and uploads it into the resources of view `set`. Before the first
    /// `beginFrame`, or without a 3D world, it does nothing. With `unlit` the view shows `Debug.unlit` whatever
    /// `settings.debug` says.
    pub fn prepareView(self: *Render3d, o: struct { gfx: *gfx.Gfx, set: usize, view: ?cam3d.View3D, unlit: bool = false }) void {
        const gx = o.gfx;
        const set = o.set;
        const view = o.view;
        self.view_unlit = o.unlit;
        const w = self.game_world orelse return;
        const loaded = Assets.of(w) orelse return;
        self.view_set = set;
        placeAttachments(.{ .gfx = gx, .assets = loaded, .w = w, .view = view orelse self.game_view, .alpha = self.game_alpha });
        self.buildFrame(.{ .w = w, .view = view orelse self.game_view, .alpha = self.game_alpha, .context = if (set == gfx.scene_view_set) self.context_world else null, .set = set });
        self.uploadFrame(gx);
    }

    fn extract(self: *Render3d, o: struct { gfx: *gfx.Gfx, w: *ecs.World, buf: *[]EntityDraw, view: cam3d.View3D, alpha: f32 }) struct { all: usize, drawn: u32 } {
        const gx = o.gfx;
        const w = o.w;
        const buf = o.buf;
        const view = o.view;
        const alpha = o.alpha;
        const q = w.query(.{ *Mesh3D, tr.GlobalTransform3D, ?tr.PrevTransform3D, ?*Animator3D, ?morph.MorphWeights });
        var chunk_count: usize = 0;
        var tit = self.terrains.of(w);
        while (tit.next()) |t| chunk_count += t.entry.chunks.len;
        const total: usize = q.count() + chunk_count;
        if (buf.len < total) {
            if (buf.len > 0) alloc.free(buf.*);
            buf.* = alloc.alloc(EntityDraw, @max(total * 2, 64)) catch @panic("oom");
        }
        const counts = &self.extract_counts;
        counts.ents.store(0, .monotonic);
        counts.range_culled.store(0, .monotonic);
        counts.shadow_culled.store(0, .monotonic);
        const fb_h: f32 = @floatFromInt(@max(gx.fbSize().h, 1));
        const lod_ortho = view.ortho;
        const lod_px = if (lod_ortho) fb_h / (2 * view.ortho_half_h) else fb_h / (2 * @tan(view.fov * 0.5));
        q.parEachCtx(CullCtx{ .tight_bounds = anim_lod.Settings.of(w).skip_hidden, .lod_px = lod_px, .lod_ortho = lod_ortho, .out = buf.ptr, .cap = @intCast(buf.len), .n = &counts.ents, .fr = self.frame.frustum, .eye = view.pos, .alpha = alpha, .world = w, .range_culled = &counts.range_culled, .shadow_culled = &counts.shadow_culled, .models = self.frame.models, .lod = &self.frame.lod }, cullOne);
        const n: u32 = self.addTerrainDraws(.{ .w = w, .buf = buf.*, .n = @min(counts.ents.load(.monotonic), @as(u32, @intCast(buf.len))), .eye = view.pos });
        self.stats.range_culled += counts.range_culled.load(.monotonic);
        self.stats.shadow_culled += counts.shadow_culled.load(.monotonic);
        self.extract_order.resize(alloc, n) catch @panic("oom");
        const order = self.extract_order.items;
        const drawn = buf.*[0..n];
        for (drawn, order, 0..) |e, *key, i| key.* = (@as(u64, e.id) << 32) | i;
        std.sort.pdq(u64, order, {}, std.sort.asc(u64));
        for (0..n) |start| {
            if (@as(u32, @truncate(order[start])) == start) continue;
            const first = drawn[start];
            var at = start;
            while (true) {
                const from: u32 = @truncate(order[at]);
                order[at] = at;
                if (from == start) break;
                drawn[at] = drawn[from];
                at = from;
            }
            drawn[at] = first;
        }
        return .{ .all = total, .drawn = n };
    }

    fn addTerrainDraws(self: *Render3d, o: struct { w: *ecs.World, buf: []EntityDraw, n: u32, eye: Vec3 }) u32 {
        var n = o.n;
        var it = self.terrains.of(o.w);
        while (it.next()) |t| {
            const en = t.entry;
            const tc = en.terrain;
            if (!tc.visible and !tc.cast_shadows) continue;
            const wm = en.at.matrix();
            for (en.chunks) |ch| {
                const b = ch.bounds.transformed(wm);
                const vis = tc.visible and self.frame.frustum.intersectsAabb(b);
                if (!vis and !tc.cast_shadows) continue;
                if (n >= o.buf.len) return n;
                const level = en.levelOf(o.eye, b);
                o.buf[n] = .{
                    .asset = en.pages.items[ch.page].model,
                    .material = no_effect,
                    .id = en.entity.index,
                    .gen = en.entity.generation,
                    .world = wm,
                    .bounds = b,
                    .dist2 = b.center().sub(o.eye).lengthSq(),
                    .anim = null,
                    .cast = tc.cast_shadows,
                    .visible = vis,
                    .prev_world = wm,
                    .layers = tc.render_layers,
                    .lod = level,
                    .shadow_lod = level,
                    .terrain = t.index,
                    .first_vertex = ch.page_vertex,
                };
                n += 1;
            }
        }
        return n;
    }

    fn addPointCasters(self: *Render3d, e: *const EntityDraw, frusta: *const [max_point_faces]Frustum) bool {
        var used = false;
        for (0..self.frame.n_point_shadows) |s| {
            if (!sphereReaches(self.frame.point_pos[s], self.frame.point_range[s], e.bounds)) continue;
            for (0..shadow.faces_per_light) |f| {
                const i = s * shadow.faces_per_light + f;
                if (self.frame.point_face_on[s][f] and frusta[i].intersectsAabb(e.bounds)) {
                    self.addEntity(&self.point_lists[i], e, .shadow, null);
                    used = true;
                }
            }
        }
        return used;
    }

    fn buildFrame(self: *Render3d, o: struct { w: *ecs.World, view: cam3d.View3D, alpha: f32, context: ?*ecs.World = null, set: usize = 0 }) void {
        const w = o.w;
        const view = o.view;
        const alpha = o.alpha;
        const ctx = o.context;
        const set = o.set;
        const z = prof.zone("render3d.extract");
        defer z.end();
        const gx = gfx.Gfx.of(w) orelse return;
        const loaded = Assets.of(w) orelse return;
        resolve(w, gx, loaded);
        self.palettes = anim.FramePalettes.of(w);
        const fb = gx.fbSize();
        self.frame.aspect = @as(f32, @floatFromInt(@max(fb.w, 1))) / @as(f32, @floatFromInt(@max(fb.h, 1)));
        self.frame.view = view;
        self.frame.view_m = view.viewMatrix();
        self.frame.proj = view.projection(self.frame.aspect);
        self.frame.vp = self.frame.proj.mul(self.frame.view_m);
        self.frame.vp_still = self.frame.vp;
        self.frame.taa_on = false;
        self.frame.jitter = .{ 0, 0 };
        self.selectTaa(set);
        if (gx.taaConfig()) |cfg| {
            if (set == gfx.game_view_set or !cfg.fsr2) self.beginTaa(w, view, cfg) else self.endTaa();
        } else self.endTaa();
        self.frame.frustum = Frustum.fromViewProj(self.frame.vp_still);
        self.frame.ready = true;
        self.prepass_depth = .empty;
        self.scene_depth = .empty;
        self.last_stats = self.stats;
        self.stats = .{};
        self.probes.plan(.{ .w = w, .eye = view.pos, .frame = self.taa.frame_no, .headless = gx.headless });
        self.stats.reflection_probes = self.probes.n_packed;
        self.stats.probe_captures = self.probes.n_jobs;

        if (ctx) |cw| {
            resolve(cw, gx, loaded);
            self.gatherLights(gx, &.{ w, cw }, view);
        } else self.gatherLights(gx, &.{w}, view);
        self.frame.assets = loaded;
        self.frame.models = loaded.models.table();
        self.frame.lod = loaded.models.lod;
        self.gatherDecals(loaded, if (ctx) |cw| &.{ w, cw } else &.{w}, view);
        self.gatherEnvironment(w);

        self.terrain_frame += 1;
        const device = loaded.device and !gx.headless;
        self.terrains.sync(.{ .w = w, .loaded = loaded, .frame = self.terrain_frame, .device = device });
        if (ctx) |cw| self.terrains.sync(.{ .w = cw, .loaded = loaded, .frame = self.terrain_frame, .device = device });
        self.frame.models = loaded.models.table();
        self.gatherGi(w, view);
        self.surface_fx.clearRetainingCapacity();
        self.instance_hidden.clearRetainingCapacity();
        const total = self.extract(.{ .gfx = gx, .w = w, .buf = &self.ents, .view = view, .alpha = alpha });
        const n_ents = total.drawn;
        self.resolveParts(gx, self.ents[0..n_ents]);
        self.stats.entities = @intCast(total.all);
        if (self.frame.taa_on) self.trackPoses(self.ents[0..n_ents]);
        if (self.settings.occlusion_culling) self.cullOccluded(self.ents[0..n_ents]);
        const ctx_drawn: u32 = if (ctx) |cw| self.extract(.{ .gfx = gx, .w = cw, .buf = &self.context_ents, .view = view, .alpha = alpha }).drawn else 0;
        self.resolveParts(gx, self.context_ents[0..ctx_drawn]);

        self.inst_rows.clearRetainingCapacity();
        self.inst_looks.clearRetainingCapacity();
        self.prev_inst_rows.clearRetainingCapacity();
        self.prev_pool.clearRetainingCapacity();
        self.morphBegin(set);
        self.skinBegin();
        self.dropped_instances = false;
        self.camera_opaque.reset();
        self.camera_transparent.reset();
        self.context_opaque.reset();
        self.context_transparent.reset();
        for (&self.sun_lists) |*l| l.reset();
        for (&self.spot_lists) |*l| l.reset();
        for (&self.point_lists) |*l| l.reset();

        var sun_frusta: [max_cascades]Frustum = undefined;
        const n_casc: usize = if (self.frame.sun) |s| s.cascades else 0;
        for (0..n_casc) |i| sun_frusta[i] = Frustum.fromViewProj(self.frame.sun.?.vp[i]);
        var spot_frusta: [lights_mod.max_spot_shadows]Frustum = undefined;
        for (0..self.frame.n_spot_shadows) |i| spot_frusta[i] = Frustum.fromViewProj(self.frame.spot_vp[i]);
        var point_frusta: [max_point_faces]Frustum = undefined;
        for (0..self.frame.n_point_shadows) |s| for (0..shadow.faces_per_light) |f| {
            point_frusta[s * shadow.faces_per_light + f] = Frustum.fromViewProj(self.frame.point_vp[s][f]);
        };

        const n_spot: usize = self.frame.n_spot_shadows;
        const any_point = self.frame.n_point_shadows > 0;
        var visible: u32 = 0;
        var faded: u32 = 0;
        for (self.ents[0..n_ents]) |*e| {
            var used = false;
            if (e.visible) {
                self.addEntity(&self.camera_opaque, e, .camera, &self.camera_transparent);
                visible += 1;
                if (e.fade < 1) faded += 1;
                used = true;
            }
            if (e.cast) {
                for (0..n_casc) |i| if (sun_frusta[i].intersectsAabb(e.bounds)) {
                    self.addEntity(&self.sun_lists[i], e, .shadow, null);
                    used = true;
                };
                for (0..n_spot) |i| if (spot_frusta[i].intersectsAabb(e.bounds)) {
                    self.addEntity(&self.spot_lists[i], e, .shadow, null);
                    used = true;
                };
                if (any_point and self.addPointCasters(e, &point_frusta)) used = true;
            }
            if (used) if (e.anim_mut) |am| anim_lod.markDrawn(w, am);
        }
        self.stats.visible += visible;
        self.stats.faded += faded;
        anim_lod.State.of(w).catchUp(w);
        self.adding_context = true;
        defer self.adding_context = false;
        for (self.context_ents[0..ctx_drawn]) |*e| {
            if (e.visible) self.addEntity(&self.context_opaque, e, .camera, &self.context_transparent);
            if (!e.cast) continue;
            for (0..n_casc) |i| if (sun_frusta[i].intersectsAabb(e.bounds)) self.addEntity(&self.sun_lists[i], e, .shadow, null);
            for (0..self.frame.n_spot_shadows) |i| if (spot_frusta[i].intersectsAabb(e.bounds)) self.addEntity(&self.spot_lists[i], e, .shadow, null);
            _ = self.addPointCasters(e, &point_frusta);
        }
        self.buildProbeLists(gx, w);
        self.finishList(.{ .list = &self.camera_opaque, .transparent = false, .with_prev = self.frame.taa_on });
        self.finishList(.{ .list = &self.camera_transparent, .transparent = true, .with_prev = self.frame.taa_on });
        self.finishList(.{ .list = &self.context_opaque, .transparent = false, .with_prev = false });
        self.finishList(.{ .list = &self.context_transparent, .transparent = true, .with_prev = false });
        for (0..n_casc) |i| self.finishList(.{ .list = &self.sun_lists[i], .transparent = false, .with_prev = false });
        for (0..self.frame.n_spot_shadows) |i| self.finishList(.{ .list = &self.spot_lists[i], .transparent = false, .with_prev = false });
        self.stats.point_lights = self.frame.n_point_shadows;
        for (0..self.frame.n_point_shadows * shadow.faces_per_light) |i| {
            self.finishList(.{ .list = &self.point_lists[i], .transparent = false, .with_prev = false });
            if (self.point_lists[i].items.items.len > 0) self.stats.point_faces += 1;
        }
        if (self.dropped_instances) log.warn("render3d: more than {d} instances in a frame, the rest are not drawn\n", .{max_instances});
        self.stats.lights = self.frame.n_lights;
        self.stats.skin_meshes = @intCast(self.skin_jobs.items.len);
        self.stats.skin_vertices = self.skin_vertices;

        const half_y: f32 = if (view.ortho) view.ortho_half_h else @tan(view.fov * 0.5);
        self.cluster_view = .{ .view = self.frame.view_m, .near = view.near, .far = view.far, .half_x = half_y * self.frame.aspect, .half_y = half_y, .ortho = view.ortho };
    }

    fn occluderTriangles(self: *Render3d, e: *const EntityDraw) u32 {
        if (!e.visible or e.fade < 1 or e.terrain != no_terrain) return 0;
        if (e.surface_count == 0 and (e.material != no_effect or e.surfaces.len > 0)) return 0;
        const asset = self.frame.models.get(e.asset);
        if (asset.skinned()) return 0;
        for (asset.model.meshes) |mesh| if (mesh.morph != null) return 0;
        var n: u32 = 0;
        for (asset.model.instances, 0..) |inst, ii| {
            if (e.hidden_count > 0 and self.instance_hidden.items[e.hidden_first + ii]) continue;
            for (asset.meshes[inst.mesh].prims, asset.model.meshes[inst.mesh].primitives) |prim, range| {
                if (!self.primOccludes(e, prim, range)) continue;
                n += prim.index_count / 3;
            }
        }
        return n;
    }

    fn primOccludes(self: *const Render3d, e: *const EntityDraw, prim: assets.Prim, range: model_mod.Primitive) bool {
        if (prim.blend or prim.alpha_cutoff >= 0) return false;
        return e.surface_count == 0 or self.surface_fx.items[e.surface_first + range.material].occludes;
    }

    fn rasteriseOccluder(self: *Render3d, e: *const EntityDraw, vp: Mat4) void {
        const asset = self.frame.models.get(e.asset);
        const occ = &self.occlusion;
        for (asset.model.instances, 0..) |inst, ii| {
            if (e.hidden_count > 0 and self.instance_hidden.items[e.hidden_first + ii]) continue;
            const mesh = &asset.model.meshes[inst.mesh];
            const mvp = vp.mul(e.world.mul(inst.offset));
            self.occ_clip.resize(alloc, mesh.vertices.len) catch @panic("oom");
            const clip = self.occ_clip.items;
            for (mesh.vertices, clip) |vtx, *out| {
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
            for (asset.meshes[inst.mesh].prims, mesh.primitives) |prim, range| {
                if (!self.primOccludes(e, prim, range)) continue;
                const side: occlusion.Side = if (prim.double_sided) .both else .back;
                const idx = mesh.indices[range.first_index..][0..range.index_count];
                var t: usize = 0;
                while (t + 2 < idx.len) : (t += 3) {
                    occ.triangle(clip[idx[t]], clip[idx[t + 1]], clip[idx[t + 2]], side);
                }
            }
        }
    }

    fn cullOccluded(self: *Render3d, list: []EntityDraw) void {
        const z = prof.zone("render3d.occlusion");
        defer z.end();
        const w: u32 = std.math.clamp(self.settings.occlusion_width, 32, 2048);
        const h: u32 = @max(@as(u32, @intFromFloat(@ceil(@as(f32, @floatFromInt(w)) / self.frame.aspect))), 1);
        self.occlusion.begin(w, h, self.frame.view.ortho);
        const vp = self.frame.vp_still;
        self.occ_list.clearRetainingCapacity();
        for (list, 0..) |*e, i| {
            const tris = self.occluderTriangles(e);
            if (tris == 0) continue;
            const share = self.occlusion.screenShare(self.occlusion.projectBox(vp, e.bounds));
            if (share < self.settings.occlusion_min_screen_share) continue;
            self.occ_list.append(alloc, .{ .share = share, .idx = @intCast(i), .tris = tris }) catch @panic("oom");
        }
        std.sort.pdq(Occluder, self.occ_list.items, {}, occluderLess);
        var left = self.settings.occlusion_triangles;
        for (self.occ_list.items) |o| {
            if (o.tris > left) continue;
            left -= o.tris;
            self.rasteriseOccluder(&list[o.idx], vp);
            self.stats.occluders += 1;
            self.stats.occluder_triangles += o.tris;
        }
        if (self.stats.occluders == 0) return;
        self.occlusion.finish();
        for (list) |*e| {
            if (!e.visible) continue;
            if (self.occlusion.occluded(vp, e.bounds)) {
                e.visible = false;
                self.stats.occlusion_culled += 1;
            }
        }
    }

    fn selectTaa(self: *Render3d, set: usize) void {
        if (set == self.taa_set) return;
        const n = self.taa.frame_no;
        self.taa_saved[self.taa_set] = self.taa;
        self.taa = self.taa_saved[set];
        self.taa.frame_no = n;
        self.taa_set = set;
    }

    fn taaOf(self: *Render3d, set: usize) *Taa {
        return if (set == self.taa_set) &self.taa else &self.taa_saved[set];
    }

    /// Asks the temporal pass to forget its history on the next frame: call it when the game moves the
    /// camera or the scene somewhere else at once. Cuts of the camera brain and big jumps of the view do it
    /// by themselves.
    pub fn resetHistory(self: *Render3d) void {
        self.taa.reset = true;
        for (&self.taa_saved) |*t| t.reset = true;
        self.reset_epoch +%= 1;
    }

    /// For `Gfx.endFrame`: whether the history of view `set` has to be dropped now, and clears the request.
    pub fn takeHistoryReset(self: *Render3d, set: usize) bool {
        const t = self.taaOf(set);
        const r = t.reset;
        t.reset = false;
        return r;
    }

    /// The jitter the frame being drawn moved the picture by, in clip space (zero without a temporal pass).
    pub fn jitterNdc(self: *Render3d) [2]f32 {
        return self.frame.jitter;
    }

    fn tanOf(self: *Render3d, v: cam3d.View3D) [2]f32 {
        const half_y: f32 = if (v.ortho) v.ortho_half_h else @tan(v.fov * 0.5);
        return .{ half_y * self.frame.aspect, half_y };
    }

    fn beginTaa(self: *Render3d, w: *ecs.World, view: cam3d.View3D, cfg: gfx.TaaConfig) void {
        self.frame.taa_on = true;
        const px = jitterPixels(self.taa.frame_no, cfg.phases);
        self.frame.jitter = .{ 2 * px[0] / @as(f32, @floatFromInt(@max(cfg.size.w, 1))), 2 * px[1] / @as(f32, @floatFromInt(@max(cfg.size.h, 1))) };
        self.frame.proj = jitterProjection(self.frame.proj, self.frame.jitter);
        self.frame.vp = self.frame.proj.mul(self.frame.view_m);
        if (self.taa.stamp != self.taa.frame_no or !self.taa.was_on) {
            const cuts = cam3d.brain(w).cuts;
            var cut = !self.taa.was_on or !self.taa.have_prev or cuts != self.taa.cuts or self.taa.stamp +% 1 != self.taa.frame_no;
            if (!cut) {
                const a = self.taa.prev_view;
                const angle = 2 * std.math.acos(std.math.clamp(@abs(a.rot.dot(view.rot)), 0, 1));
                if (a.pos.sub(view.pos).length() > cut_distance or angle > cut_angle or a.ortho != view.ortho) cut = true;
            }
            if (cut) self.taa.reset = true;
            self.taa.cuts = cuts;
            self.taa.was_on = true;
            self.taa.stamp = self.taa.frame_no;
            self.taa.prev_vp = if (cut) self.frame.vp_still else self.taa.vp;
            self.taa.prev_view_m = if (cut) self.frame.view_m else self.taa.view_m;
            self.taa.prev_tan = if (cut) self.tanOf(view) else self.taa.tan;
            self.taa.prev_eye = if (cut) view.pos else self.taa.eye;
            self.taa.prev_view = view;
        }
        self.taa.vp = self.frame.vp_still;
        self.taa.eye = view.pos;
        self.taa.view_m = self.frame.view_m;
        self.taa.tan = self.tanOf(view);
        self.taa.ortho = view.ortho;
        self.taa.have_prev = true;
    }

    /// Turns the temporal state off when the graph stops using it, so the next time it starts clean.
    pub fn endTaa(self: *Render3d) void {
        self.taa.was_on = false;
        self.taa.have_prev = false;
    }

    fn trackPoses(self: *Render3d, list: []EntityDraw) void {
        const now = self.taa.frame_no;
        self.notePaletteFrame(now);
        for (list) |*e| {
            const id: usize = e.id;
            if (id >= self.poses.items.len) {
                const old = self.poses.items.len;
                self.poses.resize(alloc, id + 1) catch @panic("oom");
                @memset(self.poses.items[old..], .{});
            }
            const p = &self.poses.items[id];
            if (p.gen != e.gen) p.* = .{ .cur = e.world, .prev = e.world, .stamp = now -% 100, .gen = e.gen };
            if (p.stamp != now) {
                p.prev = if (p.stamp +% 1 == now) p.cur else e.world;
                p.cur = e.world;
                p.stamp = now;
            }
            e.prev_world = p.prev;
        }
    }

    fn notePaletteFrame(self: *Render3d, now: u32) void {
        if (self.pal_last_frame == now) return;
        const fp = self.palettes orelse return;
        self.pal_prev_ok = self.pal_last_frame +% 1 == now and fp.epoch != self.pal_last_epoch;
        self.pal_last_frame = now;
        self.pal_last_epoch = fp.epoch;
        fp.consume();
    }

    fn uploadPalettes(self: *Render3d) void {
        const fp = self.palettes.?;
        const ncur: usize = fp.used[fp.cur];
        const nprev: usize = if (self.frame.taa_on and self.pal_prev_ok) fp.used[fp.cur ^ 1] else 0;
        const ident: usize = @intCast(pal_ident_slots);
        const nrest = self.pal_rest.items.len;
        const slots = ident + ncur + nprev + nrest;
        self.pal_stage.resize(alloc, slots) catch @panic("oom");
        const st = self.pal_stage.items;
        @memset(st[0..ident], anim.identity_rows);
        @memcpy(st[ident..][0..ncur], fp.bufs[fp.cur][0..ncur]);
        if (nprev > 0) @memcpy(st[ident + ncur ..][0..nprev], fp.bufs[fp.cur ^ 1][0..nprev]);
        @memcpy(st[ident + ncur + nprev ..][0..nrest], self.pal_rest.items);
        self.stats.palette_slots = @intCast(slots);
        self.pal_base_cur = pal_ident_slots;
        self.pal_base_prev = pal_ident_slots + @as(i32, @intCast(ncur));
        self.pal_base_rest = self.pal_base_prev + @as(i32, @intCast(nprev));
        const v = self.view_set;
        if (self.pal_cap[v] < slots) {
            if (self.pal_buf[v].id != 0) {
                sg.destroyView(self.pal_view[v]);
                sg.destroyBuffer(self.pal_buf[v]);
            }
            const cap: u32 = @intCast(@max(slots, 2 * self.pal_cap[v], 1024));
            self.pal_buf[v] = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true, .write_transient = true }, .size = @as(usize, cap) * 48 });
            self.pal_view[v] = sg.makeView(.{ .storage_buffer = .{ .buffer = self.pal_buf[v] } });
            self.pal_cap[v] = cap;
        }
        sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = st.ptr, .size = slots * 48 } }, .dst = .{ .buffer = self.pal_buf[v] }, .size = slots * 48 });
    }

    fn morphBegin(self: *Render3d, set: usize) void {
        self.morph_jobs.clearRetainingCapacity();
        self.morph_index.clearRetainingCapacity();
        self.morph_vertices = 0;
        self.morph_set = set;
        const ms = &self.morph_sets[set];
        if (ms.built != self.taa.frame_no) {
            ms.built = self.taa.frame_no;
            ms.slot_cur ^= 1;
            ms.slots[ms.slot_cur].clearRetainingCapacity();
            ms.prev_ok = ms.ran +% 1 == self.taa.frame_no;
        }
    }

    fn bindVb(self: *Render3d, bind: *sg.Bindings, vb: sg.Buffer, it: *const Item) void {
        if (it.skin != no_morph) {
            const ss = &self.skin_sets[self.view_set];
            bind.vertex_buffers[0] = ss.buf;
            bind.vertex_buffer_offsets[0] = @intCast(self.skin_jobs.items[it.skin].first * skin_vertex_stride);
            bind.vertex_buffers[2] = vb;
            return;
        }
        if (it.morph == no_morph) {
            bind.vertex_buffers[0] = vb;
            bind.vertex_buffer_offsets[0] = @intCast(it.first_vertex * @sizeOf(Vertex));
            return;
        }
        const ms = &self.morph_sets[self.view_set];
        bind.vertex_buffers[0] = ms.buf[ms.cur];
        bind.vertex_buffer_offsets[0] = @intCast(self.morph_jobs.items[it.morph].first * @sizeOf(Vertex));
    }

    fn bindPrevVb(self: *Render3d, bind: *sg.Bindings, it: *const Item) void {
        if (it.skin != no_morph) {
            const ss = &self.skin_sets[self.view_set];
            bind.vertex_buffers[4] = ss.prev;
            bind.vertex_buffer_offsets[4] = @intCast(self.skin_jobs.items[it.skin].first * skin_prev_stride);
            return;
        }
        if (it.morph == no_morph) {
            bind.vertex_buffers[4] = self.frame.models.get(it.asset).prevVb(it.mesh, it.prim);
            bind.vertex_buffer_offsets[4] = @intCast(it.first_vertex * @sizeOf(Vertex));
            return;
        }
        const ms = &self.morph_sets[self.view_set];
        const job = &self.morph_jobs.items[it.morph];
        if (self.morph_prev_enabled and self.frame.taa_on and ms.prev_ok and job.prev_first != no_morph) {
            bind.vertex_buffers[4] = ms.buf[ms.cur ^ 1];
            bind.vertex_buffer_offsets[4] = @intCast(job.prev_first * @sizeOf(Vertex));
        } else {
            bind.vertex_buffers[4] = ms.buf[ms.cur];
            bind.vertex_buffer_offsets[4] = @intCast(job.first * @sizeOf(Vertex));
        }
    }

    fn skinBegin(self: *Render3d) void {
        self.skin_jobs.clearRetainingCapacity();
        self.skin_index.clearRetainingCapacity();
        self.skin_shared.clearRetainingCapacity();
        self.pal_rest.clearRetainingCapacity();
        self.pal_rest_at.clearRetainingCapacity();
        self.skin_vertices = 0;
    }

    fn runSkin(self: *Render3d, gx: *gfx.Gfx) void {
        if (self.skin_jobs.items.len == 0) return;
        const z = prof.zone("render3d.skin");
        defer z.end();
        self.skin_last = .{ .meshes = @intCast(self.skin_jobs.items.len), .vertices = self.skin_vertices };
        const v = self.view_set;
        const ss = &self.skin_sets[v];
        if (ss.cap < self.skin_vertices) {
            if (ss.buf.id != 0) {
                sg.destroyView(ss.view);
                sg.destroyBuffer(ss.buf);
            }
            const cap = @max(self.skin_vertices, ss.cap * 2, 1024);
            ss.buf = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = true }, .size = @as(usize, cap) * skin_vertex_stride });
            ss.view = sg.makeView(.{ .storage_buffer = .{ .buffer = ss.buf } });
            ss.cap = cap;
        }
        if (!self.velocity_stage and ss.prev.id != 0) {
            sg.destroyView(ss.prev_view);
            sg.destroyBuffer(ss.prev);
            ss.prev = .{};
            ss.prev_view = .{};
            ss.prev_cap = 0;
        }
        if (self.velocity_stage and ss.prev_cap < self.skin_vertices) {
            if (ss.prev.id != 0) {
                sg.destroyView(ss.prev_view);
                sg.destroyBuffer(ss.prev);
            }
            const cap = @max(self.skin_vertices, ss.prev_cap * 2, 1024);
            ss.prev = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = true }, .size = @as(usize, cap) * skin_prev_stride });
            ss.prev_view = sg.makeView(.{ .storage_buffer = .{ .buffer = ss.prev } });
            ss.prev_cap = cap;
        }
        if (self.skin_prev_none.id == 0) {
            self.skin_prev_none = sg.makeBuffer(.{ .usage = .{ .storage_buffer = true }, .size = 256 });
            self.skin_prev_none_view = sg.makeView(.{ .storage_buffer = .{ .buffer = self.skin_prev_none } });
        }
        if (self.gpu.skin_pipe.id == 0) {
            const sh = gx.programShader("skin", shd_skin.skinShaderDesc);
            self.gpu.skin_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
        }
        const ms = &self.morph_sets[v];
        self.skin_order.clearRetainingCapacity();
        for (self.skin_jobs.items, 0..) |job, i| if (job.morph == no_morph) self.skin_order.append(alloc, @intCast(i)) catch @panic("oom");
        std.sort.pdq(u32, self.skin_order.items, @as([]const SkinJob, self.skin_jobs.items), skinJobLess);
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(self.gpu.skin_pipe);
        var p = std.mem.zeroes(shd_skin.SkParams);
        var at: usize = 0;
        while (at < self.skin_order.items.len) {
            const head = self.skin_jobs.items[self.skin_order.items[at]];
            const sk = self.frame.models.get(head.asset).meshes[head.mesh].skin orelse {
                at += 1;
                continue;
            };
            var n: usize = 0;
            while (at + n < self.skin_order.items.len and n < skin_pose_chunk) {
                const job = &self.skin_jobs.items[self.skin_order.items[at + n]];
                if (job.asset != head.asset or job.mesh != head.mesh or job.wide != head.wide) break;
                self.skinPose(.{ .p = &p, .k = n, .job = job, .src_cur = sk.vb_view, .src_prev = sk.vb_view, .first_cur = 0, .first_prev = 0 });
                n += 1;
            }
            at += n;
            self.dispatchSkin(.{ .gfx = gx, .p = &p, .ss = ss, .sk = sk, .job = head, .n = n, .src_cur = sk.vb_view, .src_prev = sk.vb_view });
        }
        for (self.skin_jobs.items) |*job| {
            if (job.morph == no_morph) continue;
            const sk = self.frame.models.get(job.asset).meshes[job.mesh].skin orelse continue;
            const mj = &self.morph_jobs.items[job.morph];
            var src_prev = ms.view[ms.cur];
            var first_prev = mj.first;
            if (self.morph_prev_enabled and self.frame.taa_on and ms.prev_ok and mj.prev_first != no_morph) {
                src_prev = ms.view[ms.cur ^ 1];
                first_prev = mj.prev_first;
            }
            self.skinPose(.{ .p = &p, .k = 0, .job = job, .src_cur = ms.view[ms.cur], .src_prev = src_prev, .first_cur = mj.first, .first_prev = first_prev });
            self.dispatchSkin(.{ .gfx = gx, .p = &p, .ss = ss, .sk = sk, .job = job.*, .n = 1, .src_cur = ms.view[ms.cur], .src_prev = src_prev });
        }
        sg.endPass();
    }

    fn skinPose(self: *Render3d, o: struct { p: *shd_skin.SkParams, k: usize, job: *const SkinJob, src_cur: sg.View, src_prev: sg.View, first_cur: u32, first_prev: u32 }) void {
        const base_cur: i32 = if (o.job.rest) self.pal_base_rest + @as(i32, @intCast(o.job.cur_off)) else if (o.job.cur_off == no_palette) 0 else self.pal_base_cur + @as(i32, @intCast(o.job.cur_off));
        const base_prev: i32 = if (o.job.moved) self.pal_base_prev + @as(i32, @intCast(o.job.prev_off)) else base_cur;
        const same = base_prev == base_cur and o.src_prev.id == o.src_cur.id and o.first_prev == o.first_cur;
        const prev_mode: i32 = if (!self.velocity_stage) 0 else if (o.job.want_prev and self.frame.taa_on and !same) 1 else 2;
        o.p.pose[2 * o.k] = .{ @intCast(o.job.first), @intCast(o.first_cur), @intCast(o.first_prev), prev_mode };
        o.p.pose[2 * o.k + 1] = .{ base_cur, base_prev, 0, 0 };
    }

    fn dispatchSkin(self: *Render3d, o: struct { gfx: *gfx.Gfx, p: *shd_skin.SkParams, ss: *const SkinSet, sk: assets.SkinGpu, job: SkinJob, n: usize, src_cur: sg.View, src_prev: sg.View }) void {
        var bind = sg.Bindings{};
        bind.views[shd_skin.VIEW_sk_src_t] = o.src_cur;
        bind.views[shd_skin.VIEW_sk_src_prev_t] = o.src_prev;
        bind.views[shd_skin.VIEW_sk_pal_t] = self.pal_view[self.view_set];
        bind.views[shd_skin.VIEW_sk_inf0_t] = o.sk.inf_view;
        bind.views[shd_skin.VIEW_sk_inf1_t] = o.sk.inf1_view;
        bind.views[shd_skin.VIEW_sk_out_t] = o.ss.view;
        bind.views[shd_skin.VIEW_sk_out_prev_t] = if (self.velocity_stage) o.ss.prev_view else self.skin_prev_none_view;
        sg.applyBindings(bind);
        o.p.info = .{ @intCast(o.job.count), if (o.job.wide) 8 else 4, @intCast(o.n), 0 };
        o.gfx.uniforms.apply(.{ .slot = shd_skin.UB_sk_params, .data = sg.asRange(o.p) });
        if (!o.gfx.uniforms.drawable()) return;
        sg.dispatch(@intCast((o.job.count + 63) / 64), @intCast(o.n), 1);
    }

    fn runMorph(self: *Render3d, gx: *gfx.Gfx) void {
        if (self.morph_jobs.items.len == 0) return;
        const z = prof.zone("render3d.morph");
        defer z.end();
        self.morph_last = .{ .meshes = @intCast(self.morph_jobs.items.len), .vertices = self.morph_vertices };
        const v = self.view_set;
        const ms = &self.morph_sets[v];
        if (ms.ran != self.taa.frame_no) {
            ms.cur ^= 1;
            ms.ran = self.taa.frame_no;
        }
        if (ms.cap < self.morph_vertices) {
            for (0..2) |i| if (ms.buf[i].id != 0) {
                if (ms.view[i].id != 0) sg.destroyView(ms.view[i]);
                sg.destroyBuffer(ms.buf[i]);
            };
            const cap = @max(self.morph_vertices, ms.cap * 2, 1024);
            const size: usize = @as(usize, cap) * @sizeOf(Vertex);
            for (0..2) |i| {
                ms.buf[i] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .storage_buffer = true }, .size = size });
                ms.view[i] = sg.makeView(.{ .storage_buffer = .{ .buffer = ms.buf[i] } });
            }
            ms.cap = cap;
            ms.prev_ok = false;
        }
        if (self.gpu.morph_pipe.id == 0) {
            const sh = gx.programShader("morph", shd_morph.morphShaderDesc);
            self.gpu.morph_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
        }
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(self.gpu.morph_pipe);
        for (self.morph_jobs.items) |job| {
            const mg = self.frame.models.get(job.asset).meshes[job.mesh].morph orelse continue;
            var bind = sg.Bindings{};
            bind.views[shd_morph.VIEW_mp_base_t] = mg.base_view;
            bind.views[shd_morph.VIEW_mp_offs_t] = mg.offsets_view;
            bind.views[shd_morph.VIEW_mp_ents_t] = mg.entries_view;
            bind.views[shd_morph.VIEW_mp_out_t] = ms.view[ms.cur];
            sg.applyBindings(bind);
            var p = std.mem.zeroes(shd_morph.MpParams);
            p.info = .{ @intCast(job.count), @intCast(job.first), if (self.morph_normals_enabled) 0 else 1, 0 };
            for (0..16) |i| p.wt[i] = job.weights[i * 4 ..][0..4].*;
            gx.uniforms.apply(.{ .slot = shd_morph.UB_mp_params, .data = sg.asRange(&p) });
            if (!gx.uniforms.drawable()) continue;
            sg.dispatch(@intCast((job.count + 63) / 64), 1, 1);
        }
        sg.endPass();
    }

    fn ensureGpu(self: *Render3d) void {
        if (self.gpu.ready) return;
        self.gpu.ready = true;
        self.gpu.gpu_list_img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = cluster.list_width, .height = cluster.list_rows, .pixel_format = .R32UI });
        self.gpu.gpu_list_tex = sg.makeView(.{ .texture = .{ .image = self.gpu.gpu_list_img } });
        self.gpu.gpu_list_store = sg.makeView(.{ .storage_image = .{ .image = self.gpu.gpu_list_img } });
        const tri = [_]f32{ -1, -1, 3, -1, -1, 3 };
        self.gpu.tri_buf = sg.makeBuffer(.{ .data = sg.asRange(&tri) });
        self.gpu.smp_material = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .REPEAT, .max_anisotropy = 8 });
        self.gpu.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        self.gpu.smp_shadow = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE, .compare = .LESS_EQUAL });
        self.gpu.dummy_depth = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = 4, .height = 4, .pixel_format = .DEPTH, .sample_count = 1 });
        self.gpu.dummy_depth_view = sg.makeView(.{ .texture = .{ .image = self.gpu.dummy_depth } });
        // Vulkan samples only an image a pass has written: a graph without a stage for a shadow map binds this one.
        const dummy_att = sg.makeView(.{ .depth_stencil_attachment = .{ .image = self.gpu.dummy_depth } });
        var dummy_at = sg.Attachments{};
        dummy_at.depth_stencil = dummy_att;
        sg.beginPass(.{ .action = .{ .depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 } }, .attachments = dummy_at });
        sg.endPass();
        sg.destroyView(dummy_att);
        const black = [4]u8{ 0, 0, 0, 255 };
        self.gpu.scene_color_fallback = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &black, .size = 4 } });
        self.gpu.scene_color_fallback_view = sg.makeView(.{ .texture = .{ .image = self.gpu.scene_color_fallback } });
        const far = [1]f32{1};
        self.gpu.scene_depth_fallback = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .R32F, .data = .{ .ptr = &far, .size = 4 } });
        self.gpu.scene_depth_fallback_view = sg.makeView(.{ .texture = .{ .image = self.gpu.scene_depth_fallback } });
    }

    fn pbrShader(self: *Render3d, gx: *gfx.Gfx, key: PipeKey) sg.Shader {
        if (key.limiter) {
            const program = gx.effectDesc(key.effect).programName();
            if (std.mem.eql(u8, program, "builtin:pbr")) {
                if (self.shader_pbr_limiter.id == 0) self.shader_pbr_limiter = gx.programShader("pbr_limiter", shd_pbr.pbrLimiterShaderDesc);
                return self.shader_pbr_limiter;
            }
        }
        return gx.effectShader(key.effect);
    }

    pub fn invalidatePipelines(self: *Render3d) void {
        for (self.pipes.items) |e| sg.destroyPipeline(e.pipe);
        self.pipes.clearRetainingCapacity();
        for ([_]*sg.Shader{ &self.shader_depth_static, &self.shader_depth_static_fade, &self.shader_vel_static_fade, &self.shader_vel_static, &self.shader_vel_static_cut, &self.shader_vel_sky, &self.shader_ssr_static, &self.shader_pbr_limiter, &self.shader_terrain, &self.shader_terrain_depth, &self.shader_terrain_velocity, &self.shader_terrain_ssr }) |sh| {
            if (sh.id != 0) sg.destroyShader(sh.*);
            sh.* = .{};
        }
        self.ibl.invalidatePipelines();
        self.probe_gpu.invalidatePipelines();
        self.volfog.invalidatePipelines();
        self.ssr.invalidatePipelines();
        self.ssil.invalidatePipelines();
        self.glow.invalidatePipelines();
        self.dof.invalidatePipelines();
        self.exposure.invalidatePipelines();
        self.sdfgi.invalidatePipelines();
        self.particles.invalidatePipelines();
        self.trails.invalidatePipelines();
        for ([_]*sg.Pipeline{ &self.gpu.compute_pipe, &self.gpu.scene_copy_pipe, &self.gpu.depth_resolve_pipe, &self.gpu.depth_copy_pipe }) |pipe| if (pipe.id != 0) {
            sg.destroyPipeline(pipe.*);
            pipe.* = .{};
        };
    }

    fn pipeFor(self: *Render3d, gx: *gfx.Gfx, key: PipeKey) sg.Pipeline {
        for (self.pipes.items) |e| if (std.meta.eql(e.key, key)) return e.pipe;
        var d: sg.PipelineDesc = .{ .index_type = .UINT32, .cull_mode = cullMode(key.cull), .face_winding = .CCW, .sample_count = key.samples };
        switch (key.kind) {
            .depth => {
                if (self.shader_depth_static.id == 0) self.shader_depth_static = gx.programShader("depth_static", shd_depth.depthStaticShaderDesc);
                if (key.fade and self.shader_depth_static_fade.id == 0) self.shader_depth_static_fade = gx.programShader("depth_static_fade", shd_depth.depthStaticFadeShaderDesc);
                d.shader = if (key.fade) self.shader_depth_static_fade else self.shader_depth_static;
                d.layout = meshLayout(.{ .skinned = key.skinned, .full = false });
                d.color_count = 0;
                d.colors[0].pixel_format = .NONE;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
                if (key.shadow) {
                    d.depth.bias = 1.5;
                    d.depth.bias_slope_scale = 2.0;
                }
            },
            .depth_mesh => {
                d.shader = gx.namedProgramShader(gx.effectDesc(key.effect).depth_program);
                d.layout = meshLayout(.{ .skinned = key.skinned, .full = true });
                d.color_count = 0;
                d.colors[0].pixel_format = .NONE;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
                if (key.shadow) {
                    d.depth.bias = 1.5;
                    d.depth.bias_slope_scale = 2.0;
                }
            },
            .velocity_mesh => {
                d.shader = gx.namedProgramShader(gx.effectDesc(key.effect).velocity_program);
                d.layout = velocityMeshLayout(key.skinned);
                d.color_count = 1;
                d.colors[0].pixel_format = key.color;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.blend and !key.prepassed, .bias = if (key.prepassed) prepass_bias else 0 };
            },
            .velocity => {
                if (self.shader_vel_static.id == 0) self.shader_vel_static = gx.programShader("velocity_static", shd_velocity.velocityStaticShaderDesc);
                if (key.fade and self.shader_vel_static_fade.id == 0) self.shader_vel_static_fade = gx.programShader("velocity_static_fade", shd_velocity.velocityStaticFadeShaderDesc);
                if (key.cut and self.shader_vel_static_cut.id == 0) self.shader_vel_static_cut = gx.programShader("velocity_static_cut", shd_velocity.velocityStaticCutShaderDesc);
                d.shader = if (key.cut) self.shader_vel_static_cut else if (key.fade) self.shader_vel_static_fade else self.shader_vel_static;
                d.layout = velocityLayout(key.skinned, key.cut);
                d.color_count = 1;
                d.colors[0].pixel_format = key.color;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.blend and !key.prepassed, .bias = if (key.prepassed) prepass_bias else 0 };
            },
            .velocity_sky => {
                if (self.shader_vel_sky.id == 0) self.shader_vel_sky = gx.programShader("velocity_sky", shd_velocity.velocitySkyShaderDesc);
                d.shader = self.shader_vel_sky;
                d.index_type = .NONE;
                d.layout.attrs[0] = .{ .format = .FLOAT2 };
                d.color_count = 1;
                d.colors[0].pixel_format = key.color;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = false };
            },
            .terrain => {
                if (self.shader_terrain.id == 0) self.shader_terrain = gx.programShader("terrain", shd_terrain.terrainShaderDesc);
                d.shader = self.shader_terrain;
                d.layout = meshLayout(.{ .skinned = false, .full = true });
                d.color_count = 1;
                d.colors[0].pixel_format = key.color;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.prepassed, .bias = if (key.prepassed) prepass_bias else 0 };
            },
            .terrain_depth => {
                if (self.shader_terrain_depth.id == 0) self.shader_terrain_depth = gx.programShader("terrain_depth", shd_terrain.terrainDepthShaderDesc);
                d.shader = self.shader_terrain_depth;
                d.layout = meshLayout(.{ .skinned = false, .full = true });
                d.color_count = 0;
                d.colors[0].pixel_format = .NONE;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
                if (key.shadow) {
                    d.depth.bias = 1.5;
                    d.depth.bias_slope_scale = 2.0;
                }
            },
            .terrain_velocity => {
                if (self.shader_terrain_velocity.id == 0) self.shader_terrain_velocity = gx.programShader("terrain_velocity", shd_terrain.terrainVelocityShaderDesc);
                d.shader = self.shader_terrain_velocity;
                d.layout = velocityMeshLayout(key.skinned);
                d.color_count = 1;
                d.colors[0].pixel_format = key.color;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.prepassed, .bias = if (key.prepassed) prepass_bias else 0 };
            },
            .terrain_ssr => {
                if (self.shader_terrain_ssr.id == 0) self.shader_terrain_ssr = gx.programShader("terrain_ssr", shd_terrain.terrainSsrShaderDesc);
                d.shader = self.shader_terrain_ssr;
                d.layout = meshLayout(.{ .skinned = false, .full = true });
                d.color_count = 2;
                d.colors[0].pixel_format = .RGBA16F;
                d.colors[1].pixel_format = .RGBA16F;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
            },
            .ssr_gbuf => {
                if (self.shader_ssr_static.id == 0) self.shader_ssr_static = gx.programShader("ssr_gbuf_static", shd_ssr.ssrGbufStaticShaderDesc);
                d.shader = self.shader_ssr_static;
                d.layout = meshLayout(.{ .skinned = key.skinned, .full = true });
                d.color_count = 2;
                d.colors[0].pixel_format = .RGBA16F;
                d.colors[1].pixel_format = .RGBA16F;
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
            },
            .pbr => {
                d.shader = self.pbrShader(gx, key);
                d.layout = meshLayout(.{ .skinned = key.skinned, .full = true });
                d.color_count = 1;
                d.colors[0].pixel_format = key.color;
                if (key.blend) d.colors[0].blend = switch (key.blend_mode) {
                    .none, .alpha => .{
                        .enabled = true,
                        .src_factor_rgb = .SRC_ALPHA,
                        .dst_factor_rgb = .ONE_MINUS_SRC_ALPHA,
                        .src_factor_alpha = .ONE,
                        .dst_factor_alpha = .ONE_MINUS_SRC_ALPHA,
                    },
                    .add, .premul => gfx.blendState(key.blend_mode),
                };
                d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = !key.blend and !key.prepassed, .bias = if (key.prepassed) prepass_bias else 0 };
            },
        }
        const p = sg.makePipeline(d);
        self.pipes.append(alloc, .{ .key = key, .pipe = p }) catch @panic("oom");
        return p;
    }

    pub fn beginPrepare(self: *Render3d) void {
        self.sun_slot = null;
        self.sun_tile = 2048;
        self.spot_slot = null;
        self.point_slot = null;
        self.sky_stage = false;
        self.volfog_stage = false;
        self.particles.beginPrepare();
        self.trails.beginPrepare();
        self.sdfgi_stage = false;
        self.ssr_stage = false;
        self.velocity_stage = false;
        self.opaque_material = pl.none_effect;
        self.transparent_material = pl.none_effect;
    }

    /// Builds the pipelines of one `scene3d` step when the graph is activated.
    pub fn prepareStep(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, on: bool) void {
        if (gx.headless) return;
        self.ensureGpu();
        switch (ss.stage) {
            .sun_shadow => {
                self.sun_slot = ss.depth.?.slot;
                const fb = gx.fbSize();
                const size = plan.slots[self.sun_slot.?].size.pixels(fb.w, fb.h);
                self.sun_tile = @max(1, @as(u32, @intCast(size.w)) / 2);
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true, .fade = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true, .fade = true });
            },
            .spot_shadows => {
                self.spot_slot = ss.depth.?.slot;
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true, .fade = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true, .fade = true });
            },
            .point_shadows => {
                self.point_slot = ss.depth.?.slot;
                const fb = gx.fbSize();
                const size = plan.slots[self.point_slot.?].size.pixels(fb.w, fb.h);
                self.point_tile = shadow.pointTile(@intCast(size.w), @intCast(size.h));
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true, .fade = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
                _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true, .fade = true });
            },
            .depth_prepass => {
                const n = gx.slotSamples(plan, ss.depth.?.slot);
                for ([_]bool{ false, true }) |skinned| {
                    _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = skinned, .cull = .back, .samples = n });
                    _ = self.pipeFor(gx, .{ .kind = .depth, .skinned = skinned, .cull = .back, .samples = n, .fade = true });
                }
            },
            .velocity => {
                self.velocity_stage = on;
                const fmt = gfx.slotFormat(plan, ss.color.?.slot);
                for ([_]fxm.Cull{ .back, .none }) |c| for ([_]bool{ false, true }) |skinned| {
                    for ([_]bool{ false, true }) |prepassed| {
                        _ = self.pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .prepassed = prepassed });
                        _ = self.pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .fade = true, .prepassed = prepassed });
                        _ = self.pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .cut = true, .prepassed = prepassed });
                    }
                    _ = self.pipeFor(gx, .{ .kind = .velocity, .skinned = skinned, .cull = c, .color = fmt, .cut = true, .blend = true });
                };
                _ = self.pipeFor(gx, .{ .kind = .velocity_sky, .cull = .none, .color = fmt });
            },
            .volumetric_fog => {
                self.volfog_stage = on;
                self.volfog.prepare(gx);
            },
            .light_binning => _ = self.binPipeline(gx),
            .sky => {
                self.sky_stage = true;
                self.ibl.ensureResources();
                self.volfog.ensureResources();
                _ = self.ibl.skyPipeline(gx, gfx.slotFormat(plan, ss.color.?.slot), gx.slotSamples(plan, ss.color.?.slot));
            },
            .ssr => {
                self.ssr_stage = on;
                self.ibl.ensureResources();
                self.volfog.ensureResources();
                self.ssr.prepare(gx);
                for ([_]bool{ false, true }) |skinned| for ([_]fxm.Cull{ .back, .none }) |c| {
                    _ = self.pipeFor(gx, .{ .kind = .ssr_gbuf, .skinned = skinned, .cull = c });
                };
                _ = self.pipeFor(gx, .{ .kind = .terrain_ssr, .cull = .back });
            },
            .ssil => {
                self.ssil.prepare(gx);
            },
            .glow => self.glow.prepare(gx),
            .dof => self.dof.prepare(gx),
            .exposure => self.exposure.prepare(gx),
            .particles => self.particles.prepare(gx, plan, ss),
            .sdfgi => {
                if (on and gx.sdfgiUnsupported() != null) {
                    if (!self.sdfgi_logged) log.warn("gfx: {s}: scenes render without it\n", .{gx.sdfgiUnsupported().?});
                    self.sdfgi_logged = true;
                } else {
                    self.sdfgi_stage = on;
                    self.ibl.ensureResources();
                    self.sdfgi.prepare(gx);
                }
            },
            .opaque_pass, .transparent_pass => {
                if (ss.stage == .opaque_pass) {
                    self.opaque_material = ss.material;
                } else {
                    self.transparent_material = ss.material;
                }
                self.ibl.ensureResources();
                self.volfog.ensureResources();
                self.sdfgi.ensureResources();
                const fmt = gfx.slotFormat(plan, ss.color.?.slot);
                self.color_slot_format = fmt;
                self.color_slot_samples = gx.slotSamples(plan, ss.color.?.slot);
                const blend = ss.stage == .transparent_pass;
                if (ss.material != pl.none_effect) {
                    const ed = gx.effectDesc(ss.material);
                    for ([_]bool{ false, true }) |skinned| for ([_]fxm.Cull{ ed.cull, .none }) |c| for ([_]bool{ false, !blend }) |prepassed| {
                        _ = self.pipeFor(gx, .{ .kind = .pbr, .effect = ss.material, .skinned = skinned, .cull = c, .blend = blend, .color = fmt, .samples = self.color_slot_samples, .limiter = self.settings.roughness_limiter, .prepassed = prepassed });
                    };
                }
            },
        }
    }

    pub fn uploadFrame(self: *Render3d, gx: *gfx.Gfx) void {
        if (!self.frame.ready or gx.headless) return;
        const loaded = self.frame.assets orelse return;
        self.frame.models = loaded.models.table();
        self.ensureGpu();
        if (self.gpu.inst_buf[self.view_set].id == 0) {
            self.gpu.inst_buf[self.view_set] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_instances * 48 });
            self.gpu.look_buf[self.view_set] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_instances * @sizeOf(Look) });
            self.gpu.light_img[self.view_set] = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = light_tex_w, .height = light_rows, .pixel_format = .RGBA32F });
            self.gpu.light_view[self.view_set] = sg.makeView(.{ .texture = .{ .image = self.gpu.light_img[self.view_set] } });
        }
        const z = prof.zone("render3d.upload");
        defer z.end();
        loaded.models.flushRuntime(gx.frame_count);
        self.volfog.beginView(self.view_set);
        self.ssil.beginView(self.view_set);
        self.sdfgi.beginView(self.view_set);
        self.ibl.sync(gx, loaded, if (self.sky_stage) (if (self.frame.env) |*e| e else null) else null);
        if (self.inst_rows.items.len > 0) {
            const bytes = self.inst_rows.items.len * 48;
            sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = self.inst_rows.items.ptr, .size = bytes } }, .dst = .{ .buffer = self.gpu.inst_buf[self.view_set] }, .size = bytes });
            const look_bytes = self.inst_looks.items.len * @sizeOf(Look);
            sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = self.inst_looks.items.ptr, .size = look_bytes } }, .dst = .{ .buffer = self.gpu.look_buf[self.view_set] }, .size = look_bytes });
        }
        self.uploadPalettes();
        self.runMorph(gx);
        self.runSkin(gx);
        if (self.frame.taa_on and self.prev_inst_rows.items.len > 0) {
            if (self.gpu.prev_buf[self.view_set].id == 0) self.gpu.prev_buf[self.view_set] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_instances * 48 });
            const bytes = self.prev_inst_rows.items.len * 48;
            sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = self.prev_inst_rows.items.ptr, .size = bytes } }, .dst = .{ .buffer = self.gpu.prev_buf[self.view_set] }, .size = bytes });
        }
        const texels = &self.gpu.light_texels;
        const decal_rows: usize = if (self.frame.n_decals == 0) 0 else (self.frame.n_decals + decal.decals_per_row - 1) / decal.decals_per_row;
        const probes = self.probes.list();
        const rows: usize = if (probes.len > 0) light_rows else 1 + decal_rows;
        @memset(std.mem.sliceAsBytes(texels[0 .. rows * light_tex_w]), 0);
        for (self.frame.light_data[0..self.frame.n_lights], 0..) |l, i| {
            texels[i * 4] = l.pos_range;
            texels[i * 4 + 1] = l.color_kind;
            texels[i * 4 + 2] = l.dir_cos_outer;
            texels[i * 4 + 3] = l.cos_inner_shadow;
        }
        for (self.frame.decals[0..self.frame.n_decals], 0..) |d, i| {
            const at = (1 + i / decal.decals_per_row) * light_tex_w + (i % decal.decals_per_row) * decal.texels_per_decal;
            @memcpy(std.mem.sliceAsBytes(texels[at..][0..decal.texels_per_decal]), std.mem.asBytes(&d));
        }
        @memcpy(std.mem.sliceAsBytes(texels[probe_row * light_tex_w ..][0 .. probes.len * probe.texels_per_probe]), std.mem.sliceAsBytes(probes));
        loaded.decals.sync(&self.decal);
        sg.writeImageTransient(.{
            .src = .{ .data = .{ .ptr = texels, .size = rows * light_tex_w * 16 }, .bytes_per_row = light_tex_w * 16 },
            .dst = .{ .image = self.gpu.light_img[self.view_set] },
            .size = .{ .width = light_tex_w, .height = @intCast(rows), .num_slices = 1 },
        });
        for (self.probes.pending(), 0..) |_, k| {
            const g = &self.gpu;
            if (g.capture_light_img[k].id == 0) {
                g.capture_light_img[k] = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = light_tex_w, .height = light_rows, .pixel_format = .RGBA32F });
                g.capture_light_view[k] = sg.makeView(.{ .texture = .{ .image = g.capture_light_img[k] } });
            }
            const ct = &g.capture_texels;
            @memcpy(ct[0 .. rows * light_tex_w], texels[0 .. rows * light_tex_w]);
            for (0..self.frame.n_lights) |i| ct[i * 4 + 3][1] = -1;
            const cs = &self.capture_shadows[k];
            for (cs.spot_light[0..cs.n_spot], 0..) |li, slot| ct[li * 4 + 3][1] = @floatFromInt(slot);
            for (cs.point_light[0..cs.n_point], 0..) |li, slot| ct[li * 4 + 3][1] = @floatFromInt(slot);
            sg.writeImageTransient(.{
                .src = .{ .data = .{ .ptr = ct, .size = rows * light_tex_w * 16 }, .bytes_per_row = light_tex_w * 16 },
                .dst = .{ .image = g.capture_light_img[k] },
                .size = .{ .width = light_tex_w, .height = @intCast(rows), .num_slices = 1 },
            });
        }
    }

    fn bindInstances(self: *Render3d, bind: *sg.Bindings, first: u32) void {
        bind.vertex_buffers[1] = self.gpu.inst_buf[self.view_set];
        bind.vertex_buffer_offsets[1] = @intCast(first * 48);
        bind.vertex_buffers[look_slot] = self.gpu.look_buf[self.view_set];
        bind.vertex_buffer_offsets[look_slot] = @intCast(first * @sizeOf(Look));
    }

    fn depthKey(self: *Render3d, gx: *gfx.Gfx, it: *const Item, key: PipeKey) PipeKey {
        if (it.terrain != no_terrain) {
            var k = key;
            k.kind = .terrain_depth;
            k.fade = false;
            return k;
        }
        const effect: u16 = if (it.effect != no_effect) it.effect else self.opaque_material;
        if (effect == pl.none_effect or gx.effectDesc(effect).depth_program.len == 0) return key;
        var k = key;
        k.kind = .depth_mesh;
        k.effect = effect;
        k.fade = false;
        return k;
    }

    fn applyDepthUniforms(self: *Render3d, o: struct { gfx: *gfx.Gfx, run: *Run, key: PipeKey, vp: Mat4, fade: f32, terrain: u16 = no_terrain }) void {
        const u = &o.gfx.uniforms;
        const new_pipe = o.run.begin(o.key);
        if (new_pipe) sg.applyPipeline(self.pipeFor(o.gfx, o.key));
        if (o.key.kind == .terrain_depth) {
            if (new_pipe) {
                const vsf = self.meshFrame(o.vp);
                u.apply(.{ .slot = shd_terrain.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
            }
            if (!o.run.enter(o.terrain)) return;
            self.applyTerrainVs(.{ .gfx = o.gfx, .index = o.terrain });
            const fb = shd_terrain.SysFsFade{ .fade = .{ 1, 0, 0, 0 } };
            u.apply(.{ .slot = shd_terrain.UB_sys_fs_fade, .data = sg.asRange(&fb) });
            return;
        }
        if (o.key.kind == .depth_mesh) {
            if (new_pipe) {
                const vsf = self.meshFrame(o.vp);
                u.apply(.{ .slot = shd_pbr.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
                o.gfx.applyMaterialBlocks(o.gfx.effectDesc(o.key.effect), .vs, self.frame.assets.?);
            }
            const fb = shd_velocity.SysFsFade{ .fade = .{ if (o.fade < 1) o.fade else 1, 0, 0, 0 } };
            u.apply(.{ .slot = mesh_fade_slot, .data = sg.asRange(&fb) });
            return;
        }
        if (new_pipe) {
            var vsf: shd_depth.SysVsFrame = undefined;
            vsf.view_proj = o.vp.m;
            u.apply(.{ .slot = shd_depth.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
        }
        if (o.fade < 1) {
            const fb = shd_depth.SysFsFade{ .fade = .{ o.fade, 0, 0, 0 } };
            u.apply(.{ .slot = shd_depth.UB_sys_fs_fade, .data = sg.asRange(&fb) });
        }
    }

    fn drawDepthList(self: *Render3d, o: struct { gfx: *gfx.Gfx, list: *const DrawList, vp: Mat4, cull: fxm.Cull, shadow_pass: bool = true }) void {
        var run = Run.of();
        for (o.list.batches.items) |b| {
            const it = &o.list.items.items[b.item];
            const a = self.frame.models.get(it.asset);
            const mesh = &a.meshes[it.mesh];
            const prim = mesh.prims[it.prim];
            const key = self.depthKey(o.gfx, it, .{ .kind = .depth, .skinned = it.skinned, .cull = o.cull, .shadow = o.shadow_pass, .fade = it.fade < 1 });
            self.applyDepthUniforms(.{ .gfx = o.gfx, .run = &run, .key = key, .vp = o.vp, .fade = it.fade, .terrain = it.terrain });
            if (!o.gfx.uniforms.drawable()) continue;
            if (run.binds(it, b)) {
                var bind = sg.Bindings{};
                self.bindVb(&bind, mesh.parts[prim.part].vb, it);
                bind.vertex_buffer_offsets[0] = run.vertexOffset(it, bind.vertex_buffer_offsets[0]);
                self.bindInstances(&bind, b.first_inst);
                bind.index_buffer = mesh.parts[prim.part].ib;
                sg.applyBindings(bind);
            }
            run.draw(it, b, prim.range(it.lod));
            self.stats.draws += 1;
        }
    }

    fn applyTerrainVs(self: *Render3d, o: struct { gfx: *gfx.Gfx, index: u16, prev: bool = false }) void {
        const en = &self.terrains.entries.items[o.index];
        const end0 = if (self.terrain_geomorph) en.end0 else -en.end0;
        const eye = self.frame.view.pos;
        const before = if (o.prev) self.taa.prev_eye else eye;
        const vs = shd_terrain.TerrainVs{ .lod = .{ eye.x, eye.y, eye.z, end0 }, .lod_prev = .{ before.x, before.y, before.z, end0 } };
        o.gfx.uniforms.apply(.{ .slot = shd_terrain.UB_terrain_vs, .data = sg.asRange(&vs) });
    }

    fn meshFrame(self: *Render3d, view_proj: Mat4) shd_pbr.SysVsFrame {
        return .{
            .view_proj = view_proj.m,
            .cur_vp = if (self.frame.taa_on) self.taa.vp.m else self.frame.vp.m,
            .prev_vp = if (self.frame.taa_on) self.taa.prev_vp.m else self.frame.vp.m,
            .time = .{ self.time_now, self.time_prev, 0, 0 },
        };
    }

    fn fogOf(self: *Render3d) ?ibl.Fog {
        const e = self.frame.env orelse return null;
        if (!e.enabled or !e.fog or e.fog_density <= 0) return null;
        const col = envm.fogColor(&e, if (self.ibl.active) self.ibl.sh else null);
        var out = ibl.Fog{
            .a = .{ e.fog_density, e.fog_start, e.fog_height, e.fog_height_falloff },
            .b = .{ col[0], col[1], col[2], e.fog_sun_scatter },
            .c = .{ 0, 1, 0, 0 },
            .d = .{ 0, 0, 0, e.fog_sky_affect },
        };
        if (self.frame.sun) |s| {
            const top = @max(s.color[0], @max(s.color[1], @max(s.color[2], 1e-4)));
            out.c = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
            out.d = .{ s.color[0] / top, s.color[1] / top, s.color[2] / top, e.fog_sky_affect };
        }
        return out;
    }

    /// tan of the half field of view in x and y, near and far of the camera of the frame, for passes that
    /// rebuild view space positions from depth (`sys_camera`). Zeros for an orthographic or missing camera.
    pub fn cameraParams(self: *Render3d) [4]f32 {
        if (!self.frame.ready or self.frame.view.ortho) return .{ 0, 0, 0, 0 };
        return .{ 1.0 / self.frame.proj.m[0], 1.0 / self.frame.proj.m[5], self.frame.view.near, self.frame.view.far };
    }

    /// The view matrix of the frame for a pass's `sys_view`, the identity before a 3D frame.
    pub fn viewMatrix(self: *Render3d) [16]f32 {
        return if (self.frame.ready) self.frame.view_m.m else Mat4.identity.m;
    }

    /// The inverse of the view projection the frame is drawn with, jitter included, for a pass's `sys_inv_view_proj`;
    /// the identity before a 3D frame.
    pub fn invViewProj(self: *Render3d) [16]f32 {
        return if (self.frame.ready) self.frame.vp.inverse().m else Mat4.identity.m;
    }

    /// The camera position of the frame for a pass's `sys_camera_pos`, zeros before a 3D frame.
    pub fn cameraPos(self: *Render3d) [3]f32 {
        if (!self.frame.ready) return .{ 0, 0, 0 };
        const p = self.frame.view.pos;
        return .{ p.x, p.y, p.z };
    }

    /// The unit vector toward the sun and 1 for a pass's `sys_sun_dir`, zeros without a sun.
    pub fn sunDir(self: *Render3d) [4]f32 {
        const s = self.frame.sun orelse return .{ 0, 0, 0, 0 };
        if (!self.frame.ready) return .{ 0, 0, 0, 0 };
        return .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
    }

    /// The baked sky of the scene's `Environment` for a material's `builtin:sky`: a white texel while no environment
    /// lights the frame.
    pub fn skyTexture(self: *Render3d) gfx.Texture {
        self.ibl.ensureResources();
        return self.ibl.skyTexture();
    }

    /// The energy, the rotation in radians and the mip levels of `skyTexture`, and 1 while the environment lights the frame,
    /// for a material's `sys_sky`. Zeros without one.
    pub fn skyParams(self: *Render3d) [4]f32 {
        const e = self.frame.env orelse return .{ 0, 0, 0, 0 };
        if (!self.frame.ready or !self.ibl.active) return .{ 0, 0, 0, 0 };
        return self.ibl.skyParams(e.energy);
    }

    /// The tonemap of the scene's `Environment` for a pass's `sys_tonemap`: the curve number and the white point, zeros
    /// (the default curve) without an environment.
    pub fn tonemapParams(self: *Render3d) [4]f32 {
        const e = self.frame.env orelse return .{ 0, 0, 0, 0 };
        if (!self.frame.ready or !e.enabled) return .{ 0, 0, 0, 0 };
        return .{ @floatFromInt(@backingInt(e.tonemap)), e.tonemap_white, 0, 0 };
    }

    pub fn debugMode(self: *Render3d) f32 {
        return @floatFromInt(@backingInt(if (self.view_unlit) Debug.unlit else self.settings.debug));
    }

    fn clearColor(self: *Render3d, cc: [4]f32) [4]f32 {
        return if (self.settings.debug == .ao) .{ 1, 1, 1, 1 } else cc;
    }

    fn frameBlock(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, color_size: m.Size) shd_pbr.SysFsFrame {
        var f = std.mem.zeroes(shd_pbr.SysFsFrame);
        const v = self.frame.view;
        f.cam_pos = .{ v.pos.x, v.pos.y, v.pos.z, if (gx.origin_top_left) 1 else 0 };
        f.viewport = .{ @floatFromInt(color_size.w), @floatFromInt(color_size.h), 1.0 / @as(f32, @floatFromInt(color_size.w)), 1.0 / @as(f32, @floatFromInt(color_size.h)) };
        const vm = self.frame.view_m.m;
        f.view_z = .{ vm[2], vm[6], vm[10], vm[14] };
        f.cluster = .{ v.near, v.far, @log(v.far / v.near), @floatFromInt(self.frame.n_lights) };
        f.decal_a = .{ @floatFromInt(self.frame.n_decals), decal.texels_per_decal, decal.decals_per_row, 0 };
        if (self.ibl.active) f.probe_a = .{ @floatFromInt(self.probes.n_packed), probe_row, probe.sh_layer, probe.texels_per_probe };
        f.shadow_a = .{ if (self.frame.taa_on) @floatFromInt(self.taa.frame_no % 16 + 1) else 0, if (self.frame.sun) |s| s.size else 0, 0, 0 };
        const amb_sky = ambient_sky.toLinear();
        const amb_ground = ambient_ground.toLinear();
        f.ambient_sky = .{ amb_sky.r, amb_sky.g, amb_sky.b, 1 };
        f.ambient_ground = .{ amb_ground.r, amb_ground.g, amb_ground.b, 1 };
        if (self.ibl.active) if (self.frame.env) |e| {
            const mode: f32 = switch (e.ambient) {
                .sky => 1,
                .color => 2,
                .off => 3,
            };
            f.env_mode = .{ mode, if (e.reflections) e.energy * e.reflection_energy else 0, @floatFromInt(ibl.levels - 1), 0 };
            const k = e.energy * e.ambient_energy;
            f.env_color = .{ e.ambient_color.r * e.ambient_energy, e.ambient_color.g * e.ambient_energy, e.ambient_color.b * e.ambient_energy, 0 };
            for (0..9) |i| f.env_sh[i] = .{ self.ibl.sh[i][0] * k, self.ibl.sh[i][1] * k, self.ibl.sh[i][2] * k, 0 };
        };
        if (self.fogOf()) |fg| {
            f.fog_a = fg.a;
            f.fog_b = fg.b;
            f.fog_c = fg.c;
            f.fog_d = fg.d;
        }
        if (aoSlotOf(plan, ss) != null) f.ao_params = .{ 1, 0, 0, 0 };
        if (ssilSlotOf(plan, ss) != null) if (self.ssil.intensity(self.view_set)) |k| {
            f.ssil_params = .{ 1, k, 0, 0 };
        };
        if (self.volfog.lookup(self.view_set)) |l| {
            f.vf_a = l.a;
            f.vf_b = l.b;
            f.vf_c = l.c;
        }
        if (self.sdfgi.lookup(self.view_set)) |l| {
            f.gi_a = l.a;
            f.gi_b = l.b;
            f.gi_c = l.c;
            f.gi_d = l.d;
            f.gi_e = l.e;
            f.gi_f = l.f;
            f.gi_g = l.g;
            for (0..sdfgi.max_cascades) |i| f.gi_cas[i] = l.cas[i];
            const cut: f32 = if (self.frame.env) |e| (if (self.ssr_stage) std.math.clamp(e.ssr_roughness_cutoff, 0.05, 1) else 0.65) else 0.65;
            f.gi_b[2] = cut * 0.7;
            f.gi_b[3] = cut;
        }
        if (self.settings.roughness_limiter) f.rough_limit = .{ 1, std.math.clamp(self.settings.roughness_limiter_amount, 0, 4), std.math.clamp(self.settings.roughness_limiter_limit, 0, 1), 0 };
        f.sun_dir = .{ 0, 1, 0, 0 };
        f.sun_params = .{ 0.0005, 1.5, 4096, self.debugMode() };
        if (self.frame.sun) |s| {
            f.sun_dir = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
            const have_map = self.sun_slot != null and blk: {
                for (ss.reads[0..ss.n_reads]) |r| if (r == self.sun_slot.?) break :blk true;
                break :blk false;
            };
            f.sun_color = .{ s.color[0], s.color[1], s.color[2], if (have_map) @floatFromInt(s.cascades) else 0 };
            for (0..max_cascades) |i| f.cascade_vp[i] = s.vp[i].m;
            f.cascade_far = s.far;
            f.cascade_texel = s.texel;
            f.sun_params[0] = s.depth_bias;
            f.sun_params[1] = s.normal_bias;
            if (self.sun_slot) |sl| {
                const sz = gx.slotSize(sl);
                f.sun_params[2] = @floatFromInt(sz.w);
            }
        }
        for (0..lights_mod.max_spot_shadows) |i| f.spot_vp[i] = self.frame.spot_vp[i].m;
        f.spot_bias = self.frame.spot_bias;
        for (0..lights_mod.max_spot_shadows) |i| f.spot_nf[i] = self.frame.spot_nf[i];
        f.spot_params = .{ 2048, 0, 0, 0 };
        if (self.spot_slot) |sl| f.spot_params[0] = @floatFromInt(gx.slotSize(sl).w);
        if (self.point_slot) |sl| {
            const have_map = for (ss.reads[0..ss.n_reads]) |r| {
                if (r == sl) break true;
            } else false;
            const sz = gx.slotSize(sl);
            if (have_map) f.point_params = .{ @floatFromInt(self.point_tile), @floatFromInt(sz.w), @floatFromInt(sz.h), shadow.pointTanHalf(self.point_tile) };
        }
        return f;
    }

    fn runDepthPass(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, stage: @TypeOf(ss.stage)) void {
        const du = ss.depth.?;
        var at = sg.Attachments{};
        at.depth_stencil = gx.slotAttachment(du.slot);
        const size = gx.slotSize(du.slot);
        self.depth_pass_samples = gx.slotSamples(plan, du.slot);
        sg.beginPass(.{ .action = depthAction(du), .attachments = at });
        switch (stage) {
            .depth_prepass => {
                sg.applyViewport(0, 0, size.w, size.h, gx.origin_top_left);
                if (du.slot < max_prepass_slots) self.prepass_depth.set(du.slot);
                const start = self.stats.draws;
                self.drawOpaqueDepth(gx, &self.camera_opaque, self.frame.vp);
                self.drawOpaqueDepth(gx, &self.context_opaque, self.frame.vp);
                _ = start;
            },
            .sun_shadow => {
                if (self.frame.sun) |s| for (0..s.cascades) |i| {
                    const r = shadow.atlasRect(@intCast(i), @intCast(size.w));
                    applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                    const before = self.stats.draws;
                    self.drawDepthList(.{ .gfx = gx, .list = &self.sun_lists[i], .vp = s.vp[i], .cull = .none });
                    self.stats.shadow_draws += self.stats.draws - before;
                };
            },
            .spot_shadows => {
                for (0..self.frame.n_spot_shadows) |i| {
                    const r = shadow.atlasRect(@intCast(i), @intCast(size.w));
                    applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                    const before = self.stats.draws;
                    self.drawDepthList(.{ .gfx = gx, .list = &self.spot_lists[i], .vp = self.frame.spot_vp[i], .cull = .none });
                    self.stats.shadow_draws += self.stats.draws - before;
                }
            },
            .point_shadows => {
                const z = prof.zone("render3d.point_shadows");
                defer z.end();
                for (0..self.frame.n_point_shadows) |s| for (0..shadow.faces_per_light) |f| {
                    const list = &self.point_lists[s * shadow.faces_per_light + f];
                    if (list.batches.items.len == 0) continue;
                    const r = shadow.pointRect(@intCast(s), @intCast(f), self.point_tile);
                    applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                    const before = self.stats.draws;
                    self.drawDepthList(.{ .gfx = gx, .list = list, .vp = self.frame.point_vp[s][f], .cull = .none });
                    self.stats.point_draws += self.stats.draws - before;
                };
            },
            else => unreachable,
        }
        sg.endPass();
    }

    fn drawOpaqueDepth(self: *Render3d, gx: *gfx.Gfx, list: *const DrawList, vp: Mat4) void {
        var run = Run.of();
        for (list.batches.items) |b| {
            const it = &list.items.items[b.item];
            const a = self.frame.models.get(it.asset);
            const mesh = &a.meshes[it.mesh];
            const prim = mesh.prims[it.prim];
            if (prim.alpha_cutoff >= 0) continue;
            const key = self.depthKey(gx, it, .{ .kind = .depth, .skinned = it.skinned, .cull = .back, .samples = self.depth_pass_samples, .fade = it.fade < 1 });
            self.applyDepthUniforms(.{ .gfx = gx, .run = &run, .key = key, .vp = vp, .fade = it.fade, .terrain = it.terrain });
            if (!gx.uniforms.drawable()) continue;
            if (run.binds(it, b)) {
                var bind = sg.Bindings{};
                self.bindVb(&bind, mesh.parts[prim.part].vb, it);
                bind.vertex_buffer_offsets[0] = run.vertexOffset(it, bind.vertex_buffer_offsets[0]);
                self.bindInstances(&bind, b.first_inst);
                bind.index_buffer = mesh.parts[prim.part].ib;
                sg.applyBindings(bind);
            }
            run.draw(it, b, prim.range(it.lod));
            self.stats.draws += 1;
        }
    }

    fn binPipeline(self: *Render3d, gx: *gfx.Gfx) sg.Pipeline {
        if (self.gpu.compute_pipe.id == 0) {
            const sh = gx.programShader("cluster_bin", shd_cluster.clusterBinShaderDesc);
            self.gpu.compute_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
        }
        return self.gpu.compute_pipe;
    }

    fn binClusters(self: *Render3d, o: struct { gfx: *gfx.Gfx, light: sg.View, store: sg.View, cv: cluster.View, probes: u32 }) void {
        sg.beginPass(.{ .compute = true });
        sg.applyPipeline(self.binPipeline(o.gfx));
        var bind = sg.Bindings{};
        bind.views[shd_cluster.VIEW_light_tex] = o.light;
        bind.views[shd_cluster.VIEW_out_list] = o.store;
        bind.samplers[shd_cluster.SMP_fetch_smp] = self.gpu.smp_fetch;
        sg.applyBindings(bind);
        var p = std.mem.zeroes(shd_cluster.CsParams);
        const cv = o.cv;
        p.view = cv.view.m;
        p.proj = .{ cv.half_x, cv.half_y, if (cv.ortho) 1 else 0, @floatFromInt(self.frame.n_lights) };
        p.zp = .{ cv.near, cv.far, cv.far / cv.near, 0 };
        p.dec = .{ @floatFromInt(self.frame.n_decals), decal.texels_per_decal, decal.decals_per_row, 0 };
        p.prb = .{ @floatFromInt(o.probes), probe.texels_per_probe, probe_row, 0 };
        sg.applyUniforms(shd_cluster.UB_cs_params, sg.asRange(&p));
        sg.dispatch((cluster.clusters + 63) / 64, 1, 1);
        sg.endPass();
    }

    /// Bytes of the images SDFGI keeps for the view of the last frame, for reports.
    pub fn sdfgiMemoryBytes(self: *Render3d) usize {
        return self.sdfgi.memoryBytes(self.view_set);
    }

    fn runSdfgi(self: *Render3d, gx: *gfx.Gfx) void {
        if (!self.sdfgi_stage or !self.gi_gathered) return;
        const e = self.frame.env orelse return;
        if (!e.enabled or !self.ibl.active or self.frame.view.ortho) return;
        var sky = sdfgi.Sky{
            .scale = e.energy * e.ambient_energy,
            .top_mip = @floatFromInt(ibl.levels - 1),
            .view = self.ibl.mapView(),
            .sampler = self.ibl.mapSampler(),
            .color = .{ e.ambient_color.r * e.ambient_energy, e.ambient_color.g * e.ambient_energy, e.ambient_color.b * e.ambient_energy },
        };
        sky.mode = switch (e.ambient) {
            .sky => 1,
            .color => 2,
            .off => 3,
        };
        _ = (sdfgi.Run{
            .pass = &self.sdfgi,
            .gfx = gx,
            .set = self.view_set,
            .env = &e,
            .cam_pos = self.frame.view.pos,
            .statics = self.gi_statics.items,
            .patches = self.gi_patches.items,
            .models = self.frame.models,
            .lights = self.gi_lights.items,
            .sun_dir = if (self.frame.sun) |s| s.to_sun else null,
            .sun_color = if (self.frame.sun) |s| s.color else .{ 0, 0, 0 },
            .sky = sky,
            .look = giLook,
            .cuts = if (self.game_world) |gw| cam3d.brain(gw).cuts else 0,
            .epoch = self.reset_epoch,
        }).run();
    }

    fn runVolfog(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
        _ = plan;
        if (!self.volfog_stage) return;
        const e = self.frame.env orelse return;
        if (e.volumetric_fog_density <= 0 and self.frame.n_fog_volumes == 0) return;
        var p = std.mem.zeroes(volfog.VfParams);
        p.cam_pos = .{ self.frame.view.pos.x, self.frame.view.pos.y, self.frame.view.pos.z, 0 };
        p.cluster = .{ self.cluster_view.near, self.cluster_view.far, @log(self.cluster_view.far / self.cluster_view.near), @floatFromInt(self.frame.n_lights) };
        var sun_view = self.gpu.dummy_depth_view;
        var spot_view = self.gpu.dummy_depth_view;
        var point_view = self.gpu.dummy_depth_view;
        for (ss.reads[0..ss.n_reads]) |r| {
            if (self.sun_slot != null and r == self.sun_slot.?) sun_view = gx.slotTexture(r);
            if (self.spot_slot != null and r == self.spot_slot.?) spot_view = gx.slotTexture(r);
            if (self.point_slot != null and r == self.point_slot.?) {
                point_view = gx.slotTexture(r);
                const sz = gx.slotSize(r);
                p.point_params = .{ @floatFromInt(self.point_tile), @floatFromInt(sz.w), @floatFromInt(sz.h), shadow.pointTanHalf(self.point_tile) };
            }
        }
        p.sun_dir = .{ 0, 1, 0, 0 };
        if (self.frame.sun) |s| {
            p.sun_dir = .{ s.to_sun.x, s.to_sun.y, s.to_sun.z, 1 };
            const have_map = sun_view.id != self.gpu.dummy_depth_view.id;
            p.sun_color = .{ s.color[0] * s.fog_energy, s.color[1] * s.fog_energy, s.color[2] * s.fog_energy, if (have_map) @floatFromInt(s.cascades) else 0 };
            for (0..max_cascades) |i| p.cascade_vp[i] = s.vp[i].m;
            p.cascade_far = s.far;
            p.cascade_texel = s.texel;
            p.sun_params = .{ s.depth_bias, s.size, if (self.sun_slot) |sl| @floatFromInt(gx.slotSize(sl).w) else 4096, 0 };
        }
        for (0..lights_mod.max_spot_shadows) |i| p.spot_vp[i] = self.frame.spot_vp[i].m;
        p.spot_bias = self.frame.spot_bias;
        for (0..lights_mod.max_spot_shadows) |i| p.spot_nf[i] = self.frame.spot_nf[i];
        p.spot_params = .{ if (self.spot_slot) |sl| @floatFromInt(gx.slotSize(sl).w) else 2048, 0, 0, 0 };
        if (e.volumetric_fog_ambient_inject > 0) {
            const k = e.volumetric_fog_ambient_inject;
            var amb = [3]f32{ 0, 0, 0 };
            if (!self.ibl.active) {
                const sky_lin = ambient_sky.toLinear();
                const ground_lin = ambient_ground.toLinear();
                amb = .{
                    (sky_lin.r + ground_lin.r) * 0.5,
                    (sky_lin.g + ground_lin.g) * 0.5,
                    (sky_lin.b + ground_lin.b) * 0.5,
                };
            } else switch (e.ambient) {
                .sky => for (0..3) |c| {
                    amb[c] = self.ibl.sh[0][c] * 0.282095 * e.energy * e.ambient_energy;
                },
                .color => amb = .{ e.ambient_color.r * e.ambient_energy, e.ambient_color.g * e.ambient_energy, e.ambient_color.b * e.ambient_energy },
                .off => {},
            }
            p.ambient = .{ amb[0] * k, amb[1] * k, amb[2] * k, 0 };
        }
        const cuts: u32 = if (self.game_world) |gw| cam3d.brain(gw).cuts else 0;
        _ = (volfog.Run{
            .pass = &self.volfog,
            .set = self.view_set,
            .env = &e,
            .view = self.frame.view,
            .view_m = self.frame.view_m,
            .tan = .{ 1.0 / self.frame.proj.m[0], 1.0 / self.frame.proj.m[5] },
            .grid = self.settings.volfog_grid,
            .cuts = cuts,
            .epoch = self.reset_epoch,
            .params = &p,
            .bindings = .{
                .light = self.gpu.light_view[self.view_set],
                .clusters = self.gpu.gpu_list_tex,
                .sun_shadow = sun_view,
                .spot_shadow = spot_view,
                .point_shadow = point_view,
                .fetch = self.gpu.smp_fetch,
                .shadow = self.gpu.smp_shadow,
            },
            .volumes = self.frame.fog_volumes[0..self.frame.n_fog_volumes],
        }).run();
    }

    fn copyScene(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) SceneCopyResult {
        const cu = ss.color.?;
        const du = ss.depth.?;
        if (gx.slotSamples(plan, cu.slot) > 1 or gx.slotSamples(plan, du.slot) > 1) return .multisampled;
        const size = gx.slotSize(cu.slot);
        const dsize = gx.slotSize(du.slot);
        if (size.w != dsize.w or size.h != dsize.h) return .size_mismatch;
        const sc = &self.scene_copies[self.view_set];
        sc.resize(size.w, size.h);
        if (self.gpu.scene_copy_pipe.id == 0) {
            var d: sg.PipelineDesc = .{ .shader = gx.programShader("scene_copy", shd_scene_copy.sceneCopyShaderDesc), .color_count = 2 };
            d.layout.attrs[0] = .{ .format = .FLOAT2 };
            d.colors[0].pixel_format = .RGBA16F;
            d.colors[1].pixel_format = .R32F;
            d.depth.pixel_format = .NONE;
            self.gpu.scene_copy_pipe = sg.makePipeline(d);
        }
        var pa = sg.PassAction{};
        for (0..2) |i| pa.colors[i] = .{ .load_action = .DONTCARE };
        var at = sg.Attachments{};
        at.colors[0] = sc.color_att;
        at.colors[1] = sc.depth_att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyViewport(0, 0, size.w, size.h, gx.origin_top_left);
        sg.applyPipeline(self.gpu.scene_copy_pipe);
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = self.gpu.tri_buf;
        bind.views[shd_scene_copy.VIEW_color_tex] = gx.slotTexture(cu.slot);
        bind.views[shd_scene_copy.VIEW_depth_tex] = gx.slotTexture(du.slot);
        bind.samplers[shd_scene_copy.SMP_fetch_smp] = self.gpu.smp_fetch;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
        return .copied;
    }

    pub fn resolveDepth(self: *Render3d, o: struct { gfx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep }) void {
        const gx = o.gfx;
        const mode = o.ss.depth_resolve orelse return;
        const du = o.ss.depth orelse return;
        if (!self.frame.ready or gx.headless) return;
        const samples = gx.slotSamples(o.plan, du.slot);
        const pipe = if (samples > 1) &self.gpu.depth_resolve_pipe else &self.gpu.depth_copy_pipe;
        if (pipe.id == 0) {
            var d: sg.PipelineDesc = .{ .shader = if (samples > 1) gx.programShader("depth_resolve", shd_depth_resolve.depthResolveShaderDesc) else gx.programShader("depth_copy", shd_depth_resolve.depthCopyShaderDesc), .color_count = 0 };
            d.layout.attrs[0] = .{ .format = .FLOAT2 };
            d.colors[0].pixel_format = .NONE;
            // sokol's Vulkan backend switches the depth test off for ALWAYS, and Vulkan then writes no depth.
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
            pipe.* = sg.makePipeline(d);
        }
        const size = gx.slotSize(du.slot);
        var pa = sg.PassAction{};
        pa.depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 };
        sg.beginPass(.{ .action = pa, .attachments = .{ .depth_stencil = gx.slotResolve(du.slot) } });
        sg.applyViewport(0, 0, size.w, size.h, gx.origin_top_left);
        sg.applyPipeline(pipe.*);
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = self.gpu.tri_buf;
        if (samples > 1) {
            bind.views[shd_depth_resolve.VIEW_depth_ms] = gx.slotSamplesTexture(du.slot);
            bind.samplers[shd_depth_resolve.SMP_fetch_smp] = self.gpu.smp_fetch;
        } else {
            bind.views[shd_depth_resolve.VIEW_depth_tex] = gx.slotSamplesTexture(du.slot);
            bind.samplers[shd_depth_resolve.SMP_copy_smp] = self.gpu.smp_fetch;
        }
        sg.applyBindings(bind);
        if (samples > 1) {
            const params = shd_depth_resolve.DepthResolveParams{ .p = .{ @floatFromInt(samples), if (mode == .max) 1 else 0, 0, 0 } };
            sg.applyUniforms(shd_depth_resolve.UB_depth_resolve_params, sg.asRange(&params));
        }
        sg.draw(0, 3, 1);
        sg.endPass();
    }

    fn runMeshPass(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, lists: [2]*const DrawList) void {
        const cu = ss.color.?;
        const color_size = gx.slotSize(cu.slot);
        const du = ss.depth.?;
        const samples = gx.slotSamples(plan, cu.slot);
        var pa = sg.PassAction{};
        pa.colors[0] = if (cu.clear) |cc0| blk: {
            const cc = self.clearColor(cc0);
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
        const copied = ss.scene_copy and self.copyScene(gx, plan, ss) == .copied;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyViewport(0, 0, color_size.w, color_size.h, gx.origin_top_left);
        const blend = ss.stage == .transparent_pass;
        const after_prepass = !blend and du.clear == null and du.slot < max_prepass_slots and self.prepass_depth.isSet(du.slot);
        if (!blend and du.slot < max_prepass_slots) self.scene_depth.set(du.slot);

        var fsf = self.frameBlock(gx, plan, ss, color_size);
        if (copied) fsf.scene_a = .{ 1, 1, 0, 0 } else if (ss.resolved_depth) fsf.scene_a = .{ 0, 1, 0, 0 };
        const ao_slot = aoSlotOf(plan, ss);
        const ssil_slot = ssilSlotOf(plan, ss);
        self.drawMeshes(.{
            .gfx = gx,
            .ss = ss,
            .lists = lists,
            .fsf = &fsf,
            .vp = self.frame.vp,
            .color = self.color_slot_format,
            .samples = samples,
            .blend = blend,
            .prepassed = after_prepass,
            .views = .{
                .light = self.gpu.light_view[self.view_set],
                .scene_color = if (copied) self.scene_copies[self.view_set].color_tex else self.gpu.scene_color_fallback_view,
                .scene_depth = if (copied) self.scene_copies[self.view_set].depth_tex else if (ss.resolved_depth) gx.slotTexture(du.slot) else self.gpu.scene_depth_fallback_view,
                .clusters = self.gpu.gpu_list_tex,
                .ao = if (ao_slot) |sl| gx.slotTexture(sl) else self.ibl.dummyView(),
                .vf = if (self.volfog.lookup(self.view_set)) |l| l.view else self.volfog.dummyView(),
                .gi = if (self.sdfgi.lookup(self.view_set)) |l| l.view else self.sdfgi.dummyView(),
                .ssil = if (ssil_slot) |sl| gx.slotTexture(sl) else self.ibl.dummyView(),
            },
        });
        sg.endPass();
    }

    const MeshViews = struct { light: sg.View, scene_color: sg.View, scene_depth: sg.View, clusters: sg.View, ao: sg.View, vf: sg.View, gi: sg.View, ssil: sg.View };

    fn bindMeshSystem(self: *Render3d, o: struct { gfx: *gfx.Gfx, ss: pl.Scene3DStep, views: MeshViews, bind: *sg.Bindings }) void {
        const bind = o.bind;
        const gx = o.gfx;
        bind.views[fxm.mesh_view_scene_color] = o.views.scene_color;
        bind.views[fxm.mesh_view_scene_depth] = o.views.scene_depth;
        bind.views[shd_pbr.VIEW_sys_light_tex] = o.views.light;
        bind.views[shd_pbr.VIEW_sys_cl_tex] = o.views.clusters;
        bind.views[shd_pbr.VIEW_sys_decal_tex] = self.decal.view();
        bind.samplers[shd_pbr.SMP_sys_decal_smp] = self.decal.sampler();
        bind.views[shd_pbr.VIEW_sys_sun_shadow] = self.gpu.dummy_depth_view;
        bind.views[shd_pbr.VIEW_sys_spot_shadow] = self.gpu.dummy_depth_view;
        bind.views[shd_pbr.VIEW_sys_point_shadow] = self.gpu.dummy_depth_view;
        for (o.ss.reads[0..o.ss.n_reads]) |r| {
            if (self.sun_slot != null and r == self.sun_slot.?) bind.views[shd_pbr.VIEW_sys_sun_shadow] = gx.slotTexture(r);
            if (self.spot_slot != null and r == self.spot_slot.?) bind.views[shd_pbr.VIEW_sys_spot_shadow] = gx.slotTexture(r);
            if (self.point_slot != null and r == self.point_slot.?) bind.views[shd_pbr.VIEW_sys_point_shadow] = gx.slotTexture(r);
        }
        bind.views[shd_pbr.VIEW_sys_ao_tex] = o.views.ao;
        bind.views[shd_pbr.VIEW_sys_vf_tex] = o.views.vf;
        bind.views[shd_pbr.VIEW_sys_gi_tex] = o.views.gi;
        bind.views[shd_pbr.VIEW_sys_ssil_tex] = o.views.ssil;
        bind.views[shd_pbr.VIEW_sys_env_tex] = self.ibl.mapView();
        bind.views[shd_pbr.VIEW_sys_brdf_tex] = self.ibl.lutView();
        bind.views[shd_pbr.VIEW_sys_probe_tex] = self.probe_gpu.view();
        bind.samplers[shd_pbr.SMP_sys_env_smp] = self.ibl.mapSampler();
        bind.samplers[shd_pbr.SMP_sys_lut_smp] = self.ibl.lutSampler();
        bind.samplers[shd_pbr.SMP_sys_vf_smp] = self.volfog.lookupSampler();
        bind.samplers[shd_pbr.SMP_sys_fetch_smp] = self.gpu.smp_fetch;
        bind.samplers[shd_pbr.SMP_sys_shadow_smp] = self.gpu.smp_shadow;
    }

    fn drawTerrain(self: *Render3d, o: struct { gfx: *gfx.Gfx, run: *Run, ss: pl.Scene3DStep, b: Batch, it: *const Item, fsf: *const shd_pbr.SysFsFrame, vp: Mat4, color: sg.PixelFormat, samples: u8, prepassed: bool, views: MeshViews, dim: f32 }) void {
        const it = o.it;
        const u = &o.gfx.uniforms;
        const mesh = &self.frame.models.get(it.asset).meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const key = PipeKey{ .kind = .terrain, .cull = .back, .color = o.color, .samples = o.samples, .prepassed = o.prepassed };
        if (o.run.begin(key)) {
            sg.applyPipeline(self.pipeFor(o.gfx, key));
            const vsf = self.meshFrame(o.vp);
            u.apply(.{ .slot = shd_terrain.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
            u.apply(.{ .slot = shd_terrain.UB_sys_fs_frame, .data = sg.asRange(o.fsf) });
        }
        if (o.run.enter(it.terrain)) {
            self.applyTerrainVs(.{ .gfx = o.gfx, .index = it.terrain });
            self.applyTerrainFs(.{ .gfx = o.gfx, .index = it.terrain });
            var draw_block = std.mem.zeroes(shd_terrain.SysFsDraw);
            draw_block.draw = .{ -1, o.dim, 1, 0 };
            draw_block.draw_b = .{ @floatFromInt(it.layers & 0xfffff), 0, 0, 0 };
            draw_block.uv_map = prim.uv_map;
            u.apply(.{ .slot = shd_terrain.UB_sys_fs_draw, .data = sg.asRange(&draw_block) });
        }
        if (!u.drawable()) return;
        if (o.run.binds(it, o.b)) {
            var bind = sg.Bindings{};
            self.bindVb(&bind, mesh.parts[prim.part].vb, it);
            bind.vertex_buffer_offsets[0] = o.run.vertexOffset(it, bind.vertex_buffer_offsets[0]);
            self.bindInstances(&bind, o.b.first_inst);
            bind.index_buffer = mesh.parts[prim.part].ib;
            self.bindMeshSystem(.{ .gfx = o.gfx, .ss = o.ss, .views = o.views, .bind = &bind });
            self.bindTerrainLooks(.{ .index = it.terrain, .bind = &bind });
            sg.applyBindings(bind);
        }
        o.run.draw(it, o.b, prim.range(it.lod));
        self.stats.draws += 1;
        self.stats.instances += 1;
    }

    fn applyTerrainFs(self: *Render3d, o: struct { gfx: *gfx.Gfx, index: u16 }) void {
        const l = &self.terrains.entries.items[o.index].looks;
        const fs = shd_terrain.TerrainFs{ .tile = l.tile, .roughness = l.roughness, .normal_on = l.normal_on, .layer_on = l.layer_on, .tint = l.tint, .grid = l.grid, .normal_rows = l.normal_rows, .tangent = l.tangent };
        o.gfx.uniforms.apply(.{ .slot = shd_terrain.UB_terrain_fs, .data = sg.asRange(&fs) });
    }

    fn bindTerrainLooks(self: *Render3d, o: struct { index: u16, bind: *sg.Bindings }) void {
        const l = &self.terrains.entries.items[o.index].looks;
        const bind = o.bind;
        bind.views[shd_terrain.VIEW_splat_tex] = l.splat;
        bind.views[shd_terrain.VIEW_normal_map] = l.normal_map;
        inline for (0..terrain.max_layers) |i| {
            bind.views[@field(shd_terrain, std.fmt.comptimePrint("VIEW_albedo{d}", .{i}))] = l.albedo[i];
            bind.views[@field(shd_terrain, std.fmt.comptimePrint("VIEW_normal{d}", .{i}))] = l.normal[i];
        }
        self.ensureTerrainSamplers();
        bind.samplers[shd_terrain.SMP_layer_smp] = self.smp_terrain_layer;
        bind.samplers[shd_terrain.SMP_grid_smp] = self.smp_terrain_grid;
    }

    fn ensureTerrainSamplers(self: *Render3d) void {
        if (self.smp_terrain_layer.id != 0) return;
        self.smp_terrain_layer = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .REPEAT, .max_anisotropy = 8 });
        self.smp_terrain_grid = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    }

    fn drawMeshes(self: *Render3d, o: struct { gfx: *gfx.Gfx, ss: pl.Scene3DStep, lists: [2]*const DrawList, fsf: *const shd_pbr.SysFsFrame, vp: Mat4, color: sg.PixelFormat, samples: u8, blend: bool, prepassed: bool, views: MeshViews }) void {
        const gx = o.gfx;
        const ss = o.ss;
        const u = &gx.uniforms;
        var run = Run.of();
        for (o.lists, 0..) |list, li| for (list.batches.items) |b| {
            const dim: f32 = if (li == 1) context_dim else 0;
            const it = &list.items.items[b.item];
            if (it.terrain != no_terrain) {
                if (o.blend) continue;
                self.drawTerrain(.{ .gfx = gx, .run = &run, .ss = ss, .b = b, .it = it, .fsf = o.fsf, .vp = o.vp, .color = o.color, .samples = o.samples, .prepassed = o.prepassed, .views = o.views, .dim = dim });
                continue;
            }
            const a = self.frame.models.get(it.asset);
            const mesh = &a.meshes[it.mesh];
            const prim = mesh.prims[it.prim];
            const effect: u16 = if (it.effect != no_effect) it.effect else ss.material;
            if (effect == pl.none_effect) continue;
            const ed = gx.effectDesc(effect);
            const cull: fxm.Cull = if (prim.double_sided) .none else ed.cull;
            const key = PipeKey{ .kind = .pbr, .effect = effect, .skinned = it.skinned, .cull = cull, .blend = o.blend, .blend_mode = if (o.blend) ed.blend else .none, .color = o.color, .samples = o.samples, .limiter = self.settings.roughness_limiter, .prepassed = o.prepassed and prim.alpha_cutoff < 0 };
            if (run.begin(key)) {
                sg.applyPipeline(self.pipeFor(gx, key));
                const vsf = self.meshFrame(o.vp);
                u.apply(.{ .slot = shd_pbr.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
                u.apply(.{ .slot = shd_pbr.UB_sys_fs_frame, .data = sg.asRange(o.fsf) });
            }
            var bind = sg.Bindings{};
            self.bindVb(&bind, mesh.parts[prim.part].vb, it);
            self.bindInstances(&bind, b.first_inst);
            bind.index_buffer = mesh.parts[prim.part].ib;
            for (ed.textures) |ts| if (!ts.engineBound()) if (fxm.modelTexture(ts.name)) |k| {
                bind.views[ts.view] = if (k == 3 and it.effect == no_effect) prim.bare.emissive_view else prim.views[k];
            };
            gx.bindMaterial(.{ .ed = ed, .bind = &bind, .assets = self.frame.assets.?, .fallback = self.gpu.smp_material });
            var detail_bound = [2]f32{ 0, 0 };
            for (ed.textures) |ts| if (fxm.detailTexture(ts.name)) |k| {
                if (ts.fixed.len > 0) {
                    detail_bound[k] = 1;
                } else bind.views[ts.view] = self.frame.assets.?.models.defaultView(k);
            };
            for (ed.samplers) |slot| if (slot.model_texture) |k| if (prim.samplers[k].id != 0) {
                bind.samplers[slot.slot] = prim.samplers[k];
            };
            self.bindMeshSystem(.{ .gfx = gx, .ss = ss, .views = o.views, .bind = &bind });
            sg.applyBindings(bind);
            if (usesGameProgram(ed)) {
                gx.applyMaterialBlocks(ed, null, self.frame.assets.?);
            } else {
                const mb = materialBlock(.{ .ed = ed, .prim = prim, .bare = it.effect == no_effect });
                u.apply(.{ .slot = shd_pbr.UB_fs_material, .data = sg.asRange(&mb) });
            }
            var draw_block = std.mem.zeroes(shd_pbr.SysFsDraw);
            draw_block.draw = .{ prim.alpha_cutoff, dim, if (it.gi_off) 0 else 1, if (it.fade < 1) it.fade else 0 };
            draw_block.draw_b = .{ @floatFromInt(it.layers & 0xfffff), detail_bound[0], detail_bound[1], 0 };
            draw_block.uv_map = prim.uv_map;
            u.apply(.{ .slot = shd_pbr.UB_sys_fs_draw, .data = sg.asRange(&draw_block) });
            if (!u.drawable()) continue;
            const rg = prim.range(it.lod);
            sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
            self.stats.draws += 1;
            self.stats.instances += b.count;
        };
    }

    fn runCaptures(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
        const captures = self.probes.pending();
        if (captures.len == 0) return;
        defer self.probes.taken();
        const z = prof.zone("render3d.probe_capture");
        defer z.end();
        const empty: DrawList = .{};
        var drawn = std.EnumSet(Stage3D).empty;
        defer {
            var restore = drawn.iterator();
            while (restore.next()) |stage| if (shadowStep(plan, stage)) |step| self.runDepthPass(gx, plan, step, stage);
        }
        for (captures, 0..) |j, k| {
            drawn.setUnion(self.drawCaptureShadows(gx, plan, k));
            const cs = &self.capture_shadows[k];
            const wk = self.probe_gpu.begin(.{ .res = j.res, .list_w = cluster.list_width, .list_h = cluster.list_rows });
            const res: i32 = @intCast(j.res);
            const near = probe.nearOf(j.far);
            const proj = probe.faceProjection(j.far);
            var fsf = self.frameBlock(gx, plan, ss, .{ .w = res, .h = res });
            fsf.cam_pos = .{ j.pos.x, j.pos.y, j.pos.z, fsf.cam_pos[3] };
            fsf.cluster = .{ near, j.far, @log(j.far / near), @floatFromInt(self.frame.n_lights) };
            fsf.ao_params = @splat(0);
            fsf.ssil_params = @splat(0);
            fsf.vf_a = @splat(0);
            fsf.gi_a = @splat(0);
            fsf.probe_a = @splat(0);
            fsf.scene_a = @splat(0);
            fsf.shadow_a = .{ 0, fsf.shadow_a[1], 1, 0 };
            fsf.sun_params[3] = 0;
            fsf.sun_color[3] = if (cs.sun and fsf.sun_color[3] > 0) 1 else 0;
            fsf.cascade_vp[0] = cs.sun_vp.m;
            fsf.cascade_texel[0] = cs.sun_texel;
            for (0..lights_mod.max_spot_shadows) |i| fsf.spot_vp[i] = cs.spot_vp[i].m;
            fsf.spot_bias = cs.spot_bias;
            fsf.spot_nf = cs.spot_nf;
            if (j.interior and self.ibl.active) {
                fsf.env_mode[0] = 2;
                fsf.env_mode[1] = 0;
                fsf.env_color = .{ j.ambient[0], j.ambient[1], j.ambient[2], 0 };
            }
            for (0..6) |f| {
                const view_m = probe.faceView(j.pos, f);
                self.binClusters(.{ .gfx = gx, .light = self.gpu.capture_light_view[k], .store = self.probe_gpu.list_store, .cv = .{ .view = view_m, .near = near, .far = j.far, .half_x = 1, .half_y = 1 }, .probes = 0 });
                var pa = sg.PassAction{};
                pa.colors[0] = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
                pa.depth = .{ .load_action = .CLEAR, .store_action = .DONTCARE, .clear_value = 1 };
                var at = sg.Attachments{};
                at.colors[0] = wk.face_att[f];
                at.depth_stencil = wk.depth_att;
                sg.beginPass(.{ .action = pa, .attachments = at });
                sg.applyViewport(0, 0, res, res, gx.origin_top_left);
                const vm = view_m.m;
                fsf.view_z = .{ vm[2], vm[6], vm[10], vm[14] };
                self.drawMeshes(.{
                    .gfx = gx,
                    .ss = ss,
                    .lists = .{ &self.probe_lists[k], &empty },
                    .fsf = &fsf,
                    .vp = proj.mul(view_m),
                    .color = .RGBA16F,
                    .samples = 1,
                    .blend = false,
                    .prepassed = false,
                    .views = .{
                        .light = self.gpu.capture_light_view[k],
                        .scene_color = self.gpu.scene_color_fallback_view,
                        .scene_depth = self.gpu.scene_depth_fallback_view,
                        .clusters = self.probe_gpu.list_tex,
                        .ao = self.ibl.dummyView(),
                        .vf = self.volfog.dummyView(),
                        .gi = self.sdfgi.dummyView(),
                        .ssil = self.ibl.dummyView(),
                    },
                });
                if (!j.interior and self.ibl.active and self.frame.env != null) {
                    sg.applyPipeline(self.ibl.skyPipeline(gx, .RGBA16F, 1));
                    const face = probe.faces[f];
                    self.ibl.drawSky(.{
                        .env = &self.frame.env.?,
                        .view = .{ .right = face.fwd.cross(face.up), .up = face.up, .forward = face.fwd, .tan_x = 1, .tan_y = 1, .width = @floatFromInt(res), .height = @floatFromInt(res) },
                        .sun = if (self.frame.sun) |sun| .{ .to_sun = sun.to_sun, .color = sun.color } else null,
                        .fog = if (self.fogOf()) |fg| .{ .fog = fg, .cam = .{ j.pos.x, j.pos.y, j.pos.z, j.far } } else null,
                        .vf = .{ .view = self.volfog.dummyView(), .sampler = self.volfog.lookupSampler(), .a = @splat(0), .b = @splat(0), .c = @splat(1) },
                    });
                }
                sg.endPass();
            }
            self.probe_gpu.finish(gx, j.slot);
        }
    }

    fn shadowStep(plan: *const pl.Plan, stage: Stage3D) ?pl.Scene3DStep {
        for (plan.steps) |st| switch (st.data) {
            .scene3d => |ss| if (ss.stage == stage and st.output == 0 and plan.passes[st.pass].on) return ss,
            else => {},
        };
        return null;
    }

    fn drawCaptureShadows(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, k: usize) std.EnumSet(Stage3D) {
        var drawn = std.EnumSet(Stage3D).empty;
        const cs = &self.capture_shadows[k];
        const wanted = [_]struct { stage: Stage3D, on: bool }{
            .{ .stage = .sun_shadow, .on = cs.sun },
            .{ .stage = .spot_shadows, .on = cs.n_spot > 0 },
            .{ .stage = .point_shadows, .on = cs.n_point > 0 },
        };
        for (wanted) |wt| {
            if (!wt.on) continue;
            const step = shadowStep(plan, wt.stage) orelse continue;
            const du = step.depth.?;
            var at = sg.Attachments{};
            at.depth_stencil = gx.slotAttachment(du.slot);
            const size = gx.slotSize(du.slot);
            sg.beginPass(.{ .action = depthAction(du), .attachments = at });
            switch (wt.stage) {
                .sun_shadow => {
                    const r = shadow.atlasRect(0, @intCast(size.w));
                    applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                    self.drawDepthList(.{ .gfx = gx, .list = &self.probe_sun_lists[k], .vp = cs.sun_vp, .cull = .none });
                },
                .spot_shadows => for (0..cs.n_spot) |i| {
                    const r = shadow.atlasRect(@intCast(i), @intCast(size.w));
                    applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                    self.drawDepthList(.{ .gfx = gx, .list = &self.probe_spot_lists[k][i], .vp = cs.spot_vp[i], .cull = .none });
                },
                .point_shadows => for (0..cs.n_point) |i| for (0..shadow.faces_per_light) |f| {
                    const list = &self.probe_point_lists[k][i * shadow.faces_per_light + f];
                    if (list.batches.items.len == 0) continue;
                    const r = shadow.pointRect(@intCast(i), @intCast(f), self.point_tile);
                    applyViewportTile(gx, @intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                    self.drawDepthList(.{ .gfx = gx, .list = list, .vp = cs.point_vp[i][f], .cull = .none });
                },
                else => unreachable,
            }
            sg.endPass();
            drawn.insert(wt.stage);
        }
        return drawn;
    }

    fn drawVelocity(self: *Render3d, o: struct { gfx: *gfx.Gfx, list: *const DrawList, fmt: sg.PixelFormat, vsf: *const shd_velocity.SysVsFrame, prev: bool, kind: VelocityKind, scene_depth: bool }) void {
        const u = &o.gfx.uniforms;
        var run = Run.of();
        for (o.list.batches.items) |b| {
            const it = &o.list.items.items[b.item];
            const mesh = &self.frame.models.get(it.asset).meshes[it.mesh];
            const prim = mesh.prims[it.prim];
            if (it.terrain != no_terrain) {
                if (o.kind != .opaque_) continue;
                const key = PipeKey{ .kind = .terrain_velocity, .cull = .back, .color = o.fmt, .prepassed = o.scene_depth };
                if (run.begin(key)) {
                    sg.applyPipeline(self.pipeFor(o.gfx, key));
                    const vsf = shd_terrain.SysVsFrame{ .view_proj = o.vsf.view_proj, .cur_vp = o.vsf.cur_vp, .prev_vp = o.vsf.prev_vp, .time = .{ self.time_now, if (o.prev) self.time_prev else self.time_now, 0, 0 } };
                    u.apply(.{ .slot = shd_terrain.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
                }
                if (run.enter(it.terrain)) {
                    self.applyTerrainVs(.{ .gfx = o.gfx, .index = it.terrain, .prev = o.prev });
                    const fb = shd_terrain.SysFsFade{ .fade = .{ 1, 0, 0, 0 } };
                    u.apply(.{ .slot = shd_terrain.UB_sys_fs_fade, .data = sg.asRange(&fb) });
                }
                if (!u.drawable()) continue;
                if (run.binds(it, b)) {
                    var bind = sg.Bindings{};
                    self.bindVb(&bind, mesh.parts[prim.part].vb, it);
                    self.bindPrevVb(&bind, it);
                    bind.vertex_buffer_offsets[0] = run.vertexOffset(it, bind.vertex_buffer_offsets[0]);
                    bind.vertex_buffer_offsets[4] = run.vertexOffset(it, bind.vertex_buffer_offsets[4]);
                    self.bindInstances(&bind, b.first_inst);
                    bind.vertex_buffers[3] = if (o.prev) self.gpu.prev_buf[self.view_set] else self.gpu.inst_buf[self.view_set];
                    bind.vertex_buffer_offsets[3] = @intCast((if (o.prev) b.first_prev else b.first_inst) * 48);
                    bind.index_buffer = mesh.parts[prim.part].ib;
                    sg.applyBindings(bind);
                }
                run.draw(it, b, prim.range(it.lod));
                continue;
            }
            const effect: u16 = if (it.effect != no_effect) it.effect else if (o.kind == .blended) self.transparent_material else self.opaque_material;
            const moving = effect != pl.none_effect and o.gfx.effectDesc(effect).velocity_program.len > 0;
            const this: VelocityKind = if (o.kind == .blended) .blended else if (moving) .opaque_ else if (prim.alpha_cutoff >= 0) .masked else .opaque_;
            if (this != o.kind) continue;
            const cull: fxm.Cull = if (prim.double_sided) .none else .back;
            if (moving) {
                const key = PipeKey{ .kind = .velocity_mesh, .effect = effect, .skinned = it.skinned, .cull = cull, .color = o.fmt, .blend = o.kind == .blended, .prepassed = o.scene_depth and o.kind != .blended };
                if (run.begin(key)) {
                    sg.applyPipeline(self.pipeFor(o.gfx, key));
                    const vsf = shd_pbr.SysVsFrame{ .view_proj = o.vsf.view_proj, .cur_vp = o.vsf.cur_vp, .prev_vp = o.vsf.prev_vp, .time = .{ self.time_now, if (o.prev) self.time_prev else self.time_now, 0, 0 } };
                    u.apply(.{ .slot = shd_pbr.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
                    o.gfx.applyMaterialBlocks(o.gfx.effectDesc(effect), .vs, self.frame.assets.?);
                }
                const fb = shd_velocity.SysFsFade{ .fade = .{ if (it.fade < 1) it.fade else 1, 0, 0, 0 } };
                u.apply(.{ .slot = mesh_fade_slot, .data = sg.asRange(&fb) });
                if (!u.drawable()) continue;
                var bind = sg.Bindings{};
                self.bindVb(&bind, mesh.parts[prim.part].vb, it);
                self.bindPrevVb(&bind, it);
                self.bindInstances(&bind, b.first_inst);
                bind.vertex_buffers[3] = if (o.prev) self.gpu.prev_buf[self.view_set] else self.gpu.inst_buf[self.view_set];
                bind.vertex_buffer_offsets[3] = @intCast((if (o.prev) b.first_prev else b.first_inst) * 48);
                bind.index_buffer = mesh.parts[prim.part].ib;
                sg.applyBindings(bind);
                const rg = prim.range(it.lod);
                sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
                continue;
            }
            const cut = o.kind != .opaque_;
            const key = PipeKey{ .kind = .velocity, .skinned = it.skinned, .cull = cull, .color = o.fmt, .fade = !cut and it.fade < 1, .cut = cut, .blend = o.kind == .blended, .prepassed = o.scene_depth and o.kind != .blended };
            if (run.begin(key)) {
                sg.applyPipeline(self.pipeFor(o.gfx, key));
                u.apply(.{ .slot = shd_velocity.UB_sys_vs_frame, .data = sg.asRange(o.vsf) });
            }
            if (key.fade) {
                const fb = shd_velocity.SysFsFade{ .fade = .{ it.fade, 0, 0, 0 } };
                u.apply(.{ .slot = shd_velocity.UB_sys_fs_fade, .data = sg.asRange(&fb) });
            }
            var bind = sg.Bindings{};
            self.bindVb(&bind, mesh.parts[prim.part].vb, it);
            self.bindPrevVb(&bind, it);
            self.bindInstances(&bind, b.first_inst);
            bind.vertex_buffers[3] = if (o.prev) self.gpu.prev_buf[self.view_set] else self.gpu.inst_buf[self.view_set];
            bind.vertex_buffer_offsets[3] = @intCast((if (o.prev) b.first_prev else b.first_inst) * 48);
            bind.index_buffer = mesh.parts[prim.part].ib;
            if (cut) {
                if (effect == pl.none_effect) continue;
                const alpha = materialBlock(.{ .ed = o.gfx.effectDesc(effect), .prim = prim, .bare = it.effect == no_effect }).base_color[3];
                const fc = shd_velocity.SysFsCut{ .cut = .{ if (o.kind == .blended) blend_velocity_alpha else prim.alpha_cutoff, if (it.fade < 1) it.fade else 1, alpha, 0 }, .uv_map = .{ prim.uv_map[0], prim.uv_map[1] } };
                u.apply(.{ .slot = shd_velocity.UB_sys_fs_cut, .data = sg.asRange(&fc) });
                bind.views[shd_velocity.VIEW_base_tex] = prim.views[0];
                bind.samplers[shd_velocity.SMP_smp] = if (prim.samplers[0].id != 0) prim.samplers[0] else self.gpu.smp_material;
            }
            if (!u.drawable()) continue;
            sg.applyBindings(bind);
            const rg = prim.range(it.lod);
            sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
        }
    }

    fn runVelocityPass(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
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
        vsf.view_proj = self.frame.vp.m;
        vsf.cur_vp = if (self.frame.taa_on) self.taa.vp.m else self.frame.vp.m;
        vsf.prev_vp = if (self.frame.taa_on) self.taa.prev_vp.m else self.frame.vp.m;
        const scene_depth = du.clear == null and du.slot < max_prepass_slots and self.scene_depth.isSet(du.slot);
        self.drawVelocity(.{ .gfx = gx, .list = &self.camera_opaque, .fmt = fmt, .vsf = &vsf, .prev = self.frame.taa_on, .kind = .opaque_, .scene_depth = scene_depth });
        self.drawVelocity(.{ .gfx = gx, .list = &self.camera_opaque, .fmt = fmt, .vsf = &vsf, .prev = self.frame.taa_on, .kind = .masked, .scene_depth = scene_depth });
        if (self.frame.taa_on) {
            self.drawVelocity(.{ .gfx = gx, .list = &self.context_opaque, .fmt = fmt, .vsf = &vsf, .prev = false, .kind = .opaque_, .scene_depth = scene_depth });
            self.drawVelocity(.{ .gfx = gx, .list = &self.context_opaque, .fmt = fmt, .vsf = &vsf, .prev = false, .kind = .masked, .scene_depth = scene_depth });
        }

        sg.applyPipeline(self.pipeFor(gx, .{ .kind = .velocity_sky, .cull = .none, .color = fmt }));
        var sm = std.mem.zeroes(shd_velocity.SkyMotion);
        if (!self.frame.taa_on or self.taa.ortho) {
            sm.turn = Mat4.identity.m;
            const t = if (self.frame.taa_on) self.taa.tan else self.tanOf(self.frame.view);
            sm.tans = .{ t[0], t[1], t[0], t[1] };
        } else {
            sm.turn = rotationOnly(self.taa.prev_view_m).mul(rotationOnly(self.taa.view_m).transposed()).m;
            sm.tans = .{ self.taa.tan[0], self.taa.tan[1], self.taa.prev_tan[0], self.taa.prev_tan[1] };
        }
        sg.applyUniforms(shd_velocity.UB_sky_motion, sg.asRange(&sm));
        var tri = sg.Bindings{};
        tri.vertex_buffers[0] = self.gpu.tri_buf;
        sg.applyBindings(tri);
        sg.draw(0, 3, 1);
        if (self.frame.taa_on) {
            self.drawVelocity(.{ .gfx = gx, .list = &self.camera_transparent, .fmt = fmt, .vsf = &vsf, .prev = true, .kind = .blended, .scene_depth = false });
            self.drawVelocity(.{ .gfx = gx, .list = &self.context_transparent, .fmt = fmt, .vsf = &vsf, .prev = false, .kind = .blended, .scene_depth = false });
        }
        particles.drawVelocity(self.particleView(gx, vsf.cur_vp, vsf.prev_vp), fmt);
        sg.endPass();
    }

    fn runSsrPass(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, enabled: bool) void {
        _ = plan;
        const cu = ss.color.?;
        const scene = gx.slotTexture(ss.reads[0]);
        const out = gx.slotAttachment(cu.slot);
        const e = self.frame.env orelse {
            self.ssr.copy(scene, out);
            return;
        };
        if (!enabled or !e.enabled or !self.ibl.active or self.frame.view.ortho) {
            self.ssr.copy(scene, out);
            return;
        }
        const size = gx.slotSize(cu.slot);
        self.ssr.beginGbuffer(self.view_set, size.w, size.h, e.ssr_half_resolution);

        var fsf = std.mem.zeroes(shd_ssr.SsrGFrame);
        const v = self.frame.view;
        fsf.cam_pos = .{ v.pos.x, v.pos.y, v.pos.z, if (gx.origin_top_left) 1 else 0 };
        fsf.viewport = .{ @floatFromInt(size.w), @floatFromInt(size.h), 1.0 / @as(f32, @floatFromInt(size.w)), 1.0 / @as(f32, @floatFromInt(size.h)) };
        const vm = self.frame.view_m.m;
        fsf.view_z = .{ vm[2], vm[6], vm[10], vm[14] };
        if (self.fogOf()) |fg| fsf.fog_a = fg.a;
        const ao_view: ?sg.View = if (ss.n_reads > 1) gx.slotTexture(ss.reads[1]) else null;
        if (ao_view != null) fsf.ao_params = .{ 1, 0, 0, 0 };
        const vf_lookup = self.volfog.lookup(self.view_set);
        if (vf_lookup) |l| {
            fsf.vf_a = l.a;
            fsf.vf_c = l.c;
        }
        var vsf: shd_ssr.SysVsFrame = undefined;
        vsf.view_proj = self.frame.vp.m;
        comptime std.debug.assert(@sizeOf(shd_ssr.SsrGFrame) == @sizeOf(shd_terrain.SsrGFrame));

        const u = &gx.uniforms;
        var run = Run.of();
        for (self.camera_opaque.batches.items) |b| {
            const it = &self.camera_opaque.items.items[b.item];
            const mesh = &self.frame.models.get(it.asset).meshes[it.mesh];
            const prim = mesh.prims[it.prim];
            if (it.terrain != no_terrain) {
                const key = PipeKey{ .kind = .terrain_ssr, .cull = .back };
                if (run.begin(key)) {
                    sg.applyPipeline(self.pipeFor(gx, key));
                    const tvsf = self.meshFrame(self.frame.vp);
                    u.apply(.{ .slot = shd_terrain.UB_sys_vs_frame, .data = sg.asRange(&tvsf) });
                    u.apply(.{ .slot = shd_terrain.UB_ssr_g_frame, .data = sg.asRange(&fsf) });
                }
                if (run.enter(it.terrain)) {
                    self.applyTerrainVs(.{ .gfx = gx, .index = it.terrain });
                    self.applyTerrainFs(.{ .gfx = gx, .index = it.terrain });
                }
                if (!u.drawable()) continue;
                if (run.binds(it, b)) {
                    var bind = sg.Bindings{};
                    self.bindVb(&bind, mesh.parts[prim.part].vb, it);
                    bind.vertex_buffer_offsets[0] = run.vertexOffset(it, bind.vertex_buffer_offsets[0]);
                    self.bindInstances(&bind, b.first_inst);
                    bind.index_buffer = mesh.parts[prim.part].ib;
                    self.bindTerrainLooks(.{ .index = it.terrain, .bind = &bind });
                    bind.views[shd_terrain.VIEW_g_brdf_tex] = self.ibl.lutView();
                    bind.views[shd_terrain.VIEW_g_ao_tex] = ao_view orelse self.ibl.dummyView();
                    bind.views[shd_terrain.VIEW_g_vf_tex] = if (vf_lookup) |l| l.view else self.volfog.dummyView();
                    bind.samplers[shd_terrain.SMP_g_lut_smp] = self.ibl.lutSampler();
                    bind.samplers[shd_terrain.SMP_g_vf_smp] = self.volfog.lookupSampler();
                    sg.applyBindings(bind);
                }
                run.draw(it, b, prim.range(it.lod));
                continue;
            }
            const effect: u16 = if (it.effect != no_effect) it.effect else self.opaque_material;
            if (effect == pl.none_effect) continue;
            const ed = gx.effectDesc(effect);
            const key = PipeKey{ .kind = .ssr_gbuf, .skinned = it.skinned, .cull = if (prim.double_sided) .none else ed.cull };
            if (run.begin(key)) {
                sg.applyPipeline(self.pipeFor(gx, key));
                u.apply(.{ .slot = shd_ssr.UB_sys_vs_frame, .data = sg.asRange(&vsf) });
                u.apply(.{ .slot = shd_ssr.UB_ssr_g_frame, .data = sg.asRange(&fsf) });
            }
            var bind = sg.Bindings{};
            self.bindVb(&bind, mesh.parts[prim.part].vb, it);
            self.bindInstances(&bind, b.first_inst);
            bind.index_buffer = mesh.parts[prim.part].ib;
            bind.views[shd_ssr.VIEW_base_tex] = prim.views[0];
            bind.views[shd_ssr.VIEW_normal_tex] = prim.views[1];
            bind.views[shd_ssr.VIEW_orm_tex] = prim.views[2];
            if (!usesGameProgram(ed)) for (ed.textures) |ts| if (ts.fixed.len > 0 and ts.view <= shd_ssr.VIEW_orm_tex) {
                bind.views[ts.view] = self.frame.assets.?.materialTexture(.{ .path = ts.fixed, .srgb = ts.srgb, .mips = ts.mips }).view;
            };
            bind.views[shd_ssr.VIEW_g_brdf_tex] = self.ibl.lutView();
            bind.views[shd_ssr.VIEW_g_ao_tex] = ao_view orelse self.ibl.dummyView();
            bind.views[shd_ssr.VIEW_g_vf_tex] = if (vf_lookup) |l| l.view else self.volfog.dummyView();
            bind.samplers[shd_ssr.SMP_smp] = if (prim.samplers[0].id != 0) prim.samplers[0] else self.gpu.smp_material;
            bind.samplers[shd_ssr.SMP_normal_smp] = if (prim.samplers[1].id != 0) prim.samplers[1] else self.gpu.smp_material;
            bind.samplers[shd_ssr.SMP_orm_smp] = if (prim.samplers[2].id != 0) prim.samplers[2] else self.gpu.smp_material;
            bind.samplers[shd_ssr.SMP_g_lut_smp] = self.ibl.lutSampler();
            bind.samplers[shd_ssr.SMP_g_vf_smp] = self.volfog.lookupSampler();
            sg.applyBindings(bind);
            const mb = materialBlock(.{ .ed = ed, .prim = prim, .bare = it.effect == no_effect });
            comptime std.debug.assert(@sizeOf(@TypeOf(mb)) == @sizeOf(shd_ssr.FsMaterial));
            u.apply(.{ .slot = shd_ssr.UB_fs_material, .data = sg.asRange(&mb) });
            var draw_block = std.mem.zeroes(shd_ssr.SsrGDraw);
            draw_block.draw = .{ prim.alpha_cutoff, 0, 0, if (it.fade < 1) it.fade else 0 };
            draw_block.uv_map = prim.uv_map;
            u.apply(.{ .slot = shd_ssr.UB_ssr_g_draw, .data = sg.asRange(&draw_block) });
            if (!u.drawable()) continue;
            const rg = prim.range(it.lod);
            sg.draw(@intCast(rg.first_index), @intCast(rg.index_count), @intCast(b.count));
        }

        const pm = self.frame.proj.m;
        self.ssr.finish(.{
            .set = self.view_set,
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
            .noise_phase = if (self.frame.taa_on) @floatFromInt(self.taa.frame_no % 16 + 1) else 0,
            .env_scale = if (e.reflections) e.energy * e.reflection_energy else 0,
            .env_top_mip = @floatFromInt(ibl.levels - 1),
            .env_view = self.ibl.mapView(),
            .env_smp = self.ibl.mapSampler(),
            .cam_pos = .{ v.pos.x, v.pos.y, v.pos.z },
            .probes = self.probes.n_packed,
            .probe_row = probe_row,
            .light_view = self.gpu.light_view[self.view_set],
            .probe_view = self.probe_gpu.view(),
        });
    }

    pub fn endView(self: *Render3d, gx: *gfx.Gfx) void {
        if (self.ssil_scene_slot) |sl| self.ssil.capture(self.view_set, gx.slotTexture(sl));
        self.ssil_scene_slot = null;
    }

    fn runSsilPass(self: *Render3d, gx: *gfx.Gfx, ss: pl.Scene3DStep) void {
        const e = self.frame.env orelse return;
        if (!e.enabled or self.frame.view.ortho) return;
        const cu = ss.color.?;
        const size = gx.slotSize(cu.slot);
        const pm = self.frame.proj.m;
        self.ssil_scene_slot = ss.reads[1];
        (ssil.Run{
            .pass = &self.ssil,
            .set = self.view_set,
            .depth = gx.slotTexture(ss.reads[0]),
            .scene = gx.slotTexture(ss.reads[1]),
            .out = gx.slotAttachment(cu.slot),
            .proj = .{ pm[0], pm[5], pm[8], pm[9] },
            .view_m = self.frame.view_m,
            .view = self.frame.view,
            .w = size.w,
            .h = size.h,
            .near = self.frame.view.near,
            .far = self.frame.view.far,
            .radius = e.ssil_radius,
            .intensity = e.ssil_intensity,
            .sharpness = e.ssil_sharpness,
            .normal_rejection = e.ssil_normal_rejection,
            .half = e.ssil_half_resolution,
            .cuts = if (self.game_world) |gw| cam3d.brain(gw).cuts else 0,
            .epoch = self.reset_epoch,
        }).run();
    }

    fn runGlowPass(self: *Render3d, gx: *gfx.Gfx, ss: pl.Scene3DStep, enabled: bool) void {
        const cu = ss.color.?;
        const scene = gx.slotTexture(ss.reads[0]);
        const out = gx.slotAttachment(cu.slot);
        const size = gx.slotSize(cu.slot);
        const e = self.frame.env orelse {
            self.glow.copy(scene, out, size.w, size.h);
            return;
        };
        if (!enabled or !e.enabled) {
            self.glow.copy(scene, out, size.w, size.h);
            return;
        }
        (glow.Run{ .pass = &self.glow, .set = self.view_set, .scene = scene, .out = out, .w = size.w, .h = size.h, .p = glow.Params.of(&e, self.frame.assets.?) }).run();
    }

    fn runExposurePass(self: *Render3d, gx: *gfx.Gfx, ss: pl.Scene3DStep, enabled: bool) void {
        const cu = ss.color.?;
        const scene = gx.slotTexture(ss.reads[0]);
        const out = gx.slotAttachment(cu.slot);
        const size = gx.slotSize(cu.slot);
        const p = exposure.Params.of(self.frame.view.exposure);
        if (!enabled or !p.active()) {
            self.exposure.copy(.{ .set = self.view_set, .scene = scene, .out = out, .w = size.w, .h = size.h });
            return;
        }
        const q = self.frame.view.rot;
        (exposure.Run{
            .pass = &self.exposure,
            .set = self.view_set,
            .scene = scene,
            .out = out,
            .w = size.w,
            .h = size.h,
            .p = p,
            .dt = gx.frame_dt,
            .cuts = if (self.game_world) |gw| cam3d.brain(gw).cuts else 0,
            .epoch = self.reset_epoch,
            .pos = .{ self.frame.view.pos.x, self.frame.view.pos.y, self.frame.view.pos.z },
            .rot = .{ q.x, q.y, q.z, q.w },
        }).run();
    }

    fn runDofPass(self: *Render3d, gx: *gfx.Gfx, ss: pl.Scene3DStep, enabled: bool) void {
        const cu = ss.color.?;
        const scene = gx.slotTexture(ss.reads[0]);
        const out = gx.slotAttachment(cu.slot);
        const size = gx.slotSize(cu.slot);
        const v = self.frame.view;
        if (!enabled or !v.dof.active()) {
            self.dof.copy(scene, out, size.w, size.h);
            return;
        }
        const dsize = gx.slotSize(ss.reads[1]);
        (dof.Run{
            .pass = &self.dof,
            .set = self.view_set,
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

    fn runSkyPass(self: *Render3d, gx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep) void {
        const cu = ss.color.?;
        const du = ss.depth.?;
        const env_ptr: ?*const envm.Environment = if (self.ibl.active and self.frame.env != null and self.settings.debug != .ao) &self.frame.env.? else null;
        if (env_ptr == null and cu.clear == null and du.clear == null and !cu.resolve) return;
        const size = gx.slotSize(cu.slot);
        const samples = gx.slotSamples(plan, cu.slot);
        var pa = sg.PassAction{};
        pa.colors[0] = if (cu.clear) |cc0| blk: {
            const cc = self.clearColor(cc0);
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
            sg.applyPipeline(self.ibl.skyPipeline(gx, gfx.slotFormat(plan, cu.slot), samples));
            const vm = self.frame.view_m.m;
            self.ibl.drawSky(.{ .env = e, .view = .{
                .right = Vec3.v(vm[0], vm[4], vm[8]),
                .up = Vec3.v(vm[1], vm[5], vm[9]),
                .forward = Vec3.v(-vm[2], -vm[6], -vm[10]),
                .tan_x = 1.0 / self.frame.proj.m[0],
                .tan_y = 1.0 / self.frame.proj.m[5],
                .width = @floatFromInt(size.w),
                .height = @floatFromInt(size.h),
                .jitter = self.frame.jitter,
            }, .sun = if (self.frame.sun) |s| .{ .to_sun = s.to_sun, .color = s.color } else null, .fog = if (self.fogOf()) |fg| .{
                .fog = fg,
                .cam = .{ self.frame.view.pos.x, self.frame.view.pos.y, self.frame.view.pos.z, self.frame.view.far },
            } else null, .vf = if (self.volfog.lookup(self.view_set)) |l| .{ .view = l.view, .sampler = self.volfog.lookupSampler(), .a = l.a, .b = l.b, .c = l.c } else .{ .view = self.volfog.dummyView(), .sampler = self.volfog.lookupSampler(), .a = @splat(0), .b = @splat(0), .c = @splat(1) } });
        }
        sg.endPass();
    }

    pub fn runStep(self: *Render3d, o: struct { gfx: *gfx.Gfx, plan: *const pl.Plan, ss: pl.Scene3DStep, on: bool }) void {
        const gx = o.gfx;
        const plan = o.plan;
        const ss = o.ss;
        const enabled = o.on;
        if (!self.frame.ready or gx.headless) return;
        const needed = gx.uniforms.needed;
        defer self.stats.uniform_bytes.getPtr(ss.stage).* += gx.uniforms.needed - needed;
        switch (ss.stage) {
            .depth_prepass, .sun_shadow, .spot_shadows, .point_shadows => self.runDepthPass(gx, plan, ss, ss.stage),
            .light_binning => self.binClusters(.{ .gfx = gx, .light = self.gpu.light_view[self.view_set], .store = self.gpu.gpu_list_store, .cv = self.cluster_view, .probes = self.probes.n_packed }),
            .volumetric_fog => self.runVolfog(gx, plan, ss),
            .opaque_pass => {
                self.runCaptures(gx, plan, ss);
                self.runMeshPass(gx, plan, ss, .{ &self.camera_opaque, &self.context_opaque });
            },
            .transparent_pass => self.runMeshPass(gx, plan, ss, .{ &self.camera_transparent, &self.context_transparent }),
            .sky => self.runSkyPass(gx, plan, ss),
            .velocity => {
                const gw = self.game_world.?;
                self.particles.flushFrame(gx, particles.Emitters.of(gw), trail.Trails.of(gw));
                self.runVelocityPass(gx, plan, ss);
            },
            .ssr => self.runSsrPass(gx, plan, ss, enabled),
            .ssil => self.runSsilPass(gx, ss),
            .glow => self.runGlowPass(gx, ss, enabled),
            .dof => self.runDofPass(gx, ss, enabled),
            .exposure => self.runExposurePass(gx, ss, enabled),
            .sdfgi => self.runSdfgi(gx),
            .particles => particles.run(plan, ss, self.particleView(gx, if (self.frame.taa_on) self.taa.vp.m else self.frame.vp.m, if (self.frame.taa_on) self.taa.prev_vp.m else self.frame.vp.m)),
        }
    }

    /// The hook of the debug line pass (`debug_pass.zig`): the projection of the view being drawn, without
    /// the jitter. With `depth`, the depth of the view's opaque meshes is drawn into that attachment
    /// (`w` x `h` pixels) first, with the same projection. Null before the first frame. Not inside a pass.
    pub fn debugView(self: *Render3d, gx: *gfx.Gfx, depth: ?sg.View, w: i32, h: i32) ?Mat4 {
        if (!self.frame.ready) return null;
        if (depth) |att| {
            var at = sg.Attachments{};
            at.depth_stencil = att;
            var pa = sg.PassAction{};
            pa.depth = .{ .load_action = .CLEAR, .store_action = .STORE, .clear_value = 1 };
            const draws = self.stats.draws;
            self.depth_pass_samples = 1;
            sg.beginPass(.{ .action = pa, .attachments = at });
            sg.applyViewport(0, 0, w, h, gx.origin_top_left);
            self.drawOpaqueDepth(gx, &self.camera_opaque, self.frame.vp_still);
            self.drawOpaqueDepth(gx, &self.context_opaque, self.frame.vp_still);
            sg.endPass();
            self.stats.draws = draws;
        }
        return self.frame.vp_still;
    }

    fn particleView(self: *Render3d, gx: *gfx.Gfx, cur: [16]f32, prev: [16]f32) particles.View {
        return .{
            .gfx = gx,
            .assets = self.frame.assets.?,
            .trails = trail.Trails.of(self.game_world.?),
            .emitters = particles.Emitters.of(self.game_world.?),
            .pipes = &self.trails,
            .particle_pipes = &self.particles,
            .view_proj = self.frame.vp,
            .right = Vec3.v(self.frame.view_m.m[0], self.frame.view_m.m[4], self.frame.view_m.m[8]),
            .up = Vec3.v(self.frame.view_m.m[1], self.frame.view_m.m[5], self.frame.view_m.m[9]),
            .pos = self.frame.view.pos,
            .near = self.frame.view.near,
            .far = self.frame.view.far,
            .ortho = self.frame.view.ortho,
            .cur_vp = .{ .m = cur },
            .prev_vp = .{ .m = prev },
        };
    }

    fn forget(self: *Render3d, w: *ecs.World) void {
        self.terrains.forget(w, if (Assets.of(w)) |a| &a.models else null);
        if (self.context_world == w) self.context_world = null;
        if (self.game_world != w) return;
        self.game_world = null;
        self.palettes = null;
        self.frame.ready = false;
    }

    /// Frees the memory the renderer holds. Its device objects end with the device.
    pub fn deinit(self: *Render3d) void {
        self.terrains.deinit();
        self.occlusion.deinit();
        self.particles.deinit();
        self.trails.deinit();
        self.ibl.deinit();
        self.sdfgi.deinit();
        self.occ_clip.deinit(alloc);
        self.occ_list.deinit(alloc);
        self.gi_statics.deinit(alloc);
        self.gi_patches.deinit(alloc);
        self.gi_lights.deinit(alloc);
        self.probes.deinit();
        self.probe_ents.deinit(alloc);
        self.probe_masks.deinit(alloc);
        for (&self.probe_lists) |*l| l.deinit();
        for (&self.probe_sun_lists) |*l| l.deinit();
        for (&self.probe_spot_lists) |*ls| for (ls) |*l| l.deinit();
        for (&self.probe_point_lists) |*ls| for (ls) |*l| l.deinit();
        for ([_]*DrawList{ &self.camera_opaque, &self.camera_transparent, &self.context_opaque, &self.context_transparent }) |l| l.deinit();
        for (&self.sun_lists) |*l| l.deinit();
        for (&self.spot_lists) |*l| l.deinit();
        for (&self.point_lists) |*l| l.deinit();
        self.inst_rows.deinit(alloc);
        self.inst_looks.deinit(alloc);
        self.prev_inst_rows.deinit(alloc);
        self.prev_pool.deinit(alloc);
        self.poses.deinit(alloc);
        self.pal_stage.deinit(alloc);
        self.pal_rest.deinit(alloc);
        self.pal_rest_at.deinit(alloc);
        self.morph_jobs.deinit(alloc);
        self.morph_index.deinit(alloc);
        for (&self.morph_sets) |*ms| for (&ms.slots) |*sl| sl.deinit(alloc);
        self.skin_jobs.deinit(alloc);
        self.skin_index.deinit(alloc);
        self.skin_shared.deinit(alloc);
        self.skin_order.deinit(alloc);
        self.pipes.deinit(alloc);
        self.extract_order.deinit(alloc);
        if (self.ents.len > 0) alloc.free(self.ents);
        self.surface_fx.deinit(alloc);
        self.instance_hidden.deinit(alloc);
        if (self.context_ents.len > 0) alloc.free(self.context_ents);
    }
};

test "render3d: sort keys group by material, skinning, asset, mesh and primitive" {
    const a = makeKey(1, false, 3, 2, 1);
    const b = makeKey(1, false, 3, 2, 2);
    const c = makeKey(2, false, 0, 0, 0);
    const d = makeKey(1, true, 0, 0, 0);
    try std.testing.expect(a < b);
    try std.testing.expect(b < c);
    try std.testing.expect(b < d);
}

test "render3d: extraction culls, sorts front to back and groups equal meshes into one instanced draw" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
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
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 41), r.stats.entities);
    try std.testing.expectEqual(in_front, r.stats.visible);
    try std.testing.expectEqual(@as(u32, 1), r.frame.n_lights);
    try std.testing.expect(r.frame.sun != null and r.frame.sun.?.cascades == 2);
    // One mesh, one material: a single batch of all visible instances.
    try std.testing.expectEqual(@as(usize, 1), r.camera_opaque.batches.items.len);
    try std.testing.expectEqual(in_front, r.camera_opaque.batches.items[0].count);
    // Front to back inside the batch.
    var prev: f32 = 0;
    for (r.camera_opaque.items.items) |it| {
        try std.testing.expect(it.dist >= prev);
        prev = it.dist;
    }
    // Casters are collected for the cascades even when they are not in view (behind the camera
    // does not reach the near cascade, but the visible ones do).
    try std.testing.expect(r.sun_lists[0].items.items.len > 0);
    // Running it again gives the same lists (no state leaks, no allocation growth in the lists).
    const cap = r.camera_opaque.items.capacity;
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(in_front, r.camera_opaque.batches.items[0].count);
    try std.testing.expectEqual(cap, r.camera_opaque.items.capacity);
}

test "render3d: a draw distance leaves far meshes out and fades the ones in the margin, shadows included" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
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
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    // The mesh at 45 m is not drawn (a count of what the camera sees), and the one at 35 m is half there.
    try std.testing.expectEqual(@as(u32, 4), r.stats.visible);
    try std.testing.expectEqual(@as(u32, 1), r.stats.range_culled);
    try std.testing.expectEqual(@as(u32, 1), r.stats.faded);
    var solid: u32 = 0;
    var half: u32 = 0;
    for (r.camera_opaque.items.items) |it| {
        if (it.fade >= 1) solid += 1 else if (@abs(it.fade - 0.5) < 1e-3) half += 1;
    }
    try std.testing.expectEqual(@as(u32, 3), solid);
    try std.testing.expectEqual(@as(u32, 1), half);
    // A faded mesh is its own draw: the three solid cubes make one batch and the faded one another.
    try std.testing.expectEqual(@as(usize, 2), r.camera_opaque.batches.items.len);
    // The shadow of the mesh with a distance of 15 m is gone at 20 m (it is in the margin: gone since the margin is 2 m).
    try std.testing.expectEqual(@as(u32, 1), r.stats.shadow_culled);
    var cast_half = false;
    var cast_solid: u32 = 0;
    for (r.sun_lists[0..2]) |l| for (l.items.items) |it| {
        if (@abs(it.fade - 0.5) < 1e-3) cast_half = true else if (it.fade >= 1) cast_solid += 1;
    };
    try std.testing.expect(cast_half);
    try std.testing.expect(cast_solid >= 2);
    // Fades follow the camera, not the order of the entities: a second build gives the same lists.
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 4), r.stats.visible);
    try std.testing.expectEqual(@as(usize, 2), r.camera_opaque.batches.items.len);
}

test "render3d: occlusion culling leaves out what a wall hides and nothing else, and is off by default" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
    defer link.deinit();
    defer r.settings.occlusion_culling = false;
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
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 8), r.stats.visible);
    try std.testing.expectEqual(@as(u32, 0), r.stats.occlusion_culled);
    const drawn_off = r.camera_opaque.items.items.len;
    var casters_off: usize = 0;
    for (r.sun_lists[0..2]) |l| casters_off += l.items.items.len;
    r.settings.occlusion_culling = true;
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 3), r.stats.occlusion_culled);
    try std.testing.expectEqual(@as(u32, 5), r.stats.visible);
    try std.testing.expect(r.stats.occluders >= 1);
    try std.testing.expectEqual(drawn_off - 3, r.camera_opaque.items.items.len);
    // Shadows keep their own culling: the hidden meshes still cast.
    var casters: usize = 0;
    for (r.sun_lists[0..2]) |l| casters += l.items.items.len;
    try std.testing.expectEqual(casters_off, casters);
}

test "render3d: a one-sided surface occludes from its front only" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
    defer link.deinit();
    defer r.settings.occlusion_culling = false;
    r.settings.occlusion_culling = true;
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    // Looking forward from below a ground at a cube above it: the ground is not drawn from there, so it hides nothing.
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, -3, 0) }, comps.Camera3D{ .far = 200 } });
    _ = w.spawn(.{ tr.Transform3D{ .scale = Vec3.v(100, 1, 100) }, Mesh3D{ .mesh = "builtin:ground" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 1, -12) }, Mesh3D{ .mesh = "builtin:cube" } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 0), r.stats.occlusion_culled);
    try std.testing.expectEqual(@as(u32, 2), r.stats.visible);
}

test "render3d: a one-sided ground hides a cube below it from above" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
    defer link.deinit();
    defer r.settings.occlusion_culling = false;
    r.settings.occlusion_culling = true;
    var w: ecs.World = undefined;
    try testWorld(&w, &link);
    defer w.deinit();
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 3, 0), .rot = Quat.fromEuler(-0.3, 0, 0) }, comps.Camera3D{ .far = 200 } });
    _ = w.spawn(.{ tr.Transform3D{ .scale = Vec3.v(100, 1, 100) }, Mesh3D{ .mesh = "builtin:ground" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, -3, -12) }, Mesh3D{ .mesh = "builtin:cube" } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 1, -12) }, Mesh3D{ .mesh = "builtin:cube" } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 1), r.stats.occlusion_culled);
    try std.testing.expectEqual(@as(u32, 2), r.stats.visible);
}

test "render3d: occlusion culling never leaves out a box that has a point in view, at the edges of the wall and of the screen" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
    defer link.deinit();
    defer r.settings.occlusion_culling = false;
    gx.setHeadlessSize(.{ .w = 1600, .h = 900 });
    r.settings.occlusion_culling = true;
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
                Render3d.beginFrame(&w, cam3d.current(&w), 1);
                var culled = false;
                for (r.ents[0..r.stats.entities]) |e| if (e.id == prop.index and !e.visible) {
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
                            const clip = r.frame.vp_still;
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
    const r = &gx.r3d;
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
        Render3d.beginFrame(&w, cam3d.current(&w), 1);
        var rock_drawn = false;
        for (r.camera_opaque.items.items) |it| {
            if (@abs(it.rows[11] - st.z) < 1e-3) rock_drawn = true;
        }
        try std.testing.expectEqual(st.shown, rock_drawn);
    }
    // At 55 m the proxy is halfway through its margin: it is drawn whole and the detailed mesh half.
    var proxy_fade: f32 = -1;
    var detail_fade: f32 = -1;
    for (r.camera_opaque.items.items) |it| {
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
    const r = &gx.r3d;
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
    Render3d.beginFrame(&w, view, 0.5);
    try std.testing.expectEqual(@as(u32, 20), r.stats.entities);
    try std.testing.expect(r.stats.visible >= 10);
}

test "render3d: point shadows go to the nearest shadowed lights, at most the budget, the same every frame" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator, .headless = true });
    defer gx.destroy();
    const loaded = try Assets.create(.{ .gpa = std.testing.allocator });
    defer loaded.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx, .assets = loaded };
    const r = &gx.r3d;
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
        Render3d.beginFrame(&w, cam3d.current(&w), 1);
        try std.testing.expectEqual(@as(u32, n_shadowed + 1), r.frame.n_lights);
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), r.frame.n_point_shadows);
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), r.stats.point_lights);
        // Slot k holds the (k+1)-th nearest shadowed light.
        var seen: u32 = 0;
        for (r.frame.light_data[0..r.frame.n_lights]) |l| {
            const slot = l.cos_inner_shadow[1];
            if (slot < 0) continue;
            seen += 1;
            const k: f32 = @floor(slot);
            try std.testing.expectEqual(-3 - 2 * k, l.pos_range[2]);
        }
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), seen);
        // The caster under slot 0's light is in the face that looks down, not in the one that looks up.
        try std.testing.expect(r.point_lists[3].items.items.len > 0);
        try std.testing.expectEqual(@as(usize, 0), r.point_lists[2].items.items.len);
    }
    // Switched off, no light gets a slot.
    r.settings.point_shadows = false;
    defer r.settings.point_shadows = true;
    Render3d.beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 0), r.frame.n_point_shadows);
    for (r.frame.light_data[0..r.frame.n_lights]) |l| try std.testing.expect(l.cos_inner_shadow[1] < 0);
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
        .asset = .{ .index = 0, .generation = 0 },
        .material = no_effect,
        .id = 7,
        .world = Mat4.translation(Vec3.v(1, 0, 0)),
        .bounds = .{ .min = Vec3.v(0, 0, 0), .max = Vec3.v(1, 1, 1) },
        .dist2 = 0,
        .anim = null,
        .cast = true,
        .visible = true,
    }};
    var r: Render3d = .{};
    defer r.poses.deinit(alloc);
    r.taa.frame_no = 10;
    r.trackPoses(&list);
    // First time seen: no motion.
    try std.testing.expectEqual(list[0].world.m, list[0].prev_world.m);
    r.taa.frame_no = 11;
    list[0].world = Mat4.translation(Vec3.v(2, 0, 0));
    r.trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 1), list[0].prev_world.m[12]);
    // A second build of the same frame (an editor view) sees the same previous matrix.
    list[0].world = Mat4.translation(Vec3.v(2, 0, 0));
    r.trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 1), list[0].prev_world.m[12]);
    // Not drawn for a frame: the next time it has no motion either.
    r.taa.frame_no = 13;
    list[0].world = Mat4.translation(Vec3.v(5, 0, 0));
    r.trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 5), list[0].prev_world.m[12]);
    r.taa.frame_no = 14;
    list[0].world = Mat4.translation(Vec3.v(9, 0, 0));
    list[0].gen = 1;
    r.trackPoses(&list);
    try std.testing.expectEqual(@as(f32, 9), list[0].prev_world.m[12]);
}

test "render3d: enginex/mesh.glsl puts its fade block, scene copies and vertex inputs where the renderer binds them (no public interface compiles a mesh shader)" {
    if (!build_options.editor) return error.SkipZigTest;
    const hot = @import("../material/hot.zig");
    const test_scratch = @import("../test_scratch.zig");
    const gpa = std.testing.allocator;
    var out = try test_scratch.Scratch.init();
    defer out.deinit();
    var pb: [600]u8 = undefined;
    const path = try std.mem.print(&pb, "{s}/material/testdata/mesh.glsl", .{std.Io.Dir.path.dirname(build_options.shader_dir).?});
    var d = @import("../material/shdc.zig").Diag{};
    var progs = hot.compileFile(gpa, hot.testBackend(), path, out.path(), &d) catch |err| {
        log.err("{s}\n", .{d.message()});
        return err;
    };
    defer {
        for (progs.items) |*p| p.deinit();
        progs.deinit(gpa);
    }
    const lit = &progs.items[0];
    for ([_]u8{ fxm.mesh_view_scene_color, fxm.mesh_view_scene_depth }) |slot| try std.testing.expectEqual(sg.ShaderStage.FRAGMENT, lit.desc.views[slot].texture.stage);
    try std.testing.expectEqual(sg.ImageSampleType.UNFILTERABLE_FLOAT, lit.desc.views[fxm.mesh_view_scene_depth].texture.sample_type);
    for (progs.items[1..]) |*p| {
        try std.testing.expectEqual(sg.ShaderStage.FRAGMENT, p.desc.uniform_blocks[mesh_fade_slot].stage);
        try std.testing.expectEqual(@as(u32, @sizeOf(shd_velocity.SysFsFade)), p.desc.uniform_blocks[mesh_fade_slot].size);
    }
    for ([_]bool{ false, true }) |skinned| {
        const layouts = [_]sg.VertexLayoutState{ meshLayout(.{ .skinned = skinned, .full = true }), meshLayout(.{ .skinned = skinned, .full = true }), velocityMeshLayout(skinned) };
        for (progs.items, layouts) |*p, layout| for (p.desc.attrs, 0..) |a, slot| {
            if (a.base_type != .FLOAT) continue;
            const at = for (p.info.attrs) |at| {
                if (at.location != null and at.location.? == slot) break at;
            } else return error.TestUnexpectedResult;
            const want: sg.VertexFormat = if (std.mem.eql(u8, at.ty, "vec2")) .FLOAT2 else if (std.mem.eql(u8, at.ty, "vec3")) .FLOAT3 else if (std.mem.eql(u8, at.name, "color")) .USHORT4N else .FLOAT4;
            std.testing.expectEqual(want, layout.attrs[slot].format) catch |err| {
                log.err("program {s}: input {s} at location {d}\n", .{ p.name, at.name, slot });
                return err;
            };
        };
    }
}
