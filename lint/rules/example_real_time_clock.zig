const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_real_time_clock",
    .message = "use .unscaled on an anim tween or .clock = .unscaled on a timer, or ecs.Time.real_dt",
    .token = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

fn match(tree: Ast, token: Ast.TokenIndex) ?kit.Span {
    if (!kit.isIdentifier(tree, token, "real_dt")) return null;
    return kit.Span.ofToken(token);
}

test "the real time clock" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { advance(w.real_dt); }", .hits = &.{"real_dt"} },
        .{ .source = "const real_dt = 1.0;", .hits = &.{"real_dt"} },
        .{ .source = "fn f() void { advance(w.real_dtx); }" },
        .{ .source = "fn f() void { advance(w.dt); }" },
        .{ .source = "// real_dt\nconst s = \"real_dt\";\n" },
    });
}
