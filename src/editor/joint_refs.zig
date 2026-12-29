//! The files that name a bone or a joint, and the change a rename or a delete makes to them: the
//! masks of `.animgraph` files here, and the clip tracks and the bone maps in `skel2d_edit` and
//! `bonemap_edit`. A `Batch` collects the files one change touches and writes them as one undo step
//! (`Doc.commitFiles`).
//!
//! Which files belong to a rig. A file the caller names (the clips and the graph of an entity that
//! uses the rig) always does. Any other file of the folder does when every name in it is a name the
//! rig had before the change, so the files of another rig stay as they are.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const graph = @import("../anim/graph.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Doc = doc_mod.Doc;
const Error = doc_mod.Error;

pub const Change = union(enum) {
    rename: struct { old: []const u8, new: []const u8 },
    drop: []const []const u8,

    pub fn hits(c: Change, name: []const u8) bool {
        return switch (c) {
            .rename => |r| std.mem.eql(u8, r.old, name),
            .drop => |gone| has(gone, name),
        };
    }
};

pub fn has(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

pub const Batch = struct {
    doc: *Doc,
    arena: std.heap.ArenaAllocator,
    /// Only find the files: nothing is changed, and `commit` must not be called.
    dry: bool = false,
    edits: std.ArrayList(doc_mod.FileEdit) = .empty,
    tabs: std.ArrayList(doc_mod.TabEdit) = .empty,
    skipped: std.ArrayList(doc_mod.Skipped) = .empty,
    owned: std.ArrayList(doc_mod.Bytes) = .empty,
    graphs: std.ArrayList(struct { live: *graph.Graph, saved: graph.Graph }) = .empty,
    done: bool = false,

    pub fn init(o: struct { doc: *Doc, dry: bool }) Batch {
        return .{ .doc = o.doc, .arena = .init(o.doc.gpa), .dry = o.dry };
    }

    /// Frees the batch. The graphs it changed go back to what they were unless `commit` succeeded.
    pub fn deinit(b: *Batch) void {
        if (!b.done) for (b.graphs.items) |g| {
            g.live.* = g.saved;
        };
        for (b.owned.items) |bytes| b.doc.freeBytes(bytes);
        b.arena.deinit();
    }

    pub fn scratch(b: *Batch) Allocator {
        return b.arena.allocator();
    }

    /// Adds a file. The strings and bytes of `edit` must live until `commit`.
    pub fn add(b: *Batch, edit: doc_mod.FileEdit) Error!void {
        try b.edits.append(b.scratch(), edit);
    }

    pub fn commit(b: *Batch, label: []const u8) Error!void {
        try b.doc.commitFiles(.{ .edits = b.edits.items, .tabs = b.tabs.items, .skipped = b.skipped.items, .label = label });
        b.done = true;
    }

    /// Notes a file that does not load, with the first line of `why` (a diagnostic) without the
    /// file's own name in front. The file stays as it is; `commit` and `listSkipped` name it.
    pub fn skip(b: *Batch, path: []const u8, why: []const u8) Error!void {
        var line = why[0 .. std.mem.findScalar(u8, why, '\n') orelse why.len];
        if (std.mem.startsWith(u8, line, path) and line.len > path.len and line[path.len] == ':') line = std.mem.trimStart(u8, line[path.len + 1 ..], " ");
        try b.skipped.append(b.scratch(), .{ .path = try b.scratch().dupe(u8, path), .why = try b.scratch().dupe(u8, line) });
    }

    /// The skipped files, each with its reason, separated by ", ".
    pub fn listSkipped(b: *const Batch, buf: []u8) []const u8 {
        var w = std.Io.Writer.fixed(buf);
        for (b.skipped.items, 0..) |s, i| w.print("{s}{s} ({s})", .{ if (i == 0) "" else ", ", s.path, s.why }) catch break;
        return w.buffered();
    }

    /// The paths of the files, separated by ", ".
    pub fn list(b: *const Batch, buf: []u8) []const u8 {
        var w = std.Io.Writer.fixed(buf);
        for (b.edits.items, 0..) |e, i| w.print("{s}{s}", .{ if (i == 0) "" else ", ", e.path }) catch break;
        return w.buffered();
    }

    /// The paths to look at: `named` first, then the files of the folder `root` that end in `ext`.
    pub fn candidates(b: *Batch, root: []const u8, ext: []const u8, named: []const []const u8) Error![]const []const u8 {
        const a = b.scratch();
        var out: std.ArrayList([]const u8) = .empty;
        for (named) |p| {
            if (p.len > 0 and !has(out.items, p)) try out.append(a, try a.dupe(u8, p));
        }
        var files: std.ArrayList([]u8) = .empty;
        fileio.listFiles(a, root, ext, &files) catch |err| b.doc.opts.console.err("cannot list the {s} files: {s}", .{ ext, @errorName(err) });
        for (files.items) |p| {
            if (!has(out.items, p)) try out.append(a, p);
        }
        return out.items;
    }

    /// Applies `change` to the masks of the graph files that name a joint it hits. `known` are the
    /// names the rig had before the change, `named` the graphs that belong to the rig for certain.
    pub fn masks(b: *Batch, known: []const []const u8, named: []const []const u8, change: Change) Error!void {
        const doc = b.doc;
        const sets = doc.dataSets();
        const set = doc.graph_set;
        const paths = try b.candidates(doc.dataRoot(sets[set]), data_files.animgraph, named);
        for (paths) |path| {
            var diag: scene.Diag = .{};
            const g = doc.graphs.get(path, &diag) catch {
                try b.skip(path, diag.message());
                continue;
            };
            var hit = false;
            var fits = true;
            for (g.masks) |mk| for (mk.joints) |j| {
                if (change.hits(j)) hit = true else if (!has(known, j)) fits = false;
            };
            if (!hit or !(fits or has(named, path))) continue;
            if (b.dry) {
                try b.add(.{ .set = set, .path = path });
                continue;
            }
            const before = try doc.takeDataBefore(set, path);
            b.owned.append(b.scratch(), before) catch {
                doc.freeBytes(before);
                return error.OutOfMemory;
            };
            try b.graphs.append(b.scratch(), .{ .live = g, .saved = g.* });
            const pool = doc.pool.allocator();
            const ms = try pool.dupe(graph.Mask, g.masks);
            for (ms) |*mk| {
                var joints: std.ArrayList([]const u8) = .empty;
                for (mk.joints) |j| {
                    const name = switch (change) {
                        .rename => |r| if (std.mem.eql(u8, j, r.old)) r.new else j,
                        .drop => if (change.hits(j)) continue else j,
                    };
                    if (!has(joints.items, name)) try joints.append(pool, try pool.dupe(u8, name));
                }
                mk.joints = joints.items;
            }
            g.masks = ms;
            try b.add(.{ .set = set, .path = path, .before = before });
        }
    }
};
