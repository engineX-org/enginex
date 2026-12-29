//! The edits the animation graph editor makes to an `.animgraph` file. Each function is one undo step of
//! the document (`Doc.undo`), and changes the editor's copy of the file (`Doc.graphs`), never the copy a
//! running game loaded. `Doc.saveData` writes the file as `graph_text.write` formats it.
//!
//!     const e = try anim_edit.Edit.open(&doc, "anim/hero.animgraph");
//!     const idle = try e.addState(root_machine, "idle", .{ 0, 0 });
//!     try e.setEntry(root_machine, idle);
//!
//! Nodes are named by their id in the file, transitions by their machine's id and their index in it.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const graph = @import("../anim/graph.zig");
const graph_text = @import("../anim/graph_text.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
const Graph = graph.Graph;
const Node = graph.Node;

pub const Error = doc_mod.Error || error{
    /// No node with this id, or it is not of the kind the edit is for.
    NoSuchNode,
    /// The index is past the end of the list the edit names.
    NoSuchItem,
    /// The graph would be left without something it must keep, or the name is taken.
    NotAllowed,
};

pub const MotionKind = enum { clip, blend1d, blend2d, machine };

const state_offset: f32 = 200;

fn dupeStr(a: Allocator, s: []const u8) Error![]const u8 {
    return a.dupe(u8, s) catch error.OutOfMemory;
}

fn appended(a: Allocator, T: type, s: []const T, v: T) Error![]T {
    const out = a.alloc(T, s.len + 1) catch return error.OutOfMemory;
    @memcpy(out[0..s.len], s);
    out[s.len] = v;
    return out;
}

fn without(a: Allocator, T: type, s: []const T, index: usize) Error![]T {
    const out = a.alloc(T, s.len - 1) catch return error.OutOfMemory;
    @memcpy(out[0..index], s[0..index]);
    @memcpy(out[index..], s[index + 1 ..]);
    return out;
}

fn copied(a: Allocator, T: type, s: []const T) Error![]T {
    return a.dupe(T, s) catch error.OutOfMemory;
}

pub fn find(g: *const Graph, id: u32) ?usize {
    for (g.nodes, 0..) |n, i| if (n.id == id) return i;
    return null;
}

/// The ids of the nodes a node refers to, in file order.
pub fn children(n: *const Node, out: *[64]u32) []const u32 {
    var k: usize = 0;
    switch (n.kind) {
        .clip, .pose_source => {},
        .blend1d => |b| for (b.entries) |en| {
            if (k < out.len) out[k] = en.node;
            k += 1;
        },
        .blend2d => |b| for (b.entries) |en| {
            if (k < out.len) out[k] = en.node;
            k += 1;
        },
        .state => |s| {
            out[0] = s.motion;
            k = 1;
        },
        .machine => |mc| for (mc.states) |s| {
            if (k < out.len) out[k] = s;
            k += 1;
        },
        .layer => |l| {
            out[0] = l.input;
            k = 1;
        },
        .output => |o| for (o.layers) |l| {
            if (k < out.len) out[k] = l;
            k += 1;
        },
    }
    return out[0..@min(k, out.len)];
}

pub fn parentOf(g: *const Graph, id: u32) ?u32 {
    var buf: [64]u32 = undefined;
    for (g.nodes) |*n| for (children(n, &buf)) |ch| if (ch == id) return n.id;
    return null;
}

/// Marks `id` and every node below it in `in` (one flag per node of `g.nodes`).
pub fn markSubtree(g: *const Graph, id: u32, in: []bool) void {
    const i = find(g, id) orelse return;
    if (in[i]) return;
    in[i] = true;
    var buf: [64]u32 = undefined;
    for (children(&g.nodes[i], &buf)) |ch| markSubtree(g, ch, in);
}

/// A new, empty graph file in the folder of the game's graphs (`Doc.dataRoot`). `error.NotAllowed` when it exists.
pub fn createFile(doc: *Doc, path: []const u8) Error!void {
    if (!std.mem.endsWith(u8, path, data_files.animgraph) or std.mem.find(u8, path, "..") != null or path.len <= data_files.animgraph.len) return error.BadPath;
    var buf: [1024]u8 = undefined;
    const full = doc.dataPath(&buf, doc.graph_set, path) catch return error.BadPath;
    if (fileio.readFile(full)) |old| {
        fileio.alloc.free(old);
        return error.NotAllowed;
    }
    const nodes = [_]Node{
        .{ .id = 1, .pos = .{ 400, 0 }, .kind = .{ .machine = .{ .entry = 0, .states = &.{} } } },
        .{ .id = 2, .pos = .{ 600, 0 }, .kind = .{ .layer = .{ .input = 1 } } },
        .{ .id = 3, .pos = .{ 800, 0 }, .kind = .{ .output = .{ .layers = &.{2} } } },
    };
    const g: Graph = .{ .nodes = &nodes, .output = 3, .next_id = 4 };
    var out: std.Io.Writer.Allocating = .init(doc.gpa);
    defer out.deinit();
    graph_text.write(&out.writer, &g) catch return error.SceneError;
    fileio.makeParentDirs(full);
    if (!fileio.writeFile(full, out.written())) return error.SaveFailed;
    doc.retryFailedLoads();
}

const Tx = struct {
    doc: *Doc,
    path: []const u8,
    g: *Graph,
    a: Allocator,
    before: doc_mod.Bytes,
    saved: Graph,
    own_nodes: bool = false,

    fn abort(tx: *Tx) void {
        tx.g.* = tx.saved;
        tx.doc.freeBytes(tx.before);
    }

    fn commit(tx: *Tx, label: []const u8) Error!void {
        try tx.doc.commitData(.{ .set = tx.doc.graph_set, .path = tx.path, .before = tx.before, .merge = false, .label = label });
        try tx.doc.closeEdit();
        tx.doc.freeBytes(tx.before);
    }

    fn nodes(tx: *Tx) Error![]Node {
        if (!tx.own_nodes) {
            tx.g.nodes = try copied(tx.a, Node, tx.g.nodes);
            tx.own_nodes = true;
        }
        return @constCast(tx.g.nodes);
    }

    fn node(tx: *Tx, id: u32) Error!*Node {
        const ns = try tx.nodes();
        return &ns[find(tx.g, id) orelse return error.NoSuchNode];
    }

    fn add(tx: *Tx, kind: graph.Kind, pos: [2]f32) Error!u32 {
        var id: u32 = @max(tx.g.next_id, 1);
        for (tx.g.nodes) |n| id = @max(id, n.id + 1);
        tx.g.nodes = try appended(tx.a, Node, tx.g.nodes, .{ .id = id, .kind = kind, .pos = pos });
        tx.own_nodes = true;
        tx.g.next_id = id + 1;
        return id;
    }

    fn removeMarked(tx: *Tx, gone: []const bool) Error!void {
        var keep: usize = 0;
        for (gone) |x| {
            if (!x) keep += 1;
        }
        const out = tx.a.alloc(Node, keep) catch return error.OutOfMemory;
        var k: usize = 0;
        for (tx.g.nodes, gone) |n, x| if (!x) {
            out[k] = n;
            k += 1;
        };
        tx.g.nodes = out;
        tx.own_nodes = true;
    }

    fn removeSubtree(tx: *Tx, id: u32, keep: ?u32) Error!void {
        const gone = tx.a.alloc(bool, tx.g.nodes.len) catch return error.OutOfMemory;
        @memset(gone, false);
        markSubtree(tx.g, id, gone);
        if (keep) |k| {
            const kept = tx.a.alloc(bool, tx.g.nodes.len) catch return error.OutOfMemory;
            @memset(kept, false);
            markSubtree(tx.g, k, kept);
            for (gone, kept) |*x, y| {
                if (y) x.* = false;
            }
        }
        return tx.removeMarked(gone);
    }

    fn firstNumber(tx: *Tx, skip: usize) []const u8 {
        var seen: usize = 0;
        var last: []const u8 = "";
        for (tx.g.params) |p| {
            if (p.kind != .float and p.kind != .int) continue;
            last = p.name;
            if (seen == skip) return p.name;
            seen += 1;
        }
        return last;
    }
};

pub const Edit = struct {
    doc: *Doc,
    path: []const u8,

    /// The file at `path` in the editor's copy, read on first use.
    pub fn open(doc: *Doc, path: []const u8) Error!Edit {
        const e: Edit = .{ .doc = doc, .path = path };
        _ = try e.value();
        return e;
    }

    pub fn value(e: Edit) Error!*Graph {
        _ = e.doc.dataSets();
        const bytes = try e.doc.dataBytes(e.doc.graph_set, e.path);
        return @ptrCast(@alignCast(bytes.ptr));
    }

    /// The file's text as a save writes it. The caller frees it with the document's allocator.
    pub fn text(e: Edit) Error![]u8 {
        const g = try e.value();
        var out: std.Io.Writer.Allocating = .init(e.doc.gpa);
        errdefer out.deinit();
        graph_text.write(&out.writer, g) catch return error.SceneError;
        return out.toOwnedSlice() catch error.OutOfMemory;
    }

    pub fn dirty(e: Edit) bool {
        _ = e.doc.dataSets();
        return e.doc.dataSets()[e.doc.graph_set].isDirty(e.path);
    }

    pub fn save(e: Edit) Error!void {
        try e.doc.closeEdit();
        try e.doc.saveData(e.path);
    }

    fn begin(e: Edit) Error!Tx {
        if (e.doc.mode != .edit) return error.NotInEditMode;
        try e.doc.closeEdit();
        const g = try e.value();
        return .{ .doc = e.doc, .path = e.path, .g = g, .a = e.doc.pool.allocator(), .before = try e.doc.takeDataBefore(e.doc.graph_set, e.path), .saved = g.* };
    }

    /// Adds a parameter. `error.NotAllowed` when the name is empty or taken, or the graph is full.
    pub fn addParam(e: Edit, name: []const u8, kind: graph.ParamKind) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (name.len == 0 or tx.g.params.len >= graph.max_params) return error.NotAllowed;
        for (tx.g.params) |p| if (std.mem.eql(u8, p.name, name)) return error.NotAllowed;
        tx.g.params = try appended(tx.a, graph.Param, tx.g.params, .{ .name = try dupeStr(tx.a, name), .kind = kind });
        try tx.commit("Add parameter");
    }

    /// Renames a parameter, in every blend, condition and layer that uses it too.
    pub fn renameParam(e: Edit, index: usize, name: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (index >= tx.g.params.len) return error.NoSuchItem;
        if (name.len == 0) return error.NotAllowed;
        for (tx.g.params, 0..) |p, i| if (i != index and std.mem.eql(u8, p.name, name)) return error.NotAllowed;
        const old = tx.g.params[index].name;
        const new = try dupeStr(tx.a, name);
        const ps = try copied(tx.a, graph.Param, tx.g.params);
        ps[index].name = new;
        tx.g.params = ps;
        for (try tx.nodes()) |*n| switch (n.kind) {
            .blend1d => |*b| if (std.mem.eql(u8, b.param, old)) {
                b.param = new;
            },
            .blend2d => |*b| {
                if (std.mem.eql(u8, b.x, old)) b.x = new;
                if (std.mem.eql(u8, b.y, old)) b.y = new;
            },
            .layer => |*l| if (std.mem.eql(u8, l.weight_param, old)) {
                l.weight_param = new;
            },
            .machine => |*mc| {
                const ts = try copied(tx.a, graph.Transition, mc.transitions);
                for (ts) |*t| {
                    const cs = try copied(tx.a, graph.Cond, t.conditions);
                    for (cs) |*cd| if (std.mem.eql(u8, cd.param, old)) {
                        cd.param = new;
                    };
                    t.conditions = cs;
                }
                mc.transitions = ts;
            },
            else => {},
        };
        try tx.commit("Rename parameter");
    }

    pub fn setParam(e: Edit, index: usize, kind: graph.ParamKind, default: f32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (index >= tx.g.params.len) return error.NoSuchItem;
        const ps = try copied(tx.a, graph.Param, tx.g.params);
        ps[index].kind = kind;
        ps[index].default = default;
        tx.g.params = ps;
        try tx.commit("Edit parameter");
    }

    /// Removes a parameter. What uses it keeps its name and shows as a problem.
    pub fn removeParam(e: Edit, index: usize) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (index >= tx.g.params.len) return error.NoSuchItem;
        tx.g.params = try without(tx.a, graph.Param, tx.g.params, index);
        try tx.commit("Remove parameter");
    }

    pub fn addMask(e: Edit, name: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (name.len == 0) return error.NotAllowed;
        for (tx.g.masks) |mk| if (std.mem.eql(u8, mk.name, name)) return error.NotAllowed;
        tx.g.masks = try appended(tx.a, graph.Mask, tx.g.masks, .{ .name = try dupeStr(tx.a, name), .joints = &.{} });
        try tx.commit("Add mask");
    }

    /// Renames a mask, in the layers that use it too.
    pub fn renameMask(e: Edit, index: usize, name: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (index >= tx.g.masks.len) return error.NoSuchItem;
        if (name.len == 0) return error.NotAllowed;
        for (tx.g.masks, 0..) |mk, i| if (i != index and std.mem.eql(u8, mk.name, name)) return error.NotAllowed;
        const old = tx.g.masks[index].name;
        const new = try dupeStr(tx.a, name);
        const ms = try copied(tx.a, graph.Mask, tx.g.masks);
        ms[index].name = new;
        tx.g.masks = ms;
        for (try tx.nodes()) |*n| switch (n.kind) {
            .layer => |*l| if (std.mem.eql(u8, l.mask, old)) {
                l.mask = new;
            },
            else => {},
        };
        try tx.commit("Rename mask");
    }

    pub fn removeMask(e: Edit, index: usize) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (index >= tx.g.masks.len) return error.NoSuchItem;
        tx.g.masks = try without(tx.a, graph.Mask, tx.g.masks, index);
        try tx.commit("Remove mask");
    }

    pub fn setMaskJoint(e: Edit, o: struct { index: usize, joint: []const u8, on: bool }) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (o.index >= tx.g.masks.len) return error.NoSuchItem;
        const ms = try copied(tx.a, graph.Mask, tx.g.masks);
        var at: ?usize = null;
        for (ms[o.index].joints, 0..) |j, i| if (std.mem.eql(u8, j, o.joint)) {
            at = i;
        };
        if (o.on and at == null) {
            ms[o.index].joints = try appended(tx.a, []const u8, ms[o.index].joints, try dupeStr(tx.a, o.joint));
        } else if (!o.on and at != null) {
            ms[o.index].joints = try without(tx.a, []const u8, ms[o.index].joints, at.?);
        }
        tx.g.masks = ms;
        try tx.commit("Edit mask");
    }

    pub fn setMaskChildren(e: Edit, o: struct { index: usize, with_children: bool }) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if (o.index >= tx.g.masks.len) return error.NoSuchItem;
        const ms = try copied(tx.a, graph.Mask, tx.g.masks);
        ms[o.index].children = o.with_children;
        tx.g.masks = ms;
        try tx.commit("Edit mask");
    }

    pub fn moveNode(e: Edit, id: u32, pos: [2]f32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        (try tx.node(id)).pos = pos;
        try tx.commit("Move node");
    }

    pub fn setComment(e: Edit, id: u32, comment: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        (try tx.node(id)).comment = try dupeStr(tx.a, comment);
        try tx.commit("Edit comment");
    }

    pub fn setGroup(e: Edit, id: u32, group: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        (try tx.node(id)).group = try dupeStr(tx.a, group);
        try tx.commit("Edit group");
    }

    /// Adds a state that plays a clip node of its own (no clip chosen yet) to machine `machine`, and
    /// returns the state's id. The first state of a machine is its entry state.
    pub fn addState(e: Edit, machine: u32, name: []const u8, pos: [2]f32) Error!u32 {
        var tx = try e.begin();
        errdefer tx.abort();
        if ((try tx.node(machine)).kind != .machine) return error.NoSuchNode;
        const clip = try tx.add(.{ .clip = .{ .clip = "" } }, .{ pos[0] - state_offset, pos[1] });
        const st = try tx.add(.{ .state = .{ .name = try dupeStr(tx.a, name), .motion = clip } }, pos);
        const mc = &(try tx.node(machine)).kind.machine;
        mc.states = try appended(tx.a, u32, mc.states, st);
        if (mc.states.len == 1) mc.entry = st;
        try tx.commit("Add state");
        return st;
    }

    pub fn renameState(e: Edit, id: u32, name: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(id);
        if (n.kind != .state) return error.NoSuchNode;
        n.kind.state.name = try dupeStr(tx.a, name);
        try tx.commit("Rename state");
    }

    /// Deletes a state, what it plays and every transition from or to it. When it was the entry state
    /// the machine's first remaining state is.
    pub fn deleteState(e: Edit, id: u32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        if ((try tx.node(id)).kind != .state) return error.NoSuchNode;
        if (parentOf(tx.g, id)) |pid| {
            const p = try tx.node(pid);
            if (p.kind == .machine) {
                const mc = &p.kind.machine;
                var at: usize = 0;
                for (mc.states, 0..) |s, i| if (s == id) {
                    at = i;
                };
                mc.states = try without(tx.a, u32, mc.states, at);
                var kept: std.ArrayList(graph.Transition) = .empty;
                for (mc.transitions) |t| {
                    if (t.to == id or (!t.any and t.from == id)) continue;
                    kept.append(tx.a, t) catch return error.OutOfMemory;
                }
                mc.transitions = kept.items;
                if (mc.entry == id) mc.entry = if (mc.states.len > 0) mc.states[0] else 0;
            }
        }
        try tx.removeSubtree(id, null);
        try tx.commit("Delete state");
    }

    pub fn setEntry(e: Edit, machine: u32, state: u32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(machine);
        if (n.kind != .machine) return error.NoSuchNode;
        if (std.mem.findScalar(u32, n.kind.machine.states, state) == null) return error.NoSuchNode;
        n.kind.machine.entry = state;
        try tx.commit("Set entry state");
    }

    pub fn setClip(e: Edit, id: u32, clip: graph.ClipNode) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(id);
        if (n.kind != .clip) return error.NoSuchNode;
        const evs = tx.a.alloc(graph.ClipEvent, clip.events.len) catch return error.OutOfMemory;
        for (clip.events, evs) |ev, *o| o.* = .{ .t = ev.t, .name = try dupeStr(tx.a, ev.name) };
        n.kind.clip = .{ .clip = try dupeStr(tx.a, clip.clip), .speed = clip.speed, .loop = clip.loop, .sync = try dupeStr(tx.a, clip.sync), .events = evs };
        try tx.commit("Edit clip");
    }

    /// Changes what state or layer `parent` plays to a node of `kind`. A clip that becomes a blend is
    /// the blend's first sample, a blend that changes its number of axes keeps its samples, and
    /// a clip or a blend that becomes a machine is the machine's first state. Anything else is deleted.
    pub fn setMotionKind(e: Edit, parent: u32, kind: MotionKind) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const p = try tx.node(parent);
        const old: u32 = switch (p.kind) {
            .state => |s| s.motion,
            .layer => |l| l.input,
            else => return error.NoSuchNode,
        };
        const oi = find(tx.g, old) orelse return error.NoSuchNode;
        const on = tx.g.nodes[oi];
        const same = switch (kind) {
            .clip => on.kind == .clip,
            .blend1d => on.kind == .blend1d,
            .blend2d => on.kind == .blend2d,
            .machine => on.kind == .machine,
        };
        if (same) {
            tx.abort();
            return;
        }
        var new: u32 = 0;
        var keep: ?u32 = null;
        var drop_old_node = false;
        switch (kind) {
            .clip => {
                const first: ?u32 = switch (on.kind) {
                    .blend1d => |b| if (b.entries.len > 0) b.entries[0].node else null,
                    .blend2d => |b| if (b.entries.len > 0) b.entries[0].node else null,
                    else => null,
                };
                if (first != null and find(tx.g, first.?) != null and tx.g.nodes[find(tx.g, first.?).?].kind == .clip) {
                    new = first.?;
                    keep = new;
                } else new = try tx.add(.{ .clip = .{ .clip = "" } }, on.pos);
            },
            .blend1d => {
                var entries: []const graph.Entry1 = &.{};
                switch (on.kind) {
                    .clip => {
                        entries = try appended(tx.a, graph.Entry1, entries, .{ .node = old, .at = 0 });
                        keep = old;
                    },
                    .blend2d => |b| {
                        const es = tx.a.alloc(graph.Entry1, b.entries.len) catch return error.OutOfMemory;
                        for (b.entries, es) |en, *o| o.* = .{ .node = en.node, .at = en.x };
                        entries = es;
                        drop_old_node = true;
                    },
                    else => {},
                }
                new = try tx.add(.{ .blend1d = .{ .param = tx.firstNumber(0), .entries = entries } }, on.pos);
            },
            .blend2d => {
                var entries: []const graph.Entry2 = &.{};
                switch (on.kind) {
                    .clip => {
                        entries = try appended(tx.a, graph.Entry2, entries, .{ .node = old, .x = 0, .y = 0 });
                        keep = old;
                    },
                    .blend1d => |b| {
                        const es = tx.a.alloc(graph.Entry2, b.entries.len) catch return error.OutOfMemory;
                        for (b.entries, es) |en, *o| o.* = .{ .node = en.node, .x = en.at, .y = 0 };
                        entries = es;
                        drop_old_node = true;
                    },
                    else => {},
                }
                new = try tx.add(.{ .blend2d = .{ .x = tx.firstNumber(0), .y = tx.firstNumber(1), .entries = entries } }, on.pos);
            },
            .machine => {
                const st = try tx.add(.{ .state = .{ .name = "state", .motion = old } }, .{ 0, 0 });
                new = try tx.add(.{ .machine = .{ .entry = st, .states = try appended(tx.a, u32, &.{}, st) } }, on.pos);
                keep = old;
            },
        }
        switch ((try tx.node(parent)).kind) {
            .state => |*s| s.motion = new,
            .layer => |*l| l.input = new,
            else => unreachable,
        }
        if (drop_old_node) {
            const gone = tx.a.alloc(bool, tx.g.nodes.len) catch return error.OutOfMemory;
            @memset(gone, false);
            gone[find(tx.g, old).?] = true;
            try tx.removeMarked(gone);
        } else if (keep == null or keep.? != old) {
            try tx.removeSubtree(old, keep);
        }
        try tx.commit("Change motion");
    }

    /// Sets the parameters of a blend: `x` for a `blend1d`, `x` and `y` for a `blend2d`.
    pub fn setBlendParams(e: Edit, id: u32, x: []const u8, y: []const u8) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(id);
        switch (n.kind) {
            .blend1d => |*b| b.param = try dupeStr(tx.a, x),
            .blend2d => |*b| {
                b.x = try dupeStr(tx.a, x);
                b.y = try dupeStr(tx.a, y);
            },
            else => return error.NoSuchNode,
        }
        try tx.commit("Set blend parameter");
    }

    /// Adds a sample to a blend: a new clip node playing `clip` at `x` (and `y` in a `blend2d`).
    /// Returns the sample's index.
    pub fn addSample(e: Edit, id: u32, clip: []const u8, x: f32, y: f32) Error!usize {
        var tx = try e.begin();
        errdefer tx.abort();
        const bi = find(tx.g, id) orelse return error.NoSuchNode;
        const b = tx.g.nodes[bi];
        if (b.kind != .blend1d and b.kind != .blend2d) return error.NoSuchNode;
        const count: usize = if (b.kind == .blend1d) b.kind.blend1d.entries.len else b.kind.blend2d.entries.len;
        if (count >= 64) return error.NotAllowed;
        const cn = try tx.add(.{ .clip = .{ .clip = try dupeStr(tx.a, clip) } }, .{ b.pos[0] - state_offset, b.pos[1] + 70 * @as(f32, @floatFromInt(count)) });
        switch ((try tx.node(id)).kind) {
            .blend1d => |*bl| bl.entries = try appended(tx.a, graph.Entry1, bl.entries, .{ .node = cn, .at = x }),
            .blend2d => |*bl| bl.entries = try appended(tx.a, graph.Entry2, bl.entries, .{ .node = cn, .x = x, .y = y }),
            else => unreachable,
        }
        try tx.commit("Add blend sample");
        return count;
    }

    /// Moves sample `index` of a blend to `x` (and `y` in a `blend2d`).
    pub fn moveSample(e: Edit, id: u32, index: usize, x: f32, y: f32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        switch ((try tx.node(id)).kind) {
            .blend1d => |*bl| {
                if (index >= bl.entries.len) return error.NoSuchItem;
                const es = try copied(tx.a, graph.Entry1, bl.entries);
                es[index].at = x;
                bl.entries = es;
            },
            .blend2d => |*bl| {
                if (index >= bl.entries.len) return error.NoSuchItem;
                const es = try copied(tx.a, graph.Entry2, bl.entries);
                es[index].x = x;
                es[index].y = y;
                bl.entries = es;
            },
            else => return error.NoSuchNode,
        }
        try tx.commit("Move blend sample");
    }

    /// Removes sample `index` of a blend and the node it plays.
    pub fn removeSample(e: Edit, id: u32, index: usize) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        var child: u32 = 0;
        switch ((try tx.node(id)).kind) {
            .blend1d => |*bl| {
                if (index >= bl.entries.len) return error.NoSuchItem;
                child = bl.entries[index].node;
                bl.entries = try without(tx.a, graph.Entry1, bl.entries, index);
            },
            .blend2d => |*bl| {
                if (index >= bl.entries.len) return error.NoSuchItem;
                child = bl.entries[index].node;
                bl.entries = try without(tx.a, graph.Entry2, bl.entries, index);
            },
            else => return error.NoSuchNode,
        }
        try tx.removeSubtree(child, null);
        try tx.commit("Remove blend sample");
    }

    /// Adds a transition to state `to` of machine `machine`, from state `from` or, when `from` is null,
    /// from the machine's any state. Returns its index.
    pub fn addTransition(e: Edit, machine: u32, from: ?u32, to: u32) Error!usize {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(machine);
        if (n.kind != .machine) return error.NoSuchNode;
        const mc = &n.kind.machine;
        if (from != null and from.? == to) return error.NotAllowed;
        if (std.mem.findScalar(u32, mc.states, to) == null) return error.NoSuchNode;
        if (from != null and std.mem.findScalar(u32, mc.states, from.?) == null) return error.NoSuchNode;
        mc.transitions = try appended(tx.a, graph.Transition, mc.transitions, .{ .from = from orelse 0, .any = from == null, .to = to });
        try tx.commit("Add transition");
        return mc.transitions.len - 1;
    }

    pub fn setTransition(e: Edit, machine: u32, index: usize, t: graph.Transition) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(machine);
        if (n.kind != .machine) return error.NoSuchNode;
        const mc = &n.kind.machine;
        if (index >= mc.transitions.len) return error.NoSuchItem;
        const ts = try copied(tx.a, graph.Transition, mc.transitions);
        const cs = tx.a.alloc(graph.Cond, t.conditions.len) catch return error.OutOfMemory;
        for (t.conditions, cs) |cd, *o| o.* = .{ .param = try dupeStr(tx.a, cd.param), .op = cd.op, .value = cd.value };
        ts[index] = t;
        ts[index].conditions = cs;
        mc.transitions = ts;
        try tx.commit("Edit transition");
    }

    pub fn removeTransition(e: Edit, machine: u32, index: usize) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(machine);
        if (n.kind != .machine) return error.NoSuchNode;
        const mc = &n.kind.machine;
        if (index >= mc.transitions.len) return error.NoSuchItem;
        mc.transitions = try without(tx.a, graph.Transition, mc.transitions, index);
        try tx.commit("Remove transition");
    }

    /// Adds a layer on top of the others, playing a clip node of its own. Returns the layer's id.
    pub fn addLayer(e: Edit) Error!u32 {
        var tx = try e.begin();
        errdefer tx.abort();
        const oi = find(tx.g, tx.g.output) orelse return error.NoSuchNode;
        if (tx.g.nodes[oi].kind != .output) return error.NoSuchNode;
        const count = tx.g.nodes[oi].kind.output.layers.len;
        if (count >= graph.max_layers) return error.NotAllowed;
        const base = tx.g.nodes[oi].pos;
        const y = base[1] + 200 * @as(f32, @floatFromInt(count));
        const clip = try tx.add(.{ .clip = .{ .clip = "" } }, .{ base[0] - 2 * state_offset, y });
        const layer = try tx.add(.{ .layer = .{ .input = clip } }, .{ base[0] - state_offset, y });
        const out = &(try tx.node(tx.g.output)).kind.output;
        out.layers = try appended(tx.a, u32, out.layers, layer);
        try tx.commit("Add layer");
        return layer;
    }

    /// Removes a layer and what it plays. The output keeps at least one layer.
    pub fn removeLayer(e: Edit, id: u32) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const on = try tx.node(tx.g.output);
        if (on.kind != .output) return error.NoSuchNode;
        const out = &on.kind.output;
        const at = std.mem.findScalar(u32, out.layers, id) orelse return error.NoSuchNode;
        if (out.layers.len < 2) return error.NotAllowed;
        out.layers = try without(tx.a, u32, out.layers, at);
        try tx.removeSubtree(id, null);
        try tx.commit("Remove layer");
    }

    /// Replaces a layer's weight, weight parameter, mask and additive switch. Its input stays.
    pub fn setLayer(e: Edit, id: u32, layer: graph.LayerNode) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const n = try tx.node(id);
        if (n.kind != .layer) return error.NoSuchNode;
        n.kind.layer = .{ .input = n.kind.layer.input, .weight = layer.weight, .weight_param = try dupeStr(tx.a, layer.weight_param), .mask = try dupeStr(tx.a, layer.mask), .additive = layer.additive };
        try tx.commit("Edit layer");
    }

    /// Moves a layer one place towards the base (`up`) or away from it.
    pub fn moveLayer(e: Edit, o: struct { id: u32, up: bool }) Error!void {
        var tx = try e.begin();
        errdefer tx.abort();
        const on = try tx.node(tx.g.output);
        if (on.kind != .output) return error.NoSuchNode;
        const ls = try copied(tx.a, u32, on.kind.output.layers);
        const at = std.mem.findScalar(u32, ls, o.id) orelse return error.NoSuchNode;
        const other = if (o.up) (if (at == 0) return error.NotAllowed else at - 1) else (if (at + 1 >= ls.len) return error.NotAllowed else at + 1);
        std.mem.swap(u32, &ls[at], &ls[other]);
        on.kind.output.layers = ls;
        try tx.commit("Move layer");
    }
};
