const std = @import("std");
const kit = @import("rule_kit.zig");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_getenv",
    .message = "take a runner flag, not an environment variable",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (!kit.isIdentifier(tree, token, "getenv")) return null;
    if (kit.tokenAfter(tree, token, .l_paren)) return kit.Span.ofToken(token);
    if (token >= 4 and kit.isIdentifier(tree, token - 2, "c") and kit.isIdentifier(tree, token - 4, "std")) {
        return .{ .first = token - 4, .last = token };
    }
    return null;
}

test "reading the environment" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { _ = std.c.getenv(\"HOME\"); }", .hits = &.{"getenv"} },
        .{ .source = "const g = std.c.getenv;", .hits = &.{"std.c.getenv"} },
        .{ .source = "fn f() void { _ = getenv(\"HOME\"); }", .hits = &.{"getenv"} },
        .{ .source = "fn f() void { _ = libc.getenv(\"HOME\"); }", .hits = &.{"getenv"} },
        .{ .source = "const g = environ.getenvironment;" },
        .{ .source = "fn f() void { _ = init.environ_map.get(\"HOME\"); }" },
        .{ .source = "// getenv(\"HOME\")\nconst s = \"std.c.getenv\";\n" },
    });
}
