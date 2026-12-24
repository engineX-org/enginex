const e = @import("enginex");

const gfx = e.gfx;
const anim_lod = e.render3d.anim_lod;

pub const Guard = struct {
    headless: bool,
    lod: anim_lod.Settings,
    root: [1024]u8,
    root_len: usize,

    pub fn enter() !Guard {
        var g: Guard = .{ .headless = gfx.headless, .lod = anim_lod.defaults, .root = undefined, .root_len = e.fileio.assetRoot().len };
        @memcpy(g.root[0..g.root_len], e.fileio.assetRoot());
        if (!e.fileio.useDefaultAssetRoot()) return error.NoAssets;
        gfx.headless = true;
        return g;
    }

    pub fn leave(g: *const Guard) void {
        gfx.headless = g.headless;
        anim_lod.defaults = g.lod;
        e.fileio.setAssetRoot(g.root[0..g.root_len]);
    }
};
