const anim = @import("../anim/anim.zig");
const app = @import("../app.zig");
const audio = @import("../audio.zig");
const behaviour = @import("../behaviour.zig");
const camera2d = @import("../camera2d/camera2d.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const lights2d = @import("../lights2d.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const nav2d = @import("../nav2d/nav2d.zig");
const physics2d = @import("../physics2d/physics2d.zig");
const profiler = @import("../profiler.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const sprite2d = @import("../sprite2d.zig");
const sprite_anim = @import("../anim/sprite_anim.zig");
const state = @import("state.zig");
const std = @import("std");
const test_scratch = @import("../test_scratch.zig");
const timer = @import("../timer.zig");
const transform = @import("../transform.zig");
const value = @import("../anim/value.zig");
const widgets = @import("widgets.zig");
const c = ig.c;
const builtin = @import("builtin");
const doc_mod = @import("doc.zig");
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");
const fields = @import("fields.zig");
const host_mod = @import("host.zig");
const NewComponent = @import("NewComponent.zig");
const Restart = @import("Restart.zig");
const shortcuts = @import("shortcuts.zig");

const alloc = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Entity = ecs.Entity;
const Scratch = test_scratch.Scratch;
const focus = @import("focus.zig");
const Vec2 = m.Vec2;
const Transform2D = transform.Transform2D;
const Tween = anim.Tween;

const tick: f32 = 1.0 / 60.0;

const Lamp = struct {
    /// How much light it gives, in lux.
    energy: f32 = 1,
    tint: m.Color = .white,
    offset: Vec2 = .{},
    on: bool = true,
    label: []const u8 = "",
};

const Stop = struct {
    wait: f32 = 1.5,
    loop: bool = true,
    name: []const u8 = "",
};

const Route = struct {
    stops: []const Stop = &.{},
};

fn registry() scene.Registry {
    return scene.Registry.init(.{ Transform2D, Lamp, Route, camera2d.Camera2D, camera2d.CameraFollow2D, nav2d.NavAgent2D, physics2d.Body2D } ++ sprite2d.components ++ lights2d.components ++ anim.components ++ audio.components ++ behaviour.components);
}

const hero_sheet: [:0]const u8 =
    \\.{ .version = 1, .fps = 12, .grid = .{ .frame = .{ 16, 16 }, .columns = 4, .rows = 2 }, .clips = .{
    \\    .{ .name = "walk", .row = 0 },
    \\    .{ .name = "walk_left", .row = 0, .flip_x = true },
    \\    .{ .name = "hit", .row = 1, .count = 3, .mode = .once, .events = .{ .{ .frame = 1, .name = "strike" }, .{ .frame = 2, .name = "strike" } } },
    \\} }
;

const fall_timeline: [:0]const u8 =
    \\.{ .version = 1, .duration = 1, .events = .{ .{ .t = 0.5, .name = "land" } } }
;

const Act = enum { use, jump };
const controls: input.ActionMap(Act) = .{};
const action_views = [_]input.Actions.View{controls.view()};

const box_prefab: [:0]const u8 =
    \\.{ .version = 1, .components = .{ .Transform2D = .{}, .Lamp = .{ .energy = 4 } } }
;

const lens_prefab: [:0]const u8 =
    \\.{ .version = 1, .components = .{ .Transform2D = .{ .pos = .{ 300, 80 } }, .Camera2D = .{} } }
;

const other_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{ .{ .id = 1, .name = "solo", .components = .{ .Transform2D = .{} } } } }
;

const signals_scene: [:0]const u8 =
    \\.{ .version = 1, .entities = .{ .{ .id = 1, .name = "solo", .components = .{ .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .send = .{ .name = "door_opened" } }, .{ .send = .{ .name = "seed_eaten" } } } } } } } }, .{ .id = 2, .prefab = "prefabs/bell.scene" } } }
;

const bell_prefab: [:0]const u8 =
    \\.{ .version = 1, .components = .{ .Transform2D = .{}, .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .send = .{ .name = "bell_rung" } }, .{ .send = .{ .name = "seed_eaten" } } } } } } } }
;

const chime_prefab: [:0]const u8 =
    \\.{ .version = 1, .components = .{ .Transform2D = .{}, .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .send = .{ .name = "box_broken" } } } } } } } }
;

const files = [_]scene.EmbeddedFile{
    .{ .path = "scenes/signals.scene", .bytes = signals_scene },
    .{ .path = "prefabs/chime.scene", .bytes = chime_prefab },
    .{ .path = "prefabs/bell.scene", .bytes = bell_prefab },
    .{ .path = "scenes/third.scene", .bytes = other_scene },
    .{ .path = "anim/hero.anim2d", .bytes = hero_sheet },
    .{ .path = "anim/fall.timeline", .bytes = fall_timeline },
    .{ .path = "prefabs/box.scene", .bytes = box_prefab },
    .{ .path = "prefabs/lens.scene", .bytes = lens_prefab },
    .{ .path = "scenes/other.scene", .bytes = other_scene },
};
const source: scene.EmbeddedSource = .{ .files = &files };

const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "hub", .components = .{ .Transform2D = .{} } },
    \\        .{ .id = 2, .name = "lamp", .components = .{ .Transform2D = .{ .pos = .{ 30, 10 } }, .Lamp = .{ .energy = 7 } } },
    \\        .{ .id = 3, .name = "driver", .components = .{} },
    \\        .{ .id = 4, .name = "bare", .components = .{} },
    \\        .{ .id = 5, .name = "hero", .components = .{
    \\            .Transform2D = .{},
    \\            .Sprite2D = .{},
    \\            .SpriteAnimator2D = .{ .sheet = "anim/hero.anim2d", .clip = "walk" },
    \\        } },
    \\        .{ .id = 6, .name = "cam", .components = .{ .Camera2D = .{}, .CameraFollow2D = .{ .target = 1 } } },
    \\        .{ .id = 7, .name = "dusk", .components = .{ .CanvasModulate = .{} } },
    \\        .{ .id = 8, .name = "walker", .components = .{ .Transform2D = .{ .pos = .{ 40, 40 } }, .NavAgent2D = .{} } },
    \\        .{ .id = 9, .name = "drone", .components = .{ .AudioSource = .{ .asset = "sfx/drone.wav", .mixer = .{ .effects = .{ .{ .reverb = .{ .on = true, .room = 0.55, .damping = 0.6, .wet = 0.08, .dry = 1 } }, .{ .custom = .{ .on = true, .effect = .{ .Echo = .{ .feedback = 0.4 } } } }, .none, .none } } } } },
    \\        .{ .id = 10, .name = "pit", .components = .{ .OnStart = .{ .rules = .{ .{ .actions = .{ .{ .game = .{ .Fall = .{ .depth = 3, .into = "lava" } } } } } } } } },
    \\    },
    \\}
    \\
;

const GivePoints = struct {
    pub const scene_hints = .{ .from = .{ .pick = .component } };

    points: u32 = 1,
    from: []const u8 = "",

    pub fn run(a: *const GivePoints, r: *behaviour.Run) void {
        if (a.points == 0) r.fail("GivePoints", "it gives no points");
    }
};

const Game = struct {
    world: ecs.World,
    reg: scene.Registry,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    files: scene.LayeredSource,
    gx: *gfx.Gfx,
    run_assets: *RunAssets,
    link: ecs.RunLink,

    fn load(g: *Game, text: []const u8) !void {
        g.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        anim.install(&g.world, .{ .registry = &g.reg, .source = source.source() });
        sprite2d.install(&g.world);
        camera2d.install(&g.world, .{});
        nav2d.install(&g.world, .{});
        behaviour.install(&g.world, .{ .prefabs = &g.prefabs });
        g.world.insertResource(input.Actions{ .maps = &action_views });
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(&g.world, &g.prefabs, "scenes/t.scene", z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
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
    scratch: Scratch,
    game: *Game,
    ed: *Editor,
    ctx: *c.ImGuiContext,
    toolbar: bool,
    toolbar_left: f32,
    views: bool,

    fn open() !*Rig {
        audio.registerEffect(Echo);
        behaviour.registerAction(GivePoints);
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.scratch = try Scratch.init();
        errdefer r.scratch.deinit();
        try r.start();
        return r;
    }

    fn start(r: *Rig) !void {
        r.toolbar = false;
        r.toolbar_left = 720;
        r.views = false;
        r.game = try alloc.create(Game);
        errdefer alloc.destroy(r.game);
        r.game.reg = registry();
        r.game.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        r.game.run_assets = try RunAssets.create(.{ .gpa = alloc });
        r.game.link = .{ .gpa = alloc, .gfx = r.game.gx, .assets = r.game.run_assets };
        r.game.files = .{ .first = scene.Source.none, .second = source.source() };
        r.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &r.game.reg, .source = r.game.files.source() });
        r.game.prefabs.quiet = true;
        try r.game.load(scene_text);
        r.ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(Game, r.game), .scene_path = "scenes/t.scene", .source_dir = r.scratch.path() }, .gfx = r.game.gx, .assets = r.game.run_assets });
        r.ed.dpi_override = 1;
        r.ed.doc = doc_mod.Doc.init(alloc, r.ed.opts.boundHost(), .{ .scene_path = "scenes/t.scene", .source_dir = r.scratch.path(), .console = &r.ed.console });
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1400, 1600);
        io.*.DeltaTime = tick;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        io.*.ConfigMacOSXBehaviors = false;
        io.*.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard;
        r.settle();
    }

    fn restart(r: *Rig) !void {
        r.stop();
        try r.start();
        r.ed.workspace.keepIn(r.scratch.path());
        r.ed.workspace.restore(r.ed);
        r.settle();
    }

    fn close(r: *Rig) void {
        r.stop();
        r.scratch.deinit();
        alloc.destroy(r);
    }

    fn stop(r: *Rig) void {
        c.igDestroyContext(r.ctx);
        r.ed.workspace.deinit(alloc);
        r.ed.restart.deinit(alloc);
        r.ed.doc.deinit();
        r.ed.assets.deinit(alloc);
        r.ed.items.deinit(alloc);
        r.ed.tabs.deinit(alloc);
        r.game.loaded.deinit();
        r.game.world.deinit();
        r.game.link.deinit();
        r.game.run_assets.destroy();
        r.game.gx.destroy();
        r.game.prefabs.deinit();
        alloc.destroy(r.game);
        r.ed.destroy();
    }

    fn frame(r: *Rig) void {
        const ed = r.ed;
        c.igNewFrame();
        ed.tabs.applyRequests(ed);
        ed.closeIdleEdit();
        ed.tabs.applyRequests(ed);
        ed.unsaved.draw(ed);
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        ed.shortcuts();
        ed.mainMenu();
        ed.pathDialog();
        ed.new_component.draw(ed);
        ed.restart.draw(ed);
        c.igSetNextWindowPos(ig.v2(700, 24), 0);
        c.igSetNextWindowSize(ig.v2(500, 600), 0);
        ed.hierarchy.draw(ed);
        c.igSetNextWindowPos(ig.v2(0, 24), 0);
        c.igSetNextWindowSize(ig.v2(700, 1576), 0);
        ed.inspector.draw(ed);
        if (r.toolbar) {
            c.igSetNextWindowPos(ig.v2(r.toolbar_left, 0), 0);
            c.igSetNextWindowSize(ig.v2(1400 - r.toolbar_left, 400), 0);
            if (c.igBegin("##toolbar", null, c.ImGuiWindowFlags_NoTitleBar)) ed.toolbar();
            c.igEnd();
        }
        if (r.views) {
            c.igSetNextWindowPos(ig.v2(720, 700), 0);
            c.igSetNextWindowSize(ig.v2(320, 300), 0);
            ed.viewport.sceneView(ed);
            c.igSetNextWindowPos(ig.v2(1060, 700), 0);
            c.igSetNextWindowSize(ig.v2(320, 300), 0);
            ed.viewport.gameView(ed);
        }
        c.igEndFrame();
    }

    fn settle(r: *Rig) void {
        for (0..3) |_| r.frame();
    }

    fn select(r: *Rig, sid: u32) void {
        r.ed.doc.select(sid);
        r.settle();
    }

    fn world(r: *Rig) *ecs.World {
        return r.ed.doc.world();
    }

    fn entity(r: *Rig, sid: u32) Entity {
        return r.ed.doc.entity(sid).?;
    }

    fn has(r: *const Rig, key: []const u8) bool {
        return r.ed.inspector.marks.rect(key) != null;
    }

    fn clickAt(r: *Rig, x: f32, y: f32) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), x, y);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    fn click(r: *Rig, key: []const u8) !void {
        return r.clickIn(&r.ed.inspector.marks, key);
    }

    fn clickIn(r: *Rig, marks: *const widgets.State, key: []const u8) !void {
        r.frame();
        const q = marks.rect(key) orelse {
            log.err("no widget called '{s}' was drawn\n", .{key});
            return error.TestUnexpectedResult;
        };
        r.clickAt(q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
    }

    fn answer(r: *Rig, button: []const u8) !void {
        r.settle();
        try r.clickIn(&r.ed.unsaved.buttons, button);
        r.settle();
    }

    fn dialogOpen(r: *Rig) bool {
        return r.ed.unsaved.buttons.rect("save") != null;
    }

    fn clickMenu(r: *Rig, key: []const u8) !void {
        r.settle();
        const q = r.ed.menu_marks.rect(key) orelse {
            log.err("the menus drew no entry called '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        };
        r.clickAt(q[0] + @min(q[2] * 0.5, 12), q[1] + q[3] * 0.5);
    }

    fn inMenus(r: *Rig, key: []const u8) bool {
        r.frame();
        return r.ed.menu_marks.rect(key) != null;
    }

    fn chord(r: *Rig, key: c.ImGuiKey) void {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
        r.press(key);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
        r.settle();
    }

    fn hover(r: *Rig, key: []const u8) !void {
        r.frame();
        const q = r.ed.inspector.marks.rect(key) orelse {
            log.err("the Inspector drew no widget called '{s}'\n", .{key});
            return error.TestUnexpectedResult;
        };
        c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + q[2] * 0.5, q[1] + q[3] * 0.5);
        r.settle();
    }

    fn typeText(r: *Rig, chars: [:0]const u8) void {
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        r.settle();
    }

    fn typeInto(r: *Rig, key: []const u8, chars: [:0]const u8) !void {
        r.frame();
        const q = r.ed.inspector.marks.rect(key) orelse {
            log.err("no widget called '{s}' was drawn\n", .{key});
            return error.TestUnexpectedResult;
        };
        c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + 12, q[1] + q[3] * 0.5);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
        r.settle();
        r.typeText(chars);
        r.press(c.ImGuiKey_Enter);
    }

    fn press(r: *Rig, key: c.ImGuiKey) void {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddKeyEvent(ig.io(), key, false);
        r.settle();
    }

    fn notes(r: *Rig, sid: u32, comp: []const u8) scene.Notes {
        const reg = r.ed.doc.reg;
        const i = reg.find(comp).?;
        const e = r.entity(sid);
        var out: scene.Notes = .{};
        fields.notesOf(&reg.entries[i], r.world(), e, &out);
        fields.pickNotes(.{ .reg = reg, .w = r.world(), .e = e, .en = &reg.entries[i], .bytes = r.world().componentBytes(e, reg.ids[i]).?, .out = &out });
        fields.needNotes(.{ .reg = reg, .w = r.world(), .en = &reg.entries[i], .out = &out });
        return out;
    }

    fn request(r: *Rig, sid: u32, comp: []const u8, path: []const u8) scene.pick.Request {
        return scene.pick.Request.of(r.ed.doc.reg, r.world(), r.entity(sid), comp, path).?;
    }
};

