const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_scene_order",
    .message = "sort what you draw with e.sprite2d.DrawList and orderKey, the order Sprite2D draws in",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const names: []const []const u8 = &.{ "Ordered", "keyAt" };

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (!kit.identifierIn(tree, token, names)) return null;
    if (!kit.tokenAfter(tree, token, .l_paren)) return null;
    return kit.Span.ofToken(token);
}

test "a hand-made draw order" {
    try kit.expectCases(R, &.{
        .{ .source = "const L = Ordered(Item);", .hits = &.{"Ordered"} },
        .{ .source = "fn f() void { _ = list.keyAt(3); }", .hits = &.{"keyAt"} },
        .{ .source = "fn keyAt(i: usize) u32 { return 0; }", .hits = &.{"keyAt"} },
        .{ .source = "const L = Ordered;" },
        .{ .source = "const L = OrderedList(Item);" },
        .{ .source = "// Ordered(Item)\nconst s = \"keyAt(\";\n" },
    });
}
