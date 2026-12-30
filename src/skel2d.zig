//! 2D skeletal animation: a skeleton of bones, a mesh whose vertices follow them, clips for the bones,
//! and the animation graph (`anim.graph`) to play and blend the clips. Exported as `enginex.skel2d`.
//!
//!     scene.Registry.init(.{ Transform2D } ++ skel2d.components ++ anim.components)
//!     anim.install(&world, .{ .registry = &reg, .source = source });
//!     skel2d.install(&world, .{ .source = source });
//!
//!     .{ .Transform2D = .{ .pos = .{ 0, 80 } },
//!        .Skeleton2D = .{ .rig = "rig/hero.skel2d", .clips = "rig/hero.clips2d", .art = "art/hero.png",
//!                         .normal_art = "art/hero_n.png", .clip = "idle" } },
//!
//! `install` also registers the render hook that draws every skeleton each frame, in the canvas of its
//! `layer` and, with a `normal_art`, its normals in the canvas of its `normal_layer`.
//!
//! Files. Three data files, read like the other data files (`scene.Store`, `.version = 1`). All angles
//! are radians, all lengths pixels, y grows down, a positive angle turns x toward y.
//!
//! The rig, `.skel2d`: the bones (a parent comes before its children, `parent` names it, empty for a
//! root), and the parts, triangle meshes in the rest pose, in the local space of the entity. A part's
//! triangles draw in the order of the parts; all parts use the `art` of the component.
//!
//!     .{
//!         .version = 1,
//!         .bones = .{
//!             .{ .name = "hip", .pos = .{ 0, 0 } },
//!             .{ .name = "thigh", .parent = "hip", .pos = .{ 0, 4 }, .tip = .{ 0, 30 } },
//!         },
//!         .parts = .{
//!             .{ .name = "leg", .indices = .{ 0, 1, 2 }, .vertices = .{
//!                 .{ .pos = .{ -4, 0 }, .uv = .{ 0, 0 }, .bones = .{ 0, 1 }, .weights = .{ 0.25, 0.75 } },
//!                 ...
//!
//! A vertex lists up to 4 bones (indices into `.bones`) and a weight for each. The weights are
//! normalised to sum to 1 when the file is read; a vertex with no bone, a bone that does not exist, a
//! negative or non-finite weight, or weights that sum to 0 is an error that names the part and the
//! vertex. A vertex at rest is exactly where the file puts it, whatever the bones' rest pose.
//!
//! The clips, `.clips2d`: tracks of keys per bone, by bone name. A key's value replaces the bone's rest
//! value (it is not an offset). A bone without a track holds its rest pose. `duration` of 0 is the
//! time of the last key. Rotations take the shorter way between two keys, so a turn of 180 degrees or
//! more needs a key in between. A track's `rotate_interp`, `translate_interp` and `scale_interp` are `.linear` or `.step`.
//!
//!     .{
//!         .version = 1,
//!         .clips = .{
//!             .{ .name = "walk", .duration = 0.8, .tracks = .{
//!                 .{ .bone = "thigh", .rotate = .{ .{ .t = 0, .angle = 0.4 }, .{ .t = 0.4, .angle = -0.4 }, .{ .t = 0.8, .angle = 0.4 } } },
//!                 .{ .bone = "hip", .translate = .{ .{ .t = 0, .v = .{ 0, 0 } }, .{ .t = 0.4, .v = .{ 0, -3 } }, .{ .t = 0.8, .v = .{ 0, 0 } } } },
//!             } },
//!
//! Clips are baked at load by the sampler of `anim.clip` and are played by it: they sample at the
//! fixed ticks of the world.
//!
//! The graph. Put an `AnimGraph` component (`anim.components`) on the entity and its `.animgraph` file
//! runs the clips by name, with blends, state machines, layers and bone masks (joint names are bone
//! names). Without one, `Skeleton2D.clip` plays on its own (`play`, `loop`, `speed`).
//!
//! Skinning. Each frame, `draw` blends the palettes of the last two ticks by the render alpha and
//! moves every vertex to the weighted sum of its bones' transforms (linear blend skinning, on the
//! CPU: a mesh of a few hundred vertices costs far less than the draw it feeds, so there is no GPU
//! path yet). The normal of each vertex turns with it, by the weighted sum of the inverse transposes
//! of the bones' linear parts, so a normal map keeps its lit side while a bone turns. A canvas with a
//! normals canvas draws the normals through `lights2d.drawMaps`.
//!
//! Time and determinism. The step runs once per tick in `.update` and advances by the world's `dt`:
//! nothing reads a wall clock. The graph's logic is plain IEEE float arithmetic in a fixed order and
//! the same on every CPU; the poses (sampler, palette) and skinning are presentation, deterministic
//! on one machine and binary, for any number of workers, and not bit-identical across CPUs. A lockstep
//! game must not drive gameplay from `boneLocal`. `vertexHash` hashes the skinned vertices of the
//! world's skeletons for replay checks.
const anim = @import("anim/anim.zig");
const clip_mod = @import("anim/clip.zig");
const data_files = @import("data_files.zig");
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const graph = @import("anim/graph.zig");
const kernel = @import("anim/kernel.zig");
const lights2d = @import("lights2d.zig");
const log = @import("log.zig");
const m = @import("math.zig");
const pose_mod = @import("anim/pose.zig");
const reflect = @import("scene/reflect.zig");
const RunAssets = @import("Assets.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const transform = @import("transform.zig");

const gpa = fileio.uncounted;
const Allocator = std.mem.Allocator;
const Vec2 = m.Vec2;
const Color = m.Color;
const Entity = ecs.Entity;
const v2 = m.v2;

pub const max_bones = 64;
pub const max_influences = 4;
pub const max_vertices = 1 << 16;

pub const Vertex = gfx.MeshVertex;

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{Skeleton2D};

pub const Bone = struct {
    name: []const u8 = "",
    /// Empty for a root.
    parent: []const u8 = "",
    pos: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,
    /// Where the bone ends, in its own space: the editor draws the bone from its joint to here and
    /// weights vertices by their distance to that segment. Skinning does not use it.
    tip: Vec2 = .{},
};

pub const SkinVertex = struct {
    pos: Vec2 = .{},
    uv: Vec2 = .{},
    color: Color = .white,
    /// Up to 4 indices into the rig's `bones`, and one weight for each.
    bones: []const u32 = &.{},
    weights: []const f32 = &.{},
};

pub const Part = struct {
    name: []const u8 = "",
    vertices: []const SkinVertex = &.{},
    indices: []const u32 = &.{},
};

pub const Rig = struct {
    bones: []const Bone = &.{},
    parts: []const Part = &.{},
};

pub const Interp = enum { linear, step };

pub const RotKey = struct { t: f32, angle: f32 };
pub const VecKey = struct { t: f32, v: Vec2 };

pub const Track = struct {
    bone: []const u8,
    rotate: []const RotKey = &.{},
    rotate_interp: Interp = .linear,
    translate: []const VecKey = &.{},
    translate_interp: Interp = .linear,
    scale: []const VecKey = &.{},
    scale_interp: Interp = .linear,
};

pub const ClipDef = struct {
    name: []const u8,
    /// Seconds; 0 is the time of the last key.
    duration: f32 = 0,
    tracks: []const Track = &.{},
};

pub const ClipSet = struct {
    clips: []const ClipDef = &.{},
};

/// An affine map of the plane: x' = a x + c y + tx, y' = b x + d y + ty.
pub const Affine = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,

    pub fn apply(t: Affine, p: Vec2) Vec2 {
        return v2(t.a * p.x + t.c * p.y + t.tx, t.b * p.x + t.d * p.y + t.ty);
    }

    pub fn lerp(x: Affine, y: Affine, u: f32) Affine {
        return .{
            .a = x.a + (y.a - x.a) * u,
            .b = x.b + (y.b - x.b) * u,
            .c = x.c + (y.c - x.c) * u,
            .d = x.d + (y.d - x.d) * u,
            .tx = x.tx + (y.tx - x.tx) * u,
            .ty = x.ty + (y.ty - x.ty) * u,
        };
    }

    /// The turn of the bone, in radians, as far as the map is a rotation and a scale.
    pub fn angle(t: Affine) f32 {
        return std.math.atan2(t.b, t.a);
    }

    pub fn make(pos: Vec2, rot: f32, scale: Vec2) Affine {
        return affineOf(.{ .pos = pos, .rot = rot, .scale = scale });
    }

    pub fn mul(p: Affine, q: Affine) Affine {
        return mulAffine(p, q);
    }

    /// Null when the map flattens the plane (a scale of 0).
    pub fn inverse(t: Affine) ?Affine {
        return invertAffine(t);
    }

    fn fromRows(r: pose_mod.Rows) Affine {
        return .{ .a = r[0], .b = r[4], .c = r[1], .d = r[5], .tx = r[3], .ty = r[7] };
    }
};

