//! Editor tests of the 3D Scene view. A small 3D game (cubes, a rotated and scaled parent, a light, a
//! trigger box) is opened in the document, and the real Scene view is drawn in a headless Dear ImGui
//! context that is fed mouse and key events frame by frame: the tests click, drag the gizmo, fly the
//! camera and check what the document and the world hold afterwards. Names start with "editor:".
const camera3d = @import("../camera3d.zig");
const debug = @import("../debug.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fields_mod = @import("fields.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const host_mod = @import("host.zig");
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const p3 = @import("../physics3d/physics3d.zig");
const render3d_assets = @import("../render3d/assets.zig");
const render3d_attach = @import("../render3d/attach.zig");
const render3d_comps = @import("../render3d/components.zig");
const render3d_import = @import("../render3d/model_import.zig");
const render3d_render = @import("../render3d/render.zig");
const rg = @import("../rendergraph/rendergraph.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const stm = @import("sokol").time;
const test_scratch = @import("../test_scratch.zig");
const tr = @import("../transform.zig");
const c = ig.c;
const Assets = @import("Assets.zig");
const cam3 = @import("cam3.zig");
const context_mod = @import("context.zig");
const Editor = @import("Editor.zig");
const FieldRows = @import("FieldRows.zig");
const gizmo = @import("gizmo.zig");
const ik_overlay = @import("ik_overlay.zig");
const nav3d = @import("../nav3d/nav3d.zig");
const Navigation = @import("Navigation.zig");
const pick3 = @import("pick3.zig");
const render3d_collider = @import("../render3d/collider.zig");
const scene3 = @import("scene3.zig");
const steering = @import("../steering/steering.zig");
const View3d = @import("View3d.zig");

const alloc = std.testing.allocator;
const Vec3 = m3.Vec3;
const Quat = m3.Quat;
const Scratch = test_scratch.Scratch;
const ImVec2 = ig.ImVec2;

const Layer = enum { world, trigger };
// zlinter-disable-next-line declaration_naming - zlinter cannot resolve a type that comes from a generic call or an alias, so it reads the TitleCase type name as a constant
const Collider = p3.Layers(Layer).Collider3D;

/// Ids: 1 and 6 are cubes that overlap along the view (6 is behind 1), 2 is a parent turned a quarter
/// about y and scaled by two with the cube 3 below it, 4 a point light, 5 a trigger box, 7 the ground.
pub const scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "box a", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 0 } },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 2, .name = "pivot", .components = .{
    \\            .Transform3D = .{ .pos = .{ 6, 0, 2 }, .rot_deg = .{ 0, 90, 0 }, .scale = .{ 2, 2, 2 } },
    \\        } },
    \\        .{ .id = 3, .name = "box b", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 0 } },
    \\            .ChildOf = .{ .parent = 2 },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 4, .name = "lamp", .components = .{
    \\            .Transform3D = .{ .pos = .{ -5, 3, 0 } },
    \\            .PointLight3D = .{ .range = 5 },
    \\        } },
    \\        .{ .id = 5, .name = "zone", .components = .{
    \\            .Transform3D = .{ .pos = .{ -5, 1, -4 } },
    \\            .Collider3D = .{ .shape = .{ .box = .{ 1, 1, 1 } }, .layer = .trigger, .is_trigger = true },
    \\        } },
    \\        .{ .id = 6, .name = "box c", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, -0.4 } },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 7, .name = "ground", .components = .{
    \\            .Transform3D = .{ .scale = .{ 20, 1, 20 } },
    \\            .Mesh3D = .{ .mesh = "builtin:ground" },
    \\        } },
    \\    },
    \\}
    \\
;

/// Two scenes that instance prefabs/cube.scene, each somewhere else and turned; a floor, a box and a
/// sun around it.
fn ctxScene(comptime at: []const u8, comptime rot: []const u8, comptime box: []const u8) [:0]const u8 {
    return ".{\n    .version = 1,\n    .entities = .{\n" ++
        "        .{ .id = 1, .name = \"floor\", .components = .{ .Transform3D = .{ .scale = .{ 20, 1, 20 } }, .Mesh3D = .{ .mesh = \"builtin:ground\" } } },\n" ++
        "        .{ .id = 2, .name = \"box\", .components = .{ .Transform3D = .{ .pos = " ++ box ++ " }, .Mesh3D = .{ .mesh = \"builtin:cube\" } } },\n" ++
        "        .{ .id = 3, .name = \"sun\", .components = .{ .Transform3D = .{ .rot_deg = .{ -38.91, -47.73, 0 } }, .DirectionalLight3D = .{} } },\n" ++
        "        .{ .id = 4, .name = \"inst\", .prefab = \"prefabs/cube.scene\", .components = .{ .Transform3D = .{ .pos = " ++ at ++ ", .rot_deg = " ++ rot ++ " } } },\n" ++
        "    },\n}\n";
}

const ctx_scene_a = ctxScene(".{ 6, 0, 2 }", ".{ 0, 90, 0 }", ".{ 0, 0.5, 0 }");
const ctx_scene_b = ctxScene(".{ -3, 1, 0 }", ".{ 0, 0, 0 }", ".{ 1, 0.5, 1 }");

const prefab_files = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/cube.scene", .bytes =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{},
    \\    .Mesh3D = .{ .mesh = "builtin:cube" },
    \\} }
    },
    .{ .path = "scenes/t3.scene", .bytes = ctx_scene_a },
    .{ .path = "scenes/other.scene", .bytes = ctx_scene_b },
    .{ .path = "prefabs/lamp.scene", .bytes =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{},
    \\    .PointLight3D = .{ .range = 5 },
    \\} }
    },
    .{ .path = "prefabs/shrine.scene", .bytes =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{},
    \\    .Mesh3D = .{ .mesh = "builtin:cube" },
    \\} }
    },
    .{ .path = "prefabs/holder.scene", .bytes =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "holder", .components = .{ .Transform3D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/rig.scene", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 5 } },
    \\            .ChildOf = .{ .parent = 1 },
    \\        } },
    \\    },
    \\}
    \\
    },
    .{ .path = "prefabs/rig_variant.scene", .bytes =
    \\.{ .version = 1, .prefab = "prefabs/rig.scene", .components = .{ .Transform3D = .{ .pos = .{ 0, 0, 1 } } } }
    \\
    },
    .{ .path = "prefabs/rig.scene", .bytes =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "rig", .components = .{ .Transform3D = .{} } },
    \\        .{ .local = 2, .name = "arm", .components = .{
    \\            .Transform3D = .{ .pos = .{ 1, 0, 0 } },
    \\            .ChildOf = .{ .parent = 1 },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .local = 3, .name = "hand", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 1, 0 } },
    \\            .ChildOf = .{ .parent = 2 },
    \\            .PointLight3D = .{ .range = 5 },
    \\        } },
    \\        .{ .local = 4, .name = "lamp", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 2 } },
    \\            .ChildOf = .{ .parent = 1 },
    \\            .PointLight3D = .{ .range = 7 },
    \\        } },
    \\    },
    \\}
    \\
    },
};

const Game3 = struct {
    /// On the heap, and a new one on every reload, as a game that rebuilds its state does: a pointer to
    /// the old world is a pointer to freed memory.
    world: *ecs.World,
    prefabs: scene.Prefabs,
    loaded: scene.LoadResult,
    source: scene.EmbeddedSource = .{ .files = &prefab_files },
    /// For tests that save files and read them back through the game: the files live on disk.
    disk: scene.DiskSource = .{ .root = "" },
    files: scene.LayeredSource = .{ .first = scene.Source.none, .second = scene.Source.none },
    on_disk: bool = false,
    nav: bool = false,
    /// Adds the game's own systems to each world it makes.
    install: ?*const fn (w: *ecs.World) void = null,
    reg: scene.Registry,
    shapes: debug.Shapes = .{},
    link: ecs.RunLink = .{ .gpa = alloc },

    fn registry(nav: bool) scene.Registry {
        if (nav) return scene.Registry.init(scene.gameComponents(.{ Collider, render3d_collider.ModelCollider(Layer) }));
        return scene.Registry.init(scene.gameComponents(.{Collider}));
    }

    fn ownSource(g: *Game3) scene.Source {
        g.files.second = if (g.on_disk) g.disk.source() else g.source.source();
        return g.files.source();
    }

    fn load(g: *Game3, text: []const u8) !void {
        const w = try alloc.create(ecs.World);
        errdefer alloc.destroy(w);
        g.link.debug = &g.shapes;
        w.* = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = &g.link });
        g.world = w;
        tr.install3D(g.world);
        render3d_render.install(g.world);
        if (g.install) |install| install(g.world);
        if (g.nav) {
            render3d_collider.install(g.world, Layer);
            nav3d.install(g.world);
            nav3d.bakeFrom(g.world, Layer);
        }
        const z = try scene.dupeZ(alloc, text);
        defer alloc.free(z);
        var diag: scene.Diag = .{};
        g.loaded = scene.loadBytes(g.world, &g.prefabs, "scenes/t3.scene", z, .{ .diag = &diag }) catch |err| {
            log.err("{s}\n", .{diag.message()});
            return err;
        };
        // Models are resolved and world transforms computed by a tick, as the game's frames do.
        if (!g.nav) g.world.update(0);
    }

    fn destroy(g: *Game3) void {
        g.loaded.deinit();
        g.world.deinit();
        alloc.destroy(g.world);
        g.link.deinit();
        g.shapes.deinit();
    }

    pub fn editorWorld(g: *Game3) *ecs.World {
        return g.world;
    }
    pub fn editorOverlay(_: *Game3, world: *ecs.World) void {
        var q = world.query(.{ scene.Name, tr.GlobalTransform3D }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(scene.Name), ch.slice(tr.GlobalTransform3D)) |n, g| {
                if (!std.mem.eql(u8, n.str, "box a")) continue;
                debug.of(world).box(.{ .min = g.pos.sub(Vec3.v(1, 1, 1)), .max = g.pos.add(Vec3.v(1, 1, 1)) }, .{});
            }
        }
        debug.of(world).line2d(.{ .x = 0, .y = 0 }, .{ .x = 8, .y = 0 }, .{});
    }
    pub fn editorScene(g: *Game3) host_mod.SceneRefs {
        return .{ .prefabs = &g.prefabs, .loaded = &g.loaded };
    }
    pub fn editorReload(g: *Game3, bytes: []const u8) void {
        // The new world is made before the old one is freed, so it never lands at the old address.
        // A new prefab cache too, reading the game's own source, as hero3d's `Sim.create` does.
        const old_world = g.world;
        var old_loaded = g.loaded;
        var old_prefabs = g.prefabs;
        g.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &g.reg, .source = g.ownSource() });
        g.load(bytes) catch @panic("the editor handed over a scene that does not load");
        old_loaded.deinit();
        old_world.deinit();
        alloc.destroy(old_world);
        old_prefabs.deinit();
    }
    pub fn editorFiles(g: *Game3) *scene.Source {
        return &g.files.first;
    }
};

/// The document of the 3D game and the headless Dear ImGui context the Scene view is drawn in.
pub const Harness = struct {
    gpa: std.mem.Allocator,
    scratch: Scratch,
    game: *Game3,
    gx: *gfx.Gfx,
    loaded: *RunAssets,
    ed: *Editor,
    ctx: *c.ImGuiContext,
    /// Draw the Hierarchy too, as the editor's frame does.
    hierarchy: bool = false,
    /// Draw the Inspector too.
    inspector: bool = false,
    assets: bool = false,
    menu: bool = false,
    view: ImVec2,
    shortcuts: bool = false,
    graph_path: [512]u8 = undefined,

    fn createNav(text: []const u8) !*Harness {
        return create(.{ .gpa = alloc, .text = text, .nav = true });
    }

    /// The prefab and scene files are written to the source directory first and the game reads them
    /// from there, so what the editor saves is what the next load sees.
    pub fn createDisk(text: []const u8) !*Harness {
        return create(.{ .gpa = alloc, .text = text, .disk = true });
    }

    pub fn createDiskWith(o: struct { text: []const u8, install: *const fn (w: *ecs.World) void }) !*Harness {
        return create(.{ .gpa = alloc, .text = o.text, .disk = true, .install = o.install });
    }

    pub fn create(o: struct { gpa: std.mem.Allocator, text: []const u8, disk: bool = false, nav: bool = false, files: []const scene.EmbeddedFile = &.{}, asset_root: []const u8 = "", scratch_assets: bool = false, grid: ?f32 = null, install: ?*const fn (w: *ecs.World) void = null }) !*Harness {
        const h = try o.gpa.create(Harness);
        errdefer o.gpa.destroy(h);
        h.gpa = o.gpa;
        h.view = ig.v2(1000, 700);
        h.scratch = try Scratch.init();
        errdefer h.scratch.deinit();
        const source_dir = h.scratch.path();
        if (o.disk) {
            for (prefab_files) |pf| try h.scratch.write(pf.path, pf.bytes);
            try h.scratch.write("scenes/t3.scene", o.text);
        }
        for (o.files) |f| try h.scratch.write(f.path, f.bytes);
        h.game = try alloc.create(Game3);
        h.game.source = .{ .files = &prefab_files };
        h.game.files = .{ .first = scene.Source.none, .second = scene.Source.none };
        h.game.disk = .{ .root = source_dir };
        h.game.on_disk = o.disk;
        h.game.nav = o.nav;
        h.game.install = o.install;
        h.game.reg = Game3.registry(o.nav);
        h.game.shapes = .{};
        h.gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
        h.loaded = try RunAssets.create(.{ .gpa = alloc });
        h.loaded.files.setRoot(if (o.scratch_assets) source_dir else o.asset_root);
        h.game.link = .{ .gpa = alloc, .gfx = h.gx, .assets = h.loaded, .editing = true };
        h.game.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &h.game.reg, .source = h.game.ownSource() });
        try h.game.load(o.text);
        h.ed = try Editor.create(.{ .gpa = alloc, .config = .{
            .host = host_mod.Host.from(Game3, h.game),
            .scene_path = "scenes/t3.scene",
            .source_dir = source_dir,
            .new_entity_components = &.{"Transform3D"},
            .grid = o.grid,
        }, .gfx = h.gx, .assets = h.loaded });
        h.ed.dpi_override = 1;
        h.ed.doc = doc_mod.Doc.init(alloc, h.ed.opts.boundHost(), .{ .scene_path = "scenes/t3.scene", .source_dir = source_dir, .new_entity_components = &.{"Transform3D"}, .console = &h.ed.console });
        h.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(1000, 700);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures | c.ImGuiBackendFlags_RendererHasVtxOffset;
        io.*.ConfigWindowsMoveFromTitleBarOnly = true;
        h.settle();
        return h;
    }

    pub fn deinit(h: *Harness) void {
        c.igDestroyContext(h.ctx);
        h.ed.doc.deinit();
        h.ed.view3d.hits.deinit(alloc);
        h.ed.assets.deinit(alloc);
        h.ed.scatter.deinit(alloc);
        h.ed.paste_sources.sids.deinit(alloc);
        h.ed.items.deinit(alloc);
        h.ed.tabs.deinit(alloc);
        h.game.destroy();
        h.gx.destroy();
        h.game.prefabs.deinit();
        alloc.destroy(h.game);
        h.ed.destroy();
        h.loaded.destroy();
        h.scratch.deinit();
        h.gpa.destroy(h);
    }

    /// One frame of the editor as `hookFrame` runs it, with the Scene view as the only panel.
    pub fn frame(h: *Harness) void {
        const ed = h.ed;
        c.igNewFrame();
        View3d.beginFrame();
        ed.view3d.cam_move.step(&ed.view3d.cam, 1.0 / 60.0);
        ed.closeIdleEdit();
        ed.tabs.applyRequests(ed);
        context_mod.attach3D(ed.doc.context, ed.gx);
        ed.doc.updateEdit(1.0 / 60.0) catch |err| @panic(@errorName(err));
        ed.doc.list(&ed.items) catch |err| @panic(@errorName(err));
        ed.is3d = scene3.is3d(&ed.doc, ed.items.items);
        if (h.shortcuts) ed.shortcuts();
        if (h.menu) ed.mainMenu();
        c.igSetNextWindowPos(ig.v2(0, if (h.menu) 32 else 0), 0);
        c.igSetNextWindowSize(h.view, 0);
        ed.viewport.sceneView(ed);
        if (h.hierarchy) {
            c.igSetNextWindowPos(ig.v2(0, 0), 0);
            c.igSetNextWindowSize(ig.v2(300, 400), 0);
            ed.hierarchy.draw(ed);
        }
        if (h.inspector) {
            c.igSetNextWindowPos(ig.v2(600, 0), 0);
            c.igSetNextWindowSize(ig.v2(400, 700), 0);
            ed.inspector.draw(ed);
        }
        if (h.assets) {
            c.igSetNextWindowPos(ig.v2(0, 400), 0);
            c.igSetNextWindowSize(ig.v2(300, 300), 0);
            ed.assets.sync(.{ .ed = ed, .dt = 0 });
            ed.assets.draw(ed);
        }
        if (ed.doc.mode == .edit) tr.propagateAll(ed.doc.world());
        c.igEndFrame();
    }

    pub fn settle(h: *Harness) void {
        for (0..3) |_| h.frame();
    }

    pub fn sid(h: *Harness, name: []const u8) u32 {
        var q = h.game.world.query(.{ scene.Name, scene.SceneId }).chunks();
        while (q.next()) |ch| {
            for (ch.slice(scene.Name), ch.slice(scene.SceneId)) |n, s| if (std.mem.eql(u8, n.str, name)) return s.id;
        }
        return 0;
    }

    pub fn local(h: *Harness, sid_: u32) tr.Transform3D {
        return h.ed.doc.getTransform3D(sid_) catch |err| @panic(@errorName(err));
    }

    pub fn world(h: *Harness, sid_: u32) tr.GlobalTransform3D {
        return tr.computeWorld3D(h.game.world, h.ed.doc.entity(sid_).?).?;
    }

    // ---- input: events are queued, then a frame or two runs them

    pub fn mouseTo(h: *Harness, p: ImVec2) void {
        c.ImGuiIO_AddMousePosEvent(ig.io(), p.x, p.y);
        h.frame();
        h.frame();
    }

    pub fn button(h: *Harness, o: struct { b: c_int, down: bool }) void {
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), o.b, o.down);
        h.frame();
        h.frame();
    }

    pub fn key(h: *Harness, o: struct { k: c.ImGuiKey, down: bool }) void {
        c.ImGuiIO_AddKeyEvent(ig.io(), o.k, o.down);
        h.frame();
    }

    pub fn press(h: *Harness, k: c.ImGuiKey) void {
        h.key(.{ .k = k, .down = true });
        h.key(.{ .k = k, .down = false });
    }

    pub fn typeText(h: *Harness, chars: [:0]const u8) void {
        c.ImGuiIO_AddInputCharactersUTF8(ig.io(), chars.ptr);
        h.frame();
        h.frame();
    }

    pub fn click3(h: *Harness, p: Vec3) void {
        h.click(h.screen(p));
        h.settle();
    }

    pub fn click(h: *Harness, p: ImVec2) void {
        h.mouseTo(p);
        h.button(.{ .b = 0, .down = true });
        h.button(.{ .b = 0, .down = false });
    }

    /// Moves the pointer along a straight line, a frame per step.
    pub fn dragTo(h: *Harness, from: ImVec2, to: ImVec2, steps: usize) void {
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            c.ImGuiIO_AddMousePosEvent(ig.io(), from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t);
            h.frame();
            h.frame();
        }
    }

    /// Where world point `p` is in the window now.
    pub fn screen(h: *Harness, p: Vec3) ImVec2 {
        return h.ed.view3d.screenPos(p).?;
    }

    /// Puts the camera where the tests expect it: in front of the cubes, close enough that a cube is
    /// large on the screen.
    pub fn placeCamera(h: *Harness) void {
        h.ed.view3d.cam = .{ .eye = Vec3.v(1.47, 1.83, 4.04), .yaw = 0.35, .pitch = -0.3, .dist = 4.5 };
        h.settle();
    }

    /// The whole scene in view, every object small.
    pub fn wideCamera(h: *Harness) void {
        h.ed.view3d.cam = .{ .eye = Vec3.v(2, 5.3, 13.1), .yaw = 0, .pitch = -0.35, .dist = 14 };
        h.settle();
    }

    /// A click point on the screen that is on box a and away from the gizmo's axes: a lower corner.
    pub fn cubeSpot(h: *Harness) ImVec2 {
        return h.screen(Vec3.v(0.3, 0.9, 0.5));
    }

    /// Finds how far along the screen direction `dir` from `origin` the pointer is over the gizmo's
    /// handle, by moving it out in small steps.
    pub fn handleAt(h: *Harness, origin: ImVec2, dir: ImVec2) ?ImVec2 {
        var off: f32 = 18;
        while (off < 80) : (off += 3) {
            const p = ImVec2{ .x = origin.x + dir.x * off, .y = origin.y + dir.y * off };
            h.mouseTo(p);
            if (gizmo.isOver()) return p;
        }
        return null;
    }

    fn notesOf(h: *Harness, T: type, scene_id: u32, buf: []u8, bad: *usize) []const u8 {
        const w = h.ed.doc.world();
        const entry = h.ed.doc.reg.indexOf(T).?;
        var notes: scene.Notes = .{};
        h.ed.navigation.sync(&h.ed.doc);
        fields_mod.notesOf(&h.ed.doc.reg.entries[entry], w, h.ed.doc.entity(scene_id).?, &notes);
        var n: usize = 0;
        bad.* = 0;
        for (notes.all()) |*row| {
            const line = std.mem.print(buf[n..], "{s}\n", .{row.message()}) catch break;
            n += line.len;
            if (!row.ok) bad.* += 1;
        }
        return buf[0..n];
    }
};

pub fn expectNear(want: f32, got: f32, eps: f32) !void {
    if (@abs(want - got) > eps) {
        log.err("expected {d:.5}, got {d:.5}\n", .{ want, got });
        return error.TestExpectedApprox;
    }
}

fn expectVec(want: Vec3, got: Vec3, eps: f32) !void {
    try expectNear(want.x, got.x, eps);
    try expectNear(want.y, got.y, eps);
    try expectNear(want.z, got.z, eps);
}

fn norm2(a: ImVec2, b: ImVec2) ImVec2 {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const l = @sqrt(dx * dx + dy * dy);
    return .{ .x = dx / l, .y = dy / l };
}

// ---------------------------------------------------------------------------- tests

test "editor: a 3D scene opens in the 3D Scene view, framed whole, and the view is not saved" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    try std.testing.expect(h.ed.is3d);
    try std.testing.expect(h.ed.view3d.cam_placed);
    // Everything that has a position is inside the panel on the first view.
    for (h.ed.items.items) |it| {
        const g = h.world(it.sid);
        const p = h.ed.view3d.screenPos(g.pos) orelse return error.BehindTheCamera;
        try std.testing.expect(p.x > h.ed.viewport.scene.pos.x and p.x < h.ed.viewport.scene.pos.x + h.ed.viewport.scene.size.x);
        try std.testing.expect(p.y > h.ed.viewport.scene.pos.y and p.y < h.ed.viewport.scene.pos.y + h.ed.viewport.scene.size.y);
    }
    // The Scene view draws from the editor camera; the camera is no part of the document.
    const req = h.ed.gx.viewRequest(1);
    try std.testing.expect(req.view3d != null);
    try expectVec(h.ed.view3d.cam.eye, req.view3d.?.pos, 1e-6);
    const before = try h.ed.doc.sceneBytes();
    defer alloc.free(before);
    h.ed.view3d.cam.eye = h.ed.view3d.cam.eye.add(Vec3.v(1, 2, 3));
    h.settle();
    const after = try h.ed.doc.sceneBytes();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: a 3D scene wider than it is tall opens with every entity's box inside a Scene view taller than it is wide" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    ig.io().*.DisplaySize = ig.v2(320, 900);
    h.view = ig.v2(320, 900);
    h.ed.view3d.cam_placed = false;
    h.settle();
    try std.testing.expect(h.ed.view3d.cam_placed);
    const view = h.ed.viewport.scene;
    try std.testing.expect(view.size.y > 2 * view.size.x);
    for (h.ed.items.items) |it| {
        const b = scene3.ownBounds(&h.ed.doc, it.e) orelse continue;
        for (0..8) |i| {
            const corner = Vec3.v(if (i & 1 == 0) b.min.x else b.max.x, if (i & 2 == 0) b.min.y else b.max.y, if (i & 4 == 0) b.min.z else b.max.z);
            const p = h.ed.view3d.screenPos(corner) orelse return error.BehindTheCamera;
            try std.testing.expect(p.x >= view.pos.x and p.x <= view.pos.x + view.size.x);
            try std.testing.expect(p.y >= view.pos.y and p.y <= view.pos.y + view.size.y);
        }
    }
}

test "editor: a click picks the model under the cursor, a light, and a collider without a mesh" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    h.click(h.screen(Vec3.v(0, 0.5, 0.5)));
    try std.testing.expectEqual(@as(?u32, h.sid("box a")), h.ed.doc.primary());
    h.click(h.screen(Vec3.v(6, 1, 2)));
    try std.testing.expectEqual(@as(?u32, h.sid("box b")), h.ed.doc.primary());
    // The light has no extent: its icon is picked.
    h.click(h.screen(Vec3.v(-5, 3, 0)));
    try std.testing.expectEqual(@as(?u32, h.sid("lamp")), h.ed.doc.primary());
    // The trigger box has a shape and no model.
    h.click(h.screen(Vec3.v(-5, 1, -4)));
    try std.testing.expectEqual(@as(?u32, h.sid("zone")), h.ed.doc.primary());
    // Empty sky selects nothing.
    h.click(.{ .x = h.ed.viewport.scene.pos.x + 30, .y = h.ed.viewport.scene.pos.y + 30 });
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.primary());
}

test "editor: during Play a click in the 3D Scene view selects a spawned entity, and one behind a scene entity is not picked" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    try h.ed.doc.play();
    h.settle();
    const open_air = Vec3.v(2, 4, -3);
    const free = h.ed.doc.world().spawn(.{tr.Transform3D{ .pos = open_air }});
    h.click3(open_air);
    try std.testing.expect(h.ed.doc.runtimeSelected().?.eql(free));
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.primary());

    h.click3(Vec3.v(0, 0.5, 0.5));
    try std.testing.expect(h.ed.doc.runtimeSelected() == null);
    try std.testing.expectEqual(@as(?u32, h.sid("box a")), h.ed.doc.primary());
}

test "editor: clicking the same spot again cycles through what lies behind it" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const spot = h.cubeSpot();
    const a = h.sid("box a");
    const cc = h.sid("box c");
    h.click(spot);
    try std.testing.expectEqual(@as(?u32, a), h.ed.doc.primary());
    h.click(spot);
    try std.testing.expectEqual(@as(?u32, cc), h.ed.doc.primary());
    // Past the cube behind come the ground, then the first again.
    var seen_a = false;
    for (0..4) |_| {
        h.click(spot);
        if (h.ed.doc.primary().? == a) seen_a = true;
    }
    try std.testing.expect(seen_a);
    // The Hierarchy follows the selection.
    try std.testing.expectEqual(h.ed.doc.primary(), h.ed.hierarchy.scroll_to);
}

/// Drags the translate handle of the selection `px` pixels along the screen direction of world `axis`.
pub fn dragAxis(h: *Harness, sid: u32, axis: Vec3, px: f32) !void {
    const origin_w = h.world(sid).pos;
    const o = h.screen(origin_w);
    const dir = norm2(o, h.screen(origin_w.add(axis)));
    const grab = h.handleAt(o, dir) orelse return error.NoGizmoHandle;
    h.button(.{ .b = 0, .down = true });
    try std.testing.expect(gizmo.isUsing());
    h.dragTo(grab, .{ .x = grab.x + dir.x * px, .y = grab.y + dir.y * px }, 8);
    h.button(.{ .b = 0, .down = false });
    try std.testing.expect(!gizmo.isUsing());
}

test "editor: a locked 3D entity is passed over by a click, and it has no gizmo when the Hierarchy selected it" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    try h.ed.doc.setLocked(.{ .ids = &.{a}, .locked = true });
    h.settle();
    h.click(h.cubeSpot());
    try std.testing.expectEqual(@as(?u32, h.sid("box c")), h.ed.doc.primary());

    h.ed.doc.select(a);
    h.settle();
    const before = h.local(a);
    try std.testing.expectError(error.NoGizmoHandle, dragAxis(h, a, Vec3.right, 70));
    try expectVec(before.pos, h.local(a).pos, 0);
    try std.testing.expectEqual(@as(usize, 1), h.ed.doc.undo_stack.items.len);
}

