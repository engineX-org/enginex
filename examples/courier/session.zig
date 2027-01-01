//! What Courier keeps while its `Game` is torn down and built again (the editor's rebuilds, a restart
//! from the end screen): the seed of a run, the scene text the editor last handed over, the styles read
//! so far (an unsaved edit survives a rebuild), and the draw lists, whose memory is reused every frame.
//! The app that owns the `Game` creates it; the `Game` points to it.
const comps = @import("components.zig");
const e = @import("enginex");
const render = @import("render.zig");
const std = @import("std");
const terrain = @import("terrain.zig");
const alloc = e.fileio.alloc;

pub const Session = struct {
    gpa: std.mem.Allocator,
    seed: ?u64,
    ctx: *e.app.Ctx,
    scene_override: ?[:0]u8 = null,
    /// Which collision layers touch, for the physics of the next `Game.load`: the rows of `project.zon`, or the
    /// rows the editor last gave.
    layers: comps.L.Matrix,
    // zlinter-disable-next-line example_scene_source - backlog 153: Courier builds its own scene sources until it is ported, and the editor's slot outlives each `Game.load`
    editor_files: e.scene.LayeredSource = .{ .first = e.scene.Source.none, .second = e.scene.Source.none },
    scratch: render.Scratch = .{},
    styles: terrain.Styles,
    data_sets: [1]e.scene.DataSet,

    pub fn create(o: struct { gpa: std.mem.Allocator, seed: ?u64, ctx: *e.app.Ctx }) !*Session {
        const s = try o.gpa.create(Session);
        errdefer o.gpa.destroy(s);
        s.* = .{ .gpa = o.gpa, .seed = o.seed, .ctx = o.ctx, .layers = try o.ctx.project.collisionMatrix(comps.Layer), .styles = terrain.Styles.init(), .data_sets = undefined };
        s.data_sets = .{s.styles.store.dataSet("style", ".style")};
        return s;
    }

    pub fn destroy(s: *Session) void {
        if (s.scene_override) |bytes| alloc.free(bytes);
        s.scratch.deinit();
        s.styles.deinit();
        s.gpa.destroy(s);
    }

    /// Makes the next loads read `bytes` instead of `scenes/chapter1.scene`.
    pub fn setOverride(s: *Session, bytes: []const u8) void {
        const copy = e.scene.dupeZ(alloc, bytes) catch @panic("oom");
        if (s.scene_override) |old| alloc.free(old);
        s.scene_override = copy;
    }
};
