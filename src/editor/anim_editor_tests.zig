const anim = @import("../anim/anim.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const graph = @import("../anim/graph.zig");
const graph_text = @import("../anim/graph_text.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const skel2d = @import("../skel2d.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const transform = @import("../transform.zig");
const c = ig.c;
const anim_debug = @import("anim_debug.zig");
const anim_edit = @import("anim_edit.zig");
const anim_validate = @import("anim_validate.zig");
const AnimEditor = @import("AnimEditor.zig");
const Console = @import("console.zig").Console;
const doc_mod = @import("doc.zig");
const FieldRows = @import("FieldRows.zig");
const host_mod = @import("host.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Doc = doc_mod.Doc;
const Edit = anim_edit.Edit;
const Scratch = test_scratch.Scratch;

const skel2d_assets = "examples/skel2d/assets";
const dt = anim_debug.tick_seconds;

fn registry() scene.Registry {
    return scene.Registry.init(.{transform.Transform2D} ++ skel2d.components ++ anim.components);
}

const hero_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 3, .name = "hero", .components = .{
    \\            .Transform2D = .{},
    \\            .Skeleton2D = .{ .rig = "rig/hero.skel2d", .clips = "rig/hero.clips2d" },
    \\            .AnimGraph = .{ .asset = "rig/hero.animgraph" },
    \\        } },
    \\    },
    \\}
    \\
;

const Game = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    disk: scene.DiskSource,
    files: scene.LayeredSource,
    with_rig: bool,
    root: scene.data.Root = .source,
    link: ecs.RunLink,

    fn load(g: *Game, text: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        anim.install(&g.world, .{ .registry = &g.reg, .source = g.disk.source(), .root = g.root });
        if (g.with_rig) skel2d.install(&g.world, .{ .source = g.disk.source() });
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        g.loaded = try scene.loadBytes(&g.world, &g.prefabs, "scenes/t.scene", z, .{});
    }

    pub fn editorWorld(g: *Game) *ecs.World {
        return &g.world;
    }
    pub fn editorScene(g: *Game) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game, bytes: []const u8) void {
        g.loaded.deinit();
        g.world.deinit();
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
    }
    pub fn editorFiles(g: *Game) *scene.Source {
        return &g.files.first;
    }
};

