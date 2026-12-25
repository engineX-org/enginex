const std = @import("std");
const kit = @import("rule_kit.zig");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_parallax_layer",
    .message = "put Parallax2D on a Sprite2D",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (tree.tokenTag(token) != .identifier) return null;
    const name = tree.tokenSlice(token);
    if (isLayerType(name) or isLayerField(name)) return kit.Span.ofToken(token);
    return null;
}

fn isLayerType(name: []const u8) bool {
    const prefix = "Parallax";
    if (!std.mem.startsWith(u8, name, prefix) or name.len == prefix.len) return false;
    for (name[prefix.len..]) |c| {
        if (!std.ascii.isAlphabetic(c)) return false;
    }
    return true;
}

fn isLayerField(name: []const u8) bool {
    const prefix = "parallax_";
    return std.mem.startsWith(u8, name, prefix) and name.len > prefix.len and std.ascii.isLower(name[prefix.len]);
}

test "hand-made parallax layers" {
    try kit.expectCases(R, &.{
        .{ .source = "const L = e.scene.ParallaxLayer;", .hits = &.{"ParallaxLayer"} },
        .{ .source = "fn f() void { w.parallax_scroll = 1; }", .hits = &.{"parallax_scroll"} },
        .{ .source = "const L = Parallax2D;" },
        .{ .source = "const L = ParallaxLayer2D;" },
        .{ .source = "const L = Parallax;" },
        .{ .source = "const L = my_parallax_x;" },
        .{ .source = "// ParallaxLayer parallax_x\nconst s = \"ParallaxLayer\";\n" },
    });
}
