const std = @import("std");
const ecs = @import("../ecs/ecs.zig");
const scene = @import("../scene/scene.zig");
const tr = @import("../transform.zig");
const gfx = @import("../gfx.zig");
const fileio = @import("../fileio.zig");
const debug = @import("../debug.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const hum = @import("../anim/humanoid.zig");
const pose_mod = @import("../anim/pose.zig");
const render3d_comps = @import("../render3d/components.zig");
const render3d_render = @import("../render3d/render.zig");
const render3d_assets = @import("../render3d/assets.zig");
const render3d_anim = @import("../render3d/anim.zig");
const render3d_attach = @import("../render3d/attach.zig");
const clip_library = @import("../render3d/clip_library.zig");
const model_mod = @import("../render3d/model.zig");
const ig = @import("ig.zig");
const c = ig.c;
const host_mod = @import("host.zig");
const doc_mod = @import("doc.zig");
const bonemap_editor = @import("bonemap_editor.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Doc = doc_mod.Doc;
const Edit = bonemap_editor.Edit;
const Role = hum.Role;
const Rows = pose_mod.Rows;
const Vec3 = m3.Vec3;

const test_dir = ".zig-cache/bonemap_editor_test";
const assets_dir = test_dir ++ "/assets";
const example_dir = "examples/anim3d/assets";
const dt: f32 = 1.0 / 60.0;
const walk = "Walk_Loop";
const library = "character_clips.glb";
const map_path = "human.bonemap";
const library_map_path = "character_clips.bonemap";

var registry: scene.Registry = undefined;
var registry_ready = false;

fn reg() *const scene.Registry {
    if (!registry_ready) {
        registry = scene.Registry.init(scene.builtin_components);
        registry_ready = true;
    }
    return &registry;
}

const human_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "human", .components = .{
    \\            .Transform3D = .{ .pos = .{ 1, 0.5, -2 }, .rot = .{ 0, 0.70710677, 0, 0.70710677 }, .scale = .{ 1.5, 1.5, 1.5 } },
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
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    disk: scene.DiskSource = .{ .root = test_dir },

    fn create(g: *Game, text: []const u8) !void {
        const w = try alloc.create(ecs.World);
        errdefer alloc.destroy(w);
        w.* = try ecs.World.init(alloc, .{ .threads = 0 });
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
        g.create(bytes) catch @panic("the editor handed over a scene that does not load");
        old_loaded.deinit();
        old_world.deinit();
        alloc.destroy(old_world);
    }
};

fn fullPath(buf: *[512]u8, dir: []const u8, path: []const u8) ![:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, path }, 0);
}

fn readFrom(dir: []const u8, path: []const u8) ![]u8 {
    var buf: [512]u8 = undefined;
    return fileio.readFile(try fullPath(&buf, dir, path)) orelse error.TestUnexpectedResult;
}

fn readDisk(path: []const u8) ![]u8 {
    return readFrom(assets_dir, path);
}

fn writeDisk(path: []const u8, bytes: []const u8) !void {
    var buf: [512]u8 = undefined;
    const full = try fullPath(&buf, assets_dir, path);
    fileio.makeParentDirs(full);
    if (!fileio.writeFile(full, bytes)) return error.TestUnexpectedResult;
}

fn wipe(path: []const u8) void {
    var buf: [512]u8 = undefined;
    const full = fullPath(&buf, assets_dir, path) catch return;
    _ = std.c.unlink(full.ptr);
}

fn copyExample(path: []const u8, always: bool) !void {
    const want = try readFrom(example_dir, path);
    defer fileio.alloc.free(want);
    if (!always) {
        var buf: [512]u8 = undefined;
        if (fileio.readFile(try fullPath(&buf, assets_dir, path))) |have| {
            defer fileio.alloc.free(have);
            if (std.mem.eql(u8, have, want)) return;
        }
    }
    try writeDisk(path, want);
}

