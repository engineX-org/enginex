//! Morph targets (blend shapes) of a glTF mesh, blended by weights. `MorphWeights` is the component: one weight per
//! target, in the order of the file.
//!
//!     world.add(hero, render3d.MorphWeights{});                                 // all targets off
//!     world.get(render3d.MorphWeights, hero).?.weights[2] = 0.5;                // target 2 half on
//!     try anim.tween(.{ .cmd = &cmd, .target = hero, .path = "MorphWeights.weights.2", .to = .of(1.0), .seconds = 0.3 }); // or a tween or timeline track
//!
//! A mesh with targets and no `MorphWeights` on its entity draws with the weights the file gives it. The
//! `weights` channel of a glTF clip (`Clip.morph`) drives the component while the `Animator3D` plays that clip.
//!
//! The blended vertices are `position + sum(weight * delta)` and `normalize(normal + sum(weight * normal delta))`;
//! the tangent and the texture coordinates are the mesh's own. A skinned mesh is morphed first and skinned after,
//! so a target moves with the joints. The renderer blends into a per-frame vertex buffer with a compute shader
//! (`morph.glsl`, any number of targets, one thread per vertex). A component holds `max_weights` weights; targets after those blend at weight 0.
const model = @import("model.zig");
const std = @import("std");

pub const max_weights = 64;

/// The weights of the morph targets of the entity's mesh. Without this component the mesh uses the weights its
/// file gives.
pub const MorphWeights = struct {
    pub const scene_group = "Animation";
    pub const scene_dims = .@"3d";
    /// One weight per target, in the order of the file: 0 is off and 1 is the full target. Targets past the 64th
    /// stay at 0.
    weights: [max_weights]f32 = @splat(0),
    /// Engine state: the weights when the `Animator3D` last began a crossfade.
    fade_from: [max_weights]f32 = @splat(0),

    pub const scene_skip = .{"fade_from"};
};

/// How far the weights can move a vertex of the model from where its mesh has it: the sum over the targets of `|weight|`
/// times the longest delta of the target. The bounds of an entity grow by it, so a mesh morphed out of its rest bounds is
/// not culled, at any weight, negative ones too.
pub fn reachOf(md: *const model.Model, weights: *const [max_weights]f32) f32 {
    var r: f32 = 0;
    for (md.morph_reach, 0..) |t, i| {
        if (i >= max_weights) break;
        r += @abs(weights[i]) * t;
    }
    return r;
}

pub fn weightsOf(mw: ?*const MorphWeights, mesh: *const model.Mesh, out: *[max_weights]f32) void {
    @memset(out, 0);
    const m = mesh.morph orelse return;
    const n = @min(m.targets, max_weights);
    if (mw) |c| {
        @memcpy(out[0..n], c.weights[0..n]);
    } else {
        @memcpy(out[0..n], m.defaults[0..n]);
    }
}

/// The weights of a clip's `weights` channel at `time`, for `out.len` targets (extra targets get 0).
pub fn sampleTrack(tr: model.MorphTrack, time: f32, out: []f32) void {
    @memset(out, 0);
    const nt = tr.targets;
    const nk = tr.times.len;
    const n = @min(out.len, nt);
    if (nk == 0) return;
    const per_key: usize = if (tr.interp == .cubic) 3 else 1;
    const value = struct {
        fn at(t: model.MorphTrack, k: usize, target: usize) f32 {
            const pk: usize = if (t.interp == .cubic) 3 else 1;
            const base = k * t.targets * pk + (if (t.interp == .cubic) t.targets else 0);
            return t.values[base + target];
        }
    }.at;
    if (time <= tr.times[0] or nk == 1) {
        for (0..n) |i| out[i] = value(tr, 0, i);
        return;
    }
    if (time >= tr.times[nk - 1]) {
        for (0..n) |i| out[i] = value(tr, nk - 1, i);
        return;
    }
    var k: usize = 0;
    while (tr.times[k + 1] <= time) k += 1;
    const t0 = tr.times[k];
    const t1 = tr.times[k + 1];
    const u = (time - t0) / (t1 - t0);
    switch (tr.interp) {
        .step => for (0..n) |i| {
            out[i] = value(tr, k, i);
        },
        .linear => for (0..n) |i| {
            const a = value(tr, k, i);
            const b = value(tr, k + 1, i);
            out[i] = a + (b - a) * u;
        },
        .cubic => {
            const dt = t1 - t0;
            const uu = u * u;
            const uuu = uu * u;
            for (0..n) |i| {
                const v0 = value(tr, k, i);
                const v1 = value(tr, k + 1, i);
                const out_tan = tr.values[k * nt * per_key + 2 * nt + i];
                const in_tan = tr.values[(k + 1) * nt * per_key + i];
                out[i] = (2 * uuu - 3 * uu + 1) * v0 + (uuu - 2 * uu + u) * dt * out_tan + (-2 * uuu + 3 * uu) * v1 + (uuu - uu) * dt * in_tan;
            }
        },
    }
}

fn blend(mesh: *const model.Mesh, weights: []const f32, out: []model.Vertex, normals: bool) void {
    const m = mesh.morph.?;
    for (mesh.vertices, out, 0..) |v, *o, i| {
        o.* = v;
        var moved = false;
        for (m.entries[m.offsets[i]..m.offsets[i + 1]]) |e| {
            const w = if (e.target < weights.len) weights[e.target] else 0;
            if (w == 0) continue;
            moved = true;
            for (0..3) |k| {
                o.pos[k] += w * e.dpos[k];
                if (normals) o.normal[k] += w * e.dnor[k];
            }
        }
        if (moved) {
            const len = @sqrt(o.normal[0] * o.normal[0] + o.normal[1] * o.normal[1] + o.normal[2] * o.normal[2]);
            if (len > 1e-12) for (0..3) |k| {
                o.normal[k] /= len;
            };
        }
    }
}

