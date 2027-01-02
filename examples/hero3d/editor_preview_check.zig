const e = @import("enginex");
const std = @import("std");
const log = e.log;

const cells_x = 32;
const cells_y = 18;
const cell_tolerance = 24;

const Rect = [4]f32;

pub const Check = struct {
    dir: []const u8,
    ok: bool = true,
    scene: ?Rect = null,
    game: ?Rect = null,
    orbit: ?Rect = null,
    first_person: ?Rect = null,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("hero3d: editor preview check FAIL: " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn shot(self: *Check, s: *e.editor.Session, comptime name: []const u8) void {
        var buf: [600]u8 = undefined;
        s.screenshot(std.mem.print(&buf, "{s}/" ++ name, .{self.dir}) catch return);
    }

    fn read(self: *Check, comptime name: []const u8) ?e.gfx.Rgba {
        var buf: [600]u8 = undefined;
        return e.gfx.readImageFile(std.mem.printSentinel(&buf, "{s}/" ++ name, .{self.dir}, 0) catch return null) orelse {
            self.fail("cannot read {s}/" ++ name ++ " (a screenshot needs Metal, or a GL build)", .{self.dir});
            return null;
        };
    }

    fn preview(self: *Check, s: *e.editor.Session, comptime camera: []const u8) void {
        const sid = s.idNamed(camera) orelse return self.fail("the scene has no entity called " ++ camera, .{});
        s.setPreview(.{ .on = true, .camera = sid });
    }

    fn evaluate(self: *Check) u8 {
        const scene = self.scene orelse return 1;
        const game = self.game orelse return 1;
        const orbit = self.orbit orelse return 1;
        const first_person = self.first_person orelse return 1;
        const off = self.read("editor_preview_off.png") orelse return 1;
        defer off.deinit();
        const with_orbit = self.read("editor_preview_orbit.png") orelse return 1;
        defer with_orbit.deinit();
        const with_fp = self.read("editor_preview_first_person.png") orelse return 1;
        defer with_fp.deinit();
        const back = self.read("editor_preview_back.png") orelse return 1;
        defer back.deinit();

        const total = cells_x * cells_y;
        const same_as_game = differingCells(.{ .a = with_orbit, .a_rect = orbit, .b = with_orbit, .b_rect = game });
        const from_editor = differingCells(.{ .a = with_orbit, .a_rect = orbit, .b = off, .b_rect = orbit });
        const other_camera = differingCells(.{ .a = with_fp, .a_rect = first_person, .b = with_fp, .b_rect = game });
        const restored = differingCells(.{ .a = back, .a_rect = scene, .b = off, .b_rect = scene });
        log.debug("hero3d: editor preview check: of {d} cells, the orbit preview differs from the Game view in {d} and from the editor camera's picture in {d}, the first person preview differs from the Game view in {d}, and the Scene view after Preview differs from the one before in {d}\n", .{ total, same_as_game, from_editor, other_camera, restored });
        if (same_as_game * 20 > total) self.fail("the preview of the orbit camera differs from the Game view, which shows that camera, in {d} of {d} cells", .{ same_as_game, total });
        if (from_editor * 4 < total) self.fail("the preview of the orbit camera differs from the editor camera's picture in only {d} of {d} cells", .{ from_editor, total });
        if (other_camera * 4 < total) self.fail("the preview of the first person camera differs from the Game view, which shows the orbit camera, in only {d} of {d} cells", .{ other_camera, total });
        if (restored * 20 > total) self.fail("with Preview off again the Scene view differs from the one before Preview in {d} of {d} cells", .{ restored, total });

        const bar = @max(orbit[1] - scene[1], orbit[0] - scene[0]);
        if (bar >= 8) {
            const at: [2]f32 = if (orbit[1] - scene[1] >= 8) .{ scene[0] + scene[2] * 0.5, scene[1] + (orbit[1] - scene[1]) * 0.5 } else .{ scene[0] + (orbit[0] - scene[0]) * 0.5, scene[1] + scene[3] * 0.5 };
            const o = (@as(usize, @intFromFloat(at[1])) * @as(usize, with_orbit.w) + @as(usize, @intFromFloat(at[0]))) * 4;
            if (with_orbit.px[o] > 8 or with_orbit.px[o + 1] > 8 or with_orbit.px[o + 2] > 8) self.fail("the bar beside the preview is not black at {d:.0}, {d:.0}: {any}", .{ at[0], at[1], with_orbit.px[o..][0..3] });
        }
        if (self.ok) log.debug("hero3d: editor preview check ok\n", .{});
        return if (self.ok) 0 else 1;
    }
};

fn cellMean(img: e.gfx.Rgba, rect: Rect, cx: usize, cy: usize) [3]f32 {
    const x0: usize = @intFromFloat(rect[0] + rect[2] * @as(f32, @floatFromInt(cx)) / cells_x);
    const x1: usize = @intFromFloat(rect[0] + rect[2] * @as(f32, @floatFromInt(cx + 1)) / cells_x);
    const y0: usize = @intFromFloat(rect[1] + rect[3] * @as(f32, @floatFromInt(cy)) / cells_y);
    const y1: usize = @intFromFloat(rect[1] + rect[3] * @as(f32, @floatFromInt(cy + 1)) / cells_y);
    const w: usize = img.w;
    const h: usize = img.h;
    var sum: [3]f32 = .{ 0, 0, 0 };
    var n: f32 = 0;
    var y = y0;
    while (y < @min(@max(y1, y0 + 1), h)) : (y += 1) {
        var x = x0;
        while (x < @min(@max(x1, x0 + 1), w)) : (x += 1) {
            const o = (y * w + x) * 4;
            for (&sum, img.px[o..][0..3]) |*total, v| total.* += @floatFromInt(v);
            n += 1;
        }
    }
    return .{ sum[0] / @max(n, 1), sum[1] / @max(n, 1), sum[2] / @max(n, 1) };
}

fn differingCells(o: struct { a: e.gfx.Rgba, a_rect: Rect, b: e.gfx.Rgba, b_rect: Rect }) usize {
    var n: usize = 0;
    for (0..cells_y) |cy| {
        for (0..cells_x) |cx| {
            const p = cellMean(o.a, o.a_rect, cx, cy);
            const q = cellMean(o.b, o.b_rect, cx, cy);
            if (@abs(p[0] - q[0]) > cell_tolerance or @abs(p[1] - q[1]) > cell_tolerance or @abs(p[2] - q[2]) > cell_tolerance) n += 1;
        }
    }
    return n;
}

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const self: *Check = @ptrCast(@alignCast(ctx.?));
    switch (frame) {
        5 => {
            s.hideGraphPanel();
            s.splitViews();
            s.showSceneOverlays(.{ .on = false });
            s.showSceneIcons(.{ .on = false });
        },
        20 => s.setCamera3(.{ .eye = e.math3d.Vec3.v(0, 30, 26), .yaw = 0, .pitch = -0.86, .dist = 38 }),
        80 => {
            self.scene = s.sceneViewRect();
            self.game = s.gameViewRect();
            if (self.scene == null or self.game == null) self.fail("the Scene view and the Game view are not both shown", .{});
            if (s.previewRect() != null) self.fail("the Scene view shows a preview before Preview is on", .{});
            self.shot(s, "editor_preview_off.png");
        },
        85 => self.preview(s, "first person camera"),
        145 => {
            self.first_person = s.previewRect() orelse return self.fail("Preview is on and the Scene view shows no picture of the first person camera", .{});
            self.shot(s, "editor_preview_first_person.png");
        },
        150 => self.preview(s, "orbit camera"),
        210 => {
            self.orbit = s.previewRect() orelse return self.fail("Preview is on and the Scene view shows no picture of the orbit camera", .{});
            self.shot(s, "editor_preview_orbit.png");
        },
        215 => s.setPreview(.{ .on = false }),
        275 => {
            if (s.previewRect() != null) self.fail("the Scene view still shows a preview with Preview off", .{});
            self.shot(s, "editor_preview_back.png");
        },
        285 => s.quit(self.evaluate()),
        else => {},
    }
}
