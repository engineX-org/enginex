//! A constrained Delaunay triangulation. Every point is on a grid of 2^-8 pixel (`snap`), so the
//! orientation test is exact in double precision and a point is on an edge or equal to a vertex
//! exactly or not at all. Points go in with `insertPoint`, segments with `insertSegment`. The
//! segments must not cross each other: `arrange.zig` makes a list of segments that meet only at
//! their end points, and a crossing here is `error.Crossing`. Triangle `t` has
//! vertices `v[0..3]` counter clockwise (in the algebraic sense) and edge `i` runs from `v[i]` to
//! `v[i + 1]`; `n[i]` is the triangle across it.
const std = @import("std");

pub const none: u32 = std.math.maxInt(u32);

pub const P = struct { x: f64, y: f64 };

/// `c[i]` is 1 on an edge that is part of a constraint segment, else 0.
pub const Tri = struct {
    v: [3]u32,
    n: [3]u32,
    c: [3]u32 = .{ 0, 0, 0 },
};

pub const grid: f64 = 256;

pub fn snap(v: f64) f64 {
    return @round(v * grid) / grid;
}

/// Exact for points on the grid that are less than 8192 pixels apart.
pub fn orient(a: P, b: P, c: P) f64 {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

fn inCircle(a: P, b: P, c: P, d: P) f64 {
    const adx = a.x - d.x;
    const ady = a.y - d.y;
    const bdx = b.x - d.x;
    const bdy = b.y - d.y;
    const cdx = c.x - d.x;
    const cdy = c.y - d.y;
    return (adx * adx + ady * ady) * (bdx * cdy - cdx * bdy) +
        (bdx * bdx + bdy * bdy) * (cdx * ady - adx * cdy) +
        (cdx * cdx + cdy * cdy) * (adx * bdy - bdx * ady);
}

fn same(a: P, b: P) bool {
    return a.x == b.x and a.y == b.y;
}

const Loc = union(enum) {
    inside: u32,
    edge: struct { t: u32, i: u32 },
    vertex: u32,
};

pub const Cdt = struct {
    gpa: std.mem.Allocator,
    pts: std.ArrayList(P) = .empty,
    tris: std.ArrayList(Tri) = .empty,
    vtri: std.ArrayList(u32) = .empty,
    last: u32 = 0,
    legal: std.ArrayList([2]u32) = .empty,
    segs: std.ArrayList([2]u32) = .empty,
    crossed: std.ArrayList([2]u32) = .empty,
    fresh: std.ArrayList([2]u32) = .empty,
    flips: u32 = 0,

    pub const Error = error{ OutOfMemory, Stuck, Crossing };

    /// `lo` and `hi` hold every point that will be inserted.
    pub fn init(gpa: std.mem.Allocator, lo: P, hi: P) !Cdt {
        var c: Cdt = .{ .gpa = gpa };
        const cx = snap((lo.x + hi.x) * 0.5);
        const cy = snap((lo.y + hi.y) * 0.5);
        const r = snap(4 * @max(hi.x - lo.x, hi.y - lo.y) + 64);
        try c.pts.append(gpa, .{ .x = cx - 3 * r, .y = cy - r });
        try c.pts.append(gpa, .{ .x = cx + 3 * r, .y = cy - r });
        try c.pts.append(gpa, .{ .x = cx, .y = cy + 3 * r });
        try c.vtri.appendNTimes(gpa, 0, 3);
        try c.tris.append(gpa, .{ .v = .{ 0, 1, 2 }, .n = .{ none, none, none } });
        return c;
    }

    pub fn deinit(c: *Cdt) void {
        c.pts.deinit(c.gpa);
        c.tris.deinit(c.gpa);
        c.vtri.deinit(c.gpa);
        c.legal.deinit(c.gpa);
        c.segs.deinit(c.gpa);
        c.crossed.deinit(c.gpa);
        c.fresh.deinit(c.gpa);
    }

    pub fn bytes(c: *const Cdt) usize {
        return c.pts.capacity * @sizeOf(P) + c.tris.capacity * @sizeOf(Tri) + c.vtri.capacity * 4;
    }

    fn pt(c: *const Cdt, v: u32) P {
        return c.pts.items[v];
    }

    fn setV(c: *Cdt, t: u32) void {
        for (c.tris.items[t].v) |v| c.vtri.items[v] = t;
    }

    fn relink(c: *Cdt, t: u32, old: u32, new: u32) void {
        if (t == none) return;
        const tr = &c.tris.items[t];
        for (0..3) |k| {
            if (tr.n[k] == old) {
                tr.n[k] = new;
                return;
            }
        }
    }

    fn edgeTo(c: *const Cdt, u: u32, t: u32) u32 {
        const tr = c.tris.items[u];
        for (0..3) |k| if (tr.n[k] == t) return @intCast(k);
        unreachable;
    }

    fn locate(c: *Cdt, p: P) ?Loc {
        var t = c.last;
        var steps: usize = 0;
        const limit = c.tris.items.len * 2 + 16;
        walk: while (steps < limit) : (steps += 1) {
            const tr = c.tris.items[t];
            const start = steps % 3;
            for (0..3) |k| {
                const i = (start + k) % 3;
                if (orient(c.pt(tr.v[i]), c.pt(tr.v[(i + 1) % 3]), p) < 0) {
                    if (tr.n[i] == none) break :walk;
                    t = tr.n[i];
                    continue :walk;
                }
            }
            c.last = t;
            return c.classify(t, p);
        }
        for (c.tris.items, 0..) |tr, ti| {
            var ok = true;
            for (0..3) |i| {
                if (orient(c.pt(tr.v[i]), c.pt(tr.v[(i + 1) % 3]), p) < 0) ok = false;
            }
            if (ok) {
                c.last = @intCast(ti);
                return c.classify(@intCast(ti), p);
            }
        }
        return null;
    }

    fn classify(c: *Cdt, t: u32, p: P) Loc {
        const tr = c.tris.items[t];
        for (0..3) |i| {
            if (same(c.pt(tr.v[i]), p)) return .{ .vertex = tr.v[i] };
        }
        for (0..3) |i| {
            if (orient(c.pt(tr.v[i]), c.pt(tr.v[(i + 1) % 3]), p) == 0 and tr.n[i] != none) return .{ .edge = .{ .t = t, .i = @intCast(i) } };
        }
        return .{ .inside = t };
    }

    fn flip(c: *Cdt, t: u32, i: u32) void {
        const tr = c.tris.items[t];
        const u = tr.n[i];
        const j = c.edgeTo(u, t);
        const ur = c.tris.items[u];
        const a = tr.v[i];
        const b = tr.v[(i + 1) % 3];
        const cc = tr.v[(i + 2) % 3];
        const d = ur.v[(j + 2) % 3];
        const nbc = tr.n[(i + 1) % 3];
        const nca = tr.n[(i + 2) % 3];
        const nad = ur.n[(j + 1) % 3];
        const ndb = ur.n[(j + 2) % 3];
        const fbc = tr.c[(i + 1) % 3];
        const fca = tr.c[(i + 2) % 3];
        const fad = ur.c[(j + 1) % 3];
        const fdb = ur.c[(j + 2) % 3];
        c.tris.items[t] = .{ .v = .{ cc, a, d }, .n = .{ nca, nad, u }, .c = .{ fca, fad, 0 } };
        c.tris.items[u] = .{ .v = .{ cc, d, b }, .n = .{ t, ndb, nbc }, .c = .{ 0, fdb, fbc } };
        c.relink(nbc, t, u);
        c.relink(nad, u, t);
        c.setV(t);
        c.setV(u);
        c.flips += 1;
    }

    fn legalize(c: *Cdt) !void {
        var budget: usize = c.tris.items.len * 64 + 4096;
        while (c.legal.pop()) |e| {
            if (budget == 0) {
                c.legal.clearRetainingCapacity();
                return;
            }
            budget -= 1;
            const t = e[0];
            const i = e[1];
            const tr = c.tris.items[t];
            if (tr.c[i] != 0 or tr.n[i] == none) continue;
            const u = tr.n[i];
            const j = c.edgeTo(u, t);
            const d = c.tris.items[u].v[(j + 2) % 3];
            const a = c.pt(tr.v[i]);
            const b = c.pt(tr.v[(i + 1) % 3]);
            const cc = c.pt(tr.v[(i + 2) % 3]);
            const dp = c.pt(d);
            if (inCircle(a, b, cc, dp) <= 0) continue;
            if (orient(cc, a, dp) <= 0 or orient(cc, dp, b) <= 0) continue;
            c.flip(t, i);
            try c.legal.append(c.gpa, .{ t, 0 });
            try c.legal.append(c.gpa, .{ t, 1 });
            try c.legal.append(c.gpa, .{ u, 1 });
            try c.legal.append(c.gpa, .{ u, 2 });
        }
    }

    pub fn insertPoint(c: *Cdt, p: P) Error!u32 {
        const loc = c.locate(p) orelse return error.Stuck;
        switch (loc) {
            .vertex => |v| return v,
            .inside => |t| {
                const v: u32 = @intCast(c.pts.items.len);
                try c.pts.append(c.gpa, p);
                try c.vtri.append(c.gpa, t);
                const t1: u32 = @intCast(c.tris.items.len);
                const t2 = t1 + 1;
                const tr = c.tris.items[t];
                try c.tris.append(c.gpa, undefined);
                try c.tris.append(c.gpa, undefined);
                const a = tr.v[0];
                const b = tr.v[1];
                const cc = tr.v[2];
                c.tris.items[t] = .{ .v = .{ a, b, v }, .n = .{ tr.n[0], t1, t2 }, .c = .{ tr.c[0], 0, 0 } };
                c.tris.items[t1] = .{ .v = .{ b, cc, v }, .n = .{ tr.n[1], t2, t }, .c = .{ tr.c[1], 0, 0 } };
                c.tris.items[t2] = .{ .v = .{ cc, a, v }, .n = .{ tr.n[2], t, t1 }, .c = .{ tr.c[2], 0, 0 } };
                c.relink(tr.n[1], t, t1);
                c.relink(tr.n[2], t, t2);
                c.setV(t);
                c.setV(t1);
                c.setV(t2);
                try c.legal.append(c.gpa, .{ t, 0 });
                try c.legal.append(c.gpa, .{ t1, 0 });
                try c.legal.append(c.gpa, .{ t2, 0 });
                try c.legalize();
                return v;
            },
            .edge => |ed| {
                const t = ed.t;
                const i = ed.i;
                const tr = c.tris.items[t];
                const u = tr.n[i];
                const j = c.edgeTo(u, t);
                const ur = c.tris.items[u];
                const a = tr.v[i];
                const b = tr.v[(i + 1) % 3];
                const cc = tr.v[(i + 2) % 3];
                const d = ur.v[(j + 2) % 3];
                const nbc = tr.n[(i + 1) % 3];
                const nca = tr.n[(i + 2) % 3];
                const nad = ur.n[(j + 1) % 3];
                const ndb = ur.n[(j + 2) % 3];
                const cf = tr.c[i];
                const fbc = tr.c[(i + 1) % 3];
                const fca = tr.c[(i + 2) % 3];
                const fad = ur.c[(j + 1) % 3];
                const fdb = ur.c[(j + 2) % 3];
                const v: u32 = @intCast(c.pts.items.len);
                try c.pts.append(c.gpa, p);
                try c.vtri.append(c.gpa, t);
                const tb: u32 = @intCast(c.tris.items.len);
                const ua = tb + 1;
                try c.tris.append(c.gpa, undefined);
                try c.tris.append(c.gpa, undefined);
                c.tris.items[t] = .{ .v = .{ a, v, cc }, .n = .{ ua, tb, nca }, .c = .{ cf, 0, fca } };
                c.tris.items[tb] = .{ .v = .{ v, b, cc }, .n = .{ u, nbc, t }, .c = .{ cf, fbc, 0 } };
                c.tris.items[u] = .{ .v = .{ b, v, d }, .n = .{ tb, ua, ndb }, .c = .{ cf, 0, fdb } };
                c.tris.items[ua] = .{ .v = .{ v, a, d }, .n = .{ t, nad, u }, .c = .{ cf, fad, 0 } };
                c.relink(nbc, t, tb);
                c.relink(nad, u, ua);
                c.setV(t);
                c.setV(tb);
                c.setV(u);
                c.setV(ua);
                try c.legal.append(c.gpa, .{ t, 2 });
                try c.legal.append(c.gpa, .{ tb, 1 });
                try c.legal.append(c.gpa, .{ u, 2 });
                try c.legal.append(c.gpa, .{ ua, 1 });
                try c.legalize();
                return v;
            },
        }
    }

    fn findEdge(c: *Cdt, p: u32, q: u32) ?[2]u32 {
        const t0 = c.vtri.items[p];
        var back = false;
        var t = t0;
        var guard: usize = 0;
        while (guard < 8192) : (guard += 1) {
            const tr = c.tris.items[t];
            var i: u32 = 0;
            while (i < 3 and tr.v[i] != p) i += 1;
            if (i == 3) return null;
            if (tr.v[(i + 1) % 3] == q) return .{ t, i };
            if (tr.v[(i + 2) % 3] == q) return .{ t, (i + 2) % 3 };
            const nx = if (back) tr.n[i] else tr.n[(i + 2) % 3];
            if (nx == none) {
                if (back) return null;
                back = true;
                t = t0;
                continue;
            }
            t = nx;
            if (t == t0) return null;
        }
        return null;
    }

    fn markEdge(c: *Cdt, t: u32, i: u32, id: u32) void {
        c.tris.items[t].c[i] = id;
        const u = c.tris.items[t].n[i];
        if (u != none) c.tris.items[u].c[c.edgeTo(u, t)] = id;
    }

    /// Makes the edge `a`-`b` a constraint. A vertex that lies on the segment splits it.
    pub fn insertSegment(c: *Cdt, a: u32, b: u32) Error!void {
        c.segs.clearRetainingCapacity();
        try c.segs.append(c.gpa, .{ a, b });
        var budget: usize = 1000 + c.pts.items.len * 8;
        while (c.segs.pop()) |s| {
            if (s[0] == s[1]) continue;
            if (budget == 0) return error.Stuck;
            budget -= 1;
            try c.insertOne(s[0], s[1]);
        }
    }

    fn onSegment(c: *const Cdt, a: u32, b: u32, w: u32) bool {
        const pa = c.pt(a);
        const pb = c.pt(b);
        const pw = c.pt(w);
        if (orient(pa, pb, pw) != 0) return false;
        const d1 = (pw.x - pa.x) * (pb.x - pa.x) + (pw.y - pa.y) * (pb.y - pa.y);
        const d2 = (pw.x - pb.x) * (pa.x - pb.x) + (pw.y - pb.y) * (pa.y - pb.y);
        return d1 > 0 and d2 > 0;
    }

    fn insertOne(c: *Cdt, a: u32, b: u32) Error!void {
        const id: u32 = 1;
        const pa = c.pt(a);
        const pb = c.pt(b);
        const t0 = c.vtri.items[a];
        var t = t0;
        var first: ?[2]u32 = null;
        var guard: usize = 0;
        var back = false;
        while (guard < 16384) : (guard += 1) {
            const tr = c.tris.items[t];
            var i: u32 = 0;
            while (i < 3 and tr.v[i] != a) i += 1;
            if (i == 3) return error.Stuck;
            const p1 = tr.v[(i + 1) % 3];
            const p2 = tr.v[(i + 2) % 3];
            if (p1 == b) {
                c.markEdge(t, i, id);
                return;
            }
            if (p2 == b) {
                c.markEdge(t, (i + 2) % 3, id);
                return;
            }
            if (c.onSegment(a, b, p1)) {
                try c.segs.append(c.gpa, .{ p1, b });
                try c.segs.append(c.gpa, .{ a, p1 });
                return;
            }
            if (c.onSegment(a, b, p2)) {
                try c.segs.append(c.gpa, .{ p2, b });
                try c.segs.append(c.gpa, .{ a, p2 });
                return;
            }
            if (orient(pa, pb, c.pt(p1)) < 0 and orient(pa, pb, c.pt(p2)) > 0) {
                first = .{ t, (i + 1) % 3 };
                break;
            }
            var nx = tr.n[(i + 2) % 3];
            if (back) nx = tr.n[i];
            if (nx == none) {
                if (back) break;
                back = true;
                t = t0;
                continue;
            }
            t = nx;
            if (t == t0) break;
        }
        const f = first orelse return error.Stuck;
        c.crossed.clearRetainingCapacity();
        var tc = f[0];
        var ei = f[1];
        var p = c.tris.items[tc].v[ei];
        var q = c.tris.items[tc].v[(ei + 1) % 3];
        while (true) {
            if (c.tris.items[tc].c[ei] != 0) return error.Crossing;
            try c.crossed.append(c.gpa, .{ p, q });
            const u = c.tris.items[tc].n[ei];
            if (u == none) return error.Stuck;
            const j = c.edgeTo(u, tc);
            const w = c.tris.items[u].v[(j + 2) % 3];
            if (w == b) break;
            if (c.onSegment(a, b, w)) {
                try c.segs.append(c.gpa, .{ w, b });
                try c.segs.append(c.gpa, .{ a, w });
                return;
            }
            if (orient(pa, pb, c.pt(w)) > 0) {
                ei = (j + 1) % 3;
                q = w;
            } else {
                ei = (j + 2) % 3;
                p = w;
            }
            tc = u;
        }
        try c.retriangulate(a, b, id);
    }

    fn retriangulate(c: *Cdt, a: u32, b: u32, id: u32) Error!void {
        const pa = c.pt(a);
        const pb = c.pt(b);
        c.fresh.clearRetainingCapacity();
        var head: usize = 0;
        var guard: usize = 0;
        const limit = c.crossed.items.len * c.crossed.items.len * 4 + 1000;
        while (head < c.crossed.items.len) {
            guard += 1;
            if (guard > limit) return error.Stuck;
            const e = c.crossed.items[head];
            head += 1;
            const found = c.findEdge(e[0], e[1]) orelse return error.Stuck;
            const t = found[0];
            const i = found[1];
            const tr = c.tris.items[t];
            const u = tr.n[i];
            if (u == none) return error.Stuck;
            const j = c.edgeTo(u, t);
            const a2 = tr.v[i];
            const b2 = tr.v[(i + 1) % 3];
            const cc = tr.v[(i + 2) % 3];
            const d = c.tris.items[u].v[(j + 2) % 3];
            if (orient(c.pt(cc), c.pt(a2), c.pt(d)) <= 0 or orient(c.pt(cc), c.pt(d), c.pt(b2)) <= 0) {
                try c.crossed.append(c.gpa, e);
                continue;
            }
            c.flip(t, i);
            const sc = orient(pa, pb, c.pt(cc));
            const sd = orient(pa, pb, c.pt(d));
            if ((sc < 0 and sd > 0) or (sc > 0 and sd < 0)) {
                try c.crossed.append(c.gpa, .{ cc, d });
            } else {
                try c.fresh.append(c.gpa, .{ cc, d });
            }
        }
        const f = c.findEdge(a, b) orelse return error.Stuck;
        c.markEdge(f[0], f[1], id);
        for (c.fresh.items) |e| {
            const fe = c.findEdge(e[0], e[1]) orelse continue;
            try c.legal.append(c.gpa, .{ fe[0], fe[1] });
        }
        try c.legalize();
    }
};
