const e = @import("enginex");
const std = @import("std");

// ANCHOR: limiter
fn tuneLimiter(ctx: *e.app.Ctx, sparkle: bool) void {
    const s = &ctx.gfx.r3d.settings;
    s.roughness_limiter = !sparkle;
    s.roughness_limiter_amount = 0.5;
    s.roughness_limiter_limit = 0.1;
}
// ANCHOR_END: limiter

const Bare = struct {};

test "lights and shadows: the roughness limiter is on by default and is a setting of the run" {
    var h = try e.app.Harness(Bare).init(std.testing.allocator, .{ .name = "limiter-doc", .assets = false, .audio = false });
    defer h.deinit();
    const s = &h.ctx.gfx.r3d.settings;
    try std.testing.expect(s.roughness_limiter);
    try std.testing.expectEqual(@as(f32, 0.25), s.roughness_limiter_amount);
    try std.testing.expectEqual(@as(f32, 0.18), s.roughness_limiter_limit);
    tuneLimiter(h.ctx, true);
    try std.testing.expect(!s.roughness_limiter);
    try std.testing.expectEqual(@as(f32, 0.5), s.roughness_limiter_amount);
}
