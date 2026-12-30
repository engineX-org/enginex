//! Editor check of soft 2D shadows (`--editor --editor-shadow-check`, needs a window and a GPU). Chapter I
//! is lit by soft lights that cast shadows. The Scene view and the Game view are laid out side by side, so
//! every frame draws both, and the Game view shows a window taller than wide, which has the lit ground below
//! the title in view. Each view is then drawn alone with the previews of edit mode standing still: a
//! view shows the same pixels in both cases. A last picture has the shadows switched off, and each view
//! must change with it, so the equal pictures are pictures of shadows. At the end every entity with a
//! transform has its world transform, and the scene the editor would save holds none of that: after a
//! move it names no derived transform, and after Undo it is the scene file again. It writes its pictures
//! to `zig-out/courier_editor`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const PointLight2D = e.lights2d.PointLight2D;

const dir = "zig-out/courier_editor/";
const both_png = dir ++ "both.png";
const scene_png = dir ++ "scene_alone.png";
const game_png = dir ++ "game_alone.png";
const unshadowed_png = dir ++ "both_unshadowed.png";

const moved_lamp_id = 42;
/// Pixels of a view the shadows change, at least, per square point of the editor's window.
const min_shadow_pixels_per_point2 = 500;
const tall_window: e.math.Size = .{ .w = 5, .h = 6 };

const Shot = struct {
    rows: u32 = 0,
    segments: u32 = 0,
    scene: ?[4]f32 = null,
    game: ?[4]f32 = null,
};