const Fx = struct {
    game: *Game,
    doc: Doc,
    ctx: *c.ImGuiContext,
    was_headless: bool,
    root: [256]u8 = undefined,
    root_len: usize = 0,
    fn open(select: ?u32) !*Fx {
        try copyExample("human.glb", false);
        try copyExample("character_clips.glb", false);
        try copyExample(map_path, true);
        wipe(library_map_path);
        return reopen(select);
    }

    fn reopen(select: ?u32) !*Fx {
        const r = try alloc.create(Fx);
        errdefer alloc.destroy(r);
        r.was_headless = gfx.headless;
        gfx.headless = true;
        const old = fileio.assetRoot();
        @memcpy(r.root[0..old.len], old);
        r.root_len = old.len;
        fileio.setAssetRoot(assets_dir);
        render3d_assets.unloadAll();
        r.game = try alloc.create(Game);
        errdefer alloc.destroy(r.game);
        r.game.disk = .{ .root = test_dir };
        r.game.prefabs = scene.Prefabs.init(alloc, reg(), r.game.disk.source());
        try r.game.create(human_scene);
        r.doc = Doc.init(alloc, host_mod.Host.from(Game, r.game), .{ .scene_path = "scenes/t.scene", .source_dir = test_dir });
        ig.dpi_override = 1;
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1500, 1000);
        io.*.DeltaTime = dt;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        bonemap_editor.reset();
        r.doc.select(select);
        for (0..3) |_| r.frame();
        return r;
    }

    fn close(r: *Fx) void {
        c.igDestroyContext(r.ctx);
        ig.dpi_override = null;
        bonemap_editor.reset();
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
        if (c.igBegin("Bone Map", null, c.ImGuiWindowFlags_NoSavedSettings)) bonemap_editor.body(&r.doc);
        c.igEnd();
        c.igEndFrame();
    }

    fn settle(r: *Fx) void {
        r.frame();
        r.frame();
    }

    fn rectOf(key: []const u8) ![4]f32 {
        return bonemap_editor.rect(key) orelse {
            std.debug.print("the panel drew no widget called '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        };
    }

    fn click(r: *Fx, key: []const u8) !void {
        const q = try rectOf(key);
        c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
        r.settle();
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn press(r: *Fx, key: c.ImGuiKey) void {
        c.ImGuiIO_AddKeyEvent(ig.io(), key, true);
        r.settle();
        c.ImGuiIO_AddKeyEvent(ig.io(), key, false);
        r.settle();
    }

    fn typeIn(r: *Fx, key: []const u8, chars: [:0]const u8) !void {
        try r.click(key);
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
        r.press(c.ImGuiKey_A);
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
        r.settle();
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
        r.press(c.ImGuiKey_Enter);
    }

    fn pick(r: *Fx, key: []const u8, option: []const u8) !void {
        try r.click(key);
        var buf: [96]u8 = undefined;
        try r.click(try std.fmt.bufPrint(&buf, "opt:{s}", .{option}));
    }
    fn role(r: *Fx, which: Role) !void {
        bonemap_editor.selectRole(@fromBackingInt(@backingInt(which) ^ 1));
        r.settle();
        var buf: [64]u8 = undefined;
        try r.click(try std.fmt.bufPrint(&buf, "role:{s}", .{which.name()}));
        try expectEqual(@as(?Role, which), bonemap_editor.ui.role);
    }
    fn joint(r: *Fx, name: [:0]const u8) !void {
        try r.typeIn("filter", name);
        const j = bonemap_editor.jointIndex(name) orelse return error.TestUnexpectedResult;
        var buf: [32]u8 = undefined;
        try r.click(try std.fmt.bufPrint(&buf, "j:{d}", .{j}));
    }

    fn edit(r: *Fx) !Edit {
        return Edit.open(&r.doc, bonemap_editor.openPath());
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
        debug.frameDone();
        bonemap_editor.overlayFor(&r.doc);
        const f = debug.collect();
        return f.of(.d3, true)[f.of(.d3, false).len..];
    }
};

fn has(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) == null) {
        std.debug.print("missing '{s}' in:\n{s}\n", .{ needle, hay });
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
    const r = try Fx.open(1);
    var open = true;
    defer if (open) r.close();
    try expectEqualStrings(map_path, bonemap_editor.openPath());
    try expectEqual(@as(usize, 163), bonemap_editor.ui.shown.joints);
    try expectEqual(hum.Scheme.makehuman, bonemap_editor.ui.shown.scheme);
    try expectEqual(@as(usize, 0), bonemap_editor.problems().len);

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
    try expectEqualStrings("lowerarm01.L", bonemap_editor.jointOf(.lower_arm_l).?);
    try r.joint("lowerarm02.L");
    try expectEqualStrings("lowerarm02.L", bonemap_editor.jointOf(.lower_arm_l).?);
    try expectEqual(@as(usize, 0), bonemap_editor.problems().len);
    try expectEqual(@as(usize, 1), r.doc.undo_stack.items.len);
    {
        const t = try r.text();
        defer alloc.free(t);
        try has(t, "        .{ .role = .lower_arm_l, .joint = \"lowerarm02.L\" },\n");
        try expect(std.mem.indexOf(u8, t, "lowerarm01.L") == null);
        try has(t, ".{ .role = .lower_arm_r, .joint = \"lowerarm01.R\" }");
    }
    try expect(r.doc.isDataDirty(map_path));
    {
        const disk = try readDisk(map_path);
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
        const disk = try readDisk(map_path);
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
    const again = try Fx.reopen(1);
    defer again.close();
    try expectEqualStrings("lowerarm02.L", bonemap_editor.jointOf(.lower_arm_l).?);
    again.tick(walk_ticks);
    try expectEqual(after_wrist, worldRows(again, again.jointNamed("wrist.L")));
    const cl = try again.clip(walk);
    try expect(turned(cl, again.model(), again.jointNamed("lowerarm01.L"), walk_time) < 1e-6);
    try expect(turned(cl, again.model(), again.jointNamed("lowerarm02.L"), walk_time) > 1e-3);
}

test "bonemap editor: the example's map opens and saves to its own bytes" {
    const r = try Fx.open(1);
    defer r.close();
    const example = try readFrom(example_dir, map_path);
    defer fileio.alloc.free(example);
    const t = try r.text();
    defer alloc.free(t);
    try expectEqualStrings(example, t);
    try expect(!r.doc.anyDataDirty());
    try expectEqual(@as(usize, Role.count - 1), bonemap_editor.ui.shown.mapped);
    try r.click("save");
    const disk = try readDisk(map_path);
    defer fileio.alloc.free(disk);
    try expectEqualStrings(example, disk);
    try expectEqual(@as(usize, 0), r.doc.undo_stack.items.len);
}

test "bonemap editor: every kind of edit is one undo step and undoes and redoes to the same file bytes" {
    const r = try Fx.open(1);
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
    try expect(bonemap_editor.jointOf(.neck) == null);
    try r.role(.toes_l);
    try r.click("clear");
    try Step.done(r, &texts, ".{ .role = .foot_l, .joint = \"foot.L\" },\n        .{ .role = .shoulder_r");
    try r.click("guess");
    try Step.done(r, &texts, "    .guess = true,\n");
    try expectEqualStrings("toe3-1.L", bonemap_editor.jointOf(.toes_l).?);
    try r.click("clear");
    try Step.done(r, &texts, ".{ .role = .toes_l, .joint = \"\" }");
    try expect(bonemap_editor.jointOf(.toes_l) == null);
    try r.role(.head);
    try r.click("use");
    try Step.done(r, &texts, ".{ .role = .upper_chest, .joint = \"spine01\" },\n        .{ .role = .jaw");
    try expectEqualStrings("head", bonemap_editor.jointOf(.head).?);
    try expectEqualStrings("neck01", bonemap_editor.jointOf(.neck).?);
    try r.pick("retarget", "always");
    try Step.done(r, &texts, "    .retarget = .always,\n");
    try r.click("hips_auto");
    try Step.done(r, &texts, "    .hips_scale = 1,\n");
    try r.typeIn("hips_scale", "0.75");
    try Step.done(r, &texts, "    .hips_scale = 0.75,\n");
    try r.click("use_all");
    try Step.done(r, &texts, "    .map = .{\n    },\n    .keep_translation = .{ .hips, .jaw },\n    .hips_scale = 0.75,\n");
    try expectEqualStrings("neck01", bonemap_editor.jointOf(.neck).?);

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
    const disk = try readDisk(map_path);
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

fn problem(kind: bonemap_editor.ProblemKind, which: Role) ?usize {
    for (bonemap_editor.problems(), 0..) |p, i| if (p.kind == kind and p.role == which) return i;
    return null;
}

test "bonemap editor: a map on the wrong side shows its issue, a click on the issue picks the role, and the guess for the role clears it" {
    const r = try Fx.open(null);
    defer r.close();
    try writeDisk(map_path, crafted);
    r.doc.select(1);
    r.settle();
    {
        const t = try r.text();
        defer alloc.free(t);
        try expectEqualStrings(crafted, t);
    }
    const wrong = problem(.wrong_side, .upper_arm_l) orelse return error.TestUnexpectedResult;
    try expectEqualStrings("upperarm01.R", bonemap_editor.problems()[wrong].joint[0..bonemap_editor.problems()[wrong].len]);
    try expect(problem(.unknown_joint, .jaw) != null);
    try expect(problem(.repeated, .neck) != null);
    try expect(problem(.not_in_chain, .lower_arm_l) != null);
    try expect(problem(.missing_required, .upper_arm_r) != null);
    try expectEqual(@as(usize, 5), bonemap_editor.problems().len);

    try expect(bonemap_editor.ui.role == null);
    var buf: [32]u8 = undefined;
    try r.click(try std.fmt.bufPrint(&buf, "issue:{d}", .{wrong}));
    try expectEqual(@as(?Role, .upper_arm_l), bonemap_editor.ui.role);
    try r.click("use");
    try expectEqualStrings("upperarm01.L", bonemap_editor.jointOf(.upper_arm_l).?);
    try expectEqualStrings("upperarm01.R", bonemap_editor.jointOf(.upper_arm_r).?);
    try expect(problem(.wrong_side, .upper_arm_l) == null);
    try expect(problem(.not_in_chain, .lower_arm_l) == null);
    try expect(problem(.missing_required, .upper_arm_r) == null);
    try expectEqual(@as(usize, 2), bonemap_editor.problems().len);
    try r.doc.undo();
    r.settle();
    try expectEqual(@as(usize, 5), bonemap_editor.problems().len);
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
    const r = try Fx.open(1);
    defer r.close();
    try expectEqual(@as(usize, 0), r.overlayLines().len);

    try r.role(.hand_l);
    const w = r.doc.world();
    const wrist = render3d_attach.jointWorldLogic(w, r.human(), "wrist.L").?.pos;
    try expect(wrist.sub(Vec3.v(1, 0.5, -2)).length() > 0.5);
    try expect(bonemap_editor.jointWorld(&r.doc, .hand_l).?.approx(wrist, 1e-3));
    const picked = r.overlayLines();
    try expect(picked.len > 3);
    for (picked) |ln| {
        try expectEqual(@as(u8, 1), ln.scene_only);
        try expectEqual(@as(u8, 0), ln.depth);
        try expectEqualStrings(&lineColor(bonemap_editor.col_selected), &ln.color);
    }
    try expectEqual(@as(usize, 3), crossesAt(picked, wrist, lineColor(bonemap_editor.col_selected)));
    try expectEqual(@as(usize, 1), bonemap_editor.ui.shown.markers);

    try r.click("show_all");
    const all = r.overlayLines();
    try expectEqual(@as(usize, Role.count - 1), bonemap_editor.ui.shown.markers);
    try expectEqual(@as(usize, 3), crossesAt(all, wrist, lineColor(bonemap_editor.col_selected)));
    try expectEqual(@as(usize, 3 * 23), colored(all, lineColor(bonemap_editor.col_left)));
    try expectEqual(@as(usize, 3 * 24), colored(all, lineColor(bonemap_editor.col_right)));
    try expectEqual(@as(usize, 3 * 7), colored(all, lineColor(bonemap_editor.col_centre)));
    const other = render3d_attach.jointWorldLogic(w, r.human(), "wrist.R").?.pos;
    try expectEqual(@as(usize, 3), crossesAt(all, other, lineColor(bonemap_editor.col_right)));
    const head = render3d_attach.jointWorldLogic(w, r.human(), "head").?.pos;
    try expectEqual(@as(usize, 3), crossesAt(all, head, lineColor(bonemap_editor.col_centre)));

    try r.click("clear");
    try expect(bonemap_editor.jointWorld(&r.doc, .hand_l) == null);
    try expectEqual(@as(usize, 0), crossesAt(r.overlayLines(), wrist, lineColor(bonemap_editor.col_selected)));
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
    const r = try Fx.open(1);
    defer r.close();
    const scene_before = try r.doc.sceneBytes();
    defer alloc.free(scene_before);
    const rest = try alloc.dupe(Rows, r.palette());
    defer alloc.free(rest);
    const retargets = clip_library.stats.retargets;
    const first = r.jointNamed("lowerarm01.L");
    const second = r.jointNamed("lowerarm02.L");

    try r.pick("library", library);
    try expectEqualStrings(library, bonemap_editor.previewLibrary());
    try expect(!bonemap_editor.ui.shown.previewing);
    bonemap_editor.setPreview(library, "Punch_Jab", 0.3);
    r.settle();
    try expect(bonemap_editor.ui.shown.previewing);
    try expect(bonemap_editor.ui.shown.duration > 0.3);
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
        const disk = try readDisk(map_path);
        defer fileio.alloc.free(disk);
        const example = try readFrom(example_dir, map_path);
        defer fileio.alloc.free(example);
        try expectEqualStrings(example, disk);
    }
    try expectEqual(retargets, clip_library.stats.retargets);
    try expect(turned(try r.clip(walk), r.model(), first, walk_time) > 1e-3);

    try r.click("play");
    const t0 = bonemap_editor.ui.time;
    r.settle();
    try expect(bonemap_editor.ui.time > t0);
    try r.click("play");

    try r.doc.undo();
    r.settle();
    bonemap_editor.ui.time = 0.3;
    r.settle();
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(shown), std.mem.sliceAsBytes(r.palette()));

    bonemap_editor.setPreview(library, "", 0);
    r.settle();
    try expect(!bonemap_editor.ui.shown.previewing);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(rest), std.mem.sliceAsBytes(r.palette()));
    const scene_after = try r.doc.sceneBytes();
    defer alloc.free(scene_after);
    try expectEqualStrings(scene_before, scene_after);

    bonemap_editor.setPreview(library, "no_such_clip", 0);
    r.settle();
    try expect(!bonemap_editor.ui.shown.previewing);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(rest), std.mem.sliceAsBytes(r.palette()));
}

test "bonemap editor: the map of a clip library is edited the same way, makes its file on the first save and the clips are baked with it" {
    const r = try Fx.open(1);
    var open = true;
    defer if (open) r.close();
    defer wipe(library_map_path);
    const head = r.jointNamed("head");
    try expect(turned(try r.clip(walk), r.model(), head, walk_time) > 1e-4);

    try r.pick("target", library);
    try expectEqualStrings(library_map_path, bonemap_editor.openPath());
    try expectEqual(@as(usize, 65), bonemap_editor.ui.shown.joints);
    try expectEqual(hum.Scheme.ue, bonemap_editor.ui.shown.scheme);
    try expectEqual(@as(usize, 0), bonemap_editor.problems().len);
    try expectEqualStrings("Head", bonemap_editor.jointOf(.head).?);
    try expect(!r.doc.bonemaps.onDisk(library_map_path));

    try r.role(.head);
    try r.click("clear");
    try expect(bonemap_editor.jointOf(.head) == null);
    try r.click("save");
    const disk = try readDisk(library_map_path);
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
    const again = try Fx.reopen(1);
    defer again.close();
    try expect(turned(try again.clip(walk), again.model(), again.jointNamed("head"), walk_time) < 1e-6);
}
