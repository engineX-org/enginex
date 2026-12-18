//! The 3D renderer: collects what to draw from the ECS each frame, and runs the `scene3d` passes of
//! the render graph.
//!
//! Per frame, on the CPU (`beginFrame`, called by the game's render callback):
//!   1. The view comes from the camera brain. Lights are packed (point, spot, one sun) and culled
//!      against the view; the sun's cascades and the spot shadow matrices are fitted.
//!   2. Every `MeshRenderer` is culled against the view frustum in parallel on the ECS workers.
//!   3. Draw lists are built without allocating (arrays keep their capacity): the camera's opaque
//!      and transparent lists, one list per cascade and per shadowing spot light. Opaque items are
//!      sorted by material and mesh, then front to back; items of one mesh and material become one
//!      instanced draw. Transparent items are sorted back to front.
//!
//! On the GPU (`runStep`, from `gfx.endFrame`): depth prepass, shadow atlases, light binning, opaque
//! and transparent passes, in the order the graph says.
const std = @import("std");
const sokol = @import("sokol");
const sg = sokol.gfx;
const ecs = @import("../ecs/ecs.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const tr = @import("../transform.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const prof = @import("../profiler.zig");
const pl = @import("../rendergraph/plan.zig");
const fxm = @import("../rendergraph/effects.zig");
const assets = @import("assets.zig");
const anim = @import("anim.zig");
const cam3d = @import("camera3d.zig");
const lights_mod = @import("lights.zig");
const cluster = @import("cluster.zig");
const shadow = @import("shadow.zig");
const comps = @import("components.zig");
const envm = @import("environment.zig");
const ibl = @import("ibl.zig");

const shd_pbr = @import("shd_pbr");
const shd_depth = @import("shd_depth");
const shd_cluster = @import("shd_cluster");

const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Mat4 = m3.Mat4;
const Aabb = m3.Aabb;
const Frustum = m3.Frustum;
const MeshRenderer = comps.MeshRenderer;
const Animator = anim.Animator;
const alloc = fileio.alloc;

// ------------------------------------------------------------------------------ settings

pub const Debug = enum(u8) { none, cascades, clusters, normals, sun_shadow, sun_atlas, ao };
pub const ClusterMode = enum { auto, cpu, gpu };

/// Look of the scene that is not an entity.
pub const Environment = struct {
    ambient_sky: m.Color = .{ .r = 0.32, .g = 0.38, .b = 0.5, .a = 1 },
    ambient_ground: m.Color = .{ .r = 0.09, .g = 0.08, .b = 0.07, .a = 1 },
    debug: Debug = .none,
    /// `auto` bins lights with the compute shader when the backend has one, else on the CPU.
    cluster_mode: ClusterMode = .auto,
    /// Cascades and spot shadow maps can be turned off for comparison and benchmarks.
    shadows: bool = true,
    /// Point light shadows alone, for the same.
    point_shadows: bool = true,
};
pub var env: Environment = .{};

pub const Stats = struct {
    entities: u32 = 0,
    visible: u32 = 0,
    draws: u32 = 0,
    instances: u32 = 0,
    lights: u32 = 0,
    cluster_overflow: u32 = 0,
    cluster_gpu: bool = false,
    shadow_draws: u32 = 0,
    /// Point lights with a shadow slot, the faces of them that have casters, and the draws of those.
    point_lights: u32 = 0,
    point_faces: u32 = 0,
    point_draws: u32 = 0,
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
    anim: ?*const Animator,
    rows: [12]f32,
};

const Batch = struct {
    /// First item of the batch: carries the mesh, primitive, material and bone palette.
    item: u32,
    count: u32,
    first_inst: u32,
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
    world: Mat4,
    bounds: Aabb,
    dist2: f32,
    anim: ?*const Animator,
    cast: bool,
    visible: bool,
};

pub const Sun = struct {
    /// Unit vector toward the sun.
    to_sun: Vec3,
    color: [3]f32,
    cascades: u32,
    depth_bias: f32,
    normal_bias: f32,
    vp: [max_cascades]Mat4,
    far: [4]f32,
    texel: [4]f32,
};

pub const Frame = struct {
    ready: bool = false,
    view: cam3d.View3D = .{},
    aspect: f32 = 1,
    view_m: Mat4 = Mat4.identity,
    proj: Mat4 = Mat4.identity,
    vp: Mat4 = Mat4.identity,
    frustum: Frustum = undefined,
    n_lights: u32 = 0,
    sun: ?Sun = null,
    /// The scene's `Environment` (the first enabled one), when it has one.
    env: ?envm.Environment = null,
    n_spot_shadows: u32 = 0,
    spot_vp: [lights_mod.max_spot_shadows]Mat4 = @splat(Mat4.identity),
    spot_bias: [4]f32 = @splat(0),
    n_point_shadows: u32 = 0,
    point_pos: [lights_mod.max_point_shadows]Vec3 = @splat(Vec3.v(0, 0, 0)),
    point_range: [lights_mod.max_point_shadows]f32 = @splat(0),
    /// Per slot and face: its matrix, and whether the view can see anything the face covers.
    point_vp: [lights_mod.max_point_shadows][shadow.faces_per_light]Mat4 = @splat(@splat(Mat4.identity)),
    point_face_on: [lights_mod.max_point_shadows][shadow.faces_per_light]bool = @splat(@splat(false)),
};
pub var frame: Frame = .{};

var light_data: [lights_mod.max_lights]lights_mod.Packed = undefined;

var ents: []EntityDraw = &.{};
var ent_count = std.atomic.Value(u32).init(0);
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
var inst_rows: std.ArrayList([12]f32) = .empty;
var bins: ?cluster.Bins = null;
var boxes: ?*cluster.Boxes = null;
var cluster_view: cluster.View = undefined;
var dropped_instances: bool = false;

// ------------------------------------------------------------------------------ systems

/// Registers the systems of the 3D renderer: asset resolution (`.pre_update`) and the animators
/// (`.update`). Call after `transform.install3D`.
pub fn install(w: *ecs.World) void {
    assets.pool = w.pool;
    w.addSystem(.pre_update, resolveSystem);
    w.addSystem(.update, animateSystem);
}

fn resolveSystem(w: *ecs.World) void {
    // Models that are new load together, so their images decode in parallel.
    var want: std.ArrayList([]const u8) = .empty;
    defer want.deinit(alloc);
    var scan = w.query(.{MeshRenderer}).chunks();
    while (scan.next()) |ch| {
        for (ch.slice(MeshRenderer)) |mr| {
            if (!mr.rt.failed and mr.rt.asset == assets.invalid and mr.mesh.len > 0 and assets.find(mr.mesh) == null) want.append(alloc, mr.mesh) catch return;
        }
    }
    if (want.items.len > 1) assets.loadMany(want.items);
    var it = w.query(.{*MeshRenderer}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(MeshRenderer)) |*mr| resolveOne(mr);
    }
}

/// Loads the model and the override material of a renderer that has not got them yet.
pub fn resolveOne(mr: *MeshRenderer) void {
    if (mr.rt.failed) return;
    if (mr.rt.asset == assets.invalid and mr.mesh.len > 0) {
        mr.rt.asset = assets.load(mr.mesh) catch {
            std.debug.print("r3d: cannot load model '{s}'\n", .{mr.mesh});
            mr.rt.failed = true;
            return;
        };
    }
    if (mr.rt.material == no_effect and mr.material.len > 0 and !gfx.headless) {
        mr.rt.material = gfx.ensureMaterial(mr.material) orelse blk: {
            mr.rt.failed = true;
            break :blk no_effect;
        };
    }
}

/// Seconds of the tick being animated; set by the exclusive system before the workers read it.
var anim_dt: f32 = 1.0 / 60.0;

fn animateFn(a: *Animator, mr: *const MeshRenderer, xf: ?*tr.Transform3D) void {
    if (mr.rt.asset == assets.invalid) return;
    anim.update(a, &assets.get(mr.rt.asset).model, anim_dt, xf);
}

fn animateSystem(w: *ecs.World) void {
    anim_dt = w.dt;
    w.query(.{ *Animator, MeshRenderer, ?*tr.Transform3D }).parEachMin(animateFn, 4);
}

// ------------------------------------------------------------------------------ frame build

