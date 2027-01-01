//! Editor check of navigation (`--editor --editor-nav-check`, needs a window and a GPU). Project Settings
//! has a box for each pair of the game's collision layers, which the editor reads from the game's own
//! registry. Bake navigation in the editor, sent to a folder below the shots, writes the bytes of the
//! committed hero3d.navmesh and of its stamp and leaves the mesh up to date; the Scene view draws the mesh
//! and the selected wolf's path, in edit mode once the wolf has a target and while the game runs, and the
//! Game view draws neither. No file that git tracks is written. `--editor-nav-shots=<dir>` keeps the
//! pictures there.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const nav3d = e.nav3d;
const Layer = @import("game.zig").Layer;
const asset = "hero3d.navmesh";
const navigation_id = 62;
const wolf_id = 7;

pub const Check = struct {
    dir: []const u8 = "zig-out",
    ok: bool = true,
    rect: ?[4]f32 = null,
    play_frame: ?u32 = null,
    path_frame: ?u32 = null,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("hero3d: editor nav check FAIL: " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn shot(self: *Check, s: *e.editor.Session, comptime name: []const u8) void {
        var buf: [600]u8 = undefined;
        s.screenshot(std.mem.print(&buf, "{s}/" ++ name, .{self.dir}) catch return);
    }

    fn bake(self: *Check, s: *e.editor.Session) void {
        const w = s.doc().world();
        const files = &(e.Assets.of(w) orelse return self.fail("the editor's world names no run", .{})).files;
        const committed = files.read(asset) orelse return self.fail("{s} is missing", .{asset});
        defer e.fileio.alloc.free(committed);
        const stamp = nav3d.readStamp(files, asset);
        const text_before = s.doc().sceneBytes() catch return self.fail("no scene text", .{});
        defer e.fileio.alloc.free(text_before);
        if (nav3d.sourceHash(w) != stamp) self.fail("the editor's level hashes to {?x}, the committed stamp is {?x}", .{ nav3d.sourceHash(w), stamp });

        var db: [600]u8 = undefined;
        const out_dir = std.mem.print(&db, "{s}/nav_bake", .{self.dir}) catch return;
        s.bakeNavigation(out_dir);

        var pb: [700]u8 = undefined;
        const out_file = std.mem.printSentinel(&pb, "{s}/{s}", .{ out_dir, asset }, 0) catch return;
        const written = e.fileio.readFile(out_file) orelse return self.fail("the bake left no {s}", .{out_file});
        defer e.fileio.alloc.free(written);
        if (!std.mem.eql(u8, committed, written)) self.fail("the editor baked {d} bytes that are not the committed {d} bytes of {s}", .{ written.len, committed.len, asset });
        var sb: [700]u8 = undefined;
        const out_stamp = std.mem.printSentinel(&sb, "{s}/{s}{s}", .{ out_dir, asset, nav3d.stamp_ext }, 0) catch return;
        const stamp_text = e.fileio.readFile(out_stamp) orelse return self.fail("the bake left no {s}", .{out_stamp});
        defer e.fileio.alloc.free(stamp_text);
        const committed_stamp = files.read(asset ++ nav3d.stamp_ext) orelse return self.fail("{s}{s} is missing", .{ asset, nav3d.stamp_ext });
        defer e.fileio.alloc.free(committed_stamp);
        if (!std.mem.eql(u8, committed_stamp, stamp_text)) self.fail("the editor's stamp is not the committed one: {s}", .{stamp_text});
        const now = s.doc().world();
        if (!nav3d.ready(now)) self.fail("no mesh is loaded after the bake", .{});
        if (nav3d.loadedStamp(now) != nav3d.sourceHash(now)) self.fail("the mesh counts as stale right after the bake", .{});
        const text_after = s.doc().sceneBytes() catch return self.fail("no scene text", .{});
        defer e.fileio.alloc.free(text_after);
        if (!std.mem.eql(u8, text_before, text_after)) self.fail("the bake changed the scene", .{});
        if (s.doc().dirty) self.fail("the bake marked the scene as edited", .{});
    }

    fn compare(self: *Check, comptime a_name: []const u8, comptime b_name: []const u8) ?[2]usize {
        var ab: [600]u8 = undefined;
        var bb: [600]u8 = undefined;
        const a = e.gfx.readImageFile(std.mem.printSentinel(&ab, "{s}/" ++ a_name, .{self.dir}, 0) catch return null) orelse return null;
        defer a.deinit();
        const b = e.gfx.readImageFile(std.mem.printSentinel(&bb, "{s}/" ++ b_name, .{self.dir}, 0) catch return null) orelse return null;
        defer b.deinit();
        const rect = self.rect orelse return null;
        if (a.w != b.w or a.h != b.h) return null;
        const x0: usize = @intFromFloat(@max(rect[0], 0));
        const y0: usize = @intFromFloat(@max(rect[1], 0));
        const x1: usize = @min(@as(usize, @intFromFloat(rect[0] + rect[2])), a.w);
        const y1: usize = @min(@as(usize, @intFromFloat(rect[1] + rect[3])), a.h);
        var changed: usize = 0;
        var blue: usize = 0;
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                const o = (y * a.w + x) * 4;
                var d: u8 = 0;
                for (0..3) |k| d = @max(d, @as(u8, @intCast(@abs(@as(i16, a.px[o + k]) - @as(i16, b.px[o + k])))));
                if (d <= 8) continue;
                changed += 1;
                if (b.px[o + 2] > 200 and b.px[o + 1] > 150 and b.px[o] < 120) blue += 1;
            }
        }
        return .{ changed, blue };
    }

    fn evaluate(self: *Check) u8 {
        const scene = compare(self, "editor_nav_mesh_off.png", "editor_nav_mesh.png") orelse {
            log.err("hero3d: editor nav check FAIL: cannot read the shots in {s} (a screenshot needs Metal, or a GL build)\n", .{self.dir});
            return 1;
        };
        const game = compare(self, "editor_nav_game_off.png", "editor_nav_game.png") orelse return 1;
        log.debug("hero3d: editor nav check: the mesh changed {d} pixels of the Scene view ({d} in its colour) and {d} of the Game view\n", .{ scene[0], scene[1], game[0] });
        if (scene[1] < 2000) self.fail("the Scene view shows only {d} pixels of the mesh", .{scene[1]});
        if (game[1] > 0 or game[0] * 20 > scene[0]) self.fail("the Game view changed with the navigation overlay ({d} pixels)", .{game[0]});
        if (self.ok) log.debug("hero3d: editor nav check ok\n", .{});
        return if (self.ok) 0 else 1;
    }
};

fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
    const self: *Check = @ptrCast(@alignCast(ctx.?));
    if (self.play_frame != null) return afterPlay(self, s, frame);
    switch (frame) {
        5 => s.showProjectSettings(.{ .on = true }),
        8 => s.focusWindow("Project Settings"),
        15 => {
            for (std.enums.values(Layer)) |a| {
                for (std.enums.values(Layer)) |b| {
                    var kb: [64]u8 = undefined;
                    const key = std.mem.print(&kb, "collide:{s}:{s}", .{ @tagName(a), @tagName(b) }) catch continue;
                    if (s.projectSettingsRect(key) == null) self.fail("Project Settings has no box for the layers {s} and {s}", .{ @tagName(a), @tagName(b) });
                }
            }
            s.showProjectSettings(.{ .on = false });
        },
        20 => {
            s.hideGraphPanel();
            s.focusWindow("Scene");
            s.showSceneOverlays(.{ .on = false });
        },
        60 => (self).bake(s),
        70 => {
            s.select(navigation_id);
            s.scrollInspectorTo("NavMesh3D");
            s.setCamera3(.{ .eye = e.math3d.Vec3.v(0, 30, 26), .yaw = 0, .pitch = -0.86, .dist = 38 });
        },
        100 => self.shot(s, "editor_nav_mesh_off.png"),
        105 => s.showNavigation(.{ .on = true }),
        135 => {
            self.rect = s.sceneViewRect();
            self.shot(s, "editor_nav_mesh.png");
        },
        140 => {
            s.select(wolf_id);
            s.scrollInspectorTo("NavAgent3D");
            s.setCamera3(.{ .eye = e.math3d.Vec3.v(-1.5, 9, 7.5), .yaw = 0, .pitch = -0.9, .dist = 11 });
        },
        170 => self.shot(s, "editor_nav_no_target.png"),
        172 => {
            const w = s.doc().world();
            if (s.doc().entity(wolf_id)) |wolf| {
                if (w.get(nav3d.NavAgent3D, wolf)) |agent| agent.goal = .{ .point = e.math3d.Vec3.v(2.5, 0, -6) };
            }
        },
        200 => self.shot(s, "editor_nav_path_edit.png"),
        205 => s.focusWindow("Game"),
        235 => self.shot(s, "editor_nav_game.png"),
        237 => s.showNavigation(.{ .on = false }),
        267 => self.shot(s, "editor_nav_game_off.png"),
        270 => {
            s.focusWindow("Scene");
            s.showNavigation(.{ .on = true });
            s.report("play", s.doc().play());
            self.play_frame = frame;
        },
        else => {},
    }
}

const path_wait_frames = 600;
const path_settle_frames = 15;

fn followsPath(s: *e.editor.Session) bool {
    const w = s.doc().world();
    const wolf = s.doc().entity(wolf_id) orelse return false;
    const agent = w.get(nav3d.NavAgent3D, wolf) orelse return false;
    return agent.path().len >= 2;
}

fn afterPlay(self: *Check, s: *e.editor.Session, frame: u32) void {
    const waited = frame - self.play_frame.?;
    if (self.path_frame) |found| {
        if (frame - found == path_settle_frames) self.shot(s, "editor_nav_path_play.png");
        if (frame - found == path_settle_frames + 5) s.doc().stop();
        if (frame - found == path_settle_frames + 15) s.quit((self).evaluate());
        return;
    }
    if (followsPath(s)) {
        self.path_frame = frame;
    } else if (waited > path_wait_frames) {
        self.fail("the wolf follows no path {d} frames after Play", .{path_wait_frames});
        self.shot(s, "editor_nav_path_play.png");
        s.doc().stop();
        s.quit(1);
    }
}
