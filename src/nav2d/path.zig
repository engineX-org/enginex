const m = @import("../math.zig");
const std = @import("std");

pub const Vec2 = m.Vec2;

pub const Status = enum {
    none,
    /// The path reaches the target (or the nearest point of the mesh to it).
    found,
    /// The target cannot be reached: the path ends at the nearest point it can.
    partial,
};

pub const Path = struct {
    pub const max_corners = 128;
    corners: [max_corners]Vec2 = undefined,
    len: u32 = 0,
    status: Status = .none,
    expanded: u32 = 0,

    pub fn slice(p: *const Path) []const Vec2 {
        return p.corners[0..p.len];
    }

    pub fn push(p: *Path, v: Vec2) void {
        if (p.len > 0 and p.corners[p.len - 1].x == v.x and p.corners[p.len - 1].y == v.y) return;
        if (p.len == max_corners) {
            p.corners[max_corners - 1] = v;
            return;
        }
        p.corners[p.len] = v;
        p.len += 1;
    }

    pub fn length(p: *const Path) f32 {
        var s: f32 = 0;
        var i: usize = 1;
        while (i < p.len) : (i += 1) s += p.corners[i].dist(p.corners[i - 1]);
        return s;
    }

    pub fn hashInto(p: *const Path, h: *std.hash.Wyhash) void {
        h.update(std.mem.asBytes(&p.len));
        const st: u8 = @backingInt(p.status);
        h.update(std.mem.asBytes(&st));
        h.update(std.mem.sliceAsBytes(p.corners[0..p.len]));
    }
};

/// A binary min heap of (key, id). Ties break by id, so the order never depends on insertion order.
pub const Heap = struct {
    pub const Item = struct { f: f32, id: u32 };
    items: std.ArrayList(Item) = .empty,

    fn less(a: Item, b: Item) bool {
        return a.f < b.f or (a.f == b.f and a.id < b.id);
    }

    pub fn deinit(h: *Heap, gpa: std.mem.Allocator) void {
        h.items.deinit(gpa);
    }

    pub fn push(h: *Heap, gpa: std.mem.Allocator, it: Item) !void {
        try h.items.append(gpa, it);
        const a = h.items.items;
        var i = a.len - 1;
        while (i > 0) {
            const parent = (i - 1) / 2;
            if (!less(a[i], a[parent])) break;
            std.mem.swap(Item, &a[i], &a[parent]);
            i = parent;
        }
    }

    pub fn pop(h: *Heap) ?Item {
        if (h.items.items.len == 0) return null;
        const top = h.items.items[0];
        const last = h.items.pop().?;
        const a = h.items.items;
        if (a.len > 0) {
            a[0] = last;
            var i: usize = 0;
            while (true) {
                const l = 2 * i + 1;
                const r = l + 1;
                var s = i;
                if (l < a.len and less(a[l], a[s])) s = l;
                if (r < a.len and less(a[r], a[s])) s = r;
                if (s == i) break;
                std.mem.swap(Item, &a[i], &a[s]);
                i = s;
            }
        }
        return top;
    }
};
