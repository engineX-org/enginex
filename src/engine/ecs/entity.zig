//! Entity handle: an index into the world's slot table plus a generation that is bumped every
//! time the slot is recycled. The width is picked here and nowhere else.
const std = @import("std");

/// `wide == false`: 20-bit index and 12-bit generation in a u32.
/// `wide == true`: 32-bit index and 32-bit generation in a u64.
pub fn EntityType(comptime wide: bool) type {
    return packed struct {
        const Self = @This();

        pub const Index = if (wide) u32 else u20;
        pub const Gen = if (wide) u32 else u12;
        /// The integer the handle packs into.
        pub const Bits = if (wide) u64 else u32;

        index: Index,
        generation: Gen,

        /// The all-ones index is reserved for the null handle.
        pub const max_index: Index = std.math.maxInt(Index) - 1;
        pub const null_entity: Self = .{ .index = std.math.maxInt(Index), .generation = 0 };

        pub inline fn isNull(self: Self) bool {
            return self.index == std.math.maxInt(Index);
        }

        pub inline fn eql(a: Self, b: Self) bool {
            return a.toBits() == b.toBits();
        }

        pub inline fn toBits(self: Self) Bits {
            return @bitCast(self);
        }

        pub inline fn fromBits(bits: Bits) Self {
            return @bitCast(bits);
        }
    };
}

test "ecs: entity packs into the configured width" {
    inline for (.{ false, true }) |wide| {
        const E = EntityType(wide);
        try std.testing.expectEqual(if (wide) @as(usize, 8) else 4, @sizeOf(E));
        const e: E = .{ .index = 12345, .generation = 7 };
        try std.testing.expect(E.fromBits(e.toBits()).eql(e));
        try std.testing.expect(!e.isNull());
        try std.testing.expect(E.null_entity.isNull());
        try std.testing.expect(!e.eql(.{ .index = 12345, .generation = 8 }));
        try std.testing.expect(E.max_index < std.math.maxInt(E.Index));
    }
    try std.testing.expectEqual(@as(u32, 1 << 20) - 2, EntityType(false).max_index);
}
