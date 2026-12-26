//! Prints what the action map sees from the connected gamepads, with no window.
//!
//!   zig build gamepad-probe     runs until Ctrl-C
const e = @import("enginex");
const std = @import("std");

const input = e.input;
const gamepad = e.gamepad;

const Act = enum {
    south,
    east,
    north,
    west,
    left_bumper,
    right_bumper,
    back,
    start,
    guide,
    left_stick_press,
    right_stick_press,
    dpad_up,
    dpad_down,
    dpad_left,
    dpad_right,
    left_x_neg,
    left_x_pos,
    left_y_neg,
    left_y_pos,
    right_x_neg,
    right_x_pos,
    right_y_neg,
    right_y_pos,
    left_trigger,
    right_trigger,
};

fn bindAll(map: *input.ActionMap(Act)) void {
    map.bind(.south, &.{.{ .button = .a }});
    map.bind(.east, &.{.{ .button = .b }});
    map.bind(.west, &.{.{ .button = .x }});
    map.bind(.north, &.{.{ .button = .y }});
    map.bind(.left_bumper, &.{.{ .button = .lb }});
    map.bind(.right_bumper, &.{.{ .button = .rb }});
    map.bind(.back, &.{.{ .button = .back }});
    map.bind(.start, &.{.{ .button = .start }});
    map.bind(.guide, &.{.{ .button = .guide }});
    map.bind(.left_stick_press, &.{.{ .button = .lstick }});
    map.bind(.right_stick_press, &.{.{ .button = .rstick }});
    map.bind(.dpad_up, &.{.{ .button = .dpad_up }});
    map.bind(.dpad_down, &.{.{ .button = .dpad_down }});
    map.bind(.dpad_left, &.{.{ .button = .dpad_left }});
    map.bind(.dpad_right, &.{.{ .button = .dpad_right }});
    map.bind(.left_x_neg, &.{.{ .axis = .{ .axis = .left_x, .dir = -1 } }});
    map.bind(.left_x_pos, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
    map.bind(.left_y_neg, &.{.{ .axis = .{ .axis = .left_y, .dir = -1 } }});
    map.bind(.left_y_pos, &.{.{ .axis = .{ .axis = .left_y, .dir = 1 } }});
    map.bind(.right_x_neg, &.{.{ .axis = .{ .axis = .right_x, .dir = -1 } }});
    map.bind(.right_x_pos, &.{.{ .axis = .{ .axis = .right_x, .dir = 1 } }});
    map.bind(.right_y_neg, &.{.{ .axis = .{ .axis = .right_y, .dir = -1 } }});
    map.bind(.right_y_pos, &.{.{ .axis = .{ .axis = .right_y, .dir = 1 } }});
    map.bind(.left_trigger, &.{.{ .axis = .{ .axis = .lt, .dir = 1 } }});
    map.bind(.right_trigger, &.{.{ .axis = .{ .axis = .rt, .dir = 1 } }});
    for (0..map.deadzone.len) |i| map.deadzone[i] = 0.25;
}

pub fn main(init: std.process.Init) !void {
    var in: input.State = .{};
    in.pads.enabled = true;
    var map = input.ActionMap(Act){};
    bindAll(&map);
    var raw: [6]f32 = @splat(0);
    e.log.out("gamepad-probe: waiting for pads (Ctrl-C to stop)\n", .{});
    while (true) {
        in.beginTick();
        map.update(&in);
        for (std.enums.values(Act)) |a| {
            if (map.justPressed(a)) e.log.out("{s} down  strength {d:.2}\n", .{ @tagName(a), map.strength(a) });
            if (map.justReleased(a)) e.log.out("{s} up\n", .{@tagName(a)});
        }
        for (std.enums.values(gamepad.Axis), 0..) |ax, i| {
            const v = in.pads.anyAxis(ax);
            if (@abs(v - raw[i]) >= 0.05 or (v == 0 and raw[i] != 0)) {
                raw[i] = v;
                e.log.out("axis {s} = {d:.2}\n", .{ @tagName(ax), v });
            }
        }
        try std.Io.sleep(init.io, .fromMilliseconds(8), .awake);
    }
}
