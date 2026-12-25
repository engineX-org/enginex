const std = @import("std");
const log = @import("../log.zig");
const ecs = @import("../ecs/ecs.zig");
pub const graph = @import("../anim/graph.zig");
const anim_mod = @import("../anim/anim.zig");
const pose_mod = @import("../anim/pose.zig");
const ikm = @import("../anim/ik.zig");
const fileio = @import("../fileio.zig");
const assets = @import("assets.zig");
const model_mod = @import("model.zig");
const anim = @import("anim.zig");
const clip_library = @import("clip_library.zig");
const Mesh3D = @import("components.zig").Mesh3D;

const Model = model_mod.Model;

const Bound = struct { compiled: *const graph.Compiled, asset: assets.Handle, clips: [*]const model_mod.Clip, binding: *graph.Binding };

fn clipsFor(an: ?*const anim.Animator3D, md: *const Model) []const model_mod.Clip {
    return if (an) |a| anim.clipsOf(a, md) else md.clips;
}

var bound: std.ArrayList(Bound) = .empty;

fn bindingFor(c: *const graph.Compiled, h: assets.Handle, md: *const Model, clips: []const model_mod.Clip, sources: []const graph.NamedSource) ?*const graph.Binding {
    const sk = if (md.skeleton) |*s| s else return null;
    const skin = md.skin orelse return null;
    for (bound.items) |*b| {
        if (b.compiled == c and b.asset == h and b.clips == clips.ptr) return b.binding;
    }
    const nb = makeBinding(c, md, clips, sk, skin, sources) orelse return null;
    for (bound.items) |*b| {
        if (b.compiled == c and b.asset == h) {
            b.binding.deinit(fileio.alloc);
            b.binding = nb;
            b.clips = clips.ptr;
            return nb;
        }
    }
    bound.append(fileio.alloc, .{ .compiled = c, .asset = h, .clips = clips.ptr, .binding = nb }) catch return null;
    return nb;
}

fn makeBinding(c: *const graph.Compiled, md: *const Model, mclips: []const model_mod.Clip, sk: *const pose_mod.Skeleton, skin: model_mod.Skin, sources: []const graph.NamedSource) ?*graph.Binding {
    const gpa = fileio.alloc;
    const clips = gpa.alloc(graph.RigClip, mclips.len) catch return null;
    defer gpa.free(clips);
    for (mclips, clips) |*cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration, .baked = &cl.baked };
    const names = gpa.alloc([]const u8, skin.joints.len) catch return null;
    defer gpa.free(names);
    for (skin.joints, names) |nd, *o| o.* = md.nodes[nd].name;
    const b = graph.Binding.init(gpa, c, .{ .skeleton = sk, .clips = clips, .joint_names = names }, sources) catch return null;
    if (b.missing.len > 0) log.err("anim graph: {s}: the model {s} has no '{s}'\n", .{ c.path, md.path, b.missing });
    return b;
}

var load_error: [160]u8 = undefined;
var load_error_len: usize = 0;
var load_error_asset: [160]u8 = undefined;
var load_error_asset_len: usize = 0;

/// What loading `asset` said when it failed; null when the last failure was another asset.
pub fn loadErrorOf(asset: []const u8) ?[]const u8 {
    if (!std.mem.eql(u8, load_error_asset[0..load_error_asset_len], asset)) return null;
    return load_error[0..load_error_len];
}

fn resolveOne(an: *anim_mod.Anim, g: *graph.AnimGraph, mr: *const Mesh3D, animator: ?*const anim.Animator3D, bind: bool) void {
    g.rt.binding = null;
    if (g.asset.len == 0 or mr.rt.asset == assets.invalid) return;
    if (g.rt.compiled == null or !std.mem.eql(u8, g.rt.compiled.?.path, g.asset)) {
        if (g.rt.failed_ptr == @intFromPtr(g.asset.ptr)) return;
        const c = an.loadGraph(g.asset) catch {
            const msg = an.message();
            log.err("{s}\n", .{msg});
            load_error_len = @min(msg.len, load_error.len);
            @memcpy(load_error[0..load_error_len], msg[0..load_error_len]);
            load_error_asset_len = @min(g.asset.len, load_error_asset.len);
            @memcpy(load_error_asset[0..load_error_asset_len], g.asset[0..load_error_asset_len]);
            g.rt.failed_ptr = @intFromPtr(g.asset.ptr);
            return;
        };
        g.rt.compiled = c;
        g.rt.bound = false;
    }
    if (bind and !g.rt.bound) {
        graph.bindTo(g, g.rt.compiled.?);
        g.rt.bound = true;
    }
    const md = &assets.get(mr.rt.asset).model;
    g.rt.binding = bindingFor(g.rt.compiled.?, mr.rt.asset, md, clipsFor(animator, md), an.pose_sources.items);
}