pub const Check = struct {
    ok: bool = true,
    both: Shot = .{},
    scene_alone: Shot = .{},
    game_alone: Shot = .{},
    unshadowed: Shot = .{},
    casters: [64]e.ecs.Entity = undefined,
    n_casters: usize = 0,
    min_shadow_pixels: usize = 0,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("courier: editor shadow check FAIL: " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn take(s: *e.editor.Session, comptime path: [:0]const u8) Shot {
        e.fileio.makeParentDirs(path);
        s.screenshot(path);
        return .{ .rows = s.ed.gx.lights2d.stats.rows, .segments = s.ed.gx.lights2d.stats.segments, .scene = s.sceneViewRect(), .game = s.gameViewRect() };
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        switch (frame) {
            20 => {
                const k = s.ed.dpi();
                self.min_shadow_pixels = @intFromFloat(min_shadow_pixels_per_point2 * k * k);
                s.hideGraphPanel();
                s.splitViews();
                s.setGameSize(.{ .aspect = tall_window });
                s.freezePreview(.{ .frozen = true });
                s.showSceneOverlays(.{ .on = false });
                s.doc().select(null);
            },
            60 => self.both = take(s, both_png),
            65 => s.hideView(.{ .view = .game, .hidden = true }),
            90 => self.scene_alone = take(s, scene_png),
            95 => {
                s.hideView(.{ .view = .game, .hidden = false });
                s.hideView(.{ .view = .scene, .hidden = true });
            },
            120 => self.game_alone = take(s, game_png),
            125 => {
                s.hideView(.{ .view = .scene, .hidden = false });
                self.shadowsOff(s);
            },
            150 => self.unshadowed = take(s, unshadowed_png),
            155 => self.shadowsOn(s),
            160 => self.savesNoDerivedState(s),
            170 => s.quit(self.evaluate()),
            else => {},
        }
    }

    fn shadowsOff(self: *Check, s: *e.editor.Session) void {
        var it = s.doc().world().query(.{*PointLight2D}).chunks();
        while (it.next()) |ch| {
            for (ch.entities(), ch.slice(PointLight2D)) |ent, *l| {
                if (!l.cast_shadows or self.n_casters == self.casters.len) continue;
                l.cast_shadows = false;
                self.casters[self.n_casters] = ent;
                self.n_casters += 1;
            }
        }
    }

    fn shadowsOn(self: *Check, s: *e.editor.Session) void {
        for (self.casters[0..self.n_casters]) |ent| {
            if (s.doc().world().get(PointLight2D, ent)) |l| l.cast_shadows = true;
        }
    }

    fn savesNoDerivedState(self: *Check, s: *e.editor.Session) void {
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        const T = e.transform.Transform2D;
        // zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
        const G = e.transform.GlobalTransform2D;
        const d = s.doc();
        const without = d.world().query(.{ T, e.ecs.Without(G) }).count();
        if (without != 0) self.fail("{d} entities with a Transform2D have no world transform while the scene is edited", .{without});
        var pb: [1024]u8 = undefined;
        const path = d.sourcePath(&pb, s.ed.opts.scene_path) catch return self.fail("the scene path is too long", .{});
        const file = e.fileio.readFile(path) orelse return self.fail("cannot read {s}", .{path});
        defer e.fileio.alloc.free(file);
        const pos = d.getField(e.math.Vec2, moved_lamp_id, "Transform2D", "pos") catch return self.fail("entity {d} has no Transform2D", .{moved_lamp_id});
        d.setPos(.{ .sid = moved_lamp_id, .pos = .{ .x = pos.x + 48, .y = pos.y } }) catch return self.fail("cannot move entity {d}", .{moved_lamp_id});
        d.closeEdit() catch return self.fail("cannot end the move", .{});
        const edited = d.sceneBytes() catch return self.fail("no scene text after the move", .{});
        defer e.fileio.alloc.free(edited);
        if (std.mem.eql(u8, edited, file)) self.fail("the move did not change the scene text", .{});
        for ([_][]const u8{ "GlobalTransform2D", "PrevTransform2D" }) |name| {
            if (std.mem.find(u8, edited, name) != null) self.fail("the scene text after a move holds {s}", .{name});
        }
        d.undo() catch return self.fail("cannot undo the move", .{});
        const back = d.sceneBytes() catch return self.fail("no scene text after Undo", .{});
        defer e.fileio.alloc.free(back);
        if (!std.mem.eql(u8, back, file)) self.fail("the scene text after the move and Undo differs from {s} ({d} bytes, want {d})", .{ path, back.len, file.len });
    }

    fn sameRect(a: ?[4]f32, b: ?[4]f32) bool {
        return a != null and b != null and std.mem.eql(f32, &a.?, &b.?);
    }

    fn differing(self: *Check, rect: [4]f32, comptime a_png: [:0]const u8, comptime b_png: [:0]const u8) ?usize {
        const a = e.gfx.readImageFile(a_png) orelse {
            self.fail("cannot read {s} (a screenshot needs Metal, or a GL build)", .{a_png});
            return null;
        };
        defer a.deinit();
        const b = e.gfx.readImageFile(b_png) orelse {
            self.fail("cannot read {s}", .{b_png});
            return null;
        };
        defer b.deinit();
        return a.differingIn(b, rect) orelse {
            self.fail("{s} and {s} differ in size", .{ a_png, b_png });
            return null;
        };
    }

    fn compare(self: *Check, comptime what: []const u8, rect: [4]f32, comptime alone_png: [:0]const u8) void {
        const alone = self.differing(rect, both_png, alone_png) orelse return;
        const shadows = self.differing(rect, both_png, unshadowed_png) orelse return;
        log.debug("courier: editor shadow check: the " ++ what ++ " view: {d} pixels differ between drawn beside the other view and drawn alone, the shadows change {d} pixels\n", .{ alone, shadows });
        if (shadows < self.min_shadow_pixels) self.fail("the shadows change only {d} pixels of the " ++ what ++ " view, want at least {d}", .{ shadows, self.min_shadow_pixels });
        if (alone != 0) self.fail("the " ++ what ++ " view drawn beside the other view differs from the same view drawn alone in {d} pixels", .{alone});
    }

    fn evaluate(self: *Check) u8 {
        const both = self.both;
        if (both.scene == null or both.game == null) self.fail("the Scene view and the Game view are not both visible", .{});
        for ([_]Shot{ self.scene_alone, self.game_alone, self.unshadowed }) |shot| {
            if (!sameRect(both.scene, shot.scene) or !sameRect(both.game, shot.game)) self.fail("a view moved between the pictures", .{});
        }
        log.debug("courier: editor shadow check: shadow map rows: {d} with both views, {d} for the Scene view alone, {d} for the Game view alone, {d} with the shadows of {d} lights off; occluder segments in them: {d}, {d}, {d}\n", .{ both.rows, self.scene_alone.rows, self.game_alone.rows, self.unshadowed.rows, self.n_casters, both.segments, self.scene_alone.segments, self.game_alone.segments });
        if (self.scene_alone.rows == 0) self.fail("no light casts a shadow in the Scene view", .{});
        if (self.game_alone.rows == 0) self.fail("no light casts a shadow in the Game view", .{});
        if (both.rows < @max(self.scene_alone.rows, self.game_alone.rows)) self.fail("both views together have fewer shadow map rows than one alone", .{});
        if (self.unshadowed.rows != 0) self.fail("{d} shadow map rows are left with the shadows off", .{self.unshadowed.rows});
        if (self.ok) {
            self.compare("Scene", both.scene.?, scene_png);
            self.compare("Game", both.game.?, game_png);
        }
        if (self.ok) log.debug("courier: editor shadow check ok\n", .{});
        return if (self.ok) 0 else 1;
    }
};
