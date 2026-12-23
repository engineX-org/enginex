//! The `.timeline` file: tracks that animate component fields over time, and events that fire at
//! times. `compile` checks a file against the registry and turns it into what a player samples.
const std = @import("std");
const scene = @import("../scene/scene.zig");
const curve = @import("curve.zig");
const value = @import("value.zig");

const Allocator = std.mem.Allocator;
pub const Value = value.Value;
pub const Slot = value.Slot;
pub const Curve = curve.Curve;

/// A value at a time. `curve` shapes the way to the next key and is unused on the last key.
pub const Key = struct {
    t: f32,
    value: Value,
    curve: Curve = .linear,
};

/// One field, animated over the keys. The keys are in time order.
pub const Track = struct {
    /// The component's name in scene files (`Transform3D`).
    component: []const u8,
    /// A field path below it: `pos`, `color.a`, `light.intensity`.
    field: []const u8,
    /// The entity the track changes: names separated by `/`, each a child of the one before, below the
    /// player's target (`Door/Hinge`). Empty means the target itself. A leading `#Name` starts at the
    /// entity of that name in the scope of the player's own scene or prefab instance (`#Lamp/Bulb`).
    path: []const u8 = "",
    keys: []const Key,
};

pub const EventKey = struct {
    t: f32,
    name: []const u8,
};

/// The contents of a `.timeline` file. The file is read like a data file (`scene.Store`):
///
///     .{
///         .version = 1,
///         .duration = 2.0,
///         .tracks = .{
///             .{ .component = "Transform3D", .field = "pos", .keys = .{
///                 .{ .t = 0, .value = .{ .vec3 = .{ 0, 0, 0 } } },
///                 .{ .t = 1, .value = .{ .vec3 = .{ 0, 2, 0 } }, .curve = .{ .ease = .out_quad } },
///             } },
///             .{ .component = "PointLight3D", .field = "intensity", .path = "Door/Lamp", .keys = .{
///                 .{ .t = 0, .value = .{ .float = 0 } },
///                 .{ .t = 1, .value = .{ .float = 40 } },
///             } },
///         },
///         .events = .{ .{ .t = 1, .name = "open" } },
///     }
pub const Timeline = struct {
    /// Seconds. 0 means the time of the last key or event.
    duration: f32 = 0,
    tracks: []const Track = &.{},
    events: []const EventKey = &.{},
};

pub const CompiledTrack = struct {
    label: []const u8,
    path: []const u8,
    slot: Slot,
    times: []const f32,
    values: []const Value,
    curves: []const Curve,
};

pub const CompiledEvent = struct { t: f32, name: []const u8 };

pub const Compiled = struct {
    path: []const u8,
    duration: f32,
    tracks: []const CompiledTrack,
    events: []const CompiledEvent,
};

pub const CompileError = error{ InvalidTimeline, OutOfMemory };

/// Checks `tl` (read from `path`) and copies it into `arena`. The error message is in `diag`.
pub fn compile(arena: Allocator, reg: *const scene.Registry, path: []const u8, tl: *const Timeline, diag: *scene.Diag) CompileError!*const Compiled {
    var end: f32 = tl.duration;
    const tracks = try arena.alloc(CompiledTrack, tl.tracks.len);
    for (tl.tracks, tracks, 0..) |tr, *out, ti| {
        const full = try std.fmt.allocPrint(arena, "{s}.{s}", .{ tr.component, tr.field });
        const slot = value.resolve(reg, full, diag) catch {
            return fail(diag, path, ti, full, "{s}", .{diag.message()});
        };
        if (tr.keys.len == 0) return fail(diag, path, ti, full, "has no keys", .{});
        const times = try arena.alloc(f32, tr.keys.len);
        const values = try arena.alloc(Value, tr.keys.len);
        const curves = try arena.alloc(Curve, tr.keys.len);
        var prev: f32 = -std.math.inf(f32);
        for (tr.keys, 0..) |k, ki| {
            if (!(k.t >= prev)) return fail(diag, path, ti, full, "key {d} is at {d}, before the key ahead of it: keys go in time order", .{ ki, k.t });
            prev = k.t;
            times[ki] = k.t;
            values[ki] = k.value.coerce(slot.kind) orelse return fail(diag, path, ti, full, "key {d} is a {s}, but the field is a {s}", .{ ki, @tagName(k.value.kind()), @tagName(slot.kind) });
            curves[ki] = k.curve;
            if (k.curve == .bezier) {
                const b = k.curve.bezier;
                if (!(b[0] >= 0 and b[0] <= 1 and b[2] >= 0 and b[2] <= 1)) return fail(diag, path, ti, full, "key {d}: a bezier curve needs x1 and x2 in 0..1", .{ki});
            }
        }
        end = @max(end, prev);
        out.* = .{ .label = full, .path = try arena.dupe(u8, tr.path), .slot = slot, .times = times, .values = values, .curves = curves };
    }
    const events = try arena.alloc(CompiledEvent, tl.events.len);
    var prev: f32 = -std.math.inf(f32);
    for (tl.events, events, 0..) |ev, *out, i| {
        if (!(ev.t >= prev)) {
            diag.print("{s}: error: event {d} ('{s}') is at {d}, before the event ahead of it: events go in time order", .{ path, i, ev.name, ev.t });
            return error.InvalidTimeline;
        }
        prev = ev.t;
        end = @max(end, ev.t);
        out.* = .{ .t = ev.t, .name = try arena.dupe(u8, ev.name) };
    }
    const c = try arena.create(Compiled);
    c.* = .{ .path = try arena.dupe(u8, path), .duration = end, .tracks = tracks, .events = events };
    return c;
}

fn fail(diag: *scene.Diag, path: []const u8, track: usize, full: []const u8, comptime fmt: []const u8, args: anytype) error{InvalidTimeline} {
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch "";
    diag.reset();
    diag.print("{s}: error: track {d} ({s}): {s}", .{ path, track, full, msg });
    return error.InvalidTimeline;
}

/// The track's value at `t` seconds: the first key's before it, the last key's after it, and between
/// two keys the way the earlier key's curve goes.
pub fn sample(tr: *const CompiledTrack, t: f32) Value {
    const n = tr.times.len;
    if (n == 1 or t <= tr.times[0]) return tr.values[0];
    if (t >= tr.times[n - 1]) return tr.values[n - 1];
    const sp = curve.span(tr.times, t);
    const c = tr.curves[sp.i];
    if (c == .step) return tr.values[sp.i];
    return value.mix(tr.values[sp.i], tr.values[sp.i + 1], curve.shape(c, sp.u));
}
