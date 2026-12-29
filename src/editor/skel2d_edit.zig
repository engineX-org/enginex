//! The edits the Skeleton 2D panel makes to a `.skel2d` file. Each function is one undo step of the
//! document (`Doc.undo`) and changes the editor's copy of the file (`Doc.rigs`), never the copy a
//! running game loaded. `Doc.saveData` writes the file as `skel2d.writeRig` formats it.
//!
//!     try skel2d_edit.createFile(&doc, "rig/arm.skel2d");
//!     const e = try skel2d_edit.Edit.open(&doc, "rig/arm.skel2d");
//!     const lower = try e.addBone("lower", 0, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 0 });
//!     const part = try e.addPart("arm", m.Rect.r(0, -2, 20, 4), 4, 1);
//!     try e.autoWeight(part, null);
//!
//! Bones, parts and vertices are named by their index in the file. Points are in the local space of
//! the entity, in the rest pose. The weights of a vertex an edit touches are written normalised.
//!
//! Clip tracks and graph masks name bones. `renameBone` renames the bone in the `.clips2d` and
//! `.animgraph` files of the rig too, and `deleteBone` with `.drop` takes its tracks and mask entries
//! out. When such a file changes, the rig and those files are written at once as one undo step
//! (`Doc.commitFiles`), so the files on disk never disagree; `Doc.fileReport` names them. The files of
//! a rig are the clips and the graph of each entity of the edited scene that uses it, and the files
//! of the folder that name no bone the rig lacks.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const graph = @import("../anim/graph.zig");
const joint_refs = @import("joint_refs.zig");
const m = @import("../math.zig");
const scene = @import("../scene/scene.zig");
const skel2d = @import("../skel2d.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
const Rig = skel2d.Rig;
const Bone = skel2d.Bone;
const Part = skel2d.Part;
const SkinVertex = skel2d.SkinVertex;
const Affine = skel2d.Affine;
const Vec2 = m.Vec2;

pub const Error = doc_mod.Error || error{
    NoRigs,
    NoSuchBone,
    NoSuchPart,
    NoSuchVertex,
    /// The rig would be left without something it must keep, a name is empty or taken, a value is not
    /// a number, a list is full, or the new parent is the bone itself or below it.
    NotAllowed,
};

pub const max_influences = skel2d.max_influences;

/// A weight below this is dropped from a vertex an edit touches.
pub const min_weight: f32 = 1e-4;

pub const BrushMode = enum { add, subtract, smooth };

pub const Brush = struct {
    /// In the units of the rig.
    radius: f32 = 12,
    /// How much of the way one dab goes at the centre of the brush, 0 to 1. It falls to nothing at
    /// the radius.
    strength: f32 = 0.5,
    mode: BrushMode = .add,
};

pub const Children = enum { reparent, delete };

/// What a delete does with the clip tracks and mask entries that name a deleted bone. With `.keep`
/// they stay and show as problems of the rig.
pub const Users = enum { keep, drop };

pub const Pose = struct {
    pos: Vec2 = .{},
    rot: f32 = 0,
    scale: Vec2 = .one,
    tip: Vec2 = .{},

    pub fn of(b: Bone) Pose {
        return .{ .pos = b.pos, .rot = b.rot, .scale = b.scale, .tip = b.tip };
    }
};

pub fn boneNamed(rig: *const Rig, name: []const u8) ?usize {
    for (rig.bones, 0..) |b, i| if (std.mem.eql(u8, b.name, name)) return i;
    return null;
}

/// The index of the parent of bone `i`, or null for a root (and for a parent the file does not have
/// before the bone).
pub fn parentOf(rig: *const Rig, i: usize) ?usize {
    const p = rig.bones[i].parent;
    if (p.len == 0) return null;
    for (rig.bones[0..i], 0..) |b, j| if (std.mem.eql(u8, b.name, p)) return j;
    return null;
}

pub fn depthOf(rig: *const Rig, i: usize) usize {
    var d: usize = 0;
    var at = i;
    while (parentOf(rig, at)) |p| : (at = p) d += 1;
    return d;
}

pub fn isBelow(rig: *const Rig, i: usize, ancestor: usize) bool {
    var at: ?usize = i;
    while (at) |x| : (at = parentOf(rig, x)) if (x == ancestor) return true;
    return false;
}

/// The transform of every bone at rest, in the local space of the entity.
pub fn restWorlds(rig: *const Rig, out: *[skel2d.max_bones]Affine) []const Affine {
    const n = @min(rig.bones.len, out.len);
    for (rig.bones[0..n], 0..) |b, i| {
        const local = Affine.make(b.pos, b.rot, b.scale);
        out[i] = if (parentOf(rig, i)) |p| out[p].mul(local) else local;
    }
    return out[0..n];
}

pub fn distToSegment(p: Vec2, a: Vec2, b: Vec2) f32 {
    const ab = b.sub(a);
    const l2 = ab.lengthSq();
    if (l2 == 0) return p.dist(a);
    const t = std.math.clamp(p.sub(a).dot(ab) / l2, 0, 1);
    return p.dist(a.add(ab.scale(t)));
}

/// The bones of a vertex and their weights, normalised to sum to 1.
pub const Influences = struct {
    bones: [max_influences]u32 = @splat(0),
    weights: [max_influences]f32 = @splat(0),
    n: usize = 0,

    pub fn of(v: SkinVertex) Influences {
        var inf: Influences = .{};
        const count = @min(v.bones.len, v.weights.len);
        for (v.bones[0..count], v.weights[0..count]) |b, w| {
            const x: f32 = if (w > 0 and std.math.isFinite(w)) w else 0;
            if (inf.find(b)) |k| {
                inf.weights[k] += x;
            } else if (inf.n < max_influences) {
                inf.bones[inf.n] = b;
                inf.weights[inf.n] = x;
                inf.n += 1;
            }
        }
        inf.normalise();
        return inf;
    }

    pub fn find(inf: *const Influences, bone: u32) ?usize {
        for (inf.bones[0..inf.n], 0..) |b, k| if (b == bone) return k;
        return null;
    }

    pub fn weightOf(inf: *const Influences, bone: u32) f32 {
        return if (inf.find(bone)) |k| inf.weights[k] else 0;
    }

    pub fn sum(inf: *const Influences) f32 {
        var s: f32 = 0;
        for (inf.weights[0..inf.n]) |w| s += w;
        return s;
    }

    fn normalise(inf: *Influences) void {
        const s = inf.sum();
        if (inf.n == 0) return;
        if (!(s > 0)) {
            for (inf.weights[0..inf.n]) |*w| w.* = 1 / @as(f32, @floatFromInt(inf.n));
            return;
        }
        for (inf.weights[0..inf.n]) |*w| w.* /= s;
    }

    fn remove(inf: *Influences, k: usize) void {
        for (k..inf.n - 1) |i| {
            inf.bones[i] = inf.bones[i + 1];
            inf.weights[i] = inf.weights[i + 1];
        }
        inf.n -= 1;
    }

    fn prune(inf: *Influences) void {
        var k: usize = 0;
        while (k < inf.n) {
            if (inf.n > 1 and inf.weights[k] < min_weight) inf.remove(k) else k += 1;
        }
        inf.normalise();
    }

    /// Gives `bone` the weight `value` and scales the other bones to fill the rest. The only bone of
    /// a vertex keeps its weight of 1. A fifth bone takes the place of the lightest one.
    pub fn set(inf: *Influences, bone: u32, value_in: f32) void {
        const value = std.math.clamp(value_in, 0, 1);
        var at = inf.find(bone);
        if (at == null) {
            if (value < min_weight) return;
            if (inf.n == max_influences) {
                var low: usize = 0;
                for (inf.weights[0..inf.n], 0..) |w, k| if (w < inf.weights[low]) {
                    low = k;
                };
                inf.remove(low);
            }
            inf.bones[inf.n] = bone;
            inf.weights[inf.n] = 0;
            at = inf.n;
            inf.n += 1;
        }
        const k = at.?;
        var others: f32 = 0;
        for (inf.weights[0..inf.n], 0..) |w, i| {
            if (i != k) others += w;
        }
        if (!(others > 0)) {
            inf.weights[k] = 1;
            if (inf.n > 1) inf.prune();
            return;
        }
        const f = (1 - value) / others;
        var big: ?usize = null;
        for (inf.weights[0..inf.n], 0..) |*w, i| {
            if (i == k) continue;
            w.* *= f;
            if (big == null or w.* > inf.weights[big.?]) big = i;
        }
        var rest: f32 = value;
        for (inf.weights[0..inf.n], 0..) |w, i| {
            if (i != k and i != big.?) rest += w;
        }
        inf.weights[big.?] = @max(1 - rest, 0);
        inf.weights[k] = value;
        inf.prune();
    }

    fn eqlVertex(inf: *const Influences, v: SkinVertex) bool {
        if (v.bones.len != inf.n or v.weights.len != inf.n) return false;
        return std.mem.eql(u32, v.bones, inf.bones[0..inf.n]) and std.mem.eql(f32, v.weights, inf.weights[0..inf.n]);
    }
};

fn dupeStr(a: Allocator, s: []const u8) Error![]const u8 {
    return a.dupe(u8, s) catch error.OutOfMemory;
}

fn decompose(t: Affine, tip: Vec2) Pose {
    const sx = @sqrt(t.a * t.a + t.b * t.b);
    const det = t.a * t.d - t.b * t.c;
    var p: Pose = .{ .pos = .{ .x = t.tx, .y = t.ty }, .rot = std.math.atan2(t.b, t.a), .scale = .{ .x = sx, .y = if (sx > 0) det / sx else 1 }, .tip = tip };
    if (@abs(p.rot) < 1e-6) p.rot = 0;
    if (@abs(p.scale.x - 1) < 1e-5) p.scale.x = 1;
    if (@abs(p.scale.y - 1) < 1e-5) p.scale.y = 1;
    return p;
}

fn finite(p: Pose) bool {
    for ([_]f32{ p.pos.x, p.pos.y, p.rot, p.scale.x, p.scale.y, p.tip.x, p.tip.y }) |x| if (!std.math.isFinite(x)) return false;
    return @abs(p.scale.x * p.scale.y) > 1e-9;
}

fn fullPath(doc: *Doc, path: []const u8, buf: *[1024]u8) Error![:0]const u8 {
    if (!std.mem.endsWith(u8, path, data_files.skel2d) or std.mem.find(u8, path, "..") != null or path.len <= data_files.skel2d.len) return error.BadPath;
    const set = doc.rig_set orelse return error.NoRigs;
    return doc.dataPath(buf, set, path) catch error.BadPath;
}

/// A new rig file with one bone, `root`, and no parts, in the folder the game's rigs are in
/// (`Doc.dataRoot`). Not an undo step.
/// `error.NotAllowed` when the file exists.
pub fn createFile(doc: *Doc, path: []const u8) Error!void {
    var buf: [1024]u8 = undefined;
    const full = try fullPath(doc, path, &buf);
    if (fileio.readFile(full)) |old| {
        fileio.alloc.free(old);
        return error.NotAllowed;
    }
    const rig: Rig = .{ .bones = &.{.{ .name = "root" }} };
    var out: std.Io.Writer.Allocating = .init(doc.gpa);
    defer out.deinit();
    skel2d.writeRig(&out.writer, &rig) catch return error.SceneError;
    fileio.makeParentDirs(full);
    if (!fileio.writeFile(full, out.written())) return error.SaveFailed;
    doc.retryFailedLoads();
}

const Tx = struct {
    doc: *Doc,
    path: []const u8,
    set: usize,
    rig: *Rig,
    a: Allocator,
    before: doc_mod.Bytes,
    saved: Rig,
    merge: bool,
    own_bones: bool = false,
    own_parts: bool = false,

    fn abort(tx: *Tx) void {
        tx.rig.* = tx.saved;
        tx.doc.freeBytes(tx.before);
    }

    fn commit(tx: *Tx, label: []const u8) Error!void {
        try tx.doc.commitData(.{ .set = tx.set, .path = tx.path, .before = tx.before, .merge = tx.merge, .label = label });
        if (!tx.merge) try tx.doc.closeEdit();
        tx.doc.freeBytes(tx.before);
    }

    fn commitWith(tx: *Tx, label: []const u8, change: joint_refs.Change) Error!void {
        var batch = joint_refs.Batch.init(.{ .doc = tx.doc, .dry = false });
        defer batch.deinit();
        try batch.add(.{ .set = tx.set, .path = tx.path, .before = tx.before });
        try users(&batch, tx.path, &tx.saved, change);
        if (batch.edits.items.len == 1) {
            try tx.commit(label);
            return tx.doc.reportSkipped(label, batch.skipped.items);
        }
        try batch.commit(label);
        tx.doc.freeBytes(tx.before);
    }

    fn bones(tx: *Tx) Error![]Bone {
        if (!tx.own_bones) {
            tx.rig.bones = tx.a.dupe(Bone, tx.rig.bones) catch return error.OutOfMemory;
            tx.own_bones = true;
        }
        return @constCast(tx.rig.bones);
    }

    fn parts(tx: *Tx) Error![]Part {
        if (!tx.own_parts) {
            tx.rig.parts = tx.a.dupe(Part, tx.rig.parts) catch return error.OutOfMemory;
            tx.own_parts = true;
        }
        return @constCast(tx.rig.parts);
    }

    fn vertices(tx: *Tx, part: usize) Error![]SkinVertex {
        const ps = try tx.parts();
        if (part >= ps.len) return error.NoSuchPart;
        const vs = tx.a.dupe(SkinVertex, ps[part].vertices) catch return error.OutOfMemory;
        ps[part].vertices = vs;
        return vs;
    }

    fn store(tx: *Tx, v: *SkinVertex, inf: *const Influences) Error!void {
        if (inf.eqlVertex(v.*)) return;
        v.bones = tx.a.dupe(u32, inf.bones[0..inf.n]) catch return error.OutOfMemory;
        v.weights = tx.a.dupe(f32, inf.weights[0..inf.n]) catch return error.OutOfMemory;
    }

    fn freeName(tx: *Tx, comptime kind: enum { bone, part }, wanted: []const u8) Error![]const u8 {
        if (wanted.len > 0) {
            const taken = switch (kind) {
                .bone => boneNamed(tx.rig, wanted) != null,
                .part => blk: {
                    for (tx.rig.parts) |p| if (std.mem.eql(u8, p.name, wanted)) break :blk true;
                    break :blk false;
                },
            };
            if (taken) return error.NotAllowed;
            return dupeStr(tx.a, wanted);
        }
        var n: usize = switch (kind) {
            .bone => tx.rig.bones.len,
            .part => tx.rig.parts.len,
        } + 1;
        while (true) : (n += 1) {
            var buf: [32]u8 = undefined;
            const name = std.mem.print(&buf, "{s}_{d}", .{ @tagName(kind), n }) catch return error.NotAllowed;
            const taken = switch (kind) {
                .bone => boneNamed(tx.rig, name) != null,
                .part => blk: {
                    for (tx.rig.parts) |p| if (std.mem.eql(u8, p.name, name)) break :blk true;
                    break :blk false;
                },
            };
            if (!taken) return dupeStr(tx.a, name);
        }
    }

    fn remap(tx: *Tx, map: []const ?u32, fallback: u32) Error!void {
        for (0..tx.rig.parts.len) |pi| {
            var touched = false;
            for (tx.rig.parts[pi].vertices) |v| for (v.bones) |b| {
                if (b >= map.len or map[b] == null or map[b].? != b) touched = true;
            };
            if (!touched) continue;
            for (try tx.vertices(pi)) |*v| {
                var lost = false;
                for (v.bones) |b| if (b >= map.len or map[b] == null) {
                    lost = true;
                };
                if (!lost) {
                    const bs = tx.a.dupe(u32, v.bones) catch return error.OutOfMemory;
                    for (bs) |*b| b.* = map[b.*].?;
                    v.bones = bs;
                    continue;
                }
                var kept: Influences = .{};
                const count = @min(v.bones.len, v.weights.len);
                for (v.bones[0..count], v.weights[0..count]) |b, w| {
                    if (b >= map.len or map[b] == null or kept.n == max_influences) continue;
                    kept.bones[kept.n] = map[b].?;
                    kept.weights[kept.n] = if (w > 0 and std.math.isFinite(w)) w else 0;
                    kept.n += 1;
                }
                if (kept.n == 0 or !(kept.sum() > 0)) {
                    kept = .{ .n = 1 };
                    kept.bones[0] = fallback;
                    kept.weights[0] = 1;
                } else kept.normalise();
                try tx.store(v, &kept);
            }
        }
    }
};

fn lastKey(tracks: []const skel2d.Track) f32 {
    var last: f32 = 0;
    for (tracks) |tr| {
        if (tr.rotate.len > 0) last = @max(last, tr.rotate[tr.rotate.len - 1].t);
        if (tr.translate.len > 0) last = @max(last, tr.translate[tr.translate.len - 1].t);
        if (tr.scale.len > 0) last = @max(last, tr.scale[tr.scale.len - 1].t);
    }
    return last;
}

fn users(batch: *joint_refs.Batch, rig_path: []const u8, rig: *const Rig, change: joint_refs.Change) Error!void {
    const doc = batch.doc;
    const a = batch.scratch();
    const known = try a.alloc([]const u8, rig.bones.len);
    for (rig.bones, known) |b, *k| k.* = b.name;

    var clip_files: std.ArrayList([]const u8) = .empty;
    var graph_files: std.ArrayList([]const u8) = .empty;
    const w = doc.world();
    var it = w.query(.{ *skel2d.Skeleton2D, ?*graph.AnimGraph }).chunks();
    while (it.next()) |ch| {
        const graphs = ch.slice(graph.AnimGraph);
        for (ch.slice(skel2d.Skeleton2D), 0..) |s, i| {
            if (!std.mem.eql(u8, s.rig, rig_path)) continue;
            try clip_files.append(a, try a.dupe(u8, s.clips));
            if (i < graphs.len) try graph_files.append(a, try a.dupe(u8, graphs[i].asset));
        }
    }

    if (w.resource(skel2d.Assets)) |assets| if (doc.dataSetFor(data_files.clips2d)) |set| {
        const root = doc.dataRoot(doc.dataSets()[set]);
        const disk: scene.DiskSource = .{ .root = root };
        const layers: scene.LayeredSource = .{ .first = disk.source(), .second = assets.clip_store.source };
        var store = scene.Store(skel2d.ClipSet).init(doc.gpa, layers.source());
        defer store.deinit();
        for (try batch.candidates(root, data_files.clips2d, clip_files.items)) |path| {
            var diag: scene.Diag = .{};
            const cs = store.get(path, &diag) catch {
                try batch.skip(path, diag.message());
                continue;
            };
            var hit = false;
            var fits = true;
            for (cs.clips) |cl| for (cl.tracks) |tr| {
                if (change.hits(tr.bone)) hit = true else if (!joint_refs.has(known, tr.bone)) fits = false;
            };
            if (!hit or !(fits or joint_refs.has(clip_files.items, path))) continue;
            if (batch.dry) {
                try batch.add(.{ .set = set, .path = path });
                continue;
            }
            const clips = try a.dupe(skel2d.ClipDef, cs.clips);
            for (clips) |*cl| {
                var tracks: std.ArrayList(skel2d.Track) = .empty;
                for (cl.tracks) |tr| {
                    var t = tr;
                    switch (change) {
                        .rename => |r| if (std.mem.eql(u8, tr.bone, r.old)) {
                            t.bone = r.new;
                        },
                        .drop => if (change.hits(tr.bone)) continue,
                    }
                    try tracks.append(a, t);
                }
                if (cl.duration == 0 and lastKey(tracks.items) != lastKey(cl.tracks)) cl.duration = lastKey(cl.tracks);
                cl.tracks = tracks.items;
            }
            var out: std.Io.Writer.Allocating = .init(a);
            skel2d.writeClips(&out.writer, &.{ .clips = clips }) catch return error.OutOfMemory;
            try batch.add(.{ .set = set, .path = path, .text = out.written() });
        }
    };
    try batch.masks(known, graph_files.items, change);
}

pub const Edit = struct {
    doc: *Doc,
    path: []const u8,

    pub fn open(doc: *Doc, path: []const u8) Error!Edit {
        const e: Edit = .{ .doc = doc, .path = path };
        _ = try e.value();
        return e;
    }

    fn set(e: Edit) Error!usize {
        _ = e.doc.dataSets();
        return e.doc.rig_set orelse error.NoRigs;
    }

    pub fn value(e: Edit) Error!*Rig {
        const bytes = try e.doc.dataBytes(try e.set(), e.path);
        return @ptrCast(@alignCast(bytes.ptr));
    }

    /// The file's text as a save writes it. The caller frees it with the document's allocator.
    pub fn text(e: Edit) Error![]u8 {
        const rig = try e.value();
        var out: std.Io.Writer.Allocating = .init(e.doc.gpa);
        errdefer out.deinit();
        skel2d.writeRig(&out.writer, rig) catch return error.SceneError;
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    pub fn dirty(e: Edit) bool {
        const s = e.set() catch return false;
        return e.doc.dataSets()[s].isDirty(e.path);
    }

    pub fn save(e: Edit) Error!void {
        try e.doc.closeEdit();
        try e.doc.saveData(e.path);
    }

    /// Ends a drag or a brush stroke: the edits made with `merge` since the last other edit are one
    /// undo step.
    pub fn endStroke(e: Edit) Error!void {
        try e.doc.closeEdit();
    }

    fn begin(e: Edit, o: struct { merge: bool }) Error!Tx {
        if (e.doc.mode != .edit) return error.NotInEditMode;
        if (!o.merge) try e.doc.closeEdit();
        const s = try e.set();
        const rig = try e.value();
        return .{ .doc = e.doc, .path = e.path, .set = s, .rig = rig, .a = e.doc.pool.allocator(), .before = try e.doc.takeDataBefore(s, e.path), .saved = rig.*, .merge = o.merge };
    }

    /// Adds a bone whose joint is at `at`, as a child of `parent` or as a root, and returns its index.
    /// `tip` is where it ends, from its joint. An empty name gets one that is free.
    pub fn addBone(e: Edit, name: []const u8, parent: ?usize, at: Vec2, tip: Vec2) Error!usize {
        return e.addBoneAs(.{ .name = name, .parent = parent, .at = at, .tip = tip, .merge = false });
    }

    /// `addBone` as the start of a drag: the `aimBone` calls with `merge` that follow are the same
    /// undo step, until `endStroke`.
    pub fn addBoneDragged(e: Edit, parent: ?usize, at: Vec2) Error!usize {
        try e.doc.closeEdit();
        return e.addBoneAs(.{ .name = "", .parent = parent, .at = at, .tip = .{}, .merge = true });
    }

    fn addBoneAs(e: Edit, o: struct { name: []const u8, parent: ?usize, at: Vec2, tip: Vec2, merge: bool }) Error!usize {
        var tx = try e.begin(.{ .merge = o.merge });
        errdefer tx.abort();
        const n = tx.rig.bones.len;
        if (n >= skel2d.max_bones or !std.math.isFinite(o.at.x) or !std.math.isFinite(o.at.y) or !std.math.isFinite(o.tip.x) or !std.math.isFinite(o.tip.y)) return error.NotAllowed;
        var bone: Bone = .{ .name = try tx.freeName(.bone, o.name), .pos = o.at, .tip = o.tip };
        if (o.parent) |p| {
            if (p >= n) return error.NoSuchBone;
            var buf: [skel2d.max_bones]Affine = undefined;
            const inv = restWorlds(tx.rig, &buf)[p].inverse() orelse return error.NotAllowed;
            bone.parent = tx.rig.bones[p].name;
            bone.pos = inv.apply(o.at);
        }
        const out = tx.a.alloc(Bone, n + 1) catch return error.OutOfMemory;
        @memcpy(out[0..n], tx.rig.bones);
        out[n] = bone;
        tx.rig.bones = out;
        tx.own_bones = true;
        try tx.commit("Add bone");
        return n;
    }

    /// Renames a bone, in the bones below it and in the clip tracks and graph masks of the rig's
    /// files too. When a clip or graph file changes, it and the rig are written now.
    pub fn renameBone(e: Edit, bone: usize, name: []const u8) Error!void {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        if (bone >= tx.rig.bones.len) return error.NoSuchBone;
        if (name.len == 0) return error.NotAllowed;
        if (boneNamed(tx.rig, name)) |other| {
            if (other != bone) return error.NotAllowed;
        }
        const new = try dupeStr(tx.a, name);
        const bs = try tx.bones();
        for (bs[bone + 1 ..], bone + 1..) |*b, i| {
            if (parentOf(tx.rig, i) == bone) b.parent = new;
        }
        const old = bs[bone].name;
        bs[bone].name = new;
        if (std.mem.eql(u8, old, new)) return tx.commit("Rename bone");
        try tx.commitWith("Rename bone", .{ .rename = .{ .old = old, .new = new } });
    }

    /// The files whose clip tracks or masks name `bone` or, with `.delete`, a bone below it: their
    /// paths separated by ", ", empty when no file does. These are what `deleteBone` with `.drop`
    /// changes. `skipped` gets the clip and graph files that do not load, each with its reason: a
    /// delete leaves them as they are.
    pub fn boneUsers(e: Edit, bone: usize, children: Children, buf: []u8, skipped: *[]u8) Error![]const u8 {
        const rig = try e.value();
        if (bone >= rig.bones.len) return error.NoSuchBone;
        var batch = joint_refs.Batch.init(.{ .doc = e.doc, .dry = true });
        defer batch.deinit();
        var gone: std.ArrayList([]const u8) = .empty;
        for (rig.bones, 0..) |b, i| {
            if (i == bone or (children == .delete and isBelow(rig, i, bone))) try gone.append(batch.scratch(), b.name);
        }
        try users(&batch, e.path, rig, .{ .drop = gone.items });
        skipped.* = skipped.*[0..batch.listSkipped(skipped.*).len];
        return batch.list(buf);
    }

    /// Makes `parent` the parent of `bone`, or makes it a root. The bone stays where it is. A parent
    /// comes before its children in the file, so the bone and the bones below it may move in the list:
    /// the result is the bone's new index.
    pub fn setParent(e: Edit, bone: usize, parent: ?usize) Error!usize {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        const n = tx.rig.bones.len;
        if (bone >= n) return error.NoSuchBone;
        if (parent) |p| {
            if (p >= n) return error.NoSuchBone;
            if (isBelow(tx.rig, p, bone)) return error.NotAllowed;
        }
        var buf: [skel2d.max_bones]Affine = undefined;
        const worlds = restWorlds(tx.rig, &buf);
        var local = worlds[bone];
        if (parent) |p| local = (worlds[p].inverse() orelse return error.NotAllowed).mul(local);
        const pose = decompose(local, tx.rig.bones[bone].tip);
        const parent_name: []const u8 = if (parent) |p| tx.rig.bones[p].name else "";

        var order: [skel2d.max_bones]u32 = undefined;
        var k: usize = 0;
        const moves = parent != null and parent.? > bone;
        for (0..n) |i| {
            if (moves and isBelow(tx.rig, i, bone)) continue;
            order[k] = @intCast(i);
            k += 1;
            if (moves and i == parent.?) for (0..n) |j| if (isBelow(tx.rig, j, bone)) {
                order[k] = @intCast(j);
                k += 1;
            };
        }
        const out = tx.a.alloc(Bone, n) catch return error.OutOfMemory;
        var map: [skel2d.max_bones]?u32 = undefined;
        for (order[0..n], 0..) |old, new| {
            out[new] = tx.rig.bones[old];
            map[old] = @intCast(new);
        }
        const at = map[bone].?;
        out[at].parent = parent_name;
        out[at].pos = pose.pos;
        out[at].rot = pose.rot;
        out[at].scale = pose.scale;
        tx.rig.bones = out;
        tx.own_bones = true;
        try tx.remap(map[0..n], 0);
        try tx.commit("Set bone parent");
        return at;
    }

    /// Deletes a bone. Its children go with it, or take its parent and stay where they are. A vertex
    /// keeps the weights of its other bones; a vertex that had no other bone follows the nearest bone
    /// above the deleted one, or the first bone. The rig keeps at least one bone. With `.drop` the
    /// clip tracks and mask entries that name a deleted bone go too, and the rig and those files are
    /// written now. A clip that took its length from a dropped track keeps that length.
    pub fn deleteBone(e: Edit, bone: usize, children: Children, named: Users) Error!void {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        const n = tx.rig.bones.len;
        if (bone >= n) return error.NoSuchBone;
        var gone: [skel2d.max_bones]bool = @splat(false);
        var left = n;
        for (0..n) |i| {
            if (i == bone or (children == .delete and isBelow(tx.rig, i, bone))) {
                gone[i] = true;
                left -= 1;
            }
        }
        if (left == 0) return error.NotAllowed;
        const up = parentOf(tx.rig, bone);
        const out = tx.a.alloc(Bone, left) catch return error.OutOfMemory;
        var map: [skel2d.max_bones]?u32 = undefined;
        var k: usize = 0;
        const removed = tx.rig.bones[bone];
        for (0..n) |i| {
            map[i] = null;
            if (gone[i]) continue;
            out[k] = tx.rig.bones[i];
            if (parentOf(tx.rig, i) == bone) {
                const b = out[k];
                const pose = decompose(Affine.make(removed.pos, removed.rot, removed.scale).mul(Affine.make(b.pos, b.rot, b.scale)), b.tip);
                out[k].parent = removed.parent;
                out[k].pos = pose.pos;
                out[k].rot = pose.rot;
                out[k].scale = pose.scale;
            }
            map[i] = @intCast(k);
            k += 1;
        }
        tx.rig.bones = out;
        tx.own_bones = true;
        try tx.remap(map[0..n], if (up) |p| map[p].? else 0);
        if (named == .keep) return tx.commit("Delete bone");
        var names: [skel2d.max_bones][]const u8 = undefined;
        var names_n: usize = 0;
        for (tx.saved.bones[0..n], gone[0..n]) |b, g| if (g) {
            names[names_n] = b.name;
            names_n += 1;
        };
        try tx.commitWith("Delete bone", .{ .drop = names[0..names_n] });
    }

    /// Sets a bone's rest pose and tip. `merge` joins the edits of one drag into one undo step
    /// (`endStroke` ends it).
    pub fn setBone(e: Edit, o: struct { bone: usize, pose: Pose, merge: bool }) Error!void {
        var tx = try e.begin(.{ .merge = o.merge });
        errdefer tx.abort();
        if (o.bone >= tx.rig.bones.len) return error.NoSuchBone;
        if (!finite(o.pose)) return error.NotAllowed;
        const b = &(try tx.bones())[o.bone];
        b.pos = o.pose.pos;
        b.rot = o.pose.rot;
        b.scale = o.pose.scale;
        b.tip = o.pose.tip;
        try tx.commit("Edit bone");
    }

    /// Moves a bone's joint to `to`. The bones below it move with it.
    pub fn moveBone(e: Edit, o: struct { bone: usize, to: Vec2, merge: bool }) Error!void {
        const rig = try e.value();
        if (o.bone >= rig.bones.len) return error.NoSuchBone;
        var pose = Pose.of(rig.bones[o.bone]);
        pose.pos = o.to;
        if (parentOf(rig, o.bone)) |p| {
            var buf: [skel2d.max_bones]Affine = undefined;
            pose.pos = (restWorlds(rig, &buf)[p].inverse() orelse return error.NotAllowed).apply(o.to);
        }
        return e.setBone(.{ .bone = o.bone, .pose = pose, .merge = o.merge });
    }

    /// Moves a bone's tip to `to`. Its rest pose stays, so the clips play as before.
    pub fn aimBone(e: Edit, o: struct { bone: usize, to: Vec2, merge: bool }) Error!void {
        const rig = try e.value();
        if (o.bone >= rig.bones.len) return error.NoSuchBone;
        var pose = Pose.of(rig.bones[o.bone]);
        var buf: [skel2d.max_bones]Affine = undefined;
        pose.tip = (restWorlds(rig, &buf)[o.bone].inverse() orelse return error.NotAllowed).apply(o.to);
        return e.setBone(.{ .bone = o.bone, .pose = pose, .merge = o.merge });
    }

    /// Adds a part: a grid of `cols` by `rows` cells over `rect`, two triangles a cell, with the
    /// texture stretched over it once. Every vertex follows the first bone. Returns the part's index.
    pub fn addPart(e: Edit, name: []const u8, rect: m.Rect, cols: u32, rows: u32) Error!usize {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        if (cols == 0 or rows == 0 or cols > 64 or rows > 64 or tx.rig.bones.len == 0) return error.NotAllowed;
        for ([_]f32{ rect.pos.x, rect.pos.y, rect.size.x, rect.size.y }) |x| if (!std.math.isFinite(x)) return error.NotAllowed;
        var total: usize = (cols + 1) * (rows + 1);
        for (tx.rig.parts) |p| total += p.vertices.len;
        if (total > skel2d.max_vertices) return error.NotAllowed;
        const vs = tx.a.alloc(SkinVertex, (cols + 1) * (rows + 1)) catch return error.OutOfMemory;
        const bone_of = tx.a.dupe(u32, &.{0}) catch return error.OutOfMemory;
        const weight_of = tx.a.dupe(f32, &.{1}) catch return error.OutOfMemory;
        for (0..rows + 1) |r| for (0..cols + 1) |c| {
            const u = @as(f32, @floatFromInt(c)) / @as(f32, @floatFromInt(cols));
            const v = @as(f32, @floatFromInt(r)) / @as(f32, @floatFromInt(rows));
            vs[r * (cols + 1) + c] = .{ .pos = .{ .x = rect.pos.x + rect.size.x * u, .y = rect.pos.y + rect.size.y * v }, .uv = .{ .x = u, .y = v }, .bones = bone_of, .weights = weight_of };
        };
        const ix = tx.a.alloc(u32, cols * rows * 6) catch return error.OutOfMemory;
        for (0..rows) |r| for (0..cols) |c| {
            const a: u32 = @intCast(r * (cols + 1) + c);
            const d: u32 = a + cols + 1;
            ix[(r * cols + c) * 6 ..][0..6].* = .{ a, a + 1, d, a + 1, d + 1, d };
        };
        const n = tx.rig.parts.len;
        const out = tx.a.alloc(Part, n + 1) catch return error.OutOfMemory;
        @memcpy(out[0..n], tx.rig.parts);
        out[n] = .{ .name = try tx.freeName(.part, name), .vertices = vs, .indices = ix };
        tx.rig.parts = out;
        tx.own_parts = true;
        try tx.commit("Add part");
        return n;
    }

    pub fn deletePart(e: Edit, part: usize) Error!void {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        const n = tx.rig.parts.len;
        if (part >= n) return error.NoSuchPart;
        const out = tx.a.alloc(Part, n - 1) catch return error.OutOfMemory;
        @memcpy(out[0..part], tx.rig.parts[0..part]);
        @memcpy(out[part..], tx.rig.parts[part + 1 ..]);
        tx.rig.parts = out;
        tx.own_parts = true;
        try tx.commit("Delete part");
    }

    pub fn bind(e: Edit, part: usize, verts: ?[]const u32, bone: usize) Error!void {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        if (bone >= tx.rig.bones.len) return error.NoSuchBone;
        const vs = try tx.vertices(part);
        var one: Influences = .{ .n = 1 };
        one.bones[0] = @intCast(bone);
        one.weights[0] = 1;
        if (verts) |list| {
            for (list) |vi| {
                if (vi >= vs.len) return error.NoSuchVertex;
                try tx.store(&vs[vi], &one);
            }
        } else for (vs) |*v| try tx.store(v, &one);
        try tx.commit("Bind vertices");
    }

    /// Weights the vertices `verts` of a part (all of them for null) by their distance to the bones:
    /// each vertex follows the two bones whose segments (joint to tip, at rest) are nearest, each by
    /// the inverse of its squared distance. A vertex on a bone follows that bone alone.
    pub fn autoWeight(e: Edit, part: usize, verts: ?[]const u32) Error!void {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        if (tx.rig.bones.len == 0 or tx.rig.bones.len > skel2d.max_bones) return error.NotAllowed;
        var buf: [skel2d.max_bones]Affine = undefined;
        const worlds = restWorlds(tx.rig, &buf);
        const vs = try tx.vertices(part);
        if (verts) |list| {
            for (list) |vi| {
                if (vi >= vs.len) return error.NoSuchVertex;
                try tx.store(&vs[vi], &nearestTwo(tx.rig, worlds, vs[vi].pos));
            }
        } else for (vs) |*v| try tx.store(v, &nearestTwo(tx.rig, worlds, v.pos));
        try tx.commit("Auto weight");
    }

    /// Gives `bone` the weight `weight` (0 to 1) on one vertex. The vertex's other bones share the
    /// rest in the proportion they had; a weight of 0 takes the bone off the vertex.
    pub fn setWeight(e: Edit, part: usize, vertex: usize, bone: usize, weight: f32) Error!void {
        var tx = try e.begin(.{ .merge = false });
        errdefer tx.abort();
        if (bone >= tx.rig.bones.len) return error.NoSuchBone;
        if (!std.math.isFinite(weight)) return error.NotAllowed;
        const vs = try tx.vertices(part);
        if (vertex >= vs.len) return error.NoSuchVertex;
        var inf = Influences.of(vs[vertex]);
        inf.set(@intCast(bone), weight);
        try tx.store(&vs[vertex], &inf);
        try tx.commit("Edit weight");
    }

    /// One dab of the weight brush at `at`, on one part or on all of them for null: moves the weight
    /// of `bone` on every vertex inside the radius and leaves each of those vertices normalised.
    /// `add` and `subtract` move it by the strength, `smooth` moves it toward the mean of the
    /// vertices it shares a triangle with. The dabs of a stroke are one undo step (`endStroke`).
    /// Returns how many vertices changed.
    pub fn paint(e: Edit, part: ?usize, bone: usize, at: Vec2, brush: Brush) Error!usize {
        var tx = try e.begin(.{ .merge = true });
        errdefer tx.abort();
        if (bone >= tx.rig.bones.len) return error.NoSuchBone;
        if (part) |p| if (p >= tx.rig.parts.len) return error.NoSuchPart;
        if (!(brush.radius > 0) or !std.math.isFinite(brush.radius) or !std.math.isFinite(brush.strength)) return error.NotAllowed;
        const b: u32 = @intCast(bone);
        var changed: usize = 0;
        for (0..tx.rig.parts.len) |pi| {
            if (part != null and part.? != pi) continue;
            const old = tx.rig.parts[pi];
            var vs: ?[]SkinVertex = null;
            for (old.vertices, 0..) |v, vi| {
                const dist = v.pos.dist(at);
                if (!(dist < brush.radius)) continue;
                const amount = std.math.clamp(brush.strength, 0, 1) * (1 - dist / brush.radius);
                var inf = Influences.of(v);
                const w = inf.weightOf(b);
                const target: f32 = switch (brush.mode) {
                    .add => w + amount,
                    .subtract => w - amount,
                    .smooth => w + (neighbourMean(old, vi, b) - w) * amount,
                };
                inf.set(b, target);
                if (inf.eqlVertex(v)) continue;
                if (vs == null) vs = try tx.vertices(pi);
                try tx.store(&vs.?[vi], &inf);
                changed += 1;
            }
        }
        try tx.commit("Paint weights");
        return changed;
    }
};

fn neighbourMean(part: Part, vertex: usize, bone: u32) f32 {
    var sum: f32 = 0;
    var n: f32 = 0;
    var t: usize = 0;
    while (t + 3 <= part.indices.len) : (t += 3) {
        const tri = part.indices[t..][0..3];
        if (tri[0] != vertex and tri[1] != vertex and tri[2] != vertex) continue;
        for (tri) |i| {
            if (i == vertex or i >= part.vertices.len) continue;
            sum += Influences.of(part.vertices[i]).weightOf(bone);
            n += 1;
        }
    }
    return if (n > 0) sum / n else Influences.of(part.vertices[vertex]).weightOf(bone);
}

fn nearestTwo(rig: *const Rig, worlds: []const Affine, p: Vec2) Influences {
    var best = [2]usize{ 0, 0 };
    var dist = [2]f32{ std.math.inf(f32), std.math.inf(f32) };
    for (worlds, 0..) |w, i| {
        const d = distToSegment(p, w.apply(.{}), w.apply(rig.bones[i].tip));
        if (d < dist[0]) {
            best[1] = best[0];
            dist[1] = dist[0];
            best[0] = i;
            dist[0] = d;
        } else if (d < dist[1]) {
            best[1] = i;
            dist[1] = d;
        }
    }
    var inf: Influences = .{ .n = 1 };
    inf.bones[0] = @intCast(best[0]);
    inf.weights[0] = 1;
    if (worlds.len < 2 or dist[0] < 1e-6) return inf;
    const a = 1 / (dist[0] * dist[0]);
    const b = 1 / (dist[1] * dist[1]);
    inf.n = 2;
    inf.bones[1] = @intCast(best[1]);
    inf.weights[0] = a / (a + b);
    inf.weights[1] = b / (a + b);
    inf.prune();
    return inf;
}
