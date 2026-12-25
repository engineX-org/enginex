const std = @import("std");
const kit = @import("rule_kit.zig");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "no_debug_print",
    .message = "print through enginex.log (err, warn, info, debug), or enginex.log.out for the result of a program",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    if (tree.nodeTag(node) != .field_access) return null;
    const receiver, const name = tree.nodeData(node).node_and_token;
    if (!kit.isIdentifier(tree, name, "print")) return null;
    if (isStdDebug(tree, receiver) or isIdentifierNamed(tree, receiver, "debug")) return kit.Span.ofNode(tree, node);
    return null;
}

fn isIdentifierNamed(tree: Ast, node: Ast.Node.Index, name: []const u8) bool {
    return tree.nodeTag(node) == .identifier and kit.isIdentifier(tree, tree.nodeMainToken(node), name);
}

fn isStdDebug(tree: Ast, node: Ast.Node.Index) bool {
    if (tree.nodeTag(node) != .field_access) return false;
    const receiver, const name = tree.nodeData(node).node_and_token;
    if (!kit.isIdentifier(tree, name, "debug")) return false;
    if (isIdentifierNamed(tree, receiver, "std")) return true;
    var buffer: [2]Ast.Node.Index = undefined;
    const params = tree.builtinCallParams(&buffer, receiver) orelse return false;
    if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(receiver)), "@import")) return false;
    return params.len == 1 and tree.nodeTag(params[0]) == .string_literal and
        std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(params[0])), "\"std\"");
}

test "std.debug.print in every spelling" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { std.debug.print(\"x\\n\", .{}); }", .hits = &.{"std.debug.print"} },
        .{ .source = "const print = std.debug.print;", .hits = &.{"std.debug.print"} },
        .{ .source = "const print = @import(\"std\").debug.print;", .hits = &.{"@import(\"std\").debug.print"} },
        .{ .source = "const debug = std.debug;\nfn f() void { debug.print(\"x\", .{}); }\n", .hits = &.{"debug.print"} },
        .{ .source = "fn f() void { std.debug.print(\"a\", .{}); std.debug.print(\"b\", .{}); }", .hits = &.{ "std.debug.print", "std.debug.print" } },
        .{ .source = "fn f() void { log.err(\"x\\n\", .{}); }" },
        .{ .source = "fn f() void { e.log.out(\"x\\n\", .{}); }" },
        .{ .source = "fn f() void { std.debug.assert(true); }" },
        .{ .source = "fn f() void { std.log.err(\"x\", .{}); }" },
        .{ .source = "fn f() void { std.fmt.print(); }" },
        .{ .source = "// std.debug.print(\"x\", .{});\nconst s = \"std.debug.print\";\n" },
    });
}
