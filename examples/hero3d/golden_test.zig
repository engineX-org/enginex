const e = @import("enginex");
const std = @import("std");
const log = e.log;
const autopilot = @import("autopilot.zig");
const pins = @import("pins.zig");
const test_env = @import("test_env.zig");

const anim_lod = e.render3d.anim_lod;

const Mode = struct { name: []const u8, lod: anim_lod.Settings };

const modes = [_]Mode{
    .{ .name = "anim lod off", .lod = anim_lod.off },
    .{ .name = "anim lod on", .lod = lod(0) },
    .{ .name = "anim lod with a budget of 2", .lod = lod(2) },
};

fn lod(budget: u32) anim_lod.Settings {
    return .{ .rate_lod = true, .interpolate = true, .budget = budget, .share_poses = true, .skip_hidden = true };
}

fn printOnly() bool {
    return std.testing.environ.contains(std.testing.allocator, "HERO3D_HASH") catch false;
}

fn measure(loaded: *e.Assets, pin: pins.Pin, settings: anim_lod.Settings) !autopilot.Result {
    const gpa = e.fileio.alloc;
    const first = try autopilot.run(.{ .gpa = gpa, .assets = loaded, .seed = pin.seed, .ticks = pin.ticks, .workers = 0, .scene_text = null, .tick_log = null, .lod = settings });
    errdefer gpa.free(first.trace);
    for ([_]?u32{ 0, null }) |workers| {
        const again = try autopilot.run(.{ .gpa = gpa, .assets = loaded, .seed = pin.seed, .ticks = pin.ticks, .workers = workers, .scene_text = null, .tick_log = null, .lod = settings });
        defer gpa.free(again.trace);
        try std.testing.expectEqual(first.hash, again.hash);
        try std.testing.expectEqual(first.state, again.state);
        try std.testing.expectEqualStrings(first.trace, again.trace);
    }
    return first;
}

test "golden: the autopilot hashes are the pinned values in every anim lod mode" {
    const guard = try test_env.Guard.enter();
    defer guard.leave();
    for (pins.all) |pin| {
        for (modes) |mode| {
            const r = try measure(guard.loaded, pin, mode.lod);
            defer e.fileio.alloc.free(r.trace);
            log.debug("hero3d: autopilot ticks={d} seed={d} crystals={d} deaths={d} hash=0x{x:0>16} state=0x{x:0>16} ({s})\n", .{ pin.ticks, pin.seed, r.crystals, r.deaths, r.hash, r.state, mode.name });
            try std.testing.expect(r.crystals >= 3);
            if (printOnly()) continue;
            try std.testing.expectEqual(pin.hash, r.hash);
            try std.testing.expectEqual(pin.state, r.state);
        }
    }
}
