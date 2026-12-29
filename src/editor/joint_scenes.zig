//! The joint names scene and prefab files store, and the change a rename or a drop of a joint of one
//! model makes to them. A component field names a joint when its hint is `.pick = .{ .joint = ... }`:
//! `JointAttachment.joint`, `IkRig.hips` and the `root`, `mid`, `tip` and `joints` of each of its
//! constraints, and any field a game's own component gives that hint.
//!
//! `scenes` goes through every `.scene` file of the source folder and the scene text every open tab
//! holds in memory. A field is changed when it names the joint and belongs to the model: the model
//! of the entity itself, or of the entity the field's hint points at (`model_of`), with prefabs and
//! their overrides resolved. Only the name changes in the text; the rest of the file keeps its bytes.
//! A drop leaves a single name empty and takes the name out of a list. A file that does not load is
//! left as it is and noted in the batch (`Batch.skip`), so the step names it with its error.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fields = @import("fields.zig");
const fileio = @import("../fileio.zig");
const joint_refs = @import("joint_refs.zig");
const Mesh3D = @import("../render3d/components.zig").Mesh3D;
const parse = @import("../scene/parse.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const Node = Zoir.Node.Index;
const Error = doc_mod.Error;
const Field = scene.Field;

const Splice = struct { start: usize, end: usize, text: []const u8 };

const Who = union(enum) {
    entity: struct { world: *ecs.World, e: ecs.Entity },
    node: struct { t: *const scene.Template, n: *const scene.TemplateNode },
};

const Resolver = union(enum) {
    loaded: struct { world: *ecs.World, result: *const scene.LoadResult },
    template: *const scene.Template,
};

const Walk = struct {
    a: Allocator,
    reg: *const scene.Registry,
    mesh_entry: usize,
    model: []const u8,
    change: joint_refs.Change,
    ast: *const Ast,
    zoir: *const Zoir,
    res: Resolver,
    splices: std.ArrayList(Splice) = .empty,

    fn meshOf(w: *Walk, who: Who) ?[]const u8 {
        switch (who) {
            .entity => |x| {
                if (!x.world.isAlive(x.e)) return null;
                return (x.world.get(Mesh3D, x.e) orelse return null).mesh;
            },
            .node => |x| {
                const data = x.n.find(w.mesh_entry) orelse return null;
                const mesh: *const Mesh3D = @ptrCast(@alignCast(data.ptr));
                return mesh.mesh;
            },
        }
    }

    fn targetMesh(w: *Walk, who: Who, entry: usize, offset: usize) ?[]const u8 {
        switch (who) {
            .entity => |x| {
                const bytes = x.world.componentBytes(x.e, w.reg.ids[entry]) orelse return null;
                if (offset + @sizeOf(ecs.Entity) > bytes.len) return null;
                const target = std.mem.bytesToValue(ecs.Entity, bytes[offset..][0..@sizeOf(ecs.Entity)]);
                if (target.isNull()) return null;
                return w.meshOf(.{ .entity = .{ .world = x.world, .e = target } });
            },
            .node => |x| {
                for (x.n.fixups) |f| {
                    if (f.entry == entry and f.offset == offset and f.target < x.t.nodes.len) return w.meshOf(.{ .node = .{ .t = x.t, .n = &x.t.nodes[f.target] } });
                }
                return null;
            },
        }
    }

    fn range(w: *Walk, node: Node) [2]usize {
        const an = node.getAstNode(w.zoir);
        const last = w.ast.lastToken(an);
        return .{ w.ast.tokenStart(w.ast.firstToken(an)), w.ast.tokenStart(last) + w.ast.tokenSlice(last).len };
    }

    fn quoted(w: *Walk, out: *std.Io.Writer.Allocating, name: []const u8) Error!void {
        _ = w;
        out.writer.print("\"{f}\"", .{std.zig.fmtString(name)}) catch return error.OutOfMemory;
    }

    fn replace(w: *Walk, node: Node, text: []const u8) Error!void {
        const r = w.range(node);
        try w.splices.append(w.a, .{ .start = r[0], .end = r[1], .text = text });
    }

    fn single(w: *Walk, node: Node) Error!void {
        const name = switch (node.get(w.zoir)) {
            .string_literal => |s| s,
            else => return,
        };
        if (!w.change.hits(name)) return;
        var out: std.Io.Writer.Allocating = .init(w.a);
        try w.quoted(&out, switch (w.change) {
            .rename => |r| r.new,
            .drop => "",
        });
        try w.replace(node, out.written());
    }

    fn list(w: *Walk, node: Node) Error!void {
        const items = switch (node.get(w.zoir)) {
            .array_literal => |r| r,
            else => return,
        };
        var hit = false;
        var out: std.Io.Writer.Allocating = .init(w.a);
        var n: usize = 0;
        for (0..items.len) |i| {
            const name = switch (items.at(@intCast(i)).get(w.zoir)) {
                .string_literal => |s| s,
                else => return,
            };
            var keep = name;
            if (w.change.hits(name)) {
                hit = true;
                switch (w.change) {
                    .rename => |r| keep = r.new,
                    .drop => continue,
                }
            }
            out.writer.writeAll(if (n == 0) ".{ " else ", ") catch return error.OutOfMemory;
            try w.quoted(&out, keep);
            n += 1;
        }
        if (!hit) return;
        out.writer.writeAll(if (n == 0) ".{}" else " }") catch return error.OutOfMemory;
        try w.replace(node, out.written());
    }

    fn structure(w: *Walk, o: struct { who: Who, entry: usize, desc: *const Field, node: Node, top: bool }) Error!void {
        const lit = switch (o.node.get(w.zoir)) {
            .struct_literal => |s| s,
            else => return,
        };
        for (lit.names, 0..) |nm, i| {
            const value = lit.vals.at(@intCast(i));
            const f = for (o.desc.fields) |*x| {
                if (std.mem.eql(u8, x.name, nm.get(w.zoir))) break x;
            } else continue;
            if (f.hint.pick) |pick| if (pick == .joint) {
                const of = pick.joint.model_of;
                const mesh = if (of.len == 0)
                    w.meshOf(o.who)
                else if (o.top)
                    w.targetMesh(o.who, o.entry, (fields.locate(o.desc, of) orelse continue).offset)
                else
                    null;
                if (!std.mem.eql(u8, mesh orelse continue, w.model)) continue;
                if (f.kind == .string) try w.single(value) else try w.list(value);
                continue;
            };
            switch (f.kind) {
                .@"struct" => try w.structure(.{ .who = o.who, .entry = o.entry, .desc = f, .node = value, .top = false }),
                .slice, .array, .list => {
                    const elem = f.elem orelse continue;
                    if (elem.kind != .@"struct") continue;
                    const items = switch (value.get(w.zoir)) {
                        .array_literal => |r| r,
                        else => continue,
                    };
                    for (0..items.len) |k| try w.structure(.{ .who = o.who, .entry = o.entry, .desc = elem, .node = items.at(@intCast(k)), .top = false });
                },
                else => {},
            }
        }
    }

    fn components(w: *Walk, who: Who, node: Node) Error!void {
        const lit = switch (node.get(w.zoir)) {
            .struct_literal => |s| s,
            else => return,
        };
        for (lit.names, 0..) |nm, i| {
            for (w.reg.entries, 0..) |*en, entry| {
                if (std.mem.eql(u8, en.name, nm.get(w.zoir))) try w.structure(.{ .who = who, .entry = entry, .desc = &en.fields, .node = lit.vals.at(@intCast(i)), .top = true });
            }
        }
    }

    fn number(w: *Walk, node: Node) ?u32 {
        return switch (node.get(w.zoir)) {
            .int_literal => |v| switch (v) {
                .small => |x| std.math.cast(u32, x),
                .big => null,
            },
            else => null,
        };
    }

    fn keyOf(w: *Walk, node: Node, out: *std.ArrayList(u32)) Error!bool {
        if (w.number(node)) |one| {
            try out.append(w.a, one);
            return true;
        }
        const items = switch (node.get(w.zoir)) {
            .array_literal => |r| r,
            else => return false,
        };
        for (0..items.len) |i| try out.append(w.a, w.number(items.at(@intCast(i))) orelse return false);
        return true;
    }

    fn nodeAt(t: *const scene.Template, key: []const u32) ?Who {
        for (t.nodes) |*n| if (std.mem.eql(u32, n.key, key)) return .{ .node = .{ .t = t, .n = n } };
        return null;
    }

    const Parts = struct { id: ?Node = null, local: ?Node = null, comps: ?Node = null, children: ?Node = null };

    fn parts(w: *Walk, node: Node) ?Parts {
        const lit = switch (node.get(w.zoir)) {
            .struct_literal => |s| s,
            else => return null,
        };
        var p: Parts = .{};
        for (lit.names, 0..) |nm, i| {
            const key = nm.get(w.zoir);
            const value = lit.vals.at(@intCast(i));
            if (std.mem.eql(u8, key, "id")) p.id = value;
            if (std.mem.eql(u8, key, "local")) p.local = value;
            if (std.mem.eql(u8, key, "components")) p.comps = value;
            if (std.mem.eql(u8, key, "children")) p.children = value;
        }
        return p;
    }

    fn block(w: *Walk, o: struct { node: Node, single_entity: bool }) Error!void {
        const p = w.parts(o.node) orelse return;
        var base: std.ArrayList(u32) = .empty;
        const who: ?Who = switch (w.res) {
            .loaded => |x| if (p.id) |id| if (x.result.find(w.number(id) orelse return)) |e| Who{ .entity = .{ .world = x.world, .e = e } } else null else null,
            .template => |t| if (o.single_entity) Who{ .node = .{ .t = t, .n = t.root() } } else blk: {
                if (!try w.keyOf(p.local orelse p.id orelse return, &base)) return;
                break :blk nodeAt(t, base.items);
            },
        };
        if (who) |x| if (p.comps) |c| try w.components(x, c);
        const kids = switch ((p.children orelse return).get(w.zoir)) {
            .array_literal => |r| r,
            else => return,
        };
        for (0..kids.len) |i| {
            const kp = w.parts(kids.at(@intCast(i))) orelse continue;
            const comps = kp.comps orelse continue;
            const kid: ?Who = switch (w.res) {
                .loaded => |x| if (kp.id) |id| if (x.result.find(w.number(id) orelse continue)) |e| Who{ .entity = .{ .world = x.world, .e = e } } else null else null,
                .template => |t| blk: {
                    var path: std.ArrayList(u32) = .empty;
                    if (!try w.keyOf(kp.local orelse continue, &path)) continue;
                    var full: std.ArrayList(u32) = .empty;
                    try full.appendSlice(w.a, base.items);
                    try full.appendSlice(w.a, path.items);
                    break :blk nodeAt(t, full.items) orelse nodeAt(t, path.items);
                },
            };
            if (kid) |x| try w.components(x, comps);
        }
    }

    fn file(w: *Walk) Error!void {
        const root = switch (Node.root.get(w.zoir)) {
            .struct_literal => |s| s,
            else => return,
        };
        for (root.names, 0..) |nm, i| {
            if (!std.mem.eql(u8, nm.get(w.zoir), "entities")) continue;
            const items = switch (root.vals.at(@intCast(i)).get(w.zoir)) {
                .array_literal => |r| r,
                else => return,
            };
            for (0..items.len) |k| try w.block(.{ .node = items.at(@intCast(k)), .single_entity = false });
            return;
        }
        try w.block(.{ .node = .root, .single_entity = true });
    }
};

const Setup = struct {
    batch: *joint_refs.Batch,
    doc: *doc_mod.Doc,
    a: Allocator,
    mesh_entry: usize,
    model: []const u8,
    change: joint_refs.Change,

    fn failed(s: *const Setup, path: []const u8, err: anyerror, diag: *const scene.Diag) Error!?[]const u8 {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        try s.batch.skip(path, if (diag.message().len > 0) diag.message() else @errorName(err));
        return null;
    }

    fn changed(s: *const Setup, path: []const u8, bytes: [:0]const u8) Error!?[]const u8 {
        const gpa = s.doc.gpa;
        var diag: scene.Diag = .{};
        var parsed = parse.parse(gpa, path, bytes, &diag) catch |err| return s.failed(path, err, &diag);
        defer parsed.deinit(gpa);
        const ast = parsed.ast;
        const zoir = parsed.zoir;

        const game = s.doc.refs().prefabs;
        var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = game.reg, .source = game.source });
        prefabs.quiet = true;
        defer prefabs.deinit();
        var walk: Walk = .{ .a = s.a, .reg = s.doc.reg, .mesh_entry = s.mesh_entry, .model = s.model, .change = s.change, .ast = &ast, .zoir = &zoir, .res = undefined };
        if (scene.fileKind(gpa, bytes) == .prefab) {
            walk.res = .{ .template = prefabs.get(path, &diag) catch |err| return s.failed(path, err, &diag) };
            try walk.file();
        } else {
            const world = gpa.create(ecs.World) catch return error.OutOfMemory;
            defer gpa.destroy(world);
            world.* = ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null }) catch return error.OutOfMemory;
            defer world.deinit();
            var loaded = scene.loadBytes(world, &prefabs, path, bytes, .{ .diag = &diag, .stale_ok = true }) catch |err| return s.failed(path, err, &diag);
            defer loaded.deinit();
            walk.res = .{ .loaded = .{ .world = world, .result = &loaded } };
            try walk.file();
        }
        if (walk.splices.items.len == 0) return null;
        std.mem.sort(Splice, walk.splices.items, {}, struct {
            fn before(_: void, x: Splice, y: Splice) bool {
                return x.start < y.start;
            }
        }.before);
        var out: std.ArrayList(u8) = .empty;
        var at: usize = 0;
        for (walk.splices.items) |sp| {
            try out.appendSlice(s.a, bytes[at..sp.start]);
            try out.appendSlice(s.a, sp.text);
            at = sp.end;
        }
        try out.appendSlice(s.a, bytes[at..]);
        return out.items;
    }
};

