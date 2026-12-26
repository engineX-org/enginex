//! Keyboard state and a generic action map.
//!
//! A game declares its own action enum and binds keys, gamepad buttons and stick or trigger
//! directions to it:
//!
//!     const Act = enum { left, right, jump };
//!     var map = input.ActionMap(Act){};
//!     map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
//!     map.bind(.left, &.{ .{ .key = .A }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
//!
//! Call `map.update()` at the start of every physics tick. Edges then mean "since the last
//! tick". Actions listen to every connected pad.
const sokol = @import("sokol");
const std = @import("std");
const sapp = sokol.app;
pub const gamepad = @import("gamepad.zig");
const m = @import("math.zig");

// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
pub const Key = sapp.Keycode;

pub const AxisDir = struct {
    axis: gamepad.Axis,
    /// -1 or 1: which half of the axis counts.
    dir: f32,
};

pub const Source = union(enum) {
    key: Key,
    button: gamepad.Button,
    axis: AxisDir,
};

// ----------------------------------------------------------------------------- keyboard

const keys = 512;
var keys_down: [keys]bool = @splat(false);
/// Pressed, released or OS-repeated at least once since the last tick. Latches catch taps
/// shorter than a tick.
var key_pressed: [keys]bool = @splat(false);
var key_released: [keys]bool = @splat(false);
var key_repeat: [keys]bool = @splat(false);

fn keyIndex(k: Key) ?usize {
    const i = @backingInt(k);
    if (i < 0 or i >= keys) return null;
    return @intCast(i);
}

/// false drops device events and gamepad polls, as a lockstep run does.
pub var live = true;

pub fn onEvent(ev: *const sapp.Event) void {
    if (!live) return;
    switch (ev.type) {
        .KEY_DOWN => {
            const i = keyIndex(ev.key_code) orelse return;
            if (ev.key_repeat) {
                key_repeat[i] = true;
                return;
            }
            keys_down[i] = true;
            key_pressed[i] = true;
        },
        .KEY_UP => {
            const i = keyIndex(ev.key_code) orelse return;
            keys_down[i] = false;
            key_released[i] = true;
        },
        .MOUSE_MOVE => {
            mouse_x = ev.mouse_x;
            mouse_y = ev.mouse_y;
            mouse_dx_acc += ev.mouse_dx;
            mouse_dy_acc += ev.mouse_dy;
        },
        .MOUSE_SCROLL => mouse_scroll_acc += ev.scroll_y,
        .MOUSE_DOWN => if (ev.mouse_button != .INVALID) {
            mouse_buttons |= @as(u8, 1) << @intCast(@backingInt(ev.mouse_button));
        },
        .MOUSE_UP => if (ev.mouse_button != .INVALID) {
            mouse_buttons &= ~(@as(u8, 1) << @intCast(@backingInt(ev.mouse_button)));
        },
        .UNFOCUSED => {
            for (0..keys) |i| {
                if (keys_down[i]) key_released[i] = true;
            }
            @memset(&keys_down, false);
        },
        else => {},
    }
}

// ----------------------------------------------------------------------------- mouse

var mouse_x: f32 = 0;
var mouse_y: f32 = 0;
var mouse_dx_acc: f32 = 0;
var mouse_dy_acc: f32 = 0;
var mouse_scroll_acc: f32 = 0;
var mouse_buttons: u8 = 0;
var mouse_dx_tick: f32 = 0;
var mouse_dy_tick: f32 = 0;
var mouse_scroll_tick: f32 = 0;

/// Mouse movement in pixels during the last tick. Only reported while the pointer is locked
/// (`lockMouse(true)`): sokol_app gives raw deltas then.
pub fn mouseDelta() m.Vec2 {
    return .{ .x = mouse_dx_tick, .y = mouse_dy_tick };
}

/// Scroll wheel steps during the last tick.
pub fn mouseScroll() f32 {
    return mouse_scroll_tick;
}

pub fn mousePos() m.Vec2 {
    return .{ .x = mouse_x, .y = mouse_y };
}

/// Mouse button `i` (0 left, 1 right, 2 middle) is down.
pub fn mouseDown(i: u3) bool {
    return mouse_buttons & (@as(u8, 1) << i) != 0;
}

/// Hides the pointer and reports raw movement (mouse look). Does nothing in headless and offscreen runs.
pub fn lockMouse(on: bool) void {
    const g = @import("gfx.zig");
    if (!g.headless and !g.offscreen) sapp.lockMouse(on);
}

