const e = @import("enginex");

pub const Guard = struct {
    loaded: *e.Assets,

    pub fn enter() !Guard {
        const loaded = try e.Assets.create(.{ .gpa = e.fileio.alloc });
        errdefer loaded.destroy();
        if (!loaded.files.useDefaultRoot()) return error.NoAssets;
        return .{ .loaded = loaded };
    }

    pub fn leave(g: *const Guard) void {
        g.loaded.destroy();
    }
};