fn problem(n: *const scene.Notes, needle: []const u8) bool {
    for (n.all()) |*row| if (!row.ok and std.mem.find(u8, row.message(), needle) != null) return true;
    return false;
}

fn problems(n: *const scene.Notes) usize {
    var k: usize = 0;
    for (n.all()) |*row| if (!row.ok) {
        k += 1;
    };
    return k;
}

const Names = struct {
    list: std.ArrayList([]u8) = .empty,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const s: *Names = @ptrCast(@alignCast(ctx));
        s.list.append(alloc, alloc.dupe(u8, choice.name) catch @panic("oom")) catch @panic("oom");
    }

    fn of(req: *const scene.pick.Request) !Names {
        var s: Names = .{};
        errdefer s.deinit();
        try expectEqual(scene.pick.Answer.listed, req.choices(.{ .ctx = &s, .add = add }));
        return s;
    }

    fn has(s: *const Names, name: []const u8) bool {
        for (s.list.items) |n| if (std.mem.eql(u8, n, name)) return true;
        return false;
    }

    fn deinit(s: *Names) void {
        for (s.list.items) |n| alloc.free(n);
        s.list.deinit(alloc);
    }
};

const Echo = struct {
    feedback: f32 = 0.5,
    tail: f32 = 0,

    pub const scene_skip = .{"tail"};

    pub fn process(e: *Echo, block: []f32, o: audio.ProcessOptions) void {
        _ = o;
        for (block) |*x| {
            e.tail = x.* + e.tail * e.feedback;
            x.* = e.tail;
        }
    }
};

fn tweenOf(r: *Rig) *Tween {
    return r.world().get(Tween, r.entity(3)).?;
}

fn energy(r: *Rig) f32 {
    return r.world().get(Lamp, r.entity(2)).?.energy;
}

test "editor: the Add component list filters, groups the game's own first, and keeps entries where they are" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(4);
    r.clickAt(r.ed.inspector.add_button.x, r.ed.inspector.add_button.y);
    const lamp = r.ed.inspector.marks.rect("add:Lamp") orelse return error.TestUnexpectedResult;
    const transform_rect = r.ed.inspector.marks.rect("add:Transform2D") orelse return error.TestUnexpectedResult;
    const tween = r.ed.inspector.marks.rect("add:Tween") orelse return error.TestUnexpectedResult;
    try expect(lamp[1] < tween[1]);
    try expect(tween[1] < transform_rect[1]);

    r.typeText("lam");
    try expect(r.has("add:Lamp"));
    try expect(!r.has("add:Tween") and !r.has("add:Transform2D"));
    try r.click("add:Lamp");
    try expect(r.world().has(Lamp, r.entity(4)));

    r.clickAt(r.ed.inspector.add_button.x, r.ed.inspector.add_button.y);
    const lamp_after = r.ed.inspector.marks.rect("add:Lamp") orelse return error.TestUnexpectedResult;
    const tween_after = r.ed.inspector.marks.rect("add:Tween") orelse return error.TestUnexpectedResult;
    try expectEqual(lamp[1], lamp_after[1]);
    try expectEqual(tween[1], tween_after[1]);
    const before = try doc.sceneBytes();
    defer alloc.free(before);
    try r.click("add:Lamp");
    const after = try doc.sceneBytes();
    defer alloc.free(after);
    try expectEqualStrings(before, after);
}

test "editor: hovering a field's name in the Inspector shows its doc comment, for a built-in component and for the game's" {
    const r = try Rig.open();
    defer r.close();
    r.select(2);
    try r.hover("label:Transform2D.pos");
    try expectEqualStrings("The position in pixels, y down.", r.ed.inspector.marks.tooltip());
    try r.hover("label:Lamp.energy");
    try expectEqualStrings("How much light it gives, in lux.", r.ed.inspector.marks.tooltip());
    try r.hover("label:Lamp.on");
    try expectEqualStrings("", r.ed.inspector.marks.tooltip());
}

test "editor: a Tween added in the Inspector picks its target and its path from lists, takes the field's kind in one undo step, and runs" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(3);
    const tween_entry = doc.reg.find("Tween").?;
    r.clickAt(r.ed.inspector.add_button.x, r.ed.inspector.add_button.y);
    try expect(r.ed.inspector.add_option[tween_entry].x > 0);
    r.clickAt(r.ed.inspector.add_option[tween_entry].x, r.ed.inspector.add_option[tween_entry].y);
    try expect(r.world().has(Tween, r.entity(3)));
    {
        const n = r.notes(3, "Tween");
        try expect(problem(&n, "no path: pick the field to animate"));
    }

    try r.click("entity:Tween.target");
    try expect(r.has("opt:lamp  #2") and r.has("opt:hub  #1") and r.has("opt:hero  #5"));
    try expect(!r.has("opt:bare  #4"));
    try r.click("opt:lamp  #2");
    try expect(tweenOf(r).target.eql(r.entity(2)));

    try r.click("pick:Tween.path");
    try expect(r.has("opt:Transform2D.pos") and r.has("opt:Transform2D.pos.x") and r.has("opt:Lamp.energy") and r.has("opt:Lamp.tint.a"));
    try expect(!r.has("opt:Sprite2D.z") and !r.has("opt:Lamp.label"));
    r.typeText("form2D.pos");
    try expect(!r.has("opt:Lamp.energy"));
    const before_pick = try doc.sceneBytes();
    defer alloc.free(before_pick);
    try r.click("opt:Transform2D.pos");
    try expectEqualStrings("Transform2D.pos", tweenOf(r).path);
    try expectEqual(anim.Value{ .vec2 = Vec2.v(30, 10) }, tweenOf(r).to);
    const after_pick = try doc.sceneBytes();
    defer alloc.free(after_pick);
    try doc.undo();
    try expectEqualStrings("", tweenOf(r).path);
    try expectEqual(anim.Value{ .float = 0 }, tweenOf(r).to);
    {
        const text = try doc.sceneBytes();
        defer alloc.free(text);
        try expectEqualStrings(before_pick, text);
    }
    try doc.redo();
    {
        const text = try doc.sceneBytes();
        defer alloc.free(text);
        try expectEqualStrings(after_pick, text);
    }
    r.settle();

    try r.click("variant:Tween.to");
    try expect(r.has("opt:vec2") and !r.has("opt:float") and !r.has("opt:int") and !r.has("opt:color"));
    r.press(c.ImGuiKey_Escape);

    try r.click("pick:Tween.path");
    r.typeText("Lamp.en");
    try r.click("opt:Lamp.energy");
    try expectEqualStrings("Lamp.energy", tweenOf(r).path);
    try expectEqual(anim.Value{ .float = 7 }, tweenOf(r).to);
    try r.click("variant:Tween.to");
    try expect(r.has("opt:float") and r.has("opt:int") and !r.has("opt:vec2"));
    r.press(c.ImGuiKey_Escape);

    try doc.setField(3, "Tween", "to", anim.Value{ .float = 2 });
    try doc.setField(3, "Tween", "duration", @as(f32, 0.5));
    {
        const n = r.notes(3, "Tween");
        try expectEqual(@as(usize, 0), problems(&n));
        try expectEqualStrings("Lamp.energy is a float field", n.all()[0].message());
    }

    try doc.play();
    for (0..15) |_| r.world().update(tick);
    try expect(energy(r) < 7 and energy(r) > 2);
    for (0..15) |_| r.world().update(tick);
    try expectEqual(@as(f32, 2), energy(r));
    doc.stop();
    try expectEqual(@as(f32, 7), energy(r));
    try expectEqualStrings("Lamp.energy", tweenOf(r).path);
}

test "editor: a Tween whose value is not the field's kind, whose path names nothing or whose target lacks the component says so in the Inspector, with the text the failed tween leaves" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{3}, .comp = "Tween" });
    try doc.setField(3, "Tween", "target", r.entity(2));
    try doc.setField(3, "Tween", "path", "Transform2D.pos");
    try doc.setField(3, "Tween", "duration", @as(f32, 0.5));
    var mismatch: [200]u8 = undefined;
    var mismatch_len: usize = 0;
    {
        const n = r.notes(3, "Tween");
        try expect(n.all()[0].ok);
        try expectEqualStrings("Transform2D.pos is a vec2 field", n.all()[0].message());
        try expectEqual(@as(usize, 1), problems(&n));
        try expectEqualStrings("anim: 'Transform2D.pos' is a vec2 field, but the value is a float", n.all()[1].message());
        mismatch_len = n.all()[1].message().len;
        @memcpy(mismatch[0..mismatch_len], n.all()[1].message());
    }
    try doc.play();
    r.world().update(tick);
    var failed: usize = 0;
    var cursor: ecs.Events(anim.Event).Cursor = .{};
    for (r.world().resource(ecs.Events(anim.Event)).?.read(&cursor)) |ev| {
        if (ev.kind != .tween_failed) continue;
        failed += 1;
        try expectEqualStrings(mismatch[0..mismatch_len], ev.name);
    }
    try expectEqual(@as(usize, 1), failed);
    r.world().update(tick);
    try expectEqual(Vec2.v(30, 10), r.world().get(Transform2D, r.entity(2)).?.pos);
    var left: usize = 0;
    var q = r.world().query(.{Tween}).chunks();
    while (q.next()) |ch| left += ch.entities().len;
    try expectEqual(@as(usize, 0), left);
    doc.stop();

    try doc.setField(3, "Tween", "path", "Lamp.nope");
    {
        const n = r.notes(3, "Tween");
        try expect(problem(&n, "anim: 'Lamp.nope': Lamp has no field 'nope' (fields: energy, tint, offset, on, label)"));
    }
    try doc.setField(3, "Tween", "path", "Lamp.label");
    {
        const n = r.notes(3, "Tween");
        try expect(problem(&n, "is a string field, which cannot be animated"));
    }
    try doc.setField(3, "Tween", "path", "Sprite2D.z");
    try doc.setField(3, "Tween", "to", anim.Value{ .int = 3 });
    {
        const n = r.notes(3, "Tween");
        try expectEqual(@as(usize, 1), problems(&n));
        try expect(problem(&n, "target: lamp has no Sprite2D"));
    }
    try doc.setField(3, "Tween", "target", Entity.null_entity);
    {
        const n = r.notes(3, "Tween");
        try expect(problem(&n, "no target"));
    }
}

const PathCount = struct {
    n: usize = 0,
    fn add(ctx: *anyopaque, _: []const u8, _: anim.Slot) void {
        const s: *PathCount = @ptrCast(@alignCast(ctx));
        s.n += 1;
    }
};

test "editor: the path list of a Tween is what its target can run: every listed path resolves on a component the target has, and with no target it is every animatable field" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    const reg = doc.reg;
    try doc.addComponent(.{ .ids = &.{3}, .comp = "Tween" });

    var every: PathCount = .{};
    for (0..reg.entries.len) |i| value.animatableFields(reg, i, .{ .ctx = &every, .add = PathCount.add });
    {
        const req = r.request(3, "Tween", "path");
        var all = try Names.of(&req);
        defer all.deinit();
        try expectEqual(every.n, all.list.items.len);
        try expect(all.has("Sprite2D.z") and all.has("Lamp.energy") and all.has("Tween.duration"));
        try expectEqual(@as(?bool, false), req.accepts("Lamp.label"));
        try expectEqual(@as(?bool, false), req.accepts("Lamp"));
    }

    try doc.setField(3, "Tween", "target", r.entity(2));
    const req = r.request(3, "Tween", "path");
    var listed = try Names.of(&req);
    defer listed.deinit();
    var own: PathCount = .{};
    for ([_][]const u8{ "Transform2D", "Lamp" }) |comp| value.animatableFields(reg, reg.find(comp).?, .{ .ctx = &own, .add = PathCount.add });
    try expectEqual(own.n, listed.list.items.len);
    const an = r.world().resource(anim.Anim).?;
    for (listed.list.items) |path| {
        var diag: scene.Diag = .{};
        const slot = try value.resolve(reg, path, &diag);
        try expect(r.world().componentBytes(r.entity(2), slot.comp) != null);
        var cmd = r.world().commands();
        try an.tween(.{ .cmd = &cmd, .target = r.entity(2), .path = path, .to = .of(slot.read(r.world().componentBytes(r.entity(2), slot.comp).?)), .seconds = 0.1 });
    }
    try expectEqual(@as(?bool, false), req.accepts("Sprite2D.z"));
    try expectEqual(@as(?bool, false), req.accepts("Lamp.nope"));

    try doc.setField(3, "Tween", "path", "Lamp.tint");
    {
        const k = r.request(3, "Tween", "to");
        var names = try Names.of(&k);
        defer names.deinit();
        try expectEqual(@as(usize, 1), names.list.items.len);
        try expectEqualStrings("color", names.list.items[0]);
        for (std.meta.tags(anim.Value.Kind)) |kind| {
            const fits = anim.Value.zero(kind).coerce(.color) != null;
            try expectEqual(@as(?bool, fits), k.accepts(@tagName(kind)));
        }
    }
    try doc.setField(3, "Tween", "path", "Lamp.energy");
    {
        const k = r.request(3, "Tween", "to");
        for (std.meta.tags(anim.Value.Kind)) |kind| {
            const fits = anim.Value.zero(kind).coerce(.float) != null;
            try expectEqual(@as(?bool, fits), k.accepts(@tagName(kind)));
        }
    }
    try doc.setField(3, "Tween", "path", "Lamp.nope");
    try expectEqual(@as(?bool, null), r.request(3, "Tween", "to").accepts("float"));
}

test "editor: the clips and variants of a SpriteAnimator2D are the sheet's, and a variant the sheet lacks is noted" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    const sheet = try r.world().resource(anim.Anim).?.loadSheet("anim/hero.anim2d");

    const clip_req = r.request(5, "SpriteAnimator2D", "clip");
    var clips = try Names.of(&clip_req);
    defer clips.deinit();
    try expectEqual(sheet.clips.len, clips.list.items.len);
    for (clips.list.items) |name| try expectEqualStrings(name, sprite_anim.resolve(sheet, name, "").?.name);
    try expectEqual(@as(?bool, false), clip_req.accepts("run"));
    try expect(sprite_anim.resolve(sheet, "run", "") == null);

    const variant_req = r.request(5, "SpriteAnimator2D", "variant");
    var variants = try Names.of(&variant_req);
    defer variants.deinit();
    try expectEqual(@as(usize, 1), variants.list.items.len);
    try expectEqualStrings("left", variants.list.items[0]);
    try expectEqualStrings("walk_left", sprite_anim.resolve(sheet, "walk", "left").?.name);
    try expectEqual(@as(?bool, false), variant_req.accepts("up"));
    try expectEqualStrings("walk", sprite_anim.resolve(sheet, "walk", "up").?.name);

    r.select(5);
    try r.click("pick:SpriteAnimator2D.variant");
    try expect(r.has("opt:left") and !r.has("opt:walk"));
    try r.click("opt:left");
    try expectEqualStrings("left", try doc.getString(5, "SpriteAnimator2D", "variant"));
    {
        const n = r.notes(5, "SpriteAnimator2D");
        try expectEqual(@as(usize, 0), problems(&n));
    }
    try doc.setField(5, "SpriteAnimator2D", "variant", "up");
    {
        const n = r.notes(5, "SpriteAnimator2D");
        try expect(problem(&n, "variant: the clip has no variant 'up', so it plays without one"));
    }
    try doc.setField(5, "SpriteAnimator2D", "clip", "run");
    {
        const n = r.notes(5, "SpriteAnimator2D");
        try expect(problem(&n, "no clip 'run' in this sheet"));
    }
    try doc.setField(5, "SpriteAnimator2D", "sheet", "anim/hero.timeline");
    const sheet_field = fields.locate(&doc.reg.entries[doc.reg.find("SpriteAnimator2D").?].fields, "sheet").?.field;
    try expect(!sheet_field.hint.extFits("anim/hero.timeline") and sheet_field.hint.extFits("anim/hero.anim2d"));
    var eb: [64]u8 = undefined;
    try expectEqualStrings("not a .anim2d file", FieldRows.extNote(&sheet_field.hint, &eb));
}

