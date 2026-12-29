//! Gamepads with an Xbox-style layout, up to four at once, hot-plugged.
//!
//! The engine polls once per physics tick, so `justPressed` means "since the previous tick",
//! matching the keyboard edges in input.zig. Pads keep their slot while connected; a new pad
//! takes the first free slot. Backends: macOS GameController (gamepad_macos.m), Windows XInput
//! (gamepad_windows.c), Linux evdev (gamepad_linux.c). Other targets use gamepad_none.c and report
//! no pads. Any backend implements gamepad_native.h.
const log = @import("log.zig");
const std = @import("std");

pub const max_pads = 4;

/// Bit order matches GP_BTN_* in gamepad_native.h. Names follow the Xbox layout:
/// `a` is the bottom face button, `back` is View, `start` is Menu.
pub const Button = enum(u5) {
    a,
    b,
    x,
    y,
    lb,
    rb,
    back,
    start,
    guide,
    lstick,
    rstick,
    dpad_up,
    dpad_down,
    dpad_left,
    dpad_right,
};

/// Sticks are -1..1 with y pointing down; triggers are 0..1.
pub const Axis = enum(u3) { left_x, left_y, right_x, right_y, lt, rt };

const NativePad = extern struct {
    id: u64,
    buttons: u32,
    axes: [6]f32,
    name: [64]u8,
};
extern fn gp_native_poll(out: [*]NativePad, max: c_int) c_int;

pub const Pad = struct {
    connected: bool = false,
    id: u64 = 0,
    name: [64]u8 = @splat(0),
    buttons: u32 = 0,
    prev_buttons: u32 = 0,
    axes: [6]f32 = @splat(0),

    pub fn down(p: *const Pad, b: Button) bool {
        return p.buttons & bit(b) != 0;
    }
    pub fn justPressed(p: *const Pad, b: Button) bool {
        return p.buttons & bit(b) != 0 and p.prev_buttons & bit(b) == 0;
    }
    pub fn justReleased(p: *const Pad, b: Button) bool {
        return p.buttons & bit(b) == 0 and p.prev_buttons & bit(b) != 0;
    }
    pub fn axis(p: *const Pad, a: Axis) f32 {
        return p.axes[@backingInt(a)];
    }
    pub fn nameSlice(p: *const Pad) []const u8 {
        return std.mem.sliceTo(&p.name, 0);
    }
};

fn bit(b: Button) u32 {
    return @as(u32, 1) << @backingInt(b);
}

/// The pads of one run. Slots keep their pad while it is connected; a new pad takes the first free slot.
pub const Pads = struct {
    slots: [max_pads]Pad = @splat(.{}),
    /// false never polls the native backend, so a headless run or a test cannot be disturbed by a controller on the desk.
    enabled: bool = false,
    log_events: bool = true,

    pub fn poll(ps: *Pads) void {
        for (&ps.slots) |*p| p.prev_buttons = p.buttons;
        if (!ps.enabled) return;
        var native: [max_pads]NativePad = undefined;
        const n: usize = @intCast(@max(gp_native_poll(&native, max_pads), 0));
        for (&ps.slots, 0..) |*p, slot| {
            if (!p.connected) continue;
            var still = false;
            for (native[0..n]) |np| {
                if (np.id == p.id) still = true;
            }
            if (!still) {
                if (ps.log_events) log.info("gamepad {d}: disconnected ({s})\n", .{ slot, p.nameSlice() });
                p.* = .{};
            }
        }
        for (native[0..n]) |np| {
            const slot = ps.findSlot(np.id) orelse continue;
            const p = &ps.slots[slot];
            if (!p.connected) {
                p.* = .{ .connected = true, .id = np.id, .name = np.name };
                if (ps.log_events) log.info("gamepad {d}: connected ({s})\n", .{ slot, p.nameSlice() });
            }
            p.buttons = np.buttons;
            p.axes = np.axes;
        }
    }

    fn findSlot(ps: *const Pads, id: u64) ?usize {
        for (&ps.slots, 0..) |*p, i| if (p.connected and p.id == id) return i;
        for (&ps.slots, 0..) |*p, i| if (!p.connected) return i;
        return null;
    }

    pub fn pad(ps: *const Pads, i: usize) *const Pad {
        return &ps.slots[i];
    }

    pub fn count(ps: *const Pads) usize {
        var n: usize = 0;
        for (&ps.slots) |*p| {
            if (p.connected) n += 1;
        }
        return n;
    }

    pub fn anyDown(ps: *const Pads, b: Button) bool {
        for (&ps.slots) |*p| if (p.connected and p.down(b)) return true;
        return false;
    }

    pub fn anyJustPressed(ps: *const Pads, b: Button) bool {
        for (&ps.slots) |*p| if (p.connected and p.justPressed(b)) return true;
        return false;
    }

    /// The axis value with the largest magnitude across connected pads.
    pub fn anyAxis(ps: *const Pads, a: Axis) f32 {
        var best: f32 = 0;
        for (&ps.slots) |*p| {
            if (!p.connected) continue;
            const v = p.axis(a);
            if (@abs(v) > @abs(best)) best = v;
        }
        return best;
    }

    /// Holds or releases `b` on pad `slot`, which counts as connected from then on. Edges follow the next `poll`.
    pub fn setButton(ps: *Pads, o: struct { slot: usize, button: Button, down: bool }) void {
        const p = &ps.slots[o.slot];
        if (!p.connected) {
            p.connected = true;
            p.id = 0xfeed + o.slot;
        }
        if (o.down) p.buttons |= bit(o.button) else p.buttons &= ~bit(o.button);
    }

    pub fn injectForTest(ps: *Pads, slot: usize, buttons: u32, axes: [6]f32) void {
        if (!@import("builtin").is_test) @compileError("injectForTest is for tests only");
        const p = &ps.slots[slot];
        p.connected = true;
        p.id = 0xfeed + slot;
        p.prev_buttons = p.buttons;
        p.buttons = buttons;
        p.axes = axes;
    }
};
