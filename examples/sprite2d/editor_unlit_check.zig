//! Editor check of the Unlit switch (`sprite2d-check --editor --editor-unlit`, needs a window and a GPU). It
//! opens `scenes/lit.scene`, a normal-mapped sprite under a dark ambient with one lamp, with the Scene view
//! and the Game view side by side. A first picture is the scene as its file has it. A second has Unlit
//! switched on for scene tabs. A third has Unlit off again, a white ambient and the light pass off, so the
//! Scene view shows the sprite at its texture colours. The Unlit Scene view must be that third picture and
//! brighter than the first, and the Game view must not change with the switch. A prefab tab must start
//! with Unlit on. The pictures go to `zig-out/sprite2d_editor_unlit`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const CanvasModulate = e.lights2d.CanvasModulate;

const dir = "zig-out/sprite2d_editor_unlit/";
const dark_png = dir ++ "dark.png";
const unlit_png = dir ++ "unlit.png";
const flat_png = dir ++ "flat.png";

const lit_scene = "scenes/lit.scene";
const prefab = "prefabs/walker.scene";
const max_dark_luma_share = 0.7;
const min_lit_pixels_per_point2 = 500;

const Shot = struct { scene: ?[4]f32 = null, game: ?[4]f32 = null };

pub const Check = struct {
    ok: bool = true,
    dark: Shot = .{},
    unlit: Shot = .{},
    flat: Shot = .{},
    min_lit_pixels: usize = 0,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("sprite2d: editor unlit check FAIL: " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn take(s: *e.editor.Session, comptime path: [:0]const u8) Shot {
        e.fileio.makeParentDirs(path);
        s.screenshot(path);
        return .{ .scene = s.sceneViewRect(), .game = s.gameViewRect() };
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        switch (frame) {
            20 => {
                const k = s.ed.dpi();
                self.min_lit_pixels = @intFromFloat(min_lit_pixels_per_point2 * k * k);
                s.hideGraphPanel();
                s.splitViews();
                s.freezePreview(.{ .frozen = true });
                s.showSceneOverlays(.{ .on = false });
                s.openTab(prefab);
            },
            30 => {
                if (!s.ed.sceneUnlit()) self.fail("Unlit is off in a prefab tab that was just opened", .{});
                s.openTab(lit_scene);
            },
            40 => {
                if (s.ed.sceneUnlit()) self.fail("Unlit is on in a scene tab before it is switched on", .{});
                s.doc().select(null);
            },
            70 => self.dark = take(s, dark_png),
            75 => s.ed.unlit.getPtr(.scene).* = true,
            105 => self.unlit = take(s, unlit_png),
            110 => {
                s.ed.unlit.getPtr(.scene).* = false;
                s.setGraphPassEnabled(.{ .name = "lights", .on = false });
                var it = s.doc().world().query(.{*CanvasModulate}).chunks();
                while (it.next()) |ch| {
                    for (ch.slice(CanvasModulate)) |*cm| cm.color = .white;
                }
            },
            140 => self.flat = take(s, flat_png),
            150 => s.quit(self.evaluate()),
            else => {},
        }
    }

    fn sameRect(a: ?[4]f32, b: ?[4]f32) bool {
        return a != null and b != null and std.mem.eql(f32, &a.?, &b.?);
    }

    fn meanLuma(img: e.gfx.Rgba, rect: [4]f32) f64 {
        const x0: usize = @intFromFloat(@max(rect[0], 0));
        const y0: usize = @intFromFloat(@max(rect[1], 0));
        const x1: usize = @min(@as(usize, @intFromFloat(@max(rect[0] + rect[2], 0))), img.w);
        const y1: usize = @min(@as(usize, @intFromFloat(@max(rect[1] + rect[3], 0))), img.h);
        if (x1 <= x0 or y1 <= y0) return 0;
        var sum: f64 = 0;
        for (y0..y1) |y| {
            for (x0..x1) |x| {
                const o = (y * img.w + x) * 4;
                sum += 0.2126 * @as(f64, @floatFromInt(img.px[o])) + 0.7152 * @as(f64, @floatFromInt(img.px[o + 1])) + 0.0722 * @as(f64, @floatFromInt(img.px[o + 2]));
            }
        }
        return sum / @as(f64, @floatFromInt((x1 - x0) * (y1 - y0))) / 255;
    }

    fn evaluate(self: *Check) u8 {
        if (!self.ok) return 1;
        const scene = self.dark.scene orelse {
            self.fail("the Scene view is not visible", .{});
            return 1;
        };
        const game = self.dark.game orelse {
            self.fail("the Game view is not visible", .{});
            return 1;
        };
        for ([_]Shot{ self.unlit, self.flat }) |shot| {
            if (!sameRect(self.dark.scene, shot.scene) or !sameRect(self.dark.game, shot.game)) self.fail("a view moved between the pictures", .{});
        }
        const dark = e.gfx.readImageFile(dark_png) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{dark_png});
            return 1;
        };
        defer dark.deinit();
        const unlit = e.gfx.readImageFile(unlit_png) orelse {
            self.fail("cannot read {s}", .{unlit_png});
            return 1;
        };
        defer unlit.deinit();
        const flat = e.gfx.readImageFile(flat_png) orelse {
            self.fail("cannot read {s}", .{flat_png});
            return 1;
        };
        defer flat.deinit();
        const dark_luma = meanLuma(dark, scene);
        const unlit_luma = meanLuma(unlit, scene);
        const scene_off = unlit.differingIn(flat, scene) orelse 0;
        const game_changed = unlit.differingIn(dark, game) orelse 0;
        const game_lit = dark.differingIn(flat, game) orelse 0;
        log.debug("sprite2d: editor unlit check: mean luma of the Scene view: {d:.4} lit, {d:.4} unlit; {d} pixels of the unlit Scene view differ from the texture colours; the switch changes {d} pixels of the Game view, the lighting {d}\n", .{ dark_luma, unlit_luma, scene_off, game_changed, game_lit });
        if (dark_luma > unlit_luma * max_dark_luma_share) self.fail("the Scene view has a mean luma of {d:.4} lit and {d:.4} unlit, want the lit one at most {d} of the unlit one", .{ dark_luma, unlit_luma, max_dark_luma_share });
        if (scene_off != 0) self.fail("{d} pixels of the unlit Scene view differ from the texture colours", .{scene_off});
        if (game_changed != 0) self.fail("the Unlit switch changes {d} pixels of the Game view", .{game_changed});
        if (game_lit < self.min_lit_pixels) self.fail("the lighting changes only {d} pixels of the Game view, want at least {d}", .{ game_lit, self.min_lit_pixels });
        if (self.ok) log.debug("sprite2d: editor unlit check ok\n", .{});
        return if (self.ok) 0 else 1;
    }
};
