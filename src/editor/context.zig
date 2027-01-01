//! The context preview of a tab: the scene that instances the file being edited, drawn greyed out
//! around it, in the Scene view only.
//!
//! The editor builds it itself, for any game: the context scene is loaded into a world of its own with
//! the game's registry and prefab source, the instances of the edited file are left out (`leaveOut`),
//! the world is never ticked, and nothing in it has a place in the Hierarchy, the picking or a save.
//! It is drawn into commands that only the Scene view runs (`gfx.Canvas.context`, `z_bias`), so the Game
//! view and every non-editor frame never see it.
//!
//! A game can add to this with optional `Host` hooks, all about its own world data and drawing:
//!
//!     editorContextPrepare(g, world, loaded) ?*anyopaque   // spawn-state setup (its finalize); returns its state
//!     editorContextDraw(g, state, world, canvas, style)     // draw `world` with the game's own renderers
//!     editorContextFree(g, state)
//!
//! Without `editorContextDraw` the editor draws what it can know about any game: for each entity with a
//! `GlobalTransform2D`, the `sprite2d.Sprite2D` it has, and the outlines `editorShapesIn(g, world, e, out)`
//! gives, else a marker.
//!
//! A `Sprite2D` with a `SpriteAnimator2D` is drawn with its animator's frame, taken when the context is
//! built from the `anim.Anim` resource of the game's world. Without that resource it keeps the region its
//! file gives.
//!
//! A 3D context (its entities carry `Transform3D`) needs no hooks: the world is placed so the edited
//! file sits where the instance did (`Placement`), and `attach3D` hands it to the 3D renderer
//! (`Render3d.setContext`), which draws its models dimmed and lets its lights light the view.
const anim = @import("../anim/anim.zig");
const collider2d = @import("collider2d.zig");
const console = @import("console.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const host_mod = @import("host.zig");
const m = @import("../math.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const std = @import("std");
const transform = @import("../transform.zig");

/// What `Doc` builds a context from. `bytes` is only valid during the call.
pub const Request = struct {
    /// The context scene as the files have it.
    bytes: []const u8,
    /// The file the tab edits, as a scene file's `.prefab` names it.
    hide: []const u8,
    /// Where `bytes` comes from (for messages).
    path: []const u8,
    /// Where a context scene that does not load is reported.
    console: *console.Console,
};

/// How a context is drawn: `tint` is multiplied into every colour of the canvas, `alpha` is how much
/// of their light a game should keep for lights of the context, `shift` how far the context is moved
/// (it is drawn at minus `shift`; a game that puts lights in world space has to move them itself).
pub const DrawStyle = struct {
    tint: m.Color = m.Color.rgba(0.85, 0.87, 0.95, 0.55),
    alpha: f32 = 0.5,
    shift: m.Vec2 = .{},
};

/// The context commands sit this far behind the scene's own (z).
pub const z_back: i32 = -1000;

pub const Context = struct {
    gpa: std.mem.Allocator,
    world: ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    /// How far the edited file sits from where the context puts it; the context is drawn at minus this.
    offset: m.Vec2 = .{},
    /// 2D: how the context is drawn so the edited file's root keeps its place: the moves, turns and
    /// scales of the levels between the file and the scene undone. Null when there is no instance.
    map2: ?transform.GlobalTransform2D = null,
    /// How many instances of the edited file the context scene held; the first gave the place.
    instances: usize = 0,
    /// The context has 3D entities: the 3D renderer draws it (`attach3D`), not the canvas.
    is3d: bool = false,
    /// The game's state for this context (`editorContextPrepare`).
    state: ?*anyopaque = null,
    path: []u8,

    /// Builds the context of `req`. The world is owned by the result, on the heap: it points into itself.
    pub fn create(gpa: std.mem.Allocator, host: host_mod.Host, req: Request) !*Context {
        const c = try gpa.create(Context);
        errdefer gpa.destroy(c);
        c.gpa = gpa;
        c.world = try ecs.World.init(.{ .gpa = gpa, .threads = 0, .link = null });
        errdefer c.world.deinit();
        const refs = host.scene(host.ctx);
        c.prefabs = scene.Prefabs.init(.{ .gpa = gpa, .reg = refs.prefabs.reg, .source = refs.prefabs.source });
        c.prefabs.quiet = true;
        errdefer c.prefabs.deinit();
        const z = try scene.dupeZ(gpa, req.bytes);
        defer gpa.free(z);
        var diag: scene.Diag = .{};
        c.loaded = scene.loadBytes(&c.world, &c.prefabs, req.path, z, .{ .diag = &diag }) catch |err| {
            req.console.err("the context scene {s} does not load: {s}", .{ req.path, diag.message() });
            return err;
        };
        for (c.loaded.problems) |p| req.console.add(.err, p);
        errdefer c.loaded.deinit();
        c.path = try gpa.dupe(u8, req.path);
        const place = leaveOutPlace(&c.world, &c.prefabs, req.hide);
        c.offset = place.offset;
        c.map2 = place.map2;
        c.instances = place.count;
        c.is3d = place3(&c.world, place.in3);
        if (host.world(host.ctx).resource(anim.Anim)) |an| try poseAnimators(.{ .world = &c.world, .loaded = &c.loaded, .an = an });
        c.state = if (host.contextPrepare) |f| f(host.ctx, &c.world, &c.loaded) else null;
        transform.settle2D(&c.world);
        return c;
    }

    pub fn destroy(c: *Context, host: host_mod.Host) void {
        if (host.contextFree) |f| f(host.ctx, c.state);
        c.loaded.deinit();
        c.world.deinit();
        c.prefabs.deinit();
        c.gpa.free(c.path);
        c.gpa.destroy(c);
    }

    /// Call it once a frame after the game recorded its own.
    pub fn draw(c: *Context, loaded: *RunAssets, host: host_mod.Host, cv: *gfx.Canvas) void {
        const saved = .{ cv.xf, cv.z, cv.modulate, cv.blend, cv.context, cv.z_bias };
        defer {
            cv.xf = saved[0];
            cv.z = saved[1];
            cv.modulate = saved[2];
            cv.blend = saved[3];
            cv.context = saved[4];
            cv.z_bias = saved[5];
        }
        const style: DrawStyle = .{ .shift = c.offset };
        cv.xf = if (c.map2) |mp| gfx.Xform.make(mp.pos, mp.rot, mp.scale) else gfx.Xform.make(c.offset.scale(-1), 0, m.Vec2.one);
        cv.modulate = style.tint;
        cv.context = true;
        cv.z_bias = z_back;
        cv.z = 0;
        cv.blend = .alpha;
        if (host.contextDraw) |f| return f(host.ctx, c.state, &c.world, cv, style);
        drawFallback(c, loaded, host, cv);
    }
};

/// Gives every `Sprite2D` of `world` that has a `SpriteAnimator2D` the frame its animator shows first,
/// for a world that is drawn and never ticked. A texture the animator names is copied into `loaded`.
pub fn poseAnimators(o: struct { world: *ecs.World, loaded: *scene.LoadResult, an: *anim.Anim }) std.mem.Allocator.Error!void {
    var q = o.world.query(.{ anim.SpriteAnimator2D, *sprite2d.Sprite2D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(anim.SpriteAnimator2D), ch.slice(sprite2d.Sprite2D)) |*a, *sp| {
            const saved = sp.texture;
            if (!anim.sprite_anim.pose(o.an, a, sp)) continue;
            if (sp.texture.ptr != saved.ptr) sp.texture = try o.loaded.allocator().dupe(u8, sp.texture);
        }
    }
}

/// Hands the 3D context of the open tab to the renderer for the frame, or takes the last one away.
/// Call it once a frame, with the document's context or null, and the renderer of the run.
pub fn attach3D(cx: ?*Context, gx: *gfx.Gfx) void {
    gx.r3d.setContext(if (cx) |c| (if (c.is3d) &c.world else null) else null);
}

const ink = m.Color.rgba(0.85, 0.87, 0.95, 1);
const fill = m.Color.rgba(0.55, 0.6, 0.75, 0.35);

fn drawFallback(c: *Context, loaded: *RunAssets, host: host_mod.Host, cv: *gfx.Canvas) void {
    var q = c.world.query(.{transform.GlobalTransform2D}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(transform.GlobalTransform2D)) |e, t| {
            var list: host_mod.ShapeList = .{};
            if (collider2d.Collider.of(.{ .reg = c.prefabs.reg, .world = &c.world, .e = e })) |held| list.add(held.outline(0));
            if (host.shapesIn) |f| f(host.ctx, &c.world, e, &list);
            if (c.world.get(sprite2d.Sprite2D, e)) |sp| {
                var plain = sp.*;
                plain.lit = false;
                sprite2d.drawIn(.{ .assets = loaded, .cv = cv, .t = t.local(), .sp = plain });
            } else if (list.len == 0) list.add(.{ .kind = .marker, .geom = .{ .point = t.pos } });
            for (list.slice()) |s| drawShape(cv, s);
        }
    }
}

fn drawShape(cv: *gfx.Canvas, s: host_mod.Shape) void {
    switch (s.geom) {
        .rect => |r| {
            cv.rect(r, fill);
            cv.rectOutline(r, ink, 2);
        },
        .quad => |q| {
            cv.quad(.{ .tex = null, .repeat = false, .p = q, .uv = @splat(.{}), .col = @splat(fill) });
            for (q, 0..) |a, i| cv.line(a, q[(i + 1) % 4], ink, 2);
        },
        .circle => |g| {
            cv.circle(g.c, g.r, fill);
        },
        .capsule => |g| {
            cv.line(g.a, g.b, fill, g.r * 2);
            cv.circle(g.a, g.r, fill);
            cv.circle(g.b, g.r, fill);
        },
        .point => |p| {
            cv.line(p.add(m.v2(-6, 0)), p.add(m.v2(6, 0)), ink, 2);
            cv.line(p.add(m.v2(0, -6)), p.add(m.v2(0, 6)), ink, 2);
        },
    }
}

/// Destroys every instance of `hide` in `world`, direct or inside another file (the roots and their
/// tree nodes, and only those), and returns how far the first of them sat from where the file puts its
/// root: the context is shifted by minus that, so the edited file, shown where its file puts it, lines
/// up with the rest. Zero when the context has no instance of the file, or one that was not moved.
pub fn leaveOut(world: *ecs.World, prefabs: *scene.Prefabs, hide: []const u8) m.Vec2 {
    return leaveOutPlace(world, prefabs, hide).offset;
}

/// Where a 3D instance sat in its scene and where its file puts the root.
pub const Place3 = struct { file: transform.GlobalTransform3D, inst: transform.GlobalTransform3D };

pub const Placement = struct {
    /// 2D: the instance's position minus the position its file gives the root.
    offset: m.Vec2 = .{},
    /// 2D: the transform that carries the context into the edited file's space (position, turn and
    /// scale of every level), when both ends have a `Transform2D`.
    map2: ?transform.GlobalTransform2D = null,
    in3: ?Place3 = null,
    /// How many instances of the file the world held (the first one gave the place).
    count: usize = 0,
};

/// One instance of the edited file in the world: the entity of its root, and the nodes it spans.
const Hit = struct {
    /// The root entity of the instance that holds it (the one with the `PrefabLink`).
    holder: ecs.Entity,
    /// The node of the holder's file where the instance's root sits; 0 when the holder is it.
    node: u32,
    /// The nodes of the holder's file that belong to the instance: `first ..< last`.
    first: u32,
    last: u32,
    /// Scene id of the holder, to order the instances as the file lists them.
    sid: u32,
};

fn hasSource(n: *const scene.TemplateNode, hide: []const u8) bool {
    for (n.sources) |s| if (std.mem.eql(u8, s, hide)) return true;
    return false;
}

fn keyStarts(prefix: []const u32, key: []const u32) bool {
    return key.len > prefix.len and std.mem.eql(u32, prefix, key[0..prefix.len]);
}

/// The instances of `hide` that the instance `holder` of its file `t` contains: runs of nodes that
/// `hide` shaped. A run starts at the node that is the file's root and goes on while the nodes sit
/// under its key (the keys of an embedded file's nodes start with the key of its root).
fn findIn(o: struct { prefabs: *scene.Prefabs, t: *const scene.Template, holder: ecs.Entity, sid: u32, hide: []const u8, out: *std.ArrayList(Hit) }) bool {
    var root_key: ?[]const u32 = null;
    for (o.t.nodes, 0..) |*n, j| {
        if (!hasSource(n, o.hide)) {
            root_key = null;
            continue;
        }
        if (root_key == null or (o.t.tree and !keyStarts(root_key.?, n.key))) {
            root_key = n.key;
            o.out.append(o.prefabs.gpa, .{ .holder = o.holder, .node = @intCast(j), .first = @intCast(j), .last = @intCast(j + 1), .sid = o.sid }) catch return false;
        } else {
            o.out.items[o.out.items.len - 1].last = @intCast(j + 1);
        }
    }
    return true;
}

/// `leaveOut` for games of any dimension: the 2D offset and map, and for a 3D instance its place.
pub fn leaveOutPlace(world: *ecs.World, prefabs: *scene.Prefabs, hide: []const u8) Placement {
    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(prefabs.gpa);
    var q = world.query(.{scene.PrefabLink}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabLink)) |e, l| {
            const sid: u32 = if (world.get(scene.SceneId, e)) |s| s.id else 0;
            if (std.mem.eql(u8, l.path, hide)) {
                hits.append(prefabs.gpa, .{ .holder = e, .node = 0, .first = 0, .last = std.math.maxInt(u32), .sid = sid }) catch return .{};
                continue;
            }
            var diag: scene.Diag = .{};
            const t = prefabs.get(l.path, &diag) catch continue;
            if (!findIn(.{ .prefabs = prefabs, .t = t, .holder = e, .sid = sid, .hide = hide, .out = &hits })) return .{};
        }
    }
    if (hits.items.len == 0) return .{};
    std.mem.sort(Hit, hits.items, {}, struct {
        fn lt(_: void, a: Hit, b: Hit) bool {
            return if (a.sid != b.sid) a.sid < b.sid else a.node < b.node;
        }
    }.lt);
    const root = nodeEntity(world, hits.items[0].holder, hits.items[0].node);
    var place: Placement = .{ .count = hits.items.len };
    if (root) |r| {
        const file_root: ?*const scene.TemplateNode = blk: {
            var diag: scene.Diag = .{};
            const t = prefabs.get(hide, &diag) catch break :blk null;
            break :blk &t.nodes[0];
        };
        if (file_root) |fr| {
            const o = place2Of(world, prefabs, r, fr);
            place.offset = o.offset;
            place.map2 = o.map;
            place.in3 = place3Of(world, prefabs, r, fr);
        }
    }
    var gone: std.ArrayList(ecs.Entity) = .empty;
    defer gone.deinit(prefabs.gpa);
    var cq = world.query(.{scene.PrefabChild}).chunks();
    while (cq.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabChild)) |e, pc| {
            for (hits.items) |h| {
                if (pc.root.eql(h.holder) and pc.node >= h.first and pc.node < h.last) {
                    gone.append(prefabs.gpa, e) catch return place;
                    break;
                }
            }
        }
    }
    for (hits.items) |h| {
        if (h.first == 0) gone.append(prefabs.gpa, h.holder) catch return place;
    }
    for (gone.items) |e| world.destroy(e);
    return place;
}