const collider_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "crate", .components = .{ .Transform3D = .{ .pos = .{ -4, 1, 0 } }, .Collider3D = .{ .shape = .{ .box = .{ 1, 1, 1 } }, .layer = .world } } },
    \\        .{ .id = 2, .name = "ball", .components = .{ .Transform3D = .{ .pos = .{ 0, 1, 0 } }, .Collider3D = .{ .shape = .{ .sphere = 1 }, .layer = .trigger, .is_trigger = true } } },
    \\        .{ .id = 3, .name = "pill", .components = .{ .Transform3D = .{ .pos = .{ 4, 1, 0 } }, .Collider3D = .{ .shape = .{ .capsule = .{ .half_height = 1, .radius = 1 } }, .layer = .world } } },
    \\    },
    \\}
    \\
;

fn dragHandle(h: *Harness, from: Vec3, to: Vec3) void {
    const a = h.screen(from);
    h.mouseTo(a);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(a, h.screen(to), 8);
    h.button(.{ .b = 0, .down = false });
}

fn shape3(h: *Harness, sid: u32) !p3.Shape {
    return h.ed.doc.getField(p3.Shape, sid, "Collider3D", "shape");
}

test "editor: with Outlines on, a drag on a handle of the selected Collider3D resizes its box, sphere or capsule as one undo step, snapped with the snap key, and with Outlines off there is no handle" {
    var h = try Harness.create(.{ .gpa = alloc, .text = collider_scene });
    defer h.deinit();
    h.wideCamera();
    const doc = &h.ed.doc;

    doc.select(1);
    h.settle();
    dragHandle(h, Vec3.v(-5, 1, 0), Vec3.v(-6, 1, 0));
    try expectVec(Vec3.v(2, 1, 1), (try shape3(h, 1)).box, 0.02);
    try std.testing.expectEqual(@as(usize, 1), doc.undo_stack.items.len);
    try std.testing.expectEqualStrings("Resize collider", doc.undoLabel().?);
    try expectVec(Vec3.v(-4, 1, 0), h.local(1).pos, 0);

    const wide = (try shape3(h, 1)).box.x;
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    dragHandle(h, Vec3.v(-4 - wide, 1, 0), Vec3.v(-4 - wide - 0.6, 1, 0));
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    try expectNear(2.5, (try shape3(h, 1)).box.x, 1e-4);
    try std.testing.expectEqual(@as(usize, 2), doc.undo_stack.items.len);

    doc.select(2);
    h.settle();
    dragHandle(h, Vec3.v(-1, 1, 0), Vec3.v(-2, 1, 0));
    try expectNear(2, (try shape3(h, 2)).sphere, 0.02);

    doc.select(3);
    h.settle();
    dragHandle(h, Vec3.v(4, -1, 0), Vec3.v(4, -2, 0));
    try expectNear(2, (try shape3(h, 3)).capsule.half_height, 0.02);
    try expectNear(1, (try shape3(h, 3)).capsule.radius, 0);
    dragHandle(h, Vec3.v(3, 1, 0), Vec3.v(2, 1, 0));
    try expectNear(2, (try shape3(h, 3)).capsule.radius, 0.02);
    try std.testing.expectEqual(@as(usize, 5), doc.undo_stack.items.len);

    for (0..5) |_| try doc.undo();
    try expectVec(Vec3.v(1, 1, 1), (try shape3(h, 1)).box, 0);
    try expectNear(1, (try shape3(h, 2)).sphere, 0);
    try expectNear(1, (try shape3(h, 3)).capsule.half_height, 0);

    h.ed.show_outlines = false;
    doc.select(1);
    h.settle();
    dragHandle(h, Vec3.v(-5, 1, 0), Vec3.v(-6, 1, 0));
    try expectVec(Vec3.v(1, 1, 1), (try shape3(h, 1)).box, 0);
}

test "editor: dragging the translate gizmo moves the local transform and is one undo step" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    try std.testing.expectEqual(@as(?u32, a), h.ed.doc.primary());
    const before = h.local(a);
    const steps_before = h.ed.doc.undo_stack.items.len;
    try dragAxis(h, a, Vec3.right, 70);
    const after = h.local(a);
    // Along the world x axis only, by a visible amount; rotation and scale untouched.
    try std.testing.expect(after.pos.x - before.pos.x > 0.3);
    try expectNear(before.pos.y, after.pos.y, 1e-4);
    try expectNear(before.pos.z, after.pos.z, 1e-4);
    try expectVec(before.scale, after.scale, 0);
    try std.testing.expect(before.rot.approx(after.rot, 0));
    // The whole drag is one step, and one undo gives the position back.
    try std.testing.expectEqual(steps_before + 1, h.ed.doc.undo_stack.items.len);
    try std.testing.expect(h.ed.doc.dirty);
    try h.ed.doc.undo();
    try expectVec(before.pos, h.local(a).pos, 0);
    try h.ed.doc.redo();
    try expectVec(after.pos, h.local(a).pos, 0);
}

test "editor: the gizmo edits the local transform of a child under a rotated and scaled parent" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    const b = h.sid("box b");
    const parent = h.world(h.sid("pivot"));
    h.click(h.screen(Vec3.v(6, 1, 2)));
    try std.testing.expectEqual(@as(?u32, b), h.ed.doc.primary());
    const local_before = h.local(b);
    const world_before = h.world(b);
    try dragAxis(h, b, Vec3.right, 60);
    const local_after = h.local(b);
    const world_after = h.world(b);
    const dw = world_after.pos.sub(world_before.pos);
    // In the global space the world position moved along x only.
    try std.testing.expect(dw.x > 0.2);
    try expectNear(0, dw.y, 1e-3);
    try expectNear(0, dw.z, 1e-3);
    // The parent turns the world x axis into the local z axis and doubles every length: the local
    // change is the world change taken through the inverse of the parent, whatever the gizmo did.
    const dl = local_after.pos.sub(local_before.pos);
    const want = parent.rot.conjugate().rotate(dw);
    try expectVec(.{ .x = want.x / parent.scale.x, .y = want.y / parent.scale.y, .z = want.z / parent.scale.z }, dl, 1e-4);
    try expectNear(0, dl.x, 1e-3);
    try expectNear(0, dl.y, 1e-3);
    try std.testing.expect(@abs(dl.z) > 0.1);
    // Rotation and scale were left alone.
    try expectVec(local_before.scale, local_after.scale, 0);
    try std.testing.expect(local_before.rot.approx(local_after.rot, 0));
}

test "editor: the gizmo rotates and scales, with snapping on Ctrl" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    // Rotate: the ring drag turns the box about one axis; with Ctrl the angle is a multiple of 15 degrees.
    h.ed.scene_tool = .rotate;
    h.settle();
    const o = h.screen(h.world(a).pos);
    var grab: ?ImVec2 = null;
    var ang: f32 = 0;
    // The rings are circles around the origin: find a point on one.
    search: while (ang < std.math.tau) : (ang += 0.3) {
        var r: f32 = 40;
        while (r < 70) : (r += 3) {
            const p = ImVec2{ .x = o.x + @cos(ang) * r, .y = o.y + @sin(ang) * r };
            h.mouseTo(p);
            if (gizmo.isOver()) {
                grab = p;
                break :search;
            }
        }
    }
    const g = grab orelse return error.NoGizmoHandle;
    h.key(.{ .k = c.ImGuiMod_Super, .down = true });
    h.button(.{ .b = 0, .down = true });
    // A quarter turn of the pointer around the origin.
    const rad = @sqrt((g.x - o.x) * (g.x - o.x) + (g.y - o.y) * (g.y - o.y));
    const a0 = std.math.atan2(g.y - o.y, g.x - o.x);
    var i: usize = 1;
    while (i <= 6) : (i += 1) {
        const t = a0 + 0.25 * @as(f32, @floatFromInt(i));
        c.ImGuiIO_AddMousePosEvent(ig.io(), o.x + @cos(t) * rad, o.y + @sin(t) * rad);
        h.frame();
        h.frame();
    }
    h.button(.{ .b = 0, .down = false });
    h.key(.{ .k = c.ImGuiMod_Super, .down = false });
    const rot = h.local(a).rot;
    // The angle of the turn: 2 acos(w), in degrees, a multiple of the snap step.
    const deg = std.math.radiansToDegrees(2 * std.math.acos(std.math.clamp(@abs(rot.w), 0, 1)));
    try std.testing.expect(deg > 1);
    try expectNear(0, @mod(deg + View3d.snap_rotate_deg / 2, View3d.snap_rotate_deg) - View3d.snap_rotate_deg / 2, 0.05);
    // Position and scale did not change.
    try expectVec(Vec3.v(0, 0, 0), h.local(a).pos, 1e-5);
    try expectVec(Vec3.one, h.local(a).scale, 1e-5);
    const written = try h.ed.doc.getField(Vec3, a, "Transform3D", "rot_deg");
    const back = m3.Quat.fromEuler(std.math.degreesToRadians(written.x), std.math.degreesToRadians(written.y), std.math.degreesToRadians(written.z));
    try std.testing.expect(back.approx(rot, 1e-4) or back.approx(.{ .x = -rot.x, .y = -rot.y, .z = -rot.z, .w = -rot.w }, 1e-4));
    const text = try h.ed.doc.sceneBytes();
    defer alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".rot_deg = .{") != null);
    try std.testing.expect(std.mem.find(u8, text, ".rot = ") == null);
}

test "editor: a gizmo drag is refused while the game runs or the document is read only" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    h.ed.doc.mode = .paused;
    h.settle();
    const before = h.local(a);
    const steps = h.ed.doc.undo_stack.items.len;
    const o = h.screen(h.world(a).pos);
    const dir = norm2(o, h.screen(h.world(a).pos.add(Vec3.right)));
    var off: f32 = 20;
    while (off < 70) : (off += 5) {
        h.mouseTo(.{ .x = o.x + dir.x * off, .y = o.y + dir.y * off });
        h.button(.{ .b = 0, .down = true });
        h.dragTo(.{ .x = o.x + dir.x * off, .y = o.y + dir.y * off }, .{ .x = o.x + dir.x * (off + 40), .y = o.y + dir.y * (off + 40) }, 4);
        h.button(.{ .b = 0, .down = false });
    }
    try expectVec(before.pos, h.local(a).pos, 0);
    try std.testing.expectEqual(steps, h.ed.doc.undo_stack.items.len);
    try std.testing.expect(!h.ed.view3d.gz.active);
}

test "editor: a moved object is saved and comes back from the file" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const a = h.sid("box a");
    h.click(h.cubeSpot());
    try dragAxis(h, a, Vec3.right, 70);
    const moved = h.local(a).pos;
    try h.ed.doc.save();
    // The file the editor wrote holds the change: a game built from it has the box there.
    var pb: [256]u8 = undefined;
    const path = try h.scratch.pathOf(&pb, "scenes/t3.scene");
    const bytes = fileio.readFile(path) orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(bytes);
    var other = try alloc.create(Game3);
    defer alloc.destroy(other);
    other.source = .{ .files = &prefab_files };
    other.nav = false;
    other.install = null;
    other.reg = Game3.registry(false);
    other.shapes = .{};
    other.link = .{ .gpa = alloc };
    other.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &other.reg, .source = other.source.source() });
    try other.load(bytes);
    defer other.prefabs.deinit();
    defer other.destroy();
    var found = false;
    var q = other.world.query(.{ scene.Name, tr.Transform3D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(tr.Transform3D)) |n, t| {
            if (std.mem.eql(u8, n.str, "box a")) {
                found = true;
                try expectVec(moved, t.pos, 1e-5);
            }
        }
    }
    try std.testing.expect(found);
    // And the same text comes out when the document reloads its scene.
    try h.ed.doc.rebuild();
    try expectVec(moved, h.local(a).pos, 1e-5);
}

test "editor: right mouse flies the camera, Alt and left orbits, the wheel dollies, middle pans" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const empty = ImVec2{ .x = h.ed.viewport.scene.pos.x + 400, .y = h.ed.viewport.scene.pos.y + 200 };
    h.mouseTo(empty);
    // Fly: W moves along the view, the mouse turns it.
    const eye0 = h.ed.view3d.cam.eye;
    const fwd0 = h.ed.view3d.cam.forward();
    const yaw0 = h.ed.view3d.cam.yaw;
    h.button(.{ .b = 1, .down = true });
    h.key(.{ .k = c.ImGuiKey_W, .down = true });
    for (0..30) |_| h.frame();
    h.key(.{ .k = c.ImGuiKey_W, .down = false });
    try std.testing.expect(h.ed.view3d.flying);
    const moved = h.ed.view3d.cam.eye.sub(eye0);
    try std.testing.expect(moved.dot(fwd0) > 1.0);
    c.ImGuiIO_AddMousePosEvent(ig.io(), empty.x + 100, empty.y);
    h.frame();
    h.frame();
    try std.testing.expect(h.ed.view3d.cam.yaw < yaw0 - 0.1);
    // The wheel while flying changes the speed, not the position.
    const speed0 = h.ed.view3d.cam.speed;
    c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, 2);
    h.frame();
    h.frame();
    try std.testing.expect(h.ed.view3d.cam.speed > speed0);
    h.button(.{ .b = 1, .down = false });
    try std.testing.expect(!h.ed.view3d.flying);

    // Alt and left drag orbit: the pivot stays.
    const pivot0 = h.ed.view3d.cam.pivot();
    h.mouseTo(empty);
    h.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    h.button(.{ .b = 0, .down = true });
    h.dragTo(empty, .{ .x = empty.x + 80, .y = empty.y + 20 }, 6);
    h.button(.{ .b = 0, .down = false });
    h.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    try expectVec(pivot0, h.ed.view3d.cam.pivot(), 1e-3);
    try std.testing.expect(h.ed.view3d.cam.eye.sub(eye0).length() > 0.5);
    // Nothing was selected or moved by the camera drags.
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.primary());

    // The wheel dollies toward the cursor.
    const d0 = h.ed.view3d.cam.dist;
    c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, 3);
    h.frame();
    h.frame();
    try std.testing.expect(h.ed.view3d.cam.dist < d0);

    // A middle drag pans: the view direction stays and the eye slides.
    const f1 = h.ed.view3d.cam.forward();
    const e1 = h.ed.view3d.cam.eye;
    h.button(.{ .b = 2, .down = true });
    h.dragTo(empty, .{ .x = empty.x + 60, .y = empty.y }, 5);
    h.button(.{ .b = 2, .down = false });
    try expectVec(f1, h.ed.view3d.cam.forward(), 1e-5);
    try std.testing.expect(h.ed.view3d.cam.eye.sub(e1).length() > 0.05);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: focus frames the selection with a short eased move" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.placeCamera();
    const b = h.sid("box b");
    h.ed.doc.select(b);
    h.ed.viewport.frameSelected(h.ed);
    try std.testing.expect(h.ed.view3d.cam_move.active());
    const start = h.ed.view3d.cam.eye;
    h.frame();
    try std.testing.expect(h.ed.view3d.cam.eye.sub(start).length() > 0);
    for (0..20) |_| h.frame();
    try std.testing.expect(!h.ed.view3d.cam_move.active());
    // The box is in the middle of the panel, whole.
    const c0 = h.screen(h.world(b).pos.add(Vec3.v(0, 1, 0)));
    const mid = ImVec2{ .x = h.ed.viewport.scene.pos.x + h.ed.viewport.scene.size.x / 2, .y = h.ed.viewport.scene.pos.y + h.ed.viewport.scene.size.y / 2 };
    try std.testing.expect(@abs(c0.x - mid.x) < 4 and @abs(c0.y - mid.y) < 4);
    // The distance is the same on every try: a second F changes nothing.
    const e = h.ed.view3d.cam.eye;
    h.ed.viewport.frameSelected(h.ed);
    for (0..20) |_| h.frame();
    try expectVec(e, h.ed.view3d.cam.eye, 1e-4);
}

test "editor: a prefab dropped into the 3D view lands where the cursor ray meets the ground" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    // Over the ground, away from every object.
    const p = h.screen(Vec3.v(3, 0, 5));
    const proj = View3d.Proj.init(h.ed.view3d.lens, h.ed.viewport.scene.pos, h.ed.viewport.scene.size);
    const at = h.ed.view3d.dropPoint(h.ed, proj, p);
    try expectVec(Vec3.v(3, 0, 5), at, 5e-3);
    const sid = try h.ed.doc.instantiatePrefab3("prefabs/cube.scene", at);
    try expectVec(at, h.local(sid).pos, 1e-5);
    // Over the top of a cube the drop sits on its surface.
    const top = h.ed.view3d.dropPoint(h.ed, proj, h.screen(Vec3.v(0, 1.0, 0.1)));
    try expectNear(1.0, top.y, 0.02);
}

/// Dear ImGui's heap on the testing allocator, which overwrites freed memory. A drop that reads a
/// freed drag payload then gets other bytes, as it does in a running editor.
const ImguiHeap = struct {
    const header = 16;
    const Block = []align(header) u8;

    fn take(size: usize, _: ?*anyopaque) callconv(.c) ?*anyopaque {
        const block: Block = alloc.alignedAlloc(u8, .fromByteUnits(header), size + header) catch return null;
        std.mem.writeInt(usize, block[0..@sizeOf(usize)], block.len, .little);
        return block.ptr + header;
    }

    fn give(ptr: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const user: [*]u8 = @ptrCast(ptr orelse return);
        const base: [*]align(header) u8 = @alignCast(user - header);
        alloc.free(base[0..std.mem.readInt(usize, base[0..@sizeOf(usize)], .little)]);
    }
};

fn dragAssetRow(h: *Harness, path: []const u8, to: ImVec2) !void {
    h.assets = true;
    h.ed.assets.scan(h.ed);
    h.settle();
    var key: [128]u8 = undefined;
    const name = try std.mem.print(&key, "row:{s}", .{path});
    var row = h.ed.assets.marks.rect(name) orelse return error.NoRow;
    for (0..40) |_| {
        if (row[1] + row[3] <= h.view.y) break;
        h.mouseTo(.{ .x = row[0] + 20, .y = h.view.y - 40 });
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
        row = h.ed.assets.marks.rect(name) orelse return error.NoRow;
    }
    const from = ImVec2{ .x = row[0] + 20, .y = row[1] + row[3] / 2 };
    h.mouseTo(from);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(from, to, 8);
    h.button(.{ .b = 0, .down = false });
    h.settle();
}

test "editor: a prefab row dragged from Assets into the 3D view becomes an instance where the cursor ray meets the ground" {
    var old_take: c.ImGuiMemAllocFunc = null;
    var old_give: c.ImGuiMemFreeFunc = null;
    var old_user: ?*anyopaque = null;
    c.igGetAllocatorFunctions(&old_take, &old_give, &old_user);
    c.igSetAllocatorFunctions(ImguiHeap.take, ImguiHeap.give, null);
    defer c.igSetAllocatorFunctions(old_take, old_give, old_user);
    var h = try Harness.createDisk(scene_text);
    defer h.deinit();
    h.wideCamera();
    const before = h.ed.items.items.len;
    try dragAssetRow(h, "prefabs/cube.scene", h.screen(Vec3.v(3, 0, 5)));
    try expectHas(lastConsoleLine(h), "added prefabs/cube.scene");
    try std.testing.expectEqual(before + 1, h.ed.items.items.len);
    const sid = h.ed.doc.primary().?;
    try std.testing.expectEqualStrings("prefabs/cube.scene", h.game.world.get(scene.PrefabLink, h.ed.doc.entity(sid).?).?.path);
    try expectVec(Vec3.v(3, 0, 5), h.local(sid).pos, 0.05);
}

test "editor: a prefab file that does not load, dropped into the 3D view, adds nothing and the Console names the file and the reason" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text, .disk = true, .files = &.{.{ .path = "prefabs/broken.scene", .bytes = ".{ .version = 1, .components = .{\n" }} });
    defer h.deinit();
    h.wideCamera();
    const before = h.ed.items.items.len;
    try dragAssetRow(h, "prefabs/broken.scene", h.screen(Vec3.v(3, 0, 5)));
    try std.testing.expectEqual(before, h.ed.items.items.len);
    var reason: ?[]const u8 = null;
    for (0..h.ed.console.len()) |i| {
        const line = h.ed.console.at(i);
        if (line.level == .err and std.mem.startsWith(u8, line.slice(), "prefabs/broken.scene:")) reason = line.slice();
    }
    try expectHas(reason orelse return error.NoReason, "error: ");
    try expectHas(lastConsoleLine(h), "add scene");
}

const holds_t3 = [_]scene.EmbeddedFile{
    .{ .path = "prefabs/mid.scene", .bytes = ".{ .version = 1, .entities = .{.{ .local = 1, .prefab = \"scenes/t3.scene\" }} }" },
    .{ .path = "prefabs/outer.scene", .bytes = ".{ .version = 1, .entities = .{.{ .local = 1, .prefab = \"prefabs/mid.scene\" }} }" },
};
const through_outer = "scenes/t3.scene cannot hold an instance of prefabs/outer.scene: the file would contain itself (scenes/t3.scene -> prefabs/outer.scene -> prefabs/mid.scene -> scenes/t3.scene)";

fn consoleSays(h: *const Harness, text: []const u8) bool {
    for (0..h.ed.console.len()) |i| {
        const line = h.ed.console.at(i);
        if (line.level == .err and std.mem.eql(u8, line.slice(), text)) return true;
    }
    return false;
}

test "editor: a scene row dragged from Assets into the 3D view of its own tab, or of a scene it holds through a second file, adds nothing and the Console names the chain" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text, .disk = true, .files = &holds_t3 });
    defer h.deinit();
    h.wideCamera();
    const before = h.ed.items.items.len;
    try dragAssetRow(h, "prefabs/cube.scene", h.screen(Vec3.v(3, 0, 5)));
    try std.testing.expectEqual(before + 1, h.ed.items.items.len);
    try h.ed.doc.undo();
    h.settle();
    for ([_][2][]const u8{
        .{ "prefabs/outer.scene", through_outer },
        .{ "scenes/t3.scene", "scenes/t3.scene cannot hold an instance of scenes/t3.scene: the file would contain itself (scenes/t3.scene -> scenes/t3.scene)" },
    }) |case| {
        try std.testing.expect(!consoleSays(h, case[1]));
        try dragAssetRow(h, case[0], h.screen(Vec3.v(3, 0, 5)));
        try std.testing.expect(consoleSays(h, case[1]));
        try expectHas(lastConsoleLine(h), "add scene");
        try std.testing.expectEqual(before, h.ed.items.items.len);
        try std.testing.expect(!h.ed.doc.canUndo());
    }
}

test "editor: stamp, scatter and paste refuse a file that holds the tab's own through a second file, and the scene stays as it was" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text, .disk = true, .files = &holds_t3 });
    defer h.deinit();
    const doc = &h.ed.doc;
    const before = try doc.sceneBytes();
    defer alloc.free(before);
    try std.testing.expectError(error.NotSavable, doc.stampPrefab(.{ .path = "prefabs/outer.scene", .parent = null, .at = &.{.{}}, .slack = 0.1 }));
    try std.testing.expect(consoleSays(h, through_outer));
    try std.testing.expectError(error.NotSavable, doc.scatterPrefabs(.{ .parent = null, .at = &.{.{ .path = "prefabs/outer.scene", .pos = .{} }} }));
    try std.testing.expectError(error.NotSavable, doc.pasteEntities(.{ .text = ".{ .version = 1, .entities = .{.{ .id = 1, .prefab = \"prefabs/outer.scene\" }} }" }));
    h.ed.scatter.toggle(.{ .ed = h.ed, .file = "prefabs/outer.scene" });
    try std.testing.expect(!h.ed.scatter.holds("prefabs/outer.scene"));
    h.settle();
    const after = try doc.sceneBytes();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(!doc.canUndo());
    try std.testing.expect(!doc.dirty);
}

test "editor: Add to scene is disabled, with a tooltip, for a file that holds the tab's own, on the button and in the menu of the row" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text, .disk = true, .files = &holds_t3 });
    defer h.deinit();
    h.wideCamera();
    h.assets = true;
    h.ed.assets.scan(h.ed);
    h.settle();
    const before = h.ed.items.items.len;
    const lines = h.ed.console.len();
    try pressAddToScene(h, "prefabs/outer.scene");
    try std.testing.expect(h.ed.assets.marks.rect("add_to_scene:why") != null);
    const row = h.ed.assets.marks.rect("row:prefabs/outer.scene") orelse return error.NoRow;
    h.mouseTo(.{ .x = row[0] + 20, .y = row[1] + row[3] / 2 });
    h.button(.{ .b = 1, .down = true });
    h.button(.{ .b = 1, .down = false });
    h.settle();
    const entry = h.ed.assets.marks.rect("menu:Add to scene") orelse return error.NoMenuEntry;
    h.click(.{ .x = entry[0] + entry[2] / 2, .y = entry[1] + entry[3] / 2 });
    h.settle();
    try std.testing.expect(h.ed.assets.marks.rect("menu:Add to scene:why") != null);
    try std.testing.expectEqual(before, h.ed.items.items.len);
    try std.testing.expectEqual(lines, h.ed.console.len());
    try std.testing.expect(!h.ed.doc.canUndo());
}

test "editor: Save As refuses the path of a file the scene instances, directly or through a second file, and writes nothing" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text, .disk = true, .files = &.{.{ .path = "prefabs/wrap.scene", .bytes = ".{ .version = 1, .entities = .{.{ .local = 1, .prefab = \"prefabs/cube.scene\" }} }" }} });
    defer h.deinit();
    const doc = &h.ed.doc;
    _ = try doc.instantiatePrefab3("prefabs/wrap.scene", Vec3.v(0, 0, 0));
    for ([_][2][]const u8{
        .{ "prefabs/wrap.scene", "prefabs/wrap.scene cannot hold an instance of prefabs/wrap.scene: the file would contain itself (prefabs/wrap.scene -> prefabs/wrap.scene)" },
        .{ "prefabs/cube.scene", "prefabs/cube.scene cannot hold an instance of prefabs/wrap.scene: the file would contain itself (prefabs/cube.scene -> prefabs/wrap.scene -> prefabs/cube.scene)" },
    }) |case| {
        const file = try h.scratch.read(case[0]);
        defer fileio.alloc.free(file);
        try std.testing.expectError(error.NotSavable, doc.saveAs(case[0]));
        try std.testing.expect(consoleSays(h, case[1]));
        const now = try h.scratch.read(case[0]);
        defer fileio.alloc.free(now);
        try std.testing.expectEqualStrings(file, now);
        try std.testing.expectEqualStrings("scenes/t3.scene", doc.activePath());
        try std.testing.expect(doc.dirty);
    }
    try doc.saveAs("scenes/copy.scene");
    try std.testing.expectEqualStrings("scenes/copy.scene", doc.activePath());
}

fn drawnVertices(window: []const u8) c_int {
    const dd = c.igGetDrawData().?;
    if (dd.*.CmdLists.Size == 0) return 0;
    for (dd.*.CmdLists.Data[0..@intCast(dd.*.CmdLists.Size)]) |l| {
        if (l.*._OwnerName != null and std.mem.eql(u8, std.mem.span(l.*._OwnerName), window)) return l.*.VtxBuffer.Size;
    }
    return 0;
}

const Drawn = struct { vertices: c_int = 0, indices: c_int = 0 };

fn drawnInAll() Drawn {
    const dd = c.igGetDrawData().?;
    var sum: Drawn = .{};
    if (dd.*.CmdLists.Size == 0) return sum;
    for (dd.*.CmdLists.Data[0..@intCast(dd.*.CmdLists.Size)]) |l| {
        sum.vertices += l.*.VtxBuffer.Size;
        sum.indices += l.*.IdxBuffer.Size;
    }
    return sum;
}

fn consoleCount(h: *const Harness, part: []const u8) usize {
    var n: usize = 0;
    for (0..h.ed.console.len()) |i| {
        if (std.mem.find(u8, h.ed.console.at(i).slice(), part) != null) n += 1;
    }
    return n;
}

