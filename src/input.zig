//! Keyboard, mouse and pad state of a run (`State`) and a generic action map.
//!
//! A game declares its own action enum and binds keys, mouse buttons, gamepad buttons and stick or
//! trigger directions to it, in code or in `project.zon` (`project.zig`):
//!
//!     const Act = enum { left, right, jump };
//!     var map = input.ActionMap(Act){};
//!     map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
//!     map.bind(.left, &.{ .{ .key = .A }, .{ .button = .dpad_left }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
//!
//! The game runner calls `map.update(ctx.input)` on every `ActionMap` field of the game once per tick, before
//! `tick` and the systems; code that holds a map anywhere else calls it itself, once per tick. Edges then mean
//! "since the last tick". Actions listen to every connected pad.
//!
//! The game runner makes each `ActionMap` field of the game a resource of the world, so a system takes
//! `ecs.Res(input.ActionMap(Act))` and a script reads it with `go.world().resource`. Code that knows an action
//! only by its name, as a rule of `behaviour` does, finds it through the `Actions` of the world.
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
    mouse: Mouse,
};

pub const Mouse = enum(u2) { left, right, middle };

pub const Control = union(enum) {
    key: Key,
    button: gamepad.Button,
    mouse: Mouse,
};

// ----------------------------------------------------------------------------- keyboard

const keys = 512;

fn keyIndex(k: Key) ?usize {
    const i = @backingInt(k);
    if (i < 0 or i >= keys) return null;
    return @intCast(i);
}

