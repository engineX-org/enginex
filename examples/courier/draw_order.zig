//! The order the world is drawn in, independent of the ECS.
//!
//! A query visits archetypes in the order they were made, and archetypes are made in the order
//! components get ids and entities change shape. Draws at equal z keep submission order, so a
//! draw loop over a query makes the picture depend on that. Every loop whose result depends on
//! order goes through `Ordered` instead: the items are collected, sorted by a key that belongs to
//! the entity, and drawn in key order.
//!
//! The key is the entity's scene id when it has one (file order, then the ids that runtime
//! prefabs take), else its `Spawned` sequence (after every scene id), else the largest key.
const std = @import("std");
const e = @import("enginex");
const gfx = e.gfx;
const ecs = e.ecs;
const m = e.math;
const comps = @import("components.zig");
const SceneId = e.scene.SceneId;
const Transform2D = comps.Transform2D;
const PrevTransform2D = comps.PrevTransform2D;
const alloc = e.fileio.alloc;

pub const no_key: u64 = std.math.maxInt(u64);

/// Key of row `i` of a chunk. Pass the chunk's `SceneId` and `Spawned` columns (empty when the
/// archetype lacks them).
pub fn keyAt(sids: []const SceneId, spawned: []const comps.Spawned, i: usize) u64 {
    if (sids.len > 0) return sids[i].id;
    if (spawned.len > 0) return (@as(u64, 1) << 32) + spawned[i].seq;
    return no_key;
}

/// Items with a key, kept between frames so a frame allocates nothing once the list has grown.
pub fn Ordered(comptime P: type) type {
    return struct {
        const Self = @This();
        pub const Item = struct { key: u64, p: P };

        list: std.ArrayList(Item) = .empty,

        pub fn clear(s: *Self) void {
            s.list.clearRetainingCapacity();
        }

        pub fn add(s: *Self, key: u64, p: P) void {
            s.list.append(alloc, .{ .key = key, .p = p }) catch @panic("oom");
        }

        /// The items by key. The sort is stable, so keyless items keep their collection order.
        pub fn sorted(s: *Self) []const Item {
            std.mem.sort(Item, s.list.items, {}, lessThan);
            return s.list.items;
        }

        fn lessThan(_: void, a: Item, b: Item) bool {
            return a.key < b.key;
        }
    };
}

/// The lights of the world as the renderer takes them, in key order. Appends to `out`.
pub fn lights(w: *ecs.World, alpha: f32, out: *std.ArrayList(gfx.Light)) void {
    const Src = struct { t: comps.GlobalTransform2D, prev: ?PrevTransform2D, l: comps.Light };
    const S = struct {
        var buf: Ordered(Src) = .{};
    };
    S.buf.clear();
    var it = w.query(.{ comps.GlobalTransform2D, ?PrevTransform2D, comps.Light, ?SceneId, ?comps.Spawned }).chunks();
    while (it.next()) |ch| {
        const prevs = ch.slice(PrevTransform2D);
        const sids = ch.slice(SceneId);
        const sps = ch.slice(comps.Spawned);
        for (ch.slice(comps.GlobalTransform2D), ch.slice(comps.Light), 0..) |lt, l, i| {
            if (l.energy <= 0.001) continue;
            S.buf.add(keyAt(sids, sps, i), .{ .t = lt, .prev = if (prevs.len > 0) prevs[i] else null, .l = l });
        }
    }
    for (S.buf.sorted()) |it2| {
        const s = it2.p;
        const p = if (s.prev) |pv| comps.GlobalTransform2D.interpolate(pv, s.t, alpha).pos else s.t.pos;
        out.append(alloc, .{ .pos = p, .color = s.l.color, .intensity = s.l.energy, .radius = 128.0 * s.l.size, .shadow = s.l.shadow }) catch {};
    }
}