fn extsOf(reg: *const scene.Registry, comp: []const u8, field: []const u8) []const []const u8 {
    return fields.locate(&reg.entries[reg.find(comp).?].fields, field).?.field.hint.exts;
}

test "editor: the files of a TimelinePlayer, an AnimGraph and a SpriteAnimator2D are picked by their extension" {
    const reg = registry();
    try expectEqualStrings(".timeline", extsOf(&reg, "TimelinePlayer", "asset")[0]);
    try expectEqualStrings(".animgraph", extsOf(&reg, "AnimGraph", "asset")[0]);
    try expectEqualStrings(".anim2d", extsOf(&reg, "SpriteAnimator2D", "sheet")[0]);
    const two: scene.Hint = .{ .exts = &.{ ".glb", ".gltf" } };
    try expect(two.extFits("a/b.gltf") and two.extFits("b.glb") and !two.extFits("b.glb.png"));
    var eb: [64]u8 = undefined;
    try expectEqualStrings("not a .glb or .gltf file", FieldRows.extNote(&two, &eb));
}

const graph_path = "tools/enginex/templates/2d/src/render.zon";

test "editor: the layers and the composite pass of a 2D component are the render graph's, a camera's layer mask has a checkbox per layer, and names the graph lacks are noted" {
    const r = try Rig.open();
    defer r.close();
    const gx = r.game.gx;
    try expect(gx.graphHost() == null);
    const doc = &r.ed.doc;

    try expectEqual(@as(?bool, null), r.request(5, "Sprite2D", "layer").accepts("world"));
    try doc.setField(5, "Sprite2D", "layer", "wrld");
    {
        const n = r.notes(5, "Sprite2D");
        try expectEqual(@as(usize, 0), problems(&n));
    }
    try doc.setField(5, "Sprite2D", "layer", "world");

    try expect(gx.setupHeadless(.{ .name = "render.zon", .path = graph_path }));
    const plan = &gx.graphHost().?.plan;

    for ([_][]const u8{ "layer", "normal_layer" }) |field| {
        const req = r.request(5, "Sprite2D", field);
        var layers = try Names.of(&req);
        defer layers.deinit();
        try expectEqual(plan.layers.len, layers.list.items.len);
        for (layers.list.items) |name| try expect(gx.tryLayer(name, 0) != null);
        try expectEqual(@as(?bool, false), req.accepts("wrld"));
        try expect(gx.tryLayer("wrld", 0) == null);
    }
    r.select(5);
    try r.click("pick:Sprite2D.layer");
    try expect(r.has("opt:world") and r.has("opt:normals") and r.has("opt:hud"));
    try r.click("opt:hud");
    try expectEqualStrings("hud", r.world().get(sprite2d.Sprite2D, r.entity(5)).?.layer);
    try doc.setField(5, "Sprite2D", "layer", "wrld");
    try doc.setField(5, "Sprite2D", "normal_layer", "bumps");
    {
        const n = r.notes(5, "Sprite2D");
        try expectEqual(@as(usize, 2), problems(&n));
        try expect(problem(&n, "layer: the render graph has no layer 'wrld'"));
        try expect(problem(&n, "normal_layer: the render graph has no layer 'bumps'"));
    }

    const pass_req = r.request(7, "CanvasModulate", "pass");
    var passes = try Names.of(&pass_req);
    defer passes.deinit();
    try expectEqual(@as(usize, 1), passes.list.items.len);
    for (plan.passes) |p| {
        var nb: [96]u8 = undefined;
        const u = gx.uniform(try std.mem.print(&nb, "{s}.modulate", .{p.name}));
        const takes = if (u) |handle| (if (gx.setUniform(handle, m.Color.white)) |_| true else |_| false) else |_| false;
        try expectEqual(takes, passes.has(p.name));
    }
    try doc.setField(7, "CanvasModulate", "pass", "look");
    {
        const n = r.notes(7, "CanvasModulate");
        try expect(problem(&n, "pass: the render graph has no 'builtin:composite' pass called 'look'"));
    }

    var bits: Names = .{};
    defer bits.deinit();
    try expectEqual(scene.pick.Answer.listed, scene.pick.Table.bitNames(r.world(), "render_layers", .{ .ctx = &bits, .add = Names.add }));
    try expectEqual(plan.layers.len, bits.list.items.len);
    for (bits.list.items, 0..) |name, i| try expectEqual(@as(?u8, @intCast(i)), plan.layerIndex(name));
    r.select(6);
    try r.click("bits:Camera2D.mask");
    try r.click("bits-none");
    try r.click("bit:2");
    const cam = r.world().get(camera2d.Camera2D, r.entity(6)).?;
    try expectEqual(@as(u32, 1) << @intCast(plan.layerIndex("hud").?), cam.mask);
    try r.click("bit:0");
    try expectEqual(@as(u32, 0b101), cam.mask);
    var sb: [96]u8 = undefined;
    const names = [_][]const u8{ bits.list.items[0], bits.list.items[1], bits.list.items[2] };
    try expectEqualStrings("world, hud", FieldRows.bitsSummary(&names, 32, cam.mask, &sb));
    r.press(c.ImGuiKey_Escape);
}

test "editor: a camera's output is one of the brain's, and its CameraFollow2D target an entity with a Transform2D" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    const brain = r.world().resource(camera2d.CameraBrain2D).?;
    _ = brain.addOutput(m.Rect.r(0.5, 0, 0.5, 1)).?;

    const req = r.request(6, "Camera2D", "output");
    var outputs = try Names.of(&req);
    defer outputs.deinit();
    try expectEqual(@as(usize, brain.output_count), outputs.list.items.len);
    for (0..4) |i| {
        var nb: [8]u8 = undefined;
        try expectEqual(@as(?bool, i < brain.output_count), req.accepts(try std.mem.print(&nb, "{d}", .{i})));
    }
    r.select(6);
    try r.click("pick:Camera2D.output");
    try expect(r.has("opt:0") and r.has("opt:1") and !r.has("opt:2"));
    try r.click("opt:1");
    try expectEqual(@as(u8, 1), r.world().get(camera2d.Camera2D, r.entity(6)).?.output);
    try doc.setField(6, "Camera2D", "output", @as(u8, 3));
    {
        const n = r.notes(6, "Camera2D");
        try expect(problem(&n, "output: the camera brain has no output 3"));
    }

    const follow = r.request(6, "CameraFollow2D", "target");
    for (r.ed.items.items) |it| try expectEqual(r.world().has(Transform2D, it.e), follow.entityAccepted(it.e));
    try r.click("entity:CameraFollow2D.target");
    try expect(r.has("opt:hub  #1") and r.has("opt:lamp  #2") and r.has("opt:hero  #5"));
    try expect(!r.has("opt:bare  #4") and !r.has("opt:cam  #6") and !r.has("opt:dusk  #7"));
    try r.click("opt:lamp  #2");
    try expect(r.world().get(camera2d.CameraFollow2D, r.entity(6)).?.target.eql(r.entity(2)));
    {
        const n = r.notes(6, "CameraFollow2D");
        try expectEqual(@as(usize, 0), problems(&n));
    }
    try doc.setField(6, "CameraFollow2D", "target", r.entity(7));
    {
        const n = r.notes(6, "CameraFollow2D");
        try expect(problem(&n, "target: dusk has no Transform2D"));
    }
}

test "editor: a NavAgent2D's goal is picked in the Inspector: a variant, then an entity with a Transform2D, and an entity without one is noted" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(8);
    try r.click("variant:NavAgent2D.goal");
    try expect(r.has("opt:none") and r.has("opt:point") and r.has("opt:entity"));
    try r.click("opt:entity");
    try expectEqual(nav2d.NavAgent2D.Goal{ .entity = Entity.null_entity }, r.world().get(nav2d.NavAgent2D, r.entity(8)).?.goal);
    try r.click("entity:NavAgent2D.goal");
    try expect(r.has("opt:hub  #1") and r.has("opt:lamp  #2") and r.has("opt:hero  #5"));
    try expect(!r.has("opt:bare  #4") and !r.has("opt:cam  #6") and !r.has("opt:dusk  #7"));
    try r.click("opt:lamp  #2");
    try expectEqual(nav2d.NavAgent2D.Goal{ .entity = r.entity(2) }, r.world().get(nav2d.NavAgent2D, r.entity(8)).?.goal);
    {
        const n = r.notes(8, "NavAgent2D");
        try expectEqual(@as(usize, 0), problems(&n));
    }
    try doc.setField(8, "NavAgent2D", "goal", nav2d.NavAgent2D.Goal{ .entity = r.entity(7) });
    {
        const n = r.notes(8, "NavAgent2D");
        try expect(problem(&n, "goal: dusk has no Transform2D"));
    }
}

test "editor: a light mask is a checkbox per bit, with the names the game gave the bits" {
    const reg = registry();
    const r = try Rig.open();
    defer r.close();
    scene.pick.Table.of(r.world()).nameBits(lights2d.light_bits, &.{ "world", "player", "", "ui" });
    r.select(5);
    try r.click("group:Lighting");
    try r.click("bits:Sprite2D.light_layers");
    for (0..8) |bit| {
        var kb: [16]u8 = undefined;
        try expect(r.has(try std.mem.print(&kb, "bit:{d}", .{bit})));
    }
    try expect(!r.has("bit:8"));
    try r.click("bit:1");
    try r.click("bit:2");
    try r.click("bit:3");
    const sprite = r.world().get(sprite2d.Sprite2D, r.entity(5)).?;
    try expectEqual(@as(u8, 0b1110), sprite.light_layers);
    var sb: [96]u8 = undefined;
    try expectEqualStrings("player, bit 2, ui", FieldRows.bitsSummary(&.{ "world", "player", "", "ui" }, 8, sprite.light_layers, &sb));
    try r.click("bits-all");
    try expectEqual(@as(u8, 255), sprite.light_layers);
    try expectEqualStrings("all", FieldRows.bitsSummary(&.{}, 8, 255, &sb));
    try expectEqualStrings("none", FieldRows.bitsSummary(&.{}, 8, 0, &sb));
    r.press(c.ImGuiKey_Escape);

    const light_field = fields.locate(&reg.entries[reg.find("PointLight2D").?].fields, "light_mask").?.field;
    try expectEqualStrings(lights2d.light_bits, light_field.hint.bits.?);
    const shadow_field = fields.locate(&reg.entries[reg.find("LightOccluder2D").?].fields, "shadow_layers").?.field;
    try expectEqualStrings(lights2d.shadow_bits, shadow_field.hint.bits.?);
}

test "editor: an angle typed into the Inspector is saved in degrees as typed, and undo takes it back" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(1);
    try expect(r.has("num:Transform2D.rot_deg"));
    try expect(!r.has("num:Transform2D.rot"));

    r.frame();
    const q = r.ed.inspector.marks.rect("num:Transform2D.rot_deg").?;
    c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + 12, q[1] + q[3] * 0.5);
    r.settle();
    c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
    r.settle();
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
    c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
    r.settle();
    r.typeText("450");
    r.press(c.ImGuiKey_Enter);

    try expectEqual(@as(f32, 450), try doc.getField(f32, 1, "Transform2D", "rot_deg"));
    try std.testing.expectApproxEqAbs(std.math.degreesToRadians(@as(f32, 450)), r.world().get(Transform2D, r.entity(1)).?.rot, 1e-5);
    {
        const text = try doc.sceneBytes();
        defer alloc.free(text);
        try expect(std.mem.find(u8, text, ".Transform2D = .{ .rot_deg = 450 }") != null);
        try expect(std.mem.find(u8, text, ".rot = ") == null);
    }
    try doc.undo();
    {
        const text = try doc.sceneBytes();
        defer alloc.free(text);
        try expect(std.mem.find(u8, text, "rot_deg") == null);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 0), r.world().get(Transform2D, r.entity(1)).?.rot, 1e-6);
}

test "editor: code that turned an entity shows its angle in the Inspector and saves it in degrees" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.world().get(Transform2D, r.entity(2)).?.rot = std.math.degreesToRadians(@as(f32, 30));
    r.select(2);
    r.settle();
    try expectEqual(@as(f32, 30), r.world().get(Transform2D, r.entity(2)).?.rot_deg);
    try doc.setField(2, "Lamp", "energy", @as(f32, 3));
    const text = try doc.sceneBytes();
    defer alloc.free(text);
    try expect(std.mem.find(u8, text, ".pos = .{ 30, 10 }, .rot_deg = 30") != null);
}

test "editor: the Inspector edits the parameters of a custom effect in an AudioSource chain, saves them and undoes the edit" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(9);
    const key = "num:AudioSource.mixer.effects[1].effect.Echo.feedback";
    try r.click("list:AudioSource.mixer.effects");
    r.settle();
    try expect(r.has("type:AudioSource.mixer.effects[1].effect"));
    try expect(r.has(key));

    r.frame();
    const q = r.ed.inspector.marks.rect(key).?;
    c.ImGuiIO_AddMousePosEvent(ig.io(), q[0] + 12, q[1] + q[3] * 0.5);
    r.settle();
    c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, true);
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
    r.settle();
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
    c.ImGuiIO_AddKeyEvent(ig.io(), c.ImGuiMod_Ctrl, false);
    r.settle();
    r.press(c.ImGuiKey_Backspace);
    r.typeText("0.7");
    r.press(c.ImGuiKey_Enter);
    r.settle();

    const src = r.world().get(audio.AudioSource, r.entity(9)).?;
    const echo: *const Echo = @ptrCast(@alignCast(src.mixer.effects[1].custom.effect.params.?));
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), echo.feedback, 1e-6);
    {
        const text = try doc.sceneBytes();
        defer alloc.free(text);
        try expect(std.mem.find(u8, text, ".effect = .{ .Echo = .{ .feedback = 0.7 } }") != null);
    }
    try doc.undo();
    {
        const text = try doc.sceneBytes();
        defer alloc.free(text);
        try expect(std.mem.find(u8, text, ".effect = .{ .Echo = .{ .feedback = 0.4 } }") != null);
    }
}

test "editor: a component that needs an install call or a partner component says so in the Inspector, and the note goes when the game has it" {
    const r = try Rig.open();
    defer r.close();
    try expectEqual(@as(usize, 0), problems(&r.notes(8, "NavAgent2D")));

    try r.ed.doc.addComponent(.{ .ids = &.{4}, .comp = "Body2D" });
    r.select(4);
    const body = r.notes(4, "Body2D");
    try expect(problem(&body, "needs physics2d.install"));
    try expect(problem(&body, "needs a Collider2D, which this game has not registered"));
    try expectEqual(@as(usize, 2), problems(&body));

    const reg = r.ed.doc.reg;
    var offered: scene.Notes = .{};
    fields.needNotes(.{ .reg = reg, .w = r.world(), .en = &reg.entries[reg.find("Body2D").?], .out = &offered });
    try expectEqual(@as(usize, 2), offered.len);
    var plain: scene.Notes = .{};
    fields.needNotes(.{ .reg = reg, .w = r.world(), .en = &reg.entries[reg.find("Lamp").?], .out = &plain });
    try expectEqual(@as(usize, 0), plain.len);
}

