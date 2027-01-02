const camera2d = @import("../camera2d/camera2d.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const tr = @import("../transform.zig");
const c = ig.c;
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const host_mod = @import("host.zig");

const alloc = std.testing.allocator;
const Vec2 = m.Vec2;
const Rect = m.Rect;

const scene_path = "scenes/rig.scene";

const player_id = 1;
const plain_id = 2;
const follow_id = 3;
const dead_id = 4;
const confined_id = 5;
const rig_id = 6;
const lamp_id = 7;

const rig_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "player", .components = .{ .Transform2D = .{ .pos = .{ 100, 50 } } } },
    \\        .{ .id = 2, .name = "plain", .components = .{ .Transform2D = .{ .pos = .{ 10, 20 } }, .Camera2D = .{ .zoom = 2 } } },
    \\        .{ .id = 3, .name = "follow", .components = .{ .Transform2D = .{ .pos = .{ -40, 30 } }, .Camera2D = .{}, .CameraFollow2D = .{ .target = 1, .offset = .{ 0, -120 } } } },
    \\        .{ .id = 4, .name = "dead", .components = .{ .Transform2D = .{ .pos = .{ 300, 40 } }, .Camera2D = .{}, .CameraDeadZone2D = .{ .half_size = .{ 120, 80 } } } },
    \\        .{ .id = 5, .name = "confined", .components = .{ .Transform2D = .{}, .Camera2D = .{}, .CameraConfiner2D = .{ .regions = .{ .{ .rect = .{ -200, -100, 500, 400 } } }, .limits = .{ -880, -700, 2960, 1100 } } } },
    \\        .{ .id = 6, .name = "rig", .components = .{ .Transform2D = .{ .pos = .{ 60, -20 } }, .Camera2D = .{}, .CameraFollow2D = .{ .target = 1, .offset = .{ 0, -120 } }, .CameraDeadZone2D = .{ .half_size = .{ 120, 80 } }, .CameraConfiner2D = .{ .regions = .{ .{ .rect = .{ 0, 0, 400, 300 }, .offset_scale = .{ 1, 0.5 } } }, .limits = .{ -880, -700, 2960, 1100 } } } },
    \\        .{ .id = 7, .name = "lamp", .components = .{ .Transform2D = .{ .pos = .{ 60, 200 } } } },
    \\    },
    \\}
    \\
;

const Game = struct {
    world: ecs.World,
    shapes: debug.Shapes = .{},
    link: ecs.RunLink = .{ .gpa = alloc },
    source: scene.EmbeddedSource = .{ .files = &.{} },
    files: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,

    fn load(g: *Game, text: []const u8) !void {
        g.link.debug = &g.shapes;
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        tr.install2D(&g.world);
        camera2d.install(&g.world, .{});
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, scene_path, z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
    }

    fn destroy(g: *Game) void {
        g.loaded.deinit();
        g.world.deinit();
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *Game) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game, bytes: []const u8) void {
        g.destroy();
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
};

