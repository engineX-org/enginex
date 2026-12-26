const build_options = @import("build_options");
const std = @import("std");

pub const Entity = @import("entity.zig").Entity;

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
/// Alignment of the functions that hold the hot loops: job thunks, system thunks and the pool's
/// claim loops. On Apple M4 a loop of a few instructions runs measurably slower when it crosses a
/// 64-byte boundary. LLVM does not align functions or loops beyond 4 bytes for Apple CPUs and Zig
/// 0.17 has no flag for it, so without this an unrelated change moves where each loop lands.
pub const hot_fn_align = 64;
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