pub const SkinnedVertex = struct {
    pos: Vec2,
    uv: Vec2,
    color: Color,
    bones: [max_influences]u8,
    weights: [max_influences]f32,
};

pub const PartRange = struct { name: []const u8, vertex_first: u32, vertex_count: u32, index_first: u32, index_count: u32 };

pub const CompiledRig = struct {
    path: []const u8,
    skeleton: pose_mod.Skeleton,
    names: []const []const u8,
    tips: []const Vec2,
    vertices: []const SkinnedVertex,
    /// All parts, with the indices of each moved to its vertices' place in `vertices`.
    indices: []const u32,
    parts: []const PartRange,

    pub fn boneIndex(r: *const CompiledRig, name: []const u8) ?usize {
        for (r.names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
        return null;
    }

    /// The transform of bone `i` at rest, in the entity's local space.
    pub fn rest(r: *const CompiledRig, i: usize) Affine {
        return restWorld(r, i);
    }

    /// The palette (one map per bone, rest to pose) at `seconds` of `clip`, or of the rest pose for
    /// null. The time wraps at the clip's duration. `out` holds at least one map per bone.
    pub fn paletteAt(r: *const CompiledRig, clip: ?*const CompiledClip, seconds: f32, out: []Affine) []const Affine {
        const sk = &r.skeleton;
        var arena: pose_mod.PoseArena = undefined;
        arena.reset();
        const pose = arena.pose(sk);
        if (clip) |c| c.baked.sample(pose, @mod(seconds, c.duration));
        var rows: [max_bones]pose_mod.Rows = undefined;
        sk.palette(pose, rows[0..sk.joints]);
        for (0..sk.joints) |i| out[i] = Affine.fromRows(rows[i]);
        return out[0..sk.joints];
    }
};

pub const CompiledClip = struct { name: []const u8, duration: f32, baked: clip_mod.Clip };

pub const CompiledClips = struct {
    path: []const u8,
    clips: []const CompiledClip,

    pub fn find(c: *const CompiledClips, name: []const u8) ?*const CompiledClip {
        for (c.clips) |*cl| if (std.mem.eql(u8, cl.name, name)) return cl;
        return null;
    }
};

pub const Loaded = struct {
    rig: *const CompiledRig,
    clips: ?*const CompiledClips,
};

pub const Error = error{ InvalidRig, InvalidClips, FileNotFound, OutOfMemory };

fn fail(diag: *scene.Diag, path: []const u8, err: Error, comptime fmt: []const u8, args: anytype) Error {
    var buf: [600]u8 = undefined;
    const msg = std.mem.print(&buf, fmt, args) catch "";
    diag.reset();
    diag.print("{s}: error: {s}", .{ path, msg });
    return err;
}

fn affineOf(b: Bone) Affine {
    const cs = @cos(b.rot);
    const sn = @sin(b.rot);
    return .{ .a = cs * b.scale.x, .b = sn * b.scale.x, .c = -sn * b.scale.y, .d = cs * b.scale.y, .tx = b.pos.x, .ty = b.pos.y };
}

fn mulAffine(p: Affine, q: Affine) Affine {
    return .{
        .a = p.a * q.a + p.c * q.b,
        .b = p.b * q.a + p.d * q.b,
        .c = p.a * q.c + p.c * q.d,
        .d = p.b * q.c + p.d * q.d,
        .tx = p.a * q.tx + p.c * q.ty + p.tx,
        .ty = p.b * q.tx + p.d * q.ty + p.ty,
    };
}

fn invertAffine(t: Affine) ?Affine {
    const det = t.a * t.d - t.b * t.c;
    if (!(@abs(det) > 1e-12) or !std.math.isFinite(det)) return null;
    const ia = t.d / det;
    const ib = -t.b / det;
    const ic = -t.c / det;
    const id = t.a / det;
    return .{ .a = ia, .b = ib, .c = ic, .d = id, .tx = -(ia * t.tx + ic * t.ty), .ty = -(ib * t.tx + id * t.ty) };
}

pub fn compileRig(arena: Allocator, path: []const u8, rig: *const Rig, diag: *scene.Diag) Error!*const CompiledRig {
    const n = rig.bones.len;
    if (n == 0) return fail(diag, path, error.InvalidRig, "the rig has no bones", .{});
    if (n > max_bones) return fail(diag, path, error.InvalidRig, "the rig has {d} bones, at most {d}", .{ n, max_bones });
    const parent = try arena.alloc(i16, n);
    const names = try arena.alloc([]const u8, n);
    const tips = try arena.alloc(Vec2, n);
    const world = try arena.alloc(Affine, n);
    const inv_bind = try arena.alloc(pose_mod.Rows, n);
    const rest = try arena.alloc(kernel.Group, pose_mod.groupsFor(n));
    @memset(rest, kernel.Group.identity);
    const inv_groups = try arena.alloc([12]kernel.Vec4, rest.len);
    for (inv_groups) |*g| {
        for (g, 0..) |*lane, k| lane.* = @splat(if (k == 0 or k == 5 or k == 10) 1 else 0);
    }
    for (rig.bones, 0..) |b, i| {
        if (b.name.len == 0) return fail(diag, path, error.InvalidRig, "bone {d} has no name", .{i});
        for (rig.bones[0..i]) |o| {
            if (std.mem.eql(u8, o.name, b.name)) return fail(diag, path, error.InvalidRig, "bone {d} ('{s}') repeats the name of an earlier bone", .{ i, b.name });
        }
        parent[i] = -1;
        if (b.parent.len > 0) {
            var found = false;
            for (rig.bones[0..i], 0..) |o, j| if (std.mem.eql(u8, o.name, b.parent)) {
                parent[i] = @intCast(j);
                found = true;
            };
            if (!found) return fail(diag, path, error.InvalidRig, "bone '{s}': its parent '{s}' is not an earlier bone", .{ b.name, b.parent });
        }
        if (!(std.math.isFinite(b.pos.x) and std.math.isFinite(b.pos.y) and std.math.isFinite(b.rot) and std.math.isFinite(b.scale.x) and std.math.isFinite(b.scale.y))) {
            return fail(diag, path, error.InvalidRig, "bone '{s}' has a value that is not a number", .{b.name});
        }
        names[i] = try arena.dupe(u8, b.name);
        tips[i] = b.tip;
        const local = affineOf(b);
        world[i] = if (parent[i] >= 0) mulAffine(world[@intCast(parent[i])], local) else local;
        const ib = invertAffine(world[i]) orelse return fail(diag, path, error.InvalidRig, "bone '{s}' has a scale of 0", .{b.name});
        inv_bind[i] = .{ ib.a, ib.c, 0, ib.tx, ib.b, ib.d, 0, ib.ty, 0, 0, 1, 0 };
        const g = &rest[i / 4];
        const l = i % 4;
        kernel.laneSet(&g.r[2], l, @sin(b.rot * 0.5));
        kernel.laneSet(&g.r[3], l, @cos(b.rot * 0.5));
        kernel.laneSet(&g.t[0], l, b.pos.x);
        kernel.laneSet(&g.t[1], l, b.pos.y);
        kernel.laneSet(&g.s[0], l, b.scale.x);
        kernel.laneSet(&g.s[1], l, b.scale.y);
        for (0..12) |k| kernel.laneSet(&inv_groups[i / 4][k], l, inv_bind[i][k]);
    }
    const order = try arena.alloc(u16, n);
    for (order, 0..) |*o, i| o.* = @intCast(i);

    var nverts: usize = 0;
    var nidx: usize = 0;
    for (rig.parts) |p| {
        nverts += p.vertices.len;
        nidx += p.indices.len / 3 * 3;
    }
    if (nverts > max_vertices) return fail(diag, path, error.InvalidRig, "the rig has {d} vertices, at most {d}", .{ nverts, max_vertices });
    const verts = try arena.alloc(SkinnedVertex, nverts);
    const indices = try arena.alloc(u32, nidx);
    const parts = try arena.alloc(PartRange, rig.parts.len);
    var vf: usize = 0;
    var ix: usize = 0;
    for (rig.parts, parts, 0..) |p, *out, pi| {
        if (p.indices.len % 3 != 0) return fail(diag, path, error.InvalidRig, "part '{s}' ({d}): the {d} indices are not whole triangles", .{ p.name, pi, p.indices.len });
        for (p.indices) |i| if (i >= p.vertices.len) {
            return fail(diag, path, error.InvalidRig, "part '{s}' ({d}): index {d} is outside its {d} vertices", .{ p.name, pi, i, p.vertices.len });
        };
        for (p.vertices, 0..) |v, vi| {
            const o = &verts[vf + vi];
            if (v.bones.len == 0) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d} has no bone", .{ p.name, vi });
            if (v.bones.len > max_influences) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d} has {d} bones, at most {d}", .{ p.name, vi, v.bones.len, max_influences });
            if (v.weights.len != v.bones.len) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d} has {d} bones and {d} weights", .{ p.name, vi, v.bones.len, v.weights.len });
            if (!(std.math.isFinite(v.pos.x) and std.math.isFinite(v.pos.y))) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d} has a position that is not a number", .{ p.name, vi });
            var sum: f64 = 0;
            for (v.bones, v.weights) |b, w| {
                if (b >= n) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d}: bone {d} does not exist ({d} bones)", .{ p.name, vi, b, n });
                if (!(w >= 0) or !std.math.isFinite(w)) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d}: weight {d} is negative or not a number", .{ p.name, vi, w });
                sum += w;
            }
            if (!(sum > 0)) return fail(diag, path, error.InvalidRig, "part '{s}' vertex {d}: the weights sum to 0", .{ p.name, vi });
            o.* = .{ .pos = v.pos, .uv = v.uv, .color = v.color, .bones = @splat(0), .weights = @splat(0) };
            for (v.bones, v.weights, 0..) |b, w, k| {
                o.bones[k] = @intCast(b);
                o.weights[k] = @floatCast(@as(f64, w) / sum);
            }
        }
        for (p.indices, 0..) |i, k| indices[ix + k] = @intCast(vf + i);
        out.* = .{ .name = try arena.dupe(u8, p.name), .vertex_first = @intCast(vf), .vertex_count = @intCast(p.vertices.len), .index_first = @intCast(ix), .index_count = @intCast(p.indices.len) };
        vf += p.vertices.len;
        ix += p.indices.len;
    }
    const c = try arena.create(CompiledRig);
    c.* = .{
        .path = try arena.dupe(u8, path),
        .skeleton = .{
            .joints = @intCast(n),
            .parent = parent,
            .order = order,
            .has_base = 0,
            .base = &.{},
            .inverse_bind = inv_bind,
            .inverse_bind_groups = inv_groups,
            .rest = rest,
            .root_joint = 0,
        },
        .names = names,
        .tips = tips,
        .vertices = verts,
        .indices = indices,
        .parts = parts,
    };
    return c;
}

