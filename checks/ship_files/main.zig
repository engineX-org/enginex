const e = @import("enginex");
const game_files = @import("game_files");
const std = @import("std");

const Sprite2D = e.sprite2d.Sprite2D;
const Transform2D = e.transform.Transform2D;

const Game = struct {
    pub fn install(ctx: *e.app.Ctx) void {
        e.installDefaults(ctx.world);
        e.anim.install(ctx.world, .{ .registry = ctx.registry, .source = ctx.source });
    }
};

pub const options: e.app.Options = .{
    .name = "ship-files",
    .scene = "scenes/main.scene",
    .files = game_files.files,
    .assets = false,
    .audio = false,
};

pub fn main(init: std.process.Init) void {
    e.app.runGame(Game, init, options);
}

test "a shipping build plays the sheet and the timeline of the project folder" {
    var h = try e.app.Harness(Game).init(std.testing.allocator, options);
    defer h.deinit();
    h.tick(30);
    var q = h.ctx.world.query(.{ Transform2D, Sprite2D, e.anim.SpriteAnimator2D }).chunks();
    const ch = q.next().?;
    const t = ch.slice(Transform2D)[0];
    const sprite = ch.slice(Sprite2D)[0];
    const animator = ch.slice(e.anim.SpriteAnimator2D)[0];
    try std.testing.expect(animator.playing);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), animator.time, 0.02);
    try std.testing.expectEqual(e.math.v2(16, 16), sprite.region.size);
    try std.testing.expectEqual(e.math.v2(32, 16), sprite.region.pos);
    try std.testing.expectApproxEqAbs(@as(f32, 50), t.pos.x, 2);
}

test "a data file with a registered ending is embedded" {
    var found = false;
    for (game_files.files) |f| {
        if (std.mem.eql(u8, f.path, "notes/tip.note")) found = true;
    }
    try std.testing.expect(found);
}