/// The keyboard, the mouse and the pads of one run. The runner owns it and a game reads it as `ctx.input`;
/// the app loop feeds it the window events and calls `beginTick` and `endTick` around every tick.
pub const State = struct {
    keys_down: [keys]bool = @splat(false),
    /// Pressed, released or OS-repeated at least once since the last tick. Latches catch taps
    /// shorter than a tick.
    key_pressed: [keys]bool = @splat(false),
    key_released: [keys]bool = @splat(false),
    key_repeat: [keys]bool = @splat(false),
    /// false drops device events and gamepad polls, as a lockstep run does.
    live: bool = true,
    mouse_x: f32 = 0,
    mouse_y: f32 = 0,
    mouse_dx_acc: f32 = 0,
    mouse_dy_acc: f32 = 0,
    mouse_scroll_acc: f32 = 0,
    mouse_buttons: u8 = 0,
    mouse_dx_tick: f32 = 0,
    mouse_dy_tick: f32 = 0,
    mouse_scroll_tick: f32 = 0,
    pads: gamepad.Pads = .{},

    pub fn onEvent(s: *State, ev: *const sapp.Event) void {
        if (!s.live) return;
        switch (ev.type) {
            .KEY_DOWN => {
                const i = keyIndex(ev.key_code) orelse return;
                if (ev.key_repeat) {
                    s.key_repeat[i] = true;
                    return;
                }
                s.press(.{ .key = ev.key_code });
            },
            .KEY_UP => s.release(.{ .key = ev.key_code }),
            .MOUSE_MOVE => {
                s.mouse_x = ev.mouse_x;
                s.mouse_y = ev.mouse_y;
                s.mouse_dx_acc += ev.mouse_dx;
                s.mouse_dy_acc += ev.mouse_dy;
            },
            .MOUSE_SCROLL => s.mouse_scroll_acc += ev.scroll_y,
            .MOUSE_DOWN => if (ev.mouse_button != .INVALID) {
                s.mouse_buttons |= @as(u8, 1) << @intCast(@backingInt(ev.mouse_button));
            },
            .MOUSE_UP => if (ev.mouse_button != .INVALID) {
                s.mouse_buttons &= ~(@as(u8, 1) << @intCast(@backingInt(ev.mouse_button)));
            },
            .UNFOCUSED => {
                for (0..keys) |i| {
                    if (s.keys_down[i]) s.key_released[i] = true;
                }
                @memset(&s.keys_down, false);
            },
            else => {},
        }
    }

    /// Presses a control as the device does: a key is just pressed for one tick and stays down until
    /// `release`. A pad button goes to pad 0, which counts as connected.
    pub fn press(s: *State, c: Control) void {
        switch (c) {
            .key => |k| {
                const i = keyIndex(k) orelse return;
                s.keys_down[i] = true;
                s.key_pressed[i] = true;
            },
            .button => |b| s.pads.setButton(.{ .slot = 0, .button = b, .down = true }),
            .mouse => |b| s.mouse_buttons |= @as(u8, 1) << @backingInt(b),
        }
    }

    pub fn release(s: *State, c: Control) void {
        switch (c) {
            .key => |k| {
                const i = keyIndex(k) orelse return;
                s.keys_down[i] = false;
                s.key_released[i] = true;
            },
            .button => |b| s.pads.setButton(.{ .slot = 0, .button = b, .down = false }),
            .mouse => |b| s.mouse_buttons &= ~(@as(u8, 1) << @backingInt(b)),
        }
    }

    /// Mouse movement in pixels during the last tick. Only reported while the pointer is locked
    /// (`ctx.run.lockMouse(true)`): sokol_app gives raw deltas then.
    pub fn mouseDelta(s: *const State) m.Vec2 {
        return .{ .x = s.mouse_dx_tick, .y = s.mouse_dy_tick };
    }

    /// Scroll wheel steps during the last tick.
    pub fn mouseScroll(s: *const State) f32 {
        return s.mouse_scroll_tick;
    }

    pub fn mousePos(s: *const State) m.Vec2 {
        return .{ .x = s.mouse_x, .y = s.mouse_y };
    }

    /// Mouse button `i` (0 left, 1 right, 2 middle) is down.
    pub fn mouseDown(s: *const State, i: u3) bool {
        return s.mouse_buttons & (@as(u8, 1) << i) != 0;
    }

    pub fn keyDown(s: *const State, k: Key) bool {
        const i = keyIndex(k) orelse return false;
        return s.keys_down[i];
    }

    pub fn keyJustPressed(s: *const State, k: Key) bool {
        const i = keyIndex(k) orelse return false;
        return s.key_pressed[i];
    }

    /// Look input of one tick: the mouse (only while the pointer is locked) and the right stick of any
    /// pad, as radians for `camera3d.CameraSwingArm3D.look` and `camera3d.FirstPerson.look`. x turns right,
    /// y looks down on the target (orbit); a first-person rig wants y negated.
    pub fn look(s: *const State, dt: f32) m.Vec2 {
        const mouse_sens: f32 = 0.0025;
        const stick_sens: f32 = 2.8;
        var d = s.mouseDelta().scale(mouse_sens);
        const dz: f32 = 0.15;
        const sx = s.pads.anyAxis(.right_x);
        const sy = s.pads.anyAxis(.right_y);
        if (@abs(sx) > dz) d.x += sx * stick_sens * dt;
        if (@abs(sy) > dz) d.y += sy * stick_sens * dt;
        return d;
    }

    /// Engine hook, once per tick before the game runs.
    pub fn beginTick(s: *State) void {
        if (s.live) s.pads.poll();
        s.mouse_dx_tick = s.mouse_dx_acc;
        s.mouse_dy_tick = s.mouse_dy_acc;
        s.mouse_scroll_tick = s.mouse_scroll_acc;
        s.mouse_dx_acc = 0;
        s.mouse_dy_acc = 0;
        s.mouse_scroll_acc = 0;
    }

    /// Engine hook, once per tick after the game ran: keyboard latches are consumed.
    pub fn endTick(s: *State) void {
        @memset(&s.key_pressed, false);
        @memset(&s.key_released, false);
        @memset(&s.key_repeat, false);
    }
};

// ----------------------------------------------------------------------------- actions

pub const max_sources = 8;