const Rig = struct {
    game: *Game,
    doc: Doc,
    ctx: *c.ImGuiContext,
    con: Console,
    panel: AnimEditor,
    loaded: *RunAssets,

    fn open(o: struct { dir: []const u8, rig_root: ?[]const u8 = null }) !*Rig {
        return openIn(.{ .dir = o.dir, .game_dir = o.rig_root orelse o.dir, .with_rig = o.rig_root != null, .root = .source });
    }

    fn openIn(o: struct { dir: []const u8, game_dir: []const u8, with_rig: bool, root: scene.data.Root }) !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.game = try alloc.create(Game);
        errdefer alloc.destroy(r.game);
        r.game.disk = .{ .root = o.game_dir };
        r.game.with_rig = o.with_rig;
        r.game.root = o.root;
        r.loaded = try RunAssets.create(.{ .gpa = alloc });
        errdefer r.loaded.destroy();
        if (o.root == .assets) r.loaded.files.setRoot(o.game_dir);
        r.game.link = .{ .gpa = alloc, .assets = r.loaded };
        r.game.reg = registry();
        r.game.files = .{ .first = scene.Source.none, .second = r.game.disk.source() };
        r.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &r.game.reg, .source = r.game.files.source() });
        try r.game.load(if (o.with_rig) hero_scene else Doc.empty_scene);
        r.doc = Doc.init(alloc, host_mod.Host.from(Game, r.game), .{ .scene_path = "scenes/t.scene", .source_dir = o.dir, .console = &r.con });
        r.con = .{};
        r.panel = .{ .console = &r.con };
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1500, 1000);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        for (0..3) |_| r.frame();
        return r;
    }

    fn close(r: *Rig) void {
        r.panel.reset();
        c.igDestroyContext(r.ctx);
        r.doc.deinit();
        r.game.loaded.deinit();
        r.game.world.deinit();
        r.game.link.deinit();
        r.loaded.destroy();
        r.game.prefabs.deinit();
        alloc.destroy(r.game);
        alloc.destroy(r);
    }

    fn frame(r: *Rig) void {
        c.igNewFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(1500, 1000), 0);
        if (c.igBegin("Animation Graph Editor", null, c.ImGuiWindowFlags_NoSavedSettings)) r.panel.body(&r.doc);
        c.igEnd();
        c.igEndFrame();
    }

    fn settle(r: *Rig) void {
        r.frame();
        r.frame();
    }

    fn rectOf(r: *const @This(), key: []const u8) ![4]f32 {
        return r.panel.rect(key) orelse {
            log.err("the panel drew no widget called '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        };
    }

    fn click(r: *Rig, key: []const u8) !void {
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

    fn press(r: *Rig, key: c.ImGuiKey) void {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, false);
        r.settle();
    }

    fn typeIn(r: *Rig, key: []const u8, chars: [:0]const u8) !void {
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

    fn pick(r: *Rig, key: []const u8, option: []const u8) !void {
        try r.click(key);
        var buf: [96]u8 = undefined;
        try r.click(try std.mem.print(&buf, "opt:{s}", .{option}));
    }

    fn drag(r: *Rig, key: []const u8, dx: f32, dy: f32) !void {
        const q = try r.rectOf(key);
        const x = q[0] + q[2] * 0.5;
        const y = q[1] + q[3] * 0.5;
        c.ImGuiIO_AddMousePosEvent(ig.io(), x, y);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        for (1..5) |k| {
            const t = @as(f32, @floatFromInt(k)) / 4;
            c.ImGuiIO_AddMousePosEvent(ig.io(), x + dx * t, y + dy * t);
            r.settle();
        }
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn edit(r: *Rig) !Edit {
        return Edit.open(&r.doc, r.panel.openPath());
    }

    fn text(r: *Rig) ![]u8 {
        return (try r.edit()).text();
    }
};

fn canonical(source: [:0]const u8) ![]u8 {
    var store = scene.Store(graph.Graph).init(alloc, scene.Source.none);
    defer store.deinit();
    var diag: scene.Diag = .{};
    var g: graph.Graph = undefined;
    store.parseText("t.animgraph", source, &g, &diag) catch |err| {
        log.err("{s}\n", .{diag.message()});
        return err;
    };
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    try graph_text.write(&out.writer, &g);
    return out.toOwnedSlice();
}

const built_path = "anim/built.animgraph";

const built_by_hand: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .params = .{ .{ .name = "speed" }, .{ .name = "jump", .kind = .trigger } },
    \\    .nodes = .{
    \\        .{ .id = 1, .pos = .{ 400, 0 }, .kind = .{ .machine = .{ .entry = 5, .states = .{ 5, 7 }, .transitions = .{
    \\            .{ .from = 5, .to = 7, .duration = 0.25, .conditions = .{.{ .param = "speed", .op = .gt, .value = 0.5 }} },
    \\            .{ .from = 7, .to = 5, .conditions = .{.{ .param = "speed", .op = .lt, .value = 0.5 }} },
    \\        } } } },
    \\        .{ .id = 2, .pos = .{ 600, 0 }, .kind = .{ .layer = .{ .input = 1 } } },
    \\        .{ .id = 3, .pos = .{ 800, 0 }, .kind = .{ .output = .{ .layers = .{2} } } },
    \\        .{ .id = 4, .pos = .{ -200, 0 }, .kind = .{ .clip = .{ .clip = "Idle" } } },
    \\        .{ .id = 5, .kind = .{ .state = .{ .name = "idle", .motion = 4 } } },
    \\        .{ .id = 6, .pos = .{ -200, 80 }, .kind = .{ .clip = .{ .clip = "Walk" } } },
    \\        .{ .id = 7, .pos = .{ 0, 80 }, .kind = .{ .state = .{ .name = "move", .motion = 8 } } },
    \\        .{ .id = 8, .pos = .{ -200, 80 }, .kind = .{ .blend1d = .{ .param = "speed", .entries = .{ .{ .node = 6, .at = 0 }, .{ .node = 9, .at = 4 } } } } },
    \\        .{ .id = 9, .pos = .{ -400, 150 }, .kind = .{ .clip = .{ .clip = "Run" } } },
    \\    },
    \\    .output = 3,
    \\    .next_id = 10,
    \\}
;

const durations = [_]graph.ClipDuration{ .{ .name = "Idle", .duration = 2 }, .{ .name = "Walk", .duration = 1 }, .{ .name = "Run", .duration = 0.5 } };

fn speedAt(tick: usize) f32 {
    if (tick < 20) return 0;
    if (tick < 90) return 2;
    if (tick < 140) return 4;
    return 0.2;
}

test "editor: the graph editor builds a graph through its widgets, and the saved file runs like a hand-written one" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Rig.open(.{ .dir = s.path() });
    defer r.close();

    try r.click("new");
    try r.typeIn("new_name", built_path);
    try r.click("new_create");
    try expectEqualStrings(built_path, r.panel.openPath());

    try r.click("add_param");
    try r.typeIn("param_name:0", "speed");
    try r.click("add_param");
    try r.typeIn("param_name:1", "jump");
    try r.pick("param_kind:1", "trigger");

    try r.click("add_state");
    try r.typeIn("state_name", "idle");
    try r.typeIn("clip_name", "Idle");
    try r.click("add_state");
    try r.typeIn("state_name", "move");
    try r.typeIn("clip_name", "Walk");
    try r.pick("motion", "blend1d");
    try r.click("add_sample");
    try r.typeIn("sample_clip:1", "Run");
    try r.typeIn("sample_at:1", "4");

    try r.click("node:5");
    try r.click("add_transition");
    try r.click("node:7");
    try r.typeIn("trans_duration", "0.25");
    try r.click("add_cond");
    try r.typeIn("cond_value:0", "0.5");

    try r.click("node:7");
    try r.click("add_transition");
    try r.click("node:5");
    try r.click("add_cond");
    try r.pick("cond_op:0", "lt");
    try r.typeIn("cond_value:0", "0.5");

    try expectEqual(@as(usize, 0), r.panel.shown.errors);
    try expect((try r.edit()).dirty());
    try r.click("save");
    try expect(!(try r.edit()).dirty());

    const want = try canonical(built_by_hand);
    defer alloc.free(want);
    const saved = try s.read(built_path);
    defer fileio.alloc.free(saved);
    try expectEqualStrings(want, saved);

    const an = r.game.world.resource(anim.Anim).?;
    const from_file = try an.loadGraph(built_path);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var store = scene.Store(graph.Graph).init(alloc, scene.Source.none);
    defer store.deinit();
    var diag: scene.Diag = .{};
    var hand: graph.Graph = undefined;
    try store.parseText("hand.animgraph", built_by_hand, &hand, &diag);
    const by_hand = try graph.compile(arena.allocator(), "hand.animgraph", &hand, &diag);
    const b1 = try graph.Binding.fromDurations(alloc, from_file, &durations);
    defer b1.deinit(alloc);
    const b2 = try graph.Binding.fromDurations(alloc, by_hand, &durations);
    defer b2.deinit(alloc);
    var g1: graph.AnimGraph = .{};
    var g2: graph.AnimGraph = .{};
    var moved = false;
    var back = false;
    for (0..200) |tick| {
        g1.setFloat(from_file.param("speed").?, speedAt(tick));
        g2.setFloat(by_hand.param("speed").?, speedAt(tick));
        g1.step(from_file, b1, dt);
        g2.step(by_hand, b2, dt);
        try expect(std.mem.eql(u8, std.mem.asBytes(&g1.logic), std.mem.asBytes(&g2.logic)));
        try expectEqual(g1.view.leaf, g2.view.leaf);
        if (tick == 19) try expectEqual(@as(u8, 0), g1.logic.machines[0].cur);
        if (tick == 20) try expectEqual(@as(u8, 1), g1.logic.machines[0].next);
        if (tick == 89) {
            moved = g1.logic.machines[0].cur == 1 and g1.logic.machines[0].next == graph.none;
            try expectEqual(@as(f32, 0.5), g1.view.leaf[from_file.leafOfClip(9).?]);
        }
        if (tick == 199) back = g1.logic.machines[0].cur == 0;
    }
    try expect(moved and back);

    r.panel.setPreviewParam("speed", 2);
    r.panel.setPreviewTime(0.5);
    r.settle();
    try expect(r.panel.shown.running and !r.panel.shown.live);
    try expectEqual(@as(u32, 7), r.panel.shown.active);
    try expectEqual(@as(u32, 30), r.panel.shown.ticks);
    r.panel.setPreviewTime(0.1);
    r.settle();
    try expectEqual(@as(u32, 5), r.panel.shown.active);
    try expectEqual(@as(u32, 7), r.panel.shown.next);
    try expectEqual(@as(?usize, 0), r.panel.shown.transition);
    try std.testing.expectApproxEqAbs(@as(f32, 6 * dt / 0.25), r.panel.shown.progress, 1e-4);
}

test "editor: the graph editor moves a state and a 2D blend sample by dragging, each one undo step" {
    var s = try Scratch.init();
    defer s.deinit();
    const path = "anim/drag.animgraph";
    const r = try Rig.open(.{ .dir = s.path() });
    defer r.close();
    try anim_edit.createFile(&r.doc, path);
    r.panel.open(path);
    const e = try Edit.open(&r.doc, path);
    try e.addParam("x", .float);
    try e.addParam("y", .float);
    const st = try e.addState(1, "aim", .{ 0, 0 });
    r.settle();
    const depth = r.doc.undo_stack.items.len;

    try r.drag("node:5", 60, 40);
    try expectEqual(depth + 1, r.doc.undo_stack.items.len);
    var g = try e.value();
    try expectEqual([2]f32{ 60, 40 }, g.nodes[anim_edit.find(g, st).?].pos);
    try r.doc.undo();
    g = try e.value();
    try expectEqual([2]f32{ 0, 0 }, g.nodes[anim_edit.find(g, st).?].pos);
    try r.doc.redo();

    try r.click("node:5");
    try r.pick("motion", "blend2d");
    try r.click("add_sample");
    try r.click("add_sample");
    try r.typeIn("sample_x:1", "1");
    try r.typeIn("sample_y:2", "1");
    r.settle();
    try expectEqual(@as(usize, 3), r.panel.shown.weight_n);
    try expectEqual(@as(usize, 1), r.panel.shown.triangles);
    try expectEqual(@as(f32, 1), r.panel.shown.weights[0]);

    r.panel.setPreviewParam("x", 0.5);
    r.settle();
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), r.panel.shown.weights[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), r.panel.shown.weights[1], 1e-5);
    try expectEqual(@as(f32, 0), r.panel.shown.weights[2]);

    const before = try r.text();
    defer alloc.free(before);
    const count = r.doc.undo_stack.items.len;
    try r.drag("blend_point:2", 30, 0);
    try expectEqual(count + 1, r.doc.undo_stack.items.len);
    g = try e.value();
    const moved = g.nodes[anim_edit.find(g, 6).?].kind.blend2d.entries[2];
    try expect(moved.x > 0.05 and @abs(moved.y - 1) < 0.02);
    try r.doc.undo();
    const undone = try r.text();
    defer alloc.free(undone);
    try expectEqualStrings(before, undone);
}

