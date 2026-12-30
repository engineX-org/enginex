const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: install
const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
    }
};
// ANCHOR_END: install

const options: e.app.Options = .{
    .name = "overview-3d-doc",
    .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/main.scene\" }" }, .{ .path = "scenes/main.scene", .bytes = @embedFile("overview_3d.scene") } },
    .assets = false,
    .audio = false,
};

test "3D overview: the scene's meshes and lights are in the frame, with no drawing code" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    h.ctx.world.runRenderHooks(1);
    const s = h.ctx.gfx.r3d.stats;
    try std.testing.expectEqual(@as(u32, 2), s.entities);
    try std.testing.expectEqual(@as(u32, 2), s.visible);
    try std.testing.expectEqual(@as(u32, 1), s.lights);
    try std.testing.expect(s.triangles > 0);
}

test "3D overview: positions are three numbers and rotations are degrees of pitch, yaw and roll" {
    var h = try e.app.Harness(Game).init(gpa, options);
    defer h.deinit();
    const crate = h.ctx.scenes.first().?.find(4).?;
    const t = h.ctx.world.get(e.transform.Transform3D, crate).?;
    const want = e.math3d.Quat.fromEuler(0, std.math.degreesToRadians(@as(f32, 30)), 0);
    try std.testing.expectApproxEqAbs(want.y, t.rot.y, 1e-5);
    try std.testing.expectApproxEqAbs(want.w, t.rot.w, 1e-5);
    const lamp = h.ctx.scenes.first().?.find(5).?;
    try std.testing.expectEqual(@as(f32, 1.5), h.ctx.world.get(e.transform.Transform3D, lamp).?.pos.y);
}