test "editor: with 4000 entities selected and Outlines and Grid on, the interface fits its buffers, the panels are drawn and the Console says once that outlines are left out" {
    var text: std.Io.Writer.Allocating = .init(alloc);
    defer text.deinit();
    try text.writer.writeAll(".{ .version = 1, .entities = .{\n");
    for (0..4000) |i| {
        const x: f32 = @floatFromInt(i % 64);
        const z: f32 = @floatFromInt(i / 64);
        try text.writer.print("    .{{ .id = {d}, .name = \"b{d}\", .components = .{{ .Transform3D = .{{ .pos = .{{ {d}, 0, {d} }}, .scale = .{{ 0.05, 0.05, 0.05 }} }}, .Mesh3D = .{{ .mesh = \"builtin:cube\" }}, .Collider3D = .{{ .shape = .{{ .box = .{{ 0.5, 0.5, 0.5 }} }}, .layer = .world }} }} }},\n", .{ i + 1, i + 1, x * 0.1 - 3, z * 0.1 - 3 });
    }
    try text.writer.writeAll("} }\n");
    var h = try Harness.create(.{ .gpa = alloc, .text = text.written() });
    defer h.deinit();
    h.wideCamera();
    h.hierarchy = true;
    h.ed.show_grid = true;
    h.ed.show_outlines = true;
    try h.ed.doc.selectAll();
    for (0..5) |_| {
        h.frame();
        h.ed.fitUi();
        const all = drawnInAll();
        try std.testing.expect(all.vertices <= Editor.ui_vertices);
        try std.testing.expect(all.indices <= Editor.ui_vertices * 3);
        try std.testing.expect(drawnVertices("Scene") > 0);
        try std.testing.expect(drawnVertices("Hierarchy") > 0);
    }
    try std.testing.expectEqual(@as(usize, 1), consoleCount(h, "leaves out some outlines"));
    try std.testing.expectEqual(@as(usize, 0), consoleCount(h, "is left empty"));
}

test "editor: a frame of the interface too large for its buffers leaves the largest window empty, draws the others and says so once" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    for (0..4) |frame| {
        c.igNewFrame();
        _ = c.igBegin("Small", null, 0);
        c.igTextUnformatted("kept");
        c.igEnd();
        _ = c.igBegin("Large", null, 0);
        for (0..Editor.ui_vertices / 4 + 1) |_| c.ImDrawList_AddRectFilled(c.igGetWindowDrawList(), ig.v2(0, 0), ig.v2(4, 4), 0xffffffff);
        c.igEnd();
        c.igEndFrame();
        h.ed.fitUi();
        if (frame == 0) continue;
        try std.testing.expect(drawnInAll().vertices <= Editor.ui_vertices);
        try std.testing.expectEqual(@as(c_int, 0), drawnVertices("Large"));
        try std.testing.expect(drawnVertices("Small") > 0);
    }
    try std.testing.expectEqual(@as(usize, 1), consoleCount(h, "Large is left empty"));
}

fn modelHarness() !*Harness {
    const glb = fileio.readFile("assets/3d/checks/uv1_quads.glb") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(glb);
    const glb_z = try alloc.dupeSentinel(u8, glb, 0);
    defer alloc.free(glb_z);
    return Harness.create(.{ .gpa = alloc, .text = scene_text, .disk = true, .scratch_assets = true, .files = &.{.{ .path = "props/quads.glb", .bytes = glb_z }} });
}

test "editor: a model row dragged from Assets into the 3D view becomes one entity with a Mesh3D of the file on the surface under the cursor, else on the ground, as one undo step" {
    var old_take: c.ImGuiMemAllocFunc = null;
    var old_give: c.ImGuiMemFreeFunc = null;
    var old_user: ?*anyopaque = null;
    c.igGetAllocatorFunctions(&old_take, &old_give, &old_user);
    c.igSetAllocatorFunctions(ImguiHeap.take, ImguiHeap.give, null);
    defer c.igSetAllocatorFunctions(old_take, old_give, old_user);
    var h = try modelHarness();
    defer h.deinit();
    h.wideCamera();
    const before = h.ed.items.items.len;
    for ([_]Vec3{ Vec3.v(0, 1.0, 0.1), Vec3.v(3, 0, 5) }) |want| {
        try dragAssetRow(h, "props/quads.glb", h.screen(want));
        try expectHas(lastConsoleLine(h), "added a model of props/quads.glb");
        try std.testing.expectEqual(before + 1, h.ed.items.items.len);
        const sid = h.ed.doc.primary().?;
        try std.testing.expectEqual(@as(usize, 1), h.ed.doc.selection.items.len);
        try std.testing.expectEqualStrings("props/quads.glb", try h.ed.doc.getString(sid, "Mesh3D", "mesh"));
        try std.testing.expectEqualStrings("quads", h.game.world.get(scene.Name, h.ed.doc.entity(sid).?).?.str);
        try expectVec(want, h.local(sid).pos, 0.05);
        try h.ed.doc.undo();
        h.settle();
        try std.testing.expectEqual(before, h.ed.items.items.len);
    }
}

test "editor: with Snap on a model dropped into the 3D view goes to the grid step and stays on the surface, and Surface leaves it there" {
    var h = try modelHarness();
    defer h.deinit();
    h.wideCamera();
    h.ed.snap_always = true;
    h.ed.view3d.surface_snap = true;
    try dragAssetRow(h, "props/quads.glb", h.screen(Vec3.v(0.12, 1.0, 0.1)));
    try expectVec(Vec3.v(0, 1, 0), h.local(h.ed.doc.primary().?).pos, 0.02);
    try dragAssetRow(h, "props/quads.glb", h.screen(Vec3.v(3.1, 0, 5.2)));
    try expectVec(Vec3.v(3, 0, 5), h.local(h.ed.doc.primary().?).pos, 1e-3);
    try h.ed.doc.undo();
    try h.ed.doc.undo();
    h.settle();
    try std.testing.expect(!h.ed.doc.canUndo());
}

fn pressAddToScene(h: *Harness, path: []const u8) !void {
    var key: [128]u8 = undefined;
    const row = h.ed.assets.marks.rect(try std.mem.print(&key, "row:{s}", .{path})) orelse return error.NoRow;
    h.click(.{ .x = row[0] + 20, .y = row[1] + row[3] / 2 });
    h.settle();
    const add = h.ed.assets.marks.rect("add_to_scene") orelse return error.NoButton;
    h.click(.{ .x = add[0] + add[2] / 2, .y = add[1] + add[3] / 2 });
    h.settle();
}

test "editor: Add to scene puts the instance under the middle of the 3D view, and where the pointer last stood still in the view once it has" {
    var h = try Harness.createDisk(scene_text);
    defer h.deinit();
    h.wideCamera();
    h.assets = true;
    h.ed.assets.scan(h.ed);
    h.settle();
    const panel = h.ed.viewport.scene;
    try pressAddToScene(h, "prefabs/cube.scene");
    try expectHas(lastConsoleLine(h), "added prefabs/cube.scene");
    const first = h.local(h.ed.doc.primary().?).pos;
    const shown = h.screen(first);
    try expectNear(panel.pos.x + panel.size.x / 2, shown.x, 1);
    try expectNear(panel.pos.y + panel.size.y / 2, shown.y, 1);
    try h.ed.doc.undo();
    h.settle();

    const rest = h.screen(Vec3.v(3, 0, 5));
    h.mouseTo(rest);
    for (0..20) |_| h.frame();
    const row = h.ed.assets.marks.rect("row:prefabs/cube.scene") orelse return error.NoRow;
    h.dragTo(rest, .{ .x = row[0] + 20, .y = row[1] + row[3] / 2 }, 8);
    try pressAddToScene(h, "prefabs/cube.scene");
    try expectVec(Vec3.v(3, 0, 5), h.local(h.ed.doc.primary().?).pos, 0.05);
    try h.ed.doc.undo();
    h.settle();
    try std.testing.expect(!h.ed.doc.canUndo());
}

test "editor: Add to scene with a model row selected, from the button and from the menu of the row, adds an entity with a Mesh3D of the file under the middle of the 3D view" {
    var h = try modelHarness();
    defer h.deinit();
    h.wideCamera();
    h.assets = true;
    h.ed.assets.scan(h.ed);
    h.settle();
    const panel = h.ed.viewport.scene;
    const before = h.ed.items.items.len;
    for ([_]bool{ false, true }) |from_menu| {
        if (from_menu) {
            const row = h.ed.assets.marks.rect("row:props/quads.glb") orelse return error.NoRow;
            h.mouseTo(.{ .x = row[0] + 20, .y = row[1] + row[3] / 2 });
            h.button(.{ .b = 1, .down = true });
            h.button(.{ .b = 1, .down = false });
            h.settle();
            const entry = h.ed.assets.marks.rect("menu:Add to scene") orelse return error.NoMenuEntry;
            h.click(.{ .x = entry[0] + entry[2] / 2, .y = entry[1] + entry[3] / 2 });
            h.settle();
        } else try pressAddToScene(h, "props/quads.glb");
        try std.testing.expectEqual(before + 1, h.ed.items.items.len);
        const sid = h.ed.doc.primary().?;
        try std.testing.expectEqualStrings("props/quads.glb", try h.ed.doc.getString(sid, "Mesh3D", "mesh"));
        const shown = h.screen(h.local(sid).pos);
        try expectNear(panel.pos.x + panel.size.x / 2, shown.x, 1);
        try expectNear(panel.pos.y + panel.size.y / 2, shown.y, 1);
        try h.ed.doc.undo();
        h.settle();
        try std.testing.expectEqual(before, h.ed.items.items.len);
    }
}

test "editor: the Game view asks for the same image whatever the Scene view overlays show" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    h.ed.doc.select(h.sid("lamp"));
    for ([2]bool{ true, false }) |on| {
        h.ed.show_grid = on;
        h.ed.show_outlines = on;
        h.settle();
        // Slot 0 is the game view; the editor never gives it a camera of its own.
        c.igNewFrame();
        View3d.beginFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(600, 400), 0);
        h.ed.viewport.gameView(h.ed);
        c.igEndFrame();
        const game = h.ed.gx.viewRequest(0);
        try std.testing.expect(game.view3d == null);
        try std.testing.expectEqual(@as(f32, 0), game.zoom_px);
        try std.testing.expect(h.ed.gx.viewRequest(1).view3d != null);
    }
}

test "editor: the selected camera's frustum in the Scene view has the shape of the canvas the Game view's window gives" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    const lamp = h.sid("lamp");
    h.ed.doc.world().add(h.ed.doc.entity(lamp).?, camera3d.Camera3D{});
    h.ed.doc.select(lamp);
    h.ed.gx.view_policy = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .expand };
    for ([_]struct { window: m.Size, shape: f32 }{
        .{ .window = .{ .w = 1600, .h = 900 }, .shape = 16.0 / 9.0 },
        .{ .window = .{ .w = 800, .h = 800 }, .shape = 1 },
        .{ .window = .{ .w = 450, .h = 800 }, .shape = 9.0 / 16.0 },
    }) |case| {
        h.ed.viewport.game_size = .{ .fixed = case.window };
        c.igNewFrame();
        View3d.beginFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(600, 400), 0);
        h.ed.viewport.gameView(h.ed);
        c.igEndFrame();
        h.frame();
        const far = (h.ed.view3d.camera_far orelse return error.NoCameraGlyph).corners;
        try expectNear(case.shape, far[1].sub(far[0]).length() / far[2].sub(far[1]).length(), 1e-3);
    }
}

const camera_scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "box a", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 0 } },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 3, .name = "side", .components = .{
    \\            .Transform3D = .{ .pos = .{ -8, 3, 0 } },
    \\            .Camera3D = .{},
    \\        } },
    \\        .{ .id = 7, .name = "ground", .components = .{
    \\            .Transform3D = .{ .scale = .{ 20, 1, 20 } },
    \\            .Mesh3D = .{ .mesh = "builtin:ground" },
    \\        } },
    \\        .{ .id = 8, .name = "front", .components = .{
    \\            .Transform3D = .{ .pos = .{ 1.47, 1.83, 4.04 } },
    \\            .Camera3D = .{ .near = 0.5, .far = 90 },
    \\        } },
    \\    },
    \\}
    \\
;

fn openCameraScene() !*Harness {
    const h = try Harness.create(.{ .gpa = alloc, .text = camera_scene_text });
    errdefer h.deinit();
    var t = h.local(h.sid("front"));
    t.rot = (cam3.Cam{ .yaw = 0.35, .pitch = -0.3 }).rot();
    try h.ed.doc.setTransform3D(.{ .sid = h.sid("front"), .t = t, .label = "Rotate" });
    try h.ed.doc.closeEdit();
    h.ed.viewport.game_size = .{ .fixed = .{ .w = 800, .h = 400 } };
    c.igNewFrame();
    View3d.beginFrame();
    c.igSetNextWindowPos(ig.v2(0, 0), 0);
    c.igSetNextWindowSize(ig.v2(600, 400), 0);
    h.ed.viewport.gameView(h.ed);
    c.igEndFrame();
    h.wideCamera();
    return h;
}

fn viewOf(h: *Harness, sid: u32) camera3d.View3D {
    return h.ed.doc.world().get(camera3d.Camera3D, h.ed.doc.entity(sid).?).?.view(h.world(sid));
}

fn expectSameView(want: camera3d.View3D, got: camera3d.View3D) !void {
    try expectVec(want.pos, got.pos, 1e-4);
    try expectVec(want.rot.rotate(Vec3.forward), got.rot.rotate(Vec3.forward), 1e-4);
    try expectVec(want.rot.rotate(Vec3.up), got.rot.rotate(Vec3.up), 1e-4);
    try expectNear(want.fov, got.fov, 1e-5);
    try expectNear(want.near, got.near, 1e-5);
    try expectNear(want.far, got.far, 1e-4);
}

test "editor: with Preview on the 3D Scene view is drawn from the picked camera by the game's graph, in a picture of the shape of the game's window, while a click selects a cube through that camera and a gizmo drag moves it; Preview off shows the editor camera where it was" {
    var h = try openCameraScene();
    defer h.deinit();
    const front = h.sid("front");
    const a = h.sid("box a");
    const editor_cam = h.ed.view3d.cam;
    try std.testing.expect(h.ed.camera_preview.shown == null);
    try std.testing.expect(!h.gx.viewRequest(gfx.preview_view_set).draw);

    h.ed.camera_preview.on = true;
    h.settle();
    try std.testing.expectEqual(h.sid("side"), h.ed.camera_preview.shown.?.sid);

    h.ed.camera_preview.pick = front;
    h.settle();
    const shown = h.ed.camera_preview.shown orelse return error.NoPreview;
    try std.testing.expectEqual(front, shown.sid);
    const panel = h.ed.viewport.scene;
    try expectNear(2, shown.size.x / shown.size.y, 1e-3);
    try expectNear(panel.size.x, shown.size.x, 1e-3);
    try expectNear(panel.pos.y + (panel.size.y - shown.size.y) * 0.5, shown.pos.y, 0.51);

    const req = h.gx.viewRequest(gfx.preview_view_set);
    try std.testing.expect(req.draw and !req.unlit);
    try std.testing.expectEqual(@as(f32, 0), req.zoom_px);
    try expectNear(2, @as(f32, @floatFromInt(req.w)) / @as(f32, @floatFromInt(req.h)), 0.01);
    try expectSameView(viewOf(h, front), req.view3d.?);
    try std.testing.expect(!h.gx.viewRequest(gfx.scene_view_set).draw);
    try std.testing.expect(h.gx.viewRequest(gfx.game_view_set).view3d == null);
    try std.testing.expectEqualSlices(f32, &viewOf(h, front).viewMatrix().m, &h.ed.view3d.frame.view.m);

    h.click(h.cubeSpot());
    try std.testing.expectEqual(@as(?u32, a), h.ed.doc.primary());
    const before = h.local(a);
    try dragAxis(h, a, Vec3.right, 70);
    const after = h.local(a);
    try std.testing.expect(after.pos.x - before.pos.x > 0.3);
    try expectNear(before.pos.y, after.pos.y, 1e-4);
    try expectNear(before.pos.z, after.pos.z, 1e-4);
    try std.testing.expect(h.ed.camera_preview.on);
    try std.testing.expectEqual(front, h.ed.camera_preview.shown.?.sid);

    var t = h.local(front);
    t.pos = Vec3.v(2, 2.5, 5);
    try h.ed.doc.setTransform3D(.{ .sid = front, .t = t, .label = "Move" });
    h.settle();
    try expectVec(Vec3.v(2, 2.5, 5), h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos, 1e-5);

    h.ed.camera_preview.on = false;
    h.settle();
    try std.testing.expect(h.ed.camera_preview.shown == null);
    try std.testing.expect(!h.gx.viewRequest(gfx.preview_view_set).draw);
    const own = h.gx.viewRequest(gfx.scene_view_set);
    try std.testing.expect(own.draw);
    try expectVec(editor_cam.eye, own.view3d.?.pos, 0);
    try expectVec(editor_cam.forward(), h.ed.view3d.cam.forward(), 0);
}

test "editor: the wheel and an orbit in the 3D Scene view turn Preview off and the editor camera carries on from where it was, a deleted pick goes back to the scene's first camera with a Console line, and with no camera left Preview turns off" {
    var h = try openCameraScene();
    defer h.deinit();
    const front = h.sid("front");
    h.ed.camera_preview.on = true;
    h.ed.camera_preview.pick = front;
    h.settle();
    const cam0 = h.ed.view3d.cam;
    const shown = h.ed.camera_preview.shown.?;
    const empty = ImVec2{ .x = shown.pos.x + 400, .y = shown.pos.y + 100 };

    h.mouseTo(empty);
    c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, 3);
    h.frame();
    h.frame();
    try std.testing.expect(!h.ed.camera_preview.on);
    try std.testing.expect(h.ed.camera_preview.shown == null);
    try expectNear(cam0.dist, h.ed.view3d.cam.dist, 0);
    try expectVec(cam0.eye, h.gx.viewRequest(gfx.scene_view_set).view3d.?.pos, 0);

    h.ed.camera_preview.on = true;
    h.settle();
    try std.testing.expectEqual(front, h.ed.camera_preview.shown.?.sid);
    h.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    h.button(.{ .b = 0, .down = true });
    h.dragTo(empty, .{ .x = empty.x + 80, .y = empty.y + 20 }, 6);
    h.button(.{ .b = 0, .down = false });
    h.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    try std.testing.expect(!h.ed.camera_preview.on);
    try expectVec(cam0.pivot(), h.ed.view3d.cam.pivot(), 1e-3);
    try std.testing.expect(h.ed.view3d.cam.eye.sub(cam0.eye).length() > 0.5);
    try expectVec(h.ed.view3d.cam.eye, h.gx.viewRequest(gfx.scene_view_set).view3d.?.pos, 1e-5);

    h.ed.camera_preview.on = true;
    h.settle();
    try h.ed.doc.deleteEntities(&.{front});
    h.settle();
    try std.testing.expect(h.ed.camera_preview.on);
    try std.testing.expectEqual(h.sid("side"), h.ed.camera_preview.shown.?.sid);
    try std.testing.expectEqual(@as(?u32, null), h.ed.camera_preview.pick);
    try std.testing.expect(std.mem.find(u8, h.ed.console.at(h.ed.console.len() - 1).slice(), "the picked camera #8 is gone") != null);

    try h.ed.doc.deleteEntities(&.{h.sid("side")});
    h.settle();
    try std.testing.expect(!h.ed.camera_preview.on);
    try std.testing.expect(h.ed.camera_preview.shown == null);
    try std.testing.expect(std.mem.find(u8, h.ed.console.at(h.ed.console.len() - 1).slice(), "the scene has no camera") != null);
    try std.testing.expect(h.gx.viewRequest(gfx.scene_view_set).draw);
}

test "editor: Align to view moves the picked camera to the editor camera of the 3D Scene view as one undo step, also while Preview shows that camera" {
    var h = try openCameraScene();
    defer h.deinit();
    const front = h.sid("front");
    h.ed.camera_preview.pick = front;
    h.ed.camera_preview.on = true;
    h.settle();
    const was = h.world(front);
    const view = h.ed.view3d.cam;
    const steps = h.ed.doc.undo_stack.items.len;

    try h.ed.camera_preview.alignToView(h.ed);
    h.settle();
    try expectVec(view.eye, h.world(front).pos, 1e-4);
    try expectVec(view.forward(), h.world(front).rot.rotate(Vec3.forward), 1e-4);
    try expectVec(view.up(), h.world(front).rot.rotate(Vec3.up), 1e-4);
    try std.testing.expectEqual(steps + 1, h.ed.doc.undo_stack.items.len);
    try std.testing.expectEqualStrings("Align to view", h.ed.doc.undoLabel().?);
    const req = h.gx.viewRequest(gfx.preview_view_set).view3d.?;
    try expectVec(view.eye, req.pos, 1e-4);
    try expectNear(0.5, req.near, 1e-6);
    try expectVec(view.eye, h.ed.view3d.cam.eye, 0);

    try h.ed.doc.undo();
    h.settle();
    try expectVec(was.pos, h.world(front).pos, 1e-5);
    try expectVec(was.pos, h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos, 1e-5);
}

test "editor: Frame all and Frame selection turn Preview off, and the view cube is not under the pointer while Preview is on" {
    var h = try openCameraScene();
    defer h.deinit();
    const corner = ImVec2{ .x = h.ed.viewport.scene.pos.x + h.ed.viewport.scene.size.x - 8 - View3d.view_cube_px * 0.5, .y = h.ed.viewport.scene.pos.y + 8 + View3d.view_cube_px * 0.5 };
    h.mouseTo(corner);
    try std.testing.expect(gizmo.viewCubeHovered());

    h.ed.camera_preview.on = true;
    h.settle();
    h.mouseTo(corner);
    try std.testing.expect(!gizmo.viewCubeHovered());
    h.ed.viewport.frameAll(h.ed);
    h.settle();
    try std.testing.expect(!h.ed.camera_preview.on);
    for (0..20) |_| h.frame();
    try std.testing.expect(!h.ed.view3d.cam_move.active());

    h.ed.camera_preview.on = true;
    h.ed.doc.select(h.sid("box a"));
    h.settle();
    try std.testing.expect(h.ed.camera_preview.on);
    h.ed.viewport.frameSelected(h.ed);
    h.settle();
    try std.testing.expect(!h.ed.camera_preview.on);
}

fn sceneViewVertices(h: *Harness) c_int {
    h.frame();
    h.ed.fitUi();
    return drawnVertices("Scene");
}

test "editor: while Preview is on the 3D Scene view draws no grid and no frustum, selection box or gizmo of the previewed camera, and it draws the frustum of another selected camera; with the icons off it draws no camera shape" {
    var h = try openCameraScene();
    defer h.deinit();
    const front = h.sid("front");
    h.ed.show_grid = false;
    h.settle();
    const plain = sceneViewVertices(h);
    h.ed.show_grid = true;
    try std.testing.expect(sceneViewVertices(h) > plain);
    h.ed.show_grid = false;
    h.ed.show_icons = false;
    try std.testing.expect(sceneViewVertices(h) < plain);
    h.ed.show_icons = true;
    h.ed.doc.select(front);
    h.settle();
    try std.testing.expect(sceneViewVertices(h) > plain);
    try std.testing.expect(h.ed.view3d.camera_far != null);

    h.ed.doc.select(null);
    h.ed.camera_preview.on = true;
    h.ed.camera_preview.pick = front;
    h.settle();
    const previewed = sceneViewVertices(h);
    h.ed.show_grid = true;
    try std.testing.expectEqual(previewed, sceneViewVertices(h));

    h.ed.doc.select(front);
    h.settle();
    try std.testing.expectEqual(previewed, sceneViewVertices(h));
    try std.testing.expect(h.ed.view3d.camera_far == null);

    h.ed.doc.select(h.sid("side"));
    h.settle();
    try std.testing.expect(h.ed.view3d.camera_far != null);
    try std.testing.expect(sceneViewVertices(h) > previewed);
}

const rig_scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "box a", .components = .{
    \\            .Transform3D = .{ .pos = .{ 2, 0, 1 } },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 8, .name = "orbit", .components = .{
    \\            .Transform3D = .{ .pos = .{ 9, 9, 9 } },
    \\            .Camera3D = .{},
    \\            .CameraSwingArm3D = .{ .target = 1, .yaw_deg = 30, .pitch_deg = 20, .length = 5 },
    \\        } },
    \\        .{ .id = 9, .name = "lost", .components = .{
    \\            .Transform3D = .{ .pos = .{ -3, 2, 4 } },
    \\            .Camera3D = .{ .enabled = false },
    \\            .CameraSwingArm3D = .{},
    \\        } },
    \\    },
    \\}
    \\
;

test "editor: in edit mode an orbit camera is previewed where its rig puts it, which is its place on the first tick of Play, and an edit of the rig moves the preview; its Transform3D keeps the scene's values, is read-only and refuses Align to view; a rig with no target shows the scene's transform and says so" {
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene_text, .install = camera3d.install });
    defer h.deinit();
    const orbit = h.sid("orbit");
    const lost = h.sid("lost");
    const w = h.ed.doc.world();
    const pivot = Vec3.v(2, 1.4, 1);

    const pose = camera3d.rigPose(w, h.ed.doc.entity(orbit).?) orelse return error.NoRigPose;
    try expectNear(5, pose.pos.sub(pivot).length(), 1e-4);
    h.ed.camera_preview.on = true;
    h.ed.camera_preview.pick = orbit;
    h.settle();
    try expectVec(pose.pos, h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos, 1e-5);
    try expectVec(pose.rot.rotate(Vec3.forward), h.gx.viewRequest(gfx.preview_view_set).view3d.?.rot.rotate(Vec3.forward), 1e-5);
    try expectVec(Vec3.v(9, 9, 9), h.local(orbit).pos, 0);

    const lines = h.ed.console.len();
    try h.ed.doc.updateEdit(1.0 / 60.0);
    try expectVec(pose.pos, camera3d.current(w).pos, 1e-5);
    try expectVec(Vec3.v(9, 9, 9), h.local(orbit).pos, 0);
    try std.testing.expectEqual(lines, h.ed.console.len());

    var t = h.local(orbit);
    t.pos = Vec3.v(1, 1, 1);
    try std.testing.expectError(error.IsDerived, h.ed.doc.setTransform3D(.{ .sid = orbit, .t = t, .label = "Move" }));
    try std.testing.expect(h.ed.doc.isDriven(h.ed.doc.entity(orbit).?, h.ed.doc.reg.indexOf(tr.Transform3D).?));
    try std.testing.expect(std.mem.find(u8, h.ed.camera_preview.alignRefusal(h.ed).?, "camera rig") != null);
    try std.testing.expectError(error.IsDerived, h.ed.camera_preview.alignToView(h.ed));
    try expectVec(Vec3.v(9, 9, 9), h.local(orbit).pos, 0);

    try h.ed.doc.setField(orbit, "CameraSwingArm3D", "length", @as(f32, 3));
    h.settle();
    try expectNear(3, h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos.sub(pivot).length(), 1e-4);
    try h.ed.doc.undo();
    h.settle();

    h.ed.camera_preview.pick = lost;
    h.settle();
    try std.testing.expect(camera3d.rigPose(w, h.ed.doc.entity(lost).?) == null);
    try expectVec(Vec3.v(-3, 2, 4), h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos, 1e-5);
    var nb: [600]u8 = undefined;
    var bad: usize = 0;
    const notes = h.notesOf(camera3d.CameraSwingArm3D, lost, &nb, &bad);
    try std.testing.expectEqual(@as(usize, 1), bad);
    try std.testing.expect(std.mem.find(u8, notes, "the rig does not place the camera") != null);

    try h.ed.doc.play();
    h.ed.doc.world().update(1.0 / 60.0);
    const played = h.world(orbit);
    try expectVec(pose.pos, played.pos, 1e-4);
    try expectVec(pose.rot.rotate(Vec3.forward), played.rot.rotate(Vec3.forward), 1e-4);
    h.ed.doc.stop();
}

test "editor: a game that is its own host and ticks each world it builds leaves an orbit camera's Transform3D as the scene holds it on the first load, in an edit rebuild and in the saved file, and the tick of the rebuild that starts Play places the camera where rigPose said" {
    var h = try Harness.createDiskWith(.{ .text = rig_scene_text, .install = camera3d.install });
    defer h.deinit();
    const orbit = h.sid("orbit");
    const held = Vec3.v(9, 9, 9);
    try expectVec(held, h.local(orbit).pos, 0);
    const placed = camera3d.rigPose(h.ed.doc.world(), h.ed.doc.entity(orbit).?) orelse return error.NoRigPose;
    try std.testing.expect(placed.pos.sub(held).length() > 5);

    try h.ed.doc.rebuild();
    try expectVec(held, h.local(orbit).pos, 0);
    _ = try h.ed.doc.createEntity(.{ .name = "added" });
    try h.ed.doc.save();
    const saved = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".pos = .{ 9, 9, 9 }") != null);

    try h.ed.doc.play();
    try expectVec(placed.pos, h.local(orbit).pos, 1e-4);
    h.ed.doc.stop();
    try expectVec(held, h.local(orbit).pos, 0);
}

