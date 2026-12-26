const kit = @import("rule_kit.zig");
const std = @import("std");
const Ast = std.zig.Ast;

const R = kit.Rule(.{
    .id = "example_audio_slot",
    .message = "keep the Handle that audio.play or audio.stream returns, not a slot number",
    .node = match,
});

pub const Config = kit.Config;
pub const buildRule = R.buildRule;

const stream_calls: []const []const u8 = &.{ "streamStart", "streamStop", "streamPlaying", "streamSetDb" };
const slot_calls: []const []const u8 = &.{ "stop", "setVolumeDb", "fadeTo", "fadeOut", "isPlaying" };

fn match(tree: Ast, node: Ast.Node.Index) ?kit.Span {
    var buffer: [1]Ast.Node.Index = undefined;
    const c = kit.call(tree, &buffer, node) orelse return null;
    const m = kit.method(tree, c.callee) orelse return null;
    const receiver = kit.lastName(tree, m.receiver) orelse return null;
    if (!std.mem.eql(u8, receiver, "audio")) return null;
    if (kit.nameIn(m.name, stream_calls)) return kit.Span.ofNode(tree, c.callee);
    if (kit.nameIn(m.name, slot_calls) and c.params.len > 0 and
        tree.tokenTag(tree.firstToken(c.params[0])) == .number_literal)
    {
        return kit.Span.ofNode(tree, c.callee);
    }
    return null;
}

test "audio addressed by slot number" {
    try kit.expectCases(R, &.{
        .{ .source = "fn f() void { audio.streamStart(1); }", .hits = &.{"audio.streamStart"} },
        .{ .source = "fn f() void { ctx.audio.streamSetDb(h, -6); }", .hits = &.{"ctx.audio.streamSetDb"} },
        .{ .source = "fn f() void { audio.stop(3); }", .hits = &.{"audio.stop"} },
        .{ .source = "fn f() void { ctx.audio.fadeOut(0, 1.0); }", .hits = &.{"ctx.audio.fadeOut"} },
        .{ .source = "fn f() void { ctx.audio.stop(handle); }" },
        .{ .source = "fn f() void { ctx.audio.isPlaying(slot + 1); }" },
        .{ .source = "fn f() void { ctx.audio.play(clip); }" },
        .{ .source = "fn f() void { sound.stop(3); }" },
        .{ .source = "// audio.stop(1)\nconst s = \"audio.stop(1)\";\n" },
    });
}
