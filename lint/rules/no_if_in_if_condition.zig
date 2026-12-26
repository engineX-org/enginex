const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "no_if_in_if_condition",
    .message = "Move the inner `if` out of the condition into a named local value",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    const info = tree.fullIf(node) orelse return null;
    const first = tree.firstToken(info.ast.cond_expr);
    const last = tree.lastToken(info.ast.cond_expr);
    var token = first;
    while (token <= last) : (token += 1) {
        if (tree.tokenTag(token) == .keyword_if) return kit.Span.ofToken(token);
    }
    return null;
}

test "an if inside the condition of an if" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { if (a == @as(u32, if (b) 1 else 2)) {} }", .hits = &.{"if"} },
        .{ .source = "fn f() void { if (g(if (b) 1 else 2) > 0) {} else {} }", .hits = &.{"if"} },
        .{ .source = "fn f() void { if (x) |v| { _ = v; } else if (y) {} }" },
        .{ .source = "fn f() void { if (a) { if (b) {} } }" },
        .{ .source = "fn f() void { const n = if (a) 1 else 2; if (n > 0) {} }" },
        .{ .source = "fn f() void { while (if (a) b else c) {} }" },
        .{ .source = "// if (a == if (b) 1 else 2) {}\nconst s = \"if (if)\";\n" },
    });
}