test "editor: the Scene view draws a module's debug shapes for the edited world, the Game view does not" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.game.shapes.frameDone();
    h.frame();
    var f = h.game.shapes.collect();
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d3, .scene_view = false }).len);
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d2, .scene_view = false }).len);
    try std.testing.expectEqual(@as(usize, 12), f.of(.{ .dim = .d3, .scene_view = true }).len);
    try std.testing.expectEqual(@as(usize, 1), f.of(.{ .dim = .d2, .scene_view = true }).len);
    try std.testing.expectEqual([3]f32{ -1, -1, -1 }, f.of(.{ .dim = .d3, .scene_view = true })[0].a);
    h.game.shapes.frameDone();

    var t = h.local(h.sid("box a"));
    t.pos = Vec3.v(4, 0, 0);
    try h.ed.doc.setTransform3D(.{ .sid = h.sid("box a"), .t = t, .label = "move" });
    h.frame();
    h.frame();
    h.game.shapes.frameDone();
    h.frame();
    f = h.game.shapes.collect();
    try std.testing.expectEqual(@as(usize, 12), f.of(.{ .dim = .d3, .scene_view = true }).len);
    try std.testing.expectEqual([3]f32{ 3, -1, -1 }, f.of(.{ .dim = .d3, .scene_view = true })[0].a);
    h.game.shapes.frameDone();

    h.game.shapes.enabled = false;
    defer h.game.shapes.enabled = true;
    h.frame();
    f = h.game.shapes.collect();
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d3, .scene_view = true }).len);
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d2, .scene_view = true }).len);
}

test "editor: a 2D scene keeps the 2D Scene view" {
    const reg2 = scene.Registry.init(.{ tr.Transform2D, tr.ChildOf });
    var stub: struct {
        world: ecs.World,
        prefabs: scene.Prefabs,
        loaded: scene.LoadResult,
        source: scene.EmbeddedSource = .{ .files = &.{} },
        files: scene.LayeredSource,
        pub fn editorWorld(s: *@This()) *ecs.World {
            return &s.world;
        }
        pub fn editorScene(s: *@This()) host_mod.SceneRefs {
            return .{ .prefabs = &s.prefabs, .loaded = &s.loaded };
        }
        pub fn editorReload(s: *@This(), bytes: []const u8) void {
            _ = s;
            _ = bytes;
        }
        pub fn editorFiles(s: *@This()) *scene.Source {
            return &s.files.first;
        }
    } = undefined;
    stub.source = .{ .files = &.{} };
    stub.files = .{ .first = scene.Source.none, .second = stub.source.source() };
    stub.world = try ecs.World.init(.{ .gpa = alloc, .threads = 0, .link = null });
    defer stub.world.deinit();
    stub.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &reg2, .source = stub.files.source() });
    defer stub.prefabs.deinit();
    const text = ".{ .version = 1, .entities = .{ .{ .id = 1, .components = .{ .Transform2D = .{ .pos = .{ 5, 5 } } } } } }\n";
    const z = try scene.dupeZ(alloc, text);
    defer alloc.free(z);
    stub.loaded = try scene.loadBytes(&stub.world, &stub.prefabs, "scenes/t2.scene", z, .{});
    defer stub.loaded.deinit();
    const gx = try gfx.Gfx.create(.{ .gpa = alloc, .headless = true });
    defer gx.destroy();
    const loaded = try RunAssets.create(.{ .gpa = alloc });
    defer loaded.destroy();
    const ed = try Editor.create(.{ .gpa = alloc, .config = .{ .host = host_mod.Host.from(@TypeOf(stub), &stub), .scene_path = "scenes/t2.scene", .new_entity_components = &.{"Transform2D"} }, .gfx = gx, .assets = loaded });
    defer ed.destroy();
    var s = try Scratch.init();
    defer s.deinit();
    ed.doc = doc_mod.Doc.init(alloc, ed.opts.boundHost(), .{ .scene_path = "scenes/t2.scene", .source_dir = s.path(), .console = &ed.console });
    defer ed.doc.deinit();
    defer ed.items.deinit(alloc);
    try ed.doc.list(&ed.items);
    try std.testing.expect(!scene3.is3d(&ed.doc, ed.items.items));
}

const inst_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/lamp.scene" },
    \\        .{ .id = 2, .name = "a", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 3, .name = "b", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 4, .name = "c", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 5, .name = "d", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\        .{ .id = 6, .name = "e", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

test "editor: Open scene in a row menu opens the tab after the tree is drawn, with other tabs open" {
    var h = try Harness.create(.{ .gpa = alloc, .text = inst_scene });
    defer h.deinit();
    h.hierarchy = true;
    h.settle();
    const n = h.ed.items.items.len;
    try std.testing.expect(n >= 6);
    h.ed.tabs.request(h.ed, "prefabs/cube.scene");
    h.settle();
    h.ed.tabs.request(h.ed, "prefabs/lamp.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 3), h.ed.doc.tabCount());
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 0), h.ed.doc.active_tab);
    try std.testing.expectEqual(n, h.ed.items.items.len);

    // The right-click menu of the instance row, Open scene open: the first entry is the lamp file.
    h.ed.hierarchy.script_menu = 1;
    h.ed.hierarchy.script_submenu = true;
    h.frame();
    h.frame();
    const mp = ig.io().*.MousePos;
    h.mouseTo(ig.v2(mp.x + 30, mp.y + 16));
    h.dragTo(ig.v2(mp.x + 30, mp.y + 16), ig.v2(mp.x + 330, mp.y + 16), 20);
    h.button(.{ .b = 0, .down = true });
    h.button(.{ .b = 0, .down = false });
    h.settle();

    try std.testing.expectEqualStrings("prefabs/lamp.scene", h.ed.doc.activePath());
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);
    try std.testing.expectEqual(@as(usize, 3), h.ed.doc.tabCount());
}

/// Builds the frames the Game view (slot 0) and the Scene view (slot 1) would draw, as `gfx` does.
fn buildViews(h: *Harness) struct { game_camera: usize, game_context: usize, scene_camera: usize, scene_context: usize } {
    render3d_render.Render3d.beginFrame(h.game.world, .{}, 1);
    h.gx.r3d.prepareView(.{ .gfx = h.gx, .set = 0, .view = null });
    const g = .{ h.gx.r3d.cameraDraws(), h.gx.r3d.contextDraws() };
    h.gx.r3d.prepareView(.{ .gfx = h.gx, .set = 1, .view = h.ed.view3d.cam.view3d() });
    return .{ .game_camera = g[0], .game_context = g[1], .scene_camera = h.gx.r3d.cameraDraws(), .scene_context = h.gx.r3d.contextDraws() };
}

fn contextBox(h: *Harness) ?tr.GlobalTransform3D {
    const cx = h.ed.doc.context orelse return null;
    var q = cx.world.query(.{ scene.Name, tr.GlobalTransform3D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(tr.GlobalTransform3D)) |n, g| if (std.mem.eql(u8, n.str, "box")) return g;
    }
    return null;
}

test "editor: a 3D file instanced by a scene shows that scene dimmed around it, in the Scene view only" {
    var h = try Harness.create(.{ .gpa = alloc, .text = ctx_scene_a });
    defer h.deinit();
    try h.scratch.write("scenes/t3.scene", ctx_scene_a);
    try h.scratch.write("scenes/other.scene", ctx_scene_b);
    // The main scene has none; the prefab opens with the scene that instances it.
    try std.testing.expect(h.ed.doc.context == null);
    h.ed.tabs.request(h.ed, "prefabs/cube.scene");
    h.settle();
    try std.testing.expect(h.ed.is3d);
    const cx = h.ed.doc.context orelse return error.NoContext;
    try std.testing.expect(cx.is3d);
    try std.testing.expectEqualStrings("scenes/t3.scene", cx.path);

    // The tab is its file: one instance in the Hierarchy, none of the context's entities.
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);
    const before = try h.ed.doc.sceneBytes();
    defer alloc.free(before);
    try std.testing.expect(std.mem.find(u8, before, "floor") == null);

    // The instance the tab stands for is left out and the rest is placed so the file's root (the
    // origin) is where the instance was: it sat at (6, 0, 2) turned a quarter about y.
    var inst_roots: usize = 0;
    var pq = cx.world.query(.{scene.PrefabLink}).chunks();
    while (pq.next()) |ch| inst_roots += ch.entities().len;
    try std.testing.expectEqual(@as(usize, 0), inst_roots);
    const w_inst = (tr.Transform3D{ .pos = Vec3.v(6, 0, 2), .rot = .{ .x = 0, .y = 0.70710677, .z = 0, .w = 0.70710677 } }).matrix();
    const want = w_inst.inverseAffine().transformPoint(Vec3.v(0, 0.5, 0));
    try expectVec(want, contextBox(h).?.pos, 1e-4);

    // The Scene view's frame has the context's models, the Game view's has not.
    const on = buildViews(h);
    try std.testing.expect(on.scene_context > 0);
    try std.testing.expectEqual(@as(usize, 0), on.game_context);
    try std.testing.expect(on.scene_camera > 0);

    // The Game view's frame is the same with the switch on and off.
    h.ed.doc.setContextOn(.{ .on = false });
    h.settle();
    try std.testing.expect(h.ed.doc.context == null);
    const off = buildViews(h);
    try std.testing.expectEqual(@as(usize, 0), off.scene_context);
    try std.testing.expectEqual(on.game_camera, off.game_camera);
    try std.testing.expectEqual(on.scene_camera, off.scene_camera);
    try std.testing.expectEqual(@as(usize, 0), off.game_context);
    h.ed.doc.setContextOn(.{ .on = true });
    h.settle();
    try std.testing.expect(buildViews(h).scene_context > 0);

    // The document is untouched by it, and saving writes none of it.
    const after = try h.ed.doc.sceneBytes();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: a click on the context selects nothing, and the chooser switches the scene" {
    var h = try Harness.create(.{ .gpa = alloc, .text = ctx_scene_a });
    defer h.deinit();
    try h.scratch.write("scenes/t3.scene", ctx_scene_a);
    try h.scratch.write("scenes/other.scene", ctx_scene_b);
    h.ed.tabs.request(h.ed, "prefabs/cube.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 2), h.ed.doc.contextCandidates(h.ed.doc.active_tab).len);
    h.ed.view3d.cam = .{ .eye = Vec3.v(0, 6, 9), .yaw = 0, .pitch = -0.5, .dist = 11 };
    h.settle();

    // The context's box is on screen under the pointer, and a click there picks nothing.
    const at = contextBox(h).?.pos;
    const spot = h.screen(at);
    try std.testing.expect(spot.x > h.ed.viewport.scene.pos.x and spot.x < h.ed.viewport.scene.pos.x + h.ed.viewport.scene.size.x);
    h.ed.doc.select(h.ed.items.items[0].sid);
    h.click(spot);
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.primary());
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);

    // The other scene puts the instance elsewhere: the box lands at another place.
    try h.ed.doc.setTabContext("scenes/other.scene");
    h.settle();
    try std.testing.expectEqualStrings("scenes/other.scene", h.ed.doc.context.?.path);
    const w_inst = (tr.Transform3D{ .pos = Vec3.v(-3, 1, 0) }).matrix();
    try expectVec(w_inst.inverseAffine().transformPoint(Vec3.v(1, 0.5, 1)), contextBox(h).?.pos, 1e-4);
    try std.testing.expect(buildViews(h).scene_context > 0);
}

const nest3_leaf =
    \\.{ .version = 1, .components = .{
    \\    .Transform3D = .{ .pos = .{ 1, 0, 0 } },
    \\    .Mesh3D = .{ .mesh = "builtin:cube" },
    \\} }
;

/// Uses the leaf twice, at (2, 0, 0) and (0, 0, 4).
const nest3_mid =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "mid", .components = .{ .Transform3D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/nest3_leaf.scene", .components = .{ .Transform3D = .{ .pos = .{ 2, 0, 0 } }, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .local = 3, .prefab = "prefabs/nest3_leaf.scene", .components = .{ .Transform3D = .{ .pos = .{ 0, 0, 4 } }, .ChildOf = .{ .parent = 1 } } },
    \\    },
    \\}
    \\
;

const nest3_wing =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .local = 1, .name = "wing", .components = .{ .Transform3D = .{} } },
    \\        .{ .local = 2, .prefab = "prefabs/nest3_mid.scene", .components = .{ .Transform3D = .{ .pos = .{ 3, 0, 0 } }, .ChildOf = .{ .parent = 1 } } },
    \\        .{ .local = 3, .name = "box", .components = .{ .Transform3D = .{ .pos = .{ 0, 1, 0 } }, .ChildOf = .{ .parent = 1 }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

/// The wing is moved, turned a quarter about y and doubled: the middle level.
const nest3_outer =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/nest3_wing.scene", .components = .{ .Transform3D = .{ .pos = .{ 10, 0, 0 }, .rot_deg = .{ 0, 90, 0 }, .scale = .{ 2, 2, 2 } } } },
    \\        .{ .id = 2, .name = "other", .components = .{ .Transform3D = .{ .pos = .{ 0, 0, 5 } }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

const nest3_near =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/nest3_mid.scene", .components = .{ .Transform3D = .{ .pos = .{ 4, 0, 0 } } } },
    \\    },
    \\}
    \\
;

/// The scene the editor starts on: the wing, so the leaf is three files down.
const nest3_main =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .prefab = "prefabs/nest3_wing.scene" },
    \\    },
    \\}
    \\
;

fn namedPos(h: *Harness, name: []const u8) ?Vec3 {
    const cx = h.ed.doc.context orelse return null;
    var q = cx.world.query(.{ scene.Name, tr.GlobalTransform3D }).chunks();
    while (q.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(tr.GlobalTransform3D)) |n, g| if (std.mem.eql(u8, n.str, name)) return g.pos;
    }
    return null;
}

test "editor: a 3D file used through other files shows the scene that holds it, placed through every level" {
    const h = try Harness.create(.{ .gpa = alloc, .text = nest3_main, .disk = true, .files = &.{
        .{ .path = "prefabs/nest3_leaf.scene", .bytes = nest3_leaf },
        .{ .path = "prefabs/nest3_mid.scene", .bytes = nest3_mid },
        .{ .path = "prefabs/nest3_wing.scene", .bytes = nest3_wing },
        .{ .path = "scenes/nest3_outer.scene", .bytes = nest3_outer },
        .{ .path = "scenes/nest3_near.scene", .bytes = nest3_near },
    } });
    defer h.deinit();
    h.ed.tabs.request(h.ed, "prefabs/nest3_leaf.scene");
    h.settle();
    try std.testing.expect(h.ed.is3d);

    // The started-on scene first, then the nearest, then by name; indirect ones say how.
    const cands = h.ed.doc.contextCandidates(h.ed.doc.active_tab);
    try std.testing.expectEqual(@as(usize, 3), cands.len);
    try std.testing.expectEqualStrings("scenes/t3.scene", cands[0]);
    try std.testing.expectEqualStrings("scenes/nest3_near.scene", cands[1]);
    try std.testing.expectEqualStrings("scenes/nest3_outer.scene", cands[2]);
    var lb: [200]u8 = undefined;
    try std.testing.expectEqualStrings("scenes/nest3_outer.scene (via prefabs/nest3_wing.scene > prefabs/nest3_mid.scene)", h.ed.doc.contextLabel(h.ed.doc.active_tab, 2, &lb));
    try std.testing.expectEqualStrings("scenes/nest3_near.scene (via prefabs/nest3_mid.scene)", h.ed.doc.contextLabel(h.ed.doc.active_tab, 1, &lb));

    try h.ed.doc.setTabContext("scenes/nest3_outer.scene");
    h.settle();
    const cx = h.ed.doc.context orelse return error.NoContext;
    try std.testing.expect(cx.is3d);
    // Two leaves in the wing: the first is used, and the picker says there are two.
    try std.testing.expectEqual(@as(usize, 2), h.ed.doc.contextInstances());
    var nb: [80]u8 = undefined;
    try std.testing.expectEqualStrings("2 instances, the first is shown", h.ed.doc.contextNote(&nb));

    // Both leaves are gone and the rest is there: the pillar "box" and "other" keep their meshes, the
    // wing and its mid have none.
    var meshes: usize = 0;
    var mq = cx.world.query(.{render3d_comps.Mesh3D}).chunks();
    while (mq.next()) |ch| meshes += ch.entities().len;
    try std.testing.expectEqual(@as(usize, 2), meshes);

    // Where the first leaf is in the scene, through the wing (moved, turned, doubled) and the mid.
    const wing = tr.Transform3D{ .pos = Vec3.v(10, 0, 0), .rot = .{ .x = 0, .y = 0.70710677, .z = 0, .w = 0.70710677 }, .scale = Vec3.v(2, 2, 2) };
    const wing_g = tr.GlobalTransform3D.of(wing);
    const mid_g = (tr.Transform3D{ .pos = Vec3.v(3, 0, 0) }).under(wing_g);
    const leaf_g = (tr.Transform3D{ .pos = Vec3.v(2, 0, 0) }).under(mid_g);
    try expectVec(Vec3.v(10, 0, -10), leaf_g.pos, 1e-4);
    // The file puts the leaf's root at (1, 0, 0).
    const to_file = (tr.Transform3D{ .pos = Vec3.v(1, 0, 0) }).matrix().mul(leaf_g.matrix().inverseAffine());
    const box_world = (tr.Transform3D{ .pos = Vec3.v(0, 1, 0) }).under(wing_g).pos;
    try expectVec(to_file.transformPoint(box_world), namedPos(h, "box").?, 1e-4);
    try expectVec(to_file.transformPoint(Vec3.v(0, 0, 5)), namedPos(h, "other").?, 1e-4);
    // Not the place a position-only move would give.
    const moved_only = box_world.sub(leaf_g.pos).add(Vec3.v(1, 0, 0));
    try std.testing.expect(namedPos(h, "box").?.sub(moved_only).length() > 1);
    try std.testing.expect(buildViews(h).scene_context > 0);

    // The near scene holds the mid once, two leaves again.
    try h.ed.doc.setTabContext("scenes/nest3_near.scene");
    h.settle();
    try std.testing.expectEqual(@as(usize, 2), h.ed.doc.contextInstances());
    // The tab is still just the file, and the document is not dirty.
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: adding a component in the Inspector survives the game building a new world" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.inspector = true;
    const pivot = h.sid("pivot");
    h.ed.doc.select(pivot);
    h.settle();
    const light = for (h.ed.doc.reg.entries, 0..) |en, i| {
        if (std.mem.eql(u8, en.name, "PointLight3D")) break i;
    } else return error.NoPointLight;
    try std.testing.expect(h.ed.inspector.add_button.x > 0);
    h.click(h.ed.inspector.add_button);
    h.typeText("PointLight3D");
    try std.testing.expect(h.ed.inspector.add_option[light].x > 0);
    const before = h.game.world;
    h.click(h.ed.inspector.add_option[light]);
    try std.testing.expect(h.game.world != before);
    try std.testing.expect(h.game.world.has(render3d_comps.PointLight3D, h.ed.doc.entity(pivot).?));
}

// ---------------------------------------------------------------------------- issue 069: prefab tabs, 3D reparent

fn expectHas(hay: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, hay, needle) == null) {
        log.err("missing {s} in:\n{s}\n", .{ needle, hay });
        return error.TestExpectedContains;
    }
}

fn expectLacks(hay: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, hay, needle) != null) {
        log.err("unexpected {s} in:\n{s}\n", .{ needle, hay });
        return error.TestExpectedLacks;
    }
}

fn expectPoint(p: ImVec2) !void {
    try std.testing.expect(p.x > 0 and p.y > 0);
}

fn registryIndex(h: *Harness, name: []const u8) !usize {
    for (h.ed.doc.reg.entries, 0..) |en, i| {
        if (std.mem.eql(u8, en.name, name)) return i;
    }
    return error.NoSuchComponent;
}

/// Drags the row of `from` onto the row of `to` in the Hierarchy, as the pointer would.
fn dragRow(h: *Harness, from: u32, to: u32) !void {
    return dragRowWith(.{ .h = h, .from = from, .to = to, .alt = false });
}

/// `alt` is held when the pointer is let go over the target, which keeps the local transform.
fn dragRowWith(o: struct { h: *Harness, from: u32, to: u32, alt: bool }) !void {
    o.h.settle();
    const a = o.h.ed.hierarchy.rowOf(o.from) orelse return error.NoRow;
    const b = o.h.ed.hierarchy.rowOf(o.to) orelse return error.NoRow;
    o.h.mouseTo(a);
    o.h.button(.{ .b = 0, .down = true });
    o.h.dragTo(a, b, 8);
    if (o.alt) o.h.key(.{ .k = c.ImGuiMod_Alt, .down = true });
    o.h.button(.{ .b = 0, .down = false });
    if (o.alt) o.h.key(.{ .k = c.ImGuiMod_Alt, .down = false });
    o.h.settle();
}

const shrine_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "floor", .components = .{
    \\            .Transform3D = .{ .scale = .{ 20, 1, 20 } },
    \\            .Mesh3D = .{ .mesh = "builtin:ground" },
    \\        } },
    \\        .{ .id = 2, .name = "shrine", .prefab = "prefabs/shrine.scene", .components = .{
    \\            .Transform3D = .{ .pos = .{ 3.4, 0, -0.8 }, .rot_deg = .{ 0, -34.377, 0 }, .scale = .{ 1.5, 1.5, 1.5 } },
    \\        } },
    \\    },
    \\}
    \\
;

/// An instance of the tree prefab: its lamp node has an override, and two plain entities wait to be
/// moved under it.
pub const rig_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 2, .prefab = "prefabs/rig.scene", .components = .{
    \\            .Transform3D = .{ .pos = .{ 2, 0, 1 }, .rot_deg = .{ 0, 90, 0 } },
    \\        }, .children = .{
    \\            .{ .local = 2, .id = 3 },
    \\            .{ .local = 3, .id = 4 },
    \\            .{ .local = 4, .id = 5, .components = .{ .PointLight3D = .{ .range = 9 } } },
    \\        } },
    \\        .{ .id = 6, .name = "a", .components = .{ .Transform3D = .{ .pos = .{ 5, 0, 0 } } } },
    \\        .{ .id = 7, .name = "b", .components = .{ .Transform3D = .{ .pos = .{ 0, 0, 4 } } } },
    \\    },
    \\}
    \\
;

fn lastConsoleLine(h: *const Harness) []const u8 {
    return h.ed.console.at(h.ed.console.len() - 1).slice();
}

test "editor: + Entity in a prefab tab adds a node under the root, Save writes it into the file, and the instance shows it" {
    var h = try Harness.createDisk(shrine_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.inspector = true;
    h.settle();
    h.ed.tabs.request(h.ed, "prefabs/shrine.scene");
    h.settle();
    try std.testing.expect(h.ed.doc.isPrefabTab());
    try std.testing.expectEqual(@as(usize, 1), h.ed.items.items.len);

    // + Entity, then a PointLight3D from the Inspector's list, as the user did.
    try expectPoint(h.ed.hierarchy.add_entity);
    h.click(h.ed.hierarchy.add_entity);
    try std.testing.expectEqual(@as(usize, 2), h.ed.items.items.len);
    const light = h.ed.doc.primary().?;
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(light).?).?.eql(h.ed.doc.entity(doc_mod.prefab_root_id).?));
    h.settle();
    const point_light = try registryIndex(h, "PointLight3D");
    h.click(h.ed.inspector.add_button);
    h.typeText("PointLight3D");
    try expectPoint(h.ed.inspector.add_option[point_light]);
    h.click(h.ed.inspector.add_option[point_light]);
    try std.testing.expect(h.game.world.has(render3d_comps.PointLight3D, h.ed.doc.entity(light).?));
    try h.ed.doc.rename(light, "ankara light");
    try h.ed.doc.setTransform3D(.{ .sid = light, .t = .{ .pos = Vec3.v(0, 2, 0) }, .label = "Move" });
    try std.testing.expect(h.ed.doc.dirty);

    try h.ed.doc.save();
    const file = try h.scratch.read("prefabs/shrine.scene");
    defer fileio.alloc.free(file);
    try expectHas(file, ".entities");
    try expectHas(file, ".local = 1");
    try expectHas(file, ".Mesh3D = .{ .mesh = \"builtin:cube\" }");
    try expectHas(file, ".local = 2");
    try expectHas(file, ".name = \"ankara light\"");
    try expectHas(file, ".PointLight3D");
    try expectHas(file, ".ChildOf = .{ .parent = 1 }");
    try expectHas(file, ".pos = .{ 0, 2, 0 }");
    // The tab reads the file again: the node is part of the instance now, and nothing is left to save.
    try std.testing.expect(!h.ed.doc.dirty);
    try std.testing.expectEqual(@as(usize, 2), h.ed.items.items.len);
    try std.testing.expect(h.game.world.has(scene.PrefabChild, h.ed.doc.entity(h.sid("ankara light")).?));

    // The scene that instances it has the light as a child of the shrine, where the file puts it.
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    const shrine = h.sid("shrine");
    const lamp = h.sid("ankara light");
    try std.testing.expect(lamp != 0);
    try std.testing.expect(h.game.world.has(render3d_comps.PointLight3D, h.ed.doc.entity(lamp).?));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(lamp).?).?.eql(h.ed.doc.entity(shrine).?));
    const inst = tr.Transform3D{ .pos = Vec3.v(3.4, 0, -0.8), .rot = m3.Quat.fromEuler(0, std.math.degreesToRadians(@as(f32, -34.377)), 0), .scale = Vec3.v(1.5, 1.5, 1.5) };
    try expectVec(inst.matrix().transformPoint(Vec3.v(0, 2, 0)), h.world(lamp).pos, 1e-3);
    // The instance itself keeps its own place.
    try expectVec(Vec3.v(3.4, 0, -0.8), h.local(shrine).pos, 1e-5);
    try expectNear(1.5, h.local(shrine).scale.x, 1e-6);
}

test "editor: a prefab tab deletes and reparents nodes; a scene's override on another node still applies" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.settle();
    // The scene's override of the lamp.
    try std.testing.expectEqual(@as(f32, 9), try h.ed.doc.getField(f32, h.sid("lamp"), "PointLight3D", "range"));
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    try std.testing.expect(h.ed.doc.isPrefabTab());
    try std.testing.expectEqual(@as(usize, 4), h.ed.items.items.len);

    // The hand goes (the Delete button), the lamp moves under the arm (a drag in the Hierarchy).
    h.ed.doc.select(h.sid("hand"));
    h.settle();
    try expectPoint(h.ed.hierarchy.delete);
    h.click(h.ed.hierarchy.delete);
    try std.testing.expectEqual(@as(usize, 3), h.ed.items.items.len);
    try std.testing.expectEqual(@as(u32, 0), h.sid("hand"));
    try dragRow(h, h.sid("lamp"), h.sid("arm"));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(h.sid("lamp")).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    // It stayed where it was in the world: the rig is at the origin here, the lamp 2 along z.
    try expectVec(Vec3.v(0, 0, 2), h.world(h.sid("lamp")).pos, 1e-4);
    try std.testing.expect(h.ed.doc.dirty);
    try h.ed.doc.save();

    const file = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(file);
    try expectLacks(file, "hand");
    try expectLacks(file, ".local = 3");
    try expectHas(file, ".local = 2");
    try expectHas(file, ".local = 4");
    try expectHas(file, ".range = 7");
    // The lamp's parent is the arm, local id 2.
    const lamp_at = std.mem.find(u8, file, ".local = 4").?;
    try expectHas(file[lamp_at..], ".ChildOf = .{ .parent = 2 }");
    // The root and arm keep their ids and their components.
    try expectHas(file, ".local = 1");
    try expectHas(file, ".mesh = \"builtin:cube\"");

    // The scene: the hand is gone, the lamp is under the arm, and the override on the lamp still holds.
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try std.testing.expectEqual(@as(u32, 0), h.sid("hand"));
    const lamp = h.sid("lamp");
    try std.testing.expectEqual(@as(f32, 9), try h.ed.doc.getField(f32, lamp, "PointLight3D", "range"));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(lamp).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    // The instance keeps its own place; the lamp sits where its new parent and its local say.
    const inst = tr.Transform3D{ .pos = Vec3.v(2, 0, 1), .rot = .{ .x = 0, .y = 0.70710677, .z = 0, .w = 0.70710677 } };
    try expectVec(inst.matrix().transformPoint(Vec3.v(0, 0, 2)), h.world(lamp).pos, 1e-3);
    // Saving the scene keeps the override and the other node's id.
    const text = try h.ed.doc.sceneBytes();
    defer alloc.free(text);
    try expectHas(text, ".range = 9");
}