const Step = struct {
    name: []const u8,
    run: *const fn (e: Edit) anyerror!void,
};

fn stepCheck(d: *Doc, e: Edit, st: Step, texts: *std.ArrayList([]u8)) !void {
    const before = try e.text();
    defer alloc.free(before);
    const depth = d.undo_stack.items.len;
    st.run(e) catch |err| {
        log.err("edit '{s}' failed: {s}\n", .{ st.name, @errorName(err) });
        return err;
    };
    const after = try e.text();
    errdefer alloc.free(after);
    if (std.mem.eql(u8, before, after)) {
        log.err("edit '{s}' changed nothing\n", .{st.name});
        return error.TestUnexpectedResult;
    }
    if (d.undo_stack.items.len != depth + 1) {
        log.err("edit '{s}' made {d} undo steps, want 1\n", .{ st.name, d.undo_stack.items.len - depth });
        return error.TestUnexpectedResult;
    }
    try d.undo();
    const undone = try e.text();
    defer alloc.free(undone);
    expectEqualStrings(before, undone) catch |err| {
        log.err("undo of '{s}' did not give the bytes back\n", .{st.name});
        return err;
    };
    try d.redo();
    const redone = try e.text();
    defer alloc.free(redone);
    expectEqualStrings(after, redone) catch |err| {
        log.err("redo of '{s}' did not give the bytes back\n", .{st.name});
        return err;
    };
    var diag: scene.Diag = .{};
    var store = scene.Store(graph.Graph).init(alloc, scene.Source.none);
    defer store.deinit();
    var again: graph.Graph = undefined;
    const z = try scene.dupeZ(alloc, after);
    defer alloc.free(z);
    try store.parseText("again.animgraph", z, &again, &diag);
    var out: std.Io.Writer.Allocating = .init(alloc);
    defer out.deinit();
    try graph_text.write(&out.writer, &again);
    try expectEqualStrings(after, out.written());
    try texts.append(alloc, after);
}

