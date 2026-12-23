const std = @import("std");
const ecs = @import("ecs/ecs.zig");
const scene = @import("scene/scene.zig");
const gfx = @import("gfx.zig");
const fileio = @import("fileio.zig");
const editor = @import("editor/editor.zig");
const host_mod = @import("editor/host.zig");
const context_mod = @import("editor/context.zig");

/// A tier 1 game's host reads the runner's world and scene and forwards the optional `editor*` methods;
/// a tier 2 game is its own host and sets `scene_path` in `configureEditor`.
pub fn options(comptime R: type, comptime G: type, r: *R) editor.Options {
    var o: editor.Options = .{
        .host = if (comptime @hasDecl(G, "editorWorld")) host_mod.Host.from(G, &r.game) else host(R, G, r),
        .scene_path = r.opts.scene orelse "",
        .source_dir = fileio.project_dir,
        .new_entity_components = r.opts.editor.new_entity_components,
        .grid = r.opts.editor.grid,
        .world_layer = r.opts.editor.world_layer,
        .asset_exists = fileio.assetExists,
    };
    o.source_dir = if (o.source_dir.len == 0) "." else o.source_dir;
    return o;
}

fn host(comptime R: type, comptime G: type, r: *R) host_mod.Host {
    const T = struct {
        fn cast(ctx: *anyopaque) *R {
            return @ptrCast(@alignCast(ctx));
        }
        fn world(ctx: *anyopaque) *ecs.World {
            return &cast(ctx).world;
        }
        fn sceneRefs(ctx: *anyopaque) host_mod.SceneRefs {
            const s = cast(ctx);
            return .{ .prefabs = &s.prefabs, .loaded = &s.loaded };
        }
        fn reload(ctx: *anyopaque, bytes: []const u8) void {
            cast(ctx).reload(bytes);
        }
        fn finalize(ctx: *anyopaque, e: ecs.Entity) host_mod.Rebuild {
            const s = cast(ctx);
            return G.editorFinalize(&s.game, &s.ctx, e);
        }
        fn play(ctx: *anyopaque) void {
            const s = cast(ctx);
            G.editorPlay(&s.game, &s.ctx);
        }
        fn shapes(ctx: *anyopaque, e: ecs.Entity, out: *host_mod.ShapeList) void {
            const s = cast(ctx);
            G.editorShapes(&s.game, &s.ctx, e, out);
        }
        fn data(ctx: *anyopaque) []const scene.DataSet {
            const s = cast(ctx);
            return G.editorData(&s.game, &s.ctx);
        }
        fn dataChanged(ctx: *anyopaque, set: usize, path: []const u8) host_mod.Rebuild {
            const s = cast(ctx);
            return G.editorDataChanged(&s.game, &s.ctx, set, path);
        }
        fn shapesIn(ctx: *anyopaque, w: *ecs.World, e: ecs.Entity, out: *host_mod.ShapeList) void {
            const s = cast(ctx);
            G.editorShapesIn(&s.game, &s.ctx, w, e, out);
        }
        fn contextPrepare(ctx: *anyopaque, w: *ecs.World, loaded: *const scene.LoadResult) ?*anyopaque {
            const s = cast(ctx);
            return G.editorContextPrepare(&s.game, &s.ctx, w, loaded);
        }
        fn contextDraw(ctx: *anyopaque, state: ?*anyopaque, w: *ecs.World, cv: *gfx.Canvas, style: context_mod.DrawStyle) void {
            const s = cast(ctx);
            G.editorContextDraw(&s.game, &s.ctx, state, w, cv, style);
        }
        fn contextFree(ctx: *anyopaque, state: ?*anyopaque) void {
            const s = cast(ctx);
            G.editorContextFree(&s.game, &s.ctx, state);
        }
        fn overlay(ctx: *anyopaque, w: *ecs.World) void {
            const s = cast(ctx);
            G.editorOverlay(&s.game, &s.ctx, w);
        }
    };
    return .{
        .ctx = r,
        .world = T.world,
        .scene = T.sceneRefs,
        .reload = T.reload,
        .finalize = if (@hasDecl(G, "editorFinalize")) T.finalize else null,
        .play = if (@hasDecl(G, "editorPlay")) T.play else null,
        .shapes = if (@hasDecl(G, "editorShapes")) T.shapes else null,
        .data = if (@hasDecl(G, "editorData")) T.data else null,
        .data_changed = if (@hasDecl(G, "editorDataChanged")) T.dataChanged else null,
        .shapes_in = if (@hasDecl(G, "editorShapesIn")) T.shapesIn else null,
        .context_prepare = if (@hasDecl(G, "editorContextPrepare")) T.contextPrepare else null,
        .context_draw = if (@hasDecl(G, "editorContextDraw")) T.contextDraw else null,
        .context_free = if (@hasDecl(G, "editorContextFree")) T.contextFree else null,
        .overlay = if (@hasDecl(G, "editorOverlay")) T.overlay else null,
    };
}
