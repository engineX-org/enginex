const clip_library = @import("../render3d/clip_library.zig");
const debug = @import("../debug.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const hum = @import("../anim/humanoid.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const model_mod = @import("../render3d/model.zig");
const pose_mod = @import("../anim/pose.zig");
const render3d_anim = @import("../render3d/anim.zig");
const render3d_assets = @import("../render3d/assets.zig");
const render3d_attach = @import("../render3d/attach.zig");
const render3d_comps = @import("../render3d/components.zig");
const render3d_ik = @import("../render3d/ik.zig");
const render3d_render = @import("../render3d/render.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const tr = @import("../transform.zig");
const c = ig.c;
const BonemapEditor = @import("BonemapEditor.zig");
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const host_mod = @import("host.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Doc = doc_mod.Doc;
const Edit = BonemapEditor.Edit;
const Role = hum.Role;
const Rows = pose_mod.Rows;
const Scratch = test_scratch.Scratch;
const Vec3 = m3.Vec3;

const example_dir = "examples/anim3d/assets";
const dt: f32 = 1.0 / 60.0;
const walk = "Walk_Loop";
const library = "character_clips.glb";
const map_path = "human.bonemap";
const library_map_path = "character_clips.bonemap";

fn registry() scene.Registry {
    return scene.Registry.init(scene.builtin_components);
}

const human_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "human", .components = .{
    \\            .Transform3D = .{ .pos = .{ 1, 0.5, -2 }, .rot_deg = .{ 0, 90, 0 }, .scale = .{ 1.5, 1.5, 1.5 } },
    \\            .Mesh3D = .{ .mesh = "human.glb" },
    \\            .Animator3D = .{ .clip = "Walk_Loop", .libraries = .{"character_clips.glb"} },
    \\        } },
    \\        .{ .id = 2, .name = "other", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

const Game = struct {
    world: *ecs.World,
    shapes: debug.Shapes = .{},
    draw: ecs.RenderList = .{ .gpa = alloc },
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    disk: scene.DiskSource,
    files: scene.LayeredSource,

    fn load(g: *Game, text: []const u8) !void {
        const w = try alloc.create(ecs.World);
        errdefer alloc.destroy(w);
        g.draw.debug = &g.shapes;
        w.* = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .draw = &g.draw });
        g.world = w;
        tr.install3D(w);
        render3d_render.install(w);
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        g.loaded = try scene.loadBytes(w, &g.prefabs, "scenes/t.scene", z, .{});
        w.update(0);
    }

    fn destroy(g: *Game) void {
        g.loaded.deinit();
        g.world.deinit();
        alloc.destroy(g.world);
        g.draw.deinit();
        g.shapes.deinit();
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return g.world;
    }
    pub fn editorScene(g: *Game) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game, bytes: []const u8) void {
        const old_world = g.world;
        var old_loaded = g.loaded;
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
        old_loaded.deinit();
        old_world.deinit();
        alloc.destroy(old_world);
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
};

fn fullPath(buf: *[512]u8, dir: []const u8, path: []const u8) ![:0]const u8 {
    return std.mem.printSentinel(buf, "{s}/{s}", .{ dir, path }, 0);
}

fn readFrom(dir: []const u8, path: []const u8) ![]u8 {
    var buf: [512]u8 = undefined;
    return fileio.readFile(try fullPath(&buf, dir, path)) orelse error.TestUnexpectedResult;
}

const Fx = struct {
    game: *Game,
    doc: Doc,
    ctx: *c.ImGuiContext,
    con: Console,
    panel: BonemapEditor,
    was_headless: bool,
    root: [256]u8 = undefined,
    root_len: usize = 0,
    assets_buf: [64]u8 = undefined,

    fn open(o: struct { scratch: *const Scratch, select: ?u32 }) !*Fx {
        return openScene(.{ .scratch = o.scratch, .select = o.select, .scene_text = human_scene });
    }

    fn openScene(o: struct { scratch: *const Scratch, select: ?u32, scene_text: []const u8 }) !*Fx {
        inline for (.{ "human.glb", "character_clips.glb", map_path }) |name| {
            const bytes = try readFrom(example_dir, name);
            defer fileio.alloc.free(bytes);
            try o.scratch.write("assets/" ++ name, bytes);
        }
        return launch(.{ .scratch = o.scratch, .select = o.select, .scene_text = o.scene_text });
    }

    fn reopen(o: struct { scratch: *const Scratch, select: ?u32 }) !*Fx {
        return launch(.{ .scratch = o.scratch, .select = o.select, .scene_text = human_scene });
    }

    fn launch(o: struct { scratch: *const Scratch, select: ?u32, scene_text: []const u8 }) !*Fx {
        const r = try alloc.create(Fx);
        errdefer alloc.destroy(r);
        r.was_headless = gfx.headless;
        gfx.headless = true;
        const old = fileio.assetRoot();
        @memcpy(r.root[0..old.len], old);
        r.root_len = old.len;
        fileio.setAssetRoot(try std.mem.print(&r.assets_buf, "{s}/assets", .{o.scratch.path()}));
        render3d_assets.unloadAll();
        r.game = try alloc.create(Game);
        errdefer alloc.destroy(r.game);
        r.game.disk = .{ .root = o.scratch.path() };
        r.game.reg = registry();
        r.game.shapes = .{};
        r.game.draw = .{ .gpa = alloc };
        r.game.files = .{ .first = scene.Source.none, .second = r.game.disk.source() };
        r.game.prefabs = scene.Prefabs.init(alloc, &r.game.reg, r.game.files.source());
        try r.game.load(o.scene_text);
        r.doc = Doc.init(alloc, host_mod.Host.from(Game, r.game), .{ .scene_path = "scenes/t.scene", .source_dir = o.scratch.path(), .console = &r.con });
        r.con = .{};
        r.panel = .{ .console = &r.con };
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1500, 1000);
        io.*.DeltaTime = dt;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        r.doc.select(o.select);
        for (0..3) |_| r.frame();
        return r;
    }

    fn close(r: *Fx) void {
        c.igDestroyContext(r.ctx);
        r.panel.reset();
        r.doc.deinit();
        r.game.destroy();
        r.game.prefabs.deinit();
        alloc.destroy(r.game);
        render3d_assets.unloadAll();
        fileio.setAssetRoot(r.root[0..r.root_len]);
        gfx.headless = r.was_headless;
        alloc.destroy(r);
    }

    fn frame(r: *Fx) void {
        c.igNewFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(1500, 1000), 0);
        if (c.igBegin("Bone Map", null, c.ImGuiWindowFlags_NoSavedSettings)) r.panel.body(&r.doc);
        c.igEnd();
        c.igEndFrame();
    }

    fn settle(r: *Fx) void {
        r.frame();
        r.frame();
    }

    fn rectOf(r: *const @This(), key: []const u8) ![4]f32 {
        return r.panel.rect(key) orelse {
            log.err("the panel drew no widget called '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        };
    }

    fn click(r: *Fx, key: []const u8) !void {
        const q = try r.rectOf(key);
        c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn press(r: *Fx, key: c.ImGuiKey) void {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, false);
        r.settle();
    }

    fn typeIn(r: *Fx, key: []const u8, chars: [:0]const u8) !void {
        try r.click(key);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
        r.press(c.ImGuiKey_A);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
        r.settle();
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
        r.press(c.ImGuiKey_Enter);
    }

    fn pick(r: *Fx, key: []const u8, option: []const u8) !void {
        try r.click(key);
        var buf: [96]u8 = undefined;
        try r.click(try std.mem.print(&buf, "opt:{s}", .{option}));
    }
    fn role(r: *Fx, which: Role) !void {
        r.panel.selectRole(@fromBackingInt(@backingInt(which) ^ 1));
        r.settle();
        var buf: [64]u8 = undefined;
        try r.click(try std.mem.print(&buf, "role:{s}", .{which.name()}));
        try expectEqual(@as(?Role, which), r.panel.role);
    }
    fn joint(r: *Fx, name: [:0]const u8) !void {
        try r.typeIn("filter", name);
        const j = r.panel.jointIndex(name) orelse return error.TestUnexpectedResult;
        var buf: [32]u8 = undefined;
        try r.click(try std.mem.print(&buf, "j:{d}", .{j}));
    }

    fn edit(r: *Fx) !Edit {
        return Edit.open(&r.doc, r.panel.openPath());
    }

    fn text(r: *Fx) ![]u8 {
        return (try r.edit()).text();
    }

    fn human(r: *Fx) ecs.Entity {
        return r.doc.entity(1).?;
    }

    fn animator(r: *Fx) *render3d_anim.Animator3D {
        return r.doc.world().get(render3d_anim.Animator3D, r.human()).?;
    }

    fn model(r: *Fx) *const model_mod.Model {
        return &render3d_assets.get(r.doc.world().get(render3d_comps.Mesh3D, r.human()).?.rt.asset).model;
    }

    fn clip(r: *Fx, name: []const u8) !*const model_mod.Clip {
        for (render3d_anim.clipsOf(r.animator(), r.model())) |*cl| if (std.mem.eql(u8, cl.name, name)) return cl;
        return error.TestUnexpectedResult;
    }

    fn jointNamed(r: *Fx, name: []const u8) usize {
        return render3d_attach.jointIndex(r.model(), name).?;
    }

    fn palette(r: *Fx) []const Rows {
        return render3d_anim.palettes.current(r.animator()).?;
    }

    fn tick(r: *Fx, n: usize) void {
        for (0..n) |_| r.doc.world().update(dt);
    }

    fn overlayLines(r: *Fx) []const debug.Line {
        r.game.shapes.frameDone();
        r.panel.overlayFor(&r.doc);
        const f = r.game.shapes.collect();
        return f.of(.{ .dim = .d3, .scene_view = true })[f.of(.{ .dim = .d3, .scene_view = false }).len..];
    }
};

fn has(hay: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, hay, needle) == null) {
        log.err("missing '{s}' in:\n{s}\n", .{ needle, hay });
        return error.TestUnexpectedResult;
    }
}