const CullCtx = struct {
    out: [*]EntityDraw,
    cap: u32,
    n: *std.atomic.Value(u32),
    fr: Frustum,
    eye: Vec3,
    alpha: f32,
};

fn cullOne(ctx: CullCtx, e: ecs.Entity, mr: *const MeshRenderer, g: tr.GlobalTransform3D, prev: ?tr.PrevTransform3D, a: ?*const Animator) void {
    if (mr.rt.asset == assets.invalid or (!mr.visible and !mr.cast_shadows)) return;
    const asset = assets.get(mr.rt.asset);
    const t = if (prev) |p| tr.GlobalTransform3D.interpolate(p, g, ctx.alpha) else g.local();
    const wm = Mat4.compose(t.pos, t.rot, t.scale);
    var b = asset.model.bounds.transformed(wm);
    if (asset.skinned()) {
        // Animation moves the mesh around its bind pose: pad the box.
        const ex = b.extents().scale(0.3);
        b.min = b.min.sub(ex);
        b.max = b.max.add(ex);
    }
    const vis = mr.visible and ctx.fr.intersectsAabb(b);
    if (!vis and !mr.cast_shadows) return;
    const i = ctx.n.fetchAdd(1, .monotonic);
    if (i >= ctx.cap) return;
    ctx.out[i] = .{
        .asset = mr.rt.asset,
        .material = mr.rt.material,
        .id = e.index,
        .world = wm,
        .bounds = b,
        .dist2 = b.center().sub(ctx.eye).lengthSq(),
        .anim = if (asset.skinned()) a else null,
        .cast = mr.cast_shadows,
        .visible = vis,
    };
}

fn itemLess(_: void, a: Item, b: Item) bool {
    if (a.key != b.key) return a.key < b.key;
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

/// Expands one entity into the items of `list`: one per primitive of every mesh instance.
fn addEntity(list: *DrawList, e: *const EntityDraw, pass: Pass, transparent_list: ?*DrawList) void {
    const asset = assets.get(e.asset);
    for (asset.model.instances) |inst| {
        const mesh = &asset.meshes[inst.mesh];
        const mat = e.world.mul(inst.offset);
        const skinned = asset.model.meshes[inst.mesh].skinned();
        for (mesh.prims, 0..) |prim, pi| {
            if (pass == .shadow and (prim.blend or prim.alpha_cutoff >= 0)) continue;
            const target = if (prim.blend and pass == .camera) (transparent_list orelse continue) else list;
            target.items.append(alloc, .{
                .key = makeKey(e.material, skinned, e.asset, @intCast(inst.mesh), @intCast(pi)),
                .dist = e.dist2,
                .id = e.id,
                .asset = e.asset,
                .mesh = @intCast(inst.mesh),
                .prim = @intCast(pi),
                .effect = e.material,
                .skinned = skinned,
                .anim = e.anim,
                .rows = if (skinned) rowsOf(e.world) else rowsOf(mat),
            }) catch @panic("oom");
        }
    }
}

/// Sorts `list`, writes its instance rows into the frame's instance array and groups equal static
/// items into batches.
fn finishList(list: *DrawList, transparent: bool) void {
    if (list.items.items.len == 0) return;
    if (transparent) std.sort.pdq(Item, list.items.items, {}, itemBackToFront) else std.sort.pdq(Item, list.items.items, {}, itemLess);
    var i: u32 = 0;
    const n: u32 = @intCast(list.items.items.len);
    while (i < n) {
        const it = &list.items.items[i];
        var j = i + 1;
        if (!it.skinned and !transparent) {
            while (j < n and list.items.items[j].key == it.key) j += 1;
        }
        if (inst_rows.items.len + (j - i) > max_instances) {
            dropped_instances = true;
            return;
        }
        const first: u32 = @intCast(inst_rows.items.len);
        for (list.items.items[i..j]) |x| inst_rows.append(alloc, x.rows) catch @panic("oom");
        list.batches.append(alloc, .{ .item = i, .count = j - i, .first_inst = first }) catch @panic("oom");
        i = j;
    }
}

fn sunDirection(rot: Quat) Vec3 {
    return rot.rotate(Vec3.v(0, 0, 1)).normalized();
}

const LightCtx = struct { frustum: Frustum, count: *u32 };

/// Collects lights and the sun from the world. Called by `beginFrame`.
fn gatherLights(worlds: []const *ecs.World, view: cam3d.View3D) void {
    frame.sun = null;
    frame.n_lights = 0;
    frame.n_spot_shadows = 0;
    frame.n_point_shadows = 0;
    var n: u32 = 0;
    var spot_ent: [lights_mod.max_spot_shadows]SpotPick = undefined;
    var n_spot: usize = 0;
    var point_pick = shadow.PointPicker{};

    for (worlds) |w| {
        gatherFrom(w, view, &n, &spot_ent, &n_spot, &point_pick);
    }
    finishLights(&spot_ent, n_spot, &point_pick, n);
}

fn gatherEnvironment(w: *ecs.World) void {
    frame.env = null;
    var it = w.query(.{envm.Environment}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(envm.Environment)) |e| {
            if (e.enabled and frame.env == null) frame.env = e;
        }
    }
}

/// A graph without a `point_shadows` pass gets none (a headless run keeps the choice, for checks).
fn pointShadowsWanted() bool {
    return env.shadows and env.point_shadows and (point_slot != null or gfx.headless);
}

const SpotPick = struct { idx: u32, d2: f32, bias: f32, outer: f32, range: f32 };

fn gatherFrom(w: *ecs.World, view: cam3d.View3D, count: *u32, spot_ent: *[lights_mod.max_spot_shadows]SpotPick, n_spot_p: *usize, point_pick: *shadow.PointPicker) void {
    var n = count.*;
    var n_spot = n_spot_p.*;
    defer {
        count.* = n;
        n_spot_p.* = n_spot;
    }
    var sit = w.query(.{ comps.DirectionalLight, tr.GlobalTransform3D }).chunks();
    while (sit.next()) |ch| {
        for (ch.slice(comps.DirectionalLight), ch.slice(tr.GlobalTransform3D)) |l, g| {
            if (!l.enabled or frame.sun != null) continue;
            const to_sun = sunDirection(g.rot);
            frame.sun = .{
                .to_sun = to_sun,
                .color = .{ l.color.r * l.intensity, l.color.g * l.intensity, l.color.b * l.intensity },
                .cascades = if (l.cast_shadows and env.shadows) std.math.clamp(@as(u32, l.cascades), 1, max_cascades) else 0,
                .depth_bias = l.depth_bias,
                .normal_bias = l.normal_bias,
                .vp = @splat(Mat4.identity),
                .far = @splat(0),
                .texel = @splat(0),
            };
            if (frame.sun.?.cascades > 0) fitCascades(&frame.sun.?, l, view);
        }
    }

    const want_point = pointShadowsWanted();
    var pit = w.query(.{ comps.PointLight, tr.GlobalTransform3D }).chunks();
    while (pit.next()) |ch| {
        for (ch.slice(comps.PointLight), ch.slice(tr.GlobalTransform3D), ch.entities()) |l, g, ent| {
            if (!l.enabled or n >= lights_mod.max_lights) continue;
            if (!frame.frustum.intersectsSphere(g.pos, l.range)) continue;
            light_data[n] = lights_mod.packPoint(g.pos, l, -1);
            if (l.cast_shadows and want_point and l.range > 0) {
                const dist = g.pos.sub(view.pos).length();
                point_pick.offer(.{ .score = dist / l.range, .id = ent.index, .order = n, .light = n });
            }
            n += 1;
        }
    }
    var spit = w.query(.{ comps.SpotLight, tr.GlobalTransform3D }).chunks();
    while (spit.next()) |ch| {
        for (ch.slice(comps.SpotLight), ch.slice(tr.GlobalTransform3D)) |l, g| {
            if (!l.enabled or n >= lights_mod.max_lights) continue;
            const dir = g.rot.rotate(Vec3.forward).normalized();
            const packed_l = lights_mod.packSpot(g.pos, dir, l, -1);
            const bs = lights_mod.boundingSphere(packed_l);
            if (!frame.frustum.intersectsSphere(bs.center, bs.radius)) continue;
            light_data[n] = packed_l;
            if (l.cast_shadows and env.shadows) {
                const d2 = g.pos.sub(view.pos).lengthSq();
                // The nearest shadowing spots get the maps.
                if (n_spot < lights_mod.max_spot_shadows) {
                    spot_ent[n_spot] = .{ .idx = n, .d2 = d2, .bias = l.depth_bias, .outer = l.outer_deg, .range = l.range };
                    n_spot += 1;
                } else {
                    var worst: usize = 0;
                    for (spot_ent[0..n_spot], 0..) |s, k| if (s.d2 > spot_ent[worst].d2) {
                        worst = k;
                    };
                    if (d2 < spot_ent[worst].d2) spot_ent[worst] = .{ .idx = n, .d2 = d2, .bias = l.depth_bias, .outer = l.outer_deg, .range = l.range };
                }
            }
            n += 1;
        }
    }
}

