pub const graph = @import("../anim/graph.zig");

const ecs = @import("../ecs/ecs.zig");

const log = @import("../log.zig");

const anim = @import("anim.zig");
const anim_mod = @import("../anim/anim.zig");
const assets = @import("assets.zig");
const Assets = @import("../Assets.zig");
const clip_library = @import("clip_library.zig");
const fileio = @import("../fileio.zig");
const ikm = @import("../anim/ik.zig");
const Mesh3D = @import("components.zig").Mesh3D;
const model_mod = @import("model.zig");
const pose_mod = @import("../anim/pose.zig");
const std = @import("std");

const Model = model_mod.Model;

pub const Bound = struct { compiled: *const graph.Compiled, asset: assets.Handle, clips: [*]const model_mod.Clip, binding: *graph.Binding };

fn clipsFor(an: ?*const anim.Animator3D, md: *const Model) []const model_mod.Clip {
    return if (an) |a| anim.clipsOf(a, md) else md.clips;
}

fn bindingFor(o: struct { bound: *std.ArrayList(Bound), c: *const graph.Compiled, h: assets.Handle, md: *const Model, clips: []const model_mod.Clip, sources: []const graph.NamedSource }) ?*const graph.Binding {
    const bound = o.bound;
    const c = o.c;
    const h = o.h;
    const md = o.md;
    const clips = o.clips;
    const sk = if (md.skeleton) |*s| s else return null;
    const skin = md.skin orelse return null;
    for (bound.items) |*b| {
        if (b.compiled == c and b.asset == h and b.clips == clips.ptr) return b.binding;
    }
    const nb = makeBinding(.{ .c = c, .md = md, .mclips = clips, .sk = sk, .skin = skin, .sources = o.sources }) orelse return null;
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

fn makeBinding(args: struct { c: *const graph.Compiled, md: *const Model, mclips: []const model_mod.Clip, sk: *const pose_mod.Skeleton, skin: model_mod.Skin, sources: []const graph.NamedSource }) ?*graph.Binding {
    const gpa = fileio.alloc;
    const clips = gpa.alloc(graph.RigClip, args.mclips.len) catch return null;
    defer gpa.free(clips);
    for (args.mclips, clips) |*cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration, .baked = &cl.baked };
    const names = gpa.alloc([]const u8, args.skin.joints.len) catch return null;
    defer gpa.free(names);
    for (args.skin.joints, names) |nd, *o| o.* = args.md.nodes[nd].name;
    const b = graph.Binding.create(gpa, args.c, .{ .skeleton = args.sk, .clips = clips, .joint_names = names }, args.sources) catch return null;
    if (b.missing.len > 0) log.err("anim graph: {s}: the model {s} has no '{s}'\n", .{ args.c.path, args.md.path, b.missing });
    return b;
}

/// Empty when the load has not failed.
pub fn loadErrorOf(g: *const graph.AnimGraph) []const u8 {
    return g.rt.failed_msg;
}

fn resolveOne(o: struct { models: *assets.Models, an: *anim_mod.Anim, g: *graph.AnimGraph, mr: *const Mesh3D, animator: ?*const anim.Animator3D, bind: bool }) void {
    o.g.rt.binding = null;
    if (o.g.asset.len == 0 or o.mr.rt.asset == assets.invalid) return;
    if (o.g.rt.compiled == null or !std.mem.eql(u8, o.g.rt.compiled.?.path, o.g.asset)) {
        if (o.g.rt.failed_ptr == @intFromPtr(o.g.asset.ptr)) return;
        const c = o.an.loadGraph(o.g.asset) catch {
            const msg = o.an.message();
            log.err("{s}\n", .{msg});
            o.g.rt.failed_msg = o.an.intern(msg[0..@min(msg.len, 160)]);
            o.g.rt.failed_ptr = @intFromPtr(o.g.asset.ptr);
            return;
        };
        o.g.rt.compiled = c;
        o.g.rt.bound = false;
    }
    if (o.bind and !o.g.rt.bound) {
        graph.bindTo(o.g, o.g.rt.compiled.?);
        o.g.rt.bound = true;
    }
    const md = &o.models.get(o.mr.rt.asset).model;
    o.g.rt.binding = bindingFor(.{ .bound = &o.models.graph_bindings, .c = o.g.rt.compiled.?, .h = o.mr.rt.asset, .md = md, .clips = clipsFor(o.animator, md), .sources = o.an.pose_sources.items });
}

/// Serial part of a tick: loads the graph of each entity and binds it to the entity's model. An entity
/// whose graph or model is not ready keeps no binding and its palette stays the rest pose.
pub fn resolve(w: *ecs.World) void {
    const an = w.resource(anim_mod.Anim) orelse return;
    const models = &(Assets.of(w) orelse return).models;
    var it = w.query(.{ *graph.AnimGraph, Mesh3D, ?*const anim.Animator3D }).chunks();
    while (it.next()) |ch| {
        const animators = ch.slice(anim.Animator3D);
        for (ch.slice(graph.AnimGraph), ch.slice(Mesh3D), 0..) |*g, *mr, i| resolveOne(.{ .models = models, .an = an, .g = g, .mr = mr, .animator = if (i < animators.len) &animators[i] else null, .bind = true });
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
    const loaded = Assets.of(w) orelse return .model_not_ready;
    @import("render.zig").resolveOne(.{ .assets = loaded, .pool = w.pool, .gfx = @import("../gfx.zig").Gfx.of(w), .mr = mr });
    if (w.get(anim.Animator3D, e)) |animator| if (mr.rt.asset != assets.invalid) anim.resolveClips(w, &loaded.clips, animator, &loaded.models.get(mr.rt.asset).model);
    resolveOne(.{ .models = &loaded.models, .an = an, .g = g, .mr = mr, .animator = w.get(anim.Animator3D, e), .bind = false });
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
    (g).step(c, b, dt);
    evaluateIk(.{ .g = g, .c = c, .b = b, .sk = sk, .dt = dt, .out = out, .detail = .full, .plan = plan });
    return true;
}

pub fn evaluateIk(o: struct { g: *const graph.AnimGraph, c: *const graph.Compiled, b: *const graph.Binding, sk: *const pose_mod.Skeleton, dt: f32, out: []anim.Rows, detail: graph.Detail, plan: ?*const ikm.Plan }) void {
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    const p = (o.g).evaluatePoseDetail(.{ .c = o.c, .b = o.b, .sk = o.sk, .dt = o.dt, .arena = &arena, .detail = o.detail });
    if (o.plan) |pl| ikm.apply(o.sk, p, pl);
    o.sk.palette(p, o.out[0..o.sk.joints]);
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
    const p = (g).evaluatePoseDetail(.{ .c = c, .b = b, .sk = sk, .dt = 0, .arena = &arena, .detail = .full });
    return sk.jointWorld(p, joint);
}