test "editor: a SpriteAnimator2D in a game that never calls anim.install says it needs it" {
    const reg = registry();
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    const z = try scene.dupeZ(alloc, scene_text);
    defer alloc.free(z);
    var loaded = try scene.loadBytes(&world, &prefabs, "s.scene", z, .{ .diag = &diag });
    defer loaded.deinit();
    const en = &reg.entries[reg.find("SpriteAnimator2D").?];

    var notes: scene.Notes = .{};
    fields.needNotes(.{ .reg = &reg, .w = &world, .en = en, .out = &notes });
    try expect(problem(&notes, "needs anim.install, which this game has not called"));

    anim.install(&world, .{ .registry = &reg, .source = source.source() });
    var after: scene.Notes = .{};
    fields.needNotes(.{ .reg = &reg, .w = &world, .en = en, .out = &after });
    try expectEqual(@as(usize, 0), after.len);
}

test "editor: an OnTouch with a tween action in a game that never calls anim.install says the action needs it, and a destroy action does not" {
    const reg = registry();
    var world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer world.deinit();
    var prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg, .source = scene.Source.none });
    defer prefabs.deinit();
    var diag: scene.Diag = .{};
    var loaded = try scene.loadBytes(&world, &prefabs, "s.scene", ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .OnTouch = .{ .rules = .{ .{ .actions = .{ .{ .destroy = .{} }, .{ .tween = .{ .path = \"Transform2D.pos.x\" } } } } } } } } } }", .{ .diag = &diag });
    defer loaded.deinit();
    const en = &reg.entries[reg.find("OnTouch").?];

    var notes: scene.Notes = .{};
    fields.notesOf(en, &world, loaded.find(1).?, &notes);
    try expect(problem(&notes, "rules[0].actions[1]: tween needs anim.install, which this game has not called"));
    try expect(!problem(&notes, "rules[0].actions[0]"));

    anim.install(&world, .{ .registry = &reg, .source = source.source() });
    var after: scene.Notes = .{};
    fields.notesOf(en, &world, loaded.find(1).?, &after);
    try expect(!problem(&after, "anim.install"));
}

const unlit_graph_path = "tools/enginex/templates/2d/unlit/render.zon";

fn compositeModulate(gx: *gfx.Gfx) ?[4]f32 {
    const h = gx.graphHost() orelse return null;
    for (h.parsed.graph.passes) |p| switch (p.kind) {
        .fullscreen => |fp| if (std.mem.eql(u8, fp.effect, "builtin:composite")) for (fp.set) |k| if (std.mem.eql(u8, k.name, "modulate")) return k.value[0..4].*,
        else => {},
    };
    return null;
}

test "editor: the toolbar's Ambient swatch edits the modulate of the composite pass, and a graph without one has no swatch" {
    {
        const r = try Rig.open();
        defer r.close();
        r.toolbar = true;
        r.settle();
        try expect(r.ed.menu_marks.rect("ambient") == null and r.ed.menu_marks.rect("unlit") == null);
        try expect(r.game.gx.setupHeadless(.{ .name = "render.zon", .path = graph_path }));
        r.settle();
        try expect(r.ed.menu_marks.rect("ambient") != null);
        try std.testing.expectEqualSlices(f32, &.{ 1, 1, 1, 1 }, &compositeModulate(r.game.gx).?);

        r.frame();
        const q = r.ed.menu_marks.rect("ambient").?;
        r.clickAt(q[0] + 8, q[1] + q[3] * 0.5);
        try expect(c.igIsPopupOpen("", c.ImGuiPopupFlags_AnyPopupId | c.ImGuiPopupFlags_AnyPopupLevel));
        r.clickAt(q[0] - 100, q[1] + q[3] + 60);
        const got = compositeModulate(r.game.gx).?;
        try expect(got[0] < 0.95 or got[1] < 0.95 or got[2] < 0.95);
        var live: [4]f32 = undefined;
        const handle = try r.game.gx.uniform("composite.modulate");
        try expectEqual(@as(usize, 4), (try r.game.gx.getUniform(handle, &live)).len);
        try std.testing.expectEqualSlices(f32, &got, &live);
    }
    {
        const r = try Rig.open();
        defer r.close();
        r.toolbar = true;
        try expect(r.game.gx.setupHeadless(.{ .name = "render.zon", .path = unlit_graph_path }));
        r.settle();
        try expect(r.ed.menu_marks.rect("ambient") == null and r.ed.menu_marks.rect("unlit") == null);
    }
}

test "editor: a CanvasModulate tints only the frames of the tab that holds it, an undone add stops tinting, and the graph keeps its modulate" {
    const r = try Rig.open();
    defer r.close();
    const gx = r.game.gx;
    try expect(gx.setupHeadless(.{ .name = "render.zon", .path = graph_path }));
    const doc = &r.ed.doc;
    const quarter = m.Color.rgb(0.25, 0.25, 0.25);
    try doc.setField(7, "CanvasModulate", "color", quarter);

    gx.beginFrame();
    r.game.link.run(1);
    try expectEqual(@as(usize, 1), gx.frame_modulates.items.len);
    try expectEqual(quarter, gx.frame_modulates.items[0].color);
    try std.testing.expectEqualSlices(f32, &.{ 1, 1, 1, 1 }, &compositeModulate(gx).?);
    var live: [4]f32 = undefined;
    try std.testing.expectEqualSlices(f32, &.{ 1, 1, 1, 1 }, try gx.getUniform(try gx.uniform("composite.modulate"), &live));

    const other = try doc.openTab("scenes/other.scene");
    gx.beginFrame();
    r.game.link.run(1);
    try expectEqual(@as(usize, 0), gx.frame_modulates.items.len);

    try doc.addComponent(.{ .ids = &.{1}, .comp = "CanvasModulate" });
    gx.beginFrame();
    r.game.link.run(1);
    try expectEqual(@as(usize, 1), gx.frame_modulates.items.len);
    try expectEqual(m.Color.white, gx.frame_modulates.items[0].color);
    try doc.undo();
    gx.beginFrame();
    r.game.link.run(1);
    try expectEqual(@as(usize, 0), gx.frame_modulates.items.len);

    try doc.switchTab(1 - other);
    gx.beginFrame();
    r.game.link.run(1);
    try expectEqual(@as(usize, 1), gx.frame_modulates.items.len);
    try expectEqual(quarter, gx.frame_modulates.items[0].color);
}

test "editor: a CanvasModulate whose pass the graph lacks is warned of once over several frames, and again when it names another missing pass" {
    const r = try Rig.open();
    defer r.close();
    const gx = r.game.gx;
    try expect(gx.setupHeadless(.{ .name = "render.zon", .path = graph_path }));
    const doc = &r.ed.doc;
    try doc.setField(7, "CanvasModulate", "pass", "look");
    for (0..5) |_| {
        gx.beginFrame();
        r.game.link.run(1);
        try expectEqual(@as(usize, 0), gx.frame_modulates.items.len);
    }
    try expectEqual(@as(usize, 1), gx.modulate_warned.items.len);
    try expectEqualStrings("look", gx.modulate_warned.items[0]);

    try doc.setField(7, "CanvasModulate", "pass", "glow");
    for (0..3) |_| {
        gx.beginFrame();
        r.game.link.run(1);
    }
    try expectEqual(@as(usize, 2), gx.modulate_warned.items.len);

    try doc.setField(7, "CanvasModulate", "pass", "composite");
    gx.beginFrame();
    r.game.link.run(1);
    try expectEqual(@as(usize, 1), gx.frame_modulates.items.len);
    try expectEqual(@as(usize, 2), gx.modulate_warned.items.len);
}

test "editor: an Ambient edit is one undo step and leaves the graph file unsaved, the quit prompt counts it, and the save shortcut writes it" {
    const r = try Rig.open();
    defer r.close();
    const q = try Quit.open(r);
    defer q.close();
    const original = fileio.readFile(graph_path).?;
    defer fileio.alloc.free(original);
    try r.scratch.write("render.zon", original);
    var pb: [1024]u8 = undefined;
    const path = try r.scratch.pathOf(&pb, "render.zon");
    try expect(r.game.gx.setupHeadless(.{ .name = "render.zon", .path = path }));
    r.toolbar = true;
    r.settle();
    const ed = r.ed;
    const doc = &ed.doc;
    try expect(!doc.graphUnsaved());
    try expect(ed.unsaved.proceed(ed, .quit));

    r.frame();
    const swatch = ed.menu_marks.rect("ambient").?;
    r.clickAt(swatch[0] + 8, swatch[1] + swatch[3] * 0.5);
    r.clickAt(swatch[0] - 100, swatch[1] + swatch[3] + 60);
    r.press(c.ImGuiKey_Escape);
    const edited = compositeModulate(r.game.gx).?;
    try expect(edited[0] < 0.95 or edited[1] < 0.95 or edited[2] < 0.95);
    try expect(doc.graphUnsaved() and doc.anyDataDirty());
    try expect(!doc.dirty);
    try expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try expectEqualStrings("Edit ambient", doc.undoLabel().?);
    try r.scratch.expectFile("render.zon", original);

    try expect(!ed.unsaved.proceed(ed, .quit));
    r.frame();
    try expect(r.dialogOpen());
    try r.answer("cancel");
    try expect(!q.run.quit_requested);

    r.chord(c.ImGuiKey_S);
    try expect(!doc.graphUnsaved() and !doc.anyDataDirty());
    try expect(ed.unsaved.proceed(ed, .quit));
    {
        const fresh = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        defer fresh.destroy();
        try expect(fresh.setupHeadless(.{ .name = "render.zon", .path = path }));
        try std.testing.expectEqualSlices(f32, &edited, &compositeModulate(fresh).?);
    }

    try doc.undo();
    try std.testing.expectEqualSlices(f32, &.{ 1, 1, 1, 1 }, &compositeModulate(r.game.gx).?);
    try expect(doc.graphUnsaved());
    try expect(!doc.dirty);
    try doc.redo();
    try std.testing.expectEqualSlices(f32, &edited, &compositeModulate(r.game.gx).?);
}

test "editor: the Unlit switch draws only the Scene view unlit, changes no graph value, and starts on in a prefab tab" {
    const r = try Rig.open();
    defer r.close();
    const gx = r.game.gx;
    try expect(gx.setupHeadless(.{ .name = "render.zon", .path = graph_path }));
    r.toolbar = true;
    r.toolbar_left = 400;
    r.views = true;
    r.settle();
    try expect(!gx.viewRequest(1).unlit and !gx.viewRequest(0).unlit);

    try r.clickIn(&r.ed.menu_marks, "unlit");
    try expect(gx.viewRequest(1).unlit);
    try expect(!gx.viewRequest(0).unlit);
    try std.testing.expectEqualSlices(f32, &.{ 1, 1, 1, 1 }, &compositeModulate(gx).?);
    try expect(!gx.graphHost().?.dirty);
    try expect(!r.ed.doc.dirty and !r.ed.doc.anyDataDirty() and !r.ed.doc.canUndo());

    try r.clickIn(&r.ed.menu_marks, "unlit");
    try expect(!gx.viewRequest(1).unlit);

    r.ed.tabs.open(r.ed, "prefabs/box.scene");
    r.settle();
    try expect(r.ed.doc.isPrefabTab());
    try expect(gx.viewRequest(1).unlit);
    try expect(!gx.viewRequest(0).unlit);

    r.ed.tabs.switchTo(r.ed, 0);
    r.settle();
    try expect(!gx.viewRequest(1).unlit);
}

const Quit = struct {
    stats: *profiler.Stats,
    run: app.Run,

    fn open(r: *Rig) !*Quit {
        const q = try alloc.create(Quit);
        errdefer alloc.destroy(q);
        q.stats = try profiler.Stats.create(.{ .gpa = alloc });
        q.run = .{ .link = r.game.link, .gfx = r.game.gx, .assets = r.game.run_assets, .profiler = q.stats };
        r.ed.app_run = &q.run;
        return q;
    }

    fn close(q: *Quit) void {
        q.stats.destroy();
        alloc.destroy(q);
    }
};

test "editor: closing a modified tab asks to save, discard or cancel, and a clean tab closes without asking" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    _ = try doc.newScene();
    try expectEqual(@as(usize, 2), doc.tabCount());

    r.ed.tabs.want_close = 1;
    r.frame();
    try expect(r.dialogOpen());
    try expectEqual(@as(usize, 2), doc.tabCount());

    try r.answer("cancel");
    try expect(!r.dialogOpen());
    try expectEqual(@as(usize, 2), doc.tabCount());

    r.ed.tabs.want_close = 1;
    try r.answer("discard");
    try expectEqual(@as(usize, 1), doc.tabCount());
    try expect(!r.dialogOpen());
    try std.testing.expectError(error.TestUnexpectedResult, r.scratch.read("scenes/new_scene.scene"));

    _ = try doc.newScene();
    r.ed.tabs.want_close = 1;
    try r.answer("save");
    try expectEqual(@as(usize, 1), doc.tabCount());
    const written = try r.scratch.read("scenes/new_scene.scene");
    fileio.alloc.free(written);

    _ = try doc.newScene();
    try doc.save();
    try expect(!doc.tabDirty(1));
    r.ed.tabs.want_close = 1;
    r.frame();
    try expect(!r.dialogOpen());
    try expectEqual(@as(usize, 1), doc.tabCount());
}

test "editor: closing the window asks while any tab or data file has unsaved edits" {
    const r = try Rig.open();
    defer r.close();
    const q = try Quit.open(r);
    defer q.close();
    const ed = r.ed;
    try expect(ed.unsaved.proceed(ed, .quit));

    try ed.doc.setField(2, "Lamp", "energy", @as(f32, 9));
    try expect(!ed.unsaved.proceed(ed, .quit));
    r.frame();
    try expect(r.dialogOpen());

    try r.answer("cancel");
    try expect(!q.run.quit_requested);
    try expect(!r.dialogOpen());
    try expectEqual(@as(f32, 9), try ed.doc.getField(f32, 2, "Lamp", "energy"));

    try expect(!ed.unsaved.proceed(ed, .quit));
    try r.answer("discard");
    try expect(q.run.quit_requested);
    try std.testing.expectError(error.TestUnexpectedResult, r.scratch.read("scenes/t.scene"));
    try expect(ed.unsaved.proceed(ed, .quit));
}

test "editor: Save on a window close writes every modified tab, and stops a running game first" {
    const r = try Rig.open();
    defer r.close();
    const q = try Quit.open(r);
    defer q.close();
    const ed = r.ed;
    try ed.doc.setField(2, "Lamp", "energy", @as(f32, 9));
    _ = try ed.doc.newScene();
    try ed.doc.switchTab(0);
    try ed.doc.play();
    try expect(!ed.unsaved.proceed(ed, .quit));
    try r.answer("save");
    try expectEqual(doc_mod.Mode.edit, ed.doc.mode);
    try expect(!r.dialogOpen());
    try expect(!ed.doc.tabDirty(0));
    try expect(!ed.doc.tabDirty(1));
    try expect(q.run.quit_requested);
    const scene_file = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(scene_file);
    try expect(std.mem.find(u8, scene_file, ".energy = 9") != null);
    const other = try r.scratch.read("scenes/new_scene.scene");
    fileio.alloc.free(other);
    try expect(!ed.doc.tabDirty(0) and !ed.doc.tabDirty(1));
}

test "editor: Stop keeps the edits made before Play and does not ask" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.setField(2, "Lamp", "energy", @as(f32, 9));
    try doc.play();
    try expectEqual(doc_mod.Mode.playing, doc.mode);
    doc.stop();
    try expectEqual(doc_mod.Mode.edit, doc.mode);
    r.frame();
    try expect(!r.dialogOpen());
    try expect(doc.dirty);
    try expectEqual(@as(f32, 9), try doc.getField(f32, 2, "Lamp", "energy"));
}

test "editor: a session nobody watches drops edits without asking" {
    const r = try Rig.open();
    defer r.close();
    const ed = r.ed;
    ed.unattended = true;
    try ed.doc.setField(2, "Lamp", "energy", @as(f32, 9));
    try expect(ed.unsaved.proceed(ed, .quit));
    try expect(ed.unsaved.proceed(ed, .{ .close_tab = 0 }));
    try expect(!r.dialogOpen());
}

fn useRecentFile(r: *Rig) !void {
    var buf: [512]u8 = undefined;
    const full = try r.scratch.pathOf(&buf, "recent_scenes.txt");
    @memcpy(r.ed.recent_path[0..full.len], full);
    r.ed.recent_path[full.len] = 0;
}

test "editor: File > Open lists the scenes below the source folder and opens the one picked in a tab" {
    const r = try Rig.open();
    defer r.close();
    try r.scratch.write("scenes/other.scene", other_scene);
    try r.scratch.write("scenes/third.scene", other_scene);
    try r.clickMenu("File");
    try r.clickMenu("Open...");
    try expect(r.inMenus("file:scenes/other.scene") and r.inMenus("file:scenes/third.scene"));
    try r.clickMenu("filter");
    r.typeText("thi");
    try expect(r.inMenus("file:scenes/third.scene") and !r.inMenus("file:scenes/other.scene"));
    try r.clickMenu("file:scenes/third.scene");
    try expectEqual(@as(usize, 2), r.ed.doc.tabCount());
    try expectEqualStrings("scenes/third.scene", r.ed.doc.activePath());
    try expect(!r.inMenus("file:scenes/third.scene"));
}

test "editor: Open recent lists the scenes opened, newest first, keeps the last ten across sessions and reopens one" {
    const r = try Rig.open();
    defer r.close();
    try useRecentFile(r);
    try r.scratch.write("scenes/other.scene", other_scene);
    r.ed.tabs.request(r.ed, "scenes/other.scene");
    r.settle();
    r.ed.tabs.request(r.ed, "prefabs/box.scene");
    r.settle();
    try r.scratch.expectFile("recent_scenes.txt", "prefabs/box.scene\nscenes/other.scene\n");

    var lines: [12][40]u8 = undefined;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(alloc);
    for (&lines, 0..) |*l, i| {
        try text.appendSlice(alloc, try std.mem.print(l, "scenes/s{d:0>2}.scene\n", .{i}));
    }
    try r.scratch.write("recent_scenes.txt", text.items);
    r.ed.recent.load(&r.ed.recent_path);
    try r.clickMenu("File");
    try r.clickMenu("Open recent");
    try expect(r.inMenus("scenes/s00.scene") and r.inMenus("scenes/s09.scene"));
    try expect(!r.inMenus("scenes/s10.scene"));

    try r.scratch.write("recent_scenes.txt", "scenes/other.scene\n");
    r.ed.recent.load(&r.ed.recent_path);
    r.ed.tabs.switchTo(r.ed, 0);
    r.settle();
    try expectEqualStrings("scenes/t.scene", r.ed.doc.activePath());
    if (!r.inMenus("Open recent")) try r.clickMenu("File");
    try r.clickMenu("Open recent");
    try r.clickMenu("scenes/other.scene");
    try expectEqualStrings("scenes/other.scene", r.ed.doc.activePath());
}

test "editor: the shortcuts act on the keys their labels name, and the labels name the platform's modifier" {
    const r = try Rig.open();
    defer r.close();
    try r.scratch.write("scenes/other.scene", other_scene);
    const mod = if (builtin.os.tag == .macos) "Cmd" else "Ctrl";
    var buf: [32]u8 = undefined;
    try expectEqualStrings(mod ++ "+S", shortcuts.Shortcut.save.label(&buf));
    try expectEqualStrings(mod ++ "+Z", shortcuts.Shortcut.undo.label(&buf));
    try expectEqualStrings(mod ++ "+Shift+Z", shortcuts.Shortcut.redo.label(&buf));
    try expectEqualStrings(mod ++ "+O", shortcuts.Shortcut.open.label(&buf));
    try expectEqualStrings("Del", shortcuts.Shortcut.delete.label(&buf));

    try r.ed.doc.setField(2, "Lamp", "energy", @as(f32, 9));
    try r.ed.doc.closeEdit();
    r.chord(c.ImGuiKey_Z);
    try expect(energy(r) == 7);
    r.press(c.ImGuiKey_Escape);
    r.chord(c.ImGuiKey_Y);
    try expect(energy(r) == 9);
    r.chord(c.ImGuiKey_S);
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".energy = 9") != null);

    r.chord(c.ImGuiKey_O);
    try expect(r.inMenus("file:scenes/other.scene"));
}

test "editor: the Window menu lists every panel, a closed panel leaves and the entry brings it back" {
    const r = try Rig.open();
    defer r.close();
    try r.clickMenu("Window");
    for (std.enums.values(Editor.Panel)) |p| try expect(r.inMenus(p.title()));
    try expect(r.ed.hierarchy.add_entity.x > 0);

    try r.clickMenu("Hierarchy");
    r.settle();
    try expectEqual(@as(f32, 0), r.ed.hierarchy.add_entity.x);
    try r.clickMenu("Window");
    try r.clickMenu("Hierarchy");
    r.settle();
    try expect(r.ed.hierarchy.add_entity.x > 0);

    r.clickAt(1200 - 4 - 8, 24 + 9);
    try expectEqual(@as(f32, 0), r.ed.hierarchy.add_entity.x);
    try r.clickMenu("Window");
    try r.clickMenu("Hierarchy");
    r.settle();
    try expect(r.ed.hierarchy.add_entity.x > 0);
}

test "editor: an instance's Inspector opens the scene it names in a tab once, and switches to it after" {
    const r = try Rig.open();
    defer r.close();
    const sid = try r.ed.doc.instantiatePrefab("prefabs/box.scene", null);
    r.select(sid);
    try r.click("open_scene");
    try expectEqual(@as(usize, 2), r.ed.doc.tabCount());
    try expectEqualStrings("prefabs/box.scene", r.ed.doc.activePath());
    r.ed.tabs.switchTo(r.ed, 0);
    r.select(sid);
    try r.click("open_scene");
    try expectEqual(@as(usize, 2), r.ed.doc.tabCount());
    try expectEqualStrings("prefabs/box.scene", r.ed.doc.activePath());
}

test "editor: Remove and Rename to... on an unread block in the Inspector take the block out, or make it the component the game has" {
    const r = try Rig.open();
    defer r.close();
    const broken =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{ .id = 1, .name = "hub", .components = .{ .Transform2D = .{}, .Glow = .{ .energy = 3 } } },
        \\        .{ .id = 2, .name = "post", .components = .{ .Transform2D = .{}, .Gone = .{ .n = 1 } } },
        \\    },
        \\}
        \\
    ;
    r.ed.doc.reloadTimed(.{ .bytes = broken });
    r.select(1);
    try expect(r.has("unread:0"));
    try expect(!r.world().has(Lamp, r.entity(1)));

    try r.click("unread:rename:0");
    r.typeText("Lamp");
    r.press(c.ImGuiKey_Enter);
    try expect(!r.has("unread:0"));
    try expectEqual(@as(f32, 3), r.world().get(Lamp, r.entity(1)).?.energy);
    try expect(r.ed.doc.unreadOf(r.entity(1)) == null);

    r.select(2);
    try r.click("unread:remove:0");
    try expect(!r.has("unread:0"));
    try expect(r.ed.doc.unreadOf(r.entity(2)) == null);
    const text = try r.ed.doc.sceneBytes();
    defer alloc.free(text);
    try expect(std.mem.find(u8, text, "Gone") == null);
    try expect(std.mem.find(u8, text, ".Lamp = .{ .energy = 3 }") != null);

    try r.ed.doc.undo();
    try r.ed.doc.undo();
    const back = try r.ed.doc.sceneBytes();
    defer alloc.free(back);
    try expect(std.mem.find(u8, back, ".Glow = .{ .energy = 3 }") != null);
    try expect(std.mem.find(u8, back, ".Gone = .{ .n = 1 }") != null);
}

