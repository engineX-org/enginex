const std = @import("std");
const kit = @import("rule_kit.zig");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_app_run",
    .message = "use e.app.runGame",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    var buffer: [1]Ast.Node.Index = undefined;
    if (kit.call(tree, &buffer, node)) |c| {
        if (kit.isPath(tree, c.callee, &.{ "app", "run" }) or kit.isPath(tree, c.callee, &.{ "e", "app", "run" })) {
            return kit.Span.ofNode(tree, c.callee);
        }
    }
    if (kit.endsWithPath(tree, node, &.{ "app", "Game" })) return kit.Span.ofNode(tree, node);
    return null;
}

test "app.run and app.Game" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { e.app.run(game, cfg); }", .hits = &.{"e.app.run"} },
        .{ .source = "fn f() void { app.run(game, cfg); }", .hits = &.{"app.run"} },
        .{ .source = "const G = e.app.Game(Impl);", .hits = &.{"e.app.Game"} },
        .{ .source = "fn f() void { e.app.runGame(Game, init, .{}); }" },
        .{ .source = "fn f() void { other.app.run(); }" },
        .{ .source = "fn f() void { e.app.GameState(); }" },
        .{ .source = "// e.app.run(game);\nconst s = \"app.run(\";\n" },
    });
}
