//! Flags a tuple type (`struct { u32, []const u8 }`) in a function parameter, a return type, a struct field or a declaration at file or container level, `pub` or not.
//! A tuple inside a function body is allowed. A tuple that crosses a boundary takes a named struct with named fields.

const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "no_tuple_types",
    .message = "Give a tuple that crosses a function boundary named fields: a struct with a name per field, not positional elements",
    .nodes = collect,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn collect(arena: std.mem.Allocator, tree: Ast, node: Ast.Node.Index, out: *std.ArrayList(kit.Span)) std.mem.Allocator.Error!void {
    switch (tree.nodeTag(node)) {
        .fn_proto_simple, .fn_proto_multi, .fn_proto_one, .fn_proto => {
            var buffer: [1]Ast.Node.Index = undefined;
            const proto = tree.fullFnProto(&buffer, node) orelse return;
            for (proto.ast.params) |param| try scan(arena, tree, param, out);
            if (proto.ast.return_type.unwrap()) |ret| try scan(arena, tree, ret, out);
        },
        .container_field_init, .container_field_align, .container_field => {
            const field = tree.fullContainerField(node) orelse return;
            if (field.ast.tuple_like) return;
            if (field.ast.type_expr.unwrap()) |type_expr| try scan(arena, tree, type_expr, out);
        },
        .root => try scanDecls(arena, tree, tree.rootDecls(), out),
        // zlinter-disable-next-line require_exhaustive_enum_switch - Ast.Node.Tag has more than 200 tags and only the declarations that carry a type matter here
        else => {
            var buffer: [2]Ast.Node.Index = undefined;
            const container = tree.fullContainerDecl(&buffer, node) orelse return;
            try scanDecls(arena, tree, container.ast.members, out);
        },
    }
}

fn scanDecls(arena: std.mem.Allocator, tree: Ast, members: []const Ast.Node.Index, out: *std.ArrayList(kit.Span)) std.mem.Allocator.Error!void {
    for (members) |member| {
        const decl = tree.fullVarDecl(member) orelse continue;
        if (decl.ast.type_node.unwrap()) |type_node| try scan(arena, tree, type_node, out);
        if (decl.ast.init_node.unwrap()) |init_node| try scan(arena, tree, init_node, out);
    }
}

fn scan(arena: std.mem.Allocator, tree: Ast, node: Ast.Node.Index, out: *std.ArrayList(kit.Span)) std.mem.Allocator.Error!void {
    var buffer: [2]Ast.Node.Index = undefined;
    if (tree.fullContainerDecl(&buffer, node)) |container| {
        if (isTuple(tree, container)) try out.append(arena, kit.Span.ofToken(container.ast.main_token));
        return;
    }
    if (tree.fullPtrType(node)) |ptr| return scan(arena, tree, ptr.ast.child_type, out);
    if (tree.fullArrayType(node)) |array| return scan(arena, tree, array.ast.elem_type, out);
    switch (tree.nodeTag(node)) {
        .optional_type => try scan(arena, tree, tree.nodeData(node).node, out),
        .error_union => try scan(arena, tree, tree.nodeData(node).node_and_node[1], out),
        // zlinter-disable-next-line require_exhaustive_enum_switch - Ast.Node.Tag has more than 200 tags and only the wrappers of a type matter here
        else => {},
    }
}

fn isTuple(tree: Ast, container: Ast.full.ContainerDecl) bool {
    if (tree.tokenTag(container.ast.main_token) != .keyword_struct) return false;
    if (container.ast.members.len == 0) return false;
    for (container.ast.members) |member| {
        const field = tree.fullContainerField(member) orelse return false;
        if (!field.ast.tuple_like) return false;
    }
    return true;
}

test "a tuple type that crosses a boundary" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f(a: struct { u32, []const u8 }) void { _ = a; }", .hits = &.{"struct"} },
        .{ .source = "fn f() struct { f32, u32 } { return undefined; }", .hits = &.{"struct"} },
        .{ .source = "fn f() !struct { f32, u32 } { return undefined; }", .hits = &.{"struct"} },
        .{ .source = "fn f(a: []const struct { u32, []const u8 }) void { _ = a; }", .hits = &.{"struct"} },
        .{ .source = "fn f(a: ?*const [2]struct { u32 }) void { _ = a; }", .hits = &.{"struct"} },
        .{ .source = "fn f(a: struct {\n    u32,\n    u32,\n}) void { _ = a; }", .hits = &.{"struct"} },
        .{ .source = "const T = struct { pair: struct { u32, u32 } };", .hits = &.{"struct"} },
        .{ .source = "const T = struct { pairs: []const struct { u32, u32 } = &.{} };", .hits = &.{"struct"} },
        .{ .source = "pub const Pair = struct { u32, u32 };", .hits = &.{"struct"} },
        .{ .source = "pub const pairs: []const struct { u32, u32 } = &.{};", .hits = &.{"struct"} },
        .{ .source = "const T = struct {\n    pub fn f(a: struct { u32, u32 }) void { _ = a; }\n};", .hits = &.{"struct"} },
        .{ .source = "fn f(a: struct { u32 }, b: struct { u32 }) void { _ = a; _ = b; }", .hits = &.{ "struct", "struct" } },
        .{ .source = "fn f() void { const t: struct { u32, u32 } = .{ 1, 2 }; _ = t; }" },
        .{ .source = "fn f() void { for ([_]struct { u32, u32 }{ .{ 1, 2 } }) |p| { _ = p; } }" },
        .{ .source = "fn f() void { const T = struct { u32, u32 }; _ = T; }" },
        .{ .source = "const Pair = struct { u32, u32 };", .hits = &.{"struct"} },
        .{ .source = "const T = struct {\n    const Pair = struct { u32, u32 };\n};", .hits = &.{"struct"} },
        .{ .source = "const T = struct {\n    const Inner = struct {\n        const Pair = struct { u32, u32 };\n    };\n};", .hits = &.{"struct"} },
        .{ .source = "const Pairs = []const struct { u32, u32 };", .hits = &.{"struct"} },
        .{ .source = "const Names = struct { a: u32, b: u32 };" },
        .{ .source = "fn f() void {\n    const Pair = struct { u32, u32 };\n    _ = Pair;\n}" },
        .{ .source = "fn f() void {\n    const Pair: type = struct { u32, u32 };\n    _ = Pair;\n}" },
        .{ .source = "const T = struct { pub fn f() void { const p: struct { u32, u32 } = undefined; _ = p; } };" },
        .{ .source = "pub const T = struct { w: u32, h: u32 };" },
        .{ .source = "fn f(a: struct { w: u32, h: u32 }) struct { a: u32, b: u32 } { _ = a; return undefined; }" },
        .{ .source = "fn f(a: struct {}) void { _ = a; }" },
        .{ .source = "pub const T = struct { fn f() void { const p: struct { u32, u32 } = undefined; _ = p; } };" },
        .{ .source = "// fn f(a: struct { u32, u32 }) void {}\nconst s = \"fn f() struct { u32 }\";\n" },
    });
}