fn listsScene(ed: *Editor, path: []const u8) bool {
    return ed.assets.find(.source, path) != null;
}

test "editor: the Assets panel lists a scene the editor saved at once, and one another program added after a look at the disk" {
    const r = try Rig.open();
    defer r.close();
    const ed = r.ed;
    ed.assets.sync(.{ .ed = ed, .dt = 0 });
    try expect(!listsScene(ed, "prefabs/lamp_set.scene"));

    _ = try ed.doc.saveSelectionAsScene(.{ .ids = &.{2}, .path = "prefabs/lamp_set.scene" });
    ed.assets.sync(.{ .ed = ed, .dt = 0 });
    try expect(listsScene(ed, "prefabs/lamp_set.scene"));

    try r.scratch.write("scenes/other.scene", scene_text);
    ed.assets.sync(.{ .ed = ed, .dt = 0.5 });
    try expect(!listsScene(ed, "scenes/other.scene"));
    ed.assets.sync(.{ .ed = ed, .dt = 10 });
    try expect(listsScene(ed, "scenes/other.scene"));
    try expect(listsScene(ed, "prefabs/lamp_set.scene"));

    r.scratch.remove("scenes/other.scene");
    ed.assets.sync(.{ .ed = ed, .dt = 10 });
    try expect(!listsScene(ed, "scenes/other.scene"));
}

fn consoleHas(ed: *Editor, needle: []const u8) bool {
    for (0..ed.console.len()) |i| {
        if (std.mem.find(u8, ed.console.at(i).slice(), needle) != null) return true;
    }
    return false;
}

test "editor: a session saved at quit restores the tabs in order, the active tab, each tab's selection, both Scene view cameras, the camera picked for Preview in each tab and the Game view's window, and not the Preview box" {
    const r = try Rig.open();
    defer r.close();
    r.ed.workspace.keepIn(r.scratch.path());
    try r.ed.doc.selectMany(.{ .ids = &.{ 5, 2 } });
    r.ed.viewport.cam = .{ .center = .{ .x = 120, .y = -40 }, .zoom = 1.5 };
    r.ed.camera_preview.pick = 5;
    r.ed.camera_preview.on = true;
    r.ed.tabs.open(r.ed, "scenes/other.scene");
    try expectEqual(@as(?u32, null), r.ed.camera_preview.pick);
    r.ed.camera_preview.pick = 1;
    r.ed.doc.select(1);
    r.ed.viewport.cam = .{ .center = .{ .x = -8, .y = 16 }, .zoom = 3 };
    r.ed.view3d.cam = .{ .eye = .{ .x = 4, .y = 9, .z = -2 }, .yaw = 0.75, .pitch = -0.25, .dist = 7, .speed = 11 };
    r.ed.view3d.cam_placed = true;
    r.ed.tabs.open(r.ed, "prefabs/box.scene");
    r.ed.tabs.switchTo(r.ed, 1);
    r.ed.panels.remove(.profiler);
    r.ed.viewport.game_size = .{ .fixed = .{ .w = 1000, .h = 700 } };
    r.ed.workspace.save(r.ed);

    try r.restart();
    const ed = r.ed;
    try expectEqual(state.GameSize{ .fixed = .{ .w = 1000, .h = 700 } }, ed.viewport.game_size);
    try expectEqual(@as(usize, 3), ed.doc.tabCount());
    try expectEqualStrings("scenes/t.scene", ed.doc.tabPath(0));
    try expectEqualStrings("scenes/other.scene", ed.doc.tabPath(1));
    try expectEqualStrings("prefabs/box.scene", ed.doc.tabPath(2));
    try expectEqualStrings("scenes/other.scene", ed.doc.activePath());
    try std.testing.expectEqualSlices(u32, &.{1}, ed.doc.selection.items);
    try expectEqual(@as(?u32, 1), ed.camera_preview.pick);
    try expect(!ed.camera_preview.on);
    try expectEqual(Vec2{ .x = -8, .y = 16 }, ed.viewport.cam.center);
    try expectEqual(@as(f32, 3), ed.viewport.cam.zoom);
    try expect(ed.view3d.cam_placed);
    try expectEqual(@as(f32, 4), ed.view3d.cam.eye.x);
    try expectEqual(@as(f32, 9), ed.view3d.cam.eye.y);
    try expectEqual(@as(f32, -2), ed.view3d.cam.eye.z);
    try expectEqual(@as(f32, 0.75), ed.view3d.cam.yaw);
    try expectEqual(@as(f32, -0.25), ed.view3d.cam.pitch);
    try expectEqual(@as(f32, 7), ed.view3d.cam.dist);
    try expectEqual(@as(f32, 11), ed.view3d.cam.speed);
    try expect(!ed.panels.contains(.profiler) and ed.panels.contains(.console));

    ed.tabs.switchTo(ed, 0);
    try std.testing.expectEqualSlices(u32, &.{ 5, 2 }, ed.doc.selection.items);
    try expectEqual(@as(?u32, 5), ed.camera_preview.pick);
    try expectEqual(Vec2{ .x = 120, .y = -40 }, ed.viewport.cam.center);
    try expectEqual(@as(f32, 1.5), ed.viewport.cam.zoom);
    try expect(!ed.view3d.cam_placed);
    try expect(!consoleHas(ed, "session:"));
}

test "editor: a prefab tab opened before the Scene view has a size shows its instance framed to the size the view gets" {
    const r = try Rig.open();
    defer r.close();
    r.ed.tabs.open(r.ed, "prefabs/lens.scene");
    const sid = r.ed.doc.primary().?;
    r.views = true;
    r.settle();
    const ed = r.ed;
    const view = Vec2{ .x = ed.viewport.scene.size.x, .y = ed.viewport.scene.size.y };
    try expect(view.x > 100);
    const rig = camera2d.rigBounds(ed.doc.world(), ed.doc.entity(sid).?).?;
    try expectEqual(rig.center(), ed.viewport.cam.center);
    try expectEqual(focus.fitZoom(rig, view), ed.viewport.cam.zoom);
    try expect(ed.viewport.cam.zoom > focus.min_zoom);
}

test "editor: a session skips a tab whose file is gone and an entity that no longer exists, and says so in the Console" {
    const r = try Rig.open();
    defer r.close();
    r.ed.workspace.keepIn(r.scratch.path());
    try r.ed.doc.selectMany(.{ .ids = &.{ 3, 2 } });
    r.ed.tabs.open(r.ed, "scenes/other.scene");
    r.ed.workspace.save(r.ed);
    const saved = try r.scratch.read(".enginex/editor-session.zon");
    defer fileio.alloc.free(saved);
    try expectEqual(@as(usize, 1), std.mem.count(u8, saved, "3,"));
    try expectEqual(@as(usize, 2), std.mem.count(u8, saved, "scenes/other.scene"));
    const renumbered = try std.mem.replaceOwned(u8, alloc, saved, "3,", "77,");
    defer alloc.free(renumbered);
    const edited = try std.mem.replaceOwned(u8, alloc, renumbered, "scenes/other.scene", "scenes/nowhere.scene");
    defer alloc.free(edited);
    try r.scratch.write(".enginex/editor-session.zon", edited);

    try r.restart();
    try expectEqual(@as(usize, 1), r.ed.doc.tabCount());
    try expectEqualStrings("scenes/t.scene", r.ed.doc.activePath());
    try std.testing.expectEqualSlices(u32, &.{2}, r.ed.doc.selection.items);
    try expect(consoleHas(r.ed, "session: scenes/nowhere.scene is gone, so its tab is not restored"));
    try expect(consoleHas(r.ed, "session: scenes/t.scene has no entity #77 any more, so it is not selected"));
}