const steps = struct {
    fn addParam(e: Edit) !void {
        try e.addParam("speed", .float);
    }
    fn addParam2(e: Edit) !void {
        try e.addParam("go", .bool);
    }
    fn addParam3(e: Edit) !void {
        try e.addParam("spare", .int);
    }
    fn setParam(e: Edit) !void {
        try e.setParam(1, .trigger, 0);
    }
    fn setDefault(e: Edit) !void {
        try e.setParam(0, .float, 1.5);
    }
    fn addStates(e: Edit) !void {
        _ = try e.addState(1, "idle", .{ 0, 0 });
    }
    fn addState2(e: Edit) !void {
        _ = try e.addState(1, "run", .{ 0, 80 });
    }
    fn addState3(e: Edit) !void {
        _ = try e.addState(1, "fall", .{ 0, 160 });
    }
    fn renameState(e: Edit) !void {
        try e.renameState(7, "move");
    }
    fn moveNode(e: Edit) !void {
        try e.moveNode(7, .{ 220, 35.5 });
    }
    fn comment(e: Edit) !void {
        try e.setComment(7, "covers 4 m/s");
    }
    fn group(e: Edit) !void {
        try e.setGroup(7, "locomotion");
    }
    fn entry(e: Edit) !void {
        try e.setEntry(1, 7);
    }
    fn clip(e: Edit) !void {
        try e.setClip(4, .{ .clip = "Idle", .speed = 1.25, .loop = false, .sync = "loco", .events = &.{.{ .t = 0.5, .name = "step" }} });
    }
    fn toBlend1(e: Edit) !void {
        try e.setMotionKind(7, .blend1d);
    }
    fn blendParam(e: Edit) !void {
        try e.addParam("turn", .float);
    }
    fn addSample(e: Edit) !void {
        _ = try e.addSample(10, "Run", 4, 0);
    }
    fn moveSample(e: Edit) !void {
        try e.moveSample(10, 1, 5.4, 0);
    }
    fn toBlend2(e: Edit) !void {
        try e.setMotionKind(7, .blend2d);
    }
    fn blendParams(e: Edit) !void {
        try e.setBlendParams(12, "turn", "speed");
    }
    fn addSample2(e: Edit) !void {
        _ = try e.addSample(12, "Strafe", 1, 1);
    }
    fn moveSample2(e: Edit) !void {
        try e.moveSample(12, 2, -1, 0.5);
    }
    fn removeSample(e: Edit) !void {
        try e.removeSample(12, 2);
    }
    fn transition(e: Edit) !void {
        _ = try e.addTransition(1, 5, 7);
    }
    fn transitionAny(e: Edit) !void {
        _ = try e.addTransition(1, null, 9);
    }
    fn setTransition(e: Edit) !void {
        try e.setTransition(1, 0, .{ .from = 5, .to = 7, .duration = 0.35, .exit_time = 0.9, .priority = 2, .ease = .smooth, .conditions = &.{ .{ .param = "speed", .op = .gt, .value = 0.1 }, .{ .param = "go", .op = .fired } } });
    }
    fn renameParam(e: Edit) !void {
        try e.renameParam(0, "velocity");
    }
    fn removeTransition(e: Edit) !void {
        try e.removeTransition(1, 1);
    }
    fn nest(e: Edit) !void {
        try e.setMotionKind(9, .machine);
    }
    fn nestedState(e: Edit) !void {
        _ = try e.addState(15, "land", .{ 0, 80 });
    }
    fn toClip(e: Edit) !void {
        try e.setMotionKind(7, .clip);
    }
    fn addMask(e: Edit) !void {
        try e.addMask("upper");
    }
    fn maskJoint(e: Edit) !void {
        try e.setMaskJoint(.{ .index = 0, .joint = "Spine", .on = true });
    }
    fn maskJoint2(e: Edit) !void {
        try e.setMaskJoint(.{ .index = 0, .joint = "Head", .on = true });
    }
    fn maskJointOff(e: Edit) !void {
        try e.setMaskJoint(.{ .index = 0, .joint = "Spine", .on = false });
    }
    fn maskChildren(e: Edit) !void {
        try e.setMaskChildren(.{ .index = 0, .with_children = false });
    }
    fn addLayer(e: Edit) !void {
        _ = try e.addLayer();
    }
    fn setLayer(e: Edit) !void {
        try e.setLayer(19, .{ .input = 0, .weight = 0.75, .weight_param = "velocity", .mask = "upper", .additive = true });
    }
    fn renameMask(e: Edit) !void {
        try e.renameMask(0, "torso");
    }
    fn moveLayer(e: Edit) !void {
        try e.moveLayer(.{ .id = 19, .up = true });
    }
    fn removeLayer(e: Edit) !void {
        try e.removeLayer(19);
    }
    fn removeMask(e: Edit) !void {
        try e.removeMask(0);
    }
    fn removeParam(e: Edit) !void {
        try e.removeParam(2);
    }
    fn deleteState(e: Edit) !void {
        try e.deleteState(7);
    }
};

