const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_flag_parser",
    .message = "declare a Flags struct for the runner",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const names: []const []const u8 = &.{ "argValue", "hasFlag", "argInt", "argFloat" };

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    if (tree.nodeTag(node) == .fn_decl) return null;
    var buffer: [1]Ast.Node.Index = undefined;
    const proto = tree.fullFnProto(&buffer, node) orelse return null;
    const name = proto.name_token orelse return null;
    if (!kit.identifierIn(tree, name, names)) return null;
    return kit.Span.ofToken(name);
}

test "hand-rolled flag parsers" {
    try kit.expectCases(R, &.{
        .{ .source = "fn hasFlag(args: []const u8, name: []const u8) bool { return false; }", .hits = &.{"hasFlag"} },
        .{ .source = "pub fn argValue() void {}", .hits = &.{"argValue"} },
        .{ .source = "fn argInt() void {}\nfn argFloat() void {}\n", .hits = &.{ "argInt", "argFloat" } },
        .{ .source = "fn hasFlags() void {}" },
        .{ .source = "fn f() void { hasFlag(); }" },
        .{ .source = "// fn hasFlag(\nconst s = \"fn argValue(\";\n" },
    });
}
