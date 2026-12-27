const e = @import("enginex");

const anim_lod = e.render3d.anim_lod;

pub const Guard = struct {
    lod: anim_lod.Settings,
    loaded: *e.Assets,

    pub fn enter() !Guard {
        const loaded = try e.Assets.create(.{ .gpa = e.fileio.alloc });
        errdefer loaded.destroy();
        if (!loaded.files.useDefaultRoot()) return error.NoAssets;
        return .{ .lod = anim_lod.defaults, .loaded = loaded };
    }

    pub fn leave(g: *const Guard) void {
        anim_lod.defaults = g.lod;
        g.loaded.destroy();
    }
};
