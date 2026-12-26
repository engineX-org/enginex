const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "options_as_one_struct",
    .message = "Take the options as one anonymous struct parameter named `o` that holds every argument, not as `opt`, `opts` or `options` next to positional arguments",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn isStructType(tree: Ast, node: Ast.Node.Index) bool {
    var buf: [2]Ast.Node.Index = undefined;
    const decl = tree.fullContainerDecl(&buf, node) orelse return false;
    return tree.tokenTag(decl.ast.main_token) == .keyword_struct;
}

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    if (tree.nodeTag(node) == .fn_decl) return null;
    var buf: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buf, node) orelse return null;
    var positional: usize = 0;
    var struct_param: ?Ast.Node.Index = null;
    var struct_name: ?Ast.TokenIndex = null;
    var it = proto.iterate(&tree);
    while (it.next()) |param| {
        const is_comptime = if (param.comptime_noalias) |t| tree.tokenTag(t) == .keyword_comptime else false;
        const type_expr = param.type_expr orelse continue;
        if (is_comptime) continue;
        positional += 1;
        if (isStructType(tree, type_expr)) {
            struct_param = type_expr;
            struct_name = param.name_token;
        }
    }
    const options = struct_param orelse return null;
    if (struct_name) |name| {
        if (kit.identifierIn(tree, name, &.{ "opt", "opts", "options" })) return kit.Span.ofToken(name);
    }
    if (positional > 2) return kit.Span.ofNode(tree, options);
    return null;
}

test "options go in one struct" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f(a: u32, opts: struct { b: u32 }) void {}", .hits = &.{"opts"} },
        .{ .source = "fn f(a: u32, options: Options) void {}" },
        .{ .source = "fn f(comptime a: u32, comptime b: u32, o: struct { c: u32 }) void {}" },
        .{ .source = "fn f(a: u32, x: anytype, o: struct { c: u32 }) void {}" },
        .{ .source = "fn f(a: u32, b: u32, o: struct { c: u32 }) void {}", .hits = &.{"struct { c: u32 }"} },
        .{ .source = "fn f(o: struct { a: u32, b: u32 }) void {}" },
        .{ .source = "fn f(self: *Self, o: struct { a: u32, b: u32 }) void {}" },
        .{ .source = "fn f(a: u32, b: u32, c: u32) void {}" },
        .{ .source = "const options = 1;\n// fn f(opts: u32) void {}\n" },
    });
}
