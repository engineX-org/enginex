//! `hero3d --editor-ids`: draws the Inspector of every component this example registers, headless, and
//! fails when two widgets share a Dear ImGui ID (see `enginex.editor.id_check`). Passes without the editor.
const std = @import("std");
const e = @import("enginex");
const game = @import("game.zig");

pub fn run() u8 {
    if (comptime !e.build_options.editor) {
        std.debug.print("hero3d: editor ids: skipped (built without the editor)\n", .{});
        return 0;
    }
    const reg = e.scene.Registry.init(e.scene.gameComponents(game.scene_types));
    const r = e.editor.id_check.run(e.fileio.alloc, &reg) catch |err| {
        std.debug.print("hero3d: editor ids: {s}\n", .{@errorName(err)});
        return 1;
    };
    if (r.duplicates > 0) {
        std.debug.print("hero3d: editor ids: {d} duplicate widget IDs, first: {s}\n", .{ r.duplicates, r.firstText() });
        return 1;
    }
    std.debug.print("hero3d: editor ids ok ({d} components, {d} frames)\n", .{ r.components, r.frames });
    return 0;
}