test "editor: the graph editor undoes and redoes every kind of edit to the same file bytes" {
    var s = try Scratch.init();
    defer s.deinit();
    const path = "anim/undo.animgraph";
    const r = try Rig.open(.{ .dir = s.path() });
    defer r.close();
    try anim_edit.createFile(&r.doc, path);
    const e = try Edit.open(&r.doc, path);
    const start = try e.text();
    defer alloc.free(start);
    var texts: std.ArrayList([]u8) = .empty;
    defer {
        for (texts.items) |t| alloc.free(t);
        texts.deinit(alloc);
    }
    const all = [_]Step{
        .{ .name = "add a float parameter", .run = steps.addParam },
        .{ .name = "add a bool parameter", .run = steps.addParam2 },
        .{ .name = "add an int parameter", .run = steps.addParam3 },
        .{ .name = "change a parameter's kind", .run = steps.setParam },
        .{ .name = "change a parameter's default", .run = steps.setDefault },
        .{ .name = "add the first state", .run = steps.addStates },
        .{ .name = "add a second state", .run = steps.addState2 },
        .{ .name = "add a third state", .run = steps.addState3 },
        .{ .name = "rename a state", .run = steps.renameState },
        .{ .name = "move a state", .run = steps.moveNode },
        .{ .name = "comment a state", .run = steps.comment },
        .{ .name = "group a state", .run = steps.group },
        .{ .name = "set the entry state", .run = steps.entry },
        .{ .name = "edit a clip, its events and sync group", .run = steps.clip },
        .{ .name = "turn a clip into a 1D blend", .run = steps.toBlend1 },
        .{ .name = "add a second float parameter", .run = steps.blendParam },
        .{ .name = "add a blend sample", .run = steps.addSample },
        .{ .name = "move a 1D blend sample", .run = steps.moveSample },
        .{ .name = "turn a 1D blend into a 2D blend", .run = steps.toBlend2 },
        .{ .name = "set the blend parameters", .run = steps.blendParams },
        .{ .name = "add a 2D blend sample", .run = steps.addSample2 },
        .{ .name = "move a 2D blend sample", .run = steps.moveSample2 },
        .{ .name = "remove a blend sample", .run = steps.removeSample },
        .{ .name = "add a transition", .run = steps.transition },
        .{ .name = "add a transition from any state", .run = steps.transitionAny },
        .{ .name = "edit a transition and its conditions", .run = steps.setTransition },
        .{ .name = "rename a parameter that is in use", .run = steps.renameParam },
        .{ .name = "remove a transition", .run = steps.removeTransition },
        .{ .name = "turn a clip into a nested machine", .run = steps.nest },
        .{ .name = "add a state to the nested machine", .run = steps.nestedState },
        .{ .name = "turn a blend back into a clip", .run = steps.toClip },
        .{ .name = "add a mask", .run = steps.addMask },
        .{ .name = "put a joint in a mask", .run = steps.maskJoint },
        .{ .name = "put a second joint in a mask", .run = steps.maskJoint2 },
        .{ .name = "take a joint out of a mask", .run = steps.maskJointOff },
        .{ .name = "set a mask to its joints alone", .run = steps.maskChildren },
        .{ .name = "add a layer", .run = steps.addLayer },
        .{ .name = "edit a layer", .run = steps.setLayer },
        .{ .name = "rename a mask that is in use", .run = steps.renameMask },
        .{ .name = "move a layer", .run = steps.moveLayer },
        .{ .name = "remove a layer", .run = steps.removeLayer },
        .{ .name = "remove a mask", .run = steps.removeMask },
        .{ .name = "remove a parameter", .run = steps.removeParam },
        .{ .name = "delete a state and its transitions", .run = steps.deleteState },
    };
    for (all) |st| try stepCheck(&r.doc, e, st, &texts);

    try expect(std.mem.find(u8, texts.items[26], "\"speed\"") == null);
    try expect(std.mem.find(u8, texts.items[38], "\"upper\"") == null);
    const last = try e.addState(1, "late", .{ 0, 0 });
    try expect(last > 20);
    try r.doc.undo();

    var i = all.len;
    while (i > 0) {
        i -= 1;
        try r.doc.undo();
        const now = try e.text();
        defer alloc.free(now);
        try expectEqualStrings(if (i == 0) start else texts.items[i - 1], now);
    }
    try expect(!r.doc.canUndo());
    for (all, 0..) |_, k| {
        try r.doc.redo();
        const now = try e.text();
        defer alloc.free(now);
        try expectEqualStrings(texts.items[k], now);
    }

    try r.doc.play();
    r.doc.stop();
    const kept = try e.text();
    defer alloc.free(kept);
    try expectEqualStrings(texts.items[all.len - 1], kept);
    try expect(e.dirty());
    try r.doc.undo();
    const back = try e.text();
    defer alloc.free(back);
    try expectEqualStrings(texts.items[all.len - 2], back);
}