test "editor: a node added to a prefab does not take the place of one that is gone, and a nested prefab can be added" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    // Under the arm: a new empty node and an instance of the lamp prefab dropped into the tab.
    h.ed.doc.select(h.sid("arm"));
    const empty = try h.ed.doc.createEntity(.{ .name = "empty" });
    h.ed.doc.select(h.sid("arm"));
    const lamp_inst = try h.ed.doc.instantiatePrefab3("prefabs/lamp.scene", Vec3.v(0, 3, 0));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(lamp_inst).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    _ = empty;
    // The last node of the file goes; the new ones come after the ids it had.
    try h.ed.doc.deleteEntities(&.{h.sid("lamp")});
    try h.ed.doc.save();
    const file = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(file);
    try expectHas(file, ".local = 5");
    try expectHas(file, ".local = 6");
    try expectHas(file, ".prefab = \"prefabs/lamp.scene\"");
    try expectLacks(file, ".local = 4");
    // The file loads as a prefab: the scene that instances it builds from it.
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try std.testing.expect(h.sid("empty") != 0);
    try std.testing.expectEqual(@as(u32, 0), h.sid("lamp"));
    var lamps: usize = 0;
    var q = h.game.world.query(.{render3d_comps.PointLight3D}).chunks();
    while (q.next()) |ch| lamps += ch.entities().len;
    // The hand's light and the nested lamp instance's.
    try std.testing.expectEqual(@as(usize, 2), lamps);
}

test "editor: a prefab tab refuses what the file cannot hold, and says why" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    const root = doc_mod.prefab_root_id;
    // The root: no delete, no copy, no parent.
    try std.testing.expectError(error.PrefabRoot, h.ed.doc.deleteEntities(&.{root}));
    try std.testing.expectError(error.PrefabRoot, h.ed.doc.duplicateEntities(.{ .ids = &.{root} }));
    try std.testing.expectError(error.PrefabRoot, h.ed.doc.reparent(.{ .ids = &.{root}, .parent = h.sid("arm") }));
    // The file itself, and a prefab that holds it, cannot be dropped into it: the file would contain itself.
    try std.testing.expectError(error.NotSavable, h.ed.doc.instantiatePrefab3("prefabs/rig.scene", Vec3.v(0, 0, 0)));
    try std.testing.expectError(error.NotSavable, h.ed.doc.instantiatePrefab3("prefabs/holder.scene", Vec3.v(0, 0, 0)));
    try std.testing.expect(!h.ed.doc.dirty);
    try std.testing.expectEqual(@as(usize, 4), h.ed.items.items.len);

    // A variant of a prefab that has children keeps the base's ids, so it takes no new node.
    h.ed.tabs.request(h.ed, "prefabs/rig_variant.scene");
    h.settle();
    h.ed.doc.select(doc_mod.prefab_root_id);
    try std.testing.expectError(error.NotSavable, h.ed.doc.createEntity(.{ .name = "x" }));
    try std.testing.expect(!h.ed.doc.dirty);

    // Nodes a nested prefab brought: no new node below them, no copy, nothing moved under them.
    h.ed.tabs.request(h.ed, "prefabs/holder.scene");
    h.settle();
    const arm = h.sid("arm");
    try std.testing.expect(arm != 0);
    h.ed.doc.select(arm);
    try std.testing.expectError(error.NotSavable, h.ed.doc.createEntity(.{ .name = "x" }));
    try std.testing.expectError(error.NotSavable, h.ed.doc.duplicateEntities(.{ .ids = &.{arm} }));
    try std.testing.expectError(error.NotSavable, h.ed.doc.reparent(.{ .ids = &.{h.sid("lamp")}, .parent = arm }));
    try std.testing.expect(!h.ed.doc.dirty);
    try std.testing.expect(std.mem.find(u8, lastConsoleLine(h), "nested prefab") != null);
}

test "editor: a prefab tab deletes and moves the nodes of a nested prefab, and the file says so" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.ed.tabs.request(h.ed, "prefabs/holder.scene");
    h.settle();
    // The nested rig's hand goes, and its lamp moves under the holder's own root.
    try h.ed.doc.deleteEntities(&.{h.sid("hand")});
    try h.ed.doc.reparent(.{ .ids = &.{h.sid("lamp")}, .parent = doc_mod.prefab_root_id });
    try h.ed.doc.save();
    const file = try h.scratch.read("prefabs/holder.scene");
    defer fileio.alloc.free(file);
    try expectHas(file, ".removed_children = .{ 3 }");
    try expectHas(file, ".local = 4");
    try expectHas(file, ".ChildOf = .{ .parent = 1 }");
    try std.testing.expectEqual(@as(u32, 0), h.sid("hand"));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(h.sid("lamp")).?).?.eql(h.ed.doc.entity(doc_mod.prefab_root_id).?));
    // The rig file itself did not change.
    const rig = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(rig);
    try expectHas(rig, ".local = 3");
}

test "editor: Duplicate in a prefab tab copies a node under the same parent, and Save writes the copy" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    h.ed.doc.select(h.sid("hand"));
    h.settle();
    try expectPoint(h.ed.hierarchy.duplicate);
    h.click(h.ed.hierarchy.duplicate);
    try std.testing.expectEqual(@as(usize, 5), h.ed.items.items.len);
    const copy = h.ed.doc.primary().?;
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(copy).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    try h.ed.doc.save();
    const file = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(file);
    try expectHas(file, ".name = \"hand copy\"");
    try expectHas(file, ".local = 5");
    try std.testing.expect(h.sid("hand copy") != 0);
    try std.testing.expectEqual(@as(usize, 5), h.ed.items.items.len);
}

test "editor: dragging a 3D entity onto another reparents it keeping its world place, or its local one with Alt, and undo restores it" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.hierarchy = true;
    h.settle();
    const a = h.sid("box a");
    const pivot = h.sid("pivot");
    const before = try h.ed.doc.sceneBytes();
    defer alloc.free(before);
    try expectVec(Vec3.v(0, 0, 0), h.world(a).pos, 1e-5);

    // Keep world: the cube stays where it is in the world, its local transform is recomputed.
    try dragRow(h, a, pivot);
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(a).?).?.eql(h.ed.doc.entity(pivot).?));
    try expectVec(Vec3.v(0, 0, 0), h.world(a).pos, 1e-4);
    try std.testing.expect(h.local(a).pos.x != 0 or h.local(a).pos.z != 0);
    try std.testing.expect(h.ed.doc.dirty);
    // One undo step.
    try h.ed.doc.undo();
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(h.sid("box a")).?) == null);
    const undone = try h.ed.doc.sceneBytes();
    defer alloc.free(undone);
    try std.testing.expectEqualStrings(before, undone);

    // Keep local (Alt): the numbers stay, the cube moves with its new parent.
    try dragRowWith(.{ .h = h, .from = h.sid("box a"), .to = h.sid("pivot"), .alt = true });
    const a2 = h.sid("box a");
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(a2).?).?.eql(h.ed.doc.entity(h.sid("pivot")).?));
    try expectVec(Vec3.v(0, 0, 0), h.local(a2).pos, 1e-6);
    try expectVec(Vec3.v(6, 0, 2), h.world(a2).pos, 1e-4);
    try h.ed.doc.undo();
    const undone2 = try h.ed.doc.sceneBytes();
    defer alloc.free(undone2);
    try std.testing.expectEqualStrings(before, undone2);
}

test "editor: a failed reparent says so in the console and changes nothing" {
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{ .id = 1, .name = "post", .components = .{ .Transform3D = .{ .pos = .{ 1, 0, 0 } } } },
        \\        .{ .id = 2, .name = "group" },
        \\        .{ .id = 3, .name = "child", .components = .{ .Transform3D = .{}, .ChildOf = .{ .parent = 1 } } },
        \\    },
        \\}
        \\
    ;
    var h = try Harness.create(.{ .gpa = alloc, .text = text });
    defer h.deinit();
    const before = try h.ed.doc.sceneBytes();
    defer alloc.free(before);
    // A parent without a transform: the entity stays where it is.
    h.ed.report("reparent", h.ed.doc.reparent(.{ .ids = &.{1}, .parent = 2 }));
    try std.testing.expect(std.mem.find(u8, lastConsoleLine(h), "reparent") != null);
    try std.testing.expect(std.mem.find(u8, lastConsoleLine(h), "Transform3D") != null);
    // Under its own child: a cycle.
    h.ed.report("reparent", h.ed.doc.reparent(.{ .ids = &.{1}, .parent = 3 }));
    try std.testing.expect(std.mem.find(u8, lastConsoleLine(h), "under itself") != null);
    const after = try h.ed.doc.sceneBytes();
    defer alloc.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(!h.ed.doc.dirty);
    try std.testing.expect(!h.ed.doc.canUndo());
}

test "editor: a scene entity dragged under a prefab instance, or one of its nodes, is still a child after save and reload" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.settle();
    const a = h.sid("a");
    const b = h.sid("b");
    // `a` under the instance root (id 2), `b` under the arm node.
    try dragRow(h, a, 2);
    try dragRow(h, h.sid("b"), h.sid("arm"));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(a).?).?.eql(h.ed.doc.entity(2).?));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(b).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    const a_world = h.world(a).pos;
    try expectVec(Vec3.v(5, 0, 0), a_world, 1e-4);
    try h.ed.doc.save();

    // A new world, built from the file as saved.
    const saved = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(saved);
    h.game.editorReload(saved);
    h.ed.doc.reloads +%= 1;
    h.settle();
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(h.sid("a")).?).?.eql(h.ed.doc.entity(2).?));
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(h.sid("b")).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    try expectVec(a_world, h.world(h.sid("a")).pos, 1e-4);
    try expectVec(Vec3.v(0, 0, 4), h.world(h.sid("b")).pos, 1e-4);
}

test "editor: Revert to scene file on a 3D instance keeps its position, rotation and scale" {
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{ .id = 1, .name = "shrine", .prefab = "prefabs/shrine.scene", .components = .{
        \\            .Transform3D = .{ .pos = .{ 3.4, 0, -0.8 }, .rot_deg = .{ 0, -34.377, 0 }, .scale = .{ 1.5, 1.5, 1.5 } },
        \\            .Mesh3D = .{ .mesh = "builtin:ground" },
        \\        } },
        \\    },
        \\}
        \\
    ;
    var h = try Harness.create(.{ .gpa = alloc, .text = text });
    defer h.deinit();
    h.inspector = true;
    h.ed.doc.select(1);
    h.settle();
    try std.testing.expectEqualStrings("builtin:ground", try h.ed.doc.getString(1, "Mesh3D", "mesh"));
    try expectPoint(h.ed.inspector.revert_button);
    h.click(h.ed.inspector.revert_button);
    // The file's mesh is back; the place is the scene's.
    try std.testing.expectEqualStrings("builtin:cube", try h.ed.doc.getString(1, "Mesh3D", "mesh"));
    const t = h.local(1);
    try expectVec(Vec3.v(3.4, 0, -0.8), t.pos, 1e-5);
    try expectNear(-0.29552, t.rot.y, 1e-5);
    try expectNear(0.95534, t.rot.w, 1e-5);
    try expectVec(Vec3.v(1.5, 1.5, 1.5), t.scale, 1e-6);
    const after = try h.ed.doc.sceneBytes();
    defer alloc.free(after);
    try expectHas(after, ".scale = .{ 1.5, 1.5, 1.5 }");
    try h.ed.doc.undo();
    try std.testing.expectEqualStrings("builtin:ground", try h.ed.doc.getString(1, "Mesh3D", "mesh"));
}

test "editor: saving a 3D selection as a scene keeps the instance's place and starts the file at the origin" {
    var h = try Harness.createDisk(scene_text);
    defer h.deinit();
    const pivot = h.sid("pivot");
    const before = h.local(pivot);
    const id = try h.ed.doc.saveSelectionAsScene(.{ .ids = &.{pivot}, .path = "prefabs/pivot_group.scene" });
    try std.testing.expectEqual(pivot, id);
    const t = h.local(id);
    try expectVec(before.pos, t.pos, 1e-6);
    try expectVec(before.scale, t.scale, 1e-6);
    try expectNear(before.rot.y, t.rot.y, 1e-6);
    const file = try h.scratch.read("prefabs/pivot_group.scene");
    defer fileio.alloc.free(file);
    try expectLacks(file, ".pos = .{ 6");
    try expectLacks(file, ".scale = .{ 2");
    try std.testing.expect(h.sid("box b") != 0);
    try expectVec(h.world(h.sid("box b")).pos, before.matrix().transformPoint(Vec3.v(0, 0, 0)), 1e-4);
}

fn expectWarning(h: *Harness, needle: []const u8) !void {
    for (h.game.loaded.warnings) |wn| {
        if (std.mem.find(u8, wn, needle) != null) return;
    }
    log.err("no warning with {s}; warnings:\n", .{needle});
    for (h.game.loaded.warnings) |wn| log.err("  {s}\n", .{wn});
    return error.TestExpectedWarning;
}

test "editor: a local id of a deleted node is never given to a new node, so a scene's old override does not land on it" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    // The lamp has the highest id (4). It goes, and the file remembers that 4 was taken.
    try h.ed.doc.deleteEntities(&.{h.sid("lamp")});
    try h.ed.doc.save();
    const first = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(first);
    try expectLacks(first, ".local = 4");
    try expectHas(first, ".next_local = 5");
    // Another save, another new node.
    h.ed.doc.select(doc_mod.prefab_root_id);
    _ = try h.ed.doc.createEntity(.{ .name = "fresh" });
    try h.ed.doc.save();
    const second = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(second);
    try expectHas(second, ".local = 5");
    try expectLacks(second, ".local = 4");

    // The scene still has an override for node 4 (a light with range 9). It is dropped with a warning
    // and does not touch the new node.
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try expectWarning(h, "has no child 4 any more");
    const fresh = h.sid("fresh");
    try std.testing.expect(fresh != 0);
    try std.testing.expect(!h.game.world.has(render3d_comps.PointLight3D, h.ed.doc.entity(fresh).?));
}

test "editor: a scene entity under a prefab node that the prefab deleted loads, under the instance root, with a warning" {
    const text =
        \\.{
        \\    .version = 1,
        \\    .entities = .{
        \\        .{ .id = 2, .prefab = "prefabs/rig.scene", .components = .{
        \\            .Transform3D = .{ .pos = .{ 2, 0, 1 } },
        \\        }, .children = .{
        \\            .{ .local = 2, .id = 3 },
        \\            .{ .local = 3, .id = 4 },
        \\            .{ .local = 4, .id = 5 },
        \\        } },
        \\        .{ .id = 6, .name = "a", .components = .{
        \\            .Transform3D = .{ .pos = .{ 5, 0, 0 } },
        \\            .ChildOf = .{ .parent = 3 },
        \\        } },
        \\    },
        \\}
        \\
    ;
    var h = try Harness.createDisk(text);
    defer h.deinit();
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(6).?).?.eql(h.ed.doc.entity(h.sid("arm")).?));
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    try h.ed.doc.deleteEntities(&.{h.sid("arm")});
    try h.ed.doc.save();
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    // It loaded: the entity is there, under the instance root, with its own local transform.
    const a = h.sid("a");
    try std.testing.expect(a != 0);
    try std.testing.expect(h.ed.doc.parentOf(h.ed.doc.entity(a).?).?.eql(h.ed.doc.entity(2).?));
    try expectVec(Vec3.v(5, 0, 0), h.local(a).pos, 1e-6);
    try expectWarning(h, "entity 6 was a child of node 3");
    try std.testing.expectEqual(@as(u32, 0), h.sid("arm"));
}

test "editor: one undo after a prefab tab's save undoes the edit before it, and the old file is served from memory to that tab only" {
    var h = try Harness.createDisk(rig_scene);
    defer h.deinit();
    h.hierarchy = true;
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    const tab_index = h.ed.doc.active_tab;
    try expectPoint(h.ed.hierarchy.add_entity);
    h.click(h.ed.hierarchy.add_entity);
    try std.testing.expect(h.sid("Entity") != 0);
    try h.ed.doc.save();
    try std.testing.expect(!h.ed.doc.dirty);
    const saved = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(saved);
    try expectHas(saved, ".name = \"Entity\"");
    // A save is no step: the history is what the edits made, and saving again changes nothing.
    const steps = h.ed.doc.undo_stack.items.len;
    try h.ed.doc.save();
    try std.testing.expectEqual(steps, h.ed.doc.undo_stack.items.len);

    // One undo: the part is gone, the tab is unsaved, the disk still has the part.
    try h.ed.doc.undo();
    try std.testing.expectEqual(@as(u32, 0), h.sid("Entity"));
    try std.testing.expect(h.ed.doc.dirty and h.ed.doc.tabDirty(tab_index));
    const on_disk = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(on_disk);
    try expectHas(on_disk, ".name = \"Entity\"");
    // A scene tab still reads the disk: its instance has the part.
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try std.testing.expect(h.sid("Entity") != 0);
    h.ed.tabs.request(h.ed, "prefabs/rig.scene");
    h.settle();
    try std.testing.expectEqual(@as(u32, 0), h.sid("Entity"));
    try std.testing.expect(h.ed.doc.tabDirty(h.ed.doc.active_tab));

    // One redo: the part is back, as a node of the saved file, and the tab is clean.
    try h.ed.doc.redo();
    try std.testing.expect(h.sid("Entity") != 0);
    try std.testing.expect(h.game.world.has(scene.PrefabChild, h.ed.doc.entity(h.sid("Entity")).?));
    try std.testing.expect(!h.ed.doc.dirty);

    // Undo and save: the disk loses the part, and a scene reloads without it.
    try h.ed.doc.undo();
    try std.testing.expect(h.ed.doc.dirty);
    try h.ed.doc.save();
    try std.testing.expect(!h.ed.doc.dirty);
    const after = try h.scratch.read("prefabs/rig.scene");
    defer fileio.alloc.free(after);
    try expectLacks(after, "Entity");
    h.ed.tabs.request(h.ed, "scenes/t3.scene");
    h.settle();
    try std.testing.expectEqual(@as(u32, 0), h.sid("Entity"));
    try std.testing.expect(h.sid("lamp") != 0);
}

test "editor: the Inspector lists the animation level of detail fields of an Animator3D and not its state" {
    const reg = scene.Registry.init(.{render3d_comps.Animator3D});
    const fd = reg.entries[reg.find("Animator3D").?].fields;
    var a: render3d_comps.Animator3D = .{};
    var seen_bias = false;
    var seen_pin = false;
    for (fd.fields) |*x| {
        if (!fields_mod.shown(&fd, std.mem.asBytes(&a), x)) continue;
        if (std.mem.eql(u8, x.name, "lod_bias")) seen_bias = true;
        if (std.mem.eql(u8, x.name, "lod_pin")) seen_pin = true;
        try std.testing.expect(!std.mem.eql(u8, x.name, "lod"));
    }
    try std.testing.expect(seen_bias and seen_pin);
}

const nav_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "floor", .components = .{ .Transform3D = .{ .pos = .{ 0, -0.5, 0 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 10, 0.5, 10 } }, .layer = .world } } },
    \\        .{ .id = 2, .name = "wall", .components = .{ .Transform3D = .{ .pos = .{ 0, 1, 0 } }, .Body3D = .{ .kind = .static }, .Collider3D = .{ .shape = .{ .box = .{ 0.3, 1, 4 } }, .layer = .world } } },
    \\        .{ .id = 3, .name = "crate", .components = .{ .Transform3D = .{ .pos = .{ 5, 1, 6 }, .scale = .{ 2, 2, 2 } }, .Mesh3D = .{ .mesh = "builtin:cube" }, .ModelCollider = .{ .mode = .box, .layer = .world } } },
    \\        .{ .id = 4, .name = "walker", .components = .{ .Transform3D = .{ .pos = .{ -6, 0, 0 } }, .NavAgent3D = .{ .goal = .{ .point = .{ 6, 0, 0 } } } } },
    \\        .{ .id = 5, .name = "lamp", .components = .{ .Transform3D = .{ .pos = .{ -5, 3, 0 } }, .PointLight3D = .{ .range = 5 } } },
    \\        .{ .id = 6, .name = "navigation", .components = .{ .NavMesh3D = .{ .asset = "level.navmesh" } } },
    \\        .{ .id = 7, .name = "idler", .components = .{ .Transform3D = .{ .pos = .{ -6, 0, 3 } }, .NavAgent3D = .{} } },
    \\    },
    \\}
    \\
;

fn navNotes(h: *Harness, buf: []u8, bad: *usize) []const u8 {
    return (h).notesOf(nav3d.NavMesh3D, 6, buf, bad);
}

fn navFrame(h: *Harness) [2]usize {
    h.game.shapes.frameDone();
    h.frame();
    const f = h.game.shapes.collect();
    return .{ f.of(.{ .dim = .d3, .scene_view = true }).len, f.of(.{ .dim = .d3, .scene_view = false }).len };
}

test "editor: Bake navigation writes the mesh a fresh bake of the scene makes and loads it; the Scene view shows it and the selected agent's path, a moved wall marks it stale, and Play paths the agent to the goal the scene gave it" {
    if (!debug.compiled) return error.SkipZigTest;
    var s = try Scratch.init();
    defer s.deinit();
    var pb: [256]u8 = undefined;
    const file = fileio.pathIn(&pb, s.path(), "level.navmesh").?;
    try std.testing.expect(fileio.writeFile(file, "not a mesh"));
    var sb: [256]u8 = undefined;
    try std.testing.expect(fileio.writeFile(fileio.pathIn(&sb, s.path(), "level.navmesh.stamp").?, "old"));

    var h = try Harness.create(.{ .gpa = alloc, .text = nav_scene, .nav = true, .asset_root = s.path() });
    defer h.deinit();
    const doc = &h.ed.doc;
    var nb: [1024]u8 = undefined;
    var bad: usize = 0;
    try expectHas(navNotes(h, &nb, &bad), "missing or does not load");
    try std.testing.expectEqual(@as(usize, 1), bad);
    try std.testing.expect(!nav3d.ready(doc.world()));
    try std.testing.expectEqual([2]usize{ 0, 0 }, navFrame(h));

    const text_before = try doc.sceneBytes();
    defer alloc.free(text_before);
    const report = try Navigation.bake(doc, .{});
    const text_after = try doc.sceneBytes();
    defer alloc.free(text_after);
    try std.testing.expectEqualStrings(text_before, text_after);
    try std.testing.expect(!doc.dirty and !doc.canUndo());
    try std.testing.expectEqualStrings(file, report.path());

    var fresh: Game3 = .{ .world = undefined, .prefabs = undefined, .loaded = undefined, .nav = true, .reg = Game3.registry(true), .link = .{ .gpa = alloc, .assets = h.loaded } };
    fresh.prefabs = scene.Prefabs.init(.{ .gpa = alloc, .reg = &fresh.reg, .source = h.game.ownSource() });
    try fresh.load(nav_scene);
    defer {
        fresh.destroy();
        fresh.prefabs.deinit();
    }
    fresh.world.update(0);
    const want = try nav3d.bakeWorld(fresh.world, Layer, alloc, null);
    defer alloc.free(want.blob);
    const written = fileio.readFile(file).?;
    defer fileio.alloc.free(written);
    try std.testing.expectEqualSlices(u8, want.blob, written);
    try std.testing.expectEqual(want.polygons, report.polygons);
    try std.testing.expectEqual(want.blob.len, report.bytes);
    try std.testing.expectEqual(nav3d.sourceHash(fresh.world), nav3d.readStamp(&h.loaded.files, "level.navmesh"));
    try std.testing.expectEqual(nav3d.sourceHash(fresh.world).?, report.stamp);

    const mesh = nav3d.loadedMesh(doc.world()).?;
    try std.testing.expectEqual(want.polygons, mesh.polygonCount());
    var lb: [64]u8 = undefined;
    const notes = navNotes(h, &nb, &bad);
    try expectHas(notes, try std.mem.print(&lb, "{d} polygons, {d} bytes", .{ want.polygons, want.blob.len }));
    try expectHas(notes, "up to date");
    try std.testing.expectEqual(@as(usize, 0), bad);

    var edges: usize = 0;
    for (0..mesh.polygonCount()) |i| edges += mesh.polygon(@intCast(i)).?.len;
    try std.testing.expectEqual([2]usize{ 0, 0 }, navFrame(h));
    h.ed.navigation.show = true;
    try std.testing.expectEqual([2]usize{ edges, 0 }, navFrame(h));

    doc.select(4);
    var path: nav3d.Path = .{};
    try std.testing.expect(nav3d.previewPath(doc.world(), doc.entity(4).?, &path));
    try std.testing.expect(path.len >= 3 and @abs(path.corners[1].z) > 4);
    try std.testing.expectEqual([2]usize{ edges + path.len - 1 + 3 + 32, 0 }, navFrame(h));
    h.ed.navigation.show = false;
    try std.testing.expectEqual([2]usize{ path.len - 1 + 3 + 32, 0 }, navFrame(h));
    h.game.shapes.frameDone();
    h.frame();
    const first = h.game.shapes.collect().of(.{ .dim = .d3, .scene_view = true })[0];
    try expectVec(Vec3.v(-6, nav3d.draw.lift * 2, 0), Vec3.v(first.a[0], first.a[1], first.a[2]), 1e-5);
    try std.testing.expectEqual(@as(u8, 1), first.scene_only);
    doc.select(5);
    try std.testing.expectEqual([2]usize{ 0, 0 }, navFrame(h));
    doc.select(7);
    try std.testing.expectEqual([2]usize{ 0, 0 }, navFrame(h));
    try expectHas((h).notesOf(nav3d.NavAgent3D, 7, &nb, &bad), "no goal set, so no path preview");
    try std.testing.expectEqualStrings("", (h).notesOf(nav3d.NavAgent3D, 4, &nb, &bad));

    var t = h.local(5);
    t.pos = Vec3.v(3, 3, 3);
    try doc.setTransform3D(.{ .sid = 5, .t = t, .label = "move" });
    try doc.rename(2, "north wall");
    try expectHas(navNotes(h, &nb, &bad), "up to date");
    t = h.local(2);
    t.pos = Vec3.v(0, 1, 1.5);
    try doc.setTransform3D(.{ .sid = 2, .t = t, .label = "move" });
    try doc.closeEdit();
    try expectHas(navNotes(h, &nb, &bad), "stale");
    try std.testing.expectEqual(@as(usize, 1), bad);
    try doc.undo();
    try expectHas(navNotes(h, &nb, &bad), "up to date");
    try doc.redo();
    try expectHas(navNotes(h, &nb, &bad), "stale");

    const again = try Navigation.bake(doc, .{});
    try expectHas(navNotes(h, &nb, &bad), "up to date");
    const rewritten = fileio.readFile(file).?;
    defer fileio.alloc.free(rewritten);
    try std.testing.expect(!std.mem.eql(u8, written, rewritten));
    try std.testing.expectEqual(rewritten.len, again.bytes);
    try std.testing.expect(doc.canUndo());

    try doc.play();
    try std.testing.expectError(error.NotInEditMode, Navigation.bake(doc, .{}));
    const walker = doc.entity(4).?;
    doc.world().update(1.0 / 60.0);
    const agent = doc.world().get(nav3d.NavAgent3D, walker).?;
    try std.testing.expect(agent.path().len >= 3);
    doc.select(4);
    try std.testing.expectEqual([2]usize{ agent.path().len - 1 + 3 + 32, 0 }, navFrame(h));
    doc.stop();
}

test "editor: a bake says why it cannot run: no NavMesh3D, no file name, a game that never named its layers" {
    var h = try Harness.createNav(scene_text);
    defer h.deinit();
    try std.testing.expectError(error.NoNavMesh, Navigation.bake(&h.ed.doc, .{}));
    const sid = try h.ed.doc.createEntity(.{ .name = "navigation" });
    try h.ed.doc.addComponent(.{ .ids = &.{sid}, .comp = "NavMesh3D" });
    try std.testing.expectError(error.NoAsset, Navigation.bake(&h.ed.doc, .{}));
    h.ed.navigation.bakeAndReport(h.ed, .{});
    try expectHas(h.ed.console.at(h.ed.console.len() - 1).slice(), "names no file");
}