fn keysOk(diag: *scene.Diag, path: []const u8, clip: []const u8, bone: []const u8, what: []const u8, times: anytype) Error!void {
    var prev: f32 = -1;
    for (times, 0..) |k, i| {
        if (!std.math.isFinite(k.t) or k.t < 0 or (i > 0 and !(k.t > prev))) {
            return fail(diag, path, error.InvalidClips, "clip '{s}', bone '{s}', {s}: key {d} is not later than the one before it", .{ clip, bone, what, i });
        }
        prev = k.t;
    }
}

pub fn compileClips(arena: Allocator, path: []const u8, set: *const ClipSet, rig: *const CompiledRig, diag: *scene.Diag) Error!*const CompiledClips {
    const out = try arena.alloc(CompiledClip, set.clips.len);
    for (set.clips, out, 0..) |cd, *o, ci| {
        if (cd.name.len == 0) return fail(diag, path, error.InvalidClips, "clip {d} has no name", .{ci});
        for (set.clips[0..ci]) |other| {
            if (std.mem.eql(u8, other.name, cd.name)) return fail(diag, path, error.InvalidClips, "clip {d} ('{s}') repeats the name of an earlier clip", .{ ci, cd.name });
        }
        var last: f32 = 0;
        var raw: std.ArrayList(clip_mod.RawChannel) = .empty;
        defer raw.deinit(gpa);
        for (cd.tracks, 0..) |tr, ti| {
            const joint = rig.boneIndex(tr.bone) orelse return fail(diag, path, error.InvalidClips, "clip '{s}': track {d} names the bone '{s}', which the rig does not have", .{ cd.name, ti, tr.bone });
            for (cd.tracks[0..ti]) |other| if (std.mem.eql(u8, other.bone, tr.bone)) {
                return fail(diag, path, error.InvalidClips, "clip '{s}': two tracks for the bone '{s}'", .{ cd.name, tr.bone });
            };
            try keysOk(diag, path, cd.name, tr.bone, "rotate", tr.rotate);
            try keysOk(diag, path, cd.name, tr.bone, "translate", tr.translate);
            try keysOk(diag, path, cd.name, tr.bone, "scale", tr.scale);
            if (tr.rotate.len > 0) {
                const times = try arena.alloc(f32, tr.rotate.len);
                const vals = try arena.alloc(f32, tr.rotate.len * 4);
                for (tr.rotate, 0..) |k, i| {
                    if (!std.math.isFinite(k.angle)) return fail(diag, path, error.InvalidClips, "clip '{s}', bone '{s}': a rotation is not a number", .{ cd.name, tr.bone });
                    times[i] = k.t;
                    vals[i * 4 ..][0..4].* = .{ 0, 0, @sin(k.angle * 0.5), @cos(k.angle * 0.5) };
                }
                try raw.append(gpa, .{ .joint = @intCast(joint), .path = .rotation, .interp = interpOf(tr.rotate_interp), .times = times, .values = vals });
                last = @max(last, times[times.len - 1]);
            }
            inline for (.{ .{ tr.translate, tr.translate_interp, clip_mod.Path.translation }, .{ tr.scale, tr.scale_interp, clip_mod.Path.scale } }) |ch| {
                if (ch[0].len > 0) {
                    const times = try arena.alloc(f32, ch[0].len);
                    const vals = try arena.alloc(f32, ch[0].len * 3);
                    for (ch[0], 0..) |k, i| {
                        if (!(std.math.isFinite(k.v.x) and std.math.isFinite(k.v.y))) return fail(diag, path, error.InvalidClips, "clip '{s}', bone '{s}': a value is not a number", .{ cd.name, tr.bone });
                        times[i] = k.t;
                        vals[i * 3 ..][0..3].* = .{ k.v.x, k.v.y, if (ch[2] == .scale) 1 else 0 };
                    }
                    try raw.append(gpa, .{ .joint = @intCast(joint), .path = ch[2], .interp = interpOf(ch[1]), .times = times, .values = vals });
                    last = @max(last, times[times.len - 1]);
                }
            }
        }
        const duration = if (cd.duration > 0) cd.duration else last;
        if (!(duration > 0) or !std.math.isFinite(duration)) return fail(diag, path, error.InvalidClips, "clip '{s}' has no duration: give .duration or keys after time 0", .{cd.name});
        if (last > duration) return fail(diag, path, error.InvalidClips, "clip '{s}': a key at {d} is after the clip's duration {d}", .{ cd.name, last, duration });
        const baked = try clip_mod.bake(.{ .alloc = arena, .rest = rig.skeleton.rest, .joints = rig.skeleton.joints, .duration = duration, .raw = raw.items, .tol = .{} });
        o.* = .{ .name = try arena.dupe(u8, cd.name), .duration = duration, .baked = baked };
    }
    const c = try arena.create(CompiledClips);
    c.* = .{ .path = try arena.dupe(u8, path), .clips = out };
    return c;
}