const crafted: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .params = .{
    \\        .{ .name = "speed" },
    \\        .{ .name = "armed", .kind = .bool },
    \\        .{ .name = "jump", .kind = .trigger },
    \\    },
    \\    .nodes = .{
    \\        .{ .id = 1, .kind = .{ .clip = .{ .clip = "Idle" } } },
    \\        .{ .id = 2, .kind = .{ .state = .{ .name = "hub", .motion = 1 } } },
    \\        .{ .id = 3, .kind = .{ .clip = .{ .clip = "Run" } } },
    \\        .{ .id = 4, .kind = .{ .state = .{ .name = "island", .motion = 3 } } },
    \\        .{ .id = 5, .kind = .{ .clip = .{ .clip = "A" } } },
    \\        .{ .id = 6, .kind = .{ .state = .{ .name = "a", .motion = 5 } } },
    \\        .{ .id = 7, .kind = .{ .clip = .{ .clip = "Loose" } } },
    \\        .{ .id = 20, .kind = .{ .machine = .{ .entry = 2, .states = .{ 2, 4, 6 }, .transitions = .{
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 1 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 2 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 3 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 4 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 5 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 6 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 7 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 8 }} },
    \\            .{ .from = 2, .to = 6, .conditions = .{.{ .param = "speed", .op = .gt, .value = 9 }} },
    \\            .{ .from = 6, .to = 99, .conditions = .{.{ .param = "ghost", .op = .gt }} },
    \\            .{ .from = 6, .to = 2, .conditions = .{ .{ .param = "armed", .op = .gt, .value = 1 }, .{ .param = "speed", .op = .fired } } },
    \\            .{ .from = 4, .to = 2, .conditions = .{.{ .param = "jump", .op = .is_true }} },
    \\        } } } },
    \\        .{ .id = 21, .kind = .{ .layer = .{ .input = 20 } } },
    \\        .{ .id = 22, .kind = .{ .output = .{ .layers = .{21} } } },
    \\    },
    \\    .output = 22,
    \\}
;

fn expectProblem(report: *const anim_validate.Report, kind: anim_validate.Kind, node: u32, transition: ?usize, needle: []const u8) !void {
    for (report.items.items) |p| {
        if (p.kind == kind and p.node == node and p.transition == transition and std.mem.find(u8, p.text, needle) != null) return;
    }
    log.err("no {s} problem on node {d} that says '{s}'. The report:\n", .{ @tagName(kind), node, needle });
    for (report.items.items) |p| log.err("  {s} node {d}: {s}\n", .{ @tagName(p.kind), p.node, p.text });
    return error.TestUnexpectedResult;
}