fn finishLights(spot_ent: *const [lights_mod.max_spot_shadows]SpotPick, n_spot: usize, point_pick: *const shadow.PointPicker, n: u32) void {
    frame.n_lights = n;
    for (point_pick.picked(), 0..) |c, slot| {
        const pk = &light_data[c.light];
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
        const pk = &light_data[s.idx];
        pk.cos_inner_shadow[1] = @floatFromInt(slot);
        const pos = Vec3.v(pk.pos_range[0], pk.pos_range[1], pk.pos_range[2]);
        const dir = Vec3.v(pk.dir_cos_outer[0], pk.dir_cos_outer[1], pk.dir_cos_outer[2]);
        frame.spot_vp[slot] = shadow.spotMatrix(pos, dir, s.outer, s.range);
        frame.spot_bias[slot] = s.bias;
    }
    frame.n_spot_shadows = @intCast(n_spot);
}

fn fitCascades(sun: *Sun, l: comps.DirectionalLight, view: cam3d.View3D) void {
    const near = view.near;
    const far = @min(l.shadow_distance, view.far);
    var splits: [max_cascades + 1]f32 = undefined;
    shadow.splits(near, far, sun.cascades, l.split_lambda, &splits);
    const half_y: f32 = if (view.ortho) view.ortho_half_h else @tan(view.fov * 0.5);
    const cam = shadow.CameraFrustum{ .world = view.worldMatrix(), .half_x = half_y * frame.aspect, .half_y = half_y, .ortho = view.ortho };
    const travel = sun.to_sun.neg();
    for (0..sun.cascades) |i| {
        const c = shadow.fitCascade(cam, splits[i], splits[i + 1], travel, 2048, 80);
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

/// Builds everything the passes of this frame draw. Call once per frame from the render callback,
/// after the camera brain has the view (`camera3d.viewForRender`).
pub fn beginFrame(w: *ecs.World, view: cam3d.View3D, alpha: f32) void {
    game_world = w;
    game_view = view;
    game_alpha = alpha;
    buildFrame(w, view, alpha, null);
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
/// the image `gfx.fbSize` says, and uploads it into the resources of view `set`. Before the first
/// `beginFrame`, or without a 3D world, it does nothing.
pub fn prepareView(set: usize, view: ?cam3d.View3D) void {
    const w = game_world orelse return;
    view_set = set;
    // Only an editor's Scene view (set 1) shows the context.
    buildFrame(w, view orelse game_view, game_alpha, if (set == 1) context_world else null);
    uploadFrame();
}

/// Culls the models of `w` against the frame's view into `buf` (grown as needed), in a stable order
/// whatever the thread timing was. `all` counts every model, `drawn` those that made it into `buf`.
fn extract(w: *ecs.World, buf: *[]EntityDraw, view: cam3d.View3D, alpha: f32) struct { all: usize, drawn: u32 } {
    const q = w.query(.{ MeshRenderer, tr.GlobalTransform3D, ?tr.PrevTransform3D, ?Animator });
    const total: usize = q.count();
    if (buf.len < total) {
        if (buf.len > 0) alloc.free(buf.*);
        buf.* = alloc.alloc(EntityDraw, @max(total * 2, 64)) catch @panic("oom");
    }
    ent_count.store(0, .monotonic);
    q.parEachCtx(CullCtx{ .out = buf.ptr, .cap = @intCast(buf.len), .n = &ent_count, .fr = frame.frustum, .eye = view.pos, .alpha = alpha }, cullOne);
    const n: u32 = @min(ent_count.load(.monotonic), @as(u32, @intCast(buf.len)));
    std.sort.pdq(EntityDraw, buf.*[0..n], {}, struct {
        fn less(_: void, a: EntityDraw, b: EntityDraw) bool {
            return a.id < b.id;
        }
    }.less);
    return .{ .all = total, .drawn = n };
}

/// Adds a shadow caster to the face lists of the point lights whose face it reaches.
fn addPointCasters(e: *const EntityDraw, frusta: *const [max_point_faces]Frustum) void {
    for (0..frame.n_point_shadows) |s| {
        if (!sphereReaches(frame.point_pos[s], frame.point_range[s], e.bounds)) continue;
        for (0..shadow.faces_per_light) |f| {
            const i = s * shadow.faces_per_light + f;
            if (frame.point_face_on[s][f] and frusta[i].intersectsAabb(e.bounds)) addEntity(&point_lists[i], e, .shadow, null);
        }
    }
}

fn sphereReaches(c: Vec3, r: f32, b: Aabb) bool {
    const near = Vec3.v(std.math.clamp(c.x, b.min.x, b.max.x), std.math.clamp(c.y, b.min.y, b.max.y), std.math.clamp(c.z, b.min.z, b.max.z));
    return near.sub(c).lengthSq() <= r * r;
}

fn buildFrame(w: *ecs.World, view: cam3d.View3D, alpha: f32, ctx: ?*ecs.World) void {
    const z = prof.zone("r3d.extract");
    defer z.end();
    // A frame is drawn from whatever exists now, not from what the last tick had time to prepare: the
    // render callback can run several times before the first tick (frames faster than ticks, a slow
    // first frame), and entities spawned since the last tick have no world transform or model yet.
    tr.ensureGlobals3D(w);
    resolveSystem(w);
    const fb = gfx.fbSize();
    frame.aspect = @as(f32, @floatFromInt(@max(fb[0], 1))) / @as(f32, @floatFromInt(@max(fb[1], 1)));
    frame.view = view;
    frame.view_m = view.viewMatrix();
    frame.proj = view.projection(frame.aspect);
    frame.vp = frame.proj.mul(frame.view_m);
    frame.frustum = Frustum.fromViewProj(frame.vp);
    frame.ready = true;
    last_stats = stats;
    stats = .{};
    stats.cluster_gpu = gpu.use_gpu_bins;

    if (ctx) |cw| {
        tr.ensureGlobals3D(cw);
        resolveSystem(cw);
        gatherLights(&.{ w, cw }, view);
    } else gatherLights(&.{w}, view);
    gatherEnvironment(w);

    // Entities, culled in parallel.
    const total = extract(w, &ents, view, alpha);
    const n_ents = total.drawn;
    stats.entities = @intCast(total.all);
    const ctx_drawn: u32 = if (ctx) |cw| extract(cw, &context_ents, view, alpha).drawn else 0;

    inst_rows.clearRetainingCapacity();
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
        if (e.visible) {
            addEntity(&camera_opaque, e, .camera, &camera_transparent);
            stats.visible += 1;
        }
        if (!e.cast) continue;
        for (0..n_casc) |i| if (sun_frusta[i].intersectsAabb(e.bounds)) addEntity(&sun_lists[i], e, .shadow, null);
        for (0..frame.n_spot_shadows) |i| if (spot_frusta[i].intersectsAabb(e.bounds)) addEntity(&spot_lists[i], e, .shadow, null);
        addPointCasters(e, &point_frusta);
    }
    // The context is dimmed and casts shadows like the rest, but is not counted as the game's own.
    for (context_ents[0..ctx_drawn]) |*e| {
        if (e.visible) addEntity(&context_opaque, e, .camera, &context_transparent);
        if (!e.cast) continue;
        for (0..n_casc) |i| if (sun_frusta[i].intersectsAabb(e.bounds)) addEntity(&sun_lists[i], e, .shadow, null);
        for (0..frame.n_spot_shadows) |i| if (spot_frusta[i].intersectsAabb(e.bounds)) addEntity(&spot_lists[i], e, .shadow, null);
        addPointCasters(e, &point_frusta);
    }
    finishList(&camera_opaque, false);
    finishList(&camera_transparent, true);
    finishList(&context_opaque, false);
    finishList(&context_transparent, true);
    for (0..n_casc) |i| finishList(&sun_lists[i], false);
    for (0..frame.n_spot_shadows) |i| finishList(&spot_lists[i], false);
    stats.point_lights = frame.n_point_shadows;
    for (0..frame.n_point_shadows * shadow.faces_per_light) |i| {
        finishList(&point_lists[i], false);
        if (point_lists[i].items.items.len > 0) stats.point_faces += 1;
    }
    if (dropped_instances) std.debug.print("r3d: more than {d} instances in a frame, the rest are not drawn\n", .{max_instances});
    stats.lights = frame.n_lights;

    // The cluster grid of this view; the CPU binning (when used) runs in `uploadFrame`.
    const half_y: f32 = if (view.ortho) view.ortho_half_h else @tan(view.fov * 0.5);
    cluster_view = .{ .view = frame.view_m, .near = view.near, .far = view.far, .half_x = half_y * frame.aspect, .half_y = half_y, .ortho = view.ortho };
}

// ------------------------------------------------------------------------------ GPU resources

const Geo = struct { w: i32, h: i32 };
pub const RunGeo = Geo;

const Gpu = struct {
    ready: bool = false,
    // One set per view the editor draws in a frame: a transient resource is written once per frame.
    inst_buf: [view_sets]sg.Buffer = @splat(.{}),
    light_img: [view_sets]sg.Image = @splat(.{}),
    light_view: [view_sets]sg.View = @splat(.{}),
    // Light lists as written by the CPU...
    cpu_count_img: [view_sets]sg.Image = @splat(.{}),
    cpu_count_view: [view_sets]sg.View = @splat(.{}),
    cpu_list_img: [view_sets]sg.Image = @splat(.{}),
    cpu_list_view: [view_sets]sg.View = @splat(.{}),
    // ...and as written by the compute shader.
    gpu_count_img: sg.Image = .{},
    gpu_count_tex: sg.View = .{},
    gpu_count_store: sg.View = .{},
    gpu_list_img: sg.Image = .{},
    gpu_list_tex: sg.View = .{},
    gpu_list_store: sg.View = .{},
    smp_material: sg.Sampler = .{},
    smp_fetch: sg.Sampler = .{},
    smp_shadow: sg.Sampler = .{},
    dummy_depth: sg.Image = .{},
    dummy_depth_view: sg.View = .{},
    use_gpu_bins: bool = false,
    compute_pipe: sg.Pipeline = .{},
};
var gpu: Gpu = .{};
/// The set of GPU resources the current view reads and writes.
var view_set: usize = 0;
const view_sets = gfx.max_views;

const light_tex_w: i32 = lights_mod.max_lights * lights_mod.texels_per_light;

fn ensureGpu() void {
    if (gpu.ready) return;
    gpu.ready = true;
    for (0..view_sets) |i| {
        gpu.inst_buf[i] = sg.makeBuffer(.{ .usage = .{ .vertex_buffer = true, .write_transient = true }, .size = max_instances * 48 });
        gpu.light_img[i] = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = light_tex_w, .height = 1, .pixel_format = .RGBA32F });
        gpu.light_view[i] = sg.makeView(.{ .texture = .{ .image = gpu.light_img[i] } });
    }
    const feats = sg.queryFeatures();
    gpu.use_gpu_bins = switch (env.cluster_mode) {
        .cpu => false,
        .gpu => feats.compute,
        .auto => feats.compute,
    };
    if (gpu.use_gpu_bins) {
        gpu.gpu_count_img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = cluster.clusters, .height = 1, .pixel_format = .R32UI });
        gpu.gpu_count_tex = sg.makeView(.{ .texture = .{ .image = gpu.gpu_count_img } });
        gpu.gpu_count_store = sg.makeView(.{ .storage_image = .{ .image = gpu.gpu_count_img } });
        gpu.gpu_list_img = sg.makeImage(.{ .usage = .{ .storage_image = true }, .width = cluster.max_per_cluster, .height = cluster.clusters, .pixel_format = .R32UI });
        gpu.gpu_list_tex = sg.makeView(.{ .texture = .{ .image = gpu.gpu_list_img } });
        gpu.gpu_list_store = sg.makeView(.{ .storage_image = .{ .image = gpu.gpu_list_img } });
    } else {
        for (0..view_sets) |i| {
            gpu.cpu_count_img[i] = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = cluster.clusters, .height = 1, .pixel_format = .R32UI });
            gpu.cpu_count_view[i] = sg.makeView(.{ .texture = .{ .image = gpu.cpu_count_img[i] } });
            gpu.cpu_list_img[i] = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = cluster.max_per_cluster, .height = cluster.clusters, .pixel_format = .R32UI });
            gpu.cpu_list_view[i] = sg.makeView(.{ .texture = .{ .image = gpu.cpu_list_img[i] } });
        }
        bins = cluster.Bins.alloc(alloc) catch @panic("oom");
        boxes = alloc.create(cluster.Boxes) catch @panic("oom");
    }
    stats.cluster_gpu = gpu.use_gpu_bins;
    gpu.smp_material = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .mipmap_filter = .LINEAR, .wrap_u = .REPEAT, .wrap_v = .REPEAT, .max_anisotropy = 8 });
    gpu.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .mipmap_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
    gpu.smp_shadow = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE, .compare = .LESS_EQUAL });
    gpu.dummy_depth = sg.makeImage(.{ .usage = .{ .depth_stencil_attachment = true }, .width = 4, .height = 4, .pixel_format = .DEPTH, .sample_count = 1 });
    gpu.dummy_depth_view = sg.makeView(.{ .texture = .{ .image = gpu.dummy_depth } });
}

