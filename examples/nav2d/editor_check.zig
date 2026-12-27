//! Editor check of 2D navigation (`--editor --editor-nav-check`, needs a window and a GPU). It writes to
//! `zig-out/nav2d_editor`, or to the folder `--editor-nav-shots=<dir>` names, and writes no file git tracks.
const e = @import("enginex");
const std = @import("std");
const log = e.log;
const level = @import("level.zig");

const ecs = e.ecs;
const scene = e.scene;
const nav2d = e.nav2d;
const alloc = e.fileio.alloc;

const asset = level.mesh_asset;
const navigation_id = 60;
const agent_id = 51;
const wall_id = 13;
const middle_id = 29;
const up_to_date = "up to date with the level";
const stale = "stale: the static colliders or these settings changed since the bake";

const path_wait_frames = 600;
const path_settle_frames = 15;

const Counts = struct { changed: usize = 0, mesh: usize = 0, path: usize = 0 };

pub const Check = struct {
    dir: []const u8 = "zig-out/nav2d_editor",
    source: *const scene.Source = undefined,
    ok: bool = true,
    scene_rect: ?[4]f32 = null,
    game_rect: ?[4]f32 = null,
    first_bake: ?[]u8 = null,
    saved_target: ecs.Entity = ecs.Entity.null_entity,
    play_frame: ?u32 = null,
    path_frame: ?u32 = null,

    pub fn hook(self: *Check) e.editor.ScriptHook {
        return .{ .ctx = self, .step = step };
    }

    fn fail(self: *Check, comptime fmt: []const u8, args: anytype) void {
        log.err("nav2d: editor nav check FAIL: " ++ fmt ++ "\n", args);
        self.ok = false;
    }

    fn file(self: *Check, buf: []u8, comptime name: []const u8) [:0]const u8 {
        return std.mem.printSentinel(buf, "{s}/" ++ name, .{self.dir}, 0) catch @panic("print buffer too small");
    }

    fn shot(self: *Check, s: *e.editor.Session, comptime name: []const u8) void {
        var buf: [700]u8 = undefined;
        s.screenshot(self.file(&buf, name));
    }

    fn step(ctx: ?*anyopaque, s: *e.editor.Session, frame: u32) void {
        const self: *Check = @ptrCast(@alignCast(ctx.?));
        if (self.play_frame != null) return self.afterPlay(s, frame);
        switch (frame) {
            20 => {
                s.hideGraphPanel();
                s.focusWindow("Scene");
                s.showSceneOverlays(.{ .on = false });
                s.centerOn(middle_id, 0.7);
                self.sceneIsCanonical(s);
            },
            40 => {
                s.select(navigation_id);
                s.scrollInspectorTo("NavMesh2D");
            },
            60 => {
                self.expectInspectorNote(s, up_to_date);
                self.first_bake = self.bakeAndCompare(s);
                if (self.first_bake) |first| self.sameAsCommitted(s, first);
            },
            80 => {
                self.expectInspectorNote(s, up_to_date);
                self.shot(s, "editor_nav2d_baked.png");
            },
            90 => s.report("move", s.doc().setPos(.{ .sid = wall_id, .pos = .{ .x = 460, .y = 90 } })),
            110 => {
                const w = s.doc().world();
                if (nav2d.loadedStamp(w) == nav2d.sourceHash(w)) self.fail("the mesh counts as up to date after a wall moved", .{});
                self.expectInspectorNote(s, stale);
                self.shot(s, "editor_nav2d_stale.png");
            },
            115 => {
                const moved = self.bakeAndCompare(s) orelse return;
                defer alloc.free(moved);
                if (self.first_bake) |first| {
                    if (std.mem.eql(u8, first, moved)) self.fail("the bake after the wall moved wrote the bytes of the first bake", .{});
                }
            },
            135 => {
                self.expectInspectorNote(s, up_to_date);
                s.report("undo", s.doc().undo());
            },
            155 => {
                self.expectInspectorNote(s, stale);
                const back = self.bakeAndCompare(s) orelse return;
                defer alloc.free(back);
                if (self.first_bake) |first| {
                    if (!std.mem.eql(u8, first, back)) self.fail("the bake after Undo did not write the bytes of the first bake", .{});
                }
            },
            175 => {
                self.expectInspectorNote(s, up_to_date);
                s.doc().select(null);
            },
            195 => self.shot(s, "editor_nav2d_scene_off.png"),
            200 => s.showNavigation(.{ .on = true }),
            220 => {
                self.scene_rect = s.sceneViewRect();
                self.shot(s, "editor_nav2d_scene_mesh.png");
            },
            225 => {
                s.select(agent_id);
                if (self.agent(s)) |a| {
                    self.saved_target = a.target_entity;
                    a.target_entity = ecs.Entity.null_entity;
                }
            },
            245 => self.shot(s, "editor_nav2d_scene_no_path.png"),
            250 => if (self.agent(s)) |a| {
                a.target_entity = self.saved_target;
            },
            270 => self.shot(s, "editor_nav2d_scene_path.png"),
            275 => s.focusWindow("Game"),
            295 => {
                self.game_rect = s.gameViewRect();
                self.shot(s, "editor_nav2d_game.png");
            },
            300 => {
                s.showNavigation(.{ .on = false });
                s.doc().select(null);
            },
            320 => self.shot(s, "editor_nav2d_game_off.png"),
            325 => {
                s.focusWindow("Scene");
                s.showNavigation(.{ .on = true });
                s.select(agent_id);
                s.report("play", s.doc().play());
                self.play_frame = frame;
            },
            else => {},
        }
    }

    fn afterPlay(self: *Check, s: *e.editor.Session, frame: u32) void {
        if (self.path_frame) |found| {
            if (frame - found == path_settle_frames) self.shot(s, "editor_nav2d_scene_play.png");
            if (frame - found == path_settle_frames + 5) s.doc().stop();
            if (frame - found == path_settle_frames + 15) s.quit(self.evaluate());
            return;
        }
        const a = self.agent(s);
        if (a != null and a.?.path().len >= 2) {
            self.path_frame = frame;
            if (nav2d.loadedStamp(s.doc().world()) != nav2d.sourceHash(s.doc().world())) self.fail("the mesh Play loaded from the baked file does not carry the stamp of the level", .{});
        } else if (frame - self.play_frame.? > path_wait_frames) {
            self.fail("the agent follows no path {d} frames after Play", .{path_wait_frames});
            self.shot(s, "editor_nav2d_scene_play.png");
            s.doc().stop();
            s.quit(1);
        }
    }

    fn agent(_: *Check, s: *e.editor.Session) ?*nav2d.NavAgent2D {
        const ent = s.doc().entity(agent_id) orelse return null;
        return s.doc().world().get(nav2d.NavAgent2D, ent);
    }

    fn sceneIsCanonical(self: *Check, s: *e.editor.Session) void {
        const text = s.doc().sceneBytes() catch return self.fail("no scene text", .{});
        defer alloc.free(text);
        const committed = self.source.read(alloc, level.scene_path) orelse return self.fail("cannot read {s}", .{level.scene_path});
        defer alloc.free(committed);
        if (std.mem.eql(u8, text, committed)) return;
        var buf: [700]u8 = undefined;
        const out = self.file(&buf, "nav2d.scene.saved");
        e.fileio.makeParentDirs(out);
        _ = e.fileio.writeFile(out, text);
        self.fail("the editor does not save {s} as it is committed; what it saves is in {s}", .{ level.scene_path, out });
    }

    fn expectInspectorNote(self: *Check, s: *e.editor.Session, comptime want: []const u8) void {
        const w = s.doc().world();
        const ent = s.doc().entity(navigation_id) orelse return self.fail("the scene has no navigation entity", .{});
        const comp = w.get(nav2d.NavMesh2D, ent) orelse return self.fail("the navigation entity has no NavMesh2D", .{});
        var notes: scene.Notes = .{};
        comp.sceneNotes(w, ent, &notes);
        for (notes.all()) |*row| {
            if (std.mem.find(u8, row.message(), want) != null) return;
        }
        self.fail("the Inspector does not say \"{s}\" under NavMesh2D; it says:", .{want});
        for (notes.all()) |*row| log.debug("    {s}\n", .{row.message()});
    }

    fn sameAsCommitted(self: *Check, s: *e.editor.Session, baked: []const u8) void {
        const files = &(e.Assets.of(s.doc().world()) orelse return self.fail("the editor's world names no run", .{})).files;
        const committed = files.read(asset) orelse return self.fail("{s} is missing", .{asset});
        defer alloc.free(committed);
        if (!std.mem.eql(u8, committed, baked)) self.fail("the editor baked {d} bytes that are not the committed {d} bytes of {s}", .{ baked.len, committed.len, asset });
        var sb: [700]u8 = undefined;
        const out_stamp = e.fileio.readFile(self.file(&sb, "nav_bake/" ++ asset ++ nav2d.stamp_ext)) orelse return self.fail("the bake left no stamp", .{});
        defer alloc.free(out_stamp);
        const committed_stamp = files.read(asset ++ nav2d.stamp_ext) orelse return self.fail("{s}{s} is missing", .{ asset, nav2d.stamp_ext });
        defer alloc.free(committed_stamp);
        if (!std.mem.eql(u8, committed_stamp, out_stamp)) self.fail("the editor's stamp is not the committed one: {s}", .{out_stamp});
    }

    fn freshBake(self: *Check, s: *e.editor.Session, text: [:0]const u8) ?[]u8 {
        const fresh = level.Fresh.create(.{ .gpa = e.fileio.alloc, .source = self.source.*, .text = text, .assets = e.Assets.of(s.doc().world()) }) catch return null;
        defer fresh.destroy();
        var mesh = nav2d.bakeLevel(&fresh.world, alloc) catch |err| {
            self.fail("a fresh bake of the scene fails with {s}", .{@errorName(err)});
            return null;
        };
        defer mesh.deinit();
        return mesh.save(alloc) catch null;
    }

    fn bakeAndCompare(self: *Check, s: *e.editor.Session) ?[]u8 {
        const text_before = s.doc().sceneBytes() catch return null;
        defer alloc.free(text_before);
        const dirty_before = s.doc().dirty;
        const text_z = alloc.dupeSentinel(u8, text_before, 0) catch return null;
        defer alloc.free(text_z);
        const want = self.freshBake(s, text_z) orelse {
            self.fail("no fresh bake of the scene", .{});
            return null;
        };
        defer alloc.free(want);

        var db: [700]u8 = undefined;
        var pb: [700]u8 = undefined;
        var sb: [700]u8 = undefined;
        const out_file = self.file(&pb, "nav_bake/" ++ asset);
        const out_stamp = self.file(&sb, "nav_bake/" ++ asset ++ nav2d.stamp_ext);
        const io = std.Io.Threaded.global_single_threaded.io();
        std.Io.Dir.cwd().deleteFile(io, out_file) catch |err| if (err != error.FileNotFound) @panic(@errorName(err));
        std.Io.Dir.cwd().deleteFile(io, out_stamp) catch |err| if (err != error.FileNotFound) @panic(@errorName(err));
        s.bakeNavigation(self.file(&db, "nav_bake"));

        const written = e.fileio.readFile(out_file) orelse {
            self.fail("the bake left no {s}", .{out_file});
            return null;
        };
        if (!std.mem.eql(u8, want, written)) self.fail("the editor baked {d} bytes that are not the {d} bytes of a fresh bake of the scene", .{ written.len, want.len });
        const now = s.doc().world();
        const level_hash = nav2d.sourceHash(now) orelse 0;
        var lb: [64]u8 = undefined;
        const want_stamp = std.mem.print(&lb, "navmesh source {x:0>16}\n", .{level_hash}) catch @panic("print buffer too small");
        if (e.fileio.readFile(out_stamp)) |stamp_text| {
            defer alloc.free(stamp_text);
            if (!std.mem.eql(u8, want_stamp, stamp_text)) self.fail("the stamp file holds \"{s}\", the level hashes to {x}", .{ stamp_text, level_hash });
        } else self.fail("the bake left no {s}", .{out_stamp});
        if (!nav2d.ready(now)) self.fail("no mesh is loaded after the bake", .{});
        if (nav2d.loadedStamp(now) != nav2d.sourceHash(now)) self.fail("the mesh counts as stale right after the bake", .{});
        var loaded_mesh = nav2d.Mesh.load(alloc, written) catch {
            self.fail("the baked file does not load", .{});
            return written;
        };
        defer loaded_mesh.deinit();
        if (nav2d.loadedMesh(now)) |m| {
            if (m.hash() != loaded_mesh.hash()) self.fail("the mesh in the editor is not the one in the baked file", .{});
        }
        const text_after = s.doc().sceneBytes() catch return written;
        defer alloc.free(text_after);
        if (!std.mem.eql(u8, text_before, text_after)) self.fail("the bake changed the scene", .{});
        if (s.doc().dirty != dirty_before) self.fail("the bake changed whether the scene counts as edited", .{});
        return written;
    }

    fn compare(self: *Check, rect: ?[4]f32, comptime a_name: []const u8, comptime b_name: []const u8) ?Counts {
        var ab: [700]u8 = undefined;
        var bb: [700]u8 = undefined;
        const a = e.gfx.readImageFile(self.file(&ab, a_name)) orelse return null;
        defer a.deinit();
        const b = e.gfx.readImageFile(self.file(&bb, b_name)) orelse return null;
        defer b.deinit();
        const r = rect orelse return null;
        if (a.w != b.w or a.h != b.h) return null;
        const x0: usize = @intFromFloat(@max(r[0], 0));
        const y0: usize = @intFromFloat(@max(r[1], 0));
        const x1: usize = @min(@as(usize, @intFromFloat(r[0] + r[2])), a.w);
        const y1: usize = @min(@as(usize, @intFromFloat(r[1] + r[3])), a.h);
        var n: Counts = .{};
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) {
                const o = (y * a.w + x) * 4;
                var d: u8 = 0;
                for (0..3) |k| d = @max(d, @as(u8, @intCast(@abs(@as(i16, a.px[o + k]) - @as(i16, b.px[o + k])))));
                if (d <= 8) continue;
                n.changed += 1;
                const px = b.px[o..][0..3];
                if (px[2] > 180 and px[1] > 120 and px[0] < 130) n.mesh += 1;
                if (px[0] > 180 and px[1] > 150 and px[2] < 130) n.path += 1;
            }
        }
        return n;
    }

    fn evaluate(self: *Check) u8 {
        if (self.first_bake) |b| alloc.free(b);
        const unreadable = "nav2d: editor nav check FAIL: cannot read the shots in {s} (a screenshot needs Metal, or a GL build)\n";
        const mesh = self.compare(self.scene_rect, "editor_nav2d_scene_off.png", "editor_nav2d_scene_mesh.png") orelse {
            log.err(unreadable, .{self.dir});
            return 1;
        };
        const path = self.compare(self.scene_rect, "editor_nav2d_scene_no_path.png", "editor_nav2d_scene_path.png") orelse {
            log.err(unreadable, .{self.dir});
            return 1;
        };
        const in_game = self.compare(self.game_rect, "editor_nav2d_game_off.png", "editor_nav2d_game.png") orelse {
            log.err(unreadable, .{self.dir});
            return 1;
        };
        log.debug("nav2d: editor nav check: the mesh changed {d} pixels of the Scene view ({d} in its colour), the path {d} ({d} in its colour), both changed {d} of the Game view\n", .{ mesh.changed, mesh.mesh, path.changed, path.path, in_game.changed });
        if (mesh.mesh < 20000) self.fail("the Scene view shows only {d} pixels of the mesh", .{mesh.mesh});
        if (path.path < 500) self.fail("the Scene view shows only {d} pixels of the selected agent's path", .{path.path});
        if (in_game.changed > 0) self.fail("the Game view changed with the navigation overlay ({d} pixels)", .{in_game.changed});
        if (self.ok) log.debug("nav2d: editor nav check ok\n", .{});
        return if (self.ok) 0 else 1;
    }
};
