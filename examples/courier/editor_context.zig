//! Courier's part of the editor's context preview (`editor/context.zig`). The editor loads the context
//! scene into a world of its own and draws it behind the tab's, in the Scene view only; Courier says
//! how its scene is built (`finalizeContext`: rectangles, terrain, enemies in their first frame) and
//! draws that world with `render.zig`, the code the real world uses.
const e = @import("enginex");
const std = @import("std");
const ecs = e.ecs;
const Game = @import("game.zig").Game;
const render = @import("render.zig");
const scene_load = @import("scene_load.zig");
const alloc = e.fileio.alloc;

/// What drawing the context reads besides the scene's components.
const State = struct { facts: scene_load.Facts = .{}, shapes: std.heap.ArenaAllocator };

pub fn prepare(g: *Game, world: *ecs.World, loaded: *const e.scene.LoadResult) ?*anyopaque {
    const st = alloc.create(State) catch return null;
    st.* = .{ .shapes = .init(alloc) };
    scene_load.finalizeContext(g, world, st.shapes.allocator(), loaded, &st.facts);
    return st;
}

pub fn draw(g: *Game, state: ?*anyopaque, world: *ecs.World, cv: *e.gfx.Canvas, style: e.editor.DrawStyle) void {
    const st: *State = @ptrCast(@alignCast(state orelse return));
    render.drawContext(g, world, &st.facts, cv, style);
}

pub fn free(g: *Game, state: ?*anyopaque) void {
    _ = g;
    const st: *State = @ptrCast(@alignCast(state orelse return));
    st.shapes.deinit();
    alloc.destroy(st);
}
