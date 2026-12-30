const e = @import("enginex");
const std = @import("std");

const gpa = std.testing.allocator;

// ANCHOR: texture
fn crateTexture(world: *e.ecs.World) ?*e.gfx.Texture {
    const assets = e.Assets.of(world) orelse return null;
    return assets.texture("art/crate.png");
}

fn registerCheckerboard(assets: *e.Assets) void {
    const px = [_]u8{ 255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255 };
    assets.registerTexture("generated/checker", e.gfx.textureFromPixels(2, 2, &px, .RGBA8));
}
// ANCHOR_END: texture

// ANCHOR: io
const Pack = struct {
    names: []const []const u8,
    blobs: []const []const u8,

    fn find(p: *const Pack, rel: []const u8) ?[]const u8 {
        for (p.names, p.blobs) |n, b| if (std.mem.eql(u8, n, rel)) return b;
        return null;
    }

    fn read(ctx: ?*anyopaque, rel: []const u8) ?[]u8 {
        const p: *const Pack = @ptrCast(@alignCast(ctx.?));
        return e.fileio.alloc.dupe(u8, p.find(rel) orelse return null) catch null;
    }

    fn size(ctx: ?*anyopaque, rel: []const u8) ?u64 {
        const p: *const Pack = @ptrCast(@alignCast(ctx.?));
        return (p.find(rel) orelse return null).len;
    }

    fn open(ctx: ?*anyopaque, rel: []const u8) ?*anyopaque {
        const p: *const Pack = @ptrCast(@alignCast(ctx.?));
        for (p.names, p.blobs) |n, *b| if (std.mem.eql(u8, n, rel)) return @ptrCast(@constCast(b));
        return null;
    }

    fn readAt(_: ?*anyopaque, file: *anyopaque, offset: u64, out: []u8) usize {
        const blob: *const []const u8 = @ptrCast(@alignCast(file));
        return e.fileio.copyAt(blob.*, offset, out);
    }

    fn io(p: *Pack) e.fileio.AssetIo {
        return .{ .ctx = p, .read = read, .size = size, .open = open, .readAt = readAt };
    }
};
// ANCHOR_END: io

// ANCHOR: user
fn saveSettings(ctx: *e.app.Ctx, text: []const u8) bool {
    var buf: [1024]u8 = undefined;
    return e.fileio.writeFile(e.fileio.userPath(.{ .buf = &buf, .app = ctx.run.app_name, .name = "settings.zon" }), text);
}
// ANCHOR_END: user

const Bare = struct {};
const options: e.app.Options = .{ .name = "assets-doc", .files = &.{ .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"s.scene\" }" }, .{ .path = "s.scene", .bytes = ".{ .version = 1, .entities = .{} }" } }, .assets = false, .audio = false };

test "assets and files: a texture is cached by path, and a texture made in code is found by its name" {
    e.log.expectErr(.{ .contains = "art/crate.png" });
    defer _ = e.log.endExpectedErr();
    var h = try e.app.Harness(Bare).init(gpa, options);
    defer h.deinit();
    const t = crateTexture(h.ctx.world).?;
    try std.testing.expectEqual(t, crateTexture(h.ctx.world).?);
    try std.testing.expectEqual(@as(f32, 1), t.w);
    _ = &registerCheckerboard;
    h.ctx.assets.registerTexture("generated/checker", .{ .w = 2, .h = 2 });
    try std.testing.expectEqual(@as(f32, 2), h.ctx.assets.texture("generated/checker").w);
    _ = &saveSettings;
}

test "assets and files: an AssetIo is where every asset read goes" {
    var h = try e.app.Harness(Bare).init(gpa, options);
    defer h.deinit();
    var pack: Pack = .{ .names = &.{"levels/one.txt"}, .blobs = &.{"#..#"} };
    h.ctx.assets.files.io = pack.io();
    const bytes = h.ctx.assets.files.read("levels/one.txt").?;
    defer e.fileio.alloc.free(bytes);
    try std.testing.expectEqualStrings("#..#", bytes);
    try std.testing.expectEqual(@as(?u64, 4), h.ctx.assets.files.size("levels/one.txt"));
    try std.testing.expectEqual(@as(?[]u8, null), h.ctx.assets.files.read("levels/two.txt"));
    try std.testing.expect(h.ctx.assets.files.has("levels/one.txt"));
    try std.testing.expect(!h.ctx.assets.files.has("levels/two.txt"));
    try std.testing.expectEqual(@as(i96, 0), h.ctx.assets.files.modified("levels/one.txt"));
}
