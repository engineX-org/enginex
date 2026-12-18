//! Compile-time ECS configuration. Nothing else in the ECS may assume the entity width.
const std = @import("std");
const build_options = @import("build_options");
const entity = @import("entity.zig");

/// `-Dentity64=true` switches to 32-bit index + 32-bit generation in a u64.
pub const Entity = entity.EntityType(build_options.entity64);

/// Bytes per chunk. Large enough that one column of a chunk is a long sequential run: with 16 KiB
/// chunks (about 7 KiB per column) iteration over 1M entities ran 2.7x slower than a plain array on a
/// Zen 5 laptop, with identical machine code. Parallel work is split finer, see `work_unit`.
/// Set with `-Dchunk-kib` (default 256). Platforms that commit whole allocations up front, like
/// some consoles, may want a smaller size for worlds with many small archetypes.
pub const chunk_size: usize = @as(usize, build_options.chunk_kib) * 1024;
/// Bytes of rows per unit of parallel work in `parEach`. Several units share one chunk.
pub const work_unit: usize = 16 * 1024;
/// Alignment of every chunk and of every column start inside it: one cache line (128 bytes on
/// Apple silicon), so two workers writing different chunks never share a line.
pub const column_align: usize = std.atomic.cache_line;
pub const max_components: usize = 256;
pub const max_resources: usize = 256;

/// 256-bit set of component ids.
pub const Mask = struct {
    bits: [max_components / 64]u64 = @splat(0),

    pub inline fn set(self: *Mask, id: u16) void {
        self.bits[id >> 6] |= @as(u64, 1) << @as(u6, @truncate(id));
    }
    pub inline fn clear(self: *Mask, id: u16) void {
        self.bits[id >> 6] &= ~(@as(u64, 1) << @as(u6, @truncate(id)));
    }
    pub inline fn has(self: Mask, id: u16) bool {
        return (self.bits[id >> 6] >> @as(u6, @truncate(id))) & 1 != 0;
    }
    pub inline fn with(self: Mask, id: u16) Mask {
        var m = self;
        m.set(id);
        return m;
    }
    pub inline fn without(self: Mask, id: u16) Mask {
        var m = self;
        m.clear(id);
        return m;
    }
    pub inline fn containsAll(self: Mask, other: Mask) bool {
        inline for (0..self.bits.len) |i| if (other.bits[i] & ~self.bits[i] != 0) return false;
        return true;
    }
    pub inline fn intersects(self: Mask, other: Mask) bool {
        inline for (0..self.bits.len) |i| if (self.bits[i] & other.bits[i] != 0) return true;
        return false;
    }
    pub inline fn unite(self: *Mask, other: Mask) void {
        inline for (0..self.bits.len) |i| self.bits[i] |= other.bits[i];
    }
    pub inline fn eql(a: Mask, b: Mask) bool {
        return std.mem.eql(u64, &a.bits, &b.bits);
    }
};

pub const MaskContext = struct {
    pub fn hash(_: MaskContext, m: Mask) u64 {
        return std.hash.Wyhash.hash(0, std.mem.asBytes(&m.bits));
    }
    pub fn eql(_: MaskContext, a: Mask, b: Mask) bool {
        return a.eql(b);
    }
};
