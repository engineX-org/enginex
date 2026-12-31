const context_mod = @import("editor/context.zig");
const ecs = @import("ecs/ecs.zig");
const editor = @import("editor/api.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const host_mod = @import("editor/host.zig");
const project = @import("project.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");

fn selfHosted(G: type) bool {
    return @hasDecl(G, "editorHost") or @hasDecl(G, "editorWorld");
}

/// A tier 1 game's host reads the runner's world and scene and forwards the optional `editor*` methods;
/// a tier 2 game is its own host (see `bind`) and sets `scene_path` in `configureEditor`.
pub fn options(R: type, G: type, r: *R) editor.Options {
    const collider_layers = comptime blk: {
        var out: []const editor.ColliderLayers = &.{};
        for (if (@hasDecl(G, "components")) G.components else .{}) |T| {
            if (@hasDecl(T, "LayerType") and @hasDecl(T, "scene_name")) out = out ++ [_]editor.ColliderLayers{.{ .collider = T.scene_name, .layers = @typeInfo(T.LayerType).@"enum".field_names }};
        }
        break :blk out;
    };
    const o: editor.Options = .{
        .host = if (comptime selfHosted(G)) null else host(R, G, r),
        .scene_path = if (r.project.start_scene.len != 0) r.sceneFile() else "",
        .actions = R.action_names,
        .collider_layers = collider_layers,
        .new_entity_components = r.opts.editor.new_entity_components,
        .grid = r.opts.editor.grid,
        .world_layer = r.opts.editor.world_layer,
        .select = r.ctx.flags.select orelse "",
        .restart_args = if (r.ctx.args.len > 0) r.ctx.args[1..] else &.{},
    };
    return o;
}

/// Gives the editor what only the game can say once `create` made it: the host of a game that is its
/// own host, and the hook of a session that is `.from_game`.
pub fn bind(R: type, G: type, r: *R) void {
    const ed = r.editor orelse @panic("runner: an editor session has no editor");
    ed.bind(.{
        .host = if (comptime !selfHosted(G)) null else if (comptime @hasDecl(G, "editorHost")) G.editorHost(r.game) else host_mod.Host.from(G, r.game),
        .script = if (comptime @hasDecl(G, "editorScript")) G.editorScript(r.game) else null,
    });
}

fn host(R: type, G: type, r: *R) host_mod.Host {
    const T = struct {
        fn cast(ctx: *anyopaque) *R {
            return @ptrCast(@alignCast(ctx));
        }
        fn world(ctx: *anyopaque) *ecs.World {
            return &cast(ctx).world;
        }
        fn sceneRefs(ctx: *anyopaque) host_mod.SceneRefs {
            const s = cast(ctx);
            return .{ .prefabs = &s.prefabs, .loaded = s.tabSceneOrFirst() };
        }
        fn reload(ctx: *anyopaque, o: host_mod.Reload) void {
            cast(ctx).reload(.{ .bytes = o.bytes, .path = o.path, .prefab = o.prefab, .restore = o.restore, .starts_play = o.starts_play });
        }
        fn files(ctx: *anyopaque) *scene.Source {
            return &cast(ctx).edited.first;
        }
        fn collisions(ctx: *anyopaque, rows: []const project.Collision) void {
            cast(ctx).setCollisions(rows);
        }
        fn finalize(ctx: *anyopaque, e: ecs.Entity) host_mod.Rebuild {
            const s = cast(ctx);
            return G.editorFinalize(s.game, &s.ctx, e);
        }
        fn play(ctx: *anyopaque) void {
            const s = cast(ctx);
            G.editorPlay(s.game, &s.ctx);
        }
        fn shapes(ctx: *anyopaque, e: ecs.Entity, out: *host_mod.ShapeList) void {
            const s = cast(ctx);
            G.editorShapes(s.game, &s.ctx, e, out);
        }
        fn data(ctx: *anyopaque) []const scene.DataSet {
            const s = cast(ctx);
            return G.editorData(s.game, &s.ctx);
        }
        fn dataChanged(ctx: *anyopaque, set: usize, path: []const u8) host_mod.Rebuild {
            const s = cast(ctx);
            return G.editorDataChanged(s.game, &s.ctx, set, path);
        }
        fn shapesIn(ctx: *anyopaque, w: *ecs.World, e: ecs.Entity, out: *host_mod.ShapeList) void {
            const s = cast(ctx);
            G.editorShapesIn(s.game, &s.ctx, w, e, out);
        }
        fn contextPrepare(ctx: *anyopaque, w: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque {
            const s = cast(ctx);
            return G.editorContextPrepare(s.game, &s.ctx, w, loaded);
        }
        fn contextDraw(ctx: *anyopaque, state: ?*anyopaque, w: *ecs.World, cv: *gfx.Canvas, style: context_mod.DrawStyle) void {
            const s = cast(ctx);
            G.editorContextDraw(s.game, &s.ctx, state, w, cv, style);
        }
        fn contextFree(ctx: *anyopaque, state: ?*anyopaque) void {
            const s = cast(ctx);
            G.editorContextFree(s.game, &s.ctx, state);
        }
        fn overlay(ctx: *anyopaque, w: *ecs.World) void {
            const s = cast(ctx);
            G.editorOverlay(s.game, &s.ctx, w);
        }
    };
    return .{
        .ctx = r,
        .world = T.world,
        .scene = T.sceneRefs,
        .reload = T.reload,
        .files = T.files,
        .collisions = T.collisions,
        .finalize = if (@hasDecl(G, "editorFinalize")) T.finalize else null,
        .play = if (@hasDecl(G, "editorPlay")) T.play else null,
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
