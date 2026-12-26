//! Courier's actions and their keyboard and gamepad bindings, and the menu navigation actions.
const e = @import("enginex");
const input = e.input;

pub const Action = enum {
    move_left,
    move_right,
    move_up,
    move_down,
    jump,
    attack,
    grapple,
    interact,
    heal,
    pause,
    confirm,
    ui_up,
    ui_down,
    ui_left,
    ui_right,
    ui_accept,
    ui_cancel,
};

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
pub const Map = input.ActionMap(Action);

pub fn init() Map {
    var map: Map = .{};
    map.bind(.move_left, &.{ .{ .key = .A }, .{ .key = .LEFT }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.move_right, &.{ .{ .key = .D }, .{ .key = .RIGHT }, .{ .button = .dpad_right }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.bind(.move_up, &.{ .{ .key = .W }, .{ .key = .UP }, .{ .button = .dpad_up }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
    map.bind(.move_down, &.{ .{ .key = .S }, .{ .key = .DOWN }, .{ .button = .dpad_down }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
    map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .key = .Z }, .{ .button = .a } });
    map.bind(.attack, &.{ .{ .key = .J }, .{ .key = .X }, .{ .button = .x } });
    map.bind(.grapple, &.{ .{ .key = .K }, .{ .key = .C }, .{ .key = .LEFT_SHIFT }, .{ .key = .RIGHT_SHIFT }, .{ .button = .rb } });
    map.bind(.interact, &.{ .{ .key = .E }, .{ .key = .ENTER }, .{ .button = .y } });
    map.bind(.heal, &.{ .{ .key = .F }, .{ .key = .Q }, .{ .button = .b } });
    map.bind(.pause, &.{ .{ .key = .ESCAPE }, .{ .button = .start } });
    map.bind(.confirm, &.{ .{ .key = .ENTER }, .{ .key = .SPACE }, .{ .key = .E }, .{ .key = .J }, .{ .key = .X }, .{ .button = .a } });
    // Game actions use a deadzone of 0.3.
    for ([_]Action{ .move_left, .move_right, .move_up, .move_down, .jump, .attack, .grapple, .interact, .heal, .pause, .confirm }) |a| map.setDeadzone(a, 0.3);

    map.bind(.ui_up, &.{ .{ .key = .UP }, .{ .button = .dpad_up }, .{ .axis = .{ .axis = .left_y, .dir = -1 } } });
    map.bind(.ui_down, &.{ .{ .key = .DOWN }, .{ .button = .dpad_down }, .{ .axis = .{ .axis = .left_y, .dir = 1 } } });
    map.bind(.ui_left, &.{ .{ .key = .LEFT }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.ui_right, &.{ .{ .key = .RIGHT }, .{ .button = .dpad_right }, .{ .axis = .{ .axis = .left_x, .dir = 1 } } });
    map.bind(.ui_accept, &.{ .{ .key = .ENTER }, .{ .key = .KP_ENTER }, .{ .key = .SPACE }, .{ .button = .a } });
    map.bind(.ui_cancel, &.{ .{ .key = .ESCAPE }, .{ .button = .b } });
    return map;
}
