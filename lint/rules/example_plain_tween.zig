const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_plain_tween",
    .message = "tween a component field with anim, and make a delayed call with Anim.after",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const names: []const []const u8 = &.{ "to", "toEase", "call", "callReal", "cancelTarget" };

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    var buffer: [1]Ast.Node.Index = undefined;
    const c = kit.call(tree, &buffer, node) orelse return null;
    const m = kit.method(tree, c.callee) orelse return null;
    if (!kit.nameIn(m.name, names)) return null;
    if (tree.nodeTag(m.receiver) != .field_access) return null;
    if (!std.mem.eql(u8, kit.lastName(tree, m.receiver).?, "tweens")) return null;
    return kit.Span.ofNode(tree, c.callee);
}

test "calls on the plain tween list" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { w.tweens.to(&x, 1, 2); }", .hits = &.{"w.tweens.to"} },
        .{ .source = "fn f() void { self.world.tweens.callReal(1, cb); }", .hits = &.{"self.world.tweens.callReal"} },
        .{ .source = "fn f() void { w.tweens.cancelTarget(&x); }", .hits = &.{"w.tweens.cancelTarget"} },
        .{ .source = "fn f() void { w.tweens.count(); }" },
        .{ .source = "fn f() void { tweens.to(); }" },
        .{ .source = "fn f() void { anim.to(); }" },
        .{ .source = "// w.tweens.to(1)\nconst s = \".tweens.to(\";\n" },
    });
}
