const behaviour = @import("../behaviour.zig");
const parse = @import("../scene/parse.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Zoir = std.zig.Zoir;

const Walk = struct {
    gpa: Allocator,
    zoir: *const Zoir,
    out: *std.ArrayList([]u8),
    prefabs: *std.ArrayList([]u8),

    fn keep(w: *Walk, list: *std.ArrayList([]u8), value: []const u8) Allocator.Error!void {
        if (value.len == 0) return;
        for (list.items) |old| if (std.mem.eql(u8, old, value)) return;
        const kept = try w.gpa.dupe(u8, value);
        errdefer w.gpa.free(kept);
        try list.append(w.gpa, kept);
    }

    fn field(w: *const Walk, node: Zoir.Node.Index, name: []const u8) ?Zoir.Node.Index {
        const pairs = switch (node.get(w.zoir)) {
            .struct_literal => |s| s,
            else => return null,
        };
        for (pairs.names, 0..) |key, i| if (std.mem.eql(u8, key.get(w.zoir), name)) return pairs.vals.at(@intCast(i));
        return null;
    }

    fn items(w: *const Walk, node: ?Zoir.Node.Index) Zoir.Node.Index.Range {
        const list = node orelse return .{ .start = .root, .len = 0 };
        return switch (list.get(w.zoir)) {
            .array_literal => |r| r,
            else => .{ .start = .root, .len = 0 },
        };
    }

    fn rules(w: *Walk, component: Zoir.Node.Index) Allocator.Error!void {
        const list = w.items(w.field(component, "rules"));
        for (0..list.len) |r| {
            const actions = w.items(w.field(list.at(@intCast(r)), "actions"));
            for (0..actions.len) |a| {
                const send = w.field(actions.at(@intCast(a)), "send") orelse continue;
                switch ((w.field(send, "name") orelse continue).get(w.zoir)) {
                    .string_literal => |name| try w.keep(w.out, name),
                    else => {},
                }
            }
        }
    }

    fn visit(w: *Walk, node: Zoir.Node.Index) Allocator.Error!void {
        switch (node.get(w.zoir)) {
            .struct_literal => |s| for (s.names, 0..) |key, i| {
                const val = s.vals.at(@intCast(i));
                const is_rules = inline for (behaviour.components) |Component| {
                    if (std.mem.eql(u8, key.get(w.zoir), comptime scene.nameOf(Component))) break true;
                } else false;
                if (is_rules) {
                    try w.rules(val);
                } else if (std.mem.eql(u8, key.get(w.zoir), "prefab")) switch (val.get(w.zoir)) {
                    .string_literal => |path| try w.keep(w.prefabs, path),
                    else => {},
                } else try w.visit(val);
            },
            .array_literal => |r| for (0..r.len) |i| try w.visit(r.at(@intCast(i))),
            else => {},
        }
    }
};

pub fn collect(o: struct { gpa: Allocator, text: [:0]const u8, names: *std.ArrayList([]u8), prefabs: *std.ArrayList([]u8) }) Allocator.Error!void {
    var diag: scene.Diag = .{};
    var parsed = parse.parse(o.gpa, "tab", o.text, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidScene, error.FileNotFound => return,
    };
    defer parsed.deinit(o.gpa);
    var walk: Walk = .{ .gpa = o.gpa, .zoir = &parsed.zoir, .out = o.names, .prefabs = o.prefabs };
    try walk.visit(.root);
}
