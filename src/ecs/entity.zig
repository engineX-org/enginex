//! Entity handle: an index into the world's slot table plus a generation that is bumped every
//! time the slot is recycled. The width is picked here and nowhere else.
const std = @import("std");

/// A 20-bit index and a 12-bit generation in a u32.
pub const Entity = packed struct {
    pub const Index = u20;
    pub const Gen = u12;
    pub const Bits = u32;

    index: Index,
    generation: Gen,

    /// The all-ones index is reserved for the null handle.
    pub const max_index: Index = std.math.maxInt(Index) - 1;
    pub const null_entity: Entity = .{ .index = std.math.maxInt(Index), .generation = 0 };

    pub inline fn isNull(self: Entity) bool {
        return self.index == std.math.maxInt(Index);
    }

    pub inline fn eql(a: Entity, b: Entity) bool {
        return a.toBits() == b.toBits();
    }

    pub inline fn toBits(self: Entity) Bits {
        return @bitCast(self);
    }

    pub inline fn fromBits(bits: Bits) Entity {
        return @bitCast(bits);
    }
};

test "ecs: an entity packs into 32 bits" {
    try std.testing.expectEqual(@as(usize, 4), @sizeOf(Entity));
    const e: Entity = .{ .index = 12345, .generation = 7 };
    try std.testing.expect(Entity.fromBits(e.toBits()).eql(e));
    try std.testing.expect(!e.isNull());
    try std.testing.expect(Entity.null_entity.isNull());
    try std.testing.expect(!e.eql(.{ .index = 12345, .generation = 8 }));
    try std.testing.expectEqual(@as(u32, 1 << 20) - 2, Entity.max_index);
}
