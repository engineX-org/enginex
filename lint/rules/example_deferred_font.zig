const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_deferred_font",
    .message = "call ctx.assets.fonts.load in init: the atlas uploads itself before the first draw",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (kit.isIdentifier(tree, token, "font_ready")) return kit.Span.ofToken(token);
    if (kit.isIdentifier(tree, token, "text") and
        kit.tokenAfter(tree, token, .period) and
        token + 3 < tree.tokens.len and
        kit.isIdentifier(tree, token + 2, "finish") and
        tree.tokenTag(token + 3) == .l_paren)
    {
        return .{ .first = token, .last = token + 2 };
    }
    return null;
}

test "a font loaded after the first frame" {
    try kit.expectCases(R, &.{
        .{ .source = "var font_ready = false;", .hits = &.{"font_ready"} },
        .{ .source = "fn f() void { text.finish(); }", .hits = &.{"text.finish"} },
        .{ .source = "fn f() void { e.text.finish(); }", .hits = &.{"text.finish"} },
        .{ .source = "fn f() void { text.finishAll(); }" },
        .{ .source = "fn f() void { mytext.finish(); }" },
        .{ .source = "fn f() void { fonts.load(); }" },
        .{ .source = "// font_ready text.finish(\nconst s = \"font_ready\";\n" },
    });
}