const testing = std.testing;

test "morph: sparse and dense targets become per-vertex lists, and the blend adds the weighted deltas (a sparse accessor is a codec the scenes cannot reach)" {
    var md = model.loadTestFile("morph_sparse.glb") orelse return error.TestUnexpectedResult;
    defer md.deinit();
    const mesh = &md.meshes[0];
    const m = mesh.morph.?;
    try testing.expectEqual(@as(u32, 3), m.targets);
    try testing.expectEqualSlices(f32, &.{ 0, 0, 0.5 }, m.defaults);
    try testing.expectEqual(@as(usize, 26), m.offsets.len);
    try testing.expectEqual(@as(usize, 5 + 5 + 24), m.entries.len);
    const at = struct {
        fn list(mm: model.Morph, v: usize) []const model.MorphEntry {
            return mm.entries[mm.offsets[v]..mm.offsets[v + 1]];
        }
    }.list;
    try testing.expectEqual(@as(usize, 0), at(m, 12).len);
    try testing.expectEqual(@as(usize, 1), at(m, 0).len);
    const corner = at(m, 24);
    try testing.expectEqual(@as(usize, 3), corner.len);
    try testing.expectEqual(@as(u32, 0), corner[0].target);
    try testing.expectEqual([3]f32{ 0, 0.5, 0 }, corner[0].dpos);
    try testing.expectEqual([3]f32{ 0.4, 0, 0 }, corner[1].dpos);
    try testing.expectEqual([3]f32{ 0.5, 0, 0 }, corner[1].dnor);
    try testing.expectEqual(@as(u32, 2), corner[2].target);
    try testing.expectApproxEqAbs(@as(f32, 0.5), m.target_reach[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.4), m.target_reach[1], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.35355338), m.target_reach[2], 1e-6);
    var w: [max_weights]f32 = @splat(0);
    w[0] = 2;
    w[1] = -1;
    try testing.expectApproxEqAbs(@as(f32, 2 * 0.5 + 0.4), reachOf(&md, &w), 1e-6);
    try testing.expectEqual(@as(f32, 0), reachOf(&md, &@as([max_weights]f32, @splat(0))));

    var out: [25]model.Vertex = undefined;
    blend(mesh, &.{ 0, 0, 0 }, &out, true);
    for (mesh.vertices, out) |v, o| try testing.expectEqual(v, o);
    blend(mesh, &.{ 1, 1, 1 }, &out, true);
    try testing.expectApproxEqAbs(@as(f32, 1.65), out[24].pos[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.75), out[24].pos[1], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.5) / @sqrt(@as(f32, 1.25)), out[24].normal[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1) / @sqrt(@as(f32, 1.25)), out[24].normal[2], 1e-6);
    try testing.expectEqual(mesh.vertices[24].uv, out[24].uv);
    try testing.expectEqual(mesh.vertices[12], out[12]);
}

test "morph: a weights channel is sampled with step, linear and cubic spline keys (table test: the clips of the checks only have linear keys)" {
    const times = [_]f32{ 0, 1, 2 };
    const linear = [_]f32{ 0, 10, 1, 20, 4, 40 };
    const t_lin: model.MorphTrack = .{ .interp = .linear, .times = &times, .values = &linear, .targets = 2 };
    var w: [2]f32 = undefined;
    sampleTrack(t_lin, 0.5, &w);
    try testing.expectEqualSlices(f32, &.{ 0.5, 15 }, &w);
    sampleTrack(t_lin, 1.5, &w);
    try testing.expectEqualSlices(f32, &.{ 2.5, 30 }, &w);
    sampleTrack(t_lin, -1, &w);
    try testing.expectEqualSlices(f32, &.{ 0, 10 }, &w);
    sampleTrack(t_lin, 9, &w);
    try testing.expectEqualSlices(f32, &.{ 4, 40 }, &w);
    const t_step: model.MorphTrack = .{ .interp = .step, .times = &times, .values = &linear, .targets = 2 };
    sampleTrack(t_step, 1.9, &w);
    try testing.expectEqualSlices(f32, &.{ 1, 20 }, &w);
    const cubic = [_]f32{ 0, 0, 0, 10, 0, 0, 0, 0, 1, 20, 0, 0, 0, 0, 4, 40, 0, 0 };
    const t_cub: model.MorphTrack = .{ .interp = .cubic, .times = &times, .values = &cubic, .targets = 2 };
    sampleTrack(t_cub, 0.5, &w);
    try testing.expectApproxEqAbs(@as(f32, 0.5), w[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 15), w[1], 1e-5);
    sampleTrack(t_cub, 1, &w);
    try testing.expectEqualSlices(f32, &.{ 1, 20 }, &w);
    var bent = cubic;
    bent[4] = 4;
    const t_bent: model.MorphTrack = .{ .interp = .cubic, .times = &times, .values = &bent, .targets = 2 };
    sampleTrack(t_bent, 0.5, &w);
    try testing.expectApproxEqAbs(@as(f32, 0.5 + 0.125 * 4), w[0], 1e-6);
}
