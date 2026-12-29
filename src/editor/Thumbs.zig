//! The pictures of scene and prefab files in the Assets panel: the `Sprite2D` quads of one instance
//! of the file, drawn with Dear ImGui at any size. A picture samples only the textures the asset
//! cache has loaded and needs no render pass. A sprite with a `SpriteAnimator2D` shows the frame its
//! animator starts on. A file without a visible `Sprite2D`, such as a 3D prefab, has no picture.
const anim = @import("../anim/anim.zig");
const context = @import("context.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const host_mod = @import("host.zig");
const ig = @import("ig.zig");
const m = @import("../math.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const transform = @import("../transform.zig");
const c = ig.c;

const Thumbs = @This();

pub const Quad = struct { texture: []const u8, p: [4]m.Vec2, uv: [4]m.Vec2, tint: m.Color, z: i32 };

pub const Picture = struct {
    quads: []const Quad = &.{},
    bounds: m.Rect = .{},

    /// Draws the picture into the square of `side` points at `at`, on the draw list `dl`.
    pub fn draw(p: *const Picture, o: struct { assets: *RunAssets, dl: *c.ImDrawList, at: ig.ImVec2, side: f32 }) void {
        const extent = @max(p.bounds.size.x, p.bounds.size.y);
        if (extent <= 0) return;
        const k = o.side / extent;
        const origin = m.v2(o.at.x + (o.side - p.bounds.size.x * k) * 0.5, o.at.y + (o.side - p.bounds.size.y * k) * 0.5);
        for (p.quads) |q| {
            const tex = o.assets.texture(q.texture);
            if (tex.view.id == 0) continue;
            var at: [4]ig.ImVec2 = undefined;
            var uv: [4]ig.ImVec2 = undefined;
            for (q.p, q.uv, &at, &uv) |world, texel, *screen, *st| {
                const local = world.sub(p.bounds.pos).scale(k).add(origin);
                screen.* = ig.v2(local.x, local.y);
                st.* = ig.v2(texel.x, texel.y);
            }
            const tint = c.igColorConvertFloat4ToU32(ig.v4(q.tint.r, q.tint.g, q.tint.b, q.tint.a));
            c.ImDrawList_AddImageQuadEx(o.dl, ig.imageRef(tex.view), at[0], at[1], at[2], at[3], uv[0], uv[1], uv[2], uv[3], tint);
        }
    }
};

arena: ?std.heap.ArenaAllocator = null,
pictures: std.StringHashMapUnmanaged(Picture) = .empty,

pub fn clear(t: *Thumbs) void {
    if (t.arena) |*a| a.deinit();
    t.arena = null;
    t.pictures = .empty;
}

/// The picture of the scene or prefab file `path`, built on the first call after a `clear`. A file
/// that does not load has an empty one.
pub fn of(t: *Thumbs, o: struct { gpa: std.mem.Allocator, host: host_mod.Host, assets: *RunAssets, path: []const u8 }) Picture {
    if (t.pictures.get(o.path)) |p| return p;
    if (t.arena == null) t.arena = .init(o.gpa);
    const a = t.arena.?.allocator();
    const key = a.dupe(u8, o.path) catch return .{};
    const picture = build(.{ .a = a, .gpa = o.gpa, .host = o.host, .assets = o.assets, .path = o.path }) catch Picture{};
    t.pictures.put(a, key, picture) catch return .{};
    return picture;
}

fn build(o: struct { a: std.mem.Allocator, gpa: std.mem.Allocator, host: host_mod.Host, assets: *RunAssets, path: []const u8 }) !Picture {
    const gpa = o.gpa;
    var world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
    defer world.deinit();
    const refs = o.host.scene(o.host.ctx);
    var prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = refs.prefabs.reg, .source = refs.prefabs.source });
    prefabs.quiet = true;
    defer prefabs.deinit();
    const plain = try gpa.print(".{{ .version = 1, .entities = .{{ .{{ .id = 1, .prefab = \"{f}\" }} }} }}", .{std.zig.fmtString(o.path)});
    defer gpa.free(plain);
    const text = try scene.dupeZ(gpa, plain);
    defer gpa.free(text);
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&world, &prefabs, o.path, text, .{ .diag = &diag });
    defer loaded.deinit();
    if (o.host.world(o.host.ctx).resource(anim.Anim)) |an| try context.poseAnimators(.{ .world = &world, .loaded = &loaded, .an = an });
    transform.settle2D(&world);

    var quads: std.ArrayList(Quad) = .empty;
    var lo = m.v2(std.math.floatMax(f32), std.math.floatMax(f32));
    var hi = lo.scale(-1);
    var q = world.query(.{ transform.GlobalTransform2D, sprite2d.Sprite2D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(transform.GlobalTransform2D), ch.slice(sprite2d.Sprite2D)) |t, sp| {
            if (!sp.visible or sp.texture.len == 0 or !o.assets.files.has(sp.texture)) continue;
            const sq = sprite2d.quadOf(sp, o.assets.texture(sp.texture));
            const xf = gfx.Xform.make(t.pos, t.rot, t.scale);
            const r = sq.rect;
            var quad: Quad = .{
                .texture = try o.a.dupe(u8, sp.texture),
                .p = .{ r.pos, m.v2(r.end().x, r.pos.y), r.end(), m.v2(r.pos.x, r.end().y) },
                .uv = .{ sq.uv0, m.v2(sq.uv1.x, sq.uv0.y), sq.uv1, m.v2(sq.uv0.x, sq.uv1.y) },
                .tint = sq.tint,
                .z = sp.z,
            };
            for (&quad.p) |*p| {
                p.* = xf.apply(p.*);
                lo = m.v2(@min(lo.x, p.x), @min(lo.y, p.y));
                hi = m.v2(@max(hi.x, p.x), @max(hi.y, p.y));
            }
            try quads.append(o.a, quad);
        }
    }
    if (quads.items.len == 0) return .{};
    std.mem.sort(Quad, quads.items, {}, struct {
        fn before(_: void, x: Quad, y: Quad) bool {
            return x.z < y.z;
        }
    }.before);
    return .{ .quads = quads.items, .bounds = .{ .pos = lo, .size = hi.sub(lo) } };
}