fn interpOf(i: Interp) clip_mod.Interp {
    return switch (i) {
        .linear => .linear,
        .step => .step,
    };
}

fn writeNum(w: *std.Io.Writer, v: f32) std.Io.Writer.Error!void {
    if (std.math.isNan(v)) return w.writeAll("nan");
    if (std.math.isInf(v)) return w.writeAll(if (v < 0) "-inf" else "inf");
    if (v == 0 and std.math.signbit(v)) return w.writeAll("-0.0");
    try w.print("{d}", .{v});
}

fn writePair(w: *std.Io.Writer, v: Vec2) std.Io.Writer.Error!void {
    try w.writeAll(".{ ");
    try writeNum(w, v.x);
    try w.writeAll(", ");
    try writeNum(w, v.y);
    try w.writeAll(" }");
}

fn noEntity(_: *anyopaque, _: Entity) error{UnsavedReference}!?u32 {
    return null;
}

/// Writes the text of a `.skel2d` file as the editor saves it: one bone and one vertex per line, a
/// part's indices on one line, and no bone field that has its default value. A file in this form
/// reads back to the same rig and writes to the same bytes.
pub fn writeRig(w: *std.Io.Writer, rig: *const Rig) std.Io.Writer.Error!void {
    try w.writeAll(".{\n    .version = 1,\n");
    if (rig.bones.len == 0) try w.writeAll("    .bones = .{},\n") else {
        try w.writeAll("    .bones = .{\n");
        for (rig.bones) |b| {
            try w.print("        .{{ .name = \"{f}\"", .{std.zig.fmtString(b.name)});
            if (b.parent.len > 0) try w.print(", .parent = \"{f}\"", .{std.zig.fmtString(b.parent)});
            if (b.pos.x != 0 or b.pos.y != 0) {
                try w.writeAll(", .pos = ");
                try writePair(w, b.pos);
            }
            if (b.rot != 0) {
                try w.writeAll(", .rot = ");
                try writeNum(w, b.rot);
            }
            if (b.scale.x != 1 or b.scale.y != 1) {
                try w.writeAll(", .scale = ");
                try writePair(w, b.scale);
            }
            if (b.tip.x != 0 or b.tip.y != 0) {
                try w.writeAll(", .tip = ");
                try writePair(w, b.tip);
            }
            try w.writeAll(" },\n");
        }
        try w.writeAll("    },\n");
    }
    if (rig.parts.len > 0) {
        try w.writeAll("    .parts = .{\n");
        for (rig.parts) |p| {
            try w.print("        .{{ .name = \"{f}\",\n", .{std.zig.fmtString(p.name)});
            try w.writeAll("            .indices = .{");
            for (p.indices, 0..) |ix, i| try w.print("{s}{d}", .{ if (i == 0) " " else ", ", ix });
            try w.writeAll(if (p.indices.len > 0) " },\n" else "},\n");
            try w.writeAll("            .vertices = .{\n");
            for (p.vertices) |v| {
                try w.writeAll("                .{ .pos = ");
                try writePair(w, v.pos);
                try w.writeAll(", .uv = ");
                try writePair(w, v.uv);
                if (!std.meta.eql(v.color, Color.white)) {
                    var dummy: u8 = 0;
                    try w.writeAll(", .color = ");
                    reflect.writeValue(Color, w, .{ .ctx = &dummy, .idOf = noEntity }, &v.color) catch return error.WriteFailed;
                }
                try w.writeAll(", .bones = .{");
                for (v.bones, 0..) |b, i| try w.print("{s}{d}", .{ if (i == 0) " " else ", ", b });
                try w.writeAll(if (v.bones.len > 0) " }, .weights = .{" else "}, .weights = .{");
                for (v.weights, 0..) |x, i| {
                    try w.writeAll(if (i == 0) " " else ", ");
                    try writeNum(w, x);
                }
                try w.writeAll(if (v.weights.len > 0) " } },\n" else "} },\n");
            }
            try w.writeAll("            },\n        },\n");
        }
        try w.writeAll("    },\n");
    }
    try w.writeAll("}\n");
}

fn rigText(ctx: ?*anyopaque, path: []const u8, w: *std.Io.Writer) scene.data.Error!void {
    const store: *scene.Store(Rig) = @ptrCast(@alignCast(ctx.?));
    const r = store.find(path) orelse return error.FileNotFound;
    writeRig(w, r) catch return error.WriteFailed;
}

fn writeKeys(w: *std.Io.Writer, comptime field: []const u8, keys: anytype, interp: Interp) std.Io.Writer.Error!void {
    if (keys.len > 0) {
        try w.writeAll(", ." ++ field ++ " = .{");
        for (keys, 0..) |k, i| {
            try w.writeAll(if (i == 0) " .{ .t = " else ", .{ .t = ");
            try writeNum(w, k.t);
            if (@TypeOf(k) == RotKey) {
                try w.writeAll(", .angle = ");
                try writeNum(w, k.angle);
            } else {
                try w.writeAll(", .v = ");
                try writePair(w, k.v);
            }
            try w.writeAll(" }");
        }
        try w.writeAll(" }");
    }
    if (interp != .linear) try w.print(", ." ++ field ++ "_interp = .{s}", .{@tagName(interp)});
}