test "editor: a session file that does not parse, or of another version, is ignored with a Console line" {
    const r = try Rig.open();
    defer r.close();
    try r.scratch.write(".enginex/editor-session.zon", ".{ .version = 1, .tabs = .{ .{ .path = ");
    try r.restart();
    try expectEqual(@as(usize, 1), r.ed.doc.tabCount());
    try expect(consoleHas(r.ed, "session: .enginex/editor-session.zon does not parse"));

    try r.scratch.write(".enginex/editor-session.zon", ".{ .version = 9, .active = \"scenes/other.scene\", .tabs = .{ .{ .path = \"scenes/other.scene\" } } }");
    try r.restart();
    try expectEqual(@as(usize, 1), r.ed.doc.tabCount());
    try expect(consoleHas(r.ed, "has version 9, this editor reads 1"));
}

fn finishBuild(r: *Rig) !void {
    for (0..2_000_000) |_| {
        if (!r.ed.restart.building()) return;
        r.frame();
        try std.Thread.yield();
    }
    log.err("the build did not end\n", .{});
    return error.TestUnexpectedResult;
}

test "editor: Rebuild and restart runs the step of the build with its options, saves the session first, and a failed build puts its errors in the Console and keeps the editor running" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const cmd = (try Restart.shellCommand(alloc, .{ .spec = "/games/it's\n/opt/zig/zig\nrun\n-Dbackend=gl\n-Doptimize=ReleaseSafe", .out = "/tmp/o", .err = "/tmp/e" })).?;
    defer alloc.free(cmd);
    try expectEqualStrings("cd '/games/it'\\''s' && '/opt/zig/zig' build 'run' '-Dbackend=gl' '-Doptimize=ReleaseSafe' -- --exe-path >'/tmp/o' 2>'/tmp/e'", cmd);
    try expectEqual(@as(?[:0]u8, null), try Restart.shellCommand(alloc, .{ .spec = "/games/crate\nzig", .out = "o", .err = "e" }));

    const r = try Rig.open();
    defer r.close();
    const q = try Quit.open(r);
    defer q.close();
    try expect(!r.inMenus("Rebuild and restart"));
    try r.clickMenu("File");
    try expect(r.inMenus("Rebuild and restart"));
    try r.clickMenu("Rebuild and restart");
    try expect(!r.ed.restart.building());

    r.ed.workspace.keepIn(r.scratch.path());
    try r.scratch.write("build", "echo \"step $1 option $2 probe $4\" >&2\necho \"src/main.zig:3:5: error: expected ';' after declaration\" >&2\nexit 1\n");
    var spec_buf: [256]u8 = undefined;
    r.ed.restart.spec = try std.mem.print(&spec_buf, "{s}\nsh\nrun\n-Dbackend=gl", .{r.scratch.path()});
    if (!r.inMenus("Rebuild and restart")) try r.clickMenu("File");
    try r.clickMenu("Rebuild and restart");
    try expect(r.ed.restart.building());
    try finishBuild(r);
    try expect(consoleHas(r.ed, "step run option -Dbackend=gl probe --exe-path"));
    try expect(consoleHas(r.ed, "src/main.zig:3:5: error: expected ';' after declaration"));
    try expect(consoleHas(r.ed, "rebuild: the build failed, so the editor keeps running"));
    try expect(!q.run.quit_requested);
    try expect(r.ed.restart.exe_path == null);
    const session = try r.scratch.read(".enginex/editor-session.zon");
    fileio.alloc.free(session);
}

test "editor: Rebuild and restart asks about unsaved edits, and a build that passes ends the run with the rebuilt executable to start" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const r = try Rig.open();
    defer r.close();
    const q = try Quit.open(r);
    defer q.close();
    try r.scratch.write("build", "echo building\necho /games/crate/.zig-cache/o/abc/crate\n");
    var spec_buf: [256]u8 = undefined;
    r.ed.restart.spec = try std.mem.print(&spec_buf, "{s}\nsh\nrun", .{r.scratch.path()});
    try r.ed.doc.setField(2, "Lamp", "energy", @as(f32, 9));
    r.chord(c.ImGuiKey_R);
    try expect(r.dialogOpen());
    try expect(!r.ed.restart.building());
    try r.answer("cancel");
    try expect(!r.ed.restart.building());

    r.chord(c.ImGuiKey_R);
    try r.answer("save");
    try finishBuild(r);
    try expect(q.run.quit_requested);
    try expectEqualStrings("/games/crate/.zig-cache/o/abc/crate", r.ed.restart.exe_path.?);
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".energy = 9") != null);
}

const game_main =
    \\const e = @import("enginex");
    \\
    \\pub const Mover = struct {
    \\    speed: f32 = 260,
    \\};
    \\
    \\pub const Game = struct {
    \\    pub const components = .{Mover};
    \\};
    \\
;

test "editor: New component... writes a stub next to the root source file and adds it to the game's components, and refuses a name that is taken or not an identifier" {
    const r = try Rig.open();
    defer r.close();
    try r.scratch.write("src/main.zig", game_main);
    var root_buf: [512]u8 = undefined;
    r.ed.opts.game_root = try r.scratch.pathOf(&root_buf, "src/main.zig");
    const nc = &r.ed.new_component;

    try r.clickMenu("File");
    try r.clickMenu("New component...");
    try r.clickIn(&nc.marks, "name");
    r.typeText("2fast");
    try r.clickIn(&nc.marks, "create");
    try expect(nc.shown);
    try expectEqualStrings("'2fast' is not a Zig identifier", std.mem.sliceTo(&nc.message, 0));
    try r.clickIn(&nc.marks, "cancel");
    try expect(!nc.shown);

    try r.clickMenu("File");
    try r.clickMenu("New component...");
    try r.clickIn(&nc.marks, "name");
    r.typeText("EnemySpawner");
    try r.clickIn(&nc.marks, "create");
    try expect(!nc.shown);
    try r.scratch.expectFile("src/enemy_spawner.zig",
        \\//! EnemySpawner, a component of the game. The editor lists it under Add component and shows its fields
        \\//! in the Inspector, each with its `///` comment as the tooltip.
        \\
        \\pub const EnemySpawner = struct {
        \\    /// Replace this field with the component's own.
        \\    value: f32 = 0,
        \\};
        \\
    );
    try r.scratch.expectReplaced(.{ .rel = "src/main.zig", .original = game_main, .old = ".{Mover}", .new = ".{ Mover, @import(\"enemy_spawner.zig\").EnemySpawner }", .expected_count = 1 });
    try expect(consoleHas(r.ed, "new component: wrote enemy_spawner.zig and added EnemySpawner to the components in main.zig"));

    try expect(!nc.make(r.ed, "EnemySpawner"));
    try expectEqualStrings("enemy_spawner.zig exists already", std.mem.sliceTo(&nc.message, 0));
    try expect(!nc.make(r.ed, "Lamp"));
    try expectEqualStrings("the game has a component called Lamp already", std.mem.sliceTo(&nc.message, 0));
    for ([_][]const u8{ "", "struct", "u8", "_", "Enemy Spawner", "Enemy-Spawner" }) |bad| {
        try expect(!nc.make(r.ed, bad));
        try expect(std.mem.endsWith(u8, std.mem.sliceTo(&nc.message, 0), "is not a Zig identifier"));
    }
    try r.scratch.expectReplaced(.{ .rel = "src/main.zig", .original = game_main, .old = ".{Mover}", .new = ".{ Mover, @import(\"enemy_spawner.zig\").EnemySpawner }", .expected_count = 1 });

    try r.scratch.write("src/main.zig", "pub const Game = struct {\n    pub const components = level.scene_types;\n};\n");
    try expect(nc.make(r.ed, "Door"));
    try r.scratch.expectFile("src/main.zig", "pub const Game = struct {\n    pub const components = level.scene_types;\n};\n");
    const door = try r.scratch.read("src/door.zig");
    fileio.alloc.free(door);
    try expect(consoleHas(r.ed, "add @import(\"door.zig\").Door to the game's components by hand"));
}

test "editor: New component... finds the components tuple in a root file of any layout; a table, since the layouts of a Zig file are too many to click through" {
    const Case = struct { source: [:0]const u8, want: ?[]const u8 };
    const cases = [_]Case{
        .{ .source = "pub const components = .{};", .want = "pub const components = .{X};" },
        .{ .source = "pub const components = .{ A, B };", .want = "pub const components = .{ A, B, X };" },
        .{ .source = "pub const components = .{\n        A,\n        p.Layers(L).Collider2D,\n    };\n", .want = "pub const components = .{\n        A,\n        p.Layers(L).Collider2D,\n        X,\n    };\n" },
        .{ .source = "// pub const components = .{A};\nconst s = \"pub const components = .{A};\";\npub const components = .{A};", .want = "// pub const components = .{A};\nconst s = \"pub const components = .{A};\";\npub const components = .{ A, X };" },
        .{ .source = "pub const components = .{ A, .{ .b = B } };\npub const other = .{C};", .want = "pub const components = .{ A, .{ .b = B }, X };\npub const other = .{C};" },
        .{ .source = "const components = .{A};\npub const parts = .{A};\npub const components = scene_types;", .want = null },
    };
    for (cases) |case| {
        const got = try NewComponent.register(alloc, .{ .source = case.source, .list = "components", .entry = "X" });
        defer if (got) |text| alloc.free(text);
        if (case.want) |want| try expectEqualStrings(want, got.?) else try expect(got == null);
    }
    var buf: [64]u8 = undefined;
    for ([_][2][]const u8{ .{ "Health", "health" }, .{ "EnemySpawner", "enemy_spawner" }, .{ "HTTPServer", "http_server" }, .{ "Body2D", "body2d" }, .{ "hp", "hp" } }) |pair| {
        try expectEqualStrings(pair[1], NewComponent.fileStem(&buf, pair[0]).?);
    }
}

test "editor: an OnTouch added in the Inspector takes a rule that picks its component from the game's, its own first, runs on exit, takes a destroy action, is saved, and says what stops the rule" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(4);
    const entry = doc.reg.find("OnTouch").?;
    r.clickAt(r.ed.inspector.add_button.x, r.ed.inspector.add_button.y);
    r.clickAt(r.ed.inspector.add_option[entry].x, r.ed.inspector.add_option[entry].y);
    try expect(r.world().has(behaviour.OnTouch, r.entity(4)));
    {
        const n = r.notes(4, "OnTouch");
        try expect(problem(&n, "no body and no collider: nothing touches this entity"));
        try expect(problem(&n, "no rules: the component does nothing"));
        try expectEqual(@as(usize, 2), problems(&n));
    }
    try r.click("list:OnTouch.rules");
    try r.click("add:OnTouch.rules");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0]: no actions: the rule does nothing"));

    try r.click("pick:OnTouch.rules[0].other_has");
    try expect(r.has("opt:Lamp") and r.has("opt:Transform2D") and r.has("opt:Body2D") and r.has("opt:OnTouch"));
    for ([_][]const u8{ "opt:Transform2D", "opt:Body2D", "opt:OnTouch" }) |key| {
        try expect(r.ed.inspector.marks.rect(key).?[1] > r.ed.inspector.marks.rect("opt:Lamp").?[1]);
    }
    try r.click("opt:Lamp");
    try r.click("list:OnTouch.rules[0].actions");
    try r.click("add:OnTouch.rules[0].actions");
    r.settle();
    const rule = r.world().get(behaviour.OnTouch, r.entity(4)).?.rules.slice()[0];
    try expectEqualStrings("Lamp", rule.other_has);
    try expectEqual(behaviour.OnTouch.On.enter, rule.on);
    try std.testing.expectEqualSlices(behaviour.Action, &.{.{ .destroy = .{} }}, rule.actions.slice());
    try expect(!r.has("missing:OnTouch.rules[0].other_has"));
    try r.click("enum:OnTouch.rules[0].on");
    try expect(r.has("opt:enter") and r.has("opt:exit"));
    try r.click("opt:exit");
    try r.click("enum:OnTouch.rules[0].actions[0].target");
    try r.click("opt:other");
    r.settle();
    try std.testing.expectEqualSlices(behaviour.Action, &.{.{ .destroy = .{ .target = .other } }}, r.world().get(behaviour.OnTouch, r.entity(4)).?.rules.slice()[0].actions.slice());
    try doc.save();
    {
        const saved = try r.scratch.read("scenes/t.scene");
        defer fileio.alloc.free(saved);
        try expect(std.mem.find(u8, saved, ".OnTouch = .{ .rules = .{ .{ .on = .exit, .other_has = \"Lamp\", .actions = .{ .{ .destroy = .{ .target = .other, .entity = null } } } } } }") != null);
    }

    try doc.addComponent(.{ .ids = &.{4}, .comp = "Body2D" });
    r.select(4);
    r.world().get(behaviour.OnTouch, r.entity(4)).?.rules.buf[0].other_has = "Gone";
    r.settle();
    const n = r.notes(4, "OnTouch");
    try expect(problem(&n, "rules[0].other_has: the game has no component 'Gone'"));
    try expect(problem(&n, "no Collider2D: the body has no shape, so nothing touches this entity"));
    try expectEqual(@as(usize, 2), problems(&n));
    try expect(r.has("missing:OnTouch.rules[0].other_has"));
}

test "editor: a game action added to a rule in the Inspector is picked by the name of its type, shows its fields with a number and a pick, and is saved; an action the build lacks shows its name and its text, takes no edit, is noted, and is saved as the file had it after a copy of its entity" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{4}, .comp = "OnTouch" });
    r.select(4);
    try r.click("list:OnTouch.rules");
    try r.click("add:OnTouch.rules");
    try r.click("list:OnTouch.rules[0].actions");
    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[0]");
    try expect(r.has("opt:send") and r.has("opt:game"));
    try r.click("opt:game");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]: no action: pick the one of the game the rule runs"));
    try r.click("type:OnTouch.rules[0].actions[0]");
    try expect(r.has("opt:none") and r.has("opt:GivePoints"));
    try r.click("opt:GivePoints");
    r.settle();
    try expect(!problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]: no action: pick the one of the game the rule runs"));
    try r.typeInto("num:OnTouch.rules[0].actions[0].GivePoints.points", "5");
    try r.click("pick:OnTouch.rules[0].actions[0].GivePoints.from");
    try expect(r.has("opt:Lamp") and r.has("opt:Transform2D"));
    try r.click("opt:Lamp");
    r.settle();
    const held = actionOf(r, 0).game.as(GivePoints).?;
    try expectEqual(@as(u32, 5), held.points);
    try expectEqualStrings("Lamp", held.from);

    r.select(10);
    try r.click("list:OnStart.rules");
    try r.click("list:OnStart.rules[0].actions");
    r.settle();
    try expect(r.has("type:OnStart.rules[0].actions[0]") and r.has("unread:OnStart.rules[0].actions[0]"));
    try expect(!r.has("num:OnStart.rules[0].actions[0].Fall.depth"));
    try expect(problem(&r.notes(10, "OnStart"), "rules[0].actions[0]: this build has no action 'Fall': it is kept as the file has it and does not run"));
    try doc.duplicateEntities(.{ .ids = &.{10} });
    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".actions = .{ .{ .game = .{ .GivePoints = .{ .points = 5, .from = \"Lamp\" } } } }") != null);
    try expectEqual(@as(usize, 2), std.mem.count(u8, saved, ".actions = .{ .{ .game = .{ .Fall = .{ .depth = 3, .into = \"lava\" } } } }"));
}