test "editor: a .navmesh is a known file kind in the asset folder, listed for the picker and not opened for editing" {
    var s = try Scratch.init();
    defer s.deinit();
    var pb: [256]u8 = undefined;
    const cave = fileio.pathIn(&pb, s.path(), "sub/cave.navmesh").?;
    fileio.makeParentDirs(cave);
    try std.testing.expect(fileio.writeFile(cave, "x"));
    var h = try Harness.create(.{ .gpa = alloc, .text = nav_scene, .nav = true, .asset_root = s.path() });
    defer h.deinit();
    const set = h.ed.doc.dataSetFor("sub/cave.navmesh").?;
    try std.testing.expect(!h.ed.doc.dataSets()[set].edit);
    var listed: std.ArrayList([]u8) = .empty;
    defer {
        for (listed.items) |p| alloc.free(p);
        listed.deinit(alloc);
    }
    h.ed.doc.listDataFiles(&listed);
    var found = false;
    for (listed.items) |p| found = found or std.mem.eql(u8, p, "sub/cave.navmesh");
    try std.testing.expect(found);
    const entry = h.ed.doc.reg.indexOf(nav3d.NavMesh3D).?;
    const field = fields_mod.locate(&h.ed.doc.reg.entries[entry].fields, "asset").?;
    try std.testing.expectEqual(scene.AssetKind.data, field.field.hint.asset.?);
    try std.testing.expectEqualStrings(".navmesh", field.field.hint.exts[0]);
}

test "editor: the stale note hashes the level once per change of the scene, not once per frame, and once for a whole Play" {
    var s = try Scratch.init();
    defer s.deinit();
    var h = try Harness.create(.{ .gpa = alloc, .text = nav_scene, .nav = true, .asset_root = s.path() });
    defer h.deinit();
    const doc = &h.ed.doc;
    _ = try Navigation.bake(doc, .{});
    h.inspector = true;
    h.ed.navigation.show = true;
    doc.select(6);
    h.frame();
    var nb: [1024]u8 = undefined;
    var bad: usize = 0;
    try expectHas(navNotes(h, &nb, &bad), "up to date");
    const runs = nav3d.sourceHashRuns(doc.world());
    try std.testing.expect(runs >= 1);
    for (0..30) |_| h.frame();
    try std.testing.expectEqual(runs, nav3d.sourceHashRuns(doc.world()));

    var t = h.local(2);
    t.pos = Vec3.v(0, 1, 1.5);
    try doc.setTransform3D(.{ .sid = 2, .t = t, .label = "move" });
    for (0..30) |_| h.frame();
    try std.testing.expectEqual(runs + 1, nav3d.sourceHashRuns(doc.world()));
    try expectHas(navNotes(h, &nb, &bad), "stale");
    try doc.undo();
    doc.select(6);
    for (0..30) |_| h.frame();
    try std.testing.expectEqual(runs + 2, nav3d.sourceHashRuns(doc.world()));
    try expectHas(navNotes(h, &nb, &bad), "up to date");

    try doc.play();
    for (0..30) |_| {
        doc.world().update(1.0 / 60.0);
        h.frame();
    }
    try std.testing.expectEqual(@as(u32, 1), nav3d.sourceHashRuns(doc.world()));
    doc.stop();
}

const attach_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "rig", .components = .{ .Transform3D = .{ .pos = .{ 1, 0, -2 } }, .Mesh3D = .{ .mesh = "rig.glb" }, .Animator3D = .{} } },
    \\        .{ .id = 2, .name = "sword", .components = .{ .Transform3D = .{}, .JointAttachment = .{ .target = 1, .joint = "Bone1", .offset = .{ .pos = .{ 0, 0.1, 0 } } } } },
    \\        .{ .id = 3, .name = "typo", .components = .{ .Transform3D = .{}, .JointAttachment = .{ .target = 1, .joint = "Elbow" } } },
    \\    },
    \\}
    \\
;

fn sceneLines(h: *Harness) []const debug.Line {
    h.game.shapes.frameDone();
    h.frame();
    const f = h.game.shapes.collect();
    return f.of(.{ .dim = .d3, .scene_view = true })[f.of(.{ .dim = .d3, .scene_view = false }).len..];
}

const Listed = struct {
    names: [4][8]u8 = undefined,
    lens: [4]u8 = undefined,
    n: usize = 0,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const name = choice.name;
        const s: *Listed = @ptrCast(@alignCast(ctx));
        if (s.n < 4) {
            @memcpy(s.names[s.n][0..name.len], name);
            s.lens[s.n] = @intCast(name.len);
        }
        s.n += 1;
    }

    fn at(s: *const Listed, i: usize) []const u8 {
        return s.names[i][0..s.lens[i]];
    }
};

test "editor: pick a joint of the target's model, save and reload: the scene keeps the joint's name, the Scene view draws the joint and the Inspector says why a typo fails" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = attach_scene, .disk = true, .asset_root = "src/testdata/models" });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    const w = doc.world();
    var listed: Listed = .{};
    const joint_req = scene.pick.Request.of(doc.reg, w, doc.entity(2).?, "JointAttachment", "joint").?;
    try std.testing.expectEqual(scene.pick.Answer.listed, joint_req.choices(.{ .ctx = &listed, .add = Listed.add }));
    try std.testing.expectEqual(@as(usize, 3), listed.n);
    try std.testing.expectEqualStrings("Bone0", listed.at(0));
    try std.testing.expectEqualStrings("Bone2", listed.at(2));
    for (0..listed.n) |i| try std.testing.expectEqual(@as(?bool, true), joint_req.accepts(listed.at(i)));
    try std.testing.expectEqual(@as(?bool, false), joint_req.accepts("Elbow"));

    var nb: [1024]u8 = undefined;
    var bad: usize = 0;
    doc.select(2);
    for (0..3) |_| h.frame();
    try expectHas((h).notesOf(render3d_comps.JointAttachment, 2, &nb, &bad), "follows joint 1 of rig.glb");
    try std.testing.expectEqual(@as(usize, 0), bad);
    const drawn = sceneLines(h);
    try std.testing.expect(drawn.len > 4);
    const jw = render3d_attach.jointWorld(w, doc.entity(2).?).?;
    var at_joint: usize = 0;
    for (drawn) |ln| {
        try std.testing.expectEqual(@as(u8, 1), ln.scene_only);
        if (Vec3.v(ln.a[0], ln.a[1], ln.a[2]).approx(jw.pos, 1e-5)) at_joint += 1;
    }
    try std.testing.expect(at_joint >= 4);

    try doc.setField(2, "JointAttachment", "joint", @as([]const u8, "Bone2"));
    for (0..3) |_| h.frame();
    try expectHas((h).notesOf(render3d_comps.JointAttachment, 2, &nb, &bad), "follows joint 2 of rig.glb");
    const moved = render3d_attach.jointWorld(w, doc.entity(2).?).?;
    try std.testing.expect(moved.pos.sub(jw.pos).length() > 1e-3);

    try doc.save();
    const file = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(file);
    try expectHas(file, ".joint = \"Bone2\"");
    try expectLacks(file, "joint = 2");

    var again = try Harness.create(.{ .gpa = alloc, .text = file, .disk = true, .asset_root = "src/testdata/models" });
    defer again.deinit();
    try std.testing.expectEqualStrings("Bone2", try again.ed.doc.getString(2, "JointAttachment", "joint"));
    again.ed.doc.select(2);
    for (0..3) |_| again.frame();
    try expectHas((again).notesOf(render3d_comps.JointAttachment, 2, &nb, &bad), "follows joint 2 of rig.glb");

    doc.select(3);
    for (0..3) |_| h.frame();
    const note = (h).notesOf(render3d_comps.JointAttachment, 3, &nb, &bad);
    try expectHas(note, "rig.glb has no joint 'Elbow'");
    try std.testing.expectEqual(@as(usize, 1), bad);
    try std.testing.expectEqual(@as(usize, 0), sceneLines(h).len);
}

test "editor: the selected entity's steering agent shows its radius, range and both velocities in the Scene view only" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    const w = h.ed.doc.world();
    const e = h.ed.doc.entity(h.sid("box a")).?;
    w.add(e, steering.SteerAgent{ .radius = 0.5, .rt = .{ .active = true, .preferred = .{ .x = 2, .y = 0 }, .out = .{ .x = 1, .y = 1 } } });
    const circle = 32;
    const arrow = 5;

    h.ed.doc.select(h.sid("lamp"));
    h.game.shapes.frameDone();
    h.frame();
    var f = h.game.shapes.collect();
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d3, .scene_view = false }).len);
    const others = f.of(.{ .dim = .d3, .scene_view = true }).len;

    h.ed.doc.select(h.sid("box a"));
    h.game.shapes.frameDone();
    h.frame();
    f = h.game.shapes.collect();
    try std.testing.expectEqual(@as(usize, 0), f.of(.{ .dim = .d3, .scene_view = false }).len);
    const shown = f.of(.{ .dim = .d3, .scene_view = true });
    try std.testing.expectEqual(others + 2 * circle + 2 * arrow, shown.len);
    var colors: [8][4]u8 = undefined;
    var distinct: usize = 0;
    for (shown[others..]) |l| {
        try std.testing.expectEqual(@as(u8, 1), l.scene_only);
        var seen = false;
        for (colors[0..distinct]) |k| seen = seen or std.mem.eql(u8, &k, &l.color);
        if (!seen) {
            colors[distinct] = l.color;
            distinct += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 4), distinct);

    h.ed.doc.select(h.sid("lamp"));
    h.game.shapes.frameDone();
    h.frame();
    try std.testing.expectEqual(others, h.game.shapes.collect().of(.{ .dim = .d3, .scene_view = true }).len);
}

const library_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "walker", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "lib_mesh.glb" }, .Animator3D = .{ .libraries = .{ "lib_clips.glb" }, .clip = "Walk-loop" } } },
    \\        .{ .id = 2, .name = "plain", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "lib_mesh.glb" }, .Animator3D = .{} } },
    \\    },
    \\}
    \\
;

const ClipNames = struct {
    all: [8][16]u8 = undefined,
    lens: [8]u8 = undefined,
    n: usize = 0,

    fn add(ctx: *anyopaque, choice: scene.Choice) void {
        const name = choice.name;
        const s: *ClipNames = @ptrCast(@alignCast(ctx));
        if (s.n < 8) {
            @memcpy(s.all[s.n][0..name.len], name);
            s.lens[s.n] = @intCast(name.len);
        }
        s.n += 1;
    }

    fn has(s: *const ClipNames, name: []const u8) bool {
        for (0..@min(s.n, 8)) |i| if (std.mem.eql(u8, s.all[i][0..s.lens[i]], name)) return true;
        return false;
    }
};

test "editor: the Inspector lists the clips an entity can play with its libraries, and the libraries are a list of .glb files that a save keeps" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = library_scene, .disk = true, .asset_root = "src/testdata/models" });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    const w = doc.world();
    h.ed.doc.select(1);
    for (0..3) |_| h.frame();
    const entry = doc.reg.indexOf(render3d_comps.Animator3D).?;
    const en = &doc.reg.entries[entry];

    var with_lib: ClipNames = .{};
    const lib_req = scene.pick.Request.of(doc.reg, w, doc.entity(1).?, "Animator3D", "clip").?;
    _ = lib_req.choices(.{ .ctx = &with_lib, .add = ClipNames.add });
    try std.testing.expectEqual(@as(usize, 3), with_lib.n);
    try std.testing.expect(with_lib.has("Sway") and with_lib.has("Walk-loop") and with_lib.has("Wave"));
    var plain: ClipNames = .{};
    const plain_req = scene.pick.Request.of(doc.reg, w, doc.entity(2).?, "Animator3D", "clip").?;
    _ = plain_req.choices(.{ .ctx = &plain, .add = ClipNames.add });
    try std.testing.expectEqual(@as(usize, 1), plain.n);
    try std.testing.expect(plain.has("Sway"));

    const field = fields_mod.locate(&en.fields, "libraries").?;
    try std.testing.expectEqual(scene.AssetKind.other, field.field.hint.asset.?);
    try std.testing.expectEqualStrings(".glb", field.field.hint.exts[0]);

    try doc.save();
    const file = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(file);
    try expectHas(file, ".libraries = .{ \"lib_clips.glb\" }");
    var again = try Harness.create(.{ .gpa = alloc, .text = file, .disk = true, .asset_root = "src/testdata/models" });
    defer again.deinit();
    again.ed.doc.select(1);
    for (0..3) |_| again.frame();
    var reloaded: ClipNames = .{};
    const again_req = scene.pick.Request.of(again.ed.doc.reg, again.ed.doc.world(), again.ed.doc.entity(1).?, "Animator3D", "clip").?;
    _ = again_req.choices(.{ .ctx = &reloaded, .add = ClipNames.add });
    try std.testing.expectEqual(@as(usize, 3), reloaded.n);
}

const ik_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "hero", .components = .{
    \\            .Transform3D = .{ .pos = .{ 2, 0.5, -1 }, .rot_deg = .{ 0, 90, 0 }, .scale = .{ 1.5, 1.5, 1.5 } },
    \\            .Mesh3D = .{ .mesh = "character.glb" },
    \\            .Animator3D = .{ .clip = "Idle_Loop", .libraries = .{"character_clips.glb"} },
    \\            .IkRig = .{ .hips = "pelvis", .constraints = .{
    \\                .{ .kind = .foot, .root = "thigh_l", .mid = "calf_l", .tip = "foot_l" },
    \\                .{ .kind = .foot, .weight = 0, .root = "thigh_r", .mid = "calf_r", .tip = "foot_r" },
    \\                .{ .kind = .look_at, .joints = .{ "spine_03", "neck_01", "Head" }, .target = 2, .target_pos = .{ 0.5, 0.2, 0 }, .max_angle_deg = 60 },
    \\                .{ .kind = .two_bone, .root = "upperarm_r", .mid = "lowerarm_r", .tip = "hand_r", .target_pos = .{ 2.4, 1.9, -1.6 }, .use_pole = true, .pole = 2, .pole_pos = .{ 0, -0.6, 0.4 } },
    \\            } },
    \\        } },
    \\        .{ .id = 2, .name = "gaze", .components = .{ .Transform3D = .{ .pos = .{ 4, 2.6, -1.5 }, .rot_deg = .{ 0, 0, 45 }, .scale = .{ 2, 2, 2 } } } },
    \\        .{ .id = 3, .name = "other", .components = .{ .Transform3D = .{ .pos = .{ -3, 0, 0 } }, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

fn lineColor(col: @import("../math.zig").Color, k: f32) [4]u8 {
    const v = [4]f32{ col.r * k, col.g * k, col.b * k, k };
    var out: [4]u8 = undefined;
    for (v, &out) |x, *o| o.* = @intFromFloat(@round(x * 255));
    return out;
}

fn ends(ln: debug.Line) [2]Vec3 {
    return .{ Vec3.v(ln.a[0], ln.a[1], ln.a[2]), Vec3.v(ln.b[0], ln.b[1], ln.b[2]) };
}

fn crossedAt(lines: []const debug.Line, p: Vec3, col: [4]u8) usize {
    var n: usize = 0;
    for (lines) |ln| {
        const e = ends(ln);
        if (std.mem.eql(u8, &ln.color, &col) and e[0].add(e[1]).scale(0.5).approx(p, 1e-3)) n += 1;
    }
    return n;
}

fn startsAt(lines: []const debug.Line, p: Vec3, col: [4]u8) ?debug.Line {
    for (lines) |ln| if (std.mem.eql(u8, &ln.color, &col) and ends(ln)[0].approx(p, 1e-3)) return ln;
    return null;
}

test "editor: the selected entity's IkRig shows each target, pole, chain, the look-at cone and the foot rays in the Scene view, dimmed at weight 0, and nothing when another entity is selected" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = ik_scene, .asset_root = "examples/anim3d/assets" });
    defer h.deinit();
    const doc = &h.ed.doc;
    const w = doc.world();
    const hero = doc.entity(1).?;

    try std.testing.expectEqual(@as(usize, 0), sceneLines(h).len);
    doc.select(1);
    for (0..3) |_| h.frame();
    const drawn = sceneLines(h);
    try std.testing.expect(drawn.len > 100);
    for (drawn) |ln| {
        try std.testing.expectEqual(@as(u8, 1), ln.scene_only);
        try std.testing.expectEqual(@as(u8, 0), ln.depth);
    }

    const gaze = tr.computeWorld3D(w, doc.entity(2).?).?;
    const target = (tr.Transform3D{ .pos = Vec3.v(0.5, 0.2, 0) }).under(gaze).pos;
    try std.testing.expect(target.sub(Vec3.v(4, 2.6, -1.5)).length() > 0.5);
    try std.testing.expectEqual(@as(usize, 3), crossedAt(drawn, target, lineColor(ik_overlay.col_target, 1)));
    try std.testing.expectEqual(@as(usize, 3), crossedAt(drawn, Vec3.v(2.4, 1.9, -1.6), lineColor(ik_overlay.col_target, 1)));
    const pole = (tr.Transform3D{ .pos = Vec3.v(0, -0.6, 0.4) }).under(gaze).pos;
    try std.testing.expectEqual(@as(usize, 3), crossedAt(drawn, pole, lineColor(ik_overlay.col_pole, 1)));

    const foot_l = render3d_attach.jointWorldLogic(w, hero, "foot_l").?.pos;
    const foot_r = render3d_attach.jointWorldLogic(w, hero, "foot_r").?.pos;
    try std.testing.expect(foot_l.sub(Vec3.v(2, 0.5, -1)).length() < 1.0);
    const ray = startsAt(drawn, foot_l.add(Vec3.v(0, 0.4, 0)), lineColor(ik_overlay.col_ray, 1)) orelse return error.TestExpectedEqual;
    try std.testing.expect(ends(ray)[1].approx(foot_l.sub(Vec3.v(0, 0.8, 0)), 1e-3));
    try std.testing.expectEqual(@as(usize, 3), crossedAt(drawn, foot_l, lineColor(ik_overlay.col_chain, 1)));
    try std.testing.expect(startsAt(drawn, foot_r.add(Vec3.v(0, 0.4, 0)), lineColor(ik_overlay.col_ray, ik_overlay.weight0_tint)) != null);
    try std.testing.expect(startsAt(drawn, foot_r.add(Vec3.v(0, 0.4, 0)), lineColor(ik_overlay.col_ray, 1)) == null);
    try std.testing.expectEqual(@as(usize, 3), crossedAt(drawn, foot_r, lineColor(ik_overlay.col_chain, ik_overlay.weight0_tint)));

    const head = render3d_attach.jointWorldLogic(w, hero, "Head").?;
    const aim = head.rot.rotate(.{ .z = 1 });
    var cone_lines: usize = 0;
    var sides: usize = 0;
    var apex: ?Vec3 = null;
    for (drawn) |ln| {
        if (!std.mem.eql(u8, &ln.color, &lineColor(ik_overlay.col_limit, 1))) continue;
        cone_lines += 1;
        const e = ends(ln);
        const side = e[1].sub(e[0]);
        if (@abs(side.length() - ik_overlay.cone_length) > 1e-3) continue;
        if (apex) |a| try std.testing.expect(a.approx(e[0], 1e-4));
        apex = e[0];
        sides += 1;
        try expectNear(std.math.degreesToRadians(60.0), std.math.acos(side.normalized().dot(aim)), 0.01);
    }
    try std.testing.expectEqual(@as(usize, 4), sides);
    try std.testing.expect(cone_lines > 4 + 16);
    try std.testing.expect(apex.?.sub(head.pos).length() < 0.4);

    doc.select(3);
    for (0..3) |_| h.frame();
    try std.testing.expectEqual(@as(usize, 0), sceneLines(h).len);
    doc.select(null);
    for (0..3) |_| h.frame();
    try std.testing.expectEqual(@as(usize, 0), sceneLines(h).len);
}

fn markCentre(h: *Harness, key: []const u8) !ImVec2 {
    h.frame();
    const q = h.ed.inspector.marks.rect(key) orelse {
        log.err("the Inspector drew no widget called '{s}'\n", .{key});
        return error.TestUnexpectedResult;
    };
    return .{ .x = q[0] + @min(q[2] * 0.5, 12), .y = q[1] + q[3] * 0.5 };
}

fn scrollInspectorTo(h: *Harness, comp: [:0]const u8) void {
    @memcpy(h.ed.inspector.scroll_to[0..comp.len], comp);
    h.ed.inspector.scroll_to[comp.len] = 0;
    h.settle();
}

test "editor: the joints of an IkRig and of each constraint in its list are picked from the model's joints, a clip the model lacks is noted, and model files are picked by extension" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = ik_scene, .asset_root = "examples/anim3d/assets" });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    const w = doc.world();
    const hero = doc.entity(1).?;
    const md = &h.loaded.models.get(w.get(render3d_comps.Mesh3D, hero).?.rt.asset).model;
    const joints = md.skin.?.joints;

    const hips = scene.pick.Request.of(doc.reg, w, hero, "IkRig", "hips").?;
    var counter: Listed = .{};
    try std.testing.expectEqual(scene.pick.Answer.listed, hips.choices(.{ .ctx = &counter, .add = Listed.add }));
    try std.testing.expectEqual(joints.len, counter.n);
    for (joints) |nd| try std.testing.expectEqual(@as(?bool, true), hips.accepts(md.nodes[nd].name));
    try std.testing.expectEqual(@as(?bool, false), hips.accepts("tail"));
    try std.testing.expect(md.jointIndex("tail") == null);

    doc.select(1);
    h.settle();
    scrollInspectorTo(h, "IkRig");
    h.click(try markCentre(h, "list:IkRig.constraints"));
    try std.testing.expect(h.ed.inspector.marks.rect("pick:IkRig.constraints[0].root") != null);
    try std.testing.expect(h.ed.inspector.marks.rect("pick:IkRig.constraints[2].joints[1]") != null);
    try std.testing.expect(h.ed.inspector.marks.rect("entity:IkRig.constraints[2].target") != null);
    try std.testing.expect(h.ed.inspector.marks.rect("pick:IkRig.constraints[2].root") == null);
    h.click(try markCentre(h, "pick:IkRig.constraints[0].root"));
    c.ImGuiIO_AddInputCharactersUTF8(ig.io(), "calf_");
    h.settle();
    try std.testing.expect(h.ed.inspector.marks.rect("opt:calf_l") != null and h.ed.inspector.marks.rect("opt:calf_r") != null);
    try std.testing.expect(h.ed.inspector.marks.rect("opt:thigh_l") == null);
    h.click(try markCentre(h, "opt:calf_r"));
    const rig = doc.world().get(render3d_comps.IkRig, doc.entity(1).?).?;
    try std.testing.expectEqualStrings("calf_r", rig.constraints.slice()[0].root);
    try std.testing.expectEqualStrings("calf_l", rig.constraints.slice()[0].mid);
    try doc.undo();
    try std.testing.expectEqualStrings("thigh_l", doc.world().get(render3d_comps.IkRig, doc.entity(1).?).?.constraints.slice()[0].root);

    const world_now = doc.world();
    const hero_now = doc.entity(1).?;
    const clip = scene.pick.Request.of(doc.reg, world_now, hero_now, "Animator3D", "clip").?;
    try std.testing.expectEqual(@as(?bool, true), clip.accepts("Idle_Loop"));
    try std.testing.expectEqual(@as(?bool, false), clip.accepts("Moonwalk"));
    try doc.setField(1, "Animator3D", "clip", @as([]const u8, "Moonwalk"));
    h.settle();
    {
        const entry = doc.reg.indexOf(render3d_comps.Animator3D).?;
        const e = doc.entity(1).?;
        var notes: scene.Notes = .{};
        fields_mod.pickNotes(.{ .reg = doc.reg, .w = doc.world(), .e = e, .en = &doc.reg.entries[entry], .bytes = doc.world().componentBytes(e, doc.reg.ids[entry]).?, .out = &notes });
        try std.testing.expectEqual(@as(usize, 1), notes.len);
        try std.testing.expectEqualStrings("clip: no clip 'Moonwalk'", notes.all()[0].message());
    }

    const parent = scene.pick.Request.of(doc.reg, doc.world(), doc.entity(1).?, "Mesh3D", "visibility_parent").?;
    try std.testing.expect(parent.entityAccepted(doc.entity(3).?));
    try std.testing.expect(!parent.entityAccepted(doc.entity(2).?));
    try doc.setField(1, "Mesh3D", "visibility_parent", doc.entity(2).?);
    {
        const entry = doc.reg.indexOf(render3d_comps.Mesh3D).?;
        const e = doc.entity(1).?;
        var notes: scene.Notes = .{};
        fields_mod.pickNotes(.{ .reg = doc.reg, .w = doc.world(), .e = e, .en = &doc.reg.entries[entry], .bytes = doc.world().componentBytes(e, doc.reg.ids[entry]).?, .out = &notes });
        try std.testing.expectEqualStrings("visibility_parent: gaze has no Mesh3D", notes.all()[0].message());
    }

    const mesh_fields = &doc.reg.entries[doc.reg.indexOf(render3d_comps.Mesh3D).?].fields;
    const mesh_hint = &fields_mod.locate(mesh_fields, "mesh").?.field.hint;
    try std.testing.expect(mesh_hint.extFits("a.glb") and mesh_hint.extFits("a.gltf") and !mesh_hint.extFits("a.png"));
    try std.testing.expectEqualStrings(".material", fields_mod.locate(mesh_fields, "material").?.field.hint.exts[0]);
    try std.testing.expectEqualStrings(render3d_comps.mesh_bits, fields_mod.locate(mesh_fields, "layers").?.field.hint.bits.?);
    const collider_reg = scene.Registry.init(.{render3d_collider.ModelCollider(Layer)});
    const source_hint = &fields_mod.locate(&collider_reg.entries[0].fields, "source").?.field.hint;
    try std.testing.expectEqual(scene.AssetKind.model, source_hint.asset.?);
    var eb: [64]u8 = undefined;
    try std.testing.expectEqualStrings("not a .glb or .gltf file", FieldRows.extNote(source_hint, &eb));
}

test "editor: a rotation typed in the Inspector keeps its numbers, also at pitch 90, and a gizmo turn there reads as yaw 0 with the roll carrying it" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    const a = h.sid("box a");
    const rad = std.math.degreesToRadians;
    try h.ed.doc.setField(a, "Transform3D", "rot_deg", Vec3.v(90, 30, 40));
    try expectVec(Vec3.v(90, 30, 40), try h.ed.doc.getField(Vec3, a, "Transform3D", "rot_deg"), 0);
    try std.testing.expect(h.local(a).rot.approx(m3.Quat.fromEuler(rad(@as(f32, 90)), rad(@as(f32, 30)), rad(@as(f32, 40))), 1e-6));
    {
        const text = try h.ed.doc.sceneBytes();
        defer alloc.free(text);
        try std.testing.expect(std.mem.find(u8, text, ".rot_deg = .{ 90, 30, 40 }") != null);
        try std.testing.expect(std.mem.find(u8, text, ".rot = ") == null);
    }

    try h.ed.doc.setField(a, "Transform3D", "rot_deg", Vec3.v(450, -270, 720));
    {
        const text = try h.ed.doc.sceneBytes();
        defer alloc.free(text);
        try std.testing.expect(std.mem.find(u8, text, ".rot_deg = .{ 450, -270, 720 }") != null);
    }

    var t = h.local(a);
    t.rot = m3.Quat.fromEuler(rad(@as(f32, 90)), rad(@as(f32, 30)), 0);
    try h.ed.doc.setTransform3D(.{ .sid = a, .t = t, .label = "Rotate" });
    const shown = try h.ed.doc.getField(Vec3, a, "Transform3D", "rot_deg");
    try expectVec(Vec3.v(90, 0, -30), shown, 0.01);
    try std.testing.expect(m3.Quat.fromEuler(rad(shown.x), rad(shown.y), rad(shown.z)).approx(t.rot, 1e-4) or
        m3.Quat.fromEuler(rad(shown.x), rad(shown.y), rad(shown.z)).approx(.{ .x = -t.rot.x, .y = -t.rot.y, .z = -t.rot.z, .w = -t.rot.w }, 1e-4));
    try h.ed.doc.undo();
    try expectVec(Vec3.v(450, -270, 720), try h.ed.doc.getField(Vec3, a, "Transform3D", "rot_deg"), 0);
}

const line_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "rope", .components = .{
    \\            .Transform3D = .{},
    \\            .Line3D = .{ .points = .{ .{ 0, 1, 0 }, .{ 1, 0.5, 0 }, .{ 2, 1, 0 } } },
    \\        } },
    \\    },
    \\}
    \\
;