// ------------------------------------------------------------------------------ pipelines

const PipeKey = struct {
    kind: enum { depth, pbr },
    effect: u16 = 0,
    skinned: bool,
    cull: fxm.Cull,
    blend: bool = false,
    shadow: bool = false,
    color: sg.PixelFormat = .NONE,
    /// Samples of the attachments the pipeline draws into.
    samples: u8 = 1,
};
const PipeEntry = struct { key: PipeKey, pipe: sg.Pipeline };
var pipes: std.ArrayList(PipeEntry) = .empty;
var shader_depth_static: sg.Shader = .{};
var shader_depth_skinned: sg.Shader = .{};

pub fn invalidatePipelines() void {
    for (pipes.items) |e| sg.destroyPipeline(e.pipe);
    pipes.clearRetainingCapacity();
    if (shader_depth_static.id != 0) sg.destroyShader(shader_depth_static);
    if (shader_depth_skinned.id != 0) sg.destroyShader(shader_depth_skinned);
    shader_depth_static = .{};
    shader_depth_skinned = .{};
    ibl.invalidatePipelines();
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

/// Vertex streams of a mesh: 0 the vertices, 1 the per-instance matrix rows, 2 joints and weights.
/// The depth shaders read only the position, so their attributes are numbered without gaps:
/// 0 position, 1 to 3 the instance rows, 4 and 5 joints and weights.
fn meshLayout(skinned: bool, full: bool) sg.VertexLayoutState {
    var l = sg.VertexLayoutState{};
    l.buffers[0].stride = @sizeOf(assets.Vertex);
    l.buffers[1] = .{ .stride = 48, .step_func = .PER_INSTANCE };
    l.attrs[0] = .{ .format = .FLOAT3, .offset = @offsetOf(assets.Vertex, "pos"), .buffer_index = 0 };
    var inst: usize = 1;
    if (full) {
        l.attrs[1] = .{ .format = .FLOAT3, .offset = @offsetOf(assets.Vertex, "normal"), .buffer_index = 0 };
        l.attrs[2] = .{ .format = .FLOAT4, .offset = @offsetOf(assets.Vertex, "tangent"), .buffer_index = 0 };
        l.attrs[3] = .{ .format = .FLOAT2, .offset = @offsetOf(assets.Vertex, "uv"), .buffer_index = 0 };
        inst = 4;
    }
    l.attrs[inst] = .{ .format = .FLOAT4, .offset = 0, .buffer_index = 1 };
    l.attrs[inst + 1] = .{ .format = .FLOAT4, .offset = 16, .buffer_index = 1 };
    l.attrs[inst + 2] = .{ .format = .FLOAT4, .offset = 32, .buffer_index = 1 };
    if (skinned) {
        l.buffers[2].stride = @sizeOf(assets.SkinVertex);
        l.attrs[inst + 3] = .{ .format = .UBYTE4N, .offset = @offsetOf(assets.SkinVertex, "joints"), .buffer_index = 2 };
        l.attrs[inst + 4] = .{ .format = .UBYTE4N, .offset = @offsetOf(assets.SkinVertex, "weights"), .buffer_index = 2 };
    }
    return l;
}

fn pipeFor(key: PipeKey) sg.Pipeline {
    for (pipes.items) |e| if (std.meta.eql(e.key, key)) return e.pipe;
    var d: sg.PipelineDesc = .{ .index_type = .UINT32, .cull_mode = cullMode(key.cull), .face_winding = .CCW, .sample_count = key.samples };
    switch (key.kind) {
        .depth => {
            if (shader_depth_static.id == 0) {
                shader_depth_static = gfx.programShader("depth_static", shd_depth.depthStaticShaderDesc);
                shader_depth_skinned = gfx.programShader("depth_skinned", shd_depth.depthSkinnedShaderDesc);
            }
            d.shader = if (key.skinned) shader_depth_skinned else shader_depth_static;
            d.layout = meshLayout(key.skinned, false);
            d.color_count = 0;
            d.colors[0].pixel_format = .NONE;
            d.depth = .{ .pixel_format = .DEPTH, .compare = .LESS_EQUAL, .write_enabled = true };
            if (key.shadow) {
                d.depth.bias = 1.5;
                d.depth.bias_slope_scale = 2.0;
            }
        },
        .pbr => {
            d.shader = gfx.effectShaderOf(key.effect);
            d.layout = meshLayout(key.skinned, true);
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
var color_slot_format: sg.PixelFormat = .RGBA16F;
var color_slot_samples: u8 = 1;
/// Samples of the depth image the running depth pass draws into.
var depth_pass_samples: u8 = 1;

pub fn beginPrepare() void {
    sun_slot = null;
    spot_slot = null;
    point_slot = null;
    sky_stage = false;
}

/// Builds the pipelines of one `scene3d` step when the graph is activated.
pub fn prepareStep(plan: *const pl.Plan, ss: pl.Scene3DStep, idx: usize) void {
    _ = idx;
    if (gfx.headless) return;
    ensureGpu();
    switch (ss.stage) {
        .sun_shadow => {
            sun_slot = ss.depth.?.slot;
            _ = pipeFor(.{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
            _ = pipeFor(.{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
        },
        .spot_shadows => {
            spot_slot = ss.depth.?.slot;
            _ = pipeFor(.{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
            _ = pipeFor(.{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
        },
        .point_shadows => {
            point_slot = ss.depth.?.slot;
            const fb = gfx.fbSize();
            const size = plan.slots[point_slot.?].size.pixels(fb[0], fb[1]);
            point_tile = shadow.pointTile(@intCast(size[0]), @intCast(size[1]));
            _ = pipeFor(.{ .kind = .depth, .skinned = false, .cull = .none, .shadow = true });
            _ = pipeFor(.{ .kind = .depth, .skinned = true, .cull = .none, .shadow = true });
        },
        .depth_prepass => {
            const n = gfx.slotSamples(plan, ss.depth.?.slot);
            _ = pipeFor(.{ .kind = .depth, .skinned = false, .cull = .back, .samples = n });
            _ = pipeFor(.{ .kind = .depth, .skinned = true, .cull = .back, .samples = n });
        },
        .light_binning => {
            if (gpu.use_gpu_bins and gpu.compute_pipe.id == 0) {
                const sh = gfx.programShader("cluster_bin", shd_cluster.clusterBinShaderDesc);
                gpu.compute_pipe = sg.makePipeline(.{ .compute = true, .shader = sh });
            }
        },
        .sky => {
            sky_stage = true;
            ibl.ensureResources();
            _ = ibl.skyPipeline(gfx.slotFormat(plan, ss.color.?.slot), gfx.slotSamples(plan, ss.color.?.slot));
        },
        .opaque_pass, .transparent_pass => {
            ibl.ensureResources();
            const fmt = gfx.slotFormat(plan, ss.color.?.slot);
            color_slot_format = fmt;
            color_slot_samples = gfx.slotSamples(plan, ss.color.?.slot);
            const blend = ss.stage == .transparent_pass;
            for ([_]u16{ ss.material, ss.skinned_material }) |e| {
                if (e == pl.none_effect) continue;
                const ed = gfx.effectDesc(e);
                const skinned = ed.kind == .mesh_skinned;
                for ([_]fxm.Cull{ ed.cull, .none }) |c| _ = pipeFor(.{ .kind = .pbr, .effect = e, .skinned = skinned, .cull = c, .blend = blend, .color = fmt, .samples = color_slot_samples });
            }
        },
    }
}

// ------------------------------------------------------------------------------ per frame upload

fn spotLightData(i: u32) *const lights_mod.Packed {
    return &light_data[i];
}

/// Writes the frame's instances, lights and (without compute shaders) cluster lists to the GPU.
/// Called by `gfx.endFrame` before the passes run.
pub fn uploadFrame() void {
    if (!frame.ready or gfx.headless) return;
    ensureGpu();
    const z = prof.zone("r3d.upload");
    defer z.end();
    ibl.sync(if (sky_stage) (if (frame.env) |*e| e else null) else null);
    if (inst_rows.items.len > 0) {
        const bytes = inst_rows.items.len * 48;
        sg.writeBufferTransient(.{ .src = .{ .data = .{ .ptr = inst_rows.items.ptr, .size = bytes } }, .dst = .{ .buffer = gpu.inst_buf[view_set] }, .size = bytes });
    }
    // Lights: always the whole texture, so stale lights never show.
    const S = struct {
        var texels: [light_tex_w][4]f32 = undefined;
    };
    @memset(std.mem.sliceAsBytes(&S.texels), 0);
    for (light_data[0..frame.n_lights], 0..) |l, i| {
        S.texels[i * 4] = l.pos_range;
        S.texels[i * 4 + 1] = l.color_kind;
        S.texels[i * 4 + 2] = l.dir_cos_outer;
        S.texels[i * 4 + 3] = l.cos_inner_shadow;
    }
    sg.writeImageTransient(.{
        .src = .{ .data = .{ .ptr = &S.texels, .size = @sizeOf(@TypeOf(S.texels)) }, .bytes_per_row = light_tex_w * 16 },
        .dst = .{ .image = gpu.light_img[view_set] },
        .size = .{ .width = light_tex_w, .height = 1, .num_slices = 1 },
    });
    if (!gpu.use_gpu_bins) {
        const z2 = prof.zone("r3d.bin_cpu");
        defer z2.end();
        const bn = &bins.?;
        boxes.?.* = cluster.Boxes.init(cluster_view);
        cluster.binCpu(cluster_view, boxes.?, light_data[0..frame.n_lights], bn);
        stats.cluster_overflow = bn.overflow;
        sg.writeImageTransient(.{
            .src = .{ .data = .{ .ptr = bn.counts.ptr, .size = bn.counts.len * 4 }, .bytes_per_row = cluster.clusters * 4 },
            .dst = .{ .image = gpu.cpu_count_img[view_set] },
            .size = .{ .width = cluster.clusters, .height = 1, .num_slices = 1 },
        });
        sg.writeImageTransient(.{
            .src = .{ .data = .{ .ptr = bn.indices.ptr, .size = bn.indices.len * 4 }, .bytes_per_row = cluster.max_per_cluster * 4 },
            .dst = .{ .image = gpu.cpu_list_img[view_set] },
            .size = .{ .width = cluster.max_per_cluster, .height = cluster.clusters, .num_slices = 1 },
        });
    }
}

// ------------------------------------------------------------------------------ running passes

fn applyViewportTile(x: i32, y: i32, w: i32, h: i32) void {
    sg.applyViewport(x, y, w, h, gfx.originTopLeft());
    sg.applyScissorRect(x, y, w, h, gfx.originTopLeft());
}

fn drawDepthList(list: *const DrawList, vp: Mat4, cull: fxm.Cull, shadow_pass: bool) void {
    var cur_skinned: i8 = -1;
    var vsf: shd_depth.SysVsFrame = undefined;
    vsf.view_proj = vp.m;
    for (list.batches.items) |b| {
        const it = &list.items.items[b.item];
        const a = assets.get(it.asset);
        const mesh = &a.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const skinned: i8 = @intFromBool(it.skinned);
        if (cur_skinned != skinned) {
            sg.applyPipeline(pipeFor(.{ .kind = .depth, .skinned = it.skinned, .cull = cull, .shadow = shadow_pass }));
            sg.applyUniforms(shd_depth.UB_sys_vs_frame, sg.asRange(&vsf));
            cur_skinned = skinned;
        }
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = mesh.vb;
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        if (it.skinned) {
            bind.vertex_buffers[2] = mesh.skin_vb;
            if (it.anim) |an| sg.applyUniforms(shd_depth.UB_sys_vs_skin, sg.asRange(std.mem.sliceAsBytes(&an.palette)));
        }
        sg.applyBindings(bind);
        sg.draw(@intCast(prim.first_index), @intCast(prim.index_count), @intCast(b.count));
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

fn materialBlock(ed: *const fxm.EffectDesc, prim: assets.Prim) shd_pbr.FsMaterial {
    var out = std.mem.zeroes(shd_pbr.FsMaterial);
    const bc = fieldDefault(ed, "base_color");
    out.base_color = .{ prim.base_color[0] * bc[0], prim.base_color[1] * bc[1], prim.base_color[2] * bc[2], prim.base_color[3] * bc[3] };
    const em = fieldDefault(ed, "emissive");
    out.emissive = .{ prim.emissive[0] + em[0], prim.emissive[1] + em[1], prim.emissive[2] + em[2] };
    out.emissive_strength = fieldDefault(ed, "emissive_strength")[0];
    out.metallic = prim.metallic * fieldDefault(ed, "metallic")[0];
    out.roughness = prim.roughness * fieldDefault(ed, "roughness")[0];
    out.normal_scale = prim.normal_scale * fieldDefault(ed, "normal_scale")[0];
    out.occlusion = fieldDefault(ed, "occlusion")[0];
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

/// The slot of the ambient occlusion map a mesh pass reads: a colour target among its reads.
fn aoSlotOf(plan: *const pl.Plan, ss: pl.Scene3DStep) ?u16 {
    for (ss.reads[0..ss.n_reads]) |r| {
        if (gfx.slotFormat(plan, r) != .DEPTH) return r;
    }
    return null;
}

fn frameBlock(plan: *const pl.Plan, ss: pl.Scene3DStep, color_size: [2]i32) shd_pbr.SysFsFrame {
    var f = std.mem.zeroes(shd_pbr.SysFsFrame);
    const v = frame.view;
    f.cam_pos = .{ v.pos.x, v.pos.y, v.pos.z, if (gfx.originTopLeft()) 1 else 0 };
    f.viewport = .{ @floatFromInt(color_size[0]), @floatFromInt(color_size[1]), 1.0 / @as(f32, @floatFromInt(color_size[0])), 1.0 / @as(f32, @floatFromInt(color_size[1])) };
    const vm = frame.view_m.m;
    f.view_z = .{ vm[2], vm[6], vm[10], vm[14] };
    f.cluster = .{ v.near, v.far, @log(v.far / v.near), @floatFromInt(frame.n_lights) };
    f.ambient_sky = .{ env.ambient_sky.r, env.ambient_sky.g, env.ambient_sky.b, 1 };
    f.ambient_ground = .{ env.ambient_ground.r, env.ambient_ground.g, env.ambient_ground.b, 1 };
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
    f.sun_dir = .{ 0, 1, 0, 0 };
    f.sun_params = .{ 0.0005, 1.5, 4096, @floatFromInt(@intFromEnum(env.debug)) };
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
            const sz = gfx.slotSize(sl);
            f.sun_params[2] = @floatFromInt(sz[0]);
        }
    }
    for (0..lights_mod.max_spot_shadows) |i| f.spot_vp[i] = frame.spot_vp[i].m;
    f.spot_bias = frame.spot_bias;
    f.spot_params = .{ 2048, 0, 0, 0 };
    if (spot_slot) |sl| f.spot_params[0] = @floatFromInt(gfx.slotSize(sl)[0]);
    if (point_slot) |sl| {
        const have_map = for (ss.reads[0..ss.n_reads]) |r| {
            if (r == sl) break true;
        } else false;
        const sz = gfx.slotSize(sl);
        if (have_map) f.point_params = .{ @floatFromInt(point_tile), @floatFromInt(sz[0]), @floatFromInt(sz[1]), shadow.pointTanHalf(point_tile) };
    }
    return f;
}

fn runDepthPass(plan: *const pl.Plan, ss: pl.Scene3DStep, stage: @TypeOf(ss.stage)) void {
    const du = ss.depth.?;
    var at = sg.Attachments{};
    at.depth_stencil = gfx.slotAttachment(du.slot);
    const size = gfx.slotSize(du.slot);
    depth_pass_samples = gfx.slotSamples(plan, du.slot);
    sg.beginPass(.{ .action = depthAction(du), .attachments = at });
    switch (stage) {
        .depth_prepass => {
            sg.applyViewport(0, 0, size[0], size[1], gfx.originTopLeft());
            const start = stats.draws;
            // Masked and blended primitives are left out: they need the pixel shader.
            drawOpaqueDepth(&camera_opaque, frame.vp);
            drawOpaqueDepth(&context_opaque, frame.vp);
            _ = start;
        },
        .sun_shadow => {
            if (frame.sun) |s| for (0..s.cascades) |i| {
                const r = shadow.atlasRect(@intCast(i), @intCast(size[0]));
                applyViewportTile(@intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                const before = stats.draws;
                drawDepthList(&sun_lists[i], s.vp[i], .none, true);
                stats.shadow_draws += stats.draws - before;
            };
        },
        .spot_shadows => {
            for (0..frame.n_spot_shadows) |i| {
                const r = shadow.atlasRect(@intCast(i), @intCast(size[0]));
                applyViewportTile(@intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                const before = stats.draws;
                drawDepthList(&spot_lists[i], frame.spot_vp[i], .none, true);
                stats.shadow_draws += stats.draws - before;
            }
        },
        .point_shadows => {
            const z = prof.zone("r3d.point_shadows");
            defer z.end();
            for (0..frame.n_point_shadows) |s| for (0..shadow.faces_per_light) |f| {
                const list = &point_lists[s * shadow.faces_per_light + f];
                if (list.batches.items.len == 0) continue;
                const r = shadow.pointRect(@intCast(s), @intCast(f), point_tile);
                applyViewportTile(@intCast(r[0]), @intCast(r[1]), @intCast(r[2]), @intCast(r[3]));
                const before = stats.draws;
                drawDepthList(list, frame.point_vp[s][f], .none, true);
                stats.point_draws += stats.draws - before;
            };
        },
        else => unreachable,
    }
    sg.endPass();
}

/// The prepass skips masked primitives (they discard in the pixel shader).
fn drawOpaqueDepth(list: *const DrawList, vp: Mat4) void {
    var cur_skinned: i8 = -1;
    var vsf: shd_depth.SysVsFrame = undefined;
    vsf.view_proj = vp.m;
    for (list.batches.items) |b| {
        const it = &list.items.items[b.item];
        const a = assets.get(it.asset);
        const mesh = &a.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        if (prim.alpha_cutoff >= 0) continue;
        const skinned: i8 = @intFromBool(it.skinned);
        if (cur_skinned != skinned) {
            sg.applyPipeline(pipeFor(.{ .kind = .depth, .skinned = it.skinned, .cull = .back, .samples = depth_pass_samples }));
            sg.applyUniforms(shd_depth.UB_sys_vs_frame, sg.asRange(&vsf));
            cur_skinned = skinned;
        }
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = mesh.vb;
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        if (it.skinned) {
            bind.vertex_buffers[2] = mesh.skin_vb;
            if (it.anim) |an| sg.applyUniforms(shd_depth.UB_sys_vs_skin, sg.asRange(std.mem.sliceAsBytes(&an.palette)));
        }
        sg.applyBindings(bind);
        sg.draw(@intCast(prim.first_index), @intCast(prim.index_count), @intCast(b.count));
        stats.draws += 1;
    }
}

fn runBinning() void {
    if (!gpu.use_gpu_bins) return;
    sg.beginPass(.{ .compute = true });
    sg.applyPipeline(gpu.compute_pipe);
    var bind = sg.Bindings{};
    bind.views[shd_cluster.VIEW_light_tex] = gpu.light_view[view_set];
    bind.views[shd_cluster.VIEW_out_count] = gpu.gpu_count_store;
    bind.views[shd_cluster.VIEW_out_list] = gpu.gpu_list_store;
    bind.samplers[shd_cluster.SMP_fetch_smp] = gpu.smp_fetch;
    sg.applyBindings(bind);
    var p = std.mem.zeroes(shd_cluster.CsParams);
    p.view = frame.view_m.m;
    p.proj = .{ cluster_view.half_x, cluster_view.half_y, if (cluster_view.ortho) 1 else 0, @floatFromInt(frame.n_lights) };
    p.zp = .{ cluster_view.near, cluster_view.far, cluster_view.far / cluster_view.near, 0 };
    sg.applyUniforms(shd_cluster.UB_cs_params, sg.asRange(&p));
    sg.dispatch((cluster.clusters + 63) / 64, 1, 1);
    sg.endPass();
}

fn runMeshPass(plan: *const pl.Plan, ss: pl.Scene3DStep, lists: [2]*const DrawList, color_size: [2]i32) void {
    const cu = ss.color.?;
    const du = ss.depth.?;
    const samples = gfx.slotSamples(plan, cu.slot);
    var pa = sg.PassAction{};
    pa.colors[0] = if (cu.clear) |cc|
        .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } }
    else
        .{ .load_action = .LOAD };
    pa.depth = depthAction(du).depth;
    var at = sg.Attachments{};
    at.colors[0] = gfx.slotAttachment(cu.slot);
    if (samples > 1 and cu.resolve) {
        at.resolves[0] = gfx.slotResolve(cu.slot);
        pa.colors[0].store_action = .DONTCARE;
    }
    at.depth_stencil = gfx.slotAttachment(du.slot);
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, color_size[0], color_size[1], gfx.originTopLeft());
    const blend = ss.stage == .transparent_pass;

    const fsf = frameBlock(plan, ss, color_size);
    const ao_slot = aoSlotOf(plan, ss);
    var cur_pipe: u32 = 0;
    var cur_key: ?PipeKey = null;
    for (lists, 0..) |list, li| for (list.batches.items) |b| {
        // The second list is the context: the same shaders, dimmed.
        const dim: f32 = if (li == 1) context_dim else 0;
        const it = &list.items.items[b.item];
        const a = assets.get(it.asset);
        const mesh = &a.meshes[it.mesh];
        const prim = mesh.prims[it.prim];
        const effect: u16 = if (it.effect != no_effect) it.effect else if (it.skinned) ss.skinned_material else ss.material;
        if (effect == pl.none_effect) continue;
        const ed = gfx.effectDesc(effect);
        const cull: fxm.Cull = if (prim.double_sided) .none else ed.cull;
        const key = PipeKey{ .kind = .pbr, .effect = effect, .skinned = it.skinned, .cull = cull, .blend = blend, .color = color_slot_format, .samples = samples };
        if (cur_key == null or !std.meta.eql(cur_key.?, key)) {
            const p = pipeFor(key);
            sg.applyPipeline(p);
            cur_key = key;
            cur_pipe += 1;
            var vsf: shd_pbr.SysVsFrame = undefined;
            vsf.view_proj = frame.vp.m;
            sg.applyUniforms(shd_pbr.UB_sys_vs_frame, sg.asRange(&vsf));
            sg.applyUniforms(shd_pbr.UB_sys_fs_frame, sg.asRange(&fsf));
        }
        var bind = sg.Bindings{};
        bind.vertex_buffers[0] = mesh.vb;
        bind.vertex_buffers[1] = gpu.inst_buf[view_set];
        bind.vertex_buffer_offsets[1] = @intCast(b.first_inst * 48);
        bind.index_buffer = mesh.ib;
        if (it.skinned) {
            bind.vertex_buffers[2] = mesh.skin_vb;
            if (it.anim) |an| sg.applyUniforms(shd_pbr.UB_sys_vs_skin, sg.asRange(std.mem.sliceAsBytes(&an.palette)));
        }
        bind.views[shd_pbr.VIEW_base_tex] = prim.views[0];
        bind.views[shd_pbr.VIEW_normal_tex] = prim.views[1];
        bind.views[shd_pbr.VIEW_orm_tex] = prim.views[2];
        bind.views[shd_pbr.VIEW_emissive_tex] = prim.views[3];
        for (ed.textures) |ts| if (ts.fixed.len > 0) {
            bind.views[ts.view] = assets.fileTexture(ts.fixed, ts.view == shd_pbr.VIEW_base_tex or ts.view == shd_pbr.VIEW_emissive_tex);
        };
        bind.views[shd_pbr.VIEW_sys_light_tex] = gpu.light_view[view_set];
        bind.views[shd_pbr.VIEW_sys_cl_count] = if (gpu.use_gpu_bins) gpu.gpu_count_tex else gpu.cpu_count_view[view_set];
        bind.views[shd_pbr.VIEW_sys_cl_list] = if (gpu.use_gpu_bins) gpu.gpu_list_tex else gpu.cpu_list_view[view_set];
        bind.views[shd_pbr.VIEW_sys_sun_shadow] = gpu.dummy_depth_view;
        bind.views[shd_pbr.VIEW_sys_spot_shadow] = gpu.dummy_depth_view;
        bind.views[shd_pbr.VIEW_sys_point_shadow] = gpu.dummy_depth_view;
        for (ss.reads[0..ss.n_reads]) |r| {
            if (sun_slot != null and r == sun_slot.?) bind.views[shd_pbr.VIEW_sys_sun_shadow] = gfx.slotTexture(r);
            if (spot_slot != null and r == spot_slot.?) bind.views[shd_pbr.VIEW_sys_spot_shadow] = gfx.slotTexture(r);
            if (point_slot != null and r == point_slot.?) bind.views[shd_pbr.VIEW_sys_point_shadow] = gfx.slotTexture(r);
        }
        bind.views[shd_pbr.VIEW_sys_ao_tex] = if (ao_slot) |sl| gfx.slotTexture(sl) else ibl.dummyView();
        bind.views[shd_pbr.VIEW_sys_env_tex] = ibl.mapView();
        bind.views[shd_pbr.VIEW_sys_brdf_tex] = ibl.lutView();
        bind.samplers[shd_pbr.SMP_sys_env_smp] = ibl.mapSampler();
        bind.samplers[shd_pbr.SMP_sys_lut_smp] = ibl.lutSampler();
        bind.samplers[shd_pbr.SMP_smp] = gpu.smp_material;
        bind.samplers[shd_pbr.SMP_sys_fetch_smp] = gpu.smp_fetch;
        bind.samplers[shd_pbr.SMP_sys_shadow_smp] = gpu.smp_shadow;
        sg.applyBindings(bind);
        const mb = materialBlock(ed, prim);
        sg.applyUniforms(shd_pbr.UB_fs_material, sg.asRange(&mb));
        var draw_block = std.mem.zeroes(shd_pbr.SysFsDraw);
        draw_block.draw = .{ prim.alpha_cutoff, dim, 0, 0 };
        sg.applyUniforms(shd_pbr.UB_sys_fs_draw, sg.asRange(&draw_block));
        sg.draw(@intCast(prim.first_index), @intCast(prim.index_count), @intCast(b.count));
        stats.draws += 1;
        stats.instances += b.count;
    };
    sg.endPass();
}

/// Draws the sky behind what the mesh passes drew. Without an active environment the pass runs only
/// when it clears a target or carries the multisample resolve.
fn runSkyPass(plan: *const pl.Plan, ss: pl.Scene3DStep) void {
    const cu = ss.color.?;
    const du = ss.depth.?;
    const env_ptr: ?*const envm.Environment = if (ibl.active and frame.env != null) &frame.env.? else null;
    if (env_ptr == null and cu.clear == null and du.clear == null and !cu.resolve) return;
    const size = gfx.slotSize(cu.slot);
    const samples = gfx.slotSamples(plan, cu.slot);
    var pa = sg.PassAction{};
    pa.colors[0] = if (cu.clear) |cc|
        .{ .load_action = .CLEAR, .clear_value = .{ .r = cc[0], .g = cc[1], .b = cc[2], .a = cc[3] } }
    else
        .{ .load_action = .LOAD };
    pa.depth = depthAction(du).depth;
    var at = sg.Attachments{};
    at.colors[0] = gfx.slotAttachment(cu.slot);
    if (samples > 1 and cu.resolve) {
        at.resolves[0] = gfx.slotResolve(cu.slot);
        pa.colors[0].store_action = .DONTCARE;
    }
    at.depth_stencil = gfx.slotAttachment(du.slot);
    sg.beginPass(.{ .action = pa, .attachments = at });
    sg.applyViewport(0, 0, size[0], size[1], gfx.originTopLeft());
    if (env_ptr) |e| {
        sg.applyPipeline(ibl.skyPipeline(gfx.slotFormat(plan, cu.slot), samples));
        const vm = frame.view_m.m;
        ibl.drawSky(e, .{
            .right = Vec3.v(vm[0], vm[4], vm[8]),
            .up = Vec3.v(vm[1], vm[5], vm[9]),
            .forward = Vec3.v(-vm[2], -vm[6], -vm[10]),
            .tan_x = 1.0 / frame.proj.m[0],
            .tan_y = 1.0 / frame.proj.m[5],
            .height = @floatFromInt(size[1]),
        }, if (frame.sun) |s| .{ .to_sun = s.to_sun, .color = s.color } else null, if (fogOf()) |fg| .{
            .fog = fg,
            .cam = .{ frame.view.pos.x, frame.view.pos.y, frame.view.pos.z, frame.view.far },
        } else null);
    }
    sg.endPass();
}

/// Runs one `scene3d` step of the plan. Called by `gfx.endFrame` for output 0.
pub fn runStep(plan: *const pl.Plan, ss: pl.Scene3DStep, step_index: usize, g: Geo) void {
    _ = step_index;
    _ = g;
    if (!frame.ready or gfx.headless) return;
    switch (ss.stage) {
        .depth_prepass, .sun_shadow, .spot_shadows, .point_shadows => runDepthPass(plan, ss, ss.stage),
        .light_binning => runBinning(),
        .opaque_pass => {
            const size = gfx.slotSize(ss.color.?.slot);
            runMeshPass(plan, ss, .{ &camera_opaque, &context_opaque }, size);
        },
        .transparent_pass => {
            const size = gfx.slotSize(ss.color.?.slot);
            runMeshPass(plan, ss, .{ &camera_transparent, &context_transparent }, size);
        },
        .sky => runSkyPass(plan, ss),
    }
}

/// Frees what the renderer allocated (tests, shutdown).
pub fn shutdown() void {
    invalidatePipelines();
    ibl.shutdown();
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
    if (ents.len > 0) alloc.free(ents);
    ents = &.{};
    if (context_ents.len > 0) alloc.free(context_ents);
    context_ents = &.{};
    assets.unloadAll();
}

test "r3d: sort keys group by material, skinning, asset, mesh and primitive" {
    const a = makeKey(1, false, 3, 2, 1);
    const b = makeKey(1, false, 3, 2, 2);
    const c = makeKey(2, false, 0, 0, 0);
    const d = makeKey(1, true, 0, 0, 0);
    try std.testing.expect(a < b);
    try std.testing.expect(b < c);
    try std.testing.expect(b < d);
}

fn testWorld() !ecs.World {
    sokol.time.setup();
    var w = try ecs.World.init(std.testing.allocator, .{ .threads = 2 });
    tr.install3D(&w);
    cam3d.install(&w);
    install(&w);
    return w;
}

test "r3d: extraction culls, sorts front to back and groups equal meshes into one instanced draw" {
    const was_headless = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was_headless;
    var w = try testWorld();
    defer w.deinit();
    defer assets.unloadAll();
    // Camera at the origin looking down -z.
    const cam = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    _ = cam;
    var in_front: u32 = 0;
    for (0..30) |i| {
        const z: f32 = -5 - @as(f32, @floatFromInt(i)) * 2;
        _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, z) }, MeshRenderer{ .mesh = "builtin:cube" } });
        in_front += 1;
    }
    // Behind the camera, and far off to the side: culled from the view.
    for (0..10) |i| _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, 10 + @as(f32, @floatFromInt(i))) }, MeshRenderer{ .mesh = "builtin:cube", .cast_shadows = false } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(900, 0, -20) }, MeshRenderer{ .mesh = "builtin:cube", .cast_shadows = false } });
    // A sun with two cascades, one point light in view, one far behind the camera.
    _ = w.spawn(.{ tr.Transform3D{ .rot = Quat.fromEuler(-1.0, 0.5, 0) }, comps.DirectionalLight{ .cascades = 2 } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(1, 2, -10) }, comps.PointLight{ .range = 4 } });
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 0, 500) }, comps.PointLight{ .range = 4 } });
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