const Harness = struct {
    gpa: std.mem.Allocator,
    game: *Game,
    gx: *gfx.Gfx,
    ed: *Editor,
    ctx: *c.ImGuiContext,
    loaded: *RunAssets,

    fn create(o: struct { gpa: std.mem.Allocator, text: []const u8 }) !*Harness {
        const h = try o.gpa.create(Harness);
        errdefer o.gpa.destroy(h);
        h.gpa = o.gpa;
        h.loaded = try RunAssets.create(.{ .gpa = alloc });
        h.game = try alloc.create(Game);
        h.game.source = .{ .files = &.{} };
        h.game.reg = scene.Registry.init(.{tr.Transform2D} ++ camera2d.components);
        h.game.shapes = .{};
        h.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        h.game.link = .{ .gpa = alloc, .gfx = h.gx, .assets = h.loaded };
        h.game.files = .{ .first = scene.Source.none, .second = h.game.source.source() };
        h.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &h.game.reg, .source = h.game.files.source() });
        try h.game.load(o.text);
        h.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(Game, h.game), .scene_path = scene_path, .source_dir = "" }, .gfx = h.gx, .assets = h.loaded });
        h.ed.dpi_override = 1;
        h.ed.doc = doc_mod.Doc.init(alloc, h.ed.opts.boundHost(), .{ .scene_path = scene_path, .source_dir = "", .new_entity_components = &.{"Transform2D"}, .console = &h.ed.console });
        h.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1000, 700);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        return h;
    }

    fn deinit(h: *Harness) void {
        c.igDestroyContext(h.ctx);
        h.ed.doc.deinit();
        h.ed.items.deinit(alloc);
        h.ed.tabs.cams.deinit(alloc);
        h.game.destroy();
        h.game.link.deinit();
        h.gx.destroy();
        h.game.shapes.deinit();
        h.game.prefabs.deinit();
        alloc.destroy(h.game);
        h.ed.destroy();
        h.loaded.destroy();
        h.gpa.destroy(h);
    }

    fn sceneView(h: *Harness) debug.Frame {
        const ed = h.ed;
        h.game.shapes.frameDone();
        c.igNewFrame();
        if (ed.doc.mode == .edit) {
            tr.propagate2D(ed.doc.world());
        }
        ed.closeIdleEdit();
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        ed.is3d = false;
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(1000, 700), 0);
        ed.viewport.sceneView(ed);
        c.igEndFrame();
        return h.game.shapes.collect();
    }

    fn drawn(h: *Harness, sid: ?u32) []const debug.Line {
        h.ed.doc.select(sid);
        const f = h.sceneView();
        std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d2, .scene_view = false }).len) catch @panic("a rig line reached the Game view");
        return f.of(.{ .dim = .d2, .scene_view = true });
    }
};

fn rgba(col: m.Color) [4]u8 {
    return .{ @intFromFloat(@round(col.r * 255)), @intFromFloat(@round(col.g * 255)), @intFromFloat(@round(col.b * 255)), 255 };
}

fn count(lines: []const debug.Line, col: m.Color) usize {
    var n: usize = 0;
    for (lines) |ln| {
        if (std.mem.eql(u8, &ln.color, &rgba(col))) n += 1;
    }
    return n;
}

fn has(lines: []const debug.Line, a: Vec2, b: Vec2, col: m.Color) bool {
    for (lines) |ln| {
        if (!std.mem.eql(u8, &ln.color, &rgba(col))) continue;
        const p = Vec2{ .x = ln.a[0], .y = ln.a[1] };
        const q = Vec2{ .x = ln.b[0], .y = ln.b[1] };
        if ((p.dist(a) < 1e-3 and q.dist(b) < 1e-3) or (p.dist(b) < 1e-3 and q.dist(a) < 1e-3)) return true;
    }
    return false;
}

fn expectRect(lines: []const debug.Line, r: Rect, col: m.Color) !void {
    const e = r.end();
    const corners = [4]Vec2{ r.pos, .{ .x = e.x, .y = r.pos.y }, e, .{ .x = r.pos.x, .y = e.y } };
    for (corners, 0..) |p, i| {
        if (has(lines, p, corners[(i + 1) % 4], col)) continue;
        log.err("no edge from {d},{d} to {d},{d} among {d} lines\n", .{ p.x, p.y, corners[(i + 1) % 4].x, corners[(i + 1) % 4].y, lines.len });
        for (lines) |ln| log.err("  {d},{d} {d},{d} {any}\n", .{ ln.a[0], ln.a[1], ln.b[0], ln.b[1], ln.color });
        return error.TestExpectedRect;
    }
}

const colors = camera2d.draw;