test "editor: the points of a Line3D are a list in the Inspector that grows and shrinks, one undo step each" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = line_scene });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Line3D");
    h.click(try markCentre(h, "list:Line3D.points"));
    h.click(try markCentre(h, "add:Line3D.points"));
    const grown = doc.world().get(render3d_comps.Line3D, doc.entity(1).?).?.points;
    try std.testing.expectEqual(@as(usize, 4), grown.len);
    try std.testing.expect(grown[3].eql(Vec3.v(2, 1, 0)));
    h.click(try markCentre(h, "remove:Line3D.points"));
    h.click(try markCentre(h, "remove:Line3D.points"));
    try std.testing.expectEqual(@as(usize, 2), doc.world().get(render3d_comps.Line3D, doc.entity(1).?).?.points.len);
    try doc.undo();
    try std.testing.expectEqual(@as(usize, 3), doc.world().get(render3d_comps.Line3D, doc.entity(1).?).?.points.len);
    const saved = try doc.sceneBytes();
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "Mesh3D") == null);
    try std.testing.expect(std.mem.find(u8, saved, ".points = .{ .{ 0, 1, 0 }, .{ 1, 0.5, 0 }, .{ 2, 1, 0 } }") != null);
}

const look_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "reed", .components = .{ .Transform3D = .{}, .Mesh3D = .{ .mesh = "builtin:cube" } } },
    \\    },
    \\}
    \\
;

test "editor: the Inspector shows a Mesh3D's tint and edits its params, one undo step, and Save writes them" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = look_scene });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    _ = try markCentre(h, "label:Mesh3D.tint");
    h.click(try markCentre(h, "list:Mesh3D.params"));
    const key = "num:Mesh3D.params[1]";
    const at = try markCentre(h, key);
    h.mouseTo(at);
    h.button(.{ .b = 0, .down = true });
    h.dragTo(at, .{ .x = at.x + 60, .y = at.y }, 6);
    h.button(.{ .b = 0, .down = false });
    h.settle();
    const p = doc.world().get(render3d_comps.Mesh3D, doc.entity(1).?).?.params;
    try std.testing.expect(p[0] == 0 and p[1] > 0 and p[2] == 0 and p[3] == 0);
    const saved = try doc.sceneBytes();
    defer alloc.free(saved);
    var pb: [64]u8 = undefined;
    const want = try std.mem.print(&pb, ".params = .{{ 0, {d}, 0, 0 }}", .{p[1]});
    std.testing.expect(std.mem.find(u8, saved, want) != null) catch |err| {
        log.err("no '{s}' in:\n{s}\n", .{ want, saved });
        return err;
    };
    try doc.undo();
    try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, doc.world().get(render3d_comps.Mesh3D, doc.entity(1).?).?.params);
}

const sled_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "sled", .components = .{ .Transform3D = .{ .pos = .{ 0, 0.5, 0 } }, .Body3D = .{}, .Collider3D = .{ .shape = .{ .box = .{ 0.5, 0.5, 0.5 } }, .layer = .world } } },
    \\    },
    \\}
    \\
;

test "editor: the Inspector edits the axis locks of a Body3D as a tick box per axis, each click one undo step, and Save writes them" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = sled_scene });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Body3D");
    h.click(try markCentre(h, "value:Body3D.lock_rotation.x"));
    h.settle();
    h.click(try markCentre(h, "value:Body3D.lock_rotation.z"));
    h.settle();
    h.click(try markCentre(h, "value:Body3D.lock_translation.y"));
    h.settle();
    const b = doc.world().get(p3.Body3D, doc.entity(1).?).?;
    try std.testing.expectEqual(p3.AxisLocks{ .x = true, .z = true }, b.lock_rotation);
    try std.testing.expectEqual(p3.AxisLocks{ .y = true }, b.lock_translation);
    const saved = try doc.sceneBytes();
    defer alloc.free(saved);
    for ([_][]const u8{ ".lock_rotation = .{ .x = true, .z = true }", ".lock_translation = .{ .y = true }" }) |want| {
        std.testing.expect(std.mem.find(u8, saved, want) != null) catch |err| {
            log.err("no '{s}' in:\n{s}\n", .{ want, saved });
            return err;
        };
    }
    try doc.undo();
    try std.testing.expectEqual(p3.AxisLocks{}, doc.world().get(p3.Body3D, doc.entity(1).?).?.lock_translation);
    try std.testing.expectEqual(p3.AxisLocks{ .x = true, .z = true }, doc.world().get(p3.Body3D, doc.entity(1).?).?.lock_rotation);
    try doc.undo();
    try std.testing.expectEqual(p3.AxisLocks{ .x = true }, doc.world().get(p3.Body3D, doc.entity(1).?).?.lock_rotation);
    try doc.undo();
    try std.testing.expectEqual(p3.AxisLocks{}, doc.world().get(p3.Body3D, doc.entity(1).?).?.lock_rotation);
    try std.testing.expect(!doc.canUndo());
}

const Flag = struct {};
const Ticks = struct { n: u32 = 0 };

fn flagSystem(w: *ecs.World) void {
    var boxes: usize = 0;
    var scene_meshes = w.query(.{ scene.SceneId, render3d_comps.Mesh3D }).chunks();
    while (scene_meshes.next()) |ch| boxes += ch.entities().len;
    var flags: usize = 0;
    var old = w.query(.{Flag}).chunks();
    while (old.next()) |ch| flags += ch.entities().len;
    if (flags == boxes) return;
    var cmd = w.commands();
    old = w.query(.{Flag}).chunks();
    while (old.next()) |ch| {
        for (ch.entities()) |e| cmd.destroy(e);
    }
    var placed = w.query(.{ scene.SceneId, render3d_comps.Mesh3D, tr.Transform3D }).chunks();
    while (placed.next()) |ch| {
        for (ch.slice(tr.Transform3D)) |x| _ = cmd.spawn(.{ Flag{}, scene.Name{ .str = "flag" }, tr.Transform3D{ .pos = x.pos.add(Vec3.v(0, 3, 0)) }, render3d_comps.Mesh3D{ .mesh = "builtin:cube" } });
    }
}

fn tickSystem(w: *ecs.World) void {
    w.resource(Ticks).?.n += 1;
}

fn installFlags(w: *ecs.World) void {
    w.insertResource(Ticks{});
    w.addSystemWith(.update, .{ .name = "flags", .edit = true }, flagSystem);
    w.addSystem(.update, tickSystem);
}

fn flagCount(h: *Harness) usize {
    var n: usize = 0;
    var it = h.ed.doc.world().query(.{Flag}).chunks();
    while (it.next()) |ch| n += ch.entities().len;
    return n;
}

fn sceneMeshCount(h: *Harness) usize {
    var n: usize = 0;
    var it = h.ed.doc.world().query(.{ scene.SceneId, render3d_comps.Mesh3D }).chunks();
    while (it.next()) |ch| n += ch.entities().len;
    return n;
}

test "editor: what an edit system generates shows under the scene in edit mode, cannot be edited, follows a delete, an undo, Play and Stop, and is not saved" {
    var h = try Harness.createDiskWith(.{ .text = scene_text, .install = installFlags });
    defer h.deinit();
    h.hierarchy = true;
    h.inspector = true;
    const doc = &h.ed.doc;
    h.settle();
    const boxes = sceneMeshCount(h);
    try std.testing.expect(boxes > 1);
    try std.testing.expectEqual(boxes, flagCount(h));
    try std.testing.expectEqual(boxes, h.ed.hierarchy.runtime_total);
    const ticks_in_edit = doc.world().resource(Ticks).?.n;
    h.settle();
    try std.testing.expectEqual(ticks_in_edit, doc.world().resource(Ticks).?.n);
    try std.testing.expect(doc.world().resource(ecs.EditMode).?.on);
    try std.testing.expect(!doc.dirty);

    var flags = doc.world().query(.{Flag}).chunks();
    const flag = flags.next().?.entities()[0];
    doc.selectRuntime(flag);
    h.settle();
    try std.testing.expect(doc.runtimeSelected().?.eql(flag));
    try std.testing.expectEqual(@as(usize, 0), doc.selection.items.len);
    try std.testing.expect(doc.primary() == null);

    try doc.deleteEntities(&.{h.sid("box b")});
    h.settle();
    try std.testing.expectEqual(boxes - 1, flagCount(h));
    try std.testing.expect(doc.runtimeSelected() == null);
    try doc.undo();
    h.settle();
    try std.testing.expectEqual(boxes, flagCount(h));

    try doc.save();
    const saved = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "flag") == null);
    try std.testing.expect(std.mem.find(u8, saved, "box b") != null);

    try doc.play();
    const ticks_at_play = doc.world().resource(Ticks).?.n;
    doc.world().update(1.0 / 60.0);
    h.settle();
    try std.testing.expect(!doc.world().resource(ecs.EditMode).?.on);
    try std.testing.expectEqual(ticks_at_play + 1, doc.world().resource(Ticks).?.n);
    try std.testing.expectEqual(boxes, flagCount(h));
    doc.stop();
    h.settle();
    try std.testing.expectEqual(boxes, flagCount(h));
    try std.testing.expect(doc.world().resource(ecs.EditMode).?.on);
    for (0..h.ed.console.len()) |i| try std.testing.expect(h.ed.console.at(i).level != .err);
}

const Nudge = struct { after: u32, frames: u32 = 0 };

fn nudgeSystem(w: *ecs.World) void {
    if (!w.resource(ecs.EditMode).?.on) return;
    const nudge = w.resource(Nudge).?;
    nudge.frames += 1;
    if (nudge.frames <= nudge.after) return;
    var it = w.query(.{ scene.Name, *tr.Transform3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(tr.Transform3D)) |n, *x| if (std.mem.eql(u8, n.str, "box a")) {
            x.pos.x = 41;
        };
    }
}

fn installNudge(w: *ecs.World) void {
    w.insertResource(Nudge{ .after = 0 });
    w.addSystemWith(.update, .{ .name = "nudge", .edit = true }, nudgeSystem);
}

fn installLateNudge(w: *ecs.World) void {
    w.insertResource(Nudge{ .after = 4 });
    w.addSystemWith(.update, .{ .name = "nudge", .edit = true }, nudgeSystem);
}

fn editWriteReports(h: *const Harness) usize {
    var n: usize = 0;
    for (0..h.ed.console.len()) |i| {
        const line = h.ed.console.at(i);
        if (line.level == .err and std.mem.startsWith(u8, line.slice(), "an edit system changed Transform3D.pos of scene entity #")) n += 1;
    }
    return n;
}

test "editor: an edit system that changes a saved value of a scene entity is reported once, the scene keeps its value, and the tab is not marked unsaved" {
    var h = try Harness.createDiskWith(.{ .text = scene_text, .install = installNudge });
    defer h.deinit();
    const x = h.local(h.sid("box a")).pos.x;
    try std.testing.expect(x != 41);
    for (0..40) |_| h.frame();
    try std.testing.expectEqual(@as(usize, 1), editWriteReports(h));
    try std.testing.expectEqual(x, h.local(h.sid("box a")).pos.x);
    try std.testing.expect(!h.ed.doc.dirty);
}

test "editor: an edit system that changes a saved value on a later frame of the same revision is reported, and Save writes the scene's value" {
    var h = try Harness.createDiskWith(.{ .text = scene_text, .install = installLateNudge });
    defer h.deinit();
    const doc = &h.ed.doc;
    const x = h.local(h.sid("box a")).pos.x;
    const revision = doc.revision;
    h.frame();
    try std.testing.expectEqual(@as(usize, 0), editWriteReports(h));
    for (0..8) |_| h.frame();
    try std.testing.expectEqual(revision, doc.revision);
    try std.testing.expectEqual(@as(usize, 1), editWriteReports(h));
    try std.testing.expectEqual(x, h.local(h.sid("box a")).pos.x);

    try doc.save();
    const saved = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, "41") == null);
    try std.testing.expectEqual(@as(usize, 1), editWriteReports(h));

    try doc.play();
    doc.stop();
    for (0..12) |_| h.frame();
    try std.testing.expectEqual(@as(usize, 2), editWriteReports(h));
    try std.testing.expectEqual(x, h.local(h.sid("box a")).pos.x);
}

const Tamper = enum { add, remove, destroy };
const Tampering = struct { how: Tamper };

fn tamperSystem(w: *ecs.World) void {
    if (!w.resource(ecs.EditMode).?.on) return;
    var found: ?ecs.Entity = null;
    var it = w.query(.{ scene.Name, scene.SceneId }).chunks();
    while (it.next()) |ch| {
        for (ch.entities(), ch.slice(scene.Name)) |e, n| if (std.mem.eql(u8, n.str, "box a")) {
            found = e;
        };
    }
    const box = found orelse return;
    switch (w.resource(Tampering).?.how) {
        .add => w.add(box, camera3d.Camera3D{}),
        .remove => w.remove(box, render3d_comps.Mesh3D),
        .destroy => w.destroy(box),
    }
}

fn installAdd(w: *ecs.World) void {
    w.insertResource(Tampering{ .how = .add });
    w.addSystemWith(.update, .{ .name = "tamper", .edit = true }, tamperSystem);
}

fn installRemove(w: *ecs.World) void {
    w.insertResource(Tampering{ .how = .remove });
    w.addSystemWith(.update, .{ .name = "tamper", .edit = true }, tamperSystem);
}

fn installDestroy(w: *ecs.World) void {
    w.insertResource(Tampering{ .how = .destroy });
    w.addSystemWith(.update, .{ .name = "tamper", .edit = true }, tamperSystem);
}

fn errorsStarting(h: *const Harness, text: []const u8) usize {
    var n: usize = 0;
    for (0..h.ed.console.len()) |i| {
        const line = h.ed.console.at(i);
        if (line.level == .err and std.mem.startsWith(u8, line.slice(), text)) n += 1;
    }
    return n;
}

test "editor: an edit system cannot add a component to a scene entity, remove one or destroy the entity: each is dropped and reported once, and Save writes the scene as it was" {
    var plain = try Harness.createDisk(scene_text);
    defer plain.deinit();
    const own = try plain.ed.doc.sceneBytes();
    defer alloc.free(own);
    const Case = struct { install: *const fn (w: *ecs.World) void, report: []const u8 };
    for ([_]Case{
        .{ .install = installAdd, .report = "an edit system added or removed Camera3D on scene entity #1." },
        .{ .install = installRemove, .report = "an edit system added or removed Mesh3D on scene entity #1." },
        .{ .install = installDestroy, .report = "an edit system destroyed scene entity #1." },
    }) |case| {
        var h = try Harness.createDiskWith(.{ .text = scene_text, .install = case.install });
        defer h.deinit();
        const doc = &h.ed.doc;
        for (0..10) |_| h.frame();
        try std.testing.expectEqual(@as(usize, 1), errorsStarting(h, case.report));
        const box = doc.entity(h.sid("box a")).?;
        try std.testing.expect(doc.world().has(render3d_comps.Mesh3D, box));
        try std.testing.expect(!doc.world().has(camera3d.Camera3D, box));
        try std.testing.expect(!doc.dirty);
        try doc.save();
        const saved = try h.scratch.read("scenes/t3.scene");
        defer fileio.alloc.free(saved);
        try std.testing.expectEqualStrings(own, saved);
    }
}

const Renamer = struct { mine: ?[]u8 = null };

fn renameSystem(w: *ecs.World) void {
    const held = w.resource(Renamer).?;
    const to: []const u8 = if (w.resource(ecs.EditMode).?.on) "builtin:ground" else "builtin:cube";
    var it = w.query(.{ scene.Name, *render3d_comps.Mesh3D }).chunks();
    while (it.next()) |ch| {
        for (ch.slice(scene.Name), ch.slice(render3d_comps.Mesh3D)) |n, *mesh| {
            if (!std.mem.eql(u8, n.str, "box a")) continue;
            if (held.mine) |old| alloc.free(old);
            held.mine = alloc.dupe(u8, to) catch @panic("oom");
            mesh.mesh = held.mine.?;
        }
    }
}

fn installRename(w: *ecs.World) void {
    w.insertResource(Renamer{});
    w.addSystemWith(.update, .{ .name = "rename", .edit = true }, renameSystem);
}

test "editor: a string an edit system replaces with its own allocation, freeing the one before, gets the document's text back from the document's copy" {
    var h = try Harness.createDiskWith(.{ .text = scene_text, .install = installRename });
    defer h.deinit();
    const doc = &h.ed.doc;
    defer if (doc.world().resource(Renamer).?.mine) |mine| alloc.free(mine);
    for (0..10) |_| h.frame();
    const box = doc.entity(h.sid("box a")).?;
    try std.testing.expectEqualStrings("builtin:cube", doc.world().get(render3d_comps.Mesh3D, box).?.mesh);
    try std.testing.expectEqual(@as(usize, 1), errorsStarting(h, "an edit system changed Mesh3D.mesh of scene entity #1."));
    var plain = try Harness.createDisk(scene_text);
    defer plain.deinit();
    const own = try plain.ed.doc.sceneBytes();
    defer alloc.free(own);
    try doc.save();
    const saved = try h.scratch.read("scenes/t3.scene");
    defer fileio.alloc.free(saved);
    try std.testing.expectEqualStrings(own, saved);
}

const terrain_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "island", .components = .{
    \\            .Transform3D = .{},
    \\            .Terrain3D = .{ .resolution = 17, .size = .{ 32, 32 }, .layers = .{ .{ .albedo = "terrain/grass.png", .tile = 3 } } },
    \\        } },
    \\    },
    \\}
    \\
;

const far_terrain_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "island", .components = .{
    \\            .Transform3D = .{ .pos = .{ 300, 20, -200 } },
    \\            .Terrain3D = .{ .resolution = 17, .size = .{ 1024, 512 } },
    \\        } },
    \\        .{ .id = 2, .name = "marker", .components = .{ .Transform3D = .{ .pos = .{ -40, 0, 10 } } } },
    \\    },
    \\}
    \\
;

fn expectInView(h: *Harness, points: []const Vec3) !void {
    const scene_view = h.ed.viewport.scene;
    const cam = h.ed.view3d.cam;
    const clip = cam.view3d();
    for (points) |p| {
        const depth = p.sub(cam.eye).dot(cam.forward());
        if (depth < clip.near or depth > clip.far) {
            log.err("{any} is {d} m in front of the Scene view camera, which draws from {d} m to {d} m\n", .{ p, depth, clip.near, clip.far });
            return error.TestUnexpectedResult;
        }
        const at = h.ed.view3d.screenPos(p) orelse {
            log.err("{any} is behind the Scene view camera\n", .{p});
            return error.TestUnexpectedResult;
        };
        if (at.x < scene_view.pos.x or at.y < scene_view.pos.y or at.x > scene_view.pos.x + scene_view.size.x or at.y > scene_view.pos.y + scene_view.size.y) {
            log.err("{any} is at ({d}, {d}), outside the Scene view at ({d}, {d}) of {d} x {d}\n", .{ p, at.x, at.y, scene_view.pos.x, scene_view.pos.y, scene_view.size.x, scene_view.size.y });
            return error.TestUnexpectedResult;
        }
    }
}

test "editor: Frame selection shows the whole of a Terrain3D, alone and in a selection of several entities" {
    var h = try Harness.create(.{ .gpa = alloc, .text = far_terrain_scene });
    defer h.deinit();
    h.placeCamera();
    const corners = [_]Vec3{ Vec3.v(-212, 20, -456), Vec3.v(812, 20, -456), Vec3.v(-212, 20, 56), Vec3.v(812, 20, 56), Vec3.v(300, 20, -200) };
    h.ed.doc.select(1);
    h.ed.viewport.frameSelected(h.ed);
    for (0..30) |_| h.frame();
    try std.testing.expect(!h.ed.view3d.cam_move.active());
    try expectInView(h, &corners);

    h.placeCamera();
    try h.ed.doc.selectMany(.{ .ids = &.{ 2, 1 } });
    h.ed.viewport.frameSelected(h.ed);
    for (0..30) |_| h.frame();
    try expectInView(h, &corners);
    try expectInView(h, &.{Vec3.v(-40, 0, 10)});
}

test "editor: flying into a large Terrain3D keeps its far edge inside the Scene view camera's far plane" {
    var h = try Harness.create(.{ .gpa = alloc, .text = far_terrain_scene });
    defer h.deinit();
    const far_corner = Vec3.v(812, 20, -456);
    const eye = Vec3.v(-200, 40, 50);
    const to = far_corner.sub(eye);
    h.ed.view3d.cam = .{ .eye = eye, .yaw = std.math.atan2(-to.x, -to.z), .pitch = -0.03, .dist = 5 };
    h.settle();
    const over = ImVec2{ .x = h.ed.viewport.scene.pos.x + 400, .y = h.ed.viewport.scene.pos.y + 200 };
    h.mouseTo(over);
    h.button(.{ .b = 1, .down = true });
    h.key(.{ .k = c.ImGuiKey_W, .down = true });
    for (0..30) |_| h.frame();
    h.key(.{ .k = c.ImGuiKey_W, .down = false });
    h.button(.{ .b = 1, .down = false });
    try std.testing.expect(h.ed.view3d.cam.eye.sub(eye).dot(to) > 0);
    try expectInView(h, &.{far_corner});
}

const boxes_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "mist", .components = .{ .Transform3D = .{ .pos = .{ 500, 0, 0 } }, .FogVolume = .{ .size = .{ 200, 40, 100 } } } },
    \\        .{ .id = 2, .name = "stain", .components = .{ .Transform3D = .{ .pos = .{ -500, 0, 0 } }, .Decal = .{ .size = .{ 60, 10, 60 } } } },
    \\        .{ .id = 3, .name = "rain", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, 0, 600 } },
    \\            .GpuParticles3D = .{ .lifetime = 2, .process = .{ .emission_shape = .box, .emission_extents = .{ 80, 5, 80 } } },
    \\        } },
    \\    },
    \\}
    \\
;

test "editor: Frame selection shows the whole box of a fog volume, a decal and the reach of a particle emitter" {
    var h = try Harness.create(.{ .gpa = alloc, .text = boxes_scene });
    defer h.deinit();
    const Case = struct { sid: u32, corners: [4]Vec3 };
    for ([_]Case{
        .{ .sid = 1, .corners = .{ Vec3.v(400, -20, -50), Vec3.v(600, 20, 50), Vec3.v(400, 20, 50), Vec3.v(600, -20, -50) } },
        .{ .sid = 2, .corners = .{ Vec3.v(-530, -5, -30), Vec3.v(-470, 5, 30), Vec3.v(-530, 5, 30), Vec3.v(-470, -5, -30) } },
        .{ .sid = 3, .corners = .{ Vec3.v(-80, -24, 520), Vec3.v(80, 5, 680), Vec3.v(-80, 5, 680), Vec3.v(80, -24, 520) } },
    }) |case| {
        h.placeCamera();
        h.ed.doc.select(case.sid);
        h.ed.viewport.frameSelected(h.ed);
        for (0..30) |_| h.frame();
        try expectInView(h, &case.corners);
    }
}

test "editor: the layers of a Terrain3D are a list in the Inspector that grows, and Save writes the new layer" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = terrain_scene });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Terrain3D");
    h.click(try markCentre(h, "list:Terrain3D.layers"));
    h.click(try markCentre(h, "add:Terrain3D.layers"));
    const grown = doc.world().get(render3d_comps.Terrain3D, doc.entity(1).?).?.layers;
    try std.testing.expectEqual(@as(usize, 2), grown.len);
    try std.testing.expectEqualStrings("terrain/grass.png", grown[0].albedo);
    const saved = try doc.sceneBytes();
    defer alloc.free(saved);
    try std.testing.expect(std.mem.find(u8, saved, ".albedo = \"terrain/grass.png\"") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, saved, ".roughness = 0.9"));
    try doc.undo();
    try std.testing.expectEqual(@as(usize, 1), doc.world().get(render3d_comps.Terrain3D, doc.entity(1).?).?.layers.len);
}

test "editor: the collision_layer of a Terrain3D is picked from None and the layers of the game's Collider3D, Save writes the pick, undo takes it back, and a layer the game lacks is noted" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = terrain_scene });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Terrain3D");
    const layer = struct {
        fn of(d: *doc_mod.Doc) []const u8 {
            return d.world().get(render3d_comps.Terrain3D, d.entity(1).?).?.collision_layer;
        }
    };
    const note = struct {
        fn of(d: *doc_mod.Doc, buf: []u8) []const u8 {
            const entry = d.reg.indexOf(render3d_comps.Terrain3D).?;
            const e = d.entity(1).?;
            var notes: scene.Notes = .{};
            fields_mod.pickNotes(.{ .reg = d.reg, .w = d.world(), .e = e, .en = &d.reg.entries[entry], .bytes = d.world().componentBytes(e, d.reg.ids[entry]).?, .out = &notes });
            return if (notes.len == 0) "" else std.mem.print(buf, "{s}", .{notes.all()[0].message()}) catch "";
        }
    };
    var nb: [200]u8 = undefined;

    h.click(try markCentre(h, "pick:Terrain3D.collision_layer"));
    h.settle();
    const marks = &h.ed.inspector.marks;
    try std.testing.expect(marks.rect("opt:") != null and marks.rect("opt:world") != null and marks.rect("opt:trigger") != null);
    try std.testing.expect(marks.rect("opt:").?[1] < marks.rect("opt:world").?[1]);
    h.click(try markCentre(h, "opt:world"));
    h.settle();
    try std.testing.expectEqualStrings("world", layer.of(doc));
    try std.testing.expectEqualStrings("", note.of(doc, &nb));
    {
        const saved = try doc.sceneBytes();
        defer alloc.free(saved);
        try std.testing.expect(std.mem.find(u8, saved, ".collision_layer = \"world\"") != null);
    }
    try doc.undo();
    try std.testing.expectEqualStrings("", layer.of(doc));
    try doc.redo();
    try std.testing.expectEqualStrings("world", layer.of(doc));

    try std.testing.expect(marks.rect("pick_text:Terrain3D.collision_layer:world") != null);
    h.click(try markCentre(h, "pick:Terrain3D.collision_layer"));
    h.settle();
    h.typeText("wor");
    h.settle();
    try std.testing.expect(marks.rect("opt:world") != null and marks.rect("opt:trigger") == null);
    try std.testing.expect(marks.rect("opt:").?[1] < marks.rect("opt:world").?[1]);
    h.click(try markCentre(h, "opt:"));
    h.settle();
    try std.testing.expectEqualStrings("", layer.of(doc));
    try std.testing.expect(marks.rect("pick_text:Terrain3D.collision_layer:None") != null);
    try std.testing.expect(marks.rect("pick_text:Terrain3D.layers.0.albedo:None") == null);
    {
        const saved = try doc.sceneBytes();
        defer alloc.free(saved);
        try std.testing.expect(std.mem.find(u8, saved, "collision_layer") == null);
    }

    try doc.setField(1, "Terrain3D", "collision_layer", @as([]const u8, "wrold"));
    h.settle();
    try std.testing.expectEqualStrings("collision_layer: the Collider3D of the game has no layer 'wrold'", note.of(doc, &nb));
}

test "editor: the collision_layers of a CameraSwingArm3D is a tick box per layer of the game's Collider3D, several are ticked at once, Save writes the mask and undo takes each click back" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = rig_scene_text, .install = camera3d.install });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    const orbit = h.sid("orbit");
    doc.select(orbit);
    h.settle();
    scrollInspectorTo(h, "CameraSwingArm3D");
    const mask = struct {
        fn of(d: *doc_mod.Doc, sid: u32) u64 {
            return d.world().get(camera3d.CameraSwingArm3D, d.entity(sid).?).?.collision_layers;
        }
    };
    const every = p3.LayerMask.everything.bits;
    try std.testing.expectEqual(every, mask.of(doc, orbit));

    h.click(try markCentre(h, "bits:CameraSwingArm3D.collision_layers"));
    h.settle();
    const marks = &h.ed.inspector.marks;
    try std.testing.expect(marks.rect("bit:0") != null and marks.rect("bit:1") != null and marks.rect("bit:2") == null);
    h.click(try markCentre(h, "bits-none"));
    h.settle();
    try std.testing.expectEqual(@as(u64, 0), mask.of(doc, orbit));
    h.click(try markCentre(h, "bit:0"));
    h.settle();
    try std.testing.expectEqual(@as(u64, 0b01), mask.of(doc, orbit));
    h.click(try markCentre(h, "bit:1"));
    h.settle();
    try std.testing.expectEqual(@as(u64, 0b11), mask.of(doc, orbit));
    var sb: [64]u8 = undefined;
    try std.testing.expectEqualStrings("all", FieldRows.bitsSummary(&.{ "world", "trigger" }, 2, mask.of(doc, orbit), &sb));
    h.click(try markCentre(h, "bit:1"));
    h.settle();
    try std.testing.expectEqual(@as(u64, 0b01), mask.of(doc, orbit));
    h.press(c.ImGuiKey_Escape);
    h.settle();
    {
        const saved = try doc.sceneBytes();
        defer alloc.free(saved);
        try std.testing.expect(std.mem.find(u8, saved, ".collision_layers = 1") != null);
    }

    try doc.undo();
    try std.testing.expectEqual(@as(u64, 0b11), mask.of(doc, orbit));
    try doc.undo();
    try std.testing.expectEqual(@as(u64, 0b01), mask.of(doc, orbit));
    try doc.undo();
    try std.testing.expectEqual(@as(u64, 0), mask.of(doc, orbit));
    try doc.undo();
    try std.testing.expectEqual(every, mask.of(doc, orbit));
    {
        const saved = try doc.sceneBytes();
        defer alloc.free(saved);
        try std.testing.expect(std.mem.find(u8, saved, "collision_layers") == null);
    }
}