test "editor: the graph editor reports each kind of problem of a crafted graph, and none for the example graphs" {
    var s = try Scratch.init();
    defer s.deinit();
    const path = "anim/crafted.animgraph";
    try s.write(path, crafted);
    const r = try Rig.open(.{ .dir = s.path() });
    defer r.close();
    r.panel.open(path);
    r.settle();
    const report = &r.panel.report.?;
    try expectProblem(report, .unreachable_state, 4, null, "'island'");
    try expectProblem(report, .missing_state, 20, 9, "node 99, which does not exist");
    try expectProblem(report, .undeclared_param, 20, 9, "'ghost'");
    try expectProblem(report, .wrong_type, 20, 10, "'gt' compares a number, 'armed' is a bool");
    try expectProblem(report, .wrong_type, 20, 10, "'fired' needs a trigger, 'speed' is a float");
    try expectProblem(report, .wrong_type, 20, 11, "use 'fired'");
    try expectProblem(report, .transition_explosion, 2, null, "9 transitions out of it, more than 8");
    try expectProblem(report, .unused_node, 7, null, "clip 'Loose'");
    try expectProblem(report, .invalid, 0, null, "the game cannot load this graph");
    try expectEqual(@as(usize, 1), report.count(.unreachable_state));
    try expectEqual(@as(usize, 1), report.count(.transition_explosion));
    try expectEqual(@as(usize, 1), report.count(.unused_node));
    try expectEqual(report.items.items.len, r.panel.shown.problems);
    try expect(!r.panel.shown.running);

    var buf: [32]u8 = undefined;
    for (report.items.items, 0..) |p, i| if (p.kind == .missing_state) {
        try r.click(try std.mem.print(&buf, "problem:{d}", .{i}));
        break;
    };
    try expectEqual(AnimEditor.Sel{ .transition = .{ .machine = 20, .index = 9 } }, r.panel.sel);
    try expect(r.panel.rect("trans_duration") != null);

    const e = try r.edit();
    try e.removeTransition(20, 8);
    r.settle();
    try expectEqual(@as(usize, 0), r.panel.report.?.count(.transition_explosion));
    s.remove(path);

    var store = scene.Store(graph.Graph).init(alloc, scene.Source.none);
    defer store.deinit();
    for ([_][:0]const u8{ "examples/anim3d/anim/character.animgraph", "examples/anim3d/anim/idle_only.animgraph", "examples/hero3d/anim/hero.animgraph", "examples/skel2d/assets/rig/hero.animgraph" }) |file| {
        const bytes = fileio.readFile(file) orelse return error.TestUnexpectedResult;
        defer fileio.alloc.free(bytes);
        const z = try scene.dupeZ(alloc, bytes);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        var g: graph.Graph = undefined;
        try store.parseText(file, z, &g, &diag);
        var rep = anim_validate.check(alloc, file, &g);
        defer rep.deinit();
        if (rep.items.items.len != 0) {
            for (rep.items.items) |p| log.err("{s}: {s}\n", .{ file, p.text });
            return error.TestUnexpectedResult;
        }
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        try graph_text.write(&out.writer, &g);
        try expectEqualStrings(bytes, out.written());
    }
}

test "editor: the graph editor edits and previews the graph of a 2D rig with the rig's clips and bones" {
    var s = try Scratch.init();
    defer s.deinit();
    const path = "rig/hero.animgraph";
    const r = try Rig.open(.{ .dir = s.path(), .rig_root = skel2d_assets });
    defer r.close();
    r.settle();
    try expectEqualStrings(path, r.panel.openPath());
    const original = fileio.readFile(skel2d_assets ++ "/" ++ path) orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(original);
    const opened = try r.text();
    defer alloc.free(opened);
    try expectEqualStrings(original, opened);
    try expectEqual(@as(usize, 0), r.panel.shown.problems);

    try expect(r.panel.shown.running);
    try expectEqual(@as(u32, 3), r.panel.shown.active);
    r.panel.setPreviewParam("speed", 1);
    r.panel.setPreviewTime(1);
    r.settle();
    try expectEqual(@as(u32, 4), r.panel.shown.active);
    try expectEqual(@as(u32, 0), r.panel.shown.next);
    try expectEqual(@as(u32, 60), r.panel.shown.ticks);

    const w = r.doc.world();
    const hero = r.doc.entity(3).?;
    const an = w.resource(anim.Anim).?;
    const cg = try an.loadGraph(path);
    const loaded = try w.resource(skel2d.Assets).?.load("rig/hero.skel2d", "rig/hero.clips2d");
    var durs: [8]graph.ClipDuration = undefined;
    for (loaded.clips.?.clips, 0..) |cl, i| durs[i] = .{ .name = cl.name, .duration = cl.duration };
    const binding = try graph.Binding.fromDurations(alloc, cg, durs[0..loaded.clips.?.clips.len]);
    defer binding.deinit(alloc);
    var sim: graph.AnimGraph = w.get(graph.AnimGraph, hero).?.*;
    sim.rt = .{};
    sim.setFloat(cg.param("speed").?, 1);
    for (0..60) |_| sim.step(cg, binding, dt);
    try expect(std.mem.eql(u8, std.mem.asBytes(&sim.logic), std.mem.asBytes(&r.panel.preview.sim.logic)));

    try r.click("mask:0");
    try expect(r.panel.rect("mask_joint:arm_r_up") != null);
    try expect(r.panel.rect("mask_joint:leg_l_lo") != null);
    try r.click("mask_joint:head");
    const g = try (try r.edit()).value();
    try expectEqual(@as(usize, 2), g.masks[0].joints.len);
    try expectEqualStrings("head", g.masks[0].joints[1]);

    try r.click("node:3");
    try r.pick("clip_pick", "wave");
    try expectEqualStrings("wave", g.nodes[anim_edit.find(g, 1).?].kind.clip.clip);

    try r.click("save");
    const saved = try s.read(path);
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".joints = .{ \"arm_r_up\", \"head\" }") != null);
    const z = try scene.dupeZ(alloc, saved);
    defer alloc.free(z);
    const again = try canonical(z);
    defer alloc.free(again);
    try expectEqualStrings(saved, again);
    try expect(!r.doc.isDataDirty(path));
}