fn restRot(md: *const model_mod.Model, j: usize) [4]f32 {
    const p: pose_mod.Pose = .{ .groups = @constCast(md.skeleton.?.rest) };
    return p.joint(j).r;
}

fn turned(cl: *const model_mod.Clip, md: *const model_mod.Model, j: usize, t: f32) f32 {
    const got = (cl.baked.sampleJoint(j, t) orelse return 0).r;
    const rest = restRot(md, j);
    var dot: f32 = 0;
    for (got, rest) |x, y| dot += x * y;
    return 1 - @abs(dot);
}

fn worldRows(r: *Fx, j: usize) Rows {
    return render3d_anim.jointWorldLogic(r.animator(), r.model(), j).?;
}

fn rowsDiffer(a: Rows, b: Rows) f32 {
    var d: f32 = 0;
    for (a, b) |x, y| d = @max(d, @abs(x - y));
    return d;
}

const walk_ticks = 20;
const walk_time: f32 = 0.4;

test "bonemap editor: a role given another joint through the panel is saved, baked again and moves that joint in the retargeted clip, also after a fresh load" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    var open = true;
    defer if (open) r.close();
    try expectEqualStrings(map_path, r.panel.openPath());
    try expectEqual(@as(usize, 163), r.panel.shown.joints);
    try expectEqual(hum.Scheme.makehuman, r.panel.shown.scheme);
    try expectEqual(@as(usize, 0), r.panel.problems().len);

    const first = r.jointNamed("lowerarm01.L");
    const second = r.jointNamed("lowerarm02.L");
    const wrist = r.jointNamed("wrist.L");
    r.tick(walk_ticks);
    const before_wrist = worldRows(r, wrist);
    {
        const cl = try r.clip(walk);
        try expect(turned(cl, r.model(), first, walk_time) > 1e-3);
        try expect(turned(cl, r.model(), second, walk_time) < 1e-6);
    }
    const baked = clip_library.stats.retargets;

    try r.role(.lower_arm_l);
    try expectEqualStrings("lowerarm01.L", r.panel.jointOf(.lower_arm_l).?);
    try r.joint("lowerarm02.L");
    try expectEqualStrings("lowerarm02.L", r.panel.jointOf(.lower_arm_l).?);
    try expectEqual(@as(usize, 0), r.panel.problems().len);
    try expectEqual(@as(usize, 1), r.doc.undo_stack.items.len);
    {
        const t = try r.text();
        defer alloc.free(t);
        try has(t, "        .{ .role = .lower_arm_l, .joint = \"lowerarm02.L\" },\n");
        try expect(std.mem.find(u8, t, "lowerarm01.L") == null);
        try has(t, ".{ .role = .lower_arm_r, .joint = \"lowerarm01.R\" }");
    }
    try expect(r.doc.isDataDirty(map_path));
    {
        const disk = try s.read("assets/" ++ map_path);
        defer fileio.alloc.free(disk);
        const example = try readFrom(example_dir, map_path);
        defer fileio.alloc.free(example);
        try expectEqualStrings(example, disk);
        const cl = try r.clip(walk);
        try expect(turned(cl, r.model(), first, walk_time) > 1e-3);
        try expectEqual(baked, clip_library.stats.retargets);
    }

    try r.click("save");
    try expect(!r.doc.isDataDirty(map_path));
    {
        const disk = try s.read("assets/" ++ map_path);
        defer fileio.alloc.free(disk);
        const t = try r.text();
        defer alloc.free(t);
        try expectEqualStrings(t, disk);
    }
    try expectEqual(baked + 1, clip_library.stats.retargets);
    r.tick(walk_ticks);
    const after_wrist = worldRows(r, wrist);
    {
        const cl = try r.clip(walk);
        try expect(turned(cl, r.model(), first, walk_time) < 1e-6);
        try expect(turned(cl, r.model(), second, walk_time) > 1e-3);
    }
    try expect(rowsDiffer(before_wrist, after_wrist) > 1e-3);

    r.close();
    open = false;
    const again = try Fx.reopen(.{ .scratch = &s, .select = 1 });
    defer again.close();
    try expectEqualStrings("lowerarm02.L", again.panel.jointOf(.lower_arm_l).?);
    again.tick(walk_ticks);
    try expectEqual(after_wrist, worldRows(again, again.jointNamed("wrist.L")));
    const cl = try again.clip(walk);
    try expect(turned(cl, again.model(), again.jointNamed("lowerarm01.L"), walk_time) < 1e-6);
    try expect(turned(cl, again.model(), again.jointNamed("lowerarm02.L"), walk_time) > 1e-3);
}

