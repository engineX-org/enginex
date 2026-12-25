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

const rg = e.rendergraph;
const q = rg.quality;

const one_output = [_]e.math.Rect{e.math.Rect.r(0, 0, 1, 1)};

test "graph: the features of every entry and run go into the graph of their check, on, with no warning" {
    const gpa = std.testing.allocator;
    inline for (manifest.checks) |c| {
        inline for (c.runs) |r| {
            if (c.bench == .cpu) continue;
            const path = "checks/3d/" ++ (r.graph orelse c.graph);
            var reg = rg.effects.Registry.withBuiltins();
            var d: rg.schema.Diag = .{};
            var h = rg.host.Host.init(gpa, &reg, .{ .name = path, .path = path }, &one_output, &d) catch |err| {
                std.debug.print("{s}: {s}\n", .{ path, d.message() });
                return err;
            };
            defer h.deinit();
            for (r.features orelse c.features) |name| {
                const feature = std.meta.stringToEnum(q.Feature, name) orelse return error.UnknownFeature;
                q.addToGraph(&h, feature) catch |err| {
                    std.debug.print("{s} {s}: add {s}: {s}\n", .{ c.name, r.name, name, h.diag.message() });
                    return err;
                };
                if (std.meta.stringToEnum(q.Stage, name)) |stage| {
                    try q.setStage(&h, stage, true);
                    try std.testing.expect(q.stageEnabled(&h, stage));
                }
            }
            if (!c.msaa) try q.setAntialiasing(&h, .none);
            for (h.plan.warnings) |w| std.debug.print("{s} {s}: warning: {s}\n", .{ c.name, r.name, w });
            try std.testing.expectEqual(@as(usize, 0), h.plan.warnings.len);
        }
    }
}

fn passList(gpa: std.mem.Allocator, h: *const rg.host.Host) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (h.plan.passes) |p| try out.print(gpa, "{s}{s}\n", .{ p.name, if (p.on) " on" else " off" });
    return out.toOwnedSlice(gpa);
}

const head =
    \\sun_shadow on
    \\spot_shadows on
    \\point_shadows on
    \\depth_prepass on
    \\
;

const mid =
    \\ssao on
    \\ssao_blur on
    \\light_binning on
    \\opaque on
    \\sky on
    \\transparent on
    \\
;

const Expected = struct {
    features: []const q.Feature,
    upscaler: ?q.Upscaler = null,
    passes: []const u8,
};

const expected_lists = [_]Expected{
    .{
        .features = &.{ .taa, .render_scale, .velocity_view },
        .passes = head ++ "velocity on\n" ++ mid ++ "taa off\ntonemap on\nresample off\nvelocity_view off\nfxaa off\n",
    },
    .{
        .features = &.{ .fsr2, .velocity_view },
        .upscaler = .{ .fsr2 = .custom },
        .passes = head ++ "velocity on\n" ++ mid ++ "fsr2 on\ntonemap on\nvelocity_view off\nfxaa off\n",
    },
    .{
        .features = &.{.smaa},
        .passes = head ++ "ssao_depth on\n" ++ mid ++ "tonemap on\nsmaa off\n",
    },
};

test "graph: TAA, FSR2 and SMAA added to checks3d.zon compile to the pass list of a graph written by hand with them" {
    const gpa = std.testing.allocator;
    for (expected_lists) |want| {
        var reg = rg.effects.Registry.withBuiltins();
        var d: rg.schema.Diag = .{};
        var h = try rg.host.Host.init(gpa, &reg, .{ .name = "checks3d.zon", .path = "checks/3d/checks3d.zon" }, &one_output, &d);
        defer h.deinit();
        for (want.features) |f| try q.addToGraph(&h, f);
        if (want.upscaler) |mode| try q.setUpscaler(&h, mode);
        try std.testing.expectEqual(@as(usize, 0), h.plan.warnings.len);
        const got = try passList(gpa, &h);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(want.passes, got);
    }
}