/// The action maps of a world by the names of their actions. The runner inserts it as a resource of every
/// world it makes, with a view of each `ActionMap` field of the game. A game that owns its world keeps the
/// views and inserts it:
///
///     views = .{controls.view()};
///     world.insertResource(input.Actions{ .maps = &views });
///
/// `maps` and the maps it views must outlive the world and stay where they are.
pub const Actions = struct {
    pub const View = struct {
        /// The tags of the map's enum, in order.
        names: []const []const u8,
        /// By action: `ActionMap.justPressed` as the last `update` left it.
        just_pressed: []const bool,
        /// By action: `ActionMap.pressed`.
        held: []const bool,
        /// By action: `ActionMap.strength`.
        strength: []const f32,
        /// How many times the map was updated. A reader that keeps the count tells an edge it has read from
        /// a new one.
        updates: *const u64,
    };

    pub const Ref = struct { map: usize, index: usize };

    maps: []const View = &.{},

    /// The first action called `name`. Null when no map has one.
    pub fn find(a: *const Actions, name: []const u8) ?Ref {
        for (a.maps, 0..) |map, i| {
            for (map.names, 0..) |n, k| if (std.mem.eql(u8, n, name)) return .{ .map = i, .index = k };
        }
        return null;
    }

    /// `ActionMap.justPressed` of the first action called `name`. False when no map has one.
    pub fn justPressed(a: *const Actions, name: []const u8) bool {
        const r = a.find(name) orelse return false;
        return a.maps[r.map].just_pressed[r.index];
    }

    /// `ActionMap.pressed` of the first action called `name`. False when no map has one.
    pub fn pressed(a: *const Actions, name: []const u8) bool {
        const r = a.find(name) orelse return false;
        return a.maps[r.map].held[r.index];
    }

    /// `ActionMap.strength` of the first action called `name`. 0 when no map has one.
    pub fn strength(a: *const Actions, name: []const u8) f32 {
        const r = a.find(name) orelse return 0;
        return a.maps[r.map].strength[r.index];
    }

    /// `ActionMap.axis` by name: the strength of `pos` minus that of `neg`.
    pub fn axis(a: *const Actions, o: struct { neg: []const u8, pos: []const u8 }) f32 {
        return a.strength(o.pos) - a.strength(o.neg);
    }
};