const turned_terrain_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "island", .components = .{
    \\            .Transform3D = .{ .pos = .{ 0, -1, 0 }, .rot_deg = .{ 10, 30, 0 }, .scale = .{ 0.5, 1, 0.5 } },
    \\            .Terrain3D = .{ .resolution = 17, .size = .{ 32, 32 } },
    \\        } },
    \\        .{ .id = 2, .name = "lamp", .components = .{ .Transform3D = .{ .pos = .{ 0, 6, 0 } }, .PointLight3D = .{} } },
    \\    },
    \\}
    \\
;

test "editor: a click on a turned and scaled terrain selects it, and its selection box is its grid's turned box" {
    var h = try Harness.create(.{ .gpa = alloc, .text = turned_terrain_scene });
    defer h.deinit();
    h.wideCamera();
    const e = h.ed.doc.entity(1).?;
    const t = scene3.terrainOf(h.ed.doc.world(), e).?;
    h.click(h.screen(t.samplePos(12, 10)));
    try std.testing.expectEqual(@as(?u32, 1), h.ed.doc.primary());
    const b = scene3.boxOf(h.ed.doc.world(), e).?;
    const inv = b.world.inverse();
    for ([_][2]u32{ .{ 0, 0 }, .{ 16, 0 }, .{ 0, 16 }, .{ 16, 16 }, .{ 12, 10 } }) |ij| {
        const l = inv.transformPoint(t.samplePos(ij[0], ij[1]));
        try std.testing.expect(l.x >= b.local.min.x - 1e-3 and l.x <= b.local.max.x + 1e-3);
        try std.testing.expect(l.z >= b.local.min.z - 1e-3 and l.z <= b.local.max.z + 1e-3);
    }
    try expectNear(16, b.local.max.x, 1e-4);
    try expectNear(-16, b.local.min.z, 1e-4);
    h.click(.{ .x = h.ed.viewport.scene.pos.x + 30, .y = h.ed.viewport.scene.pos.y + 30 });
    try std.testing.expectEqual(@as(?u32, null), h.ed.doc.primary());
}

const material_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "rock", .components = .{
    \\            .Transform3D = .{},
    \\            .Mesh3D = .{ .mesh = "builtin:cube", .material = "materials/pbr.material" },
    \\        } },
    \\    },
    \\}
;

fn drawnDetailScale(h: *Harness, effect: u16) !f32 {
    for (h.gx.effectDesc(effect).blocks) |b| for (b.fields) |f| if (std.mem.eql(u8, f.name, "detail_scale")) return f.default[0];
    return error.TestUnexpectedResult;
}

/// `graph` must outlive the harness: the renderer keeps it as the graph's name.
fn setupTemplateGraph(o: struct { h: *Harness, graph: []const u8 = "render.zon" }) !void {
    const template = "tools/enginex/templates/3d/src/";
    const dir = std.Io.Dir.path.dirname(o.graph) orelse "";
    const slash = if (dir.len > 0) "/" else "";
    for ([_][]const u8{ "render.zon", "materials/pbr.material", "materials/ssao.material", "materials/ssao_blur.material", "materials/tonemap.material" }) |rel| {
        var pb: [256]u8 = undefined;
        const src = try std.mem.printSentinel(&pb, "{s}{s}", .{ template, rel }, 0);
        const bytes = fileio.readFile(src) orelse return error.TestUnexpectedResult;
        defer fileio.alloc.free(bytes);
        var db: [256]u8 = undefined;
        try o.h.scratch.write(try std.mem.print(&db, "{s}{s}{s}", .{ dir, slash, rel }), bytes);
    }
    try std.testing.expect(o.h.gx.setupHeadless(.{ .name = o.graph, .path = try o.h.scratch.pathOf(&o.h.graph_path, o.graph) }));
}

test "editor: the Inspector edits the parameters of a Mesh3D's material, the renderer draws with the edit, and Save writes a file that loads with it" {
    var h = try Harness.create(.{ .gpa = alloc, .text = material_scene });
    defer h.deinit();
    try setupTemplateGraph(.{ .h = h });
    const effect = h.gx.ensureMaterial("materials/pbr.material") orelse return error.TestUnexpectedResult;
    const mat = h.gx.graphHost().?.findMaterial("materials/pbr.material").?;
    const before = mat.get("detail_scale").?[0];

    h.inspector = true;
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.click(try markCentre(h, "mesh_material:materials/pbr.material"));
    h.mouseTo(.{ .x = 800, .y = 400 });
    for (0..20) |_| {
        const r = h.ed.inspector.marks.rect("save_material:materials/pbr.material") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 680) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    const q = h.ed.inspector.marks.rect("param:detail_scale") orelse return error.TestUnexpectedResult;
    h.click(.{ .x = q[0] + 60, .y = q[1] + q[3] * 0.5 });
    const after = mat.get("detail_scale").?[0];
    log.debug("detail_scale {d} -> {d}", .{ before, after });
    try std.testing.expect(after > 2 * before and after < 128);

    try std.testing.expectEqual(after, try drawnDetailScale(h, effect));

    h.click(try markCentre(h, "save_material:materials/pbr.material"));
    const saved_bytes = try h.scratch.read("materials/pbr.material");
    defer fileio.alloc.free(saved_bytes);
    const saved_text = try alloc.dupeSentinel(u8, saved_bytes, 0);
    defer alloc.free(saved_text);
    var d: rg.schema.Diag = .{};
    var saved = try rg.material.load(alloc, "pbr.material", saved_text, &h.gx.registry, &d);
    defer saved.deinit();
    try std.testing.expectEqual(after, saved.get("detail_scale").?[0]);
}

test "editor: a game's setUniform on a Mesh3D's material draws with the value until Stop or a rebuild, leaves the material unedited, and Save writes the file's value" {
    var h = try Harness.create(.{ .gpa = alloc, .text = material_scene });
    defer h.deinit();
    try setupTemplateGraph(.{ .h = h });
    const effect = h.gx.ensureMaterial("materials/pbr.material") orelse return error.TestUnexpectedResult;
    const host = h.gx.graphHost().?;
    const mat = host.findMaterial("materials/pbr.material").?;
    const file_value = mat.get("detail_scale").?[0];
    const game_value = file_value * 3 + 1;

    try h.ed.doc.play();
    h.settle();
    const u = try h.gx.uniform("materials/pbr.material.detail_scale");
    try h.gx.setUniform(u, game_value);
    h.settle();
    try std.testing.expectEqual(game_value, try drawnDetailScale(h, effect));
    h.ed.doc.stop();
    h.settle();
    try std.testing.expectEqual(file_value, try drawnDetailScale(h, effect));
    try std.testing.expect(!host.mat_dirty);
    try std.testing.expectEqual(file_value, mat.get("detail_scale").?[0]);

    try h.gx.setUniform(u, game_value);
    try h.ed.doc.rebuild();
    h.settle();
    try std.testing.expectEqual(file_value, try drawnDetailScale(h, effect));

    h.inspector = true;
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.click(try markCentre(h, "mesh_material:materials/pbr.material"));
    h.mouseTo(.{ .x = 800, .y = 400 });
    for (0..20) |_| {
        const r = h.ed.inspector.marks.rect("save_material:materials/pbr.material") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 680) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    h.click(try markCentre(h, "save_material:materials/pbr.material"));
    const saved_bytes = try h.scratch.read("materials/pbr.material");
    defer fileio.alloc.free(saved_bytes);
    const saved_text = try alloc.dupeSentinel(u8, saved_bytes, 0);
    defer alloc.free(saved_text);
    var d: rg.schema.Diag = .{};
    var saved = try rg.material.load(alloc, "pbr.material", saved_text, &h.gx.registry, &d);
    defer saved.deinit();
    try std.testing.expectEqual(file_value, saved.get("detail_scale").?[0]);
}

const import_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "quads", .components = .{
    \\            .Transform3D = .{},
    \\            .Mesh3D = .{ .mesh = "quads.glb" },
    \\        } },
    \\    },
    \\}
;

test "editor: the Inspector edits the import settings of a Mesh3D's model, Save writes its sidecar, and the model loads again with the new box" {
    const glb = fileio.readFile("assets/3d/checks/uv1_quads.glb") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(glb);
    const glb_z = try alloc.dupeSentinel(u8, glb, 0);
    defer alloc.free(glb_z);
    var h = try Harness.create(.{ .gpa = alloc, .text = import_scene, .files = &.{.{ .path = "quads.glb", .bytes = glb_z }}, .scratch_assets = true });
    defer h.deinit();
    const before = (render3d_render.modelBounds(.{ .w = h.ed.doc.world(), .e = h.ed.doc.entity(1).? }) orelse return error.TestUnexpectedResult).local;
    try std.testing.expect(before.min.y < -0.01);

    h.inspector = true;
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.click(try markCentre(h, "import"));
    h.mouseTo(.{ .x = 800, .y = 400 });
    for (0..20) |_| {
        const r = h.ed.inspector.marks.rect("import_save") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 680) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    h.click(try markCentre(h, "import_up:z"));
    h.click(try markCentre(h, "import_origin:bottom_center"));
    try std.testing.expectEqual(render3d_import.Settings.Up.z, h.ed.inspector.import_draft.up);
    h.click(try markCentre(h, "import_save"));
    h.settle();

    const text = try h.scratch.read("quads.glb.import");
    defer fileio.alloc.free(text);
    try std.testing.expect(std.mem.find(u8, text, ".up = .z") != null);
    try std.testing.expect(std.mem.find(u8, text, ".origin = .bottom_center") != null);
    const after = (render3d_render.modelBounds(.{ .w = h.ed.doc.world(), .e = h.ed.doc.entity(1).? }) orelse return error.TestUnexpectedResult).local;
    try std.testing.expectApproxEqAbs(@as(f32, 0), after.min.y, 1e-4);
    try std.testing.expectApproxEqAbs(before.max.z - before.min.z, after.max.y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), after.center().x, 1e-4);

    try h.ed.doc.undo();
    h.settle();
    const undone = (render3d_render.modelBounds(.{ .w = h.ed.doc.world(), .e = h.ed.doc.entity(1).? }) orelse return error.TestUnexpectedResult).local;
    try std.testing.expect(undone.min.approx(before.min, 1e-4) and undone.max.approx(before.max, 1e-4));
}

const surfaces_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "panel", .components = .{
    \\            .Transform3D = .{},
    \\            .Mesh3D = .{ .mesh = "panel.glb", .material = "materials/blue.material", .materials = .{
    \\                .{ .surface = "Old", .material = "materials/red.material" },
    \\            } },
    \\        } },
    \\    },
    \\}
;

fn expectSurfaces(h: *Harness, want: []const render3d_comps.SurfaceMaterial) !void {
    const got = h.ed.doc.world().get(render3d_comps.Mesh3D, h.ed.doc.entity(1).?).?.materials;
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try std.testing.expectEqualStrings(w.surface, g.surface);
        try std.testing.expectEqualStrings(w.material, g.material);
    }
}

test "editor: the Inspector lists the surfaces of a Mesh3D's model, picks a material for each with undo, edits its parameters, and removes an entry for a surface the model lacks" {
    const glb = fileio.readFile("assets/3d/checks/two_surfaces.glb") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(glb);
    const glb_z = try alloc.dupeSentinel(u8, glb, 0);
    defer alloc.free(glb_z);
    const pbr = fileio.readFile("tools/enginex/templates/3d/src/materials/pbr.material") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(pbr);
    const pbr_z = try alloc.dupeSentinel(u8, pbr, 0);
    defer alloc.free(pbr_z);
    var h = try Harness.create(.{ .gpa = alloc, .text = surfaces_scene, .files = &.{
        .{ .path = "panel.glb", .bytes = glb_z },
        .{ .path = "gfx/materials/red.material", .bytes = pbr_z },
        .{ .path = "gfx/materials/blue.material", .bytes = pbr_z },
        .{ .path = "materials/beside.material", .bytes = pbr_z },
    }, .scratch_assets = true });
    defer h.deinit();
    try setupTemplateGraph(.{ .h = h, .graph = "gfx/render.zon" });
    try std.testing.expect(h.gx.ensureMaterial("materials/blue.material") != null);
    _ = render3d_render.modelBounds(.{ .w = h.ed.doc.world(), .e = h.ed.doc.entity(1).? }) orelse return error.TestUnexpectedResult;
    const marks = &h.ed.inspector.marks;

    h.inspector = true;
    h.ed.assets.scan(h.ed);
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.mouseTo(.{ .x = 800, .y = 400 });
    for (0..20) |_| {
        const r = marks.rect("surface:#2") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 500) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    try std.testing.expect(marks.rect("surface:Cloth") != null and marks.rect("surface:Trim") != null);

    h.click(try markCentre(h, "surface_remove:Old"));
    try expectSurfaces(h, &.{});
    h.click(try markCentre(h, "surface:Cloth"));
    h.frame();
    try std.testing.expect(marks.rect("file:materials/blue.material") != null);
    try std.testing.expect(marks.rect("file:materials/beside.material") == null and marks.rect("file:gfx/materials/red.material") == null);
    h.click(try markCentre(h, "file:materials/red.material"));
    try expectSurfaces(h, &.{.{ .surface = "Cloth", .material = "materials/red.material" }});
    try std.testing.expect(h.gx.ensureMaterial("materials/red.material") != null);
    h.click(try markCentre(h, "surface:Trim"));
    h.click(try markCentre(h, "file:materials/red.material"));
    try expectSurfaces(h, &.{ .{ .surface = "Cloth", .material = "materials/red.material" }, .{ .surface = "Trim", .material = "materials/red.material" } });
    h.click(try markCentre(h, "surface:Trim"));
    h.click(try markCentre(h, "none"));
    try expectSurfaces(h, &.{.{ .surface = "Cloth", .material = "materials/red.material" }});

    const red = h.gx.graphHost().?.findMaterial("materials/red.material").?;
    const before = red.get("detail_scale").?[0];
    h.click(try markCentre(h, "mesh_material:materials/red.material"));
    try std.testing.expect(marks.rect("mesh_material:materials/blue.material") != null);
    for (0..20) |_| {
        const r = marks.rect("save_material:materials/red.material") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 680) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    const q = marks.rect("param:detail_scale") orelse return error.TestUnexpectedResult;
    h.click(.{ .x = q[0] + 60, .y = q[1] + q[3] * 0.5 });
    try std.testing.expect(red.get("detail_scale").?[0] > 2 * before);

    try h.ed.doc.undo();
    h.settle();
    try expectSurfaces(h, &.{ .{ .surface = "Cloth", .material = "materials/red.material" }, .{ .surface = "Trim", .material = "materials/red.material" } });
    try h.ed.doc.undo();
    try h.ed.doc.undo();
    try h.ed.doc.undo();
    h.settle();
    try expectSurfaces(h, &.{.{ .surface = "Old", .material = "materials/red.material" }});
}

test "editor: the picker of Mesh3D.material lists the materials of the render graph's folder by the path the renderer reads" {
    const glb = fileio.readFile("assets/3d/checks/two_surfaces.glb") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(glb);
    const glb_z = try alloc.dupeSentinel(u8, glb, 0);
    defer alloc.free(glb_z);
    const pbr = fileio.readFile("tools/enginex/templates/3d/src/materials/pbr.material") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(pbr);
    const pbr_z = try alloc.dupeSentinel(u8, pbr, 0);
    defer alloc.free(pbr_z);
    var h = try Harness.create(.{ .gpa = alloc, .text = surfaces_scene, .files = &.{
        .{ .path = "panel.glb", .bytes = glb_z },
        .{ .path = "gfx/materials/red.material", .bytes = pbr_z },
        .{ .path = "materials/beside.material", .bytes = pbr_z },
    }, .scratch_assets = true });
    defer h.deinit();
    try setupTemplateGraph(.{ .h = h, .graph = "gfx/render.zon" });
    const marks = &h.ed.inspector.marks;
    h.inspector = true;
    h.ed.assets.scan(h.ed);
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.click(try markCentre(h, "asset:Mesh3D.material"));
    h.frame();
    try std.testing.expect(marks.rect("file:materials/beside.material") == null);
    h.click(try markCentre(h, "file:materials/red.material"));
    const mesh = h.ed.doc.world().get(render3d_comps.Mesh3D, h.ed.doc.entity(1).?).?;
    try std.testing.expectEqualStrings("materials/red.material", mesh.material);
    try std.testing.expect(h.gx.ensureMaterial(mesh.material) != null);
}

const knight_scene =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "knight", .components = .{
    \\            .Transform3D = .{},
    \\            .Mesh3D = .{ .mesh = "knight.glb", .hidden_nodes = .{"Old"} },
    \\        } },
    \\    },
    \\}
;

fn expectHidden(h: *Harness, want: []const []const u8) !void {
    const got = h.ed.doc.world().get(render3d_comps.Mesh3D, h.ed.doc.entity(1).?).?.hidden_nodes;
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualStrings(w, g);
}

test "editor: the Inspector ticks the nodes of a Mesh3D's model to hide them with undo, picking passes through a hidden node, and an entry for a node the model lacks is removed" {
    const glb = fileio.readFile("assets/3d/checks/knight.glb") orelse return error.TestUnexpectedResult;
    defer fileio.alloc.free(glb);
    const glb_z = try alloc.dupeSentinel(u8, glb, 0);
    defer alloc.free(glb_z);
    var h = try Harness.create(.{ .gpa = alloc, .text = knight_scene, .files = &.{.{ .path = "knight.glb", .bytes = glb_z }}, .scratch_assets = true });
    defer h.deinit();
    const knight = h.ed.doc.entity(1).?;
    _ = render3d_render.modelBounds(.{ .w = h.ed.doc.world(), .e = knight }) orelse return error.TestUnexpectedResult;
    const marks = &h.ed.inspector.marks;
    const at_shield: pick3.Ray = .{ .o = Vec3.v(-0.55, 0.9, 5), .d = Vec3.v(0, 0, -1) };
    try std.testing.expect(scene3.rayHit(h.ed.doc.world(), knight, at_shield) != null);

    h.inspector = true;
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.mouseTo(.{ .x = 800, .y = 400 });
    h.click(try markCentre(h, "nodes"));
    for (0..20) |_| {
        const r = marks.rect("node:#7") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 600) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    try std.testing.expect(marks.rect("node:Knight") != null and marks.rect("node:Lantern") != null);

    h.click(try markCentre(h, "node_remove:Old"));
    try expectHidden(h, &.{});
    h.click(try markCentre(h, "node:Shield"));
    try expectHidden(h, &.{"Shield"});
    h.click(try markCentre(h, "node:HandL"));
    try expectHidden(h, &.{ "Shield", "HandL" });
    try std.testing.expect(scene3.rayHit(h.ed.doc.world(), knight, at_shield) == null);
    h.click(try markCentre(h, "node:Shield"));
    try expectHidden(h, &.{"HandL"});
    for (0..20) |_| {
        const r = marks.rect("node:#7") orelse return error.TestUnexpectedResult;
        if (r[1] + r[3] < 680) break;
        c.ImGuiIO_AddMouseWheelEvent(ig.io(), 0, -1);
        h.settle();
    }
    h.click(try markCentre(h, "node:#7"));
    try expectHidden(h, &.{ "HandL", "#7" });

    try h.ed.doc.undo();
    h.settle();
    try expectHidden(h, &.{"HandL"});
    try h.ed.doc.undo();
    try h.ed.doc.undo();
    try h.ed.doc.undo();
    try h.ed.doc.undo();
    h.settle();
    try expectHidden(h, &.{"Old"});
    try std.testing.expect(scene3.rayHit(h.ed.doc.world(), knight, at_shield) != null);
}

fn menuCentre(h: *Harness, key: []const u8) !ImVec2 {
    h.frame();
    const q = h.ed.menu_marks.rect(key) orelse {
        log.err("the main menu drew no entry called '{s}'\n", .{key});
        return error.TestUnexpectedResult;
    };
    return .{ .x = q[0] + @min(q[2] * 0.5, 12), .y = q[1] + q[3] * 0.5 };
}

test "editor: the Add menu adds each builtin mesh where the Scene view looks, named after its shape, and the model picker of a Mesh3D lists the builtins first" {
    var h = try Harness.create(.{ .gpa = alloc, .text = scene_text });
    defer h.deinit();
    h.wideCamera();
    h.menu = true;
    h.settle();
    const panel = h.ed.viewport.scene;
    const shapes = [_][]const u8{ "Cube", "Sphere", "Cylinder", "Capsule", "Plane", "Quad", "Ground" };
    try std.testing.expectEqual(shapes.len, Assets.builtin_meshes.len);
    for (shapes, Assets.builtin_meshes) |label, mesh| {
        const before = h.ed.items.items.len;
        h.click(try menuCentre(h, "Add"));
        h.click(try menuCentre(h, label));
        h.settle();
        try std.testing.expectEqual(before + 1, h.ed.items.items.len);
        const sid = h.ed.doc.primary().?;
        try std.testing.expectEqualStrings(mesh, try h.ed.doc.getString(sid, "Mesh3D", "mesh"));
        try std.testing.expectEqualStrings(mesh["builtin:".len..], h.ed.doc.world().get(scene.Name, h.ed.doc.entity(sid).?).?.str);
        const shown = h.screen(h.local(sid).pos);
        try expectNear(panel.pos.x + panel.size.x / 2, shown.x, 1);
        try expectNear(panel.pos.y + panel.size.y / 2, shown.y, 1);
    }

    h.menu = false;
    h.inspector = true;
    h.ed.doc.select(1);
    h.settle();
    scrollInspectorTo(h, "Mesh3D");
    h.click(try markCentre(h, "asset:Mesh3D.mesh"));
    h.frame();
    const marks = &h.ed.inspector.marks;
    for (Assets.builtin_meshes) |mesh| {
        var kb: [48]u8 = undefined;
        try std.testing.expect(marks.rect(try std.mem.print(&kb, "file:{s}", .{mesh})) != null);
    }
    h.click(try markCentre(h, "file:builtin:capsule"));
    const mesh = h.ed.doc.world().get(render3d_comps.Mesh3D, h.ed.doc.entity(1).?).?;
    try std.testing.expectEqualStrings("builtin:capsule", mesh.mesh);
    const hint = &fields_mod.locate(&h.ed.doc.reg.entries[h.ed.doc.reg.indexOf(render3d_comps.Mesh3D).?].fields, "mesh").?.field.hint;
    try std.testing.expectEqual(scene.AssetKind.model, hint.asset.?);
}

fn typeNumber(h: *Harness, key: []const u8, text: [:0]const u8) !void {
    h.mouseTo(try markCentre(h, key));
    for (0..2) |_| {
        h.button(.{ .b = 0, .down = true });
        h.button(.{ .b = 0, .down = false });
    }
    h.settle();
    h.press(c.ImGuiKey_Backspace);
    h.typeText(text);
    h.press(c.ImGuiKey_Enter);
    h.settle();
}

const shake_scene_text =
    \\.{
    \\    .version = 1,
    \\    .entities = .{
    \\        .{ .id = 1, .name = "box a", .components = .{
    \\            .Transform3D = .{ .pos = .{ 2, 0, 1 } },
    \\            .Mesh3D = .{ .mesh = "builtin:cube" },
    \\        } },
    \\        .{ .id = 8, .name = "arm", .components = .{
    \\            .Transform3D = .{},
    \\            .Camera3D = .{},
    \\            .CameraSwingArm3D = .{ .target = 1, .length = 5 },
    \\            .CameraShake3D = .{},
    \\        } },
    \\    },
    \\}
    \\
;

test "editor: the Inspector edits the length, socket offset, follow rotation and rotation lag of a CameraSwingArm3D and the decay and seed of a CameraShake3D by clicks and typing, the preview follows the arm, Save writes each field and undo takes each edit back" {
    if (!debug.compiled) return error.SkipZigTest;
    var h = try Harness.create(.{ .gpa = alloc, .text = shake_scene_text, .install = camera3d.install });
    defer h.deinit();
    h.inspector = true;
    const doc = &h.ed.doc;
    const sid = h.sid("arm");
    const w = doc.world();
    doc.select(sid);
    h.settle();
    scrollInspectorTo(h, "CameraSwingArm3D");
    const arm = struct {
        fn of(d: *doc_mod.Doc, s: u32) camera3d.CameraSwingArm3D {
            return d.world().get(camera3d.CameraSwingArm3D, d.entity(s).?).?.*;
        }
    };
    const root = Vec3.v(2, 1.4, 1);

    h.ed.camera_preview.on = true;
    h.ed.camera_preview.pick = sid;
    h.settle();
    try expectNear(5, h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos.sub(root).length(), 1e-4);

    try typeNumber(h, "num:CameraSwingArm3D.length", "7");
    try expectNear(7, arm.of(doc, sid).length, 0);
    try expectNear(7, h.gx.viewRequest(gfx.preview_view_set).view3d.?.pos.sub(root).length(), 1e-4);
    try typeNumber(h, "num:CameraSwingArm3D.socket_offset", "0.5");
    try expectVec(Vec3.v(0.5, 0, 0), arm.of(doc, sid).socket_offset, 0);
    h.click(try markCentre(h, "value:CameraSwingArm3D.follow_rotation"));
    h.settle();
    try std.testing.expect(arm.of(doc, sid).follow_rotation);
    h.click(try markCentre(h, "variant:CameraSwingArm3D.rotation_lag"));
    h.settle();
    h.click(try markCentre(h, "opt:exp_per_second"));
    h.settle();
    try std.testing.expect(arm.of(doc, sid).rotation_lag == .exp_per_second);

    scrollInspectorTo(h, "CameraShake3D");
    try typeNumber(h, "num:CameraShake3D.decay", "3");
    try typeNumber(h, "num:CameraShake3D.seed", "9");
    const shake = w.get(camera3d.CameraShake3D, doc.entity(sid).?).?;
    try expectNear(3, shake.decay, 0);
    try std.testing.expectEqual(@as(u32, 9), shake.seed);

    {
        const saved = try doc.sceneBytes();
        defer alloc.free(saved);
        for ([_][]const u8{ ".socket_offset = .{ 0.5, 0, 0 }", ".length = 7", ".follow_rotation = true", ".rotation_lag = .{ .exp_per_second = ", ".CameraShake3D = .{ .decay = 3, .seed = 9 }" }) |want| {
            std.testing.expect(std.mem.find(u8, saved, want) != null) catch |err| {
                log.err("no '{s}' in:\n{s}\n", .{ want, saved });
                return err;
            };
        }
    }
    for (0..6) |_| try doc.undo();
    try std.testing.expectEqual(@as(f32, 5), arm.of(doc, sid).length);
    try std.testing.expect(!arm.of(doc, sid).follow_rotation and arm.of(doc, sid).rotation_lag == .none);
    try std.testing.expectEqual(camera3d.CameraShake3D{}, w.get(camera3d.CameraShake3D, doc.entity(sid).?).?.*);
}

test "editor: the Scene view draws the arm of a CameraSwingArm3D from its target to the camera with the sphere of its probe, on top of the camera's frustum" {
    var h = try Harness.create(.{ .gpa = alloc, .text = shake_scene_text, .install = camera3d.install });
    defer h.deinit();
    const w = h.ed.doc.world();
    const e = h.ed.doc.entity(h.sid("arm")).?;
    const with_arm = sceneViewVertices(h);
    const pose = camera3d.rigPose(w, e).?;
    w.remove(e, camera3d.CameraSwingArm3D);
    w.get(tr.Transform3D, e).?.* = .{ .pos = pose.pos, .rot = pose.rot };
    try expectVec(pose.pos, scene3.worldOf(w, e).?.pos, 0);
    const frustum_only = sceneViewVertices(h);
    try std.testing.expect(frustum_only > 0 and frustum_only < with_arm);
}
