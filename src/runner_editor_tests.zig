const app = @import("app.zig");
const camera2d = @import("camera2d/camera2d.zig");
const camera3d = if (profile.has3d) @import("camera3d.zig") else struct {};
const Console = @import("editor/console.zig").Console;
const doc_mod = @import("editor/doc.zig");
const fileio = @import("fileio.zig");
const math3d = @import("math3d.zig");
const profile = @import("profile.zig");
const runner_editor = @import("runner_editor.zig");
const scene = @import("scene/scene.zig");
const std = @import("std");
const test_scratch = @import("test_scratch.zig");
const transform = @import("transform.zig");

const gpa = std.testing.allocator;
const Doc = doc_mod.Doc;

const Game = struct {
    change_to: ?[]const u8 = null,
    load_beside: ?[]const u8 = null,
    unload_all: bool = false,
    change_on_load: ?[]const u8 = null,
    loads: u32 = 0,
    snap_on_load: bool = false,
    snap3_on_load: bool = false,

    pub fn sceneLoaded(g: *Game, ctx: *app.Ctx) void {
        g.loads += 1;
        if (g.snap_on_load) {
            camera2d.install(ctx.world, .{});
            camera2d.snap(ctx.world);
        }
        if (profile.has3d and g.snap3_on_load) {
            camera3d.install(ctx.world);
            camera3d.snap(ctx.world);
        }
        if (g.change_on_load) |p| _ = ctx.scenes.change(p, .{}) catch |err| std.debug.panic("change {s}: {s}", .{ p, @errorName(err) });
    }

    pub fn tick(g: *Game, ctx: *app.Ctx, _: f32) void {
        if (g.unload_all) ctx.scenes.unloadAll();
        g.unload_all = false;
        if (g.change_to) |p| _ = ctx.scenes.change(p, .{}) catch |err| std.debug.panic("change {s}: {s}", .{ p, @errorName(err) });
        if (g.load_beside) |p| _ = ctx.scenes.load(p, .{}) catch |err| std.debug.panic("load {s}: {s}", .{ p, @errorName(err) });
        g.change_to = null;
        g.load_beside = null;
    }
};

fn sceneText(comptime name: []const u8, comptime x: []const u8) [:0]const u8 {
    return ".{ .version = 1, .entities = .{ .{ .id = 1, .name = \"" ++ name ++ "\", .components = .{ .Transform2D = .{ .pos = .{ " ++ x ++ ", 0 } } } } } }";
}

const options: app.Options = .{
    .name = "editor-scenes-test",
    .files = &.{
        .{ .path = "project.zon", .bytes = ".{ .version = 1, .start_scene = \"scenes/one.scene\" }" },
        .{ .path = "scenes/one.scene", .bytes = sceneText("one", "1") },
        .{ .path = "scenes/two.scene", .bytes = sceneText("two", "2") },
        .{ .path = "scenes/hud.scene", .bytes = sceneText("hud", "3") },
        .{ .path = "scenes/follow.scene", .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "hero", .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } } } },
        \\    .{ .id = 2, .name = "cam", .components = .{ .Transform2D = .{ .pos = .{ 5, 6 } }, .Camera2D = .{}, .CameraFollow2D = .{ .target = 1 } } },
        \\} }
        },
        .{ .path = "scenes/orbit.scene", .bytes =
        \\.{ .version = 1, .entities = .{
        \\    .{ .id = 1, .name = "hero", .components = .{ .Transform3D = .{ .pos = .{ 2, 0, 1 } } } },
        \\    .{ .id = 2, .name = "cam", .components = .{ .Transform3D = .{ .pos = .{ 9, 8, 7 } }, .Camera3D = .{}, .ThirdPersonOrbit = .{ .target = 1, .distance = 5 } } },
        \\} }
        },
        .{ .path = "prefabs/rock.scene", .bytes = ".{ .version = 1, .components = .{ .Transform2D = .{ .pos = .{ 4, 0 } } } }" },
    },
    .assets = false,
    .audio = false,
};

