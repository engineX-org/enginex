//! The edits the Bone Map panel makes to a `.bonemap` file. Each function is one undo step of the
//! document (`Doc.undo`) and changes the editor's copy of the file (`Doc.bonemaps`), never the map a
//! running game baked its clips with. `Doc.saveData` writes the file as `humanoid.write` formats it.
//!
//!     const e = try bonemap_edit.Edit.open(&doc, "human.bonemap");
//!     try e.setJoint(.lower_arm_l, "lowerarm02.L");
//!     try e.setKeepTranslation(.jaw, true);
//!     try e.save();
//!
//! Paths are relative to the asset folder. An entry of the file keeps its place when its joint
//! changes, and a new entry goes where the order of the roles puts it.
const doc_mod = @import("doc.zig");
const hum = @import("../anim/humanoid.zig");
const joint_refs = @import("joint_refs.zig");
const joint_scenes = @import("joint_scenes.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
const File = hum.File;
const Entry = hum.Entry;
const Role = hum.Role;

pub const Error = doc_mod.Error || error{
    NoBoneMaps,
    /// A joint name is empty, or a number is not one a hips scale can be.
    NotAllowed,
};

/// What else names the joints of a model, for `Edit.renameJoint` and `Edit.dropJoint`.
pub const Users = struct {
    /// The model, as a `Mesh3D.mesh` names it. Scene and prefab files name its joints in the fields
    /// `joint_scenes` lists (`JointAttachment`, `IkRig`).
    model: []const u8,
    /// The graph of the entity, which names the model's joints in its masks, or "". Every graph of
    /// the folder whose masks name no other joint the rig lacks counts too.
    graph: []const u8 = "",
};

fn entryOf(map: []const Entry, role: Role) ?usize {
    for (map, 0..) |en, i| if (en.role == role) return i;
    return null;
}

fn put(a: Allocator, map: []const Entry, role: Role, joint: []const u8) Allocator.Error![]const Entry {
    const name = try a.dupe(u8, joint);
    if (entryOf(map, role)) |i| {
        const out = try a.dupe(Entry, map);
        out[i].joint = name;
        return out;
    }
    var at = map.len;
    for (map, 0..) |en, i| if (@backingInt(en.role) > @backingInt(role)) {
        at = i;
        break;
    };
    const out = try a.alloc(Entry, map.len + 1);
    @memcpy(out[0..at], map[0..at]);
    out[at] = .{ .role = role, .joint = name };
    @memcpy(out[at + 1 ..], map[at..]);
    return out;
}

fn without(a: Allocator, map: []const Entry, role: ?Role, joint: ?[]const u8) Allocator.Error![]const Entry {
    var out: std.ArrayList(Entry) = .empty;
    for (map) |en| {
        if (role) |r| if (en.role == r) continue;
        if (joint) |j| if (std.mem.eql(u8, en.joint, j)) continue;
        try out.append(a, en);
    }
    return out.items;
}

const Tx = struct {
    doc: *Doc,
    path: []const u8,
    set: usize,
    file: *File,
    a: Allocator,
    before: doc_mod.Bytes,
    saved: File,

    fn abort(tx: *Tx) void {
        tx.file.* = tx.saved;
        tx.doc.freeBytes(tx.before);
    }

    fn commit(tx: *Tx, label: []const u8) Error!void {
        try tx.doc.commitData(.{ .set = tx.set, .path = tx.path, .before = tx.before, .merge = false, .label = label });
        try tx.doc.closeEdit();
        tx.doc.freeBytes(tx.before);
    }
};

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
        return e.doc.bonemap_set orelse error.NoBoneMaps;
    }

    pub fn value(e: Edit) Error!*File {
        const bytes = try e.doc.dataBytes(try e.set(), e.path);
        return @ptrCast(@alignCast(bytes.ptr));
    }

    /// The file's text as a save writes it. The caller frees it with the document's allocator.
    pub fn text(e: Edit) Error![]u8 {
        const file = try e.value();
        var out: std.Io.Writer.Allocating = .init(e.doc.gpa);
        errdefer out.deinit();
        hum.write(&out.writer, file.*) catch return error.SceneError;
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    pub fn dirty(e: Edit) bool {
        return e.doc.isDataDirty(e.path);
    }

    /// Writes the file where the game reads it; the clips retargeted with it are baked again.
    pub fn save(e: Edit) Error!void {
        return e.doc.saveData(e.path);
    }

    fn begin(e: Edit) Error!Tx {
        if (e.doc.mode != .edit) return error.NotInEditMode;
        const s = try e.set();
        const file = try e.value();
        return .{ .doc = e.doc, .path = e.path, .set = s, .file = file, .a = e.doc.pool.allocator(), .before = try e.doc.takeDataBefore(s, e.path), .saved = file.* };
    }

    /// Gives `role` the joint called `joint`. An entry of another role that names the joint goes: a
    /// joint plays one role.
    pub fn setJoint(e: Edit, role: Role, joint: []const u8) Error!void {
        if (joint.len == 0) return error.NotAllowed;
        var tx = try e.begin();
        errdefer tx.abort();
        var map: std.ArrayList(Entry) = .empty;
        for (tx.file.map) |en| {
            if (en.role != role and std.mem.eql(u8, en.joint, joint)) continue;
            try map.append(tx.a, en);
        }
        tx.file.map = try put(tx.a, map.items, role, joint);
        try tx.commit("Map bone");
    }

    fn commitWith(tx: *Tx, label: []const u8, names: []const []const u8, users: ?Users, change: joint_refs.Change) Error!void {
        var batch = joint_refs.Batch.init(.{ .doc = tx.doc, .dry = false });
        defer batch.deinit();
        try batch.add(.{ .set = tx.set, .path = tx.path, .before = tx.before });
        if (users) |u| {
            try batch.masks(names, &.{u.graph}, change);
            try joint_scenes.scenes(&batch, u.model, change);
        }
        if (batch.edits.items.len == 1 and batch.tabs.items.len == 0) {
            try tx.commit(label);
            return tx.doc.reportSkipped(label, batch.skipped.items);
        }
        try batch.commit(label);
        tx.doc.freeBytes(tx.before);
    }

    /// Repairs a name the rig no longer has, after a model came back with a joint renamed: every
    /// entry that names `old` names `new`, and an entry of another role that names `new` goes.
    /// `names` are the joints of the rig; `old` must not be one of them and `new` must be.
    ///
    /// `users` also renames the joint in the masks of the graph files and in the scene and prefab
    /// files that name it for the model, open tabs included. Null leaves them alone, as for the map of
    /// a clip library. When one of them changes, it and the map are written at once as one undo step
    /// (`Doc.commitFiles`).
    pub fn renameJoint(e: Edit, old: []const u8, new: []const u8, names: []const []const u8, users: ?Users) Error!void {
        if (old.len == 0 or joint_refs.has(names, old) or !joint_refs.has(names, new)) return error.NotAllowed;
        var tx = try e.begin();
        errdefer tx.abort();
        var map: std.ArrayList(Entry) = .empty;
        for (tx.file.map) |en| {
            if (std.mem.eql(u8, en.joint, new)) continue;
            var out = en;
            if (std.mem.eql(u8, en.joint, old)) out.joint = try tx.a.dupe(u8, new);
            try map.append(tx.a, out);
        }
        tx.file.map = map.items;
        try commitWith(&tx, "Rename joint", names, users, .{ .rename = .{ .old = old, .new = new } });
    }

    /// Takes a name the rig no longer has out of the map and, with `users` as for `renameJoint`,
    /// out of the masks and the scene and prefab files that name it. A field that holds one joint is
    /// left empty.
    pub fn dropJoint(e: Edit, old: []const u8, names: []const []const u8, users: ?Users) Error!void {
        if (old.len == 0 or joint_refs.has(names, old)) return error.NotAllowed;
        var tx = try e.begin();
        errdefer tx.abort();
        tx.file.map = try without(tx.a, tx.file.map, null, old);
        try commitWith(&tx, "Drop joint", names, users, .{ .drop = &.{old} });
    }

    /// The graph, scene and prefab files `dropJoint` would change beside the map: their paths
    /// separated by ", ". `skipped` gets the files that do not load, each with its reason: a drop
    /// leaves them as they are.
    pub fn jointUsers(e: Edit, o: struct { old: []const u8, names: []const []const u8, users: ?Users, buf: []u8, skipped: *[]u8 }) Error![]const u8 {
        const u = o.users orelse {
            o.skipped.* = o.skipped.*[0..0];
            return "";
        };
        var batch = joint_refs.Batch.init(.{ .doc = e.doc, .dry = true });
        defer batch.deinit();
        try batch.masks(o.names, &.{u.graph}, .{ .drop = &.{o.old} });
        try joint_scenes.scenes(&batch, u.model, .{ .drop = &.{o.old} });
        o.skipped.* = o.skipped.*[0..batch.listSkipped(o.skipped.*).len];
        return batch.list(o.buf);
    }

    /// Leaves `role` without a joint. `names` are the joints of the rig: when the guess would fill
    /// the role, the file gets an entry with an empty joint to say it has none.
    pub fn clear(e: Edit, role: Role, names: []const []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        var map = try without(tx.a, tx.file.map, role, null);
        if (tx.file.guess and hum.guess(names).map.joint(role) != null) map = try put(tx.a, map, role, "");
        tx.file.map = map;
        try tx.commit("Clear bone");
    }

    pub fn useGuess(e: Edit, role: Role, names: []const []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const guessed: ?[]const u8 = if (hum.guess(names).map.joint(role)) |j| names[j] else null;
        var map = try without(tx.a, tx.file.map, role, guessed);
        if (!tx.file.guess) if (guessed) |name| {
            map = try put(tx.a, map, role, name);
        };
        tx.file.map = map;
        try tx.commit("Use guessed bone");
    }

    pub fn useGuessAll(e: Edit) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        tx.file.map = &.{};
        tx.file.guess = true;
        try tx.commit("Use guessed bones");
    }

    pub fn setGuess(e: Edit, on: bool) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        tx.file.guess = on;
        try tx.commit("Edit bone map");
    }

    pub fn setRetarget(e: Edit, mode: hum.Retarget) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        tx.file.retarget = mode;
        try tx.commit("Edit bone map");
    }

    pub fn setKeepTranslation(e: Edit, role: Role, on: bool) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        var keep: std.ArrayList(Role) = .empty;
        var placed = !on;
        for (tx.file.keep_translation) |r| {
            if (r == role) continue;
            if (!placed and @backingInt(r) > @backingInt(role)) {
                try keep.append(tx.a, role);
                placed = true;
            }
            try keep.append(tx.a, r);
        }
        if (!placed) try keep.append(tx.a, role);
        tx.file.keep_translation = keep.items;
        try tx.commit("Keep translation");
    }

    /// The factor on the translation of the hips; null takes the ratio of the hips heights.
    pub fn setHipsScale(e: Edit, scale: ?f32) Error!void {
        if (scale) |s| if (!std.math.isFinite(s) or s <= 0) return error.NotAllowed;
        var tx = try e.begin();
        errdefer tx.abort();
        tx.file.hips_scale = scale;
        try tx.commit("Hips scale");
    }
};