test "editor: New action... writes a stub with a run next to the root source file, gives the game an actions tuple after its components and adds the next action to it, and refuses a name a registered action has" {
    const r = try Rig.open();
    defer r.close();
    try r.scratch.write("src/main.zig", game_main);
    var root_buf: [512]u8 = undefined;
    r.ed.opts.game_root = try r.scratch.pathOf(&root_buf, "src/main.zig");
    const nc = &r.ed.new_component;

    try r.clickMenu("File");
    try r.clickMenu("New action...");
    try r.clickIn(&nc.marks, "name");
    r.typeText("GivePoints");
    try r.clickIn(&nc.marks, "create");
    try expect(nc.shown);
    try expectEqualStrings("the game has an action called GivePoints already", std.mem.sliceTo(&nc.message, 0));
    try r.clickIn(&nc.marks, "cancel");

    try r.clickMenu("File");
    try r.clickMenu("New action...");
    try r.clickIn(&nc.marks, "name");
    r.typeText("LoseLife");
    try r.clickIn(&nc.marks, "create");
    try expect(!nc.shown);
    try r.scratch.expectFile("src/lose_life.zig",
        \\//! LoseLife, a rule action of the game. The editor lists it in the `game` action of a rule and shows its
        \\//! fields in the Inspector, each with its `///` comment as the tooltip.
        \\const enginex = @import("enginex");
        \\
        \\pub const LoseLife = struct {
        \\    /// Replace this field with the action's own.
        \\    value: f32 = 0,
        \\
        \\    /// Runs when a rule that holds the action does. `r.w` is the world, `r.self` the entity of the rule
        \\    /// and `r.other` the other entity of its trigger.
        \\    pub fn run(a: *const LoseLife, r: *enginex.behaviour.Run) void {
        \\        _ = a;
        \\        _ = r;
        \\    }
        \\};
        \\
    );
    const with_one = "    pub const components = .{Mover};\n    pub const actions = .{@import(\"lose_life.zig\").LoseLife};";
    try r.scratch.expectReplaced(.{ .rel = "src/main.zig", .original = game_main, .old = "    pub const components = .{Mover};", .new = with_one, .expected_count = 1 });
    try expect(consoleHas(r.ed, "new action: wrote lose_life.zig and added LoseLife to the actions in main.zig"));

    nc.kind = .action;
    try expect(nc.make(r.ed, "Heal"));
    try r.scratch.expectReplaced(.{ .rel = "src/main.zig", .original = game_main, .old = "    pub const components = .{Mover};", .new = "    pub const components = .{Mover};\n    pub const actions = .{ @import(\"lose_life.zig\").LoseLife, @import(\"heal.zig\").Heal };", .expected_count = 1 });

    try r.scratch.write("src/main.zig", "pub const Game = struct {};\n");
    try expect(nc.make(r.ed, "Door"));
    try r.scratch.expectFile("src/main.zig", "pub const Game = struct {};\n");
    try expect(consoleHas(r.ed, "add @import(\"door.zig\").Door to the game's actions by hand"));
}

test "editor: a tween action added to an OnTouch in the Inspector picks its entity, its path and its ease from lists, takes typed numbers, is saved and reloads; a play_clip action lists the clips of its entity" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{4}, .comp = "OnTouch" });
    try doc.addComponent(.{ .ids = &.{4}, .comp = "Transform2D" });
    r.select(4);
    try r.click("list:OnTouch.rules");
    try r.click("add:OnTouch.rules");
    try r.click("list:OnTouch.rules[0].actions");
    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[0]");
    try expect(r.has("opt:destroy") and r.has("opt:set") and r.has("opt:tween") and r.has("opt:play_timeline") and r.has("opt:play_clip"));
    try r.click("opt:tween");
    r.settle();
    try expect(!r.has("entity:OnTouch.rules[0].actions[0].entity"));
    {
        const n = r.notes(4, "OnTouch");
        try expect(!problem(&n, "rules[0].actions[0]: no entity: pick the one the tween action changes"));
        try expect(problem(&n, "rules[0].actions[0]: no path: pick the field the tween action changes"));
    }
    try r.click("pick:OnTouch.rules[0].actions[0].path");
    try expect(r.has("opt:Transform2D.pos.x") and !r.has("opt:Lamp.energy") and !r.has("opt:Lamp.tint.a"));
    r.press(c.ImGuiKey_Escape);
    r.press(c.ImGuiKey_Escape);
    try r.click("enum:OnTouch.rules[0].actions[0].target");
    try expect(r.has("opt:self") and r.has("opt:other") and r.has("opt:entity"));
    try r.click("opt:other");
    try r.click("pick:OnTouch.rules[0].actions[0].path");
    try expect(r.has("opt:Transform2D.pos.x") and r.has("opt:Lamp.energy") and r.has("opt:Lamp.tint.a"));
    r.typeText("Lamp.en");
    try r.click("opt:Lamp.energy");
    r.settle();
    try expectEqual(@as(usize, 1), problems(&r.notes(4, "OnTouch")));
    try r.click("enum:OnTouch.rules[0].actions[0].target");
    try r.click("opt:self");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]: anim: 'Lamp.energy': the entity has no Lamp"));
    try r.click("enum:OnTouch.rules[0].actions[0].target");
    try r.click("opt:entity");
    r.settle();
    {
        const n = r.notes(4, "OnTouch");
        try expect(problem(&n, "rules[0].actions[0]: no entity: pick the one the tween action changes"));
    }
    try r.click("entity:OnTouch.rules[0].actions[0].entity");
    try expect(r.has("opt:lamp  #2") and !r.has("opt:hero  #5") and !r.has("opt:driver  #3"));
    try r.click("opt:lamp  #2");
    try r.click("pick:OnTouch.rules[0].actions[0].path");
    try expect(r.has("opt:Lamp.energy") and r.has("opt:Transform2D.pos.x") and !r.has("opt:Sprite2D.z"));
    r.typeText("Lamp.en");
    try r.click("opt:Lamp.energy");
    r.settle();
    {
        const a = r.world().get(behaviour.OnTouch, r.entity(4)).?.rules.slice()[0].actions.slice()[0].tween;
        try expect(a.entity.eql(r.entity(2)));
        try expectEqualStrings("Lamp.energy", a.path);
        try expectEqual(anim.Value{ .float = 7 }, a.to);
    }
    try r.click("variant:OnTouch.rules[0].actions[0].to");
    try expect(r.has("opt:float") and r.has("opt:int") and !r.has("opt:vec2"));
    r.press(c.ImGuiKey_Escape);
    try r.typeInto("num:OnTouch.rules[0].actions[0].to", "2");
    try r.typeInto("num:OnTouch.rules[0].actions[0].seconds", "0.5");
    try r.click("enum:OnTouch.rules[0].actions[0].ease");
    try r.click("opt:out_quad");
    r.settle();
    try expectLampTween(r);

    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[1]");
    try r.click("opt:play_clip");
    r.settle();
    try expect(!r.has("pick:OnTouch.rules[0].actions[1].path"));
    try r.click("enum:OnTouch.rules[0].actions[1].target");
    try r.click("opt:entity");
    try r.click("entity:OnTouch.rules[0].actions[1].entity");
    try expect(r.has("opt:hero  #5") and !r.has("opt:lamp  #2"));
    try r.click("opt:hero  #5");
    try r.click("pick:OnTouch.rules[0].actions[1].clip");
    try expect(r.has("opt:walk") and r.has("opt:hit"));
    try r.click("opt:hit");
    r.settle();
    {
        const n = r.notes(4, "OnTouch");
        try expect(!problem(&n, "rules[0].actions[1].clip: no clip 'hit'"));
        try expect(!problem(&n, "rules[0].actions[0]: no entity: pick the one the tween action changes"));
    }

    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".OnTouch = .{ .rules = .{ .{ .on = .enter, .other_has = \"\", .actions = .{ .{ .tween = .{ .target = .entity, .entity = 2, .path = \"Lamp.energy\", .to = .{ .float = 2 }, .seconds = 0.5, .ease = .out_quad } }, .{ .play_clip = .{ .target = .entity, .entity = 5, .clip = \"hit\" } } } } } }") != null);
    doc.reloadTimed(.{ .bytes = saved });
    r.settle();
    try expectLampTween(r);
    try expect(actionOf(r, 1).play_clip.entity.eql(r.entity(5)));
    try expectEqualStrings("hit", actionOf(r, 1).play_clip.clip);

    r.select(4);
    {
        const n = r.notes(4, "OnTouch");
        try expectEqual(@as(usize, 1), problems(&n));
        try expect(problem(&n, "no body and no collider: nothing touches this entity"));
    }
    try doc.removeComponent(.{ .ids = &.{2}, .comp = "Lamp" });
    r.select(4);
    const n = r.notes(4, "OnTouch");
    try expect(problem(&n, "rules[0].actions[0].entity: lamp has no Lamp"));
    try expectEqual(@as(usize, 2), problems(&n));
}

test "editor: an OnAction and an OnAnimEvent added in the Inspector take a list of rules; a rule picks its action from the game's or its event from the clips and the timeline of its entity; both are saved and reload, and a name that is not there, a missing animator and an action on the other entity are noted" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(5);
    for ([_][]const u8{ "OnAction", "OnAnimEvent" }) |comp| {
        const entry = doc.reg.find(comp).?;
        r.clickAt(r.ed.inspector.add_button.x, r.ed.inspector.add_button.y);
        r.clickAt(r.ed.inspector.add_option[entry].x, r.ed.inspector.add_option[entry].y);
    }
    try expect(r.world().has(behaviour.OnAction, r.entity(5)) and r.world().has(behaviour.OnAnimEvent, r.entity(5)));
    try expect(problem(&r.notes(5, "OnAction"), "no rules: the component does nothing"));
    try expect(problem(&r.notes(5, "OnAnimEvent"), "no rules: the component does nothing"));

    try r.click("list:OnAction.rules");
    try r.click("add:OnAction.rules");
    try r.click("add:OnAction.rules");
    r.settle();
    {
        const n = r.notes(5, "OnAction");
        try expect(problem(&n, "rules[0]: no action: pick the input action that starts the rule"));
        try expect(problem(&n, "rules[1]: no actions: the rule does nothing"));
        try expectEqual(@as(usize, 4), problems(&n));
    }
    try expect(!r.has("pick:OnAction.rules[0].other_has"));
    try r.click("pick:OnAction.rules[0].action");
    try expect(r.has("opt:use") and r.has("opt:jump"));
    try r.click("opt:use");
    try r.click("pick:OnAction.rules[1].action");
    try r.click("opt:jump");
    try r.click("list:OnAction.rules[0].actions");
    try r.click("add:OnAction.rules[0].actions");
    try r.click("enum:OnAction.rules[0].actions[0].target");
    try r.click("opt:other");
    r.settle();
    try expect(problem(&r.notes(5, "OnAction"), "rules[0].actions[0]: no other entity: this rule has none, so the destroy action does nothing"));

    try doc.addComponent(.{ .ids = &.{5}, .comp = "TimelinePlayer" });
    try doc.setField(5, "TimelinePlayer", "asset", @as([]const u8, "anim/fall.timeline"));
    r.select(5);
    try r.click("list:OnAnimEvent.rules");
    try r.click("add:OnAnimEvent.rules");
    try r.click("add:OnAnimEvent.rules");
    r.settle();
    try r.click("pick:OnAnimEvent.rules[0].event");
    try expect(r.has("opt:land") and r.has("opt:strike"));
    try r.click("opt:strike");
    try r.click("pick:OnAnimEvent.rules[1].event");
    try r.click("opt:land");
    try r.click("list:OnAnimEvent.rules[0].actions");
    try r.click("add:OnAnimEvent.rules[0].actions");
    try r.click("list:OnAnimEvent.rules[1].actions");
    try r.click("add:OnAnimEvent.rules[1].actions");
    r.settle();
    try expectEqual(@as(usize, 0), problems(&r.notes(5, "OnAnimEvent")));

    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".OnAction = .{ .rules = .{ .{ .action = \"use\", .touching = false, .other_has = \"\", .actions = .{ .{ .destroy = .{ .target = .other, .entity = null } } } }, .{ .action = \"jump\", .touching = false, .other_has = \"\", .actions = .{} } } }") != null);
    try expect(std.mem.find(u8, saved, ".OnAnimEvent = .{ .rules = .{ .{ .event = \"strike\", .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } } } }, .{ .event = \"land\", .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } } } } } }") != null);
    doc.reloadTimed(.{ .bytes = saved });
    r.settle();
    {
        const rules = r.world().get(behaviour.OnAction, r.entity(5)).?.rules.slice();
        try expectEqual(@as(usize, 2), rules.len);
        try expectEqualStrings("use", rules[0].action);
        try expectEqualStrings("jump", rules[1].action);
        try expect(!rules[0].touching);
        try std.testing.expectEqualSlices(behaviour.Action, &.{.{ .destroy = .{ .target = .other } }}, rules[0].actions.slice());
        const sent = r.world().get(behaviour.OnAnimEvent, r.entity(5)).?.rules.slice();
        try expectEqualStrings("strike", sent[0].event);
        try expectEqualStrings("land", sent[1].event);
        try std.testing.expectEqualSlices(behaviour.Action, &.{.{ .destroy = .{} }}, sent[1].actions.slice());
    }

    const edits = [_][2][]const u8{
        .{ ".action = \"use\", .touching = false", ".action = \"use\", .touching = true" },
        .{ ".action = \"jump\"", ".action = \"fly\"" },
        .{ ".event = \"land\"", ".event = \"gone\"" },
    };
    var text = try alloc.dupe(u8, saved);
    defer alloc.free(text);
    for (edits) |edit| {
        try expect(std.mem.find(u8, text, edit[0]) != null);
        const next = try std.mem.replaceOwned(u8, alloc, text, edit[0], edit[1]);
        alloc.free(text);
        text = next;
    }
    doc.reloadTimed(.{ .bytes = text });
    r.select(5);
    if (!r.has("pick:OnAction.rules[1].action")) try r.click("list:OnAction.rules");
    try expect(r.has("pick:OnAction.rules[0].other_has") and !r.has("pick:OnAction.rules[1].other_has"));
    {
        const n = r.notes(5, "OnAction");
        try expect(!problem(&n, "no other entity"));
        try expect(problem(&n, "no body and no collider: nothing touches this entity"));
    }
    try expect(problem(&r.notes(5, "OnAction"), "rules[1].action: the game has no input action 'fly'"));
    try expect(problem(&r.notes(5, "OnAnimEvent"), "rules[1].event: the animations of this entity send no event 'gone'"));
    try doc.removeComponent(.{ .ids = &.{5}, .comp = "TimelinePlayer" });
    try doc.removeComponent(.{ .ids = &.{5}, .comp = "SpriteAnimator2D" });
    r.select(5);
    try expect(problem(&r.notes(5, "OnAnimEvent"), "no TimelinePlayer, SpriteAnimator2D or AnimGraph: no animation sends events from this entity"));
}