test "r3d: a frame built before the first tick draws everything that exists, from the camera's place" {
    const was_headless = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was_headless;
    var w = try testWorld();
    defer w.deinit();
    defer assets.unloadAll();
    const hero = w.spawn(.{tr.Transform3D{ .pos = Vec3.v(0, 0, -20) }});
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{}, cam3d.ThirdPersonOrbit{ .target = hero, .distance = 6, .pitch = 0, .yaw = 0, .pivot_offset = Vec3.v(0, 1, 0) } });
    // Spawned after install and never ticked: no GlobalTransform3D, no model resolved yet.
    for (0..20) |i| _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(@as(f32, @floatFromInt(i)) - 10, 0, -20) }, MeshRenderer{ .mesh = "builtin:cube" } });
    // The render callback runs before any tick, as the first frames of a window do.
    const view = cam3d.viewForRender(&w, 0.5);
    try std.testing.expect(view.pos.z > -20 and view.pos.z < -10);
    beginFrame(&w, view, 0.5);
    try std.testing.expectEqual(@as(u32, 20), stats.entities);
    try std.testing.expect(stats.visible >= 10);
}

test "r3d: point shadows go to the nearest shadowed lights, at most the budget, the same every frame" {
    const was_headless = gfx.headless;
    gfx.headless = true;
    defer gfx.headless = was_headless;
    var w = try testWorld();
    defer w.deinit();
    defer assets.unloadAll();
    _ = w.spawn(.{ tr.Transform3D{}, comps.Camera3D{ .far = 100 } });
    // Six shadowed lights, each farther from the camera than the one before, and a nearer one that
    // does not cast.
    const n_shadowed = 6;
    for (0..n_shadowed) |i| {
        const z = -3 - 2 * @as(f32, @floatFromInt(i));
        _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2, z) }, comps.PointLight{ .range = 20, .cast_shadows = true } });
        // A caster under each light.
        _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0.5, 0.5, z), .scale = Vec3.v(0.5, 0.5, 0.5) }, MeshRenderer{ .mesh = "builtin:cube" } });
    }
    _ = w.spawn(.{ tr.Transform3D{ .pos = Vec3.v(0, 2, -1.5) }, comps.PointLight{ .range = 20, .cast_shadows = false } });
    w.update(1.0 / 60.0);
    w.update(1.0 / 60.0);

    for (0..3) |_| {
        beginFrame(&w, cam3d.current(&w), 1);
        try std.testing.expectEqual(@as(u32, n_shadowed + 1), frame.n_lights);
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), frame.n_point_shadows);
        try std.testing.expectEqual(@as(u32, lights_mod.max_point_shadows), stats.point_lights);
        // Slot k holds the (k+1)-th nearest shadowed light.
        var seen: u32 = 0;
        for (light_data[0..frame.n_lights]) |l| {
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
    env.point_shadows = false;
    defer env.point_shadows = true;
    beginFrame(&w, cam3d.current(&w), 1);
    try std.testing.expectEqual(@as(u32, 0), frame.n_point_shadows);
    for (light_data[0..frame.n_lights]) |l| try std.testing.expect(l.cos_inner_shadow[1] < 0);
}
