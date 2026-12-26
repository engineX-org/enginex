//! Problems that a loader, a system or the game reports about the world it runs in: a scene that does
//! not reload, a joint name a model lacks, a model that does not load. `report.add` records the line in the
//! world's `Reports`. In a game the runner also prints it to stderr, or shows it in the editor console;
//! a test world only records, and a test reads it with `report.last` or `report.at`.
const ecs = @import("ecs/ecs.zig");
const std = @import("std");

pub const Reports = struct {
    pub const capacity = 32;
    pub const line_len = 512;

    lines: [capacity][line_len]u8 = undefined,
    lens: [capacity]u16 = @splat(0),
    total: usize = 0,
    /// Called with every new line. Null in a world that only records.
    echo: ?Echo = null,

    /// Where a new line also goes: `call` gets `ctx` back with the line.
    pub const Echo = struct {
        ctx: ?*anyopaque = null,
        call: *const fn (ctx: ?*anyopaque, text: []const u8) void,
    };

    pub fn add(r: *Reports, comptime fmt: []const u8, args: anytype) void {
        const slot = r.total % capacity;
        const text = std.mem.print(&r.lines[slot], fmt, args) catch r.lines[slot][0..];
        r.lens[slot] = @intCast(text.len);
        r.total += 1;
        if (r.echo) |e| e.call(e.ctx, text);
    }

    /// The number of lines still held, at most `capacity`.
    pub fn len(r: *const Reports) usize {
        return @min(r.total, capacity);
    }

    /// Line `i` of those held, 0 the oldest.
    pub fn at(r: *const Reports, i: usize) []const u8 {
        const first = r.total - r.len();
        const slot = (first + i) % capacity;
        return r.lines[slot][0..r.lens[slot]];
    }

    pub fn last(r: *const Reports) ?[]const u8 {
        if (r.total == 0) return null;
        return r.at(r.len() - 1);
    }
};

/// The world's reports; made empty, with no echo, the first time they are asked for.
pub fn of(w: *ecs.World) *Reports {
    if (w.resource(Reports)) |r| return r;
    w.insertResource(Reports{});
    return w.resource(Reports).?;
}

pub fn add(w: *ecs.World, comptime fmt: []const u8, args: anytype) void {
    of(w).add(fmt, args);
}

pub fn last(w: *ecs.World) ?[]const u8 {
    return of(w).last();
}