test "bonemap editor: the example's map opens and saves to its own bytes" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    defer r.close();
    const example = try readFrom(example_dir, map_path);
    defer fileio.alloc.free(example);
    const t = try r.text();
    defer alloc.free(t);
    try expectEqualStrings(example, t);
    try expect(!r.doc.anyDataDirty());
    try expectEqual(@as(usize, Role.count - 1), r.panel.shown.mapped);
    try r.click("save");
    const disk = try s.read("assets/" ++ map_path);
    defer fileio.alloc.free(disk);
    try expectEqualStrings(example, disk);
    try expectEqual(@as(usize, 0), r.doc.undo_stack.items.len);
}

test "bonemap editor: every kind of edit is one undo step and undoes and redoes to the same file bytes" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    defer r.close();
    var texts: std.ArrayList([]u8) = .empty;
    defer {
        for (texts.items) |t| alloc.free(t);
        texts.deinit(alloc);
    }
    try texts.append(alloc, try r.text());

    const Step = struct {
        fn done(fx: *Fx, list: *std.ArrayList([]u8), want: []const u8) !void {
            fx.settle();
            const t = try fx.text();
            errdefer alloc.free(t);
            try has(t, want);
            for (list.items) |old| try expect(!std.mem.eql(u8, old, t));
            try list.append(alloc, t);
            try expectEqual(list.items.len - 1, fx.doc.undo_stack.items.len);
        }
    };

    try r.role(.jaw);
    try r.click("keep");
    try Step.done(r, &texts, "    .keep_translation = .{ .jaw },\n");
    try r.role(.hips);
    try r.click("keep");
    try Step.done(r, &texts, "    .keep_translation = .{ .hips, .jaw },\n");
    try r.role(.neck);
    try r.joint("neck02");
    try Step.done(r, &texts, ".{ .role = .neck, .joint = \"neck02\" }");
    try r.role(.head);
    try r.joint("neck02");
    try Step.done(r, &texts, ".{ .role = .head, .joint = \"neck02\" }");
    try expect(r.panel.jointOf(.neck) == null);
    try r.role(.toes_l);
    try r.click("clear");
    try Step.done(r, &texts, ".{ .role = .foot_l, .joint = \"foot.L\" },\n        .{ .role = .shoulder_r");
    try r.click("guess");
    try Step.done(r, &texts, "    .guess = true,\n");
    try expectEqualStrings("toe3-1.L", r.panel.jointOf(.toes_l).?);
    try r.click("clear");
    try Step.done(r, &texts, ".{ .role = .toes_l, .joint = \"\" }");
    try expect(r.panel.jointOf(.toes_l) == null);
    try r.role(.head);
    try r.click("use");
    try Step.done(r, &texts, ".{ .role = .upper_chest, .joint = \"spine01\" },\n        .{ .role = .jaw");
    try expectEqualStrings("head", r.panel.jointOf(.head).?);
    try expectEqualStrings("neck01", r.panel.jointOf(.neck).?);
    try r.pick("retarget", "always");
    try Step.done(r, &texts, "    .retarget = .always,\n");
    try r.click("hips_auto");
    try Step.done(r, &texts, "    .hips_scale = 1,\n");
    try r.typeIn("hips_scale", "0.75");
    try Step.done(r, &texts, "    .hips_scale = 0.75,\n");
    try r.click("use_all");
    try Step.done(r, &texts, "    .map = .{\n    },\n    .keep_translation = .{ .hips, .jaw },\n    .hips_scale = 0.75,\n");
    try expectEqualStrings("neck01", r.panel.jointOf(.neck).?);

    const n = texts.items.len;
    for (0..2) |_| {
        var i = n - 1;
        while (i > 0) : (i -= 1) {
            try r.doc.undo();
            r.settle();
            const t = try r.text();
            defer alloc.free(t);
            try expectEqualStrings(texts.items[i - 1], t);
        }
        try expect(!r.doc.canUndo());
        const example = try readFrom(example_dir, map_path);
        defer fileio.alloc.free(example);
        try expectEqualStrings(example, texts.items[0]);
        for (1..n) |k| {
            try r.doc.redo();
            r.settle();
            const t = try r.text();
            defer alloc.free(t);
            try expectEqualStrings(texts.items[k], t);
        }
        try expect(!r.doc.canRedo());
    }

    try r.click("save");
    const disk = try s.read("assets/" ++ map_path);
    defer fileio.alloc.free(disk);
    try expectEqualStrings(texts.items[n - 1], disk);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const z = try scene.dupeZ(arena.allocator(), disk);
    var diag: [200]u8 = undefined;
    var dn: usize = 0;
    const file = try hum.parse(arena.allocator(), map_path, z, &diag, &dn);
    try std.testing.expectEqualSlices(Role, &.{ .hips, .jaw }, file.keep_translation);
    try expectEqual(@as(?f32, 0.75), file.hips_scale);
    try expectEqual(hum.Retarget.always, file.retarget);
    try expect(file.guess and file.map.len == 0);
}

