//! Archetype storage. An archetype owns every entity that has exactly one set of components.
//! Rows live in fixed-size chunks. Inside a chunk the entity ids come first, then one contiguous
//! column per data component (SoA), each column start aligned to max(alignof, 64).
const cfg = @import("config.zig");
const reg = @import("registry.zig");
const std = @import("std");

const Entity = cfg.Entity;
const Mask = cfg.Mask;

pub const none_arch: u32 = std.math.maxInt(u32);
pub const none_col: u16 = std.math.maxInt(u16);
pub const ChunkPtr = [*]align(cfg.column_align) u8;

pub const ChunkRef = struct {
    data: ChunkPtr,
    count: u32,
};

/// Recycles chunk memory so spawning and destroying does not hit the allocator in steady state.
pub const ChunkPool = struct {
    alloc: std.mem.Allocator,
    free: std.ArrayList(ChunkPtr) = .empty,

    pub fn get(p: *ChunkPool) ChunkPtr {
        if (p.free.pop()) |c| return c;
        const mem = p.alloc.alignedAlloc(u8, .fromByteUnits(cfg.column_align), cfg.chunk_size) catch @panic("ecs: out of memory (chunk)");
        return mem.ptr;
    }

    pub fn put(p: *ChunkPool, c: ChunkPtr) void {
        p.free.append(p.alloc, c) catch {
            p.alloc.free(c[0..cfg.chunk_size]);
        };
    }

    pub fn deinit(p: *ChunkPool) void {
        for (p.free.items) |c| p.alloc.free(c[0..cfg.chunk_size]);
        p.free.deinit(p.alloc);
    }
};

