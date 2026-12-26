const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_embed_file",
    .message = "list the file in game_files",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const suffixes: []const []const u8 = &.{ ".material\"", ".scene\"", ".zon\"", ".animgraph\"" };

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    var buffer: [2]Ast.Node.Index = undefined;
    const params = tree.builtinCallParams(&buffer, node) orelse return null;
    if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@embedFile")) return null;
    if (params.len != 1 or tree.nodeTag(params[0]) != .string_literal) return null;
    const literal = tree.tokenSlice(tree.nodeMainToken(params[0]));
    for (suffixes) |suffix| {
        if (std.mem.endsWith(u8, literal, suffix)) return kit.Span.ofNode(tree, node);
    }
    return null;
}

test "embedded scene, material, zon and animgraph files" {
    try kit.expectCases(R, &.{
        .{ .source = "const t = @embedFile(\"scenes/main.scene\");", .hits = &.{"@embedFile(\"scenes/main.scene\")"} },
        .{ .source = "const t = @embedFile(\"a.material\");", .hits = &.{"@embedFile(\"a.material\")"} },
        .{ .source = "const t = @embedFile(\"a.zon\");", .hits = &.{"@embedFile(\"a.zon\")"} },
        .{ .source = "const t = @embedFile(\"a.animgraph\");", .hits = &.{"@embedFile(\"a.animgraph\")"} },
        .{ .source = "const t = @embedFile(\"font.ttf\");" },
        .{ .source = "const t = @embedFile(path);" },
        .{ .source = "// @embedFile(\"a.scene\")\nconst s = \"@embedFile(\\\"a.scene\\\")\";\n" },
    });
}