/// Writes the text of a `.clips2d` file as the editor saves it: one track per line, and no field
/// that has its default value. A file in this form reads back to the same clips and writes to the
/// same bytes.
pub fn writeClips(w: *std.Io.Writer, set: *const ClipSet) std.Io.Writer.Error!void {
    try w.writeAll(".{\n    .version = 1,\n");
    if (set.clips.len > 0) {
        try w.writeAll("    .clips = .{\n");
        for (set.clips) |cl| {
            try w.print("        .{{ .name = \"{f}\"", .{std.zig.fmtString(cl.name)});
            if (cl.duration != 0) {
                try w.writeAll(", .duration = ");
                try writeNum(w, cl.duration);
            }
            if (cl.tracks.len == 0) {
                try w.writeAll(" },\n");
                continue;
            }
            try w.writeAll(", .tracks = .{\n");
            for (cl.tracks) |tr| {
                try w.print("            .{{ .bone = \"{f}\"", .{std.zig.fmtString(tr.bone)});
                try writeKeys(w, "rotate", tr.rotate, tr.rotate_interp);
                try writeKeys(w, "translate", tr.translate, tr.translate_interp);
                try writeKeys(w, "scale", tr.scale, tr.scale_interp);
                try w.writeAll(" },\n");
            }
            try w.writeAll("        } },\n");
        }
        try w.writeAll("    },\n");
    }
    try w.writeAll("}\n");
}

fn clipsText(ctx: ?*anyopaque, path: []const u8, w: *std.Io.Writer) scene.data.Error!void {
    const store: *scene.Store(ClipSet) = @ptrCast(@alignCast(ctx.?));
    const set = store.find(path) orelse return error.FileNotFound;
    writeClips(w, set) catch return error.WriteFailed;
}

pub const Assets = struct {
    rig_store: scene.Store(Rig),
    clip_store: scene.Store(ClipSet),
    arena: std.heap.ArenaAllocator,
    failed: std.StringHashMapUnmanaged(Failure) = .empty,
    rigs: std.StringHashMapUnmanaged(*const CompiledRig) = .empty,
    clip_sets: std.StringHashMapUnmanaged(*const CompiledClips) = .empty,
    loaded: std.ArrayList(*const Loaded) = .empty,
    bindings: std.ArrayList(BindEntry) = .empty,
    root: scene.data.Root = .source,
    /// The message of the last error of `load`.
    diag: scene.Diag = .{},

    const Failure = struct { err: Error, message: []const u8 };
    const BindEntry = struct { compiled: *const graph.Compiled, loaded: *const Loaded, binding: *graph.Binding };

    fn init(cfg: Config) Assets {
        return .{ .rig_store = scene.Store(Rig).init(gpa, cfg.source), .clip_store = scene.Store(ClipSet).init(gpa, cfg.source), .arena = .init(gpa), .root = cfg.root };
    }

    pub fn deinit(a: *Assets) void {
        a.rig_store.deinit();
        a.clip_store.deinit();
        a.failed.deinit(gpa);
        a.rigs.deinit(gpa);
        a.clip_sets.deinit(gpa);
        a.loaded.deinit(gpa);
        for (a.bindings.items) |b| b.binding.deinit(gpa);
        a.bindings.deinit(gpa);
        a.arena.deinit();
    }

    /// Forgets the files that failed to load: the next `load` reads them again and logs again if
    /// they still fail. Call it when files may have changed.
    pub fn forgetFailures(a: *Assets) void {
        a.failed.clearRetainingCapacity();
    }

    pub fn message(a: *const Assets) []const u8 {
        return a.diag.message();
    }

    /// Loads and keeps a rig, and the clips baked for it when `clips_path` is not empty. The same
    /// pointer comes back for the same two paths. A file that is missing, does not parse or does not
    /// hold together is an error, with the message in `message()`, which is also logged once. A
    /// failure is remembered until `forgetFailures`.
    pub fn load(a: *Assets, rig_path: []const u8, clips_path: []const u8) Error!*const Loaded {
        for (a.loaded.items) |l| {
            const same_clips = if (l.clips) |c| std.mem.eql(u8, c.path, clips_path) else clips_path.len == 0;
            if (std.mem.eql(u8, l.rig.path, rig_path) and same_clips) return l;
        }
        var key_buf: [2048]u8 = undefined;
        const key = std.mem.print(&key_buf, "{s}\x00{s}", .{ rig_path, clips_path }) catch rig_path;
        if (a.failed.get(key)) |f| {
            a.diag.reset();
            a.diag.print("{s}", .{f.message});
            return f.err;
        }
        return a.loadFiles(rig_path, clips_path) catch |err| {
            if (err == error.OutOfMemory) {
                log.err("skel2d: {s}: {s}\n", .{ rig_path, @errorName(err) });
                return err;
            }
            const keep = a.arena.allocator();
            const text = keep.dupe(u8, if (a.diag.len > 0) a.diag.message() else @errorName(err)) catch @panic("oom");
            log.err("{s}\n", .{text});
            a.failed.put(gpa, keep.dupe(u8, key) catch @panic("oom"), .{ .err = err, .message = text }) catch @panic("oom");
            return err;
        };
    }

    fn loadFiles(a: *Assets, rig_path: []const u8, clips_path: []const u8) Error!*const Loaded {
        a.diag.reset();
        const ar = a.arena.allocator();
        const rig = a.rigs.get(rig_path) orelse blk: {
            const r = a.rig_store.get(rig_path, &a.diag) catch |err| return switch (err) {
                error.FileNotFound => error.FileNotFound,
                error.OutOfMemory => error.OutOfMemory,
                else => error.InvalidRig,
            };
            const c = try compileRig(ar, rig_path, r, &a.diag);
            try a.rigs.put(gpa, c.path, c);
            break :blk c;
        };
        var clips: ?*const CompiledClips = null;
        if (clips_path.len > 0) {
            const set = a.clip_store.get(clips_path, &a.diag) catch |err| return switch (err) {
                error.FileNotFound => error.FileNotFound,
                error.OutOfMemory => error.OutOfMemory,
                else => error.InvalidClips,
            };
            clips = try compileClips(ar, clips_path, set, rig, &a.diag);
        }
        const l = try ar.create(Loaded);
        l.* = .{ .rig = rig, .clips = clips };
        try a.loaded.append(gpa, l);
        return l;
    }

    fn bindingFor(a: *Assets, c: *const graph.Compiled, l: *const Loaded, sources: []const graph.NamedSource) ?*const graph.Binding {
        for (a.bindings.items) |b| if (b.compiled == c and b.loaded == l) return b.binding;
        const set = l.clips orelse return null;
        const rc = gpa.alloc(graph.RigClip, set.clips.len) catch return null;
        defer gpa.free(rc);
        for (set.clips, rc) |*cl, *o| o.* = .{ .name = cl.name, .duration = cl.duration, .baked = &cl.baked };
        const b = graph.Binding.create(gpa, c, .{ .skeleton = &l.rig.skeleton, .clips = rc, .joint_names = l.rig.names }, sources) catch return null;
        if (b.missing.len > 0) log.err("skel2d: graph {s}: the rig {s} has no '{s}'\n", .{ c.path, l.rig.path, b.missing });
        a.bindings.append(gpa, .{ .compiled = c, .loaded = l, .binding = b }) catch {
            b.deinit(gpa);
            return null;
        };
        return b;
    }

    pub fn dataSets(a: *Assets) [2]scene.DataSet {
        var rigs = a.rig_store.dataSet("skel2d", data_files.skel2d);
        rigs.edit = false;
        rigs.textFn = rigText;
        rigs.root = a.root;
        var clips = a.clip_store.dataSet("clips2d", data_files.clips2d);
        clips.edit = false;
        clips.textFn = clipsText;
        clips.root = a.root;
        return .{ rigs, clips };
    }
};

