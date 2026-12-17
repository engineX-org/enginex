//! Parent and child transforms. See `ChildOf` for the rules.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const comps = @import("components.zig");

const Transform2D = comps.Transform2D;
const ChildOf = comps.ChildOf;
const Entity = ecs.Entity;

/// Longest chain of children that is resolved. A deeper chain, or a cycle, is left untouched.
pub const max_depth = 16;

/// The world transform of a child with local `c` under `parent`.
pub fn compose(parent: Transform2D, c: ChildOf) Transform2D {
    const cs = @cos(parent.rot);
    const sn = @sin(parent.rot);
    const o = c.offset.mul(parent.scale);
    return .{
        .pos = .{ .x = parent.pos.x + o.x * cs - o.y * sn, .y = parent.pos.y + o.x * sn + o.y * cs },
        .rot = parent.rot + c.rot,
        .scale = parent.scale.mul(c.scale),
    };
}

/// Resolves every child from the root of its chain down, reading only roots' transforms and the
/// `ChildOf` of ancestors, and writing only its own row, so children run in parallel in any order and
/// nothing depends on where the entities sit in memory. Cost is O(depth) per child, no allocation.
fn propagateOne(e: Entity, t: *Transform2D, c: ChildOf, cmd: *ecs.Commands) void {
    if (c.parent.isNull()) return;
    const w = cmd.world;
    var chain: [max_depth]ChildOf = undefined;
    var n: usize = 0;
    var cur = c;
    var base: Transform2D = .{};
    while (true) {
        if (n == max_depth) return;
        chain[n] = cur;
        n += 1;
        const par = cur.parent;
        if (!w.isAlive(par)) {
            cmd.destroy(e);
            return;
        }
        if (w.get(ChildOf, par)) |pc| {
            if (!pc.parent.isNull()) {
                cur = pc.*;
                continue;
            }
        }
        if (w.get(Transform2D, par)) |pt| base = pt.*;
        break;
    }
    var res = base;
    var i = n;
    while (i > 0) {
        i -= 1;
        res = compose(res, chain[i]);
    }
    t.* = res;
}

pub fn propagate(q: ecs.Query(.{ *Transform2D, ChildOf })) void {
    q.parEach(propagateOne);
}
