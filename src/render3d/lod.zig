//! Mesh level of detail: coarser index ranges of the same vertices, made at import with meshoptimizer's
//! simplifier (or read from a file's `MSFT_lod` nodes), and the pick of a level by screen-space error.
//!
//! Every level of a primitive reuses the primitive's vertex buffer: a level is another range of the
//! mesh's index buffer, so a level switch changes one draw range and nothing else. Each level has an
//! error: the largest distance, in model units, its surface strays from the full mesh. A level is used
//! while that error, projected on the screen, stays under `Settings.threshold_px` pixels.
//!
//! LOD is off until `Settings.enabled` is set; with it off no level is generated and every mesh draws
//! level 0. Changing `enabled`, `levels`, `ratio` or `max_error` takes effect on the next frame: models
//! that are already loaded get their generated levels made, dropped or remade.
const model = @import("model.zig");
const std = @import("std");

/// Levels a mesh can have, level 0 (the full mesh) included.
pub const max_levels = 6;

pub const Settings = struct {
    /// Generate levels for every model, loaded or not yet, and pick them when drawing. Turning it off drops
    /// the generated levels (a file's own stay).
    enabled: bool = false,
    /// A level is used while its error stays under `threshold_px` / (`bias` x the object's `lod_bias`)
    /// pixels. Raise the bias for finer levels, lower it for coarser ones.
    bias: f32 = 1,
    threshold_px: f32 = 1,
    /// A level change needs the error to cross the threshold by this fraction (0.15 is 15 %), so a camera
    /// that hovers at a limit does not flip between two levels.
    hysteresis: f32 = 0.15,
    /// Shadow maps tolerate this many times the error of the camera, so they pick coarser levels.
    shadow_scale: f32 = 2,
    /// Import: how many coarser levels to make, the share of indices each keeps of the one before, and
    /// the error limit of a level as a fraction of the primitive's size.
    levels: u8 = 3,
    ratio: f32 = 0.5,
    max_error: f32 = 0.05,

    pub fn wanted(settings: Settings) ?Build {
        if (!settings.enabled) return null;
        return .{ .levels = settings.levels, .ratio = settings.ratio, .max_error = settings.max_error };
    }

    /// Makes the coarser levels of every primitive of `mesh`, appending their indices to `mesh.indices`, and
    /// sets `mesh.lod_error`. `gpa` owns the results until `drop` gives them back.
    pub fn generate(settings: Settings, gpa: std.mem.Allocator, mesh: *model.Mesh) !void {
        const want = @min(settings.levels, max_levels - 1);
        if (!settings.enabled or want == 0 or mesh.primitives.len == 0) return;
        const nv = mesh.vertices.len;
        const attrs = try gpa.alloc(f32, nv * attr_count);
        defer gpa.free(attrs);
        for (mesh.vertices, 0..) |v, i| {
            const at = attrs[i * attr_count ..][0..attr_count];
            at.* = .{ v.normal[0], v.normal[1], v.normal[2], v.uv[0], v.uv[1], 0, 0, 0, 0 };
            if (mesh.skinned()) for (0..4) |k| {
                at[5 + k] = @as(f32, @floatFromInt(mesh.skin_vertices[i].weights[k])) / 255.0;
            };
        }
        var extra: std.ArrayList(u32) = .empty;
        defer extra.deinit(gpa);
        const scratch = try gpa.alloc(u32, mesh.indices.len);
        defer gpa.free(scratch);
        const lods = try gpa.alloc(model.LodRange, mesh.primitives.len * want);
        var lods_kept = false;
        defer if (!lods_kept) gpa.free(lods);
        const base: u32 = @intCast(mesh.indices.len);
        var levels_made: usize = 0;
        for (mesh.primitives, 0..) |*p, pi| {
            const src = mesh.indices[p.first_index..][0..p.index_count];
            const size = primitiveSize(mesh.vertices, src);
            var prev = model.LodRange{ .first_index = p.first_index, .index_count = p.index_count };
            var prev_err: f32 = 0;
            var target: f32 = @floatFromInt(p.index_count);
            for (0..want) |l| {
                target *= settings.ratio;
                var out = prev;
                var err = prev_err;
                const goal: usize = @max(3, @as(usize, @intFromFloat(target)) / 3 * 3);
                if (size > 0 and p.index_count >= 12 and goal < prev.index_count) {
                    var rel: f32 = 0;
                    const n = meshopt_simplifyWithAttributes(
                        scratch.ptr,
                        src.ptr,
                        src.len,
                        @ptrCast(&mesh.vertices[0].pos),
                        nv,
                        @sizeOf(model.Vertex),
                        attrs.ptr,
                        attr_count * 4,
                        &attr_weights,
                        attr_count,
                        null,
                        goal,
                        settings.max_error,
                        simplify_sparse,
                        &rel,
                    );
                    if (n >= 3 and n * 10 < @as(usize, prev.index_count) * 9) {
                        out = .{ .first_index = base + @as(u32, @intCast(extra.items.len)), .index_count = @intCast(n) };
                        try extra.appendSlice(gpa, scratch[0..n]);
                        err = @max(prev_err, rel * size);
                    }
                }
                lods[pi * want + l] = out;
                if (out.index_count != prev.index_count) levels_made = @max(levels_made, l + 1);
                prev = out;
                prev_err = err;
                mesh.lod_error[l + 1] = @max(mesh.lod_error[l + 1], err);
            }
        }
        if (levels_made == 0) {
            mesh.lod_error = @splat(0);
            return;
        }
        const merged = try gpa.alloc(u32, mesh.indices.len + extra.items.len);
        lods_kept = true;
        const keep = levels_made;
        for (mesh.primitives, 0..) |*p, pi| p.lods = lods[pi * want ..][0..keep];
        for (keep + 1..max_levels) |l| mesh.lod_error[l] = 0;
        mesh.lod_levels = @intCast(keep + 1);
        @memcpy(merged[0..mesh.indices.len], mesh.indices);
        @memcpy(merged[mesh.indices.len..], extra.items);
        mesh.lod_base = mesh.indices;
        mesh.lod_heap_indices = merged;
        mesh.lod_heap_ranges = lods;
        mesh.indices = merged;
    }

    /// The level to draw now. `current` is the level the last frame chose (`unknown` for none): it only
    /// moves once the error is `hysteresis` past the threshold on the side of the change.
    pub fn choose(settings: *const Settings, errors: []const f32, px_per_unit: f32, limit: f32, current: u8) u8 {
        const h = std.math.clamp(settings.hysteresis, 0, 0.9);
        const coarse = pick(errors, px_per_unit, limit * (1 - h));
        if (current == unknown or current >= errors.len) return pick(errors, px_per_unit, limit);
        const fine = pick(errors, px_per_unit, limit * (1 + h));
        if (coarse > current) return coarse;
        if (fine < current) return fine;
        return current;
    }
};

