//! What Courier keeps while its `Game` is torn down and built again (the editor's rebuilds, a restart
//! from the end screen): the seed of a run, the scene text the editor last handed over, the styles read
//! so far (an unsaved edit survives a rebuild), and the draw lists, whose memory is reused every frame.
//! The app that owns the `Game` creates it; the `Game` points to it.
const e = @import("enginex");
const render = @import("render.zig");
const std = @import("std");
const terrain = @import("terrain.zig");
const alloc = e.fileio.alloc;

pub const Session = struct {
    gpa: std.mem.Allocator,
    seed: ?u64,
    input: *const e.input.State,
    audio: *e.audio.Mixer,
    scene_override: ?[:0]u8 = null,
    scratch: render.Scratch = .{},
    styles: terrain.Styles,
    data_sets: [1]e.scene.DataSet,

    pub fn create(o: struct { gpa: std.mem.Allocator, seed: ?u64, input: *const e.input.State, audio: *e.audio.Mixer }) !*Session {
        const s = try o.gpa.create(Session);
        s.* = .{ .gpa = o.gpa, .seed = o.seed, .input = o.input, .audio = o.audio, .styles = terrain.Styles.init(), .data_sets = undefined };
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