pub fn ActionMap(A: type) type {
    const action_count = @typeInfo(A).@"enum".field_names.len;
    return struct {
        const Self = @This();
        // zlinter-disable-next-line declaration_naming - zlinter reads the TitleCase type alias as a constant
        pub const Action = A;

        const names: [action_count][]const u8 = blk: {
            var out: [action_count][]const u8 = undefined;
            for (&out, @typeInfo(A).@"enum".field_names) |*name, tag| name.* = tag;
            break :blk out;
        };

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
        updates: u64 = 0,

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

        /// The first binding of `a` that a test can press: a key, a pad button or a mouse button. Null when there is none.
        pub fn control(self: *const Self, a: A) ?Control {
            const i = @backingInt(a);
            for (self.sources[i][0..self.counts[i]]) |src| switch (src) {
                .key => |k| return .{ .key = k },
                .button => |b| return .{ .button = b },
                .mouse => |b| return .{ .mouse = b },
                .axis => {},
            };
            return null;
        }

        /// The map as `Actions` holds it. The map must stay where it is while the view is used.
        pub fn view(self: *const Self) Actions.View {
            return .{ .names = &names, .just_pressed = &self.pressed_edge, .held = &self.held, .strength = &self.strength_now, .updates = &self.updates };
        }

        pub fn update(self: *Self, in: *const State) void {
            self.updates += 1;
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
                            if (in.keys_down[ki]) amount = 1;
                            key_press = key_press or in.key_pressed[ki];
                            key_release = key_release or in.key_released[ki];
                            repeat = repeat or in.key_repeat[ki];
                        },
                        .button => |b| if (in.pads.anyDown(b)) {
                            amount = 1;
                        },
                        .mouse => |b| if (in.mouseDown(@backingInt(b))) {
                            amount = 1;
                        },
                        .axis => |ad| {
                            const v = in.pads.anyAxis(ad.axis) * ad.dir;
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
    var in: State = .{};
    var map = ActionMap(Act){};
    map.bind(.left, &.{ .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } });
    map.bind(.right, &.{.{ .key = .D }});
    map.bind(.jump, &.{ .{ .key = .SPACE }, .{ .button = .a } });
    map.setDeadzone(.left, 0.3);

    in.keys_down[@intCast(@backingInt(Key.SPACE))] = true;
    in.key_pressed[@intCast(@backingInt(Key.SPACE))] = true;
    map.update(&in);
    try std.testing.expect(map.justPressed(.jump) and map.pressed(.jump));
    in.endTick();
    map.update(&in);
    try std.testing.expect(!map.justPressed(.jump) and map.pressed(.jump));
    in.keys_down[@intCast(@backingInt(Key.SPACE))] = false;
    in.key_released[@intCast(@backingInt(Key.SPACE))] = true;
    map.update(&in);
    try std.testing.expect(map.justReleased(.jump) and !map.pressed(.jump));
    in.endTick();

    // A tap shorter than a tick still produces a press edge.
    in.key_pressed[@intCast(@backingInt(Key.D))] = true;
    in.key_released[@intCast(@backingInt(Key.D))] = true;
    map.update(&in);
    try std.testing.expect(map.justPressed(.right));
    try std.testing.expectEqual(@as(f32, 0), map.axis(.left, .right));
    in.endTick();
}

test "stick actions: hysteresis and one edge for actions sharing a stick" {
    const Act = enum { ui_right, move_right };
    var in: State = .{};
    var map = ActionMap(Act){};
    map.bind(.ui_right, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
    map.bind(.move_right, &.{.{ .axis = .{ .axis = .left_x, .dir = 1 } }});
    map.setDeadzone(.move_right, 0.3);
    const push = [_]f32{ 0.0, 0.35, 0.55, 0.48, 0.56, 0.45, 0.9, 0.2, 0.0 };
    var edges: u32 = 0;
    var ui_edges: u32 = 0;
    for (push) |x| {
        in.pads.injectForTest(0, 0, .{ x, 0, 0, 0, 0, 0 });
        map.update(&in);
        if (map.justPressedAny(&.{ .ui_right, .move_right })) edges += 1;
        if (map.justPressed(.ui_right)) ui_edges += 1;
        in.endTick();
    }
    // One push of the stick, wobbling around the 0.5 deadzone, is one press.
    try std.testing.expectEqual(@as(u32, 1), edges);
    try std.testing.expectEqual(@as(u32, 1), ui_edges);
}

// The device events of a running app cannot be produced from a test, so this goes through the hook.
test "a run without live input ignores keys and mouse motion" {
    var in: State = .{ .live = false };
    var ev = std.mem.zeroes(sapp.Event);
    ev.type = .KEY_DOWN;
    ev.key_code = .W;
    in.onEvent(&ev);
    ev.type = .MOUSE_MOVE;
    ev.mouse_dx = 40;
    in.onEvent(&ev);
    in.beginTick();
    try std.testing.expect(!in.keyDown(.W));
    try std.testing.expectEqual(@as(f32, 0), in.mouse_dx_tick);
    in.endTick();
}

test "two input states do not share keys or pads" {
    var a: State = .{};
    var b: State = .{};
    var ev = std.mem.zeroes(sapp.Event);
    ev.type = .KEY_DOWN;
    ev.key_code = .W;
    a.onEvent(&ev);
    a.pads.injectForTest(0, 1, @splat(0));
    try std.testing.expect(a.keyDown(.W) and a.pads.anyDown(.a));
    try std.testing.expect(!b.keyDown(.W) and !b.pads.anyDown(.a));
    try std.testing.expectEqual(@as(usize, 0), b.pads.count());
}