const Rig = struct {
    h: app.Harness(Game),
    con: *Console,
    doc: Doc,
    scratch: test_scratch.Scratch,

    fn create(o: struct { gpa: std.mem.Allocator }) !*Rig {
        const s = try o.gpa.create(Rig);
        errdefer o.gpa.destroy(s);
        s.h = try app.Harness(Game).init(o.gpa, options);
        errdefer s.h.deinit();
        s.scratch = try test_scratch.Scratch.init();
        s.con = try gpa.create(Console);
        s.con.* = .{};
        const eo = runner_editor.options(@TypeOf(s.h.r.*), Game, s.h.r);
        s.doc = Doc.init(gpa, eo.host.?, .{ .scene_path = eo.scene_path, .source_dir = s.scratch.path(), .console = s.con });
        return s;
    }

    fn destroy(s: *Rig) void {
        s.doc.deinit();
        gpa.destroy(s.con);
        s.scratch.deinit();
        s.h.deinit();
        gpa.destroy(s);
    }

    fn expectPaths(s: *Rig, want: []const []const u8) !void {
        const sc = s.h.ctx.scenes;
        try std.testing.expectEqual(want.len, sc.count());
        for (want, 0..) |p, i| try std.testing.expectEqualStrings(p, sc.pathAt(i));
    }

    fn listed(s: *Rig, buf: []u8) ![]const u8 {
        var items: std.ArrayList(Doc.Item) = .empty;
        defer items.deinit(gpa);
        try s.doc.list(&items);
        var w: std.Io.Writer = .fixed(buf);
        for (items.items, 0..) |it, i| {
            if (i > 0) try w.writeByte(' ');
            try w.writeAll(if (s.h.ctx.world.get(scene.Name, it.e)) |n| n.str else "?");
        }
        return w.buffered();
    }

    fn xs(s: *Rig, out: []f32) []f32 {
        var n: usize = 0;
        var it = s.h.ctx.world.query(.{transform.Transform2D}).chunks();
        while (it.next()) |ch| {
            for (ch.slice(transform.Transform2D)) |t| {
                out[n] = t.pos.x;
                n += 1;
            }
        }
        std.mem.sort(f32, out[0..n], {}, std.sort.asc(f32));
        return out[0..n];
    }
};

test "editor: with a file loaded beside the runner's scene, the editor lists, edits and saves the active tab's file only" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    s.h.game.load_beside = "scenes/hud.scene";
    s.h.tick(1);
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("one", try s.listed(&buf));
    const hud = s.h.ctx.scenes.find("scenes/hud.scene").?.find(1).?;
    try std.testing.expectEqual(@as(?u32, null), s.doc.sidOf(hud));

    _ = try s.doc.createEntity(.{ .name = "added" });
    try s.doc.save();
    const saved = try s.scratch.read("scenes/one.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "\"one\"") != null);
    try std.testing.expect(std.mem.find(u8, saved, "\"added\"") != null);
    try std.testing.expect(std.mem.find(u8, saved, "\"hud\"") == null);
    try s.expectPaths(&.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expectEqualStrings("one added", try s.listed(&buf));
}

