//! The context preview of a tab: the scene that instances the file being edited, drawn greyed out
//! around it, as Unity shows a prefab's environment, in the Scene view only.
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
//! `GlobalTransform2D`, the outlines `editorShapesIn(g, world, e, out)` gives, else a marker.
//!
//! A 3D context (its entities carry `Transform3D`) needs no hooks: the world is placed so the edited
//! file sits where the instance did (`Placement`), and `attach3D` hands it to the 3D renderer
//! (`r3d.render.setContext`), which draws its models dimmed and lets its lights light the view.
const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const transform = @import("../transform.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");
const r3d_render = @import("../r3d/render.zig");
const fields = @import("fields.zig");
const host_mod = @import("host.zig");

/// What `Doc` builds a context from. `bytes` is only valid during the call.
pub const Request = struct {
    /// The context scene as the files have it.
    bytes: []const u8,
    /// The file the tab edits, as a scene file's `.prefab` names it.
    hide: []const u8,
    /// Where `bytes` comes from (for messages).
    path: []const u8,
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
        c.world = try ecs.World.init(gpa, .{ .threads = 0 });
        errdefer c.world.deinit();
        const refs = host.scene(host.ctx);
        c.prefabs = scene.Prefabs.init(gpa, refs.prefabs.reg, refs.prefabs.source);
        errdefer c.prefabs.deinit();
        const z = try scene.loader_dupeZ(gpa, req.bytes);
        defer gpa.free(z);
        var diag: scene.Diag = .{};
        c.loaded = scene.loadBytes(&c.world, &c.prefabs, req.path, z, .{ .diag = &diag }) catch |err| {
            std.debug.print("editor: the context scene {s} does not load: {s}\n", .{ req.path, diag.message() });
            return err;
        };
        errdefer c.loaded.deinit();
        c.path = try gpa.dupe(u8, req.path);
        const place = leaveOutPlace(&c.world, &c.prefabs, req.hide);
        c.offset = place.offset;
        c.is3d = place3(&c.world, place.in3);
        c.state = if (host.context_prepare) |f| f(host.ctx, &c.world, &c.loaded) else null;
        transform.settle(&c.world);
        return c;
    }

    pub fn destroy(c: *Context, host: host_mod.Host) void {
        if (host.context_free) |f| f(host.ctx, c.state);
        c.loaded.deinit();
        c.world.deinit();
        c.prefabs.deinit();
        c.gpa.free(c.path);
        c.gpa.destroy(c);
    }

    /// Records the context into `cv`, a canvas of the world layer, as commands of the Scene view only.
    /// Call it once a frame after the game recorded its own.
    pub fn draw(c: *Context, host: host_mod.Host, cv: *gfx.Canvas) void {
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
        cv.xf = gfx.Xform.make(c.offset.scale(-1), 0, m.Vec2.one);
        cv.modulate = style.tint;
        cv.context = true;
        cv.z_bias = z_back;
        cv.z = 0;
        cv.blend = .alpha;
        if (host.context_draw) |f| return f(host.ctx, c.state, &c.world, cv, style);
        drawFallback(c, host, cv);
    }
};

/// Hands the 3D context of the open tab to the renderer for the frame, or takes the last one away.
/// Call it once a frame, with the document's context or null.
pub fn attach3D(cx: ?*Context) void {
    r3d_render.setContext(if (cx) |c| (if (c.is3d) &c.world else null) else null);
}

const ink = m.Color.rgba(0.85, 0.87, 0.95, 1);
const fill = m.Color.rgba(0.55, 0.6, 0.75, 0.35);