pub const Config = struct {
    /// Where `.skel2d` and `.clips2d` files come from; the same source as `anim.install`.
    source: scene.Source = scene.Source.none,
    /// Where the files of `source` are on disk, for the editor, which lists them there and saves a rig
    /// there: below the game's source folder, or below the asset folder.
    root: scene.data.Root = .source,
};

fn listClips(req: *const scene.pick.Request, out: scene.ChoiceSink) scene.pick.Answer {
    const a = req.pick.clip;
    const as = req.world.resource(Assets) orelse return .unknown;
    if (a.from.len != 2 or req.text(a.from[0]).len == 0) return .unknown;
    const l = as.load(req.text(a.from[0]), req.text(a.from[1])) catch return .unknown;
    const set = l.clips orelse return .listed;
    for (set.clips) |cl| out.name(cl.name);
    return .listed;
}

/// Adds the `Assets` resource, the step system and the render hook that draws the skeletons (with the
/// lights of the world, see `lights2d.install`). The step runs in the set `.skeleton`, after `.anim`. A world that
/// steps skeletons needs `anim.install` before its first update. Graph events of the tick are in the queue of `anim.Event`s after
/// this system, as for 3D graphs. Calling it again does nothing.
pub fn install(w: *ecs.World, cfg: Config) void {
    if (!w.firstInstall(@This())) return;
    scene.pick.Table.of(w).register(.clip, "skel2d", listClips);
    w.insertResource(Assets.init(cfg));
    w.configureSet(.update, .skeleton, .{ .after = &.{.anim} });
    w.addSystemWith(.update, .{ .set = .skeleton, .name = "skel2d", .timed = true }, stepSystem);
    lights2d.install(w);
    w.addRenderHook(.draw, drawHook);
}

fn pushGraphEvent(events: *ecs.Events(anim.Event), ent: Entity, f: graph.Fired) void {
    events.send(.{ .kind = .graph_event, .entity = ent, .target = ent, .name = f.name, .tag = f.clip_node });
}

const Rt = struct {
    loaded: ?*const Loaded = null,
    rig_ptr: usize = 0,
    clips_ptr: usize = 0,
    failed_ptr: usize = 0,
    cur: [max_bones]Affine = @splat(.{}),
    prev: [max_bones]Affine = @splat(.{}),
    has_cur: bool = false,
    has_prev: bool = false,
    ticks: u32 = 0,
};

/// A skinned mesh in a scene: the parts of a rig, animated by its clips or by the `AnimGraph` on the
/// same entity, drawn with its `art`. Needs `Transform2D`; a `PrevTransform2D` next
/// to it makes the entity move smoothly between ticks.
pub const Skeleton2D = struct {
    pub const scene_group = "Animation";
    pub const scene_needs = .{ .install = @import("skel2d.zig"), .call = "skel2d.install" };
    pub const scene_dims = .@"2d";
    pub const scene_skip = .{"rt"};
    pub const scene_hints = .{
        .rig = .{ .asset = .data, .ext = data_files.skel2d },
        .clips = .{ .asset = .data, .ext = data_files.clips2d },
        .art = .{ .asset = .texture },
        .normal_art = .{ .asset = .texture },
        .specular_art = .{ .asset = .texture },
        .layer = .{ .pick = .layer },
        .normal_layer = .{ .pick = .layer },
        .specular_layer = .{ .pick = .layer },
        .clip = .{ .pick = .{ .clip = .{ .set = "skel2d", .from = .{ "rig", "clips" } } }, .reported = true },
        .light_layers = .{ .bits = lights2d.light_bits },
    };

    pub fn sceneNotes(s: *const Skeleton2D, w: *ecs.World, e: Entity, out: *scene.Notes) void {
        _ = e;
        const as = w.resource(Assets) orelse {
            out.problem("skel2d.install was not called", .{});
            return;
        };
        if (s.rig.len == 0) return;
        const l = as.load(s.rig, s.clips) catch {
            out.problem("{s}", .{as.message()});
            return;
        };
        out.info("{d} bones, {d} parts, {d} vertices", .{ l.rig.names.len, l.rig.parts.len, l.rig.vertices.len });
        const set = l.clips orelse return;
        for (set.clips) |*cl| {
            const mark: []const u8 = if (std.mem.eql(u8, cl.name, s.clip)) "> " else "  ";
            out.info("{s}{s}: {d:.2} s", .{ mark, cl.name, cl.duration });
        }
        if (s.clip.len > 0 and set.find(s.clip) == null) out.problem("no clip '{s}' in these clips", .{s.clip});
    }

    /// The path of the `.skel2d` rig file: the bones and the parts. Empty draws nothing.
    rig: []const u8 = "",
    /// The path of the `.clips2d` file that holds the clips. Empty leaves the rig in its rest pose.
    clips: []const u8 = "",
    /// The path of the texture every part's UVs address. Empty draws the parts untextured.
    art: []const u8 = "",
    /// The normal map for soft lights (`lights2d`), drawn with the same UVs as `art`.
    normal_art: []const u8 = "",
    /// The specular map: its rgb times `specular_color` is the colour of the highlight, `specular_shininess`
    /// (1 to 255) the exponent. Empty is no highlight.
    specular_art: []const u8 = "",
    /// Multiplies the rgb of `specular_art` to give the colour of the highlight.
    specular_color: Color = .white,
    /// The exponent of the highlight, 1 to 255. Higher is a smaller, sharper highlight.
    specular_shininess: f32 = 32,
    /// Multiplies the colour of every vertex.
    modulate: Color = .white,
    /// Draw order in the canvas: a higher z draws on top, and equal z keeps the order of the draws.
    z: i32 = 0,
    /// The render graph layer the skeleton draws into. A name the graph lacks logs a warning and draws nothing.
    layer: []const u8 = "world",
    /// The layer whose canvas draws the normal map. A name the graph lacks draws no normal or specular map.
    normal_layer: []const u8 = "normals",
    /// The layer whose canvas draws the specular map, for a graph whose lights pass has a `specular` target.
    specular_layer: []const u8 = "speculars",
    /// How UVs outside 0 to 1 read `art`: `clamp`, `repeat_xy`, `repeat_x`, `repeat_y`, or `clamp_nearest`
    /// that clamps and reads the nearest texel.
    wrap: gfx.Wrap = .clamp,
    /// Off, the skeleton is not drawn. It still animates.
    visible: bool = true,
    /// Lights touch it. Off, a skeleton that draws a `normal_art` or `specular_art` is still lit when `art` is
    /// set and the graph has the `normal_layer`.
    lit: bool = true,
    /// Bits 0 to 7 that a light's `light_mask` is tested against; 0 is every light.
    light_layers: u8 = 0,
    /// The clip played when no `AnimGraph` is on the entity. Empty is the rest pose.
    clip: []const u8 = "",
    /// `time` advances while this is on. Off, `clip` holds its pose at `time`.
    playing: bool = true,
    /// `clip` starts over after its end. Off, it stops on its last pose and sets `playing` to false.
    loop: bool = true,
    /// 1 is real time. Below 0 counts as 0.
    speed: f32 = 1,
    /// Seconds into `clip`. With `loop` it wraps at the clip's duration.
    time: f64 = 0,
    rt: Rt = .{},

    /// Plays `name` from its start. Nothing changes when it is the clip that is playing. The string
    /// must outlive the component (a literal, or one from a scene).
    pub fn play(s: *Skeleton2D, name: []const u8) void {
        if (s.playing and std.mem.eql(u8, s.clip, name)) return;
        s.clip = name;
        s.time = 0;
        s.playing = true;
    }

    /// The palette (one map per bone, rest to current pose) of the last tick, or null before the first.
    pub fn palette(s: *const Skeleton2D) ?[]const Affine {
        const l = s.rt.loaded orelse return null;
        if (!s.rt.has_cur) return null;
        return s.rt.cur[0..l.rig.names.len];
    }

    /// The bone's transform at the last tick, in the entity's local space; at rest, where the file puts the bone.
    pub fn boneLocal(s: *const Skeleton2D, name: []const u8) ?Affine {
        const l = s.rt.loaded orelse return null;
        const i = l.rig.boneIndex(name) orelse return null;
        const pal = if (s.rt.has_cur) s.rt.cur[i] else Affine{};
        return mulAffine(pal, restWorld(l.rig, i));
    }
};

