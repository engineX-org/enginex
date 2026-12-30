const e = @import("enginex");
const std = @import("std");

// ANCHOR: profile
const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        if (comptime e.profile.has3d) {
            const L = e.physics3d.Layers(enum { world, player });
            var m = L.Matrix.none();
            m.collide(.player, .world);
            e.physics3d.install(ctx.world, .{ .layers = m });
            e.physics3d.installCameraCollision(ctx.world);
        }
    }
};

const EditorOptions = if (e.build_options.editor) e.editor.Options else void;
// ANCHOR_END: profile

test "add a game: a 3d build has the 3d modules, and e.editor has its declarations only with the editor" {
    try std.testing.expect(e.profile.has3d);
    try std.testing.expectEqual(e.build_options.editor, @hasDecl(e.editor, "Options"));
    try std.testing.expectEqual(e.build_options.editor, EditorOptions != void);
    var h = try e.app.Harness(Game).init(std.testing.allocator, .{ .name = "add-game-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = ".{ .version = 1, .entities = .{} }" } }, .assets = false, .audio = false });
    defer h.deinit();
    h.tick(1);
    try std.testing.expect(h.ctx.world.resource(e.physics3d.Physics3D) != null);
    try std.testing.expect(e.camera3d.brain(h.ctx.world).collision != null);
}