const crafted =
    \\.{
    \\    .guess = true,
    \\    .retarget = .auto,
    \\    .map = .{
    \\        .{ .role = .upper_arm_l, .joint = "upperarm01.R" },
    \\        .{ .role = .jaw, .joint = "chin" },
    \\        .{ .role = .head, .joint = "head" },
    \\        .{ .role = .neck, .joint = "head" },
    \\    },
    \\    .keep_translation = .{ },
    \\    .hips_scale = null,
    \\}
    \\
;

fn problem(r: *const Fx, kind: BonemapEditor.ProblemKind, which: Role) ?usize {
    for (r.panel.problems(), 0..) |p, i| if (p.kind == kind and p.role == which) return i;
    return null;
}

test "bonemap editor: a map on the wrong side shows its issue, a click on the issue picks the role, and the guess for the role clears it" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = null });
    defer r.close();
    try s.write("assets/" ++ map_path, crafted);
    r.doc.select(1);
    r.settle();
    {
        const t = try r.text();
        defer alloc.free(t);
        try expectEqualStrings(crafted, t);
    }
    const wrong = problem(r, .wrong_side, .upper_arm_l) orelse return error.TestUnexpectedResult;
    try expectEqualStrings("upperarm01.R", r.panel.problems()[wrong].joint[0..r.panel.problems()[wrong].len]);
    try expect(problem(r, .unknown_joint, .jaw) != null);
    try expect(problem(r, .repeated, .neck) != null);
    try expect(problem(r, .not_in_chain, .lower_arm_l) != null);
    try expect(problem(r, .missing_required, .upper_arm_r) != null);
    try expectEqual(@as(usize, 5), r.panel.problems().len);

    try expect(r.panel.role == null);
    var buf: [32]u8 = undefined;
    try r.click(try std.mem.print(&buf, "issue:{d}", .{wrong}));
    try expectEqual(@as(?Role, .upper_arm_l), r.panel.role);
    try r.click("use");
    try expectEqualStrings("upperarm01.L", r.panel.jointOf(.upper_arm_l).?);
    try expectEqualStrings("upperarm01.R", r.panel.jointOf(.upper_arm_r).?);
    try expect(problem(r, .wrong_side, .upper_arm_l) == null);
    try expect(problem(r, .not_in_chain, .lower_arm_l) == null);
    try expect(problem(r, .missing_required, .upper_arm_r) == null);
    try expectEqual(@as(usize, 2), r.panel.problems().len);
    try r.doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), r.panel.problems().len);
}

