const std = @import("std");
const e = @import("enginex");
const animlod = @import("animlod.zig");

pub const Check = struct {};

pub fn bench(ctx: *e.app.Ctx, crowd: u32, only: ?[]const u8) u8 {
    return animlod.bench(e.fileio.alloc, crowd, only, ctx.flags.workers);
}