test "editor: a selected 2D camera shows its view, dead zone, confiner and follow target in the Scene view only, where its follow and its confiner put it, each component adding its own shapes, and an entity that is no camera shows none" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene });
    defer h.deinit();

    try std.testing.expectEqual(@as(usize, 0), h.drawn(null).len);
    try std.testing.expectEqual(@as(usize, 0), h.drawn(lamp_id).len);
    try std.testing.expectEqual(@as(usize, 0), h.drawn(player_id).len);

    var lines = h.drawn(plain_id);
    try std.testing.expectEqual(@as(usize, 4), lines.len);
    try expectRect(lines, Rect.r(-310, -160, 640, 360), colors.view_color);
    for (lines) |ln| try std.testing.expectEqual(@as(u8, 1), ln.scene_only);

    lines = h.drawn(follow_id);
    try std.testing.expectEqual(@as(usize, 7), lines.len);
    try expectRect(lines, Rect.r(-540, -430, 1280, 720), colors.view_color);
    try std.testing.expectEqual(@as(usize, 3), count(lines, colors.follow_color));
    try std.testing.expect(has(lines, .{ .x = 100, .y = -70 }, .{ .x = 100, .y = 50 }, colors.follow_color));
    try std.testing.expect(has(lines, .{ .x = 92, .y = -70 }, .{ .x = 108, .y = -70 }, colors.follow_color));
    try std.testing.expect(has(lines, .{ .x = 100, .y = -78 }, .{ .x = 100, .y = -62 }, colors.follow_color));

    lines = h.drawn(dead_id);
    try std.testing.expectEqual(@as(usize, 8), lines.len);
    try expectRect(lines, Rect.r(-340, -320, 1280, 720), colors.view_color);
    try expectRect(lines, Rect.r(180, -40, 240, 160), colors.dead_zone_color);

    try h.ed.doc.setField(dead_id, "CameraDeadZone2D", "half_size", Vec2{ .x = 800, .y = 500 });
    try std.testing.expectEqual(Rect.r(-500, -460, 1600, 1000), camera2d.rigBounds(h.ed.doc.world(), h.ed.doc.entity(dead_id).?).?);
    try h.ed.doc.setField(follow_id, "CameraFollow2D", "offset", Vec2{ .x = 0, .y = -500 });
    try std.testing.expectEqual(Rect.r(-540, -810, 1280, 720), camera2d.rigBounds(h.ed.doc.world(), h.ed.doc.entity(follow_id).?).?);

    lines = h.drawn(confined_id);
    try std.testing.expectEqual(@as(usize, 12), lines.len);
    try expectRect(lines, Rect.r(-640, -360, 1280, 720), colors.view_color);
    try expectRect(lines, Rect.r(-880, -700, 2960, 1100), colors.limits_color);
    try expectRect(lines, Rect.r(-200, -100, 500, 400), colors.region_color);

    lines = h.drawn(rig_id);
    try std.testing.expectEqual(@as(usize, 19), lines.len);
    try expectRect(lines, Rect.r(-440, -320, 1280, 720), colors.view_color);
    try expectRect(lines, Rect.r(80, -40, 240, 160), colors.dead_zone_color);
    try expectRect(lines, Rect.r(-880, -700, 2960, 1100), colors.limits_color);
    try expectRect(lines, Rect.r(0, 0, 400, 300), colors.region_color);
    try std.testing.expect(has(lines, .{ .x = 200, .y = 40 }, .{ .x = 100, .y = 50 }, colors.follow_color));
    try std.testing.expect(has(lines, .{ .x = 92, .y = -10 }, .{ .x = 108, .y = -10 }, colors.follow_color));

    try h.ed.doc.setField(rig_id, "CameraDeadZone2D", "half_size", Vec2{ .x = 40, .y = 30 });
    try h.ed.doc.setField(rig_id, "Camera2D", "zoom", @as(f32, 4));
    lines = h.drawn(rig_id);
    try expectRect(lines, Rect.r(120, 60, 80, 60), colors.dead_zone_color);
    try expectRect(lines, Rect.r(0, 0, 320, 180), colors.view_color);
    try h.ed.doc.removeComponent(.{ .ids = &.{rig_id}, .comp = "CameraDeadZone2D" });
    try std.testing.expectEqual(@as(usize, 15), h.drawn(rig_id).len);
}

