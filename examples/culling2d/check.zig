//! The rendered check of canvas culling (`--check`, needs a window and a GPU that can save a screenshot).
//! Three scenes (one camera, a zoomed camera, two cameras side by side) are each drawn with culling off
//! and on, and the pictures are compared byte for byte. Each scene has parallax plates, rotated and
//! scaled sprites, meshes, additive halos and soft lights with shadows, with items on both sides of
//! the edge of every view and lights and shadow casters outside the view that reach into it. It also
//! asserts that culling left draws out (in every view of the split scene), and that it left none out
//! when it is off. Two more scenes draw each camera of the split scene alone in its half of the window,
//! and each half of the split picture must equal that picture: two outputs in one frame draw what one does.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const Scenes = @import("Scenes.zig");

const gfx = e.gfx;
const Scene = Scenes.Scene;

const dir = "zig-out/";
const per_variant = 14;
const shot_at = 8;

const order = [_]Scene{ .single, .zoom, .split, .left, .right };

fn variantPath(o: struct { s: Scene, cull: bool }) [:0]const u8 {
    return switch (o.s) {
        inline else => |t| if (o.cull) dir ++ "culling2d_" ++ @tagName(t) ++ "_on.png" else dir ++ "culling2d_" ++ @tagName(t) ++ "_off.png",
    };
}

const Report = struct {
    failed: bool = false,

    fn is(r: *Report, what: []const u8, ok: bool, comptime fmt: []const u8, args: anytype) void {
        log.result(ok, "culling2d: {s} {s}: " ++ fmt ++ "\n", .{ if (ok) "ok  " else "FAIL", what } ++ args);
        if (!ok) r.failed = true;
    }

    fn fail(r: *Report, what: []const u8, comptime fmt: []const u8, args: anytype) void {
        log.err("culling2d: FAIL {s}: " ++ fmt ++ "\n", .{what} ++ args);
        r.failed = true;
    }
};

fn comparePair(r: *Report, s: Scene) void {
    var name_buf: [64]u8 = undefined;
    const name = std.mem.print(&name_buf, "{s}: culled == unculled", .{@tagName(s)}) catch "pair";
    const a = gfx.readImageFile(variantPath(.{ .s = s, .cull = false })) orelse return r.fail(name, "cannot read {s} (a screenshot needs Metal, or a GL build)", .{variantPath(.{ .s = s, .cull = false })});
    defer a.deinit();
    const b = gfx.readImageFile(variantPath(.{ .s = s, .cull = true })) orelse return r.fail(name, "cannot read {s}", .{variantPath(.{ .s = s, .cull = true })});
    defer b.deinit();
    if (a.w != b.w or a.h != b.h) return r.fail(name, "the pictures differ in size", .{});
    var differ: u64 = 0;
    var ink: u64 = 0;
    var max: u8 = 0;
    for (0..a.w * a.h) |i| {
        const o = i * 4;
        var d = false;
        for (0..4) |c| {
            if (a.px[o + c] != b.px[o + c]) {
                d = true;
                const df = if (a.px[o + c] > b.px[o + c]) a.px[o + c] - b.px[o + c] else b.px[o + c] - a.px[o + c];
                max = @max(max, df);
            }
        }
        if (d) differ += 1;
        if (!std.mem.eql(u8, a.px[o .. o + 3], a.px[0..3])) ink += 1;
    }
    const total: u64 = @as(u64, a.w) * a.h;
    r.is(name, differ == 0 and ink * 5 > total, "{d} of {d} pixels differ (largest step {d}); {d:.1} % of the picture is not background", .{ differ, total, max, @as(f64, @floatFromInt(ink)) * 100.0 / @as(f64, @floatFromInt(total)) });
}