comptime {
    reflect.validate(Skeleton2D, "Skeleton2D");
}

fn restWorld(r: *const CompiledRig, i: usize) Affine {
    const ib = r.skeleton.inverse_bind[i];
    const inv: Affine = .{ .a = ib[0], .b = ib[4], .c = ib[1], .d = ib[5], .tx = ib[3], .ty = ib[7] };
    return invertAffine(inv) orelse .{};
}

fn stepSystem(w: *ecs.World) void {
    const as = w.resource(Assets) orelse return;
    if (w.resource(anim.Anim) == null) @panic("skel2d: the world has no anim.install; skeleton animation graphs need it");
    resolve(w, as);
    w.query(.{ *Skeleton2D, ?*graph.AnimGraph }).parEachCtxMin(w.time().dt, updateOne, 4);
    if (w.resource(ecs.Events(anim.Event))) |events| graph.collectEvents(w, events, pushGraphEvent);
}

fn resolve(w: *ecs.World, as: *Assets) void {
    const an = w.resource(anim.Anim);
    var it = w.query(.{ *Skeleton2D, ?*graph.AnimGraph }).chunks();
    while (it.next()) |ch| {
        const graphs = ch.slice(graph.AnimGraph);
        for (ch.slice(Skeleton2D), 0..) |*s, i| {
            resolveSkeleton(as, s);
            if (i < graphs.len) if (an) |a| resolveGraph(a, as, s, &graphs[i]);
        }
    }
}

fn resolveSkeleton(as: *Assets, s: *Skeleton2D) void {
    const rt = &s.rt;
    if (s.rig.len == 0) {
        rt.loaded = null;
        return;
    }
    if (rt.loaded != null and rt.rig_ptr == @intFromPtr(s.rig.ptr) and rt.clips_ptr == @intFromPtr(s.clips.ptr) and std.mem.eql(u8, rt.loaded.?.rig.path, s.rig)) return;
    if (rt.failed_ptr == @intFromPtr(s.rig.ptr) + s.clips.len) return;
    const l = as.load(s.rig, s.clips) catch {
        rt.failed_ptr = @intFromPtr(s.rig.ptr) + s.clips.len;
        rt.loaded = null;
        return;
    };
    rt.loaded = l;
    rt.rig_ptr = @intFromPtr(s.rig.ptr);
    rt.clips_ptr = @intFromPtr(s.clips.ptr);
    rt.has_cur = false;
    rt.has_prev = false;
}

fn resolveGraph(an: *anim.Anim, as: *Assets, s: *const Skeleton2D, g: *graph.AnimGraph) void {
    g.rt.binding = null;
    const l = s.rt.loaded orelse return;
    if (g.asset.len == 0) return;
    if (g.rt.compiled == null or !std.mem.eql(u8, g.rt.compiled.?.path, g.asset)) {
        if (g.rt.failed_ptr == @intFromPtr(g.asset.ptr)) return;
        const c = an.loadGraph(g.asset) catch {
            g.rt.failed_ptr = @intFromPtr(g.asset.ptr);
            return;
        };
        g.rt.compiled = c;
        g.rt.bound = false;
    }
    if (!g.rt.bound) {
        graph.bindTo(g, g.rt.compiled.?);
        g.rt.bound = true;
    }
    g.rt.binding = as.bindingFor(g.rt.compiled.?, l, an.pose_sources.items);
}

fn updateOne(dt: f32, s: *Skeleton2D, g: ?*graph.AnimGraph) void {
    const l = s.rt.loaded orelse return;
    const sk = &l.rig.skeleton;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    var pose: pose_mod.Pose = undefined;
    if (g != null and g.?.rt.binding != null and g.?.rt.compiled != null) {
        const gr = g.?;
        (gr).step(gr.rt.compiled.?, gr.rt.binding.?, dt);
        pose = (gr).evaluatePose(.{ .c = gr.rt.compiled.?, .b = gr.rt.binding.?, .sk = sk, .dt = dt, .arena = &arena });
    } else {
        pose = arena.pose(sk);
        const cl = if (l.clips) |set| set.find(s.clip) else null;
        if (cl) |c| {
            if (s.playing) {
                s.time += @as(f64, dt) * @max(s.speed, 0);
                if (!s.loop and s.time >= c.duration) {
                    s.time = c.duration;
                    s.playing = false;
                }
            }
            const t: f64 = if (s.loop) @mod(s.time, c.duration) else @min(s.time, c.duration);
            c.baked.sample(pose, @floatCast(t));
        }
    }
    var rows: [max_bones]pose_mod.Rows = undefined;
    sk.palette(pose, rows[0..sk.joints]);
    const rt = &s.rt;
    if (rt.has_cur) {
        rt.prev = rt.cur;
        rt.has_prev = true;
    }
    for (0..sk.joints) |i| rt.cur[i] = Affine.fromRows(rows[i]);
    rt.has_cur = true;
    rt.ticks +%= 1;
}

pub const Deformed = struct {
    vertices: []Vertex,
    turn: [][4]f32,
    indices: []const u32,

    pub fn deinit(d: *Deformed, a: Allocator) void {
        a.free(d.vertices);
        a.free(d.turn);
    }
};

fn normalTurn(t: Affine) [4]f32 {
    const det = t.a * t.d - t.b * t.c;
    if (!(@abs(det) > 1e-12)) return .{ 1, 0, 0, 1 };
    const k = @sqrt(@abs(det)) / det;
    return .{ t.d * k, -t.b * k, -t.c * k, t.a * k };
}

pub fn skin(r: *const CompiledRig, pal: []const Affine, verts: []Vertex, turn: [][4]f32) void {
    var nm: [max_bones][4]f32 = undefined;
    for (pal, 0..) |t, i| nm[i] = normalTurn(t);
    for (r.vertices, verts, turn) |sv, *ov, *ot| {
        var p = Vec2{};
        var n = [4]f32{ 0, 0, 0, 0 };
        for (0..max_influences) |k| {
            const w = sv.weights[k];
            if (w == 0) continue;
            const b = sv.bones[k];
            const q = pal[b].apply(sv.pos);
            p.x += q.x * w;
            p.y += q.y * w;
            for (0..4) |c| n[c] += nm[b][c] * w;
        }
        ov.* = .{ .pos = p, .uv = sv.uv, .color = sv.color };
        ot.* = n;
    }
}

fn startingPalette(s: *const Skeleton2D, g: ?*const graph.AnimGraph, out: []Affine) void {
    const l = s.rt.loaded.?;
    const sk = &l.rig.skeleton;
    var arena: pose_mod.PoseArena = undefined;
    arena.reset();
    var pose = arena.pose(sk);
    var done = false;
    if (g) |gr| if (gr.rt.binding != null and gr.rt.compiled != null) {
        var copy = gr.*;
        copy.step(gr.rt.compiled.?, gr.rt.binding.?, 0);
        pose = copy.evaluatePose(.{ .c = gr.rt.compiled.?, .b = gr.rt.binding.?, .sk = sk, .dt = 0, .arena = &arena });
        done = true;
    };
    if (!done) {
        const found = if (l.clips) |set| set.find(s.clip) else null;
        if (found) |c| {
            const t: f64 = if (s.loop) @mod(s.time, c.duration) else @min(s.time, c.duration);
            c.baked.sample(pose, @floatCast(t));
        }
    }
    var rows: [max_bones]pose_mod.Rows = undefined;
    sk.palette(pose, rows[0..sk.joints]);
    for (0..sk.joints) |i| out[i] = Affine.fromRows(rows[i]);
}