test "editor: while the game runs the selected camera's shapes follow the camera the system moves" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene });
    defer h.deinit();
    const doc = &h.ed.doc;

    try doc.play();
    for (0..120) |_| doc.world().update(1.0 / 60.0);
    const at = doc.world().get(tr.Transform2D, doc.entity(follow_id).?).?.pos;
    try std.testing.expect(at.dist(.{ .x = 100, .y = -70 }) < 0.5);
    const lines = h.drawn(follow_id);
    try std.testing.expectEqual(@as(usize, 7), lines.len);
    try expectRect(lines, Rect.r(at.x - 640, at.y - 360, 1280, 720), colors.view_color);
    try std.testing.expect(has(lines, at, .{ .x = 100, .y = 50 }, colors.follow_color));
    doc.stop();
}

test "editor: a Camera2D that follows a target is previewed where the follow puts it, its Transform2D keeps the scene's value and refuses a move and Align to view, and a camera with no behaviour moves as before" {
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene });
    defer h.deinit();
    const doc = &h.ed.doc;
    const e = doc.entity(follow_id).?;
    try std.testing.expect(camera2d.rigPlaces(doc.world(), e));
    const at = camera2d.rigPose(doc.world(), e).?;
    try std.testing.expect(at.dist(.{ .x = 100, .y = -70 }) < 1e-3);

    h.ed.camera_preview.on = true;
    h.ed.camera_preview.pick = follow_id;
    _ = h.sceneView();
    try std.testing.expectEqual(at, h.gx.viewRequest(gfx.preview_view_set).view2d.?.center);
    try std.testing.expectEqual(Vec2{ .x = -40, .y = 30 }, doc.world().get(tr.Transform2D, e).?.pos);
    try std.testing.expectError(error.IsDerived, doc.setPos(.{ .sid = follow_id, .pos = .{ .x = 1, .y = 1 } }));
    try std.testing.expect(doc.movablePos(follow_id) == null);
    try std.testing.expect(std.mem.find(u8, h.ed.camera_preview.alignRefusal(h.ed).?, "camera rig") != null);

    try std.testing.expect(!camera2d.rigPlaces(doc.world(), doc.entity(plain_id).?));
    try doc.setPos(.{ .sid = plain_id, .pos = .{ .x = 1, .y = 2 } });
    try std.testing.expectEqual(Vec2{ .x = 1, .y = 2 }, doc.world().get(tr.Transform2D, doc.entity(plain_id).?).?.pos);
}

test "editor: selecting by name selects the entity, scrolls the Hierarchy to it and frames a camera's view and limits once the Scene view has its size, and an unknown name says so in the Console" {
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene });
    defer h.deinit();

    h.ed.selectNamed("rig");
    try std.testing.expectEqual(@as(?u32, rig_id), h.ed.doc.primary());
    try std.testing.expectEqual(@as(?u32, rig_id), h.ed.hierarchy.scroll_to);
    try std.testing.expectEqual(@as(usize, 0), h.ed.console.len());
    _ = h.sceneView();
    try std.testing.expect(!h.ed.viewport.cam_move.active());
    _ = h.sceneView();
    const to = h.ed.viewport.cam_move.to;
    try std.testing.expect(h.ed.viewport.cam_move.active());
    try std.testing.expectEqual(Vec2{ .x = 600, .y = -150 }, to.center);
    const panel = h.ed.viewport.scene.size;
    try std.testing.expectApproxEqAbs(@min(panel.x / 2960, panel.y / 1100) / 1.3, to.zoom, 1e-4);

    h.ed.selectNamed("nobody");
    try std.testing.expectEqual(@as(?u32, rig_id), h.ed.doc.primary());
    try std.testing.expect(std.mem.find(u8, h.ed.console.at(h.ed.console.len() - 1).slice(), "no entity is called nobody") != null);
}

test "editor: the Animation Graph panel is a window of a 3D build only, so a 2D editor shows no panel that can only say it needs 3D" {
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene });
    defer h.deinit();
    c.igNewFrame();
    h.ed.anim_debug.draw(h.ed);
    c.igEndFrame();
    try std.testing.expectEqual(profile.has3d, ig.igFindWindowByName("Animation Graph") != null);
}
