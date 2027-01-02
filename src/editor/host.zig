//! What the editor needs from a game, and what a game hands over. A game implements a few methods
//! on its own game type and calls `Host.from(Game, &game)`:
//!
//!     pub fn editorWorld(g: *Game) *ecs.World
//!     pub fn editorScene(g: *Game) editor.SceneRefs        // prefabs and the loaded scene
//!     pub fn editorReload(g: *Game, bytes: []const u8) void // tear down and rebuild from these scene bytes
//!     pub fn editorFiles(g: *Game) *scene.Source           // the slot for the files the editor serves from memory
//!
//! and optionally
//!
//!     pub fn editorFinalize(g: *Game, e: ecs.Entity) editor.Rebuild   // after an edit: rebuild derived state
//!     pub fn editorPlay(g: *Game) void                                // after Play reloaded the scene
//!     pub fn editorCollisions(g: *Game, rows: []const project.Collision) void // the collision layers of Project Settings, for the physics the next reload installs; copy the rows
//!     pub fn editorShapes(g: *Game, e: ecs.Entity, out: *editor.ShapeList) void // outlines to pick by, added to those of the engine's sprites, meshes, skeletons, tile maps and colliders
//!     pub fn editorData(g: *Game) []const scene.DataSet               // data files (styles) the Inspector can edit
//!     pub fn editorDataChanged(g: *Game, set: usize, path: []const u8) editor.Rebuild
//!     pub fn editorShapesIn(g: *Game, world: *ecs.World, e: ecs.Entity, out: *editor.ShapeList) void // outlines in another world
//!     pub fn editorContextPrepare(g: *Game, world: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque
//!     pub fn editorContextDraw(g: *Game, state: ?*anyopaque, world: *ecs.World, cv: *gfx.Canvas, style: editor.DrawStyle) void
//!     pub fn editorContextFree(g: *Game, state: ?*anyopaque) void   // the last four draw the context preview (context.zig)
//!     pub fn editorOverlay(g: *Game, world: *ecs.World) void        // debug shapes of the edited world, for the Scene view
//!
//! The editor places, moves and parents entities through the engine's `transform.Transform2D`,
//! `Transform3D` and `ChildOf` (found in the registry by type, so an alias is fine). A game that
//! registers none of them still edits fields, but has no moving, no parenting and no context placement.
//!
//! `editorReload` must read the scene and prefab files again (the editor writes them): a game that
//! keeps its `Prefabs` across a reload gets them refreshed by the editor first.
//!
//! `editorReload` may tick the world it builds with `World.update`, when the world has the run's link
//! (`ctx.run.link`). The editor sets `ecs.RunLink.editing` before each rebuild, so `World.editing` is true
//! in that tick in edit mode, where a camera rig does not write its camera's transform, and false in the
//! rebuild that starts Play.
//!
//! `editorFiles` returns a `scene.Source` the game owns, `scene.Source.none` until the editor sets it.
//! The editor points it at the files it serves in place of the game's own: a prefab it wrote somewhere
//! the game does not read from, or the old text of a prefab while an undo went back past its save. The
//! game reads the slot ahead of its own source, at every read, in every `Prefabs` it builds:
//!
//!     files: scene.LayeredSource = .{ .first = scene.Source.none, .second = own_source },
//!     pub fn editorFiles(g: *Game) *scene.Source { return &g.files.first; }
//!     ... scene.Prefabs.init(.{ .gpa = gpa, .reg = &g.registry, .source = g.files.source() })
//!
//! The editor prints an error in its console when a file it serves does not read back through the
//! game's `Prefabs`.
const context_mod = @import("context.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const m = @import("../math.zig");
const project = @import("../project.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");

/// What the editor rebuilds the game from. A game that is its own host gets `bytes` only, in
/// `editorReload`.
pub const Reload = struct {
    /// The active tab's scene as `scene.save` writes it, unsaved edits included.
    bytes: []const u8,
    /// The file the active tab edits, relative to the game's source folder: the scene file, or the
    /// prefab file for a prefab tab.
    path: []const u8,
    /// The active tab edits a prefab: `bytes` is one instance of it, in an empty scene.
    prefab: bool,
    /// The document is not in edit mode, as on Stop: bring back the scene files of the last rebuild in
    /// edit mode, the one Play made.
    restore: bool,
    /// The rebuild that starts Play: what the game's `sceneLoaded` does to the scenes stays. Every other
    /// rebuild leaves the edited file loaded, so the editor always has the active tab's scene to edit.
    starts_play: bool = false,
};

pub const SceneRefs = struct {
    prefabs: *scene.Prefabs,
    loaded: *scene.LoadResult,
};

/// What `editorFinalize` asks for after an edit.
pub const Rebuild = enum {
    /// The entity's derived components are up to date.
    none,
    /// The scene has to be built again from its bytes (the edit changes what other entities derive
    /// from). The editor does it when the edit ends, not on every frame of a drag.
    scene,
};

pub const ShapeKind = enum { sprite, collider, trigger, marker };

pub const Geom = union(enum) {
    rect: m.Rect,
    /// A rectangle that is turned or mirrored: its four corners in order around it.
    quad: [4]m.Vec2,
    circle: struct { c: m.Vec2, r: f32 },
    capsule: struct { a: m.Vec2, b: m.Vec2, r: f32 },
    point: m.Vec2,
};

/// An outline of an entity in world space: its sprite, a collider, a trigger area or a marker. The
/// scene view draws them and picks by them; `z` orders overlapping picks (higher first). At one `z` a
/// `point` is picked first, then the `sprite` shapes in draw order, then the other shapes by area.
pub const Shape = struct {
    kind: ShapeKind,
    geom: Geom,
    z: i32 = 0,

    pub fn area(s: Shape) f32 {
        return switch (s.geom) {
            .rect => |r| @abs(r.size.x * r.size.y),
            .quad => |q| blk: {
                const d1 = q[2].sub(q[0]);
                const d2 = q[3].sub(q[1]);
                break :blk @abs(d1.x * d2.y - d1.y * d2.x) * 0.5;
            },
            .circle => |c| std.math.pi * c.r * c.r,
            .capsule => |c| std.math.pi * c.r * c.r + 2 * c.r * c.a.dist(c.b),
            .point => 0,
        };
    }

    /// Whether world point `p` is inside, with `slack` extra world units around small shapes.
    pub fn hit(s: Shape, p: m.Vec2, slack: f32) bool {
        switch (s.geom) {
            .rect => |r| return r.grow(slack).hasPoint(p),
            .quad => |q| {
                var left: u8 = 0;
                var right: u8 = 0;
                var near = false;
                for (q, 0..) |a, i| {
                    const b = q[(i + 1) % 4];
                    const ab = b.sub(a);
                    const ap = p.sub(a);
                    const side = ab.x * ap.y - ab.y * ap.x;
                    if (side > 0) left += 1;
                    if (side < 0) right += 1;
                    near = near or distToSegment(p, a, b) <= slack;
                }
                return near or (left == 0) != (right == 0);
            },
            .circle => |c| return p.dist(c.c) <= c.r + slack,
            .capsule => |c| return distToSegment(p, c.a, c.b) <= c.r + slack,
            .point => |q| return p.dist(q) <= @max(slack, 6),
        }
    }

    pub fn bounds(s: Shape) m.Rect {
        return switch (s.geom) {
            .rect => |r| r,
            .quad => |q| blk: {
                var lo = q[0];
                var hi = q[0];
                for (q[1..]) |c| {
                    lo = m.v2(@min(lo.x, c.x), @min(lo.y, c.y));
                    hi = m.v2(@max(hi.x, c.x), @max(hi.y, c.y));
                }
                break :blk .{ .pos = lo, .size = hi.sub(lo) };
            },
            .circle => |c| .{ .pos = c.c.sub(m.v2(c.r, c.r)), .size = m.v2(c.r * 2, c.r * 2) },
            .capsule => |c| blk: {
                const lo = m.v2(@min(c.a.x, c.b.x) - c.r, @min(c.a.y, c.b.y) - c.r);
                const hi = m.v2(@max(c.a.x, c.b.x) + c.r, @max(c.a.y, c.b.y) + c.r);
                break :blk .{ .pos = lo, .size = hi.sub(lo) };
            },
            .point => |q| .{ .pos = q.sub(m.v2(6, 6)), .size = m.v2(12, 12) },
        };
    }
};

fn distToSegment(p: m.Vec2, a: m.Vec2, b: m.Vec2) f32 {
    const ab = b.sub(a);
    const l2 = ab.lengthSq();
    if (l2 == 0) return p.dist(a);
    const t = std.math.clamp(p.sub(a).dot(ab) / l2, 0, 1);
    return p.dist(a.add(ab.scale(t)));
}

pub const ShapeList = struct {
    items: [8]Shape = undefined,
    len: usize = 0,
    /// The editor sets it: the first shape is the grid of a `TileMap2D`, which a click and a box select
    /// take on its painted cells only.
    cells: bool = false,

    pub fn add(l: *ShapeList, s: Shape) void {
        if (l.len == l.items.len) return;
        l.items[l.len] = s;
        l.len += 1;
    }

    pub fn slice(l: *const ShapeList) []const Shape {
        return l.items[0..l.len];
    }
};

pub const Host = struct {
    ctx: *anyopaque,
    world: *const fn (ctx: *anyopaque) *ecs.World,
    scene: *const fn (ctx: *anyopaque) SceneRefs,
    reload: *const fn (ctx: *anyopaque, o: Reload) void,
    /// The slot the game reads ahead of its own source (see the top of this file). The editor sets it.
    files: *const fn (ctx: *anyopaque) *scene.Source,
    /// Takes the `.collisions` of `project.zon` each time the editor reads the file (the first read, and after
    /// every edit, undo or reload from disk), without the layers that a collider type of the game lacks, for
    /// the physics the game installs at its next reload. `rows` are valid only during the call: copy them.
    /// Null: an edit of the collision layers shows the next time the game starts.
    collisions: ?*const fn (ctx: *anyopaque, rows: []const project.Collision) void = null,
    finalize: ?*const fn (ctx: *anyopaque, e: ecs.Entity) Rebuild = null,
    play: ?*const fn (ctx: *anyopaque) void = null,
    shapes: ?*const fn (ctx: *anyopaque, e: ecs.Entity, out: *ShapeList) void = null,
    data: ?*const fn (ctx: *anyopaque) []const scene.DataSet = null,
    dataChanged: ?*const fn (ctx: *anyopaque, set: usize, path: []const u8) Rebuild = null,
    /// Outlines of an entity of another world than the game's (the context preview's), see `shapes`.
    shapesIn: ?*const fn (ctx: *anyopaque, world: *ecs.World, e: ecs.Entity, out: *ShapeList) void = null,
    /// The context preview's hooks (`context.zig`): set up the game's state for the context world, draw
    /// that world with the game's own renderers, free the state.
    contextPrepare: ?*const fn (ctx: *anyopaque, world: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque = null,
    contextDraw: ?*const fn (ctx: *anyopaque, state: ?*anyopaque, world: *ecs.World, cv: *gfx.Canvas, style: context_mod.DrawStyle) void = null,
    contextFree: ?*const fn (ctx: *anyopaque, state: ?*anyopaque) void = null,
    /// Called once per frame while the Scene view is visible, in edit mode and while the game runs. What
    /// it draws with `debug.of(world)` shows in the Scene view only, in 2D and in 3D.
    overlay: ?*const fn (ctx: *anyopaque, world: *ecs.World) void = null,

    /// Wires the methods of `G` (see the top of this file) to a host.
    pub fn from(G: type, game: *G) Host {
        const T = struct {
            fn cast(ctx: *anyopaque) *G {
                return @ptrCast(@alignCast(ctx));
            }
            fn world(ctx: *anyopaque) *ecs.World {
                return G.editorWorld(cast(ctx));
            }
            fn sceneRefs(ctx: *anyopaque) SceneRefs {
                return G.editorScene(cast(ctx));
            }
            fn reload(ctx: *anyopaque, o: Reload) void {
                G.editorReload(cast(ctx), o.bytes);
            }
            fn files(ctx: *anyopaque) *scene.Source {
                return G.editorFiles(cast(ctx));
            }
            fn finalize(ctx: *anyopaque, e: ecs.Entity) Rebuild {
                return G.editorFinalize(cast(ctx), e);
            }
            fn play(ctx: *anyopaque) void {
                G.editorPlay(cast(ctx));
            }
            fn collisions(ctx: *anyopaque, rows: []const project.Collision) void {
                G.editorCollisions(cast(ctx), rows);
            }
            fn shapes(ctx: *anyopaque, e: ecs.Entity, out: *ShapeList) void {
                G.editorShapes(cast(ctx), e, out);
            }
            fn data(ctx: *anyopaque) []const scene.DataSet {
                return G.editorData(cast(ctx));
            }
            fn dataChanged(ctx: *anyopaque, set: usize, path: []const u8) Rebuild {
                return G.editorDataChanged(cast(ctx), set, path);
            }
            fn shapesIn(ctx: *anyopaque, w: *ecs.World, e: ecs.Entity, out: *ShapeList) void {
                G.editorShapesIn(cast(ctx), w, e, out);
            }
            fn contextPrepare(ctx: *anyopaque, w: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque {
                return G.editorContextPrepare(cast(ctx), w, loaded);
            }
            fn contextDraw(ctx: *anyopaque, state: ?*anyopaque, w: *ecs.World, cv: *gfx.Canvas, style: context_mod.DrawStyle) void {
                G.editorContextDraw(cast(ctx), state, w, cv, style);
            }
            fn contextFree(ctx: *anyopaque, state: ?*anyopaque) void {
                G.editorContextFree(cast(ctx), state);
            }
            fn overlay(ctx: *anyopaque, w: *ecs.World) void {
                G.editorOverlay(cast(ctx), w);
            }
        };
        return .{
            .ctx = game,
            .world = T.world,
            .scene = T.sceneRefs,
            .reload = T.reload,
            .files = T.files,
            .finalize = if (@hasDecl(G, "editorFinalize")) T.finalize else null,
            .play = if (@hasDecl(G, "editorPlay")) T.play else null,
            .collisions = if (@hasDecl(G, "editorCollisions")) T.collisions else null,
            .shapes = if (@hasDecl(G, "editorShapes")) T.shapes else null,
            .data = if (@hasDecl(G, "editorData")) T.data else null,
            .dataChanged = if (@hasDecl(G, "editorDataChanged")) T.dataChanged else null,
            .shapesIn = if (@hasDecl(G, "editorShapesIn")) T.shapesIn else null,
            .contextPrepare = if (@hasDecl(G, "editorContextPrepare")) T.contextPrepare else null,
            .contextDraw = if (@hasDecl(G, "editorContextDraw")) T.contextDraw else null,
            .contextFree = if (@hasDecl(G, "editorContextFree")) T.contextFree else null,
            .overlay = if (@hasDecl(G, "editorOverlay")) T.overlay else null,
        };
    }
};
