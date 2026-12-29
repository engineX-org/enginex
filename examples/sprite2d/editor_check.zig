//! Editor check of the context preview over animated sprites (`sprite2d-check --editor`, needs a window and a
//! GPU). It opens `prefabs/walker.scene` in a tab of `scenes/placed.scene`, which places that prefab among
//! animated sprites, and takes a picture of the Scene view with the context and one without. The context
//! must come up without being asked for, and must change the picture inside the one frame each animated
//! sprite shows and nowhere else. The pictures go to `zig-out/sprite2d_editor`.
const e = @import("enginex");
const std = @import("std");
const log = e.log;

const prefab = "prefabs/walker.scene";
const prefab_root = 1;
const frame_texels = 16;
const animated_sprites = 4;
const zoom = 0.5;

pub const Check = struct {
    dir: []const u8 = "zig-out/sprite2d_editor",
    ok: bool = true,
    view: ?[4]f32 = null,
    frames: [animated_sprites][4]f32 = undefined,
    frame_count: usize = 0,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("sprite2d: editor context check FAIL: " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn file(self: *Check, buf: []u8, comptime name: []const u8) [:0]const u8 {
        return std.mem.printSentinel(buf, "{s}/" ++ name, .{self.dir}, 0) catch @panic("print buffer too small");
    }

    fn shot(self: *Check, s: *e.editor.Session, comptime name: []const u8) void {
        var buf: [700]u8 = undefined;
        const path = self.file(&buf, name);
        e.fileio.makeParentDirs(path);
        s.screenshot(path);
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        switch (frame) {
            20 => {
                s.hideGraphPanel();
                s.focusWindow("Scene");
                s.showSceneOverlays(.{ .on = false });
                s.freezePreview(.{ .frozen = true });
                s.openTab(prefab);
            },
            40 => {
                s.doc().select(null);
                s.centerOn(prefab_root, zoom);
            },
            60 => {
                self.findFrames(s);
                self.view = s.sceneViewRect();
                self.shot(s, "editor_context_on.png");
            },
            70 => s.setContext(.{ .on = false }),
            90 => self.shot(s, "editor_context_off.png"),
            100 => s.quit(self.finish()),
            else => {},
        }
    }

    fn findFrames(self: *Check, s: *e.editor.Session) void {
        if (!std.mem.eql(u8, s.doc().activePath(), prefab)) return self.fail("the tab of {s} did not open", .{prefab});
        const cx = s.doc().context orelse return self.fail("the tab of a prefab placed in the open scene opened without its context", .{});
        const map = cx.map2 orelse return self.fail("the context does not say where the prefab sits in it", .{});
        const into_tab = e.gfx.Xform.make(map.pos, map.rot, map.scale);
        var q = cx.world.query(.{ e.transform.GlobalTransform2D, e.anim.SpriteAnimator2D }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(e.transform.GlobalTransform2D)) |t| {
                if (self.frame_count == self.frames.len) return self.fail("the context holds more than {d} animated sprites", .{animated_sprites});
                const half = t.scale.scale(frame_texels / 2);
                const lo = s.sceneViewPoint(into_tab.apply(t.pos.sub(half))) orelse return self.fail("the Scene view is not shown", .{});
                const hi = s.sceneViewPoint(into_tab.apply(t.pos.add(half))) orelse return;
                self.frames[self.frame_count] = .{ lo[0] - 1, lo[1] - 1, hi[0] - lo[0] + 2, hi[1] - lo[1] + 2 };
                self.frame_count += 1;
            }
        }
        if (self.frame_count != animated_sprites) self.fail("the context holds {d} animated sprites, want {d}", .{ self.frame_count, animated_sprites });
    }

    fn finish(self: *Check) u8 {
        if (!self.ok) return 1;
        const view = self.view orelse {
            self.fail("the Scene view was not shown", .{});
            return 1;
        };
        var ab: [700]u8 = undefined;
        var bb: [700]u8 = undefined;
        const on = e.gfx.readImageFile(self.file(&ab, "editor_context_on.png")) orelse {
            self.fail("editor_context_on.png was not written", .{});
            return 1;
        };
        defer on.deinit();
        const off = e.gfx.readImageFile(self.file(&bb, "editor_context_off.png")) orelse {
            self.fail("editor_context_off.png was not written", .{});
            return 1;
        };
        defer off.deinit();
        const changed = on.differingIn(off, view) orelse {
            self.fail("the two pictures differ in size", .{});
            return 1;
        };
        var inside: usize = 0;
        for (self.frames[0..self.frame_count], 0..) |r, i| {
            if (r[0] < view[0] or r[1] < view[1] or r[0] + r[2] > view[0] + view[2] or r[1] + r[3] > view[1] + view[3]) self.fail("the frame of animated sprite {d} is not inside the Scene view", .{i});
            const n = on.differingIn(off, r).?;
            const want: usize = @intFromFloat(r[2] * r[3] / 2);
            if (n < want) self.fail("the context changes {d} pixels in the frame of animated sprite {d}, want at least {d}", .{ n, i, want });
            inside += n;
        }
        if (changed != inside) self.fail("the context changes {d} pixels of the Scene view outside the frames its animated sprites show, want none", .{changed -| inside});
        if (!self.ok) return 1;
        log.debug("sprite2d: editor context check: the context changes {d} pixels, all in the {d} frames\n", .{ changed, self.frame_count });
        return 0;
    }
};