test "editor: a rebuild and a tab switch load every file ctx.scenes holds; an unlisted scene tab takes the edited file's place, and a prefab tab loads only its instance" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    s.h.game.load_beside = "scenes/hud.scene";
    s.h.tick(1);
    var buf: [256]u8 = undefined;
    var xb: [8]f32 = undefined;

    try s.doc.rebuild();
    try s.expectPaths(&.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expectEqualSlices(f32, &.{ 1, 3 }, s.xs(&xb));

    _ = try s.doc.openTab("scenes/two.scene");
    try s.expectPaths(&.{ "scenes/two.scene", "scenes/hud.scene" });
    try std.testing.expectEqualStrings("two", try s.listed(&buf));
    try std.testing.expectEqualSlices(f32, &.{ 2, 3 }, s.xs(&xb));

    _ = try s.doc.openTab("prefabs/rock.scene");
    try s.expectPaths(&.{"prefabs/rock.scene"});
    try std.testing.expectEqualSlices(f32, &.{4}, s.xs(&xb));

    try s.doc.switchTab(0);
    try s.expectPaths(&.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expectEqualStrings("one", try s.listed(&buf));
    try std.testing.expectEqualSlices(f32, &.{ 1, 3 }, s.xs(&xb));
}

test "editor: a scene change during Play shows the first file ctx.scenes holds, read-only, under the same tab; Stop brings back the files of Play" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    s.h.game.load_beside = "scenes/hud.scene";
    s.h.tick(1);
    var buf: [256]u8 = undefined;
    var xb: [8]f32 = undefined;

    try s.doc.play();
    s.h.game.change_to = "scenes/two.scene";
    s.h.tick(1);
    try s.expectPaths(&.{"scenes/two.scene"});
    try std.testing.expectEqualStrings("two", try s.listed(&buf));
    try std.testing.expect(!s.doc.editable());
    try std.testing.expectEqualStrings("scenes/one.scene", s.doc.activePath());

    s.h.ctx.reloadScene();
    s.h.tick(1);
    try s.expectPaths(&.{"scenes/two.scene"});

    s.doc.stop();
    try s.expectPaths(&.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expectEqualStrings("one", try s.listed(&buf));
    try std.testing.expectEqualSlices(f32, &.{ 1, 3 }, s.xs(&xb));
    try std.testing.expect(s.doc.editable());
}

test "editor: a rebuild after the game changed away from the tab's file puts the tab's file in place of the first file held, and loads it alone when none is" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    var buf: [256]u8 = undefined;
    var xb: [8]f32 = undefined;
    const one = options.files[0].bytes;

    s.h.game.change_to = "scenes/two.scene";
    s.h.game.load_beside = "scenes/hud.scene";
    s.h.tick(1);
    try s.expectPaths(&.{ "scenes/two.scene", "scenes/hud.scene" });
    s.doc.reloadTimed(.{ .bytes = one });
    try s.expectPaths(&.{ "scenes/one.scene", "scenes/hud.scene" });
    try std.testing.expectEqualStrings("one", try s.listed(&buf));
    try std.testing.expectEqualSlices(f32, &.{ 1, 3 }, s.xs(&xb));

    s.h.game.unload_all = true;
    s.h.tick(1);
    try s.expectPaths(&.{});
    s.doc.reloadTimed(.{ .bytes = one });
    try s.expectPaths(&.{"scenes/one.scene"});
    try std.testing.expectEqualSlices(f32, &.{1}, s.xs(&xb));
}

test "editor: a sceneLoaded that changes away from the tab's file in edit mode leaves the tab's file to edit and save; Play keeps the change and Stop brings the tab's file back" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    var buf: [256]u8 = undefined;
    s.h.game.change_on_load = "scenes/two.scene";
    s.doc.select(1);

    try s.doc.rebuild();
    try s.expectPaths(&.{"scenes/one.scene"});
    try std.testing.expectEqualStrings("one", try s.listed(&buf));
    try std.testing.expectEqualStrings("one", s.h.ctx.world.get(scene.Name, s.doc.primaryEntity().?).?.str);
    _ = try s.doc.createEntity(.{ .name = "added" });
    try s.doc.save();
    const saved = try s.scratch.read("scenes/one.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "\"one\"") != null);
    try std.testing.expect(std.mem.find(u8, saved, "\"added\"") != null);
    try std.testing.expect(std.mem.find(u8, saved, "\"two\"") == null);
    try std.testing.expectError(error.TestUnexpectedResult, s.scratch.read("scenes/two.scene"));

    try s.doc.play();
    try s.expectPaths(&.{"scenes/two.scene"});
    try std.testing.expectEqualStrings("two", try s.listed(&buf));
    s.doc.stop();
    try s.expectPaths(&.{"scenes/one.scene"});
    try std.testing.expectEqualStrings("one added", try s.listed(&buf));
}

