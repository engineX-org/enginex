//! Collision layers. The game declares an enum, and `Layers(Enum)` gives it a collision matrix, layer
//! masks for queries and a typed `Collider2D`.
//!
//!     const Layer = enum { world, player, enemy, hazard, trigger };
//!     const L = physics2d.Layers(Layer);
//!     var m = L.Matrix.none();
//!     m.collide(.player, .world);
//!     m.collide(.player, .hazard);
//!
//! Box2D filters with 64 category bits. A layer is one category bit. The top three bits are
//! reserved for query classes (see `Class`), so a game has up to 61 layers.
const components = @import("components.zig");
const std = @import("std");

pub const max_layers = 61;

/// Bits of a Box2D filter that are not layers. Every shape carries them in its mask, and a query
/// puts one of them in its category, so the class of a shape decides which queries see it:
///
///   triggers (is_trigger):   all
///   solid, not one-way:      all, solid, no_one_way
///   one-way:                 all, solid
///
/// `all` sees everything, `solid` sees solids and one-way platforms, `no_one_way` sees solids only.
/// Contacts and sensor events are unaffected: a shape's own category is just its layer bit.
pub const Class = struct {
    pub const all: u64 = 1 << 63;
    pub const solid: u64 = 1 << 62;
    pub const no_one_way: u64 = 1 << 61;
    pub const mask: u64 = all | solid | no_one_way;
};

/// A set of layers for raycasts and overlap queries. Build it with `L.mask(&.{ .world, .enemy })`.
/// Triggers are skipped unless `triggers` is set.
pub const LayerMask = struct {
    bits: u64 = 0,
    triggers: bool = false,

    pub const everything: LayerMask = .{ .bits = (1 << max_layers) - 1 };

    pub fn withTriggers(m: LayerMask) LayerMask {
        var r = m;
        r.triggers = true;
        return r;
    }
};

pub fn Layers(E: type) type {
    const info = @typeInfo(E);
    if (info != .@"enum") @compileError("physics2d.Layers expects an enum, found " ++ @typeName(E));
    const n = info.@"enum".field_names.len;
    comptime {
        if (n == 0) @compileError("physics2d.Layers needs at least one layer");
        for (std.enums.values(E)) |v| {
            if (@backingInt(v) < 0 or @backingInt(v) >= max_layers) {
                @compileError("layer " ++ @tagName(v) ++ " of " ++ @typeName(E) ++ " has a value outside 0.." ++ std.fmt.comptimePrint("{d}", .{max_layers - 1}) ++ " (at most " ++ std.fmt.comptimePrint("{d}", .{max_layers}) ++ " layers)");
            }
        }
    }
    return struct {
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        pub const Layer = E;
        pub const Collider2D = components.Collider2D(E);

        pub inline fn bit(layer: E) u64 {
            return @as(u64, 1) << @as(u6, @intCast(@backingInt(layer)));
        }

        pub fn mask(layers: []const E) LayerMask {
            var bits: u64 = 0;
            for (layers) |l| bits |= bit(l);
            return .{ .bits = bits };
        }

        /// Which layers collide with which. Symmetric: `collide(a, b)` also makes b collide with a.
        pub const Matrix = struct {
            // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
            pub const Layer = E;
            rows: [max_layers]u64 = @splat(0),

            pub fn none() Matrix {
                return .{};
            }

            pub fn all() Matrix {
                var m: Matrix = .{};
                for (std.enums.values(E)) |a| m.rows[@intCast(@backingInt(a))] = LayerMask.everything.bits;
                return m;
            }

            pub fn collide(m: *Matrix, a: E, b: E) void {
                m.rows[@intCast(@backingInt(a))] |= bit(b);
                m.rows[@intCast(@backingInt(b))] |= bit(a);
            }

            pub fn ignore(m: *Matrix, a: E, b: E) void {
                m.rows[@intCast(@backingInt(a))] &= ~bit(b);
                m.rows[@intCast(@backingInt(b))] &= ~bit(a);
            }

            pub fn collides(m: Matrix, a: E, b: E) bool {
                return m.rows[@intCast(@backingInt(a))] & bit(b) != 0;
            }
        };
    };
}

test "ecs: physics layers are symmetric and typed" {
    const Layer = enum { a, b, c };
    const L = Layers(Layer);
    var m = L.Matrix.none();
    m.collide(.a, .b);
    try std.testing.expect(m.collides(.a, .b) and m.collides(.b, .a));
    try std.testing.expect(!m.collides(.a, .c) and !m.collides(.a, .a));
    m.ignore(.b, .a);
    try std.testing.expect(!m.collides(.a, .b));
    const mk = L.mask(&.{ .a, .c });
    try std.testing.expectEqual(@as(u64, 0b101), mk.bits);
    try std.testing.expect(!mk.triggers and mk.withTriggers().triggers);
}
