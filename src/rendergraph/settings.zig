//! The graph settings a game or the editor changes at run time, as one value: the sample count of the
//! targets, the render scale, and for each pass whether it is on and the constants set on it. `capture`
//! reads them from a graph, `apply` writes them onto a graph (matching targets and passes by name,
//! skipping names the graph lacks), `text` and `parse` turn them into `.zon` and back. The editor's
//! Save writes this value into the graph file; a game can keep it in a file of its own and apply it
//! over the graph at startup.
//!
//!     .{
//!         .render_scale = 0.75,
//!         .targets = .{ .{ .name = "hdr", .samples = 4 }, .{ .name = "depth", .samples = 4 } },
//!         .passes = .{
//!             .{ .name = "ssao", .enabled = false },
//!             .{ .name = "fsr2", .set = .{ .{ .name = "sharpness", .value = .{0.5} } } },
//!         },
//!     }
const schema = @import("schema.zig");
const std = @import("std");
const writer = @import("writer.zig");

pub const TargetSettings = struct {
    name: []const u8,
    samples: u8 = 1,
};

pub const PassSettings = struct {
    name: []const u8,
    enabled: bool = true,
    /// The constants set on a fullscreen or present pass, by name.
    set: []const schema.Constant = &.{},
};

pub const Settings = struct {
    render_scale: f32 = 1,
    targets: []const TargetSettings = &.{},
    passes: []const PassSettings = &.{},

    pub fn capture(arena: std.mem.Allocator, g: *const schema.Graph) std.mem.Allocator.Error!Settings {
        const targets = try arena.alloc(TargetSettings, g.targets.len);
        for (g.targets, targets) |t, *out| out.* = .{ .name = t.name, .samples = t.samples };
        const passes = try arena.alloc(PassSettings, g.passes.len);
        for (g.passes, passes) |p, *out| out.* = .{ .name = p.name, .enabled = p.enabled, .set = switch (p.kind) {
            .fullscreen => |fp| fp.set,
            .present => |pp| pp.set,
            else => &.{},
        } };
        return .{ .render_scale = g.render_scale, .targets = targets, .passes = passes };
    }

    /// Copies the constants it sets into `arena`, which lives as long as `g`; `s` may be freed after.
    pub fn apply(s: Settings, arena: std.mem.Allocator, g: *schema.Graph) std.mem.Allocator.Error!void {
        g.render_scale = s.render_scale;
        const targets: []schema.Target = @constCast(g.targets);
        for (s.targets) |ts| for (targets) |*t| if (std.mem.eql(u8, t.name, ts.name)) {
            t.samples = ts.samples;
        };
        const passes: []schema.Pass = @constCast(g.passes);
        for (s.passes) |ps| {
            for (passes) |*p| {
                if (!std.mem.eql(u8, p.name, ps.name)) continue;
                p.enabled = ps.enabled;
                const set_ptr: *[]const schema.Constant = switch (p.kind) {
                    .fullscreen => |*fp| @constCast(&fp.set),
                    .present => |*pp| @constCast(&pp.set),
                    else => continue,
                };
                set_ptr.* = try merged(arena, set_ptr.*, ps.set);
            }
        }
    }

    pub fn text(s: Settings, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        return writer.toOwned(gpa, s, .{});
    }

    pub const ParseError = error{ InvalidSettings, OutOfMemory };

    pub fn parse(gpa: std.mem.Allocator, arena: std.mem.Allocator, source: [:0]const u8) ParseError!Settings {
        var zd: std.zon.parse.Diagnostics = undefined;
        return std.zon.parse.fromSlice(Settings, .{ .gpa = gpa, .arena = arena, .source = source, .diagnostics = &zd }) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.ParseZon => error.InvalidSettings,
        };
    }
};

fn merged(arena: std.mem.Allocator, old: []const schema.Constant, new: []const schema.Constant) std.mem.Allocator.Error![]const schema.Constant {
    if (new.len == 0) return old;
    var list: std.ArrayList(schema.Constant) = .empty;
    try list.appendSlice(arena, old);
    for (new) |c| {
        const value = try arena.dupe(f32, c.value);
        var found = false;
        for (list.items) |*o| if (std.mem.eql(u8, o.name, c.name)) {
            o.value = value;
            found = true;
        };
        if (!found) try list.append(arena, .{ .name = try arena.dupe(u8, c.name), .value = value });
    }
    return list.items;
}