pub fn keyDown(k: Key) bool {
    const i = keyIndex(k) orelse return false;
    return keys_down[i];
}

pub fn keyJustPressed(k: Key) bool {
    const i = keyIndex(k) orelse return false;
    return key_pressed[i];
}

/// Engine hook, once per tick before the game runs.
pub fn beginTick() void {
    if (live) gamepad.poll();
    mouse_dx_tick = mouse_dx_acc;
    mouse_dy_tick = mouse_dy_acc;
    mouse_scroll_tick = mouse_scroll_acc;
    mouse_dx_acc = 0;
    mouse_dy_acc = 0;
    mouse_scroll_acc = 0;
}

/// Engine hook, once per tick after the game ran: keyboard latches are consumed.
pub fn endTick() void {
    @memset(&key_pressed, false);
    @memset(&key_released, false);
    @memset(&key_repeat, false);
}

// ----------------------------------------------------------------------------- actions

pub const max_sources = 8;

pub fn ActionMap(A: type) type {
    const action_count = @typeInfo(A).@"enum".field_names.len;
    return struct {
        const Self = @This();

        sources: [action_count][max_sources]Source = undefined,
        counts: [action_count]u8 = @splat(0),
        /// Stick and trigger travel ignored before an action counts as held.
        deadzone: [action_count]f32 = @splat(0.5),
        strength_now: [action_count]f32 = @splat(0),
        held: [action_count]bool = @splat(false),
        prev_held: [action_count]bool = @splat(false),
        key_press_edge: [action_count]bool = @splat(false),
        /// A held stick or trigger action releases only below deadzone * release_ratio, so a
        /// stick resting near the threshold does not flicker between pressed and released.
        release_ratio: f32 = 0.6,
        pressed_edge: [action_count]bool = @splat(false),
        released_edge: [action_count]bool = @splat(false),
        repeat_edge: [action_count]bool = @splat(false),

        /// Adds sources to an action.
        pub fn bind(self: *Self, a: A, srcs: []const Source) void {
            const i = @backingInt(a);
            for (srcs) |s| {
                if (self.counts[i] >= max_sources) return;
                self.sources[i][self.counts[i]] = s;
                self.counts[i] += 1;
            }
        }

        pub fn setDeadzone(self: *Self, a: A, dz: f32) void {
            self.deadzone[@backingInt(a)] = dz;
        }

        pub fn clear(self: *Self, a: A) void {
            self.counts[@backingInt(a)] = 0;
        }

        /// Recomputes held state and edges from the keyboard and every connected pad.
        pub fn update(self: *Self) void {
            for (0..action_count) |i| {
                var amount: f32 = 0;
                var key_press = false;
                var key_release = false;
                var repeat = false;
                const was = self.held[i];
                const dz = self.deadzone[i];
                const hold_dz = if (was) dz * self.release_ratio else dz;
                for (self.sources[i][0..self.counts[i]]) |s| {
                    switch (s) {
                        .key => |k| if (keyIndex(k)) |ki| {
                            if (keys_down[ki]) amount = 1;
                            key_press = key_press or key_pressed[ki];
                            key_release = key_release or key_released[ki];
                            repeat = repeat or key_repeat[ki];
                        },
                        .button => |b| if (gamepad.anyDown(b)) {
                            amount = 1;
                        },
                        .axis => |ad| {
                            const v = gamepad.anyAxis(ad.axis) * ad.dir;
                            if (v > hold_dz) amount = @max(amount, m.clamp((v - dz) / (1.0 - dz), 0.0001, 1.0));
                        },
                    }
                }
                const now = amount > 0;
                self.prev_held[i] = was;
                self.key_press_edge[i] = key_press;
                self.strength_now[i] = amount;
                self.held[i] = now;
                self.pressed_edge[i] = (now and !was) or key_press;
                self.released_edge[i] = (!now and was) or (key_release and !now);
                self.repeat_edge[i] = repeat;
            }
        }

        pub fn pressed(self: *const Self, a: A) bool {
            return self.held[@backingInt(a)];
        }
        pub fn justPressed(self: *const Self, a: A) bool {
            return self.pressed_edge[@backingInt(a)];
        }
        pub fn justReleased(self: *const Self, a: A) bool {
            return self.released_edge[@backingInt(a)];
        }
        /// Press or OS key repeat (menus step values while a key is held).
        pub fn justPressedOrRepeat(self: *const Self, a: A) bool {
            const i = @backingInt(a);
            return self.pressed_edge[i] or self.repeat_edge[i];
        }
        /// Treats several actions as one input: true on the tick the first of them goes down.
        /// Use it when two actions share a control, e.g. a menu that listens to both ui_right
        /// and move_right, so one stick push does not register twice.
        pub fn justPressedAny(self: *const Self, actions: []const A) bool {
            var now = false;
            var before = false;
            var key = false;
            for (actions) |a| {
                const i = @backingInt(a);
                now = now or self.held[i];
                before = before or self.prev_held[i];
                key = key or self.key_press_edge[i];
            }
            return (now and !before) or key;
        }
        /// justPressedAny, plus OS key repeat on any of the actions.
        pub fn justPressedAnyOrRepeat(self: *const Self, actions: []const A) bool {
            for (actions) |a| if (self.repeat_edge[@backingInt(a)]) return true;
            return self.justPressedAny(actions);
        }
        /// 0..1; analog for sticks and triggers, 1 for keys and buttons.
        pub fn strength(self: *const Self, a: A) f32 {
            return self.strength_now[@backingInt(a)];
        }
        /// Input.get_axis(neg, pos).
        pub fn axis(self: *const Self, neg: A, pos: A) f32 {
            return self.strength(pos) - self.strength(neg);
        }
    };
}