/// Serial part of a tick: loads the graph of each entity and binds it to the entity's model. An entity
/// whose graph or model is not ready keeps no binding and its palette stays the rest pose.
pub fn resolve(w: *ecs.World) void {
    const an = w.resource(anim_mod.Anim) orelse return;
    var it = w.query(.{ *graph.AnimGraph, Mesh3D, ?*const anim.Animator3D }).chunks();
    while (it.next()) |ch| {
        const animators = ch.slice(anim.Animator3D);
        for (ch.slice(graph.AnimGraph), ch.slice(Mesh3D), 0..) |*g, *mr, i| resolveOne(an, g, mr, if (i < animators.len) &animators[i] else null, true);
    }
}

pub const Lookup = union(enum) {
    binding: *const graph.Binding,
    no_anim,
    no_graph,
    no_mesh_renderer,
    no_animator,
    model_not_ready,
    load_failed,
    not_skinned,
};

/// The binding of one entity's graph to its model, loading both when they are not yet, outside a tick (the
/// editor's preview). The saved fields of the component stay as they are: the graph is not tied to the
/// saved state (`graph.bindTo`), the caller does that on a copy. Says why when there is no binding.
pub fn lookupEntity(w: *ecs.World, e: ecs.Entity) Lookup {
    const an = w.resource(anim_mod.Anim) orelse return .no_anim;
    const g = w.get(graph.AnimGraph, e) orelse return .no_graph;
    const mr = w.get(Mesh3D, e) orelse return .no_mesh_renderer;
    if (w.get(anim.Animator3D, e) == null) return .no_animator;
    @import("render.zig").resolveOne(w.pool, mr);
    if (w.get(anim.Animator3D, e)) |animator| if (mr.rt.asset != assets.invalid) anim.resolveClips(w, animator, &assets.get(mr.rt.asset).model);
    resolveOne(an, g, mr, w.get(anim.Animator3D, e), false);
    if (g.rt.binding) |b| return .{ .binding = b };
    if (mr.rt.failed) return .load_failed;
    if (mr.rt.asset == assets.invalid) return .model_not_ready;
    if (g.rt.failed_ptr == @intFromPtr(g.asset.ptr)) return .load_failed;
    return .not_skinned;
}

/// Worker part: one tick of the graph and the palette of its pose. False when the entity has no graph
/// to run.
pub fn update(g: *graph.AnimGraph, md: *const Model, dt: f32, out: []anim.Rows, plan: ?*const ikm.Plan) bool {
    const b = g.rt.binding orelse return false;
    const c = g.rt.compiled orelse return false;
    const sk = if (md.skeleton) |*s| s else return false;
    graph.step(g, c, b, dt);
    evaluateIk(g, c, b, sk, dt, out, .full, plan);
    return true;
}

pub fn evaluateIk(g: *const graph.AnimGraph, c: *const graph.Compiled, b: *const graph.Binding, sk: *const pose_mod.Skeleton, dt: f32, out: []anim.Rows, detail: graph.Detail, plan: ?*const ikm.Plan) void {
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = graph.evaluatePoseDetail(g, c, b, sk, dt, &arena, detail);
    if (plan) |pl| ikm.apply(sk, p, pl);
    sk.palette(p, out[0..sk.joints]);
}

/// The model-space matrix of joint `joint` in the pose the graph's logic state makes, as `anim.jointWorldLogic` does for
/// an `Animator3D` without a graph. A graph with a pose source includes the source's pose. Null without a binding.
pub fn jointWorldLogic(g: *const graph.AnimGraph, md: *const Model, joint: usize) ?anim.Rows {
    const b = g.rt.binding orelse return null;
    const c = g.rt.compiled orelse return null;
    const sk = if (md.skeleton) |*s| s else return null;
    if (joint >= sk.joints) return null;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = graph.evaluatePoseDetail(g, c, b, sk, 0, &arena, .full);
    return sk.jointWorld(p, joint);
}