fn compareHalf(r: *Report, half: Scene) void {
    var name_buf: [64]u8 = undefined;
    const name = std.mem.print(&name_buf, "split output {d} == {s} alone", .{ @intFromBool(half == .right), @tagName(half) }) catch "half";
    const a = gfx.readImageFile(variantPath(.{ .s = .split, .cull = true })) orelse return r.fail(name, "cannot read {s}", .{variantPath(.{ .s = .split, .cull = true })});
    defer a.deinit();
    const b = gfx.readImageFile(variantPath(.{ .s = half, .cull = true })) orelse return r.fail(name, "cannot read {s}", .{variantPath(.{ .s = half, .cull = true })});
    defer b.deinit();
    if (a.w != b.w or a.h != b.h) return r.fail(name, "the pictures differ in size", .{});
    const x0 = if (half == .right) a.w / 2 else 0;
    const x1 = if (half == .right) a.w else a.w / 2;
    var differ: u64 = 0;
    var max: u8 = 0;
    for (0..a.h) |y| for (x0..x1) |x| {
        const o = (y * a.w + x) * 4;
        var d = false;
        for (0..4) |c| {
            if (a.px[o + c] != b.px[o + c]) {
                d = true;
                const df = if (a.px[o + c] > b.px[o + c]) a.px[o + c] - b.px[o + c] else b.px[o + c] - a.px[o + c];
                max = @max(max, df);
            }
        }
        if (d) differ += 1;
    };
    const total: u64 = @as(u64, x1 - x0) * a.h;
    r.is(name, differ == 0, "{d} of {d} pixels differ (largest step {d})", .{ differ, total, max });
}

pub const Step = struct {
    /// The frame to record: the same for the culled and the unculled run of a scene.
    frame: u32,
    done: ?u8 = null,
};

pub const Check = struct {
    stats_on: [order.len]gfx.CullStats = @splat(.{}),
    stats_off: [order.len]gfx.CullStats = @splat(.{}),

    /// Called once per frame before the frame is recorded.
    pub fn drive(c: *Check, gx: *gfx.Gfx, scenes: *Scenes, frame: u32) Step {
        const variants = order.len * 2;
        if (frame >= variants * per_variant + 4) return .{ .frame = 0, .done = c.evaluate() };
        if (frame >= variants * per_variant) return .{ .frame = 0 };
        const k = frame / per_variant;
        const f = frame % per_variant;
        const s = order[k / 2];
        const cull = k % 2 == 1;
        if (f == 0) {
            scenes.setup(gx, s);
            gx.culling = cull;
        }
        if (f == shot_at) gx.requestScreenshot(variantPath(.{ .s = s, .cull = cull }));
        if (f == shot_at + 1) (if (cull) &c.stats_on[k / 2] else &c.stats_off[k / 2]).* = gx.cull_stats;
        return .{ .frame = f };
    }

    fn evaluate(c: *const Check) u8 {
        var r = Report{};
        for (order, 0..) |s, i| {
            comparePair(&r, s);
            const on = c.stats_on[i];
            const off = c.stats_off[i];
            const share = if (on.items > 0) @as(f64, @floatFromInt(on.culled)) * 100.0 / @as(f64, @floatFromInt(on.items)) else 0;
            r.is(@tagName(s), on.culled > 0 and share >= 30, "culling on left out {d} of {d} draws ({d:.1} %, {d} vertices)", .{ on.culled, on.items, share, on.culled_vertices });
            r.is(@tagName(s), off.culled == 0 and off.items > 0, "culling off left out {d} of {d} draws", .{ off.culled, off.items });
            if (s == .left or s == .right) compareHalf(&r, s);
            if (s == .split) {
                r.is(@tagName(s), on.culled_by_output[0] > 0 and on.culled_by_output[1] > 0, "view 0 left out {d} draws, view 1 left out {d}", .{ on.culled_by_output[0], on.culled_by_output[1] });
            }
        }
        log.result(!(r.failed), "culling2d: {s}\n", .{if (r.failed) "FAILED" else "all ok"});
        return if (r.failed) 1 else 0;
    }
};