test "action map: keys, buttons and stick directions with deadzone" {
    const Act = enum { left, right, jump };
    var map = ActionMap(Act){};
    map.bind(.left, &.{ .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{.{ .key = .D }});
    map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
    map.setDeadzone(.left, 0.3);

    keys_down[@intCast(@backingInt(Key.SPACE))] = true;
    key_pressed[@intCast(@backingInt(Key.SPACE))] = true;
    map.update();
    try std.testing.expect(map.justPressed(.jump) and map.pressed(.jump));
    endTick();
    map.update();
    try std.testing.expect(!map.justPressed(.jump) and map.pressed(.jump));
    keys_down[@intCast(@backingInt(Key.SPACE))] = false;
    key_released[@intCast(@backingInt(Key.SPACE))] = true;
    map.update();
    try std.testing.expect(map.justReleased(.jump) and !map.pressed(.jump));
    endTick();

    // A tap shorter than a tick still produces a press edge.
    key_pressed[@intCast(@backingInt(Key.D))] = true;
    key_released[@intCast(@backingInt(Key.D))] = true;
    map.update();
    try std.testing.expect(map.justPressed(.right));
    try std.testing.expectEqual(@as(f32, 0), map.axis(.left, .right));
    endTick();
}

test "stick actions: hysteresis and one edge for actions sharing a stick" {
    const Act = enum { ui_right, move_right };
    var map = ActionMap(Act){};
    map.bind(.ui_right, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
    map.bind(.move_right, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
    map.setDeadzone(.move_right, 0.3);
    const push = [_]f32{ 0.0, 0.35, 0.55, 0.48, 0.56, 0.45, 0.9, 0.2, 0.0 };
    var edges: u32 = 0;
    var ui_edges: u32 = 0;
    for (push) |x| {
        gamepad.injectForTest(0, 0, .{ x, 0, 0, 0, 0, 0 });
        map.update();
        if (map.justPressedAny(&.{ .ui_right, .move_right })) edges += 1;
        if (map.justPressed(.ui_right)) ui_edges += 1;
        endTick();
    }
    gamepad.injectForTest(0, 0, @splat(0));
    // One push of the stick, wobbling around the 0.5 deadzone, is one press.
    try std.testing.expectEqual(@as(u32, 1), edges);
    try std.testing.expectEqual(@as(u32, 1), ui_edges);
}

// The device events of a running app cannot be produced from a test, so this goes through the hook.
test "a run without live input ignores keys and mouse motion" {
    live = false;
    defer live = true;
    var ev = std.mem.zeroes(sapp.Event);
    ev.type = .KEY_DOWN;
    ev.key_code = .W;
    onEvent(&ev);
    ev.type = .MOUSE_MOVE;
    ev.mouse_dx = 40;
    onEvent(&ev);
    beginTick();
    try std.testing.expect(!keyDown(.W));
    try std.testing.expectEqual(@as(f32, 0), mouse_dx_tick);
    endTick();
}