/// Applies `change` to the joint names of the model `model` (the path a `Mesh3D.mesh` gives it) in the
/// scene and prefab files and in the open tabs, and adds what changed to the batch.
pub fn scenes(b: *joint_refs.Batch, model: []const u8, change: joint_refs.Change) Error!void {
    const doc = b.doc;
    const a = b.scratch();
    const setup: Setup = .{ .batch = b, .doc = doc, .a = a, .mesh_entry = doc.reg.indexOf(Mesh3D) orelse return, .model = model, .change = change };

    var files: std.ArrayList([]u8) = .empty;
    fileio.listFiles(a, doc.opts.source_dir, data_files.scene, &files) catch |err| doc.opts.console.err("cannot list the scenes: {s}", .{@errorName(err)});
    for (files.items) |path| {
        var buf: [1024]u8 = undefined;
        const on_disk = fileio.readFile(try doc.sourcePath(&buf, path)) orelse continue;
        defer fileio.alloc.free(on_disk);
        const text = try scene.dupeZ(a, on_disk);
        const new = try setup.changed(path, text) orelse continue;
        try b.add(.{ .set = null, .path = path, .text = new });
    }
    for (0..doc.tabCount()) |i| {
        const held = doc.tabText(i) catch continue;
        defer doc.gpa.free(held);
        const text = try scene.dupeZ(a, held);
        const new = try setup.changed(doc.tabPath(i), text) orelse continue;
        if (b.dry) {
            for (b.edits.items) |e| {
                if (e.set == null and std.mem.eql(u8, e.path, doc.tabPath(i))) break;
            } else try b.add(.{ .set = null, .path = try a.dupe(u8, doc.tabPath(i)) });
            continue;
        }
        try b.tabs.append(a, .{ .tab = i, .text = new });
    }
}
