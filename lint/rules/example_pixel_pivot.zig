const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_pixel_pivot",
    .message = "Sprite2D.pivot is in texels",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (!kit.isIdentifier(tree, token, "pivot_px")) return null;
    return kit.Span.ofToken(token);
}

test "a pivot in pixels" {
    try kit.expectCases(R, &.{
        .{ .source = "const s: Sprite2D = .{ .pivot_px = .{ 1, 2 } };", .hits = &.{"pivot_px"} },
        .{ .source = "const s: Sprite2D = .{ .pivot = .{ 1, 2 } };" },
        .{ .source = "const s: Sprite2D = .{ .pivot_pxx = 1 };" },
        .{ .source = "// pivot_px\nconst s = \"pivot_px\";\n" },
    });
}