pub const Build = struct {
    levels: u8,
    ratio: f32,
    max_error: f32,

    pub fn same(a: ?Build, b: ?Build) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return x.levels == y.levels and x.ratio == y.ratio and x.max_error == y.max_error;
    }
};

/// The level number `Asset.finest_lod` and the `unknown` state of a hysteresis use.
pub const unknown: u8 = 0xff;

extern fn meshopt_simplifyWithAttributes(
    destination: [*]u32,
    indices: [*]const u32,
    index_count: usize,
    vertex_positions: [*]const f32,
    vertex_count: usize,
    vertex_positions_stride: usize,
    vertex_attributes: [*]const f32,
    vertex_attributes_stride: usize,
    attribute_weights: [*]const f32,
    attribute_count: usize,
    vertex_lock: ?[*]const u8,
    target_index_count: usize,
    target_error: f32,
    options: c_uint,
    result_error: *f32,
) usize;

const simplify_sparse: c_uint = 1 << 1;

/// Floats per vertex that steer the simplifier besides the position: the normal, the texture coordinates
/// and, on a skinned mesh, the four joint weights. A collapse that bends the normal, tears a texture
/// seam or mixes skin weights costs more than one that does not.
const attr_count = 9;
const attr_weights = [attr_count]f32{ 0.5, 0.5, 0.5, 0.3, 0.3, 0.1, 0.1, 0.1, 0.1 };

/// Gives back what `generate` made on `mesh` and restores its full-detail index list.
pub fn drop(gpa: std.mem.Allocator, mesh: *model.Mesh) void {
    if (mesh.lod_heap_indices.len == 0) return;
    for (mesh.primitives) |*p| p.lods = &.{};
    mesh.indices = mesh.lod_base;
    gpa.free(mesh.lod_heap_indices);
    gpa.free(mesh.lod_heap_ranges);
    mesh.lod_heap_indices = &.{};
    mesh.lod_heap_ranges = &.{};
    mesh.lod_base = &.{};
    mesh.lod_levels = 1;
    mesh.lod_error = @splat(0);
}

/// The longest side of the box around the vertices `idx` uses: the unit simplifier errors are relative to
/// when it works on a subset of a mesh.
fn primitiveSize(vs: []const model.Vertex, idx: []const u32) f32 {
    if (idx.len == 0) return 0;
    var lo = vs[idx[0]].pos;
    var hi = lo;
    for (idx) |i| {
        for (0..3) |k| {
            lo[k] = @min(lo[k], vs[i].pos[k]);
            hi[k] = @max(hi[k], vs[i].pos[k]);
        }
    }
    return @max(hi[0] - lo[0], @max(hi[1] - lo[1], hi[2] - lo[2]));
}

/// The coarsest level whose error, times `px_per_unit`, stays within `limit` pixels. `errors[0]` is 0.
pub fn pick(errors: []const f32, px_per_unit: f32, limit: f32) u8 {
    var best: u8 = 0;
    for (errors[1..], 1..) |e, l| {
        if (e * px_per_unit <= limit) best = @intCast(l) else break;
    }
    return best;
}

test "pick takes the coarsest level under the limit" {
    const errs = [_]f32{ 0, 0.01, 0.05, 0.2 };
    try std.testing.expectEqual(@as(u8, 3), pick(&errs, 1, 1));
    try std.testing.expectEqual(@as(u8, 2), pick(&errs, 10, 1));
    try std.testing.expectEqual(@as(u8, 1), pick(&errs, 50, 1));
    try std.testing.expectEqual(@as(u8, 0), pick(&errs, 500, 1));
}

test "choose keeps a level until the error is past the threshold by the hysteresis" {
    const settings: Settings = .{ .hysteresis = 0.2 };
    const errs = [_]f32{ 0, 0.01 };
    // Error in pixels is 0.01 x px_per_unit: 1 px is the limit.
    try std.testing.expectEqual(@as(u8, 0), settings.choose(&errs, 90, 1, 0));
    try std.testing.expectEqual(@as(u8, 1), settings.choose(&errs, 70, 1, 0));
    try std.testing.expectEqual(@as(u8, 1), settings.choose(&errs, 110, 1, 1));
    try std.testing.expectEqual(@as(u8, 0), settings.choose(&errs, 130, 1, 1));
    try std.testing.expectEqual(@as(u8, 1), settings.choose(&errs, 100, 1, unknown));
}