/// The entity of node `node` of the instance `holder`.
fn nodeEntity(world: *ecs.World, holder: ecs.Entity, node: u32) ?ecs.Entity {
    if (node == 0) return holder;
    var q = world.query(.{scene.PrefabChild}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabChild)) |e, pc| {
            if (pc.root.eql(holder) and pc.node == node) return e;
        }
    }
    return null;
}

fn place3Of(world: *ecs.World, prefabs: *scene.Prefabs, root: ecs.Entity, file_root: *const scene.TemplateNode) ?Place3 {
    const reg = prefabs.reg;
    const entry = reg.indexOf(transform.Transform3D) orelse return null;
    if (reg.entries[entry].size != @sizeOf(transform.Transform3D)) return null;
    const inst = transform.computeWorld3D(world, root) orelse return null;
    var file: transform.Transform3D = .{};
    if (file_root.find(entry)) |bytes| {
        if (bytes.len < @sizeOf(transform.Transform3D)) return null;
        @memcpy(std.mem.asBytes(&file), bytes[0..@sizeOf(transform.Transform3D)]);
    }
    return .{ .file = transform.GlobalTransform3D.of(file), .inst = inst };
}

/// Moves the top-level 3D entities of the world so the file's root sits at `place.file` where the
/// instance sat at `place.inst`, and says whether the world has 3D entities at all.
fn place3(world: *ecs.World, place: ?Place3) bool {
    if (world.query(.{transform.Transform3D}).count() == 0) return false;
    if (place) |p| {
        var q = world.query(.{ *transform.Transform3D, ecs.Without(transform.ChildOf) }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(transform.Transform3D)) |*t| t.* = transform.GlobalTransform3D.of(t.*).relativeTo(p.inst).under(p.file).local();
        }
    }
    transform.propagate3D(world);
    return true;
}

const Place2 = struct { offset: m.Vec2 = .{}, map: ?transform.GlobalTransform2D = null };

/// 2D: where instance root `root` sits in its world, against where its file puts the root.
fn place2Of(world: *ecs.World, prefabs: *scene.Prefabs, root: ecs.Entity, file_root: *const scene.TemplateNode) Place2 {
    const reg = prefabs.reg;
    const entry = reg.indexOf(transform.Transform2D) orelse return .{};
    if (reg.entries[entry].size != @sizeOf(transform.Transform2D)) return .{};
    const file_bytes = file_root.find(entry) orelse return .{};
    var file: transform.Transform2D = undefined;
    @memcpy(std.mem.asBytes(&file), file_bytes[0..@sizeOf(transform.Transform2D)]);
    const at = transform.computeWorld2D(world, root) orelse return .{};
    const ident: transform.GlobalTransform2D = .{};
    const into = ident.relativeTo(at).under(transform.GlobalTransform2D.of(file));
    return .{ .offset = at.pos.sub(file.pos), .map = into };
}
