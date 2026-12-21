const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
pub const graph = @import("../anim/graph.zig");
const anim_mod = @import("../anim/anim.zig");
const pose_mod = @import("../anim/pose.zig");
const fileio = @import("../fileio.zig");
const assets = @import("assets.zig");
const model_mod = @import("model.zig");
const anim = @import("anim.zig");
const MeshRenderer = @import("components.zig").MeshRenderer;

const Model = model_mod.Model;

const Bound = struct { compiled: *const graph.Compiled, asset: assets.Handle, clips: [*]const model_mod.Clip, binding: *graph.Binding };

var bound: std.ArrayList(Bound) = .empty;

fn bindingFor(c: *const graph.Compiled, h: assets.Handle, md: *const Model, sources: []const graph.NamedSource) ?*const graph.Binding {
    const sk = if (md.skeleton) |*s| s else return null;
    const skin = md.skin orelse return null;
    for (bound.items) |*b| {
        if (b.compiled == c and b.asset == h) {
            if (b.clips == md.clips.ptr) return b.binding;
            b.binding.deinit(fileio.alloc);
            b.binding = makeBinding(c, md, sk, skin, sources) orelse return null;
            b.clips = md.clips.ptr;
            return b.binding;
        }
    }
    const nb = makeBinding(c, md, sk, skin, sources) orelse return null;
    bound.append(fileio.alloc, .{ .compiled = c, .asset = h, .clips = md.clips.ptr, .binding = nb }) catch return null;
    return nb;
}

fn makeBinding(c: *const graph.Compiled, md: *const Model, sk: *const pose_mod.Skeleton, skin: model_mod.Skin, sources: []const graph.NamedSource) ?*graph.Binding {
    const gpa = fileio.alloc;
    const clips = gpa.alloc(graph.RigClip, md.clips.len) catch return null;
    defer gpa.free(clips);
    for (md.clips, clips) |*cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration, .baked = &cl.baked };
    const names = gpa.alloc([]const u8, skin.joints.len) catch return null;
    defer gpa.free(names);
    for (skin.joints, names) |nd, *o| o.* = md.nodes[nd].name;
    const b = graph.Binding.init(gpa, c, .{ .skeleton = sk, .clips = clips, .joint_names = names }, sources) catch return null;
    if (b.missing.len > 0) std.debug.print("anim graph: {s}: the model {s} has no '{s}'\n", .{ c.path, md.path, b.missing });
    return b;
}

fn resolveOne(an: *anim_mod.Anim, g: *graph.AnimGraph, mr: *const MeshRenderer) void {
    g.rt.binding = null;
    if (g.asset.len == 0 or mr.rt.asset == assets.invalid) return;
    if (g.rt.compiled == null or !std.mem.eql(u8, g.rt.compiled.?.path, g.asset)) {
        if (g.rt.failed_ptr == @intFromPtr(g.asset.ptr)) return;
        const c = an.loadGraph(g.asset) catch {
            std.debug.print("{s}\n", .{an.message()});
            g.rt.failed_ptr = @intFromPtr(g.asset.ptr);
            return;
        };
        g.rt.compiled = c;
        graph.bindTo(g, c);
    }
    g.rt.binding = bindingFor(g.rt.compiled.?, mr.rt.asset, &assets.get(mr.rt.asset).model, an.pose_sources.items);
}

/// Serial part of a tick: loads the graph of each entity and binds it to the entity's model. An entity
/// whose graph or model is not ready keeps no binding and its palette stays the rest pose.
pub fn resolve(w: *ecs.World) void {
    const an = w.resource(anim_mod.Anim) orelse return;
    var it = w.query(.{ *graph.AnimGraph, MeshRenderer }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(graph.AnimGraph), ch.slice(MeshRenderer)) |*g, *mr| resolveOne(an, g, mr);
    }
}

/// Worker part: one tick of the graph and the palette of its pose. False when the entity has no graph
/// to run.
pub fn update(g: *graph.AnimGraph, md: *const Model, dt: f32, out: []anim.Rows) bool {
    const b = g.rt.binding orelse return false;
    const c = g.rt.compiled orelse return false;
    const sk = if (md.skeleton) |*s| s else return false;
    graph.step(g, c, b, dt);
    graph.evaluate(g, c, b, sk, dt, out);
    return true;
}