fn lineColor(col: m.Color) [4]u8 {
    return .{ @intFromFloat(@round(col.r * 255)), @intFromFloat(@round(col.g * 255)), @intFromFloat(@round(col.b * 255)), 255 };
}

fn crossesAt(lines: []const debug.Line, p: Vec3, col: [4]u8) usize {
    var n: usize = 0;
    for (lines) |ln| {
        const mid = Vec3.v(ln.a[0] + ln.b[0], ln.a[1] + ln.b[1], ln.a[2] + ln.b[2]).scale(0.5);
        if (std.mem.eql(u8, &ln.color, &col) and mid.approx(p, 1e-3)) n += 1;
    }
    return n;
}

fn colored(lines: []const debug.Line, col: [4]u8) usize {
    var n: usize = 0;
    for (lines) |ln| n += @intFromBool(std.mem.eql(u8, &ln.color, &col));
    return n;
}

test "bonemap editor: the Scene view marks the picked role's joint where the model has it, every mapped joint by side when asked, and nothing for another entity" {
    if (!debug.compiled) return error.SkipZigTest;
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    defer r.close();
    try expectEqual(@as(usize, 0), r.overlayLines().len);

    try r.role(.hand_l);
    const w = r.doc.world();
    const wrist = render3d_attach.jointWorldLogic(w, r.human(), "wrist.L").?.pos;
    try expect(wrist.sub(Vec3.v(1, 0.5, -2)).length() > 0.5);
    try expect(r.panel.jointWorld(&r.doc, .hand_l).?.approx(wrist, 1e-3));
    const picked = r.overlayLines();
    try expect(picked.len > 3);
    for (picked) |ln| {
        try expectEqual(@as(u8, 1), ln.scene_only);
        try expectEqual(@as(u8, 0), ln.depth);
        try expectEqualStrings(&lineColor(BonemapEditor.col_selected), &ln.color);
    }
    try expectEqual(@as(usize, 3), crossesAt(picked, wrist, lineColor(BonemapEditor.col_selected)));
    try expectEqual(@as(usize, 1), r.panel.shown.markers);

    try r.click("show_all");
    const all = r.overlayLines();
    try expectEqual(@as(usize, Role.count - 1), r.panel.shown.markers);
    try expectEqual(@as(usize, 3), crossesAt(all, wrist, lineColor(BonemapEditor.col_selected)));
    try expectEqual(@as(usize, 3 * 23), colored(all, lineColor(BonemapEditor.col_left)));
    try expectEqual(@as(usize, 3 * 24), colored(all, lineColor(BonemapEditor.col_right)));
    try expectEqual(@as(usize, 3 * 7), colored(all, lineColor(BonemapEditor.col_centre)));
    const other = render3d_attach.jointWorldLogic(w, r.human(), "wrist.R").?.pos;
    try expectEqual(@as(usize, 3), crossesAt(all, other, lineColor(BonemapEditor.col_right)));
    const head = render3d_attach.jointWorldLogic(w, r.human(), "head").?.pos;
    try expectEqual(@as(usize, 3), crossesAt(all, head, lineColor(BonemapEditor.col_centre)));

    try r.click("clear");
    try expect(r.panel.jointWorld(&r.doc, .hand_l) == null);
    try expectEqual(@as(usize, 0), crossesAt(r.overlayLines(), wrist, lineColor(BonemapEditor.col_selected)));
    try r.doc.undo();
    r.settle();

    r.doc.select(2);
    r.settle();
    try expectEqual(@as(usize, 0), r.overlayLines().len);
    r.doc.select(null);
    r.settle();
    try expectEqual(@as(usize, 0), r.overlayLines().len);
}

