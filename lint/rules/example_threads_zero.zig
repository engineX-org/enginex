const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_threads_zero",
    .message = "leave the worker count to the engine",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (!kit.isIdentifier(tree, token, "threads")) return null;
    if (!kit.tokenBefore(tree, token, .period)) return null;
    if (!kit.tokenAfter(tree, token, .equal)) return null;
    const value = token + 2;
    if (value >= tree.tokens.len or tree.tokenTag(value) != .number_literal) return null;
    if (!std.mem.eql(u8, tree.tokenSlice(value), "0")) return null;
    return .{ .first = token - 1, .last = value };
}

test "a worker count of zero" {
    try kit.expectCases(R, &.{
        .{ .source = "const w = World.init(.{ .threads = 0 });", .hits = &.{".threads = 0"} },
        .{ .source = "fn f() void { cfg.threads = 0; }", .hits = &.{".threads = 0"} },
        .{ .source = "const w = World.init(.{ .threads = 4 });" },
        .{ .source = "const w = World.init(.{ .threads = 10 });" },
        .{ .source = "const threads = 0;" },
        .{ .source = "// .threads = 0\nconst s = \".threads = 0\";\n" },
    });
}
