//! The clip names scene and prefab files store for a sprite sheet, and the change a rename of its
//! clips makes to them. A `SpriteAnimator2D` block names a clip of the sheet when the animator it
//! describes plays that sheet: the block's own `.sheet`, or the one the prefab of its instance gives
//! the animator when the block only overrides `.clip`.
//!
//! `scenes` goes through every `.scene` file of the source folder and the scene text every open tab
//! holds in memory, with prefabs and their overrides resolved the way the loader resolves them. Only
//! the name changes in the text; the rest of the file keeps its bytes. A file that does not load is
//! left as it is and noted in the batch (`Batch.skip`), so the step names it with its error.
const data_files = @import("../data_files.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const joint_refs = @import("joint_refs.zig");
const parse = @import("../scene/parse.zig");
const scene = @import("../scene/scene.zig");
const SpriteAnimator2D = @import("../anim/sprite_anim.zig").SpriteAnimator2D;
const std = @import("std");

const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const Node = Zoir.Node.Index;
const Error = doc_mod.Error;

pub const Rename = struct { old: []const u8, new: []const u8 };

const Splice = struct { start: usize, end: usize, text: []const u8 };

const Who = union(enum) {
    entity: struct { world: *ecs.World, e: ecs.Entity },
    node: *const scene.TemplateNode,
};

const Resolver = union(enum) {
    loaded: struct { world: *ecs.World, result: *const scene.LoadResult },
    template: *const scene.Template,
};

const Parts = struct { id: ?Node = null, local: ?Node = null, comps: ?Node = null, children: ?Node = null };

const Walk = struct {
    a: Allocator,
    entry: usize,
    block_name: []const u8,
    sheet: []const u8,
    renames: []const Rename,
    ast: *const Ast,
    zoir: *const Zoir,
    res: Resolver,
    splices: std.ArrayList(Splice) = .empty,

    fn sheetOf(w: *Walk, who: Who) ?[]const u8 {
        switch (who) {
            .entity => |x| {
                if (!x.world.isAlive(x.e)) return null;
                return (x.world.get(SpriteAnimator2D, x.e) orelse return null).sheet;
            },
            .node => |n| {
                const data = n.find(w.entry) orelse return null;
                const animator: *const SpriteAnimator2D = @ptrCast(@alignCast(data.ptr));
                return animator.sheet;
            },
        }
    }

    fn components(w: *Walk, who: Who, node: Node) Error!void {
        const lit = switch (node.get(w.zoir)) {
            .struct_literal => |s| s,
            else => return,
        };
        for (lit.names, 0..) |nm, i| {
            if (!std.mem.eql(u8, nm.get(w.zoir), w.block_name)) continue;
            const animator = switch (lit.vals.at(@intCast(i)).get(w.zoir)) {
                .struct_literal => |s| s,
                else => return,
            };
            for (animator.names, 0..) |field, k| {
                if (!std.mem.eql(u8, field.get(w.zoir), "clip")) continue;
                const value = animator.vals.at(@intCast(k));
                const played = switch (value.get(w.zoir)) {
                    .string_literal => |s| s,
                    else => return,
                };
                const to = for (w.renames) |r| {
                    if (std.mem.eql(u8, r.old, played)) break r.new;
                } else return;
                if (!std.mem.eql(u8, w.sheetOf(who) orelse return, w.sheet)) return;
                var out: std.Io.Writer.Allocating = .init(w.a);
                out.writer.print("\"{f}\"", .{std.zig.fmtString(to)}) catch return error.OutOfMemory;
                const an = value.getAstNode(w.zoir);
                const last = w.ast.lastToken(an);
                try w.splices.append(w.a, .{ .start = w.ast.tokenStart(w.ast.firstToken(an)), .end = w.ast.tokenStart(last) + w.ast.tokenSlice(last).len, .text = out.written() });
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
        for (t.nodes) |*n| if (std.mem.eql(u32, n.key, key)) return .{ .node = n };
        return null;
    }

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
            .template => |t| if (o.single_entity) Who{ .node = t.root() } else found: {
                if (!try w.keyOf(p.local orelse p.id orelse return, &base)) return;
                break :found nodeAt(t, base.items);
            },
        };
        if (who) |x| if (p.comps) |comps| try w.components(x, comps);
        const kids = switch ((p.children orelse return).get(w.zoir)) {
            .array_literal => |r| r,
            else => return,
        };
        for (0..kids.len) |i| {
            const kp = w.parts(kids.at(@intCast(i))) orelse continue;
            const comps = kp.comps orelse continue;
            const kid: ?Who = switch (w.res) {
                .loaded => |x| if (kp.id) |id| if (x.result.find(w.number(id) orelse continue)) |e| Who{ .entity = .{ .world = x.world, .e = e } } else null else null,
                .template => |t| found: {
                    var path: std.ArrayList(u32) = .empty;
                    if (!try w.keyOf(kp.local orelse continue, &path)) continue;
                    var full: std.ArrayList(u32) = .empty;
                    try full.appendSlice(w.a, base.items);
                    try full.appendSlice(w.a, path.items);
                    break :found nodeAt(t, full.items) orelse nodeAt(t, path.items);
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
    entry: usize,
    sheet: []const u8,
    renames: []const Rename,

    fn failed(s: *const Setup, path: []const u8, err: anyerror, diag: *const scene.Diag) Error!?[]const u8 {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        try s.batch.skip(path, if (diag.message().len > 0) diag.message() else @errorName(err));
        return null;
    }

    fn mentions(s: *const Setup, bytes: []const u8) bool {
        for (s.renames) |r| if (std.mem.find(u8, bytes, r.old) != null) return true;
        return false;
    }

    fn changed(s: *const Setup, path: []const u8, bytes: [:0]const u8) Error!?[]const u8 {
        if (!s.mentions(bytes)) return null;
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
        var walk: Walk = .{ .a = s.a, .entry = s.entry, .block_name = s.doc.reg.entries[s.entry].name, .sheet = s.sheet, .renames = s.renames, .ast = &ast, .zoir = &zoir, .res = undefined };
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

/// Applies `renames` to the clip of every animator that plays the sheet `sheet` (the path a
/// `SpriteAnimator2D.sheet` gives it), in the scene and prefab files and in the open tabs, and adds
/// what changed to the batch.
pub fn scenes(b: *joint_refs.Batch, sheet: []const u8, renames: []const Rename) Error!void {
    const doc = b.doc;
    const a = b.scratch();
    const setup: Setup = .{ .batch = b, .doc = doc, .a = a, .entry = doc.reg.indexOf(SpriteAnimator2D) orelse return, .sheet = sheet, .renames = renames };

    var files: std.ArrayList([]u8) = .empty;
    fileio.listFiles(a, doc.opts.source_dir, data_files.scene, &files) catch |err| doc.opts.console.err("cannot list the scenes: {s}", .{@errorName(err)});
    for (files.items) |path| {
        var buf: [1024]u8 = undefined;
        const on_disk = fileio.readFile(try doc.sourcePath(&buf, path)) orelse continue;
        defer fileio.alloc.free(on_disk);
        const new = try setup.changed(path, try scene.dupeZ(a, on_disk)) orelse continue;
        try b.add(.{ .set = null, .path = path, .text = new });
    }
    for (0..doc.tabCount()) |i| {
        const held = doc.tabText(i) catch continue;
        defer doc.gpa.free(held);
        const new = try setup.changed(doc.tabPath(i), try scene.dupeZ(a, held)) orelse continue;
        try b.tabs.append(a, .{ .tab = i, .text = new });
    }
}