test "editor: the graph editor saves a graph of a game that keeps its graphs in the asset folder where the game reads it" {
    var s = try Scratch.init();
    defer s.deinit();
    const path = "anim/kept.animgraph";
    var ab: [64]u8 = undefined;
    const assets_dir = try std.mem.print(&ab, "{s}/assets", .{s.path()});
    const start = try canonical(built_by_hand);
    defer alloc.free(start);
    try s.write("assets/" ++ path, start);

    const r = try Rig.openIn(.{ .dir = s.path(), .game_dir = assets_dir, .with_rig = false, .root = .assets });
    defer r.close();
    r.panel.open(path);
    r.settle();
    try expectEqualStrings(path, r.panel.openPath());
    try (try r.edit()).addParam("extra", .float);
    r.settle();
    const want = try r.text();
    defer alloc.free(want);
    try expect(!std.mem.eql(u8, start, want));
    try r.click("save");
    try expect(!(try r.edit()).dirty());

    const read = r.game.disk.source().read(alloc, path) orelse return error.TestUnexpectedResult;
    defer alloc.free(read);
    try expectEqualStrings(want, read);
    try std.testing.expectError(error.TestUnexpectedResult, s.read(path));
    const cg = try r.game.world.resource(anim.Anim).?.loadGraph(path);
    try expect(cg.param("extra") != null);
}

const ClipList = struct {
    n: usize = 0,
    missing: usize = 0,
    set: *const skel2d.CompiledClips,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const s: *ClipList = @ptrCast(@alignCast(ctx));
        s.n += 1;
        if (s.set.find(choice.name) == null) s.missing += 1;
    }
};

test "editor: the clips a Skeleton2D picks from are the clips of its clip file" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Rig.open(.{ .dir = s.path(), .rig_root = skel2d_assets });
    defer r.close();
    const w = r.doc.world();
    const e = r.doc.entity(3).?;
    const loaded = try w.resource(skel2d.Assets).?.load("rig/hero.skel2d", "rig/hero.clips2d");
    const set = loaded.clips.?;
    const req = scene.pick.Request.of(r.doc.reg, w, e, "Skeleton2D", "clip").?;
    var list: ClipList = .{ .set = set };
    try expectEqual(scene.pick.Answer.listed, req.choices(.{ .ctx = &list, .add = ClipList.add }));
    try expectEqual(set.clips.len, list.n);
    try expectEqual(@as(usize, 0), list.missing);
    try expect(list.n > 0);
    try expectEqual(@as(?bool, false), req.accepts("moonwalk"));
    try expect(set.find("moonwalk") == null);
}

test "editor: a click on the body of a Skeleton2D picks it, and it shows no point" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Rig.open(.{ .dir = s.path(), .rig_root = skel2d_assets });
    defer r.close();
    const shapes = r.doc.shapesOf(r.doc.entity(3).?);
    try expectEqual(@as(usize, 1), shapes.len);
    try expectEqual(host_mod.ShapeKind.sprite, shapes.slice()[0].kind);
    const body = shapes.slice()[0].bounds();
    try expect(body.size.x > 8 and body.size.y > 8);

    var items: std.ArrayList(Doc.Item) = .empty;
    defer items.deinit(alloc);
    try r.doc.list(&items);
    var hits: std.ArrayList(Doc.Hit) = .empty;
    defer hits.deinit(alloc);
    try r.doc.pick(.{ .items = items.items, .at = body.center(), .slack = 0, .out = &hits });
    try expectEqual(@as(usize, 1), hits.items.len);
    try expectEqual(@as(u32, 3), hits.items[0].sid);
    try r.doc.pick(.{ .items = items.items, .at = body.end().add(.{ .x = 4, .y = 4 }), .slack = 0, .out = &hits });
    try expectEqual(@as(usize, 0), hits.items.len);
}

test "editor: the Inspector knows the rig and clip files of a Skeleton2D and the picker lists them" {
    var s = try Scratch.init();
    defer s.deinit();
    const r = try Rig.open(.{ .dir = s.path(), .rig_root = skel2d_assets });
    defer r.close();
    r.doc.opts.source_dir = skel2d_assets;
    const rig_ext: scene.Hint = .{ .exts = &.{".skel2d"} };
    const clips_ext: scene.Hint = .{ .exts = &.{".clips2d"} };
    try expectEqual(FieldRows.DataNote.ok, FieldRows.dataNote(&r.doc, &r.loaded.files, &rig_ext, "rig/hero.skel2d"));
    try expectEqual(FieldRows.DataNote.ok, FieldRows.dataNote(&r.doc, &r.loaded.files, &clips_ext, "rig/hero.clips2d"));
    try expectEqual(FieldRows.DataNote.wrong_ext, FieldRows.dataNote(&r.doc, &r.loaded.files, &rig_ext, "rig/hero.clips2d"));
    try expectEqual(FieldRows.DataNote.wrong_ext, FieldRows.dataNote(&r.doc, &r.loaded.files, &clips_ext, "rig/hero.png"));

    var listed: std.ArrayList([]u8) = .empty;
    defer {
        for (listed.items) |p| alloc.free(p);
        listed.deinit(alloc);
    }
    r.doc.listDataFiles(&listed);
    var rigs: usize = 0;
    var clips: usize = 0;
    for (listed.items) |p| {
        if (std.mem.endsWith(u8, p, ".skel2d")) rigs += 1;
        if (std.mem.endsWith(u8, p, ".clips2d")) clips += 1;
    }
    try expect(rigs > 0 and clips > 0);
}
