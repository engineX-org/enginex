//! The render graph file (`.zon`). The types below are the schema: `std.zon` rejects unknown and
//! missing fields with file, line and column. `plan.compile` checks the rest (names, formats,
//! lifetimes).
//!
//!     .{
//!         .layers = .{ .{ .name = "bg" }, .{ .name = "world" } },
//!         .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
//!         .passes = .{
//!             .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "bg", .space = .screen, .targets = .{"scene"} } } },
//!             .{ .name = "present", .kind = .{ .present = .{ .effect = "post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
//!         },
//!     }
const std = @import("std");

pub const Format = enum { rgba8, rgba16f, rgba32f, r8, rg8, r16f, rg16f };

pub const Space = enum {
    /// Logical canvas pixels of the output, origin top left.
    screen,
    /// World pixels through the view of the output (centre, zoom).
    world,
};

pub const Layer = struct {
    /// Games draw into it with `gfx.layer(name)`. Its position in the list is its bit in
    /// `View.layer_mask`.
    name: []const u8,
    /// Each output has its own canvas for this layer (a background that follows each camera).
    /// Other layers are recorded once and drawn by every output.
    per_output: bool = false,
};

pub const Target = struct {
    name: []const u8,
    /// A line of documentation, written above the target by the editor's Save.
    note: []const u8 = "",
    format: Format = .rgba8,
    /// Size relative to the pixel size of the output. Ignored when `size` is set.
    scale: f32 = 1.0,
    /// Fixed size in pixels.
    size: ?[2]u32 = null,
    /// Colour the target is cleared to when the first pass of a frame writes it. Without it the
    /// first pass loads the old contents, so only a pass that covers every pixel may write first.
    clear: ?[4]f32 = null,
};

/// Initial value of a uniform field of a fullscreen or present pass. The game can change it by
/// name later (`gfx.setUniform("<pass>.<field>", value)`).
pub const Constant = struct {
    name: []const u8,
    value: []const f32,
};

pub const TextureInput = struct {
    /// Texture slot of the effect.
    slot: []const u8,
    target: []const u8,
};

pub const CanvasPass = struct {
    layer: []const u8,
    space: Space = .world,
    /// One target, or two for the lit world (colour and lit mask).
    targets: []const []const u8,
};

pub const LightsPass = struct {
    target: []const u8,
};

pub const FullscreenPass = struct {
    /// A built-in or registered effect. Give this or `material`.
    effect: []const u8 = "",
    /// A material file (`.material`, path relative to the graph's folder).
    material: []const u8 = "",
    inputs: []const TextureInput = &.{},
    target: []const u8,
    blend: ?@import("effects.zig").BlendMode = null,
    set: []const Constant = &.{},
};

pub const PresentPass = struct {
    effect: []const u8 = "",
    material: []const u8 = "",
    inputs: []const TextureInput = &.{},
    blend: ?@import("effects.zig").BlendMode = null,
    set: []const Constant = &.{},
    /// Layers drawn on top in screen space, in order.
    layers: []const []const u8 = &.{},
};

pub const Kind = union(enum) {
    canvas: CanvasPass,
    lights: LightsPass,
    fullscreen: FullscreenPass,
    present: PresentPass,
};

pub const Pass = struct {
    /// Profiler zone `gfx.<name>` and the prefix of its uniforms.
    name: []const u8,
    /// A line of documentation.
    note: []const u8 = "",
    /// false skips the pass's drawing (its target is still cleared). The render graph panel
    /// toggles it; a present pass cannot be disabled.
    enabled: bool = true,
    kind: Kind,
};

/// The effect or material a fullscreen or present pass draws with: the name in the registry.
pub fn effectRef(effect: []const u8, material: []const u8) []const u8 {
    return if (material.len > 0) material else effect;
}

pub const Graph = struct {
    /// Documentation of the file, written at its top by the editor's Save.
    note: []const u8 = "",
    layers: []const Layer = &.{},
    targets: []const Target = &.{},
    passes: []const Pass,
};

/// A parsed graph. Owns the strings and slices of `graph`.
pub const Parsed = struct {
    arena: std.heap.ArenaAllocator,
    graph: Graph,

    pub fn deinit(p: *Parsed) void {
        p.arena.deinit();
    }
};

/// Readable error text. Fixed size so loading never needs memory to report a failure.
pub const Diag = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    pub fn message(d: *const Diag) []const u8 {
        return d.buf[0..d.len];
    }

    pub fn reset(d: *Diag) void {
        d.len = 0;
    }

    pub fn print(d: *Diag, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(d.buf[d.len..], fmt, args) catch {
            d.len = d.buf.len;
            return;
        };
        d.len += s.len;
    }
};

pub const ParseError = error{ InvalidGraph, OutOfMemory };

/// Parses `source`. `file` names the file in messages. On `InvalidGraph` the reason is in `diag`.
pub fn parse(gpa: std.mem.Allocator, file: []const u8, source: [:0]const u8, diag: *Diag) ParseError!Parsed {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    var zd: std.zon.parse.Diagnostics = undefined;
    const graph = std.zon.parse.fromSlice(Graph, .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .source = source,
        .diagnostics = &zd,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            var w = std.Io.Writer.fixed(diag.buf[diag.len..]);
            w.print("{f}", .{zd.fmt(file)}) catch {};
            diag.len += w.end;
            return error.InvalidGraph;
        },
    };
    return .{ .arena = arena, .graph = graph };
}