/// What any game gets: the outlines of its entities, or a marker where an entity is.
fn drawFallback(c: *Context, host: host_mod.Host, cv: *gfx.Canvas) void {
    var q = c.world.query(.{ transform.GlobalTransform2D }).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(transform.GlobalTransform2D)) |e, t| {
            var list: host_mod.ShapeList = .{};
            if (host.shapes_in) |f| f(host.ctx, &c.world, e, &list);
            if (list.len == 0) list.add(.{ .kind = .marker, .geom = .{ .point = t.pos } });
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

/// Destroys every instance of `hide` in `world` (the roots and their tree nodes) and returns how far
/// the first of them sat from where the file puts its root: the context is shifted by minus that, so
/// the edited file, shown where its file puts it, lines up with the rest. Zero when the context has
/// no instance of the file, or one that was not moved.
pub fn leaveOut(world: *ecs.World, prefabs: *scene.Prefabs, hide: []const u8) m.Vec2 {
    return leaveOutPlace(world, prefabs, hide).offset;
}

/// Where a 3D instance sat in its scene and where its file puts the root.
pub const Place3 = struct { file: transform.GlobalTransform3D, inst: transform.GlobalTransform3D };

pub const Placement = struct { offset: m.Vec2 = .{}, in3: ?Place3 = null };

/// `leaveOut` for games of any dimension: the 2D offset, and for a 3D instance its place in the scene.
pub fn leaveOutPlace(world: *ecs.World, prefabs: *scene.Prefabs, hide: []const u8) Placement {
    var roots: std.ArrayList(ecs.Entity) = .empty;
    defer roots.deinit(prefabs.gpa);
    var q = world.query(.{scene.PrefabLink}).chunks();
    while (q.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabLink)) |e, l| {
            if (std.mem.eql(u8, l.path, hide)) roots.append(prefabs.gpa, e) catch return .{};
        }
    }
    if (roots.items.len == 0) return .{};
    const offset = offsetOf(world, prefabs, roots.items[0]);
    const in3 = place3Of(world, prefabs, roots.items[0]);
    var nodes: std.ArrayList(ecs.Entity) = .empty;
    defer nodes.deinit(prefabs.gpa);
    var cq = world.query(.{scene.PrefabChild}).chunks();
    while (cq.next()) |ch| {
        for (ch.entities(), ch.slice(scene.PrefabChild)) |e, pc| {
            for (roots.items) |r| {
                if (pc.root.eql(r)) {
                    nodes.append(prefabs.gpa, e) catch return .{ .offset = offset, .in3 = in3 };
                    break;
                }
            }
        }
    }
    for (nodes.items) |e| world.destroy(e);
    for (roots.items) |e| world.destroy(e);
    return .{ .offset = offset, .in3 = in3 };
}

fn place3Of(world: *ecs.World, prefabs: *scene.Prefabs, root: ecs.Entity) ?Place3 {
    const reg = prefabs.reg;
    const entry = reg.indexOf(transform.Transform3D) orelse return null;
    if (reg.entries[entry].size != @sizeOf(transform.Transform3D)) return null;
    const inst = transform.computeWorld3(world, root) orelse return null;
    const nr = (scene.nodeOf(world, prefabs, root) catch return null) orelse return null;
    var file: transform.Transform3D = .{};
    if (nr.node.find(entry)) |bytes| {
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
    transform.ensureGlobals3D(world);
    transform.propagate3D(world);
    return true;
}

/// World position of instance root `root` minus the position its file gives the root.
fn offsetOf(world: *ecs.World, prefabs: *scene.Prefabs, root: ecs.Entity) m.Vec2 {
    const reg = prefabs.reg;
    const entry = reg.indexOf(transform.Transform2D) orelse return .{};
    const loc = fields.locate(&reg.entries[entry].fields, "pos") orelse return .{};
    const nr = (scene.nodeOf(world, prefabs, root) catch return .{}) orelse return .{};
    const file_bytes = nr.node.find(entry) orelse return .{};
    var file_pos: m.Vec2 = undefined;
    @memcpy(std.mem.asBytes(&file_pos), file_bytes[loc.offset..][0..@sizeOf(m.Vec2)]);
    const at = (transform.computeWorld(world, root) orelse return .{}).pos;
    return at.sub(file_pos);
}