fn paletteAt(w: *ecs.World, s: *Skeleton2D, g: ?*graph.AnimGraph, alpha: f32, out: []Affine) []const Affine {
    const n = s.rt.loaded.?.rig.names.len;
    if (!s.rt.has_cur) {
        if (g) |gr| if (w.resource(anim.Anim)) |an| if (w.resource(Assets)) |as| resolveGraph(an, as, s, gr);
        startingPalette(s, g, out);
    } else if (!s.rt.has_prev) {
        @memcpy(out[0..n], s.rt.cur[0..n]);
    } else {
        for (out[0..n], s.rt.prev[0..n], s.rt.cur[0..n]) |*o, p, c| o.* = Affine.lerp(p, c, alpha);
    }
    return out[0..n];
}

/// The deformed mesh of entity `e` as `draw` would skin it at render alpha `alpha` (the last tick for
/// 1), or null when the entity has no loaded rig. Free it with `deinit`.
pub fn deform(a: Allocator, w: *ecs.World, e: Entity, alpha: f32) Allocator.Error!?Deformed {
    const s = w.get(Skeleton2D, e) orelse return null;
    if (s.rt.loaded == null) if (w.resource(Assets)) |as| resolveSkeleton(as, s);
    const l = s.rt.loaded orelse return null;
    var buf: [max_bones]Affine = undefined;
    const pal = paletteAt(w, s, w.get(graph.AnimGraph, e), alpha, &buf);
    const verts = try a.alloc(Vertex, l.rig.vertices.len);
    errdefer a.free(verts);
    const turn = try a.alloc([4]f32, l.rig.vertices.len);
    skin(l.rig, pal, verts, turn);
    return .{ .vertices = verts, .turn = turn, .indices = l.rig.indices };
}

/// A hash of the skinned vertices of every `Skeleton2D` in the world at the last tick, in entity
/// order: equal for two runs that animate the same, on one machine and binary.
pub fn vertexHash(w: *ecs.World) u64 {
    var h = std.hash.Wyhash.init(0);
    var items: std.ArrayList(Entity) = .empty;
    defer items.deinit(gpa);
    var it = w.query(.{*Skeleton2D}).chunks();
    while (it.next()) |ch| for (ch.entities()) |e| items.append(gpa, e) catch @panic("oom");
    std.mem.sort(Entity, items.items, {}, struct {
        fn less(_: void, x: Entity, y: Entity) bool {
            return x.toBits() < y.toBits();
        }
    }.less);
    for (items.items) |e| {
        var d = (deform(gpa, w, e, 1) catch continue) orelse continue;
        defer d.deinit(gpa);
        h.update(std.mem.sliceAsBytes(d.vertices));
        h.update(std.mem.sliceAsBytes(d.turn));
    }
    return h.final();
}

const Scratch = struct {
    verts: std.ArrayList(Vertex) = .empty,
    turn: std.ArrayList([4]f32) = .empty,

    fn of(w: *ecs.World) *Scratch {
        if (w.resource(Scratch)) |s| return s;
        w.insertResource(Scratch{});
        return w.resource(Scratch).?;
    }

    pub fn deinit(self: *Scratch) void {
        self.verts.deinit(gpa);
        self.turn.deinit(gpa);
    }
};

fn drawHook(w: *ecs.World, alpha: f32) void {
    const gx = gfx.Gfx.of(w) orelse return;
    const loaded = RunAssets.of(w) orelse return;
    const scratch = Scratch.of(w);
    const G = transform.GlobalTransform2D;
    const P = transform.PrevTransform2D;
    const as = w.resource(Assets);
    var it = w.query(.{ G, ?P, *Skeleton2D, ?*graph.AnimGraph }).chunks();
    while (it.next()) |ch| {
        const prevs = ch.slice(P);
        const graphs = ch.slice(graph.AnimGraph);
        for (ch.slice(G), ch.slice(Skeleton2D), 0..) |g, *s, i| {
            if (s.rt.loaded == null) if (as) |a| resolveSkeleton(a, s);
            const l = s.rt.loaded orelse continue;
            if (!s.visible or l.rig.indices.len < 3) continue;
            const t = if (prevs.len > 0) G.interpolate(prevs[i], g, alpha) else g.local();
            var buf: [max_bones]Affine = undefined;
            const pal = paletteAt(w, s, if (i < graphs.len) &graphs[i] else null, alpha, &buf);
            const nv = l.rig.vertices.len;
            scratch.verts.resize(gpa, nv) catch return;
            scratch.turn.resize(gpa, nv) catch return;
            skin(l.rig, pal, scratch.verts.items, scratch.turn.items);
            drawOne(.{ .assets = loaded, .verts = scratch.verts.items, .turns = scratch.turn.items, .cv = gx.layer(s.layer), .normals = gx.tryLayer(s.normal_layer, 0), .speculars = gx.tryLayer(s.specular_layer, 0), .s = s, .r = l.rig, .t = t });
        }
    }
}

fn drawOne(o: struct { assets: *RunAssets, verts: []const Vertex, turns: []const [4]f32, cv: *gfx.Canvas, normals: ?*gfx.Canvas, speculars: ?*gfx.Canvas, s: *const Skeleton2D, r: *const CompiledRig, t: transform.Transform2D }) void {
    const was_xf = o.cv.xf;
    const was_z = o.cv.z;
    const was_mod = o.cv.modulate;
    const was_lit = o.cv.lit;
    const was_mask = o.cv.light_layers;
    o.cv.xf = was_xf.mul(gfx.Xform.make(o.t.pos, o.t.rot, o.t.scale));
    o.cv.z = o.s.z;
    o.cv.modulate = was_mod.mul(o.s.modulate);
    const tex: ?*const gfx.Texture = if (o.s.art.len > 0) o.assets.texture(o.s.art) else null;
    const has_maps = o.s.normal_art.len > 0 or o.s.specular_art.len > 0;
    const lit_maps = o.normals != null and tex != null and (o.s.lit or has_maps);
    o.cv.lit = o.s.lit or (lit_maps and has_maps);
    o.cv.light_layers = o.s.light_layers;
    o.cv.mesh(tex, o.s.wrap, o.verts, o.r.indices);
    if (lit_maps) {
        const maps: lights2d.CanvasTexture = .{
            .diffuse = tex.?,
            .normal = if (o.s.normal_art.len > 0) o.assets.texture(o.s.normal_art) else null,
            .specular = if (o.s.specular_art.len > 0) o.assets.texture(o.s.specular_art) else null,
            .specular_color = o.s.specular_color,
            .specular_shininess = o.s.specular_shininess,
        };
        lights2d.drawMaps(.{ .world = o.cv, .normals = o.normals, .speculars = o.speculars, .tex = maps, .wrap = o.s.wrap, .verts = o.verts, .turns = o.turns, .indices = o.r.indices });
    }
    o.cv.xf = was_xf;
    o.cv.z = was_z;
    o.cv.modulate = was_mod;
    o.cv.lit = was_lit;
    o.cv.light_layers = was_mask;
}