pub const Archetype = struct {
    id: u32,
    mask: Mask,
    /// Data components (size > 0), ascending by id. Tags are in `mask` only.
    ids: []u16,
    offs: []u32,
    sizes: []u32,
    /// Component id -> column index (`none_col` when the archetype has no column for it).
    col_slot: [cfg.max_components]u16,
    /// Cached transitions: component id -> archetype id after adding / removing it.
    edge_add: [cfg.max_components]u32,
    edge_rem: [cfg.max_components]u32,
    rows_per_chunk: u32,
    /// Rows per unit of parallel work (`cfg.work_unit`), a multiple of the row count that keeps every
    /// column boundary on a cache line, so two workers never write the same line.
    piece_rows: u32,
    chunks: std.ArrayList(ChunkRef) = .empty,
    total_rows: u32 = 0,
    has_deinit: bool,

    pub fn create(alloc: std.mem.Allocator, id: u32, mask: Mask) *Archetype {
        const a = alloc.create(Archetype) catch @panic("ecs: out of memory (archetype)");
        var n_data: usize = 0;
        for (0..cfg.max_components) |c| {
            if (mask.has(@intCast(c)) and reg.components.info(@intCast(c)).size > 0) n_data += 1;
        }
        const ids = alloc.alloc(u16, n_data) catch @panic("ecs: out of memory (archetype)");
        const offs = alloc.alloc(u32, n_data) catch @panic("ecs: out of memory (archetype)");
        const sizes = alloc.alloc(u32, n_data) catch @panic("ecs: out of memory (archetype)");
        a.* = .{
            .id = id,
            .mask = mask,
            .ids = ids,
            .offs = offs,
            .sizes = sizes,
            .col_slot = @splat(none_col),
            .edge_add = @splat(none_arch),
            .edge_rem = @splat(none_arch),
            .rows_per_chunk = 0,
            .piece_rows = 1,
            .has_deinit = false,
        };
        var k: usize = 0;
        for (0..cfg.max_components) |c| {
            if (!mask.has(@intCast(c))) continue;
            const info = reg.components.info(@intCast(c));
            if (info.deinit != null) a.has_deinit = true;
            if (info.size == 0) continue;
            ids[k] = @intCast(c);
            sizes[k] = info.size;
            a.col_slot[c] = @intCast(k);
            k += 1;
        }
        a.layout();
        return a;
    }

    pub fn destroy(a: *Archetype, alloc: std.mem.Allocator, pool: *ChunkPool) void {
        for (a.chunks.items) |c| pool.put(c.data);
        a.chunks.deinit(alloc);
        alloc.free(a.ids);
        alloc.free(a.offs);
        alloc.free(a.sizes);
        alloc.destroy(a);
    }

    /// Picks the largest row count whose columns all fit in one chunk.
    fn layout(a: *Archetype) void {
        var row_bytes: usize = @sizeOf(Entity);
        for (a.sizes) |s| row_bytes += s;
        var n: usize = cfg.chunk_size / row_bytes;
        while (n > 0) : (n -= 1) {
            var off: usize = n * @sizeOf(Entity);
            for (a.ids, 0..) |id, k| {
                const al = @max(reg.components.info(id).alignment, cfg.column_align);
                off = std.mem.alignForward(usize, off, al);
                a.offs[k] = @intCast(off);
                off += n * a.sizes[k];
            }
            if (off <= cfg.chunk_size) break;
        }
        if (n == 0) @panic("ecs: a component set does not fit in one chunk (raise chunk_size in ecs/config.zig)");
        a.rows_per_chunk = @intCast(n);

        var line_rows: usize = 1;
        for (a.sizes) |sz| line_rows = @max(line_rows, std.atomic.cache_line / std.math.gcd(std.atomic.cache_line, sz));
        line_rows = @max(line_rows, std.atomic.cache_line / std.math.gcd(std.atomic.cache_line, @sizeOf(Entity)));
        const want = @max(line_rows, cfg.work_unit / row_bytes / line_rows * line_rows);
        a.piece_rows = @intCast(@min(want, n));
    }

    /// Number of work pieces of one full chunk.
    pub inline fn piecesPerChunk(a: *const Archetype) u32 {
        return (a.rows_per_chunk + a.piece_rows - 1) / a.piece_rows;
    }

    /// Number of work pieces over all chunks. Every chunk but the last is full.
    pub fn pieces(a: *const Archetype) u32 {
        const n: u32 = @intCast(a.chunks.items.len);
        if (n == 0) return 0;
        const last = a.chunks.items[n - 1].count;
        return (n - 1) * a.piecesPerChunk() + (last + a.piece_rows - 1) / a.piece_rows;
    }

    pub inline fn entities(a: *const Archetype, ch: ChunkRef) [*]Entity {
        _ = a;
        return @ptrCast(@alignCast(ch.data));
    }

    pub inline fn column(a: *const Archetype, ch: ChunkRef, col: usize) [*]u8 {
        return ch.data + a.offs[col];
    }

    /// Address of component `id` at (chunk, row); the archetype must have a column for it.
    pub inline fn cellPtr(a: *const Archetype, chunk: u32, row: u32, col: usize) [*]u8 {
        return a.chunks.items[chunk].data + a.offs[col] + @as(usize, row) * a.sizes[col];
    }

    pub const Row = struct { chunk: u32, row: u32 };

    /// Appends a row for `e`. The component columns of the row are uninitialized.
    pub fn pushRow(a: *Archetype, alloc: std.mem.Allocator, pool: *ChunkPool, e: Entity) Row {
        if (a.chunks.items.len == 0 or a.chunks.items[a.chunks.items.len - 1].count == a.rows_per_chunk) {
            a.chunks.append(alloc, .{ .data = pool.get(), .count = 0 }) catch @panic("ecs: out of memory (chunk list)");
        }
        const ci = a.chunks.items.len - 1;
        const ch = &a.chunks.items[ci];
        const row = ch.count;
        ch.count += 1;
        a.total_rows += 1;
        a.entities(ch.*)[row] = e;
        return .{ .chunk = @intCast(ci), .row = row };
    }

    /// Removes a row by moving the archetype's last row into it, so all chunks but the last stay
    /// full. Returns the entity that moved (its location must be patched), or null when the removed
    /// row was the last one.
    pub fn swapRemove(a: *Archetype, pool: *ChunkPool, chunk: u32, row: u32) ?Entity {
        const last_ci = a.chunks.items.len - 1;
        const last = &a.chunks.items[last_ci];
        const last_row = last.count - 1;
        var moved: ?Entity = null;
        if (chunk != last_ci or row != last_row) {
            const dst = a.chunks.items[chunk];
            const ents = a.entities(dst);
            ents[row] = a.entities(last.*)[last_row];
            moved = ents[row];
            for (a.ids, 0..) |_, k| {
                const size = a.sizes[k];
                const d = dst.data + a.offs[k] + @as(usize, row) * size;
                const s = last.data + a.offs[k] + @as(usize, last_row) * size;
                @memcpy(d[0..size], s[0..size]);
            }
        }
        last.count -= 1;
        a.total_rows -= 1;
        if (last.count == 0) {
            pool.put(last.data);
            _ = a.chunks.pop();
        }
        return moved;
    }

    pub fn callDeinits(a: *const Archetype, chunk: u32, row: u32) void {
        for (a.ids, 0..) |id, k| {
            if (reg.components.info(id).deinit) |f| f(a.cellPtr(chunk, row, k));
        }
    }
};

test "ecs: archetype layout keeps every column aligned and inside the chunk" {
    const A = struct { a: [3]f32 };
    const B = struct { x: u8 };
    const C = struct { v: [4]f32 align(16) };
    var mask: Mask = .{};
    mask.set(reg.componentId(A));
    mask.set(reg.componentId(B));
    mask.set(reg.componentId(C));
    const arch = Archetype.create(std.testing.allocator, 0, mask);
    var pool: ChunkPool = .{ .alloc = std.testing.allocator };
    defer pool.deinit();
    defer arch.destroy(std.testing.allocator, &pool);
    try std.testing.expectEqual(@as(usize, std.atomic.cache_line), cfg.column_align);
    try std.testing.expectEqual(@as(usize, 0), cfg.chunk_size % cfg.column_align);
    try std.testing.expect(arch.rows_per_chunk > 100);
    for (arch.offs, arch.sizes) |off, size| {
        try std.testing.expectEqual(@as(usize, 0), off % cfg.column_align);
        try std.testing.expect(off + @as(usize, arch.rows_per_chunk) * size <= cfg.chunk_size);
    }
}
