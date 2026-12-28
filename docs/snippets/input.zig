const e = @import("enginex");
const std = @import("std");

// ANCHOR: bind
const Act = enum { left, right, jump };

fn bindControls(map: *e.input.ActionMap(Act)) void {
    map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
    map.bind(.left, &.{ .{ .key = .A }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{ .{ .key = .D }, .{ .button = .dpad_right }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.setDeadzone(.left, 0.3);
}
// ANCHOR_END: bind

// ANCHOR: event
test "input: an action map reads a key press" {
    var map = e.input.ActionMap(Act){};
    bindControls(&map);
    var in: e.input.State = .{};
    var ev = std.mem.zeroes(e.sokol.app.Event);
    ev.type = .KEY_DOWN;
    ev.key_code = .SPACE;
    in.onEvent(&ev);
    map.update(&in);
    try std.testing.expect(map.justPressed(.jump));
    try std.testing.expect(map.pressed(.jump));
    try std.testing.expectEqual(@as(f32, 0), map.axis(.left, .right));
}
// ANCHOR_END: event