test "editor: in Play a tick that changes ctx.scenes is followed by one sceneLoaded, as in a run; Stop's rebuild runs it once more" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    try s.doc.play();
    const at_play = s.h.game.loads;
    s.h.tick(2);
    try std.testing.expectEqual(at_play, s.h.game.loads);
    s.h.game.change_to = "scenes/two.scene";
    s.h.tick(1);
    try std.testing.expectEqual(at_play + 1, s.h.game.loads);
    s.h.tick(2);
    try std.testing.expectEqual(at_play + 1, s.h.game.loads);
    s.doc.stop();
    try std.testing.expectEqual(at_play + 2, s.h.game.loads);
    try s.expectPaths(&.{"scenes/one.scene"});
}

test "editor: a game that snaps its cameras in sceneLoaded leaves a following camera's Transform2D as the scene holds it in an edit rebuild and in the saved file, and the rebuild that starts Play places the camera where rigPose said" {
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    s.h.game.snap_on_load = true;
    _ = try s.doc.openTab("scenes/follow.scene");
    const held = transform.Transform2D{ .pos = .{ .x = 5, .y = 6 } };
    try std.testing.expectEqual(held.pos, s.h.ctx.world.get(transform.Transform2D, s.doc.entity(2).?).?.pos);
    const placed = camera2d.rigPose(s.h.ctx.world, s.doc.entity(2).?).?;
    try std.testing.expect(placed.dist(held.pos) > 50);

    try s.doc.rebuild();
    try std.testing.expectEqual(held.pos, s.h.ctx.world.get(transform.Transform2D, s.doc.entity(2).?).?.pos);
    _ = try s.doc.createEntity(.{ .name = "added" });
    try s.doc.save();
    const saved = try s.scratch.read("scenes/follow.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".pos = .{ 5, 6 }") != null);

    try s.doc.play();
    try std.testing.expectEqual(placed, s.h.ctx.world.get(transform.Transform2D, s.doc.entity(2).?).?.pos);
    s.doc.stop();
    try std.testing.expectEqual(held.pos, s.h.ctx.world.get(transform.Transform2D, s.doc.entity(2).?).?.pos);
}

test "editor: a game that snaps its cameras in sceneLoaded leaves an orbit camera's Transform3D as the scene holds it in an edit rebuild and in the saved file, and the rebuild that starts Play places the camera where rigPose said" {
    if (comptime !profile.has3d) return error.SkipZigTest;
    const s = try Rig.create(.{ .gpa = gpa });
    defer s.destroy();
    s.h.game.snap3_on_load = true;
    _ = try s.doc.openTab("scenes/orbit.scene");
    const held = math3d.Vec3{ .x = 9, .y = 8, .z = 7 };
    const w = s.h.ctx.world;
    try std.testing.expectEqual(held, w.get(transform.Transform3D, s.doc.entity(2).?).?.pos);
    const placed = camera3d.rigPose(w, s.doc.entity(2).?).?;
    try std.testing.expect(placed.pos.sub(held).length() > 5);
    try std.testing.expectApproxEqAbs(placed.pos.x, camera3d.current(w).pos.x, 1e-5);

    try s.doc.rebuild();
    try std.testing.expectEqual(held, s.h.ctx.world.get(transform.Transform3D, s.doc.entity(2).?).?.pos);
    _ = try s.doc.createEntity(.{ .name = "added" });
    try s.doc.save();
    const saved = try s.scratch.read("scenes/orbit.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".pos = .{ 9, 8, 7 }") != null);

    try s.doc.play();
    const played = s.h.ctx.world.get(transform.Transform3D, s.doc.entity(2).?).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0), played.pos.sub(placed.pos).length(), 1e-4);
    s.doc.stop();
    try std.testing.expectEqual(held, s.h.ctx.world.get(transform.Transform3D, s.doc.entity(2).?).?.pos);
}