test "bonemap editor: the preview shows a library's clip on the model with the map as edited, before a save, and gives the pose back" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    defer r.close();
    const scene_before = try r.doc.sceneBytes();
    defer alloc.free(scene_before);
    const rest = try alloc.dupe(Rows, r.palette());
    defer alloc.free(rest);
    const retargets = clip_library.stats.retargets;
    const first = r.jointNamed("lowerarm01.L");
    const second = r.jointNamed("lowerarm02.L");

    try r.pick("library", library);
    try expectEqualStrings(library, r.panel.previewLibrary());
    try expect(!r.panel.shown.previewing);
    r.panel.setPreview(library, "Punch_Jab", 0.3);
    r.settle();
    try expect(r.panel.shown.previewing);
    try expect(r.panel.shown.duration > 0.3);
    const shown = try alloc.dupe(Rows, r.palette());
    defer alloc.free(shown);
    try expect(!std.mem.eql(u8, std.mem.sliceAsBytes(rest), std.mem.sliceAsBytes(shown)));

    try r.role(.lower_arm_l);
    try r.joint("lowerarm02.L");
    const edited = try alloc.dupe(Rows, r.palette());
    defer alloc.free(edited);
    try expect(rowsDiffer(shown[second], edited[second]) > 1e-3);
    try expect(rowsDiffer(shown[first], edited[first]) > 1e-3);
    try expect(r.doc.isDataDirty(map_path));
    {
        const disk = try s.read("assets/" ++ map_path);
        defer fileio.alloc.free(disk);
        const example = try readFrom(example_dir, map_path);
        defer fileio.alloc.free(example);
        try expectEqualStrings(example, disk);
    }
    try expectEqual(retargets, clip_library.stats.retargets);
    try expect(turned(try r.clip(walk), r.model(), first, walk_time) > 1e-3);

    try r.click("play");
    const t0 = r.panel.time;
    r.settle();
    try expect(r.panel.time > t0);
    try r.click("play");

    try r.doc.undo();
    r.settle();
    r.panel.time = 0.3;
    r.settle();
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(shown), std.mem.sliceAsBytes(r.palette()));

    r.panel.setPreview(library, "", 0);
    r.settle();
    try expect(!r.panel.shown.previewing);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(rest), std.mem.sliceAsBytes(r.palette()));
    const scene_after = try r.doc.sceneBytes();
    defer alloc.free(scene_after);
    try expectEqualStrings(scene_before, scene_after);

    r.panel.setPreview(library, "no_such_clip", 0);
    r.settle();
    try expect(!r.panel.shown.previewing);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(rest), std.mem.sliceAsBytes(r.palette()));
}

test "bonemap editor: the map of a clip library is edited the same way, makes its file on the first save and the clips are baked with it" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    var open = true;
    defer if (open) r.close();
    const head = r.jointNamed("head");
    try expect(turned(try r.clip(walk), r.model(), head, walk_time) > 1e-4);

    try r.pick("target", library);
    try expectEqualStrings(library_map_path, r.panel.openPath());
    try expectEqual(@as(usize, 65), r.panel.shown.joints);
    try expectEqual(hum.Scheme.ue, r.panel.shown.scheme);
    try expectEqual(@as(usize, 0), r.panel.problems().len);
    try expectEqualStrings("Head", r.panel.jointOf(.head).?);
    try expect(!r.doc.bonemaps.onDisk(library_map_path));

    try r.role(.head);
    try r.click("clear");
    try expect(r.panel.jointOf(.head) == null);
    try r.click("save");
    const disk = try s.read("assets/" ++ library_map_path);
    defer fileio.alloc.free(disk);
    try expectEqualStrings(
        \\.{
        \\    .guess = true,
        \\    .retarget = .auto,
        \\    .map = .{
        \\        .{ .role = .head, .joint = "" },
        \\    },
        \\    .keep_translation = .{ },
        \\    .hips_scale = null,
        \\}
        \\
    , disk);
    try expect(r.doc.bonemaps.onDisk(library_map_path));
    try expect(turned(try r.clip(walk), r.model(), head, walk_time) < 1e-6);
    try expect(turned(try r.clip(walk), r.model(), r.jointNamed("lowerarm01.L"), walk_time) > 1e-3);

    r.close();
    open = false;
    const again = try Fx.reopen(.{ .scratch = &s, .select = 1 });
    defer again.close();
    try expect(turned(try again.clip(walk), again.model(), again.jointNamed("head"), walk_time) < 1e-6);
}

const face_graph_path = "graphs/face.animgraph";
const squid_graph_path = "graphs/squid.animgraph";
const rider_path = "prefabs/rider.scene";
const level_path = "scenes/level.scene";
const open_path = "scenes/t.scene";
const broken_path = "scenes/broken.scene";
const broken_scene = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Nope = .{ .joint = \"chin\" } } } } }\n";
const broken_note = "skipped scenes/broken.scene (1:63: error: unknown component .Nope";

const face_graph =
    \\.{
    \\    .version = 1,
    \\    .masks = .{
    \\        .{ .name = "face", .joints = .{ "chin", "head" } },
    \\    },
    \\    .output = 0,
    \\}
    \\
;

const squid_graph =
    \\.{
    \\    .version = 1,
    \\    .masks = .{
    \\        .{ .name = "arms", .joints = .{ "chin", "tentacle" } },
    \\    },
    \\}
    \\
;

const chin_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "human", .components = .{
    \\            .Transform3D = .{ .pos = .{ 1, 0.5, -2 } },
    \\            .Mesh3D = .{ .mesh = "human.glb" },
    \\            .Animator3D = .{ .clip = "Walk_Loop", .libraries = .{"character_clips.glb"} },
    \\            .IkRig = .{ .constraints = .{ .{ .kind = .look_at, .joints = .{ "head", "chin" }, .target_pos = .{ 0, 1, 5 } } } },
    \\        } },
    \\        .{ .id = 2, .name = "other", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" }, .IkRig = .{ .hips = "chin" } } },
    \\        .{ .id = 3, .name = "hat", .components = .{ .Transform3D = .{}, .JointAttachment = .{ .target = 1, .joint = "chin" } } },
    \\        .{ .id = 4, .name = "sticker", .components = .{ .Transform3D = .{}, .JointAttachment = .{ .target = 2, .joint = "chin" } } },
    \\    },
    \\}
    \\
