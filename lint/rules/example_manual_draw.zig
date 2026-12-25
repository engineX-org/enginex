const std = @import("std");
const kit = @import("rule_kit.zig");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_manual_draw",
    .message = "install the module: its render hook draws",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const draw_receivers: []const []const u8 = &.{ "sprite2d", "particles2d", "skel2d" };

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    var buffer: [1]Ast.Node.Index = undefined;
    const c = kit.call(tree, &buffer, node) orelse return null;
    const m = kit.method(tree, c.callee) orelse return null;
    const receiver = kit.lastName(tree, m.receiver) orelse return null;
    const draws = std.mem.eql(u8, m.name, "draw") and kit.nameIn(receiver, draw_receivers);
    const begins = std.mem.eql(u8, m.name, "beginFrame") and std.mem.eql(u8, receiver, "render3d");
    if (!draws and !begins) return null;
    return kit.Span.ofNode(tree, c.callee);
}

test "drawing a module by hand" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { e.sprite2d.draw(w, pass); }", .hits = &.{"e.sprite2d.draw"} },
        .{ .source = "fn f() void { particles2d.draw(w); }", .hits = &.{"particles2d.draw"} },
        .{ .source = "fn f() void { e.skel2d.draw(w); }", .hits = &.{"e.skel2d.draw"} },
        .{ .source = "fn f() void { e.render3d.beginFrame(w); }", .hits = &.{"e.render3d.beginFrame"} },
        .{ .source = "fn f() void { e.sprite2d.install(w); }" },
        .{ .source = "fn f() void { e.render3d.endFrame(w); }" },
        .{ .source = "fn f() void { canvas.draw(w); }" },
        .{ .source = "// sprite2d.draw(w)\nconst s = \"render3d.beginFrame(\";\n" },
    });
}
