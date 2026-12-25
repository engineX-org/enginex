const std = @import("std");
const kit = @import("rule_kit.zig");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_fx",
    .message = "use anim tweens and GpuParticles2D",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    if (kit.endsWithPath(tree, node, &.{ "e", "fx" }) or kit.endsWithPath(tree, node, &.{ "enginex", "fx" })) {
        return kit.Span.ofNode(tree, node);
    }
    return null;
}

test "the fx module" {
    try kit.expectCases(R, &.{
        .{ .source = "const T = e.fx.Tweens;", .hits = &.{"e.fx"} },
        .{ .source = "const T = enginex.fx.Tweens;", .hits = &.{"enginex.fx"} },
        .{ .source = "const T = e.anim.Tweens;" },
        .{ .source = "const T = e.fxx.Tweens;" },
        .{ .source = "const T = fx.Tweens;" },
        .{ .source = "// e.fx\nconst s = \"e.fx\";\n" },
    });
}