;

const rider_prefab =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "human.glb" }, .IkRig = .{ .hips = "chin" } } },
    \\        .{ .local = 2, .components = .{ .Transform3D = .{}, .JointAttachment = .{ .target = 1, .joint = "chin" } } },
    \\    },
    \\}
    \\
;

const level_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        // a line the editor would not write
    \\        .{ .id = 10, .prefab = "prefabs/rider.scene", .children = .{
    \\            .{ .local = 2,   .id = 11, .components = .{ .JointAttachment = .{ .joint = "chin" } } },
    \\        } },
    \\        .{ .id = 20, .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" }, .IkRig = .{ .hips = "chin" } } },
    \\    },
    \\}
    \\
;

fn clickIssue(r: *Fx, kind: BonemapEditor.ProblemKind, which: Role) !void {
    const at = problem(r, kind, which) orelse return error.TestUnexpectedResult;
    var buf: [32]u8 = undefined;
    try r.click(try std.mem.print(&buf, "issue:{d}", .{at}));
}

const Resolved = struct { hat: render3d_attach.State, sticker: render3d_attach.State, look: bool };

fn resolved(r: *Fx) Resolved {
    const w = r.doc.world();
    w.update(dt);
    w.update(dt);
    return .{
        .hat = w.get(render3d_attach.JointAttachment, r.doc.entity(3).?).?.rt.state,
        .sticker = w.get(render3d_attach.JointAttachment, r.doc.entity(4).?).?.rt.state,
        .look = w.get(render3d_ik.IkRig, r.doc.entity(1).?).?.rt.slots[0].ok,
    };
}