fn actionOf(r: *Rig, i: usize) behaviour.Action {
    return r.world().get(behaviour.OnTouch, r.entity(4)).?.rules.slice()[0].actions.slice()[i];
}

fn expectLampTween(r: *Rig) !void {
    const a = actionOf(r, 0).tween;
    try expect(a.target == .entity and a.entity.eql(r.entity(2)));
    try expectEqualStrings("Lamp.energy", a.path);
    try expectEqual(anim.Value{ .float = 2 }, a.to);
    try expectEqual(@as(f32, 0.5), a.seconds);
    try expectEqual(anim.Ease.out_quad, a.ease);
}

test "editor: spawn, play_sound and change_scene actions added to an OnTouch in the Inspector pick their prefab, sound and scene from the files of the project, are saved and reload" {
    const r = try Rig.open();
    defer r.close();
    var root: [256]u8 = undefined;
    r.game.run_assets.files.setRoot(try r.scratch.pathOf(&root, "assets"));
    try r.scratch.write("assets/sfx/step.wav", "RIFF");
    try r.scratch.write("prefabs/box.scene", box_prefab);
    try r.scratch.write("scenes/other.scene", other_scene);
    r.ed.assets.scan(r.ed);
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{4}, .comp = "OnTouch" });
    r.select(4);
    try r.click("list:OnTouch.rules");
    try r.click("add:OnTouch.rules");
    try r.click("list:OnTouch.rules[0].actions");

    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[0]");
    try expect(r.has("opt:spawn") and r.has("opt:play_sound") and r.has("opt:change_scene"));
    try r.click("opt:spawn");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]: no prefab: pick the file the spawn action makes"));
    try expect(r.has("enum:OnTouch.rules[0].actions[0].target"));
    try r.click("asset:OnTouch.rules[0].actions[0].prefab");
    try expect(r.has("file:prefabs/box.scene") and r.has("file:scenes/other.scene") and !r.has("file:sfx/step.wav"));
    try r.click("file:prefabs/box.scene");
    r.settle();
    try expect(!problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]"));

    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[1]");
    try r.click("opt:play_sound");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0].actions[1]: no sound: pick the file the play_sound action plays"));
    try r.click("asset:OnTouch.rules[0].actions[1].sound");
    try expect(r.has("file:sfx/step.wav") and !r.has("file:prefabs/box.scene"));
    try r.click("file:sfx/step.wav");
    r.settle();
    try expect(!r.has("missing:OnTouch.rules[0].actions[1].sound"));

    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[2]");
    try r.click("opt:change_scene");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0].actions[2]: no scene: pick the file the change_scene action changes to"));
    try expect(!r.has("enum:OnTouch.rules[0].actions[2].target") and !r.has("entity:OnTouch.rules[0].actions[2].entity"));
    try r.click("asset:OnTouch.rules[0].actions[2].scene");
    try r.click("file:scenes/other.scene");
    r.settle();
    try expectWorldActions(r);
    {
        const n = r.notes(4, "OnTouch");
        try expectEqual(@as(usize, 1), problems(&n));
        try expect(problem(&n, "no body and no collider: nothing touches this entity"));
    }

    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    for ([_][]const u8{ ".prefab = \"prefabs/box.scene\"", ".sound = \"sfx/step.wav\"", ".{ .change_scene = .{ .scene = \"scenes/other.scene\" } }" }) |want| {
        try expect(std.mem.find(u8, saved, want) != null);
    }
    doc.reloadTimed(.{ .bytes = saved });
    r.settle();
    try expectWorldActions(r);

    r.select(4);
    try expect(r.has("asset:OnTouch.rules[0].actions[2].scene") and !r.has("missing:OnTouch.rules[0].actions[2].scene"));
    try expect(!r.has("enum:OnTouch.rules[0].actions[1].rolloff"));
    const live = r.world().get(behaviour.OnTouch, r.entity(4)).?;
    live.rules.buf[0].actions.buf[1].play_sound.positional = true;
    live.rules.buf[0].actions.buf[2].change_scene.scene = "scenes/gone.scene";
    r.settle();
    try expect(r.has("enum:OnTouch.rules[0].actions[1].rolloff"));
    try expect(r.has("missing:OnTouch.rules[0].actions[2].scene"));
}

fn expectWorldActions(r: *Rig) !void {
    try expectEqualStrings("prefabs/box.scene", actionOf(r, 0).spawn.prefab);
    try expectEqual(behaviour.Target.self, actionOf(r, 0).spawn.target);
    try expectEqualStrings("sfx/step.wav", actionOf(r, 1).play_sound.sound);
    try expectEqualStrings("scenes/other.scene", actionOf(r, 2).change_scene.scene);
}

test "editor: a send action added in the Inspector takes a typed name and has no target; a second send action lists the names the scene sends already and picks one; both are saved and reload, and a send with no name is noted" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{4}, .comp = "OnTouch" });
    try doc.addComponent(.{ .ids = &.{5}, .comp = "OnStart" });
    r.select(4);
    try r.click("list:OnTouch.rules");
    try r.click("add:OnTouch.rules");
    try r.click("list:OnTouch.rules[0].actions");
    try r.click("add:OnTouch.rules[0].actions");
    try r.click("variant:OnTouch.rules[0].actions[0]");
    try r.click("opt:send");
    r.settle();
    try expect(problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]: no name: type the name the send action sends"));
    try expect(!r.has("enum:OnTouch.rules[0].actions[0].target") and !r.has("entity:OnTouch.rules[0].actions[0].entity"));
    try r.click("pick:OnTouch.rules[0].actions[0].name");
    try expect(!r.has("opt:seed_eaten"));
    r.typeText("seed_eaten");
    try r.click("typed:OnTouch.rules[0].actions[0].name");
    r.settle();
    try expectEqualStrings("seed_eaten", actionOf(r, 0).send.name);
    try expect(!problem(&r.notes(4, "OnTouch"), "rules[0].actions[0]"));

    r.select(5);
    try r.click("list:OnStart.rules");
    try r.click("add:OnStart.rules");
    try r.click("list:OnStart.rules[0].actions");
    try r.click("add:OnStart.rules[0].actions");
    try r.click("variant:OnStart.rules[0].actions[0]");
    try r.click("opt:send");
    try r.click("pick:OnStart.rules[0].actions[0].name");
    try expect(r.has("opt:seed_eaten"));
    try r.click("opt:seed_eaten");
    r.settle();
    try expectEqual(@as(usize, 0), problems(&r.notes(5, "OnStart")));

    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".OnTouch = .{ .rules = .{ .{ .on = .enter, .other_has = \"\", .actions = .{ .{ .send = .{ .name = \"seed_eaten\" } } } } } }") != null);
    try expect(std.mem.find(u8, saved, ".OnStart = .{ .rules = .{ .{ .actions = .{ .{ .send = .{ .name = \"seed_eaten\" } } } } } }") != null);
    doc.reloadTimed(.{ .bytes = saved });
    r.settle();
    try expectEqualStrings("seed_eaten", actionOf(r, 0).send.name);
    try expectEqualStrings("seed_eaten", r.world().get(behaviour.OnStart, r.entity(5)).?.rules.slice()[0].actions.slice()[0].send.name);
}

fn drawn(r: *const Rig, key: []const u8) usize {
    const marks = &r.ed.inspector.marks;
    var n: usize = 0;
    for (marks.marks[0..marks.mark_n]) |*mk| n += @intFromBool(std.mem.eql(u8, mk.key[0..mk.len], key));
    return n;
}

test "editor: the name list of a send action offers the names sent in the other open tabs, a scene, a prefab it instances and a prefab tab, each once, and a name authored in another tab after the list was shown" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{ 4, 5 }, .comp = "OnStart" });
    for ([_]u32{ 4, 5 }) |sid| {
        r.select(sid);
        if (!r.has("add:OnStart.rules")) try r.click("list:OnStart.rules");
        try r.click("add:OnStart.rules");
        if (!r.has("add:OnStart.rules[0].actions")) try r.click("list:OnStart.rules[0].actions");
        try r.click("add:OnStart.rules[0].actions");
        try r.click("variant:OnStart.rules[0].actions[0]");
        try r.click("opt:send");
    }
    r.ed.tabs.open(r.ed, "scenes/signals.scene");
    r.ed.tabs.open(r.ed, "prefabs/chime.scene");
    r.ed.tabs.switchTo(r.ed, 0);
    r.select(4);
    try r.click("pick:OnStart.rules[0].actions[0].name");
    try expect(r.has("opt:door_opened") and r.has("opt:box_broken") and r.has("opt:bell_rung") and !r.has("opt:late"));
    try expectEqual(@as(usize, 1), drawn(r, "opt:seed_eaten"));
    try r.click("opt:seed_eaten");
    r.settle();
    try expectEqualStrings("seed_eaten", r.world().get(behaviour.OnStart, r.entity(4)).?.rules.slice()[0].actions.slice()[0].send.name);
    r.select(5);
    try r.click("pick:OnStart.rules[0].actions[0].name");
    r.typeText("seed");
    try expectEqual(@as(usize, 1), drawn(r, "opt:seed_eaten"));
    try expect(!r.has("opt:door_opened"));
    try r.click("opt:seed_eaten");

    r.ed.tabs.switchTo(r.ed, 1);
    r.select(1);
    if (!r.has("pick:OnStart.rules[0].actions[0].name")) try r.click("list:OnStart.rules");
    if (!r.has("pick:OnStart.rules[0].actions[0].name")) try r.click("list:OnStart.rules[0].actions");
    try r.click("pick:OnStart.rules[0].actions[0].name");
    r.typeText("late");
    try r.click("typed:OnStart.rules[0].actions[0].name");
    r.ed.tabs.switchTo(r.ed, 0);
    r.select(4);
    try r.click("pick:OnStart.rules[0].actions[0].name");
    try expect(r.has("opt:late") and !r.has("opt:door_opened") and r.has("opt:box_broken") and r.has("opt:bell_rung"));
    try expectEqual(@as(usize, 1), drawn(r, "opt:seed_eaten"));
}

test "editor: an OnStart and an OnTimer added in the Inspector take a list of rules; a timer rule takes its seconds, its times and its clock; both are saved and reload, the state they keep while the game runs is not listed, and a rule with no actions or an action on the other entity is noted" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    r.select(4);
    for ([_][]const u8{ "OnStart", "OnTimer" }) |comp| {
        const entry = doc.reg.find(comp).?;
        r.clickAt(r.ed.inspector.add_button.x, r.ed.inspector.add_button.y);
        r.clickAt(r.ed.inspector.add_option[entry].x, r.ed.inspector.add_option[entry].y);
    }
    try expect(r.world().has(behaviour.OnStart, r.entity(4)) and r.world().has(behaviour.OnTimer, r.entity(4)));
    try expect(problem(&r.notes(4, "OnStart"), "no rules: the component does nothing"));
    try expect(problem(&r.notes(4, "OnTimer"), "no rules: the component does nothing"));

    try r.click("list:OnStart.rules");
    try r.click("add:OnStart.rules");
    r.settle();
    try expect(problem(&r.notes(4, "OnStart"), "rules[0]: no actions: the rule does nothing"));
    try r.click("list:OnStart.rules[0].actions");
    try r.click("add:OnStart.rules[0].actions");
    r.settle();
    try expectEqual(@as(usize, 0), problems(&r.notes(4, "OnStart")));
    try r.click("enum:OnStart.rules[0].actions[0].target");
    try r.click("opt:other");
    r.settle();
    try expect(problem(&r.notes(4, "OnStart"), "rules[0].actions[0]: no other entity: this rule has none, so the destroy action does nothing"));

    try r.click("list:OnTimer.rules");
    try r.click("add:OnTimer.rules");
    try r.click("add:OnTimer.rules");
    r.settle();
    try r.typeInto("num:OnTimer.rules[0].seconds", "0.5");
    try r.typeInto("num:OnTimer.rules[0].times", "0");
    try r.click("enum:OnTimer.rules[0].clock");
    try expect(r.has("opt:scaled") and r.has("opt:unscaled"));
    try r.click("opt:unscaled");
    try r.click("list:OnTimer.rules[0].actions");
    try r.click("add:OnTimer.rules[0].actions");
    r.settle();
    {
        const n = r.notes(4, "OnTimer");
        try expect(problem(&n, "rules[1]: no actions: the rule does nothing"));
        try expectEqual(@as(usize, 1), problems(&n));
    }
    try expect(r.has("label:OnTimer.rules[0].seconds") and r.has("list:OnStart.rules"));
    try expect(!r.has("label:OnStart.ran"));
    for ([_][]const u8{ "timers", "runs" }) |name| {
        var key: [32]u8 = undefined;
        for ([_][]const u8{ "label", "list", "num" }) |kind| try expect(!r.has(try std.mem.print(&key, "{s}:OnTimer.{s}", .{ kind, name })));
    }

    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".OnStart = .{ .rules = .{ .{ .actions = .{ .{ .destroy = .{ .target = .other, .entity = null } } } } } }") != null);
    try expect(std.mem.find(u8, saved, ".OnTimer = .{ .rules = .{ .{ .seconds = 0.5, .times = 0, .clock = .unscaled, .actions = .{ .{ .destroy = .{ .target = .self, .entity = null } } } }, .{ .seconds = 0, .times = 1, .clock = .scaled, .actions = .{} } } }") != null);
    doc.reloadTimed(.{ .bytes = saved });
    r.settle();
    const start = r.world().get(behaviour.OnStart, r.entity(4)).?;
    try expect(!start.ran);
    try std.testing.expectEqualSlices(behaviour.Action, &.{.{ .destroy = .{ .target = .other } }}, start.rules.slice()[0].actions.slice());
    const rules = r.world().get(behaviour.OnTimer, r.entity(4)).?.rules.slice();
    try expectEqual(@as(usize, 2), rules.len);
    try expectEqual(@as(f32, 0.5), rules[0].seconds);
    try expectEqual(@as(u32, 0), rules[0].times);
    try expectEqual(timer.Clock.unscaled, rules[0].clock);
    try std.testing.expectEqualSlices(behaviour.Action, &.{.{ .destroy = .{} }}, rules[0].actions.slice());
    try expectEqual(@as(u32, 1), rules[1].times);
}

test "editor: the first row added to a slice of structs in the Inspector has the defaults of the struct, and the next row is a copy of the row above" {
    const r = try Rig.open();
    defer r.close();
    const doc = &r.ed.doc;
    try doc.addComponent(.{ .ids = &.{4}, .comp = "Route" });
    r.select(4);
    try r.click("list:Route.stops");
    try r.click("add:Route.stops");
    r.settle();
    try std.testing.expectEqualDeep(@as([]const Stop, &.{.{}}), r.world().get(Route, r.entity(4)).?.stops);
    try r.typeInto("num:Route.stops[0].wait", "4");
    try r.click("add:Route.stops");
    r.settle();
    try std.testing.expectEqualDeep(@as([]const Stop, &.{ .{ .wait = 4 }, .{ .wait = 4 } }), r.world().get(Route, r.entity(4)).?.stops);
    try doc.save();
    const saved = try r.scratch.read("scenes/t.scene");
    defer fileio.alloc.free(saved);
    try expect(std.mem.find(u8, saved, ".Route = .{ .stops = .{ .{ .wait = 4, .loop = true, .name = \"\" }, .{ .wait = 4, .loop = true, .name = \"\" } } }") != null);
}
