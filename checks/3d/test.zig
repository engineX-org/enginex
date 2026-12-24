const std = @import("std");
const e = @import("enginex");
const main = @import("main.zig");
const manifest = @import("manifest.zig");

test "scene: every checks3d scene loads and saving it gives the same bytes" {
    var was: [1024]u8 = undefined;
    const was_len = e.fileio.assetRoot().len;
    @memcpy(was[0..was_len], e.fileio.assetRoot());
    defer e.fileio.setAssetRoot(was[0..was_len]);
    if (!e.fileio.useDefaultAssetRoot()) return error.NoAssets;
    inline for (manifest.checks) |c| {
        var opts = main.options;
        opts.scene = c.scene;
        var h = try e.app.Harness(main.Game).init(e.fileio.alloc, opts);
        defer h.deinit();
        try std.testing.expect(h.ctx.world.entityCount() > 0);
        const saved = try h.saveScene(e.fileio.alloc);
        defer e.fileio.alloc.free(saved);
        std.testing.expectEqualStrings(@embedFile(c.scene), saved) catch |err| {
            std.debug.print("checks3d: {s} is not canonical (zig build checks3d -- --scene-fmt=checks/3d/{s})\n", .{ c.scene, c.scene });
            return err;
        };
    }
}