test "bonemap editor: a joint the rig no longer has is renamed or dropped in the map, the masks, the attachments and the IK that name it, and undo puts every file back" {
    var s = try Scratch.init();
    defer s.deinit();
    const good = try readFrom(example_dir, map_path);
    defer fileio.alloc.free(good);
    const stale = try std.mem.replaceOwned(u8, alloc, good, "\"jaw\"", "\"chin\"");
    defer alloc.free(stale);
    try expect(!std.mem.eql(u8, stale, good));
    try s.write(face_graph_path, face_graph);
    try s.write(squid_graph_path, squid_graph);
    try s.write(rider_path, rider_prefab);
    try s.write(level_path, level_scene);
    try s.write(broken_path, broken_scene);
    const r = try Fx.openScene(.{ .scratch = &s, .select = null, .scene_text = chin_scene });
    defer r.close();
    try s.write("assets/" ++ map_path, stale);
    const open_text = try r.doc.sceneBytes();
    defer alloc.free(open_text);
    try expectEqual(@as(usize, 4), std.mem.count(u8, open_text, "\"chin\""));
    try s.write(open_path, open_text);
    r.doc.select(1);
    r.settle();
    var now = resolved(r);
    try expectEqual(render3d_attach.State.unknown_joint, now.hat);
    try expect(!now.look);

    try clickIssue(r, .unknown_joint, .jaw);
    const steps = r.doc.undo_stack.items.len;
    try r.typeIn("filter", "jaw");
    try r.pick("fix_rename", "jaw");
    try expectEqual(steps + 1, r.doc.undo_stack.items.len);
    try expect(std.mem.startsWith(u8, r.doc.fileReport(), "Rename joint: wrote human.bonemap, graphs/face.animgraph, prefabs/rider.scene, scenes/level.scene, scenes/t.scene, " ++ broken_note));
    try s.expectFile(broken_path, broken_scene);
    try s.expectFile("assets/" ++ map_path, good);
    try s.expectReplaced(.{ .rel = face_graph_path, .original = face_graph, .old = "\"chin\"", .new = "\"jaw\"", .expected_count = 1 });
    try s.expectFile(squid_graph_path, squid_graph);
    try s.expectReplaced(.{ .rel = rider_path, .original = rider_prefab, .old = "\"chin\"", .new = "\"jaw\"", .expected_count = 2 });
    try s.expectReplaced(.{ .rel = level_path, .original = level_scene, .old = ".JointAttachment = .{ .joint = \"chin\" }", .new = ".JointAttachment = .{ .joint = \"jaw\" }", .expected_count = 1 });
    {
        const on_disk = try s.read(open_path);
        defer fileio.alloc.free(on_disk);
        try expectEqual(@as(usize, 2), std.mem.count(u8, on_disk, "\"chin\""));
        try expectEqual(@as(usize, 2), std.mem.count(u8, on_disk, "\"jaw\""));
        try expect(std.mem.find(u8, on_disk, ".IkRig = .{ .hips = \"chin\" }") != null);
        try expect(std.mem.find(u8, on_disk, ".target = 2, .joint = \"chin\"") != null);
        const in_tab = try r.doc.sceneBytes();
        defer alloc.free(in_tab);
        try expectEqualStrings(on_disk, in_tab);
    }
    try expect(!r.doc.dirty);

    try r.doc.reloadFiles();
    r.settle();
    try expect(problem(r, .unknown_joint, .jaw) == null);
    try expectEqualStrings("jaw", r.panel.jointOf(.jaw).?);
    try expect(!(try r.edit()).dirty());
    now = resolved(r);
    try expectEqual(render3d_attach.State.ok, now.hat);
    try expect(now.sticker != .ok);
    try expect(now.look);

    try r.doc.undo();
    r.settle();
    try expectEqualStrings("Undo Rename joint: restored human.bonemap, graphs/face.animgraph, prefabs/rider.scene, scenes/level.scene, scenes/t.scene", r.doc.fileReport());
    try s.expectFile("assets/" ++ map_path, stale);
    try s.expectFile(face_graph_path, face_graph);
    try s.expectFile(rider_path, rider_prefab);
    try s.expectFile(level_path, level_scene);
    try s.expectFile(open_path, open_text);
    try expect(!r.doc.dirty);
    try expect(problem(r, .unknown_joint, .jaw) != null);
    now = resolved(r);
    try expectEqual(render3d_attach.State.unknown_joint, now.hat);

    try clickIssue(r, .unknown_joint, .jaw);
    try r.click("fix_drop");
    try expect(r.panel.rect("fix_drop_yes") != null);
    {
        const asked = r.panel.drop_asked.?;
        try expect(std.mem.startsWith(u8, asked.skipped[0..asked.skipped_len], broken_note[8..]));
    }
    try r.click("fix_drop_no");
    try expect(r.panel.rect("fix_drop_yes") == null);
    try s.expectFile("assets/" ++ map_path, stale);
    try s.expectFile(open_path, open_text);
    try r.click("fix_drop");
    try r.click("fix_drop_yes");
    try expect(std.mem.startsWith(u8, r.doc.fileReport(), "Drop joint: wrote human.bonemap, graphs/face.animgraph, prefabs/rider.scene, scenes/level.scene, scenes/t.scene, " ++ broken_note));
    try s.expectFile(broken_path, broken_scene);
    {
        const map_now = try s.read("assets/" ++ map_path);
        defer fileio.alloc.free(map_now);
        try expect(std.mem.find(u8, map_now, "chin") == null);
        const graph_now = try s.read(face_graph_path);
        defer fileio.alloc.free(graph_now);
        try expect(std.mem.find(u8, graph_now, "chin") == null);
        try expect(std.mem.find(u8, graph_now, "\"head\"") != null);
        const on_disk = try s.read(open_path);
        defer fileio.alloc.free(on_disk);
        try expectEqual(@as(usize, 2), std.mem.count(u8, on_disk, "\"chin\""));
        try expect(std.mem.find(u8, on_disk, ".joints = .{ \"head\" }") != null);
        try expect(std.mem.find(u8, on_disk, ".target = 1, .joint = \"\"") != null or std.mem.find(u8, on_disk, ".JointAttachment = .{ .target = 1 }") != null);
    }
    try s.expectReplaced(.{ .rel = rider_path, .original = rider_prefab, .old = "\"chin\"", .new = "\"\"", .expected_count = 2 });
    try s.expectReplaced(.{ .rel = level_path, .original = level_scene, .old = ".JointAttachment = .{ .joint = \"chin\" }", .new = ".JointAttachment = .{ .joint = \"\" }", .expected_count = 1 });
    try s.expectFile(squid_graph_path, squid_graph);
    try expect(problem(r, .unknown_joint, .jaw) == null);
    try r.doc.reloadFiles();
    r.settle();

    try r.doc.undo();
    r.settle();
    try s.expectFile("assets/" ++ map_path, stale);
    try s.expectFile(face_graph_path, face_graph);
    try s.expectFile(rider_path, rider_prefab);
    try s.expectFile(level_path, level_scene);
    try s.expectFile(open_path, open_text);
    try s.expectFile(broken_path, broken_scene);
    try expect(problem(r, .unknown_joint, .jaw) != null);
}

test "bonemap editor: a map file a rename made is gone after undo and the map shows as not on disk, and redo makes it again" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.write(face_graph_path, face_graph);
    const r = try Fx.open(.{ .scratch = &s, .select = 1 });
    defer r.close();
    s.remove("assets/" ++ map_path);
    try r.doc.revertData(map_path);
    r.settle();
    const e = try r.edit();
    try expect(!r.doc.bonemaps.onDisk(map_path));
    try e.setJoint(.jaw, "chin");
    r.settle();
    try expect(e.dirty());

    try clickIssue(r, .unknown_joint, .jaw);
    try r.typeIn("filter", "jaw");
    try r.pick("fix_rename", "jaw");
    try expectEqualStrings("Rename joint: wrote human.bonemap, graphs/face.animgraph", r.doc.fileReport());
    try expect(r.doc.bonemaps.onDisk(map_path));
    try expect(!e.dirty());
    const made = try s.read("assets/" ++ map_path);
    defer fileio.alloc.free(made);
    try expect(std.mem.find(u8, made, ".{ .role = .jaw, .joint = \"jaw\" }") != null);

    try r.doc.undo();
    r.settle();
    var buf: [512]u8 = undefined;
    try expect(fileio.readFile(try s.pathOf(&buf, "assets/" ++ map_path)) == null);
    try expect(!r.doc.bonemaps.onDisk(map_path));
    try expect(e.dirty());
    try s.expectFile(face_graph_path, face_graph);

    try r.doc.redo();
    r.settle();
    try s.expectFile("assets/" ++ map_path, made);
    try expect(r.doc.bonemaps.onDisk(map_path));
    try expect(!e.dirty());
}
