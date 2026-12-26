const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_scene_source",
    .message = "the runner builds the scene sources",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const names: []const []const u8 = &.{ "EmbeddedSource", "LayeredSource" };

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (!kit.identifierIn(tree, token, names)) return null;
    return kit.Span.ofToken(token);
}

test "scene sources built by hand" {
    try kit.expectCases(R, &.{
        .{ .source = "const S = e.scene.EmbeddedSource;", .hits = &.{"EmbeddedSource"} },
        .{ .source = "fn f() void { var s: LayeredSource = undefined; }", .hits = &.{"LayeredSource"} },
        .{ .source = "const S = EmbeddedSourceKind;" },
        .{ .source = "// LayeredSource\nconst s = \"EmbeddedSource\";\n" },
    });
}
