//! The scene editor. A game opts in from its `main` in a build with `build_options.editor`: it makes the editor
//! with `create` and hands it the app loop with `run`.
//!
//! `run` hosts the app loop: the window shows the editor's panels (Hierarchy, Scene, Game, Inspector,
//! Assets, Console, Profiler, Tile Palette, Project Settings) in a docking layout, the game's frame
//! is drawn through its render graph into the Scene and Game views, and the game ticks only while
//! Play is on. The document (`doc.zig`) holds every edit, and `host.zig` is what the game provides.
const data_files = @import("../data_files.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const sapp = sokol.app;
const app = @import("../app.zig");
const fileio = @import("../fileio.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const loop = @import("../loop.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const RunAssets = @import("../Assets.zig");
const scene = @import("../scene/scene.zig");
const c = ig.c;
const debug = @import("../debug.zig");
const transform = @import("../transform.zig");

const anim_debug_mod = @import("anim_debug.zig");
const console_mod = @import("console.zig");
const context = @import("context.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fixed_text = @import("../fixed_text.zig");
const gizmo = @import("gizmo.zig");
const handles2d = @import("handles2d.zig");
const host_mod = @import("host.zig");
const keys = @import("shortcuts.zig");
const profiler_panel = @import("profiler_panel.zig");
const session_mod = @import("session.zig");
const state = @import("state.zig");
const widgets = @import("widgets.zig");

const scene3 = @import("scene3.zig");

const AnimEditor = @import("AnimEditor.zig");
const Assets = @import("Assets.zig");
const BonemapEditor = if (profile.has3d) @import("BonemapEditor.zig") else struct {};
const render3d_line = if (profile.has3d) @import("../render3d/line.zig") else struct {};
const CameraPreview = @import("CameraPreview.zig");
const Check = @import("Check.zig");
const ConsolePanel = @import("ConsolePanel.zig");
const Editor = @This();
const GraphPanel = @import("GraphPanel.zig");
const Hierarchy = @import("Hierarchy.zig");
const Inspector = @import("Inspector.zig");
const KeyTransform = @import("KeyTransform.zig");
const Navigation = @import("Navigation.zig");
const NewComponent = @import("NewComponent.zig");
const ProjectSettings = @import("ProjectSettings.zig");
const Recent = @import("Recent.zig");
const Restart = @import("Restart.zig");
const Scatter = @import("Scatter.zig");
const SheetEditor = @import("SheetEditor.zig");
const Skel2dEditor = @import("Skel2dEditor.zig");
const Stamp = @import("Stamp.zig");
const Tabs = @import("Tabs.zig");
const TilePaint = @import("TilePaint.zig");
const Unsaved = @import("Unsaved.zig");
const View3d = @import("View3d.zig");
const Viewport = @import("Viewport.zig");
const Workspace = @import("Workspace.zig");

const Allocator = std.mem.Allocator;
const anim = @import("../anim/anim.zig");
const skel2d = @import("../skel2d.zig");
const Options = state.Options;
const Session = session_mod.Session;

gpa: Allocator,
doc: doc_mod.Doc,
opts: Options,

viewport: Viewport = .{},
view3d: View3d = .{},
scene_tool: gizmo.Op = .translate,
stamp: Stamp = .{},
scatter: Scatter = .{},
tile_paint: TilePaint = .{},
key_transform: KeyTransform = .{},
paste_sources: struct { tab_hash: u64 = 0, sids: std.ArrayList(u32) = .empty } = .{},
tabs: Tabs = .{},

/// The Scene view shows a 3D scene (`scene3.is3d`); set each frame.
is3d: bool = false,

/// The grid step of the 2D Scene view, in world units.
grid: f32,
show_grid: bool = true,
show_outlines: bool = true,
/// Whether the 3D Scene view draws the icons and shapes of lights, cameras, fog volumes, decals, probes
/// and empty entities. A script turns them off for a picture of the scene alone (`Session.showSceneIcons`).
show_icons: bool = true,
camera_preview: CameraPreview = .{},
ui_cut_told: bool = false,
/// Whether the Scene view of a tab of each kind is drawn unlit (`sceneUnlit`).
unlit: std.EnumArray(doc_mod.TabKind, bool) = .init(.{ .scene = false, .prefab = true }),
navigation: Navigation = .{},
snap_always: bool = false,
time_scale: f32 = 1,
step_request: bool = false,

items: std.ArrayList(doc_mod.Doc.Item) = .empty,
path_dialog: PathDialog = .none,
path_open_request: bool = false,
path_buf: [160:0]u8 = @splat(0),
path_sid: u32 = 0,
save_as_rename_note: [200:0]u8 = @splat(0),
/// The scenes opened last, kept in `recent_path` (empty: not kept).
recent: Recent = .{},
recent_path: [512:0]u8 = @splat(0),
/// The panels the user has not closed. A panel is drawn when it is here and `panelAvailable`.
panels: std.EnumSet(Panel) = Panel.open_at_first_run,
/// Where the last frame drew each menu, menu entry, marked toolbar widget and Open scene dialog file, for
/// tests that click them.
menu_marks: widgets.State = .{},

last_load_id: usize = 0,
ini_path: [512:0]u8 = @splat(0),
reset_layout: bool = false,
ignore_user_layout: bool = false,
freeze_preview: bool = false,
split_views: bool = false,
assets_focus_frames_left: u8 = 0,
unattended: bool = false,
unsaved: Unsaved = .{},
workspace: Workspace = .{},
restart: Restart = .{},
new_component: NewComponent = .{},
status: [160:0]u8 = @splat(0),
frame_no: u32 = 0,

console: console_mod.Console = .{},
console_panel: ConsolePanel = .{},
hierarchy: Hierarchy = .{},
inspector: Inspector = .{},
assets: Assets = .{},
graph_panel: GraphPanel,
anim_debug: anim_debug_mod.Panel = .{},
anim_editor: AnimEditor,
skel2d_editor: Skel2dEditor,
sheet_editor: SheetEditor,
project_settings: ProjectSettings,
bonemap_editor: BonemapEditor,
/// Points per pixel of the window, for a test without a window.
dpi_override: ?f32 = null,
gx: *gfx.Gfx,
run_assets: *RunAssets,
/// The run this editor hosts, from `run` on. A script or the editor check ends the run through it.
app_run: ?*app.Run = null,
game_input: ?*input.State = null,
keys_to_editor: bool = false,
game_keys: bool = false,
game_high_dpi: bool = true,
/// The editor check of this session, from the first frame to shutdown; null when `Check.enabled` is false.
check: ?*Check = null,

/// The editor of one session. `run` hosts the app loop with it, and `destroy` frees it. The
/// document is not open yet: `run` opens it, and a caller without the app loop sets `doc` itself. `gfx` is the
pub fn create(o: struct { gpa: Allocator, config: Options, gfx: *gfx.Gfx, assets: *RunAssets }) !*Editor {
    const ed = try o.gpa.create(Editor);
    ed.* = .{
        .gpa = o.gpa,
        .gx = o.gfx,
        .run_assets = o.assets,
        .doc = undefined,
        .opts = o.config,
        .grid = o.config.grid orelse default_grid,
        .view3d = .{ .grid = o.config.grid orelse View3d.default_grid },
        .graph_panel = .{ .console = &ed.console },
        .anim_editor = .{ .console = &ed.console },
        .skel2d_editor = .{ .console = &ed.console },
        .sheet_editor = .{ .console = &ed.console },
        .project_settings = .{ .console = &ed.console },
        .bonemap_editor = if (profile.has3d) .{ .console = &ed.console } else .{},
    };
    return ed;
}

pub fn destroy(ed: *Editor) void {
    ed.gpa.destroy(ed);
}

/// Hands the editor what a game provides once it exists: its host, and the hook when `Options.script` is
/// `.from_game`. The runner calls it after the game's `create`, before the editor's first frame.
pub fn bind(ed: *Editor, o: struct { host: ?host_mod.Host, script: ?session_mod.Hook }) void {
    if (o.host) |h| ed.opts.host = h;
    if (ed.opts.script == .from_game) {
        ed.opts.script = .{ .hook = o.script orelse @panic("editor: Options.script is .from_game, but the game has no editorScript or it returned no hook") };
    }
}

/// Selects the first entity of the active tab called `name`, scrolls the Hierarchy to it and frames it
/// in the Scene view. Says so in the Console, and changes nothing, when no entity has the name.
pub fn selectNamed(ed: *Editor, name: []const u8) void {
    const sid = (Session{ .ed = ed }).idNamed(name) orelse return ed.console.err("select: no entity is called {s}", .{name});
    ed.doc.select(sid);
    ed.hierarchy.scroll_to = sid;
    ed.viewport.frame_when_settled = true;
}

pub fn dpi(ed: *const Editor) f32 {
    return ed.dpi_override orelse ed.gx.windowScale();
}

/// How far a duplicate or a paste sits from its source: the grid step of the scene.
pub fn snapStep(ed: *const Editor) f32 {
    return if (profile.has3d and ed.is3d) ed.view3d.grid else ed.grid;
}

pub const default_grid: f32 = 16;
const system_clipboard_bytes = 1 << 20;

/// Copies the selection as scene text, for `paste` in any tab and, through the system clipboard, for
/// any program that takes text. With `cut` the selection is deleted too.
pub fn copySelection(ed: *Editor, o: struct { cut: bool = false }) void {
    const d = &ed.doc;
    const copied = if (o.cut) d.cutEntities(d.selection.items) else d.copyEntities(d.selection.items);
    const text = copied catch |err| return ed.report(if (o.cut) "cut" else "copy", err);
    if (profile.has3d and ed.is3d) {
        ed.paste_sources.sids.clearRetainingCapacity();
        ed.paste_sources.tab_hash = std.hash.Wyhash.hash(0, d.activePath());
        ed.paste_sources.sids.appendSlice(ed.gpa, d.selection.items) catch |err| ed.report("copy", err);
    }
    if (!sapp.isvalid()) return;
    if (text.len < system_clipboard_bytes) return sapp.setClipboardString(text);
    sapp.setClipboardString("");
    ed.console.warn("the copy is {d} bytes, more than the system clipboard takes ({d}): it pastes in this editor only", .{ text.len, system_clipboard_bytes });
}

/// Pastes the scene text of the system clipboard into the active tab, or the editor's own last copy
/// when the system clipboard is empty or there is no window.
pub fn paste(ed: *Editor) void {
    const system: []const u8 = if (sapp.isvalid()) sapp.getClipboardString() else "";
    const text = if (system.len > 0) system else ed.doc.clip_text orelse "";
    if (ed.doc.pasteEntities(.{ .text = text, .step = ed.snapStep() })) |_| {
        if (profile.has3d and ed.is3d) {
            const tab = std.hash.Wyhash.hash(0, ed.doc.activePath());
            if (tab != ed.paste_sources.tab_hash) ed.paste_sources.sids.clearRetainingCapacity();
            ed.paste_sources.tab_hash = tab;
            ed.view3d.landSelection(.{ .ed = ed, .beside = ed.paste_sources.sids.items });
            ed.paste_sources.sids.appendSlice(ed.gpa, ed.doc.selection.items) catch |err| ed.report("paste", err);
        }
        ed.hierarchy.scroll_to = ed.doc.primary();
    } else |err| ed.report("paste", err);
}

pub fn endPainting(ed: *Editor) void {
    ed.stamp.stop(ed);
    ed.scatter.stop(ed);
    ed.tile_paint.stop(ed);
}

/// The pass of a 2D scene's render graph that runs `builtin:composite`, which holds the ambient light.
pub fn compositePass(ed: *Editor) ?usize {
    if (ed.is3d) return null;
    const h = ed.gx.graphHost() orelse return null;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, GraphPanel.effectOf(p), "builtin:composite")) return i;
    }
    return null;
}

/// Whether the Scene view of the active tab is drawn unlit: the Unlit switch of its kind of tab is on,
/// and a 2D scene's graph has a composite pass to switch the lighting off in.
pub fn sceneUnlit(ed: *Editor) bool {
    return ed.unlit.get(ed.doc.tabKind(ed.doc.active_tab)) and (ed.is3d or ed.compositePass() != null);
}

pub fn snapping(ed: *const Editor) bool {
    return ed.snap_always or ig.io().*.KeyCtrl or ig.io().*.KeySuper;
}

pub const PathDialog = enum { none, save_as, save_selection, open_scene };

pub fn askPath(ed: *Editor, which: PathDialog, sid: u32) void {
    ed.path_dialog = which;
    ed.path_open_request = true;
    ed.path_sid = sid;
    ed.save_as_rename_note[0] = 0;
    var tmp: [160]u8 = undefined;
    ed.assets.scan(ed);
    const suggestion: []const u8 = switch (which) {
        .save_as => ed.doc.activePath(),
        .save_selection => blk: {
            var nb: [96]u8 = undefined;
            const label: []const u8 = if (ed.doc.entity(sid)) |en| (if (ed.doc.world().get(scene.Name, en)) |nn| nn.str else "selection") else "selection";
            var n: usize = 0;
            for (label) |ch| {
                if (n == nb.len) break;
                nb[n] = if (std.ascii.isAlphanumeric(ch)) std.ascii.toLower(ch) else '_';
                n += 1;
            }
            if (!std.mem.eql(u8, label, nb[0..n])) fixed_text.printZ(&ed.save_as_rename_note, "The file name is \"{s}\", from the entity name \"{s}\": letters are lowercase and other characters become _.", .{ nb[0..n], label });
            break :blk std.mem.print(&tmp, "prefabs/{s}.scene", .{nb[0..n]}) catch "prefabs/selection.scene";
        },
        .open_scene => return,
        .none => "",
    };
    const l = @min(suggestion.len, ed.path_buf.len - 1);
    @memcpy(ed.path_buf[0..l], suggestion[0..l]);
    ed.path_buf[l] = 0;
}

/// The windows of the editor, in the order of the Window menu.
pub const Panel = enum {
    hierarchy,
    scene,
    game,
    inspector,
    assets,
    console,
    profiler,
    render_graph,
    animation_graph,
    animation_editor,
    skeleton_2d,
    sprite_sheet,
    tile_palette,
    bone_map,
    project_settings,

    pub fn title(p: Panel) [:0]const u8 {
        return switch (p) {
            .hierarchy => "Hierarchy",
            .scene => "Scene",
            .game => "Game",
            .inspector => "Inspector",
            .assets => "Assets",
            .console => "Console",
            .profiler => "Profiler",
            .render_graph => "Render Graph",
            .animation_graph => "Animation Graph",
            .animation_editor => "Animation Graph Editor",
            .skeleton_2d => "Skeleton 2D",
            .sprite_sheet => "Sprite Sheet",
            .tile_palette => "Tile Palette",
            .bone_map => "Bone Map",
            .project_settings => "Project Settings",
        };
    }

    /// The panels the first-run layout and View > Reset layout open. Project Settings starts closed.
    pub const open_at_first_run: std.EnumSet(Panel) = blk: {
        var open: std.EnumSet(Panel) = .full;
        open.remove(.project_settings);
        break :blk open;
    };

    /// A part of the first-run layout. `game` is the Scene view's part unless the views are split, and
    /// `below_inspector` is the Inspector's part in a build without 3D.
    pub const Home = enum { left, scene, game, inspector, below_inspector, bottom };

    /// Where the first-run layout and View > Reset layout dock the panel.
    pub fn home(p: Panel) Home {
        return switch (p) {
            .hierarchy => .left,
            .scene => .scene,
            .game => .game,
            .inspector => .inspector,
            .animation_graph => .below_inspector,
            .assets, .console, .profiler, .render_graph, .animation_editor, .skeleton_2d, .sprite_sheet, .tile_palette, .bone_map, .project_settings => .bottom,
        };
    }
};

/// Whether the build and the open scene have something for the panel to show.
pub fn panelAvailable(e: *Editor, p: Panel) bool {
    return switch (p) {
        .hierarchy, .scene, .game, .inspector, .assets, .console, .profiler, .render_graph, .project_settings => true,
        .animation_graph => profile.has3d,
        .animation_editor, .sprite_sheet => e.doc.world().resource(anim.Anim) != null,
        .skeleton_2d => e.doc.world().resource(skel2d.Assets) != null,
        .tile_palette => !e.is3d and TilePaint.present(e.doc.world()),
        .bone_map => blk: {
            if (comptime !profile.has3d) break :blk false;
            _ = e.doc.dataSets();
            break :blk e.doc.bonemap_set != null;
        },
    };
}

pub fn panelOpen(e: *Editor, p: Panel) bool {
    return e.panels.contains(p) and e.panelAvailable(p);
}

/// Begins the window of `panel` with a close button. Returns false, with no window left to end, when the
/// panel is closed, has nothing to show or is collapsed. Closing it with the button takes it out of
/// `panels` until the Window menu puts it back.
pub fn beginPanel(e: *Editor, o: struct { panel: Panel, title: ?[:0]const u8 = null, flags: c.ImGuiWindowFlags = 0 }) bool {
    if (!e.panelOpen(o.panel)) return false;
    var open = true;
    const shown = c.igBegin((o.title orelse o.panel.title()).ptr, &open, o.flags);
    if (!open) e.panels.remove(o.panel);
    if (!shown) c.igEnd();
    return shown;
}

/// Puts `path` first in the recent scenes and saves the list to `recent_path` when that is set.
pub fn rememberScene(e: *Editor, path: []const u8) void {
    e.recent.add(path);
    if (e.recent_path[0] != 0) e.recent.save(&e.recent_path);
}

pub fn setStatus(ed: *Editor, comptime fmt: []const u8, args: anytype) void {
    fixed_text.printZ(&ed.status, fmt, args);
}

pub fn report(ed: *Editor, what: []const u8, r: doc_mod.Error!void) void {
    r catch |err| {
        switch (err) {
            error.NotInEditMode => ed.console.warn("{s}: stop the game first", .{what}),
            error.NoTransform => ed.console.err("{s}: both entities need a Transform2D, or both a Transform3D", .{what}),
            error.Cycle => ed.console.err("{s}: an entity cannot go under itself or its own children", .{what}),
            error.PrefabRoot => ed.console.err("{s}: not for the root of a prefab file", .{what}),
            error.NotSavable => ed.console.err("{s}: the file cannot hold this (see the lines above)", .{what}),
            error.NoHierarchy => ed.console.err("{s}: the game does not register ChildOf", .{what}),
            error.NotSceneText => ed.console.warn("{s}: the clipboard does not hold entities copied from a scene", .{what}),
            error.NothingCopied => ed.console.warn("{s}: copy a component's values first", .{what}),
            else => ed.console.err("{s}: {s}", .{ what, @errorName(err) }),
        }
    };
}

pub fn world(ed: *Editor) *ecs.World {
    return ed.doc.world();
}

/// Adds the scene file `path` to the open scene as an instance. In a 2D scene it goes to `at`, or
/// where the Scene view looks. In a 3D scene it goes to `View3d.addPoint`.
pub fn addPrefab(ed: *Editor, path: []const u8, at: ?m.Vec2) void {
    if (profile.has3d and ed.is3d) return ed.view3d.add(.{ .ed = ed, .what = .prefab, .path = path, .at = ed.view3d.addPoint(ed) });
    if (ed.doc.instantiatePrefab(path, at orelse ed.viewport.cam.center)) |sid| {
        ed.hierarchy.scroll_to = sid;
        ed.console.info("added {s} as #{d}", .{ path, sid });
    } else |err| ed.report("add scene", err);
}

/// Adds an entity with a `Mesh3D` of the model file `path` (below the asset folder) to the open
/// scene, at `View3d.addPoint`. A 2D scene takes no model: the Console says so and nothing changes.
pub fn addModel(ed: *Editor, path: []const u8) void {
    if (profile.has3d and ed.is3d) return ed.view3d.add(.{ .ed = ed, .what = .model, .path = path, .at = ed.view3d.addPoint(ed) });
    ed.console.warn("{s}: a 2D scene takes no model, so nothing was added. Drop a model into a 3D scene", .{path});
}

/// Adds an entity with a `Sprite2D` of the image `path` (below the asset folder) to the open scene, at
/// `at` or where the Scene view looks. A 3D scene takes no sprite: the Console says so and nothing changes.
pub fn addSprite(ed: *Editor, path: []const u8, at: ?m.Vec2) void {
    if (profile.has3d and ed.is3d) return ed.console.warn("{s}: a 3D scene takes no sprite, so nothing was added. Drop an image into a 2D scene", .{path});
    if (ed.doc.createSprite(.{ .texture = path, .at = at orelse ed.viewport.cam.center })) |sid| {
        ed.hierarchy.scroll_to = sid;
        ed.console.info("added a sprite of {s} as #{d}", .{ path, sid });
    } else |err| switch (err) {
        error.LacksComponent => ed.console.err("{s}: the game registers no Sprite2D with a Transform2D, so the scene cannot hold a sprite", .{path}),
        else => ed.report("add sprite", err),
    }
}

/// Runs the game inside the editor window. Returns the exit code like `app.runGame`. The editor must
/// outlive the call, and the app loop keeps its address.
///
/// With `config.offscreen`, a session that a script or the editor check drives, or that
/// `config.ends_itself` ends, runs with no window, on Metal and Vulkan: an image stands in for a window
/// of `width` x `height` points, and screenshots read it. It has two pixels per point with
/// `config.high_dpi` and one without, whatever the display. A session that nothing would end says so
/// and opens a window.
pub fn run(e: *Editor, g: loop.Game, config: app.Config) u8 {
    e.app_run = g.run;
    e.game_input = g.input;
    e.game_high_dpi = config.high_dpi;
    e.unattended = e.scripted() or config.ends_itself;
    e.ignore_user_layout = e.unattended;
    const hooks: loop.EditorHooks = .{
        .ctx = e,
        .init = hookInit,
        .shutdown = hookShutdown,
        .exit = hookExit,
        .event = hookEvent,
        .pace = hookPace,
        .frame = hookFrame,
        .afterRender = hookAfterRender,
        .scripted = e.scripted(),
        .logger = .{ .func = console_mod.Console.sokolLog, .user_data = &e.console },
        .clipboard_bytes = system_clipboard_bytes,
    };
    e.gx.editor_mode = true;
    var cfg = config;
    cfg.headless = false;
    cfg.lockstep = false;
    const k: i32 = if (cfg.high_dpi) offscreen_pixels_per_point else 1;
    cfg.shot_size = if (cfg.offscreen) .{ .w = cfg.width * k, .h = cfg.height * k } else null;
    cfg.loading_frame = false;
    return g.start(.{ .cfg = cfg, .editor = hooks });
}

const offscreen_pixels_per_point = 2;

fn scripted(e: *const Editor) bool {
    return Check.enabled() or e.opts.script != .none or e.opts.script3 != null;
}

fn self(ctx: *anyopaque) *Editor {
    return @ptrCast(@alignCast(ctx));
}

fn hookInit(ctx: *anyopaque) void {
    const e = self(ctx);
    e.gx.postFrame = postFrame;
    e.gx.post_ctx = e;
    e.gx.shot_format = e.gx.windowFormat();
    sokol.imgui.setup(.{ .max_vertices = ui_vertices, .logger = .{ .func = sokol.log.func } });

    const io = ig.io();
    io.*.ConfigFlags |= c.ImGuiConfigFlags_DockingEnable | c.ImGuiConfigFlags_NavEnableKeyboard;
    // The 3D Scene view has no widget to hold a drag, so a window moves by its title bar only.
    io.*.ConfigWindowsMoveFromTitleBarOnly = true;
    var pb: [512]u8 = undefined;
    const path = fileio.userPath(.{ .buf = &pb, .app = e.app_run.?.app_name, .name = "imgui.ini" });
    const n = @min(path.len, e.ini_path.len - 1);
    @memcpy(e.ini_path[0..n], path[0..n]);
    e.ini_path[n] = 0;
    io.*.IniFilename = if (e.ignore_user_layout) null else &e.ini_path;
    if (!e.ignore_user_layout) {
        const recent = fileio.userPath(.{ .buf = &e.recent_path, .app = e.app_run.?.app_name, .name = "recent_scenes.txt" });
        e.recent.load(recent);
    }
    styleUp();

    e.doc = doc_mod.Doc.init(e.gpa, e.opts.boundHost(), .{
        .scene_path = e.opts.scene_path,
        .source_dir = e.opts.source_dir,
        .new_entity_components = e.opts.new_entity_components,
        .console = &e.console,
    });
    e.assets.scan(e);
    e.project_settings.sync(e);
    if (!e.ignore_user_layout and e.opts.source_dir.len > 0) {
        e.workspace.keepIn(e.opts.source_dir);
        e.workspace.restore(e);
    }
    if (e.opts.select.len > 0) e.selectNamed(e.opts.select);
    e.console.info("editor: {s}/{s}, layout in {s}", .{ e.opts.source_dir, e.opts.scene_path, path });
    if (Check.enabled()) e.check = Check.create(.{ .gpa = e.gpa, .app_name = e.app_run.?.app_name }) catch |err| @panic(@errorName(err));
}

fn hookShutdown(ctx: *anyopaque) void {
    const e = self(ctx);
    e.workspace.save(e);
    e.workspace.deinit(e.gpa);
    if (e.check) |ck| ck.destroy();
    e.check = null;
    sokol.imgui.shutdown();
    e.anim_editor.reset();
    e.skel2d_editor.reset();
    e.sheet_editor.reset();
    e.project_settings.reset();
    if (comptime profile.has3d) e.bonemap_editor.reset();
    e.doc.deinit();
    e.assets.deinit(e.gpa);
    e.tabs.deinit(e.gpa);
    e.view3d.hits.deinit(e.gpa);
    e.view3d.gz_rest.deinit(e.gpa);
    e.view3d.alt_copy_sources.deinit(e.gpa);
    e.scatter.deinit(e.gpa);
    e.tile_paint.stop(e);
    e.paste_sources.sids.deinit(e.gpa);
    e.viewport.dragged.deinit(e.gpa);
    e.items.deinit(e.gpa);
}

fn hookExit(ctx: *anyopaque) void {
    const e = self(ctx);
    e.restart.replaceProcess(e.gpa, e.opts.restart_args);
    e.restart.deinit(e.gpa);
}

/// Sets the editor's colours and sizes on the current Dear ImGui context.
pub fn styleUp() void {
    c.igStyleColorsDark(null);
    const st = c.igGetStyle();
    st.*.DockingSeparatorSize = 8;
    st.*.WindowRounding = 0;
    st.*.FrameRounding = 3;
    st.*.TabRounding = 3;
    st.*.ScrollbarRounding = 3;
    st.*.WindowBorderSize = 1;
    st.*.FramePadding = ig.v2(5, 3);
    st.*.ItemSpacing = ig.v2(6, 4);
}

pub fn hookPace(ctx: *anyopaque) loop.Pace {
    const e = self(ctx);
    const step = e.step_request and e.doc.mode == .paused;
    e.step_request = false;
    return .{ .running = e.doc.mode == .playing, .scale = e.time_scale, .step = step };
}

/// Ends the edit in progress as one undo step, once per frame before the panels are drawn. It
/// waits while a widget is held, or a drag, the gizmo or a keyboard transform of the Scene view runs.
pub fn closeIdleEdit(e: *Editor) void {
    if (c.igIsAnyItemActive() or e.viewport.drag != null or e.viewport.resize != null or e.view3d.resize != null or e.view3d.gz.active or e.key_transform.on()) return;
    e.report("edit", e.doc.closeEdit());
}

/// Decides which side has the keyboard. The game has it while it plays, until a click outside the Game
/// view gives it to the editor. A click in the Game view, Play and Resume give it back. A text field of
/// the editor that has the focus keeps the keyboard. On a change the side that loses the keyboard sees
/// every held key let go.
pub fn syncKeyboard(e: *Editor) void {
    if (e.doc.mode != .playing) e.keys_to_editor = false;
    const to_game = e.doc.mode == .playing and !e.keys_to_editor and !ig.io().*.WantTextInput;
    if (to_game == e.game_keys) return;
    e.game_keys = to_game;
    if (to_game) return c.ImGuiIO_ClearInputKeys(ig.io());
    const in = e.game_input orelse return;
    for (in.keys_down, 0..) |down, i| {
        if (down) in.release(.{ .key = @fromBackingInt(@as(i32, @intCast(i))) });
    }
}

/// Takes one window event. While the game has the keyboard (`syncKeyboard`), the editor sees no key and
/// no typed character, so no shortcut runs and the keyboard focus of its panels does not move; otherwise
/// the game sees none. Returns true when the game must not get the event.
pub fn hookEvent(ctx: *anyopaque, ev: *const sapp.Event) bool {
    const e = self(ctx);
    const t = ev.type;
    if (t == .MOUSE_DOWN and e.doc.mode == .playing) e.keys_to_editor = !e.viewport.game.hovered;
    e.syncKeyboard();
    const is_key = t == .KEY_DOWN or t == .KEY_UP or t == .CHAR or t == .CLIPBOARD_PASTED;
    if (is_key and e.game_keys) return false;
    _ = sokol.imgui.handleEvent(ev.*);
    if (t == .QUIT_REQUESTED and !e.unsaved.proceed(e, .quit)) sapp.cancelQuit();
    if (is_key) return true;
    const is_pointer = t == .MOUSE_DOWN or t == .MOUSE_UP or t == .MOUSE_MOVE or t == .MOUSE_SCROLL or t == .MOUSE_ENTER or t == .MOUSE_LEAVE;
    if (!is_pointer) return false;
    if (e.doc.mode != .playing) return true;
    return (t == .MOUSE_DOWN or t == .MOUSE_SCROLL) and !e.viewport.game.hovered;
}

fn hookAfterRender(ctx: *anyopaque) void {
    const e = self(ctx);
    e.doc.previewAnimatorsEnd();
    if (comptime profile.has3d) context.attach3D(e.doc.context, e.gx);
    const cx = e.doc.context orelse return;
    cx.draw(e.run_assets, e.opts.boundHost(), e.gx.layer(e.opts.world_layer));
}

fn hookFrame(ctx: *anyopaque, dt: f64) void {
    const e = self(ctx);
    const window = e.gx.windowSize();
    sokol.imgui.newFrame(.{
        .width = window.w,
        .height = window.h,
        .delta_time = dt,
        .dpi_scale = e.gx.windowScale(),
    });
    if (comptime profile.has3d) View3d.beginFrame();
    e.frame_no += 1;
    e.viewport.cam.step(&e.viewport.cam_move, @floatCast(dt));
    e.view3d.cam_move.step(&e.view3d.cam, @floatCast(dt));
    e.tabs.applyRequests(e);
    e.unsaved.draw(e);
    e.navigation.applyRequests(e);
    if (e.check) |ck| ck.step(e);
    e.runScript();
    e.runScript3();
    e.syncKeyboard();
    if (e.freeze_preview) e.gx.frame_dt = 0;
    e.closeIdleEdit();
    e.report("edit systems", e.doc.updateEdit(@floatCast(dt)));
    e.doc.forgetShapes();
    e.report("list", e.doc.list(&e.items));
    e.is3d = profile.has3d and scene3.is3d(&e.doc, e.items.items);
    e.reportLoad();
    e.shortcuts();
    e.mainMenu();
    e.pathDialog();
    e.new_component.draw(e);
    e.restart.draw(e);
    e.dockHost();

    e.hierarchy.draw(e);
    e.viewport.sceneView(e);
    e.viewport.gameView(e);
    e.inspector.draw(e);
    e.assets.sync(.{ .ed = e, .dt = dt });
    e.assets.draw(e);
    e.assets.stylePanel(e);
    e.console_panel.draw(e);
    profiler_panel.draw(e, if (e.app_run) |r| r.profiler else null);
    e.graph_panel.draw(e);
    e.anim_debug.draw(e);
    e.anim_editor.draw(e);
    e.skel2d_editor.draw(e);
    e.sheet_editor.draw(e);
    e.tile_paint.draw(e);
    e.project_settings.draw(e);
    if (comptime profile.has3d) e.bonemap_editor.draw(e);
    e.doc.previewAnimators(if (e.freeze_preview) 0 else dt);
    if (e.doc.mode == .edit) {
        transform.propagateAll(e.doc.world());
        if (comptime profile.has3d) render3d_line.update(e.doc.world());
    }
    e.workspace.autosave(e, dt);
}

const script_start: u32 = 130;

fn runScript(e: *Editor) void {
    const hook = e.opts.script.active() orelse return;
    var session = Session{ .ed = e };
    hook.step(hook.ctx, &session, e.frame_no);
}

fn runScript3(e: *Editor) void {
    if (comptime !profile.has3d) return;
    const sc = e.opts.script3 orelse return;
    var pb: [600]u8 = undefined;
    if (e.frame_no < script_start) return;
    if (sc.context_file) |file| return e.runContextScript3(sc.dir, file);
    switch (e.frame_no - script_start) {
        5 => c.igSetWindowFocusStr("Scene"),
        10 => {
            e.show_grid = false;
            e.show_outlines = false;
            e.doc.select(null);
        },
        60 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_normal.png", .{sc.dir}) catch return),
        65 => {
            e.doc.select(sc.select);
            e.hierarchy.scroll_to = sc.select;
            e.scene_tool = .translate;
            e.viewport.frameSelected(e);
            e.view3d.cam_move.finish(&e.view3d.cam);
        },
        100 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_translate.png", .{sc.dir}) catch return),
        105 => e.scene_tool = .rotate,
        140 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_rotate.png", .{sc.dir}) catch return),
        145 => e.scene_tool = .scale,
        180 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_scale.png", .{sc.dir}) catch return),
        185 => {
            e.scene_tool = .translate;
            e.show_grid = true;
            e.show_outlines = true;
            if (sc.light != 0) e.doc.select(sc.light);
            const pv = e.view3d.cam.pivot();
            e.view3d.cam.dist = 14;
            e.view3d.cam.eye = pv.sub(e.view3d.cam.forward().scale(e.view3d.cam.dist));
        },
        225 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_overlays.png", .{sc.dir}) catch return),
        230 => c.igSetWindowFocusStr("Game"),
        260 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_overlays_on.png", .{sc.dir}) catch return),
        265 => {
            e.show_grid = false;
            e.show_outlines = false;
        },
        295 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_overlays_off.png", .{sc.dir}) catch return),
        320 => if (e.app_run) |r| r.requestQuit(0),
        else => {},
    }
}

fn runContextScript3(e: *Editor, dir: []const u8, file: []const u8) void {
    var pb: [600]u8 = undefined;
    switch (e.frame_no - script_start) {
        5 => c.igSetWindowFocusStr("Scene"),
        10 => {
            e.doc.setContextOn(.{ .on = false });
            e.tabs.open(e, file);
        },
        20 => {
            e.show_grid = false;
            e.view3d.cam.dist = 16;
            e.view3d.cam.eye = e.view3d.cam.pivot().sub(e.view3d.cam.forward().scale(e.view3d.cam.dist));
        },
        70 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_context_off.png", .{dir}) catch return),
        75 => e.doc.setContextOn(.{ .on = true }),
        125 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_context_on.png", .{dir}) catch return),
        130 => c.igSetWindowFocusStr("Game"),
        165 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_context_on.png", .{dir}) catch return),
        170 => e.doc.setContextOn(.{ .on = false }),
        205 => e.gx.requestScreenshot(std.mem.print(&pb, "{s}/editor3d_game_context_off.png", .{dir}) catch return),
        230 => if (e.app_run) |r| r.requestQuit(0),
        else => {},
    }
}

fn reportLoad(e: *Editor) void {
    const loaded = e.doc.refs().loaded;
    const id = @intFromPtr(loaded.entities.ptr) ^ loaded.entities.len;
    if (id == e.last_load_id) return;
    e.last_load_id = id;
    for (loaded.warnings) |w| e.console.add(.warn, w);
}

pub fn shortcuts(e: *Editor) void {
    const io = ig.io();
    if (io.*.WantTextInput) return;
    if (e.key_transform.on()) return e.key_transform.keyboard(e);
    const d = &e.doc;
    if (keys.Shortcut.redo.pressed() or keys.Shortcut.redo_alt.pressed()) {
        e.report("redo", d.redo());
    } else if (keys.Shortcut.undo.pressed()) {
        e.report("undo", d.undo());
    }
    if (keys.Shortcut.save.pressed()) e.saveScene();
    if (keys.Shortcut.open.pressed() and d.editable()) e.askPath(.open_scene, 0);
    if (keys.Shortcut.restart.pressed()) e.restart.request(e);
    if (keys.Shortcut.frame.pressed()) e.viewport.frameSelected(e);
    if (keys.Shortcut.frame_all.pressed()) e.viewport.frameAll(e);
    if (d.editable() and keys.Shortcut.select_tool.pressed()) e.endPainting();
    if (d.editable() and !e.view3d.flying and !io.*.KeyCtrl and !io.*.KeySuper and !io.*.KeyAlt) {
        inline for (.{ keys.Shortcut.move, keys.Shortcut.rotate, keys.Shortcut.scale }, .{ .translate, .rotate, .scale }) |key, op| {
            if (key.pressed()) e.key_transform.begin(e, op);
        }
        if (e.key_transform.on()) return;
        if (e.is3d and c.igIsKeyPressed(c.ImGuiKey_X)) e.view3d.gizmo_world = !e.view3d.gizmo_world;
        if (e.is3d and e.stamp.path() != null and keys.Shortcut.stamp_turn.pressed()) e.stamp.turns +%= 1;
        if (!e.is3d and TilePaint.present(d.world())) {
            for (std.enums.values(TilePaint.Tool)) |tool| {
                if (tool == .fill and e.tile_paint.tool == null) continue;
                if (tool.shortcut().pressed()) e.tile_paint.use(.{ .ed = e, .tool = tool });
            }
            if (e.tile_paint.tool != null) {
                if (keys.Shortcut.tile_flip.pressed()) e.tile_paint.orient = e.tile_paint.orient.flipped();
                if (keys.Shortcut.tile_turn.pressed()) e.tile_paint.orient = e.tile_paint.orient.turned();
            }
        }
    }
    if (keys.Shortcut.select_all.pressed()) e.report("select all", d.selectAll());
    if (d.editable()) {
        if (keys.Shortcut.cut.pressed() and d.primary() != null) e.copySelection(.{ .cut = true });
        if (keys.Shortcut.copy.pressed() and d.primary() != null) e.copySelection(.{});
        if (keys.Shortcut.paste.pressed()) e.paste();
        if (keys.Shortcut.duplicate.pressed()) e.hierarchy.duplicateSelection(e);
        if (keys.Shortcut.delete.pressed() or c.igIsKeyPressed(c.ImGuiKey_Backspace)) e.report("delete", d.deleteEntities(d.selection.items));
        if (keys.Shortcut.rename.pressed()) {
            if (d.primary()) |sel| {
                if (d.entity(sel)) |ent| e.hierarchy.beginRename(d.world(), ent, sel);
            }
        }
    }
}

fn saveScene(e: *Editor) void {
    e.report("save", e.doc.save());
}

const MenuItem = struct { label: [:0]const u8, shortcut: ?keys.Shortcut = null, enabled: bool = true };

fn menuItem(e: *Editor, o: MenuItem) bool {
    var sb: [32]u8 = undefined;
    const text: [*c]const u8 = if (o.shortcut) |sc| sc.label(&sb).ptr else null;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    const hit = c.igMenuItemEx(o.label.ptr, text, false, o.enabled);
    e.menu_marks.mark("{s}", .{o.label});
    return hit;
}

fn beginMenu(e: *Editor, label: [:0]const u8) bool {
    const open = c.igBeginMenu(label.ptr);
    e.menu_marks.mark("{s}", .{label});
    return open;
}

pub fn mainMenu(e: *Editor) void {
    e.menu_marks.begin();
    if (!c.igBeginMainMenuBar()) return;
    defer c.igEndMainMenuBar();
    const d = &e.doc;
    if (e.beginMenu("File")) {
        if (e.menuItem(.{ .label = "New scene", .enabled = d.editable() })) e.tabs.requestNew();
        if (e.menuItem(.{ .label = "Open...", .shortcut = .open, .enabled = d.editable() })) e.askPath(.open_scene, 0);
        if (e.beginMenu("Open recent")) {
            for (0..e.recent.n) |i| {
                var lb: [Recent.path_max + 8]u8 = undefined;
                const label = ig.labelf(&lb, "{s}", .{e.recent.at(i)});
                if (e.menuItem(.{ .label = label, .enabled = d.editable() })) e.tabs.request(e, e.recent.at(i));
            }
            if (e.recent.n == 0) _ = e.menuItem(.{ .label = "(none)", .enabled = false });
            c.igEndMenu();
        }
        c.igSeparator();
        if (e.menuItem(.{ .label = "Save", .shortcut = .save, .enabled = d.editable() })) e.saveScene();
        if (e.menuItem(.{ .label = "Save as...", .enabled = d.editable() and !d.isPrefabTab() })) e.askPath(.save_as, 0);
        if (e.menuItem(.{ .label = "Save selection as scene...", .enabled = d.editable() and d.primary() != null })) e.askPath(.save_selection, d.primary().?);
        c.igSeparator();
        if (e.menuItem(.{ .label = "Rescan assets" })) e.assets.scan(e);
        if (e.menuItem(.{ .label = "Reload files from disk", .enabled = d.editable() })) e.report("reload files", d.reloadFiles());
        c.igSeparator();
        if (e.menuItem(.{ .label = "New component...", .enabled = d.editable() and e.opts.game_root.len > 0 })) e.new_component.open(.component);
        if (e.menuItem(.{ .label = "New action...", .enabled = d.editable() and e.opts.game_root.len > 0 })) e.new_component.open(.action);
        if (e.menuItem(.{ .label = "Rebuild and restart", .shortcut = .restart, .enabled = e.restart.spec != null and !e.restart.building() })) e.restart.request(e);
        c.igEndMenu();
    }
    if (e.beginMenu("Edit")) {
        var ub: [96]u8 = undefined;
        var rb: [96]u8 = undefined;
        const ul = ig.labelf(&ub, "Undo {s}", .{d.undoLabel() orelse ""});
        const rl = ig.labelf(&rb, "Redo {s}", .{d.redoLabel() orelse ""});
        if (e.menuItem(.{ .label = ul, .shortcut = .undo, .enabled = d.canUndo() })) e.report("undo", d.undo());
        if (e.menuItem(.{ .label = rl, .shortcut = .redo, .enabled = d.canRedo() })) e.report("redo", d.redo());
        c.igSeparator();
        if (e.menuItem(.{ .label = "Select all", .shortcut = .select_all })) e.report("select all", d.selectAll());
        if (e.menuItem(.{ .label = "Cut", .shortcut = .cut, .enabled = d.editable() and d.primary() != null })) e.copySelection(.{ .cut = true });
        if (e.menuItem(.{ .label = "Copy", .shortcut = .copy, .enabled = d.editable() and d.primary() != null })) e.copySelection(.{});
        if (e.menuItem(.{ .label = "Paste", .shortcut = .paste, .enabled = d.editable() })) e.paste();
        if (e.menuItem(.{ .label = "Duplicate", .shortcut = .duplicate, .enabled = d.editable() and d.primary() != null })) e.hierarchy.duplicateSelection(e);
        if (e.menuItem(.{ .label = "Delete", .shortcut = .delete, .enabled = d.editable() and d.primary() != null })) e.report("delete", d.deleteEntities(d.selection.items));
        e.navigation.menuItem(e);
        c.igEndMenu();
    }
    if (Assets.builtin_meshes.len > 0 and e.beginMenu("Add")) {
        const in3d = profile.has3d and e.is3d;
        for (Assets.builtin_meshes) |name| {
            var lb: [32]u8 = undefined;
            const label = ig.labelf(&lb, "{s}", .{name["builtin:".len..]});
            lb[0] = std.ascii.toUpper(lb[0]);
            if (e.menuItem(.{ .label = label, .enabled = d.editable() and in3d })) e.addModel(name);
            if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(if (in3d) "Adds an entity with a Mesh3D of this builtin mesh where the Scene view looks" else "A 2D scene takes no model. Open a 3D scene to add it.");
        }
        c.igEndMenu();
    }
    if (e.beginMenu("View")) {
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        _ = c.igMenuItemBoolPtr("Grid", null, &e.show_grid, true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        _ = c.igMenuItemBoolPtr("Outlines", null, &e.show_outlines, true);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        _ = c.igMenuItemBoolPtr("Preview", null, &e.camera_preview.on, true);
        e.menu_marks.mark("Preview", .{});
        if (e.beginMenu("Preview camera")) {
            e.camera_preview.rows(e);
            c.igEndMenu();
        }
        const align_refusal = e.camera_preview.alignRefusal(e);
        if (e.menuItem(.{ .label = "Align camera to view", .enabled = align_refusal == null })) e.report("align to view", e.camera_preview.alignToView(e));
        if (align_refusal) |why| {
            if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip(why.ptr);
        }
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (debug.compiled and Navigation.present(e.doc.world(), e.is3d)) _ = c.igMenuItemBoolPtr("Navigation mesh", null, &e.navigation.show, true);
        if (e.menuItem(.{ .label = "Frame selection", .shortcut = .frame, .enabled = d.primary() != null })) e.viewport.frameSelected(e);
        if (e.menuItem(.{ .label = "Frame all", .shortcut = .frame_all })) e.viewport.frameAll(e);
        c.igSeparator();
        if (e.menuItem(.{ .label = "Reset layout" })) e.reset_layout = true;
        c.igEndMenu();
    }
    if (e.beginMenu("Window")) {
        for (std.enums.values(Panel)) |p| {
            var on = e.panels.contains(p);
            const hit = c.igMenuItemBoolPtr(p.title().ptr, null, &on, e.panelAvailable(p));
            e.menu_marks.mark("{s}", .{p.title()});
            if (hit) e.panels.setPresent(p, on);
        }
        c.igEndMenu();
    }
}

pub fn pathDialog(e: *Editor) void {
    if (e.path_dialog == .none) return;
    const title: [:0]const u8 = switch (e.path_dialog) {
        .save_as => "Save scene as",
        .save_selection => "Save selection as scene",
        .open_scene => "Open scene",
        .none => "",
    };
    if (e.path_open_request) {
        _ = c.igOpenPopup(title.ptr, 0);
        e.path_open_request = false;
    }
    if (!c.igBeginPopupModal(title.ptr, null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        if (!e.path_open_request) e.path_dialog = .none;
        return;
    }
    defer c.igEndPopup();
    if (e.path_dialog == .open_scene) {
        c.igTextUnformatted("Scene below the source folder");
        if (e.assets.listPicker(.{ .ed = e, .list = e.assets.collect(e, .scenes), .hint = &.{}, .current = e.doc.activePath(), .pictures = .scene, .open_dialog = true, .marks = &e.menu_marks })) |picked| {
            e.tabs.request(e, picked);
            e.path_dialog = .none;
            c.igCloseCurrentPopup();
            return;
        }
        if (c.igButton("Cancel")) {
            e.path_dialog = .none;
            c.igCloseCurrentPopup();
        }
        return;
    }
    c.igTextUnformatted("File below the source folder, ending in " ++ data_files.scene);
    c.igSetNextItemWidth(360);
    if (c.igIsWindowAppearing()) c.igSetKeyboardFocusHere();
    const enter = c.igInputText("##path", &e.path_buf, e.path_buf.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
    e.menu_marks.mark("save_path", .{});
    const typed = std.mem.sliceTo(&e.path_buf, 0);
    var full_buf: [172]u8 = undefined;
    const added = !std.mem.endsWith(u8, typed, data_files.scene);
    const path = if (added) std.mem.print(&full_buf, "{s}" ++ data_files.scene, .{typed}) catch typed else typed;
    if (e.save_as_rename_note[0] != 0) ig.textColoredf(dim_note, "{s}", .{std.mem.sliceTo(&e.save_as_rename_note, 0)});
    if (added and typed.len > 0) {
        ig.textColoredf(dim_note, "The file is saved as {s}: " ++ data_files.scene ++ " is added.", .{path});
        e.menu_marks.mark("save_added", .{});
    }
    var exists = false;
    if (typed.len > 0) {
        var pb: [1024]u8 = undefined;
        const same = e.path_dialog == .save_as and std.mem.eql(u8, path, e.doc.activePath());
        exists = !same and if (e.doc.sourcePath(&pb, path)) |full| fileio.exists(full) else |_| false;
    }
    if (exists) {
        ig.textColoredf(warn_note, "{s} exists and is overwritten.", .{path});
        e.menu_marks.mark("save_overwrite", .{});
    }
    if (c.igBeginChild("##folders", ig.v2(360, 120), c.ImGuiChildFlags_Borders, 0)) {
        var picked: ?[]const u8 = null;
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (c.igSelectableEx("(source folder)", false, 0, ig.v2(0, 0))) picked = "";
        e.menu_marks.mark("save_folder:", .{});
        for (e.assets.collect(e, .folders)) |dir| {
            var lb: [300]u8 = undefined;
            // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
            if (c.igSelectableEx(ig.labelf(&lb, "{s}/", .{dir}).ptr, false, 0, ig.v2(0, 0))) picked = dir;
            e.menu_marks.mark("save_folder:{s}", .{dir});
        }
        if (picked) |dir| {
            var name_buf: [160]u8 = undefined;
            const base = std.Io.Dir.path.basename(typed);
            @memcpy(name_buf[0..base.len], base);
            if (dir.len == 0) fixed_text.printZ(&e.path_buf, "{s}", .{name_buf[0..base.len]}) else fixed_text.printZ(&e.path_buf, "{s}/{s}", .{ dir, name_buf[0..base.len] });
        }
    }
    c.igEndChild();
    const ok = c.igButton(if (exists) "Overwrite" else "Save") or enter;
    e.menu_marks.mark("save_ok", .{});
    c.igSameLine();
    const cancel = c.igButton("Cancel");
    if (ok) {
        if (added) e.console.info("{s}: saved as {s}, " ++ data_files.scene ++ " added", .{ typed, path });
        switch (e.path_dialog) {
            .save_as => e.report("save as", e.doc.saveAs(path)),
            .save_selection => {
                if (e.doc.saveSelectionAsScene(.{ .ids = e.doc.selectionWith(&.{e.path_sid}), .path = path })) |sid| e.hierarchy.scroll_to = sid else |err| e.report("save selection as scene", err);
            },
            .open_scene, .none => {},
        }
        e.path_dialog = .none;
        c.igCloseCurrentPopup();
    } else if (cancel) {
        e.path_dialog = .none;
        c.igCloseCurrentPopup();
    }
}

const dim_note = ig.v4(0.7, 0.7, 0.75, 1);
const warn_note = ig.v4(1, 0.82, 0.35, 1);

pub fn toolbar(e: *Editor) void {
    const d = &e.doc;
    c.igSetCursorPos(ig.v2(8, 6));
    switch (d.mode) {
        .edit => {
            if (c.igButton("  Play  ")) e.report("play", d.play());
        },
        .playing, .paused => {
            if (c.igButton("  Stop  ")) d.stop();
            c.igSameLine();
            const toggle_label = if (d.mode == .paused) " Resume " else " Pause ";
            if (c.igButton(toggle_label)) d.setPaused(.{ .paused = d.mode == .playing });
            c.igSameLine();
            c.igBeginDisabled(d.mode != .paused);
            if (e.menu_marks.button("step", .{}, " Step ")) e.step_request = true;
            c.igEndDisabled();
            if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) c.igSetTooltip("Pause, then run exactly one tick of the game per press.");
        },
    }
    c.igSameLine();
    c.igSetNextItemWidth(64);
    _ = c.igDragFloatEx("##time_scale", &e.time_scale, 0.01, 0.05, 8, "%.2fx", c.ImGuiSliderFlags_AlwaysClamp);
    e.menu_marks.mark("time_scale", .{});
    if (c.igIsItemHovered(0)) c.igSetTooltip("Speed of the game while it plays, as a multiple of real time. 1 is normal.");
    c.igSameLine();
    c.igTextUnformatted("|");
    c.igSameLine();
    const stamped = e.stamp.path();
    const painting = stamped != null or e.scatter.on() or e.tile_paint.tool != null;
    const tools = [3]struct { op: gizmo.Op, key: keys.Shortcut, label: [:0]const u8, name: []const u8, tip2d: []const u8 }{
        .{ .op = .translate, .key = .move, .label = "Move##gizmo_move", .name = "Move", .tip2d = ". Drag an arrow to move along one axis, or the entity to move freely. Snap uses the grid step." },
        .{ .op = .rotate, .key = .rotate, .label = "Rotate##gizmo_rotate", .name = "Rotate", .tip2d = std.fmt.comptimePrint(". Drag the ring. Snap turns in steps of {d} degrees.", .{handles2d.snap_rotate_deg}) },
        .{ .op = .scale, .key = .scale, .label = "Scale##gizmo_scale", .name = "Scale", .tip2d = std.fmt.comptimePrint(". Drag a bar to scale along one axis, or the centre square to scale both. Snap scales in steps of {d}.", .{handles2d.snap_scale_step}) },
    };
    c.igBeginDisabled(!d.editable());
    for (tools) |t| {
        const on = e.scene_tool == t.op and !painting;
        if (on) c.igPushStyleColor(c.ImGuiCol_Button, c.igGetColorU32(c.ImGuiCol_ButtonActive));
        if (c.igButton(t.label.ptr)) {
            e.scene_tool = t.op;
            e.endPainting();
        }
        if (on) c.igPopStyleColor();
        if (c.igIsItemHovered(0)) {
            var kb: [32]u8 = undefined;
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}{s}\n{s} over the Scene view starts it from the pointer, without the handles.", .{ t.name, if (e.is3d) "" else t.tip2d, t.key.label(&kb) }).ptr);
        }
        c.igSameLine();
    }
    c.igEndDisabled();
    if (profile.has3d and e.is3d) {
        const space_label = if (e.view3d.gizmo_world) "Global##gizmo_space" else "Local##gizmo_space";
        if (c.igButton(space_label)) e.view3d.gizmo_world = !e.view3d.gizmo_world;
        if (c.igIsItemHovered(0)) c.igSetTooltip("Gizmo axes follow the world or the entity (X). Hold the primary modifier to snap.");
        c.igSameLine();
        _ = c.igCheckbox("Grid##grid3", &e.show_grid);
        c.igSameLine();
        c.igSetNextItemWidth(70);
        _ = c.igDragFloatEx("##grid3_step", &e.view3d.grid, 0.05, View3d.grid_min, View3d.grid_max, "%.2f m", c.ImGuiSliderFlags_AlwaysClamp);
        e.menu_marks.mark("grid3_step", .{});
        if (c.igIsItemHovered(0)) c.igSetTooltip("Grid step in metres. The gizmo moves by it while it snaps, and a stamp cell is rounded to it when a prefab is picked.");
        c.igSameLine();
        _ = c.igCheckbox("Surface##snap_surface", &e.view3d.surface_snap);
        if (c.igIsItemHovered(0)) c.igSetTooltip("A dropped, added, pasted, duplicated or moved entity goes onto the model below it.");
        c.igSameLine();
        _ = c.igCheckbox("Align##snap_align", &e.view3d.surface_align);
        if (c.igIsItemHovered(0)) c.igSetTooltip("With Surface on, the up axis of the entity follows the slope it stands on.");
    } else {
        _ = c.igCheckbox("Grid", &e.show_grid);
        c.igSameLine();
        c.igSetNextItemWidth(70);
        _ = c.igDragFloatEx("##grid", &e.grid, 1, 1, 512, "%.0f", 0);
        if (c.igIsItemHovered(0)) c.igSetTooltip("Grid step in world units. Hold the primary modifier while dragging to snap to it.");
    }
    c.igSameLine();
    _ = c.igCheckbox("Snap", &e.snap_always);
    c.igSameLine();
    _ = c.igCheckbox("Outlines", &e.show_outlines);
    const composite = e.compositePass();
    if (composite) |i| ambient: {
        const h = e.gx.graphHost().?;
        var nm: [128]u8 = undefined;
        const full = std.mem.print(&nm, "{s}.modulate", .{h.parsed.graph.passes[i].name}) catch break :ambient;
        const at = h.plan.uniformIndex(full) orelse break :ambient;
        var amb: [4]f32 = undefined;
        const got = h.plan.getUniform(h.reg.slice(), at, &amb) catch break :ambient;
        if (got.len != 4) break :ambient;
        c.igSameLine();
        const changed = c.igColorEdit3("Ambient", &amb, c.ImGuiColorEditFlags_NoInputs);
        e.menu_marks.mark("ambient", .{});
        if (changed) e.report("ambient", d.setGraphConstant(.{ .pass = i, .field = "modulate", .value = &amb, .merge = true, .label = "Edit ambient" }));
        if (c.igIsItemHovered(0)) {
            var kb: [32]u8 = undefined;
            var tb: [200]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "The ambient light of the render graph: sprites show as albedo * (ambient + lights). It is kept in the graph file, and {s} saves it.", .{keys.Shortcut.save.label(&kb)}).ptr);
        }
    }
    if (e.is3d or composite != null) {
        c.igSameLine();
        _ = c.igCheckbox("Unlit", e.unlit.getPtr(d.tabKind(d.active_tab)));
        e.menu_marks.mark("unlit", .{});
        if (c.igIsItemHovered(0)) c.igSetTooltip("Draws the Scene view without lighting: sprites show their texture colours and meshes their base colour. The Game view keeps the lighting. Prefab tabs start with it on.");
    }
    if (comptime debug.compiled) {
        if (debug.Shapes.of(e.doc.world())) |s| {
            c.igSameLine();
            _ = c.igCheckbox("Debug", &s.enabled);
            if (c.igIsItemHovered(0)) c.igSetTooltip("Debug shapes of the game and its modules (enginex.debug), in the Scene and Game views.");
        }
        if (Navigation.present(e.doc.world(), e.is3d)) {
            c.igSameLine();
            _ = c.igCheckbox("Nav mesh", &e.navigation.show);
            if (c.igIsItemHovered(0)) c.igSetTooltip("The polygons of the navigation mesh, in the Scene view only. A selected NavAgent3D shows its path with or without it.");
        }
    }
    c.igSameLine();
    _ = c.igCheckbox("Preview", &e.camera_preview.on);
    e.menu_marks.mark("preview", .{});
    if (c.igIsItemHovered(0)) c.igSetTooltip("Draws the Scene view from the camera picked beside this box, as the game draws it, while you go on editing. Moving the view turns it off.");
    c.igSameLine();
    e.camera_preview.picker(e);
    c.igSameLine();
    c.igTextUnformatted("|");
    c.igSameLine();
    var kb: [32]u8 = undefined;
    const select_key = keys.Shortcut.select_tool.label(&kb);
    c.igBeginDisabled(!d.editable());
    if (!painting) c.igPushStyleColor(c.ImGuiCol_Button, c.igGetColorU32(c.ImGuiCol_ButtonActive));
    if (c.igButton("Select##tool_select")) e.endPainting();
    if (!painting) c.igPopStyleColor();
    if (c.igIsItemHovered(0)) {
        var tb: [96]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "Select and move entities ({s})", .{select_key}).ptr);
    }
    c.igSameLine();
    c.igSetNextItemWidth(170);
    var sb: [300]u8 = undefined;
    const stamp_label = if (stamped) |p| ig.labelf(&sb, "Stamp: {s}", .{std.Io.Dir.path.basename(p)}) else ig.labelf(&sb, "Stamp", .{});
    if (c.igBeginCombo("##tool_stamp", stamp_label.ptr, 0)) {
        for (e.assets.collect(e, .scenes)) |p| {
            if (std.mem.eql(u8, p, d.activePath())) continue;
            var lb: [300]u8 = undefined;
            const on = if (e.stamp.path()) |cur| std.mem.eql(u8, cur, p) else false;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{p}).ptr, on, 0, ig.v2(0, 0))) e.stamp.pick(.{ .ed = e, .file = p });
        }
        c.igEndCombo();
    }
    if (c.igIsItemHovered(0)) {
        var tb: [260]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "Pick a prefab, then click or drag in the Scene view to place an instance in each grid cell. Hold {s} to erase. {s}, Select, Move, Rotate or Scale ends it.", .{ keys.Modifier.erase.name(), select_key }).ptr);
    }
    if (profile.has3d and e.is3d) {
        if (stamped != null) {
            c.igSameLine();
            c.igSetNextItemWidth(80);
            var metres = e.stamp.cell3;
            if (c.igDragFloatEx("##stamp_cell", &metres, 0.05, Stamp.cell_min, Stamp.cell_max, "%.2f m", c.ImGuiSliderFlags_AlwaysClamp)) e.stamp.setCell(metres);
            e.menu_marks.mark("stamp_cell", .{});
            if (c.igIsItemHovered(0)) {
                var tb: [260]u8 = undefined;
                var tk: [16]u8 = undefined;
                c.igSetTooltip(ig.labelf(&tb, "The side of a stamp cell in metres. Picking a prefab sets it to the prefab's size, rounded to the grid step. {s} turns the next instances a quarter turn.", .{keys.Shortcut.stamp_turn.label(&tk)}).ptr);
            }
        }
        c.igSameLine();
        e.scatter.toolbar(e);
    } else if (TilePaint.present(d.world())) {
        c.igSameLine();
        e.tile_paint.toolbar(e);
    }
    c.igEndDisabled();
    c.igSameLine();
    c.igTextUnformatted("|");
    const cands = d.contextCandidates(d.active_tab);
    const none = cands.len == 0;
    c.igSameLine();
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (none) c.igBeginDisabled(true);
    var on = d.context_on and d.tabContext() != null;
    if (c.igCheckbox("Context", &on)) d.setContextOn(.{ .on = on });
    if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
        var tb: [240]u8 = undefined;
        const tip = if (d.tabContext()) |p|
            ig.labelf(&tb, "The scene that instances this file, greyed out behind it: {s}. Not selectable, not in the Hierarchy, never saved.", .{p})
        else if (none)
            ig.labelf(&tb, "No scene instances this file, so there is no context to show.", .{})
        else
            ig.labelf(&tb, "The open scene does not instance this file. Tick it to show {s} greyed out behind it.", .{cands[0]});
        c.igSetTooltip(tip.ptr);
    }
    if (cands.len > 1) {
        c.igSameLine();
        c.igSetNextItemWidth(150);
        var pb: [96]u8 = undefined;
        const cur = d.tabContext() orelse "(none)";
        if (c.igBeginCombo("##context_scene", ig.labelf(&pb, "{s}", .{std.Io.Dir.path.basename(cur)}).ptr, 0)) {
            for (cands, 0..) |p, k| {
                var tb2: [320]u8 = undefined;
                var lb: [320]u8 = undefined;
                if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{d.contextLabel(d.active_tab, k, &tb2)}).ptr, std.mem.eql(u8, p, cur), 0, ig.v2(0, 0))) e.report("context", d.setTabContext(p));
            }
            c.igEndCombo();
        }
    }
    var nb: [80]u8 = undefined;
    const note = d.contextNote(&nb);
    if (note.len > 0) {
        c.igSameLine();
        var lb: [96]u8 = undefined;
        c.igTextDisabled("%s", ig.labelf(&lb, "{s}", .{note}).ptr);
    }
    if (none) c.igEndDisabled();
    c.igSameLine();
    c.igTextUnformatted("|");
    c.igSameLine();
    const state_text: []const u8 = switch (d.mode) {
        .edit => "editing",
        .playing => if (e.game_keys) "playing, keys to the game" else "playing, keys to the editor",
        .paused => "paused",
    };
    ig.textColoredf(ig.v4(0.7, 0.7, 0.75, 1), "{s}{s}  {s}", .{ d.activePath(), if (d.dirty or d.anyDataDirty()) "*" else "", state_text });
    if (d.mode == .playing and c.igIsItemHovered(0)) c.igSetTooltip("A click outside the Game view gives the keyboard to the editor. A click in the Game view, or Resume, gives it to the game.");
    const st = std.mem.sliceTo(&e.status, 0);
    if (st.len > 0) {
        c.igSameLine();
        ig.textColoredf(ig.v4(1, 0.82, 0.35, 1), "{s}", .{st});
    }
}

pub fn dockHost(e: *Editor) void {
    const vp = c.igGetMainViewport();
    c.igSetNextWindowPos(vp.*.WorkPos, 0);
    c.igSetNextWindowSize(vp.*.WorkSize, 0);
    c.igPushStyleVar(c.ImGuiStyleVar_WindowRounding, 0);
    c.igPushStyleVar(c.ImGuiStyleVar_WindowBorderSize, 0);
    c.igPushStyleVarImVec2(c.ImGuiStyleVar_WindowPadding, ig.v2(0, 0));
    const flags = c.ImGuiWindowFlags_NoTitleBar | c.ImGuiWindowFlags_NoCollapse | c.ImGuiWindowFlags_NoResize | c.ImGuiWindowFlags_NoMove |
        c.ImGuiWindowFlags_NoDocking | c.ImGuiWindowFlags_NoBringToFrontOnFocus | c.ImGuiWindowFlags_NoNavFocus | c.ImGuiWindowFlags_NoScrollbar;
    _ = c.igBegin("##dock_host", null, flags);
    c.igPopStyleVar();
    c.igPopStyleVar();
    c.igPopStyleVar();
    e.toolbar();
    c.igSetCursorPos(ig.v2(0, 36));
    const id = c.igGetID("EditorDock");
    const avail = c.igGetContentRegionAvail();
    if (e.reset_layout) {
        ig.igDockBuilderRemoveNode(id);
        e.reset_layout = false;
        e.panels = Panel.open_at_first_run;
    }
    if (ig.igDockBuilderGetNode(id) == null) {
        buildLayout(id, avail, e.split_views);
        e.assets_focus_frames_left = 3;
    }
    _ = c.igDockSpaceEx(id, ig.v2(0, 0), 0, null);
    c.igEnd();
}

fn buildLayout(id: c.ImGuiID, size: ig.ImVec2, split_views: bool) void {
    _ = ig.igDockBuilderAddNodeEx(id, ig.dock_node_flag_dockspace);
    ig.igDockBuilderSetNodeSize(id, size);
    var left: c.ImGuiID = 0;
    var rest: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(id, c.ImGuiDir_Left, 0.18, &left, &rest);
    var right: c.ImGuiID = 0;
    var mid: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(rest, c.ImGuiDir_Right, 0.26, &right, &mid);
    var right_top = right;
    var right_low = right;
    if (comptime profile.has3d) _ = ig.igDockBuilderSplitNode(right, c.ImGuiDir_Down, 0.5, &right_low, &right_top);
    var bottom: c.ImGuiID = 0;
    var center: c.ImGuiID = 0;
    _ = ig.igDockBuilderSplitNode(mid, c.ImGuiDir_Down, 0.27, &bottom, &center);
    var game = center;
    if (split_views) _ = ig.igDockBuilderSplitNode(center, c.ImGuiDir_Right, 0.5, &game, &center);
    const nodes: std.EnumArray(Panel.Home, c.ImGuiID) = .init(.{ .left = left, .scene = center, .game = game, .inspector = right_top, .below_inspector = right_low, .bottom = bottom });
    for (std.enums.values(Panel)) |p| ig.igDockBuilderDockWindow(p.title().ptr, nodes.get(p.home()));
    ig.igDockBuilderFinish(id);
}

/// The vertices of one frame of the interface that sokol_imgui has room for, four times its default.
pub const ui_vertices = 1 << 18;

/// Ends the frame of the interface and makes what it drew fit in `ui_vertices` and three times as
/// many indices. sokol_imgui stops at the first window that does not fit and draws none after it,
/// so when the frame is too large the window with the most vertices is drawn empty, then the next,
/// until the rest fits. The Console says which, once until a frame fits again.
pub fn fitUi(e: *Editor) void {
    c.igRender();
    const dd = c.igGetDrawData() orelse return;
    if (dd.*.CmdLists.Size == 0) return;
    const lists = dd.*.CmdLists.Data[0..@intCast(dd.*.CmdLists.Size)];
    var vertices = dd.*.TotalVtxCount;
    var indices = dd.*.TotalIdxCount + 4 * dd.*.CmdLists.Size;
    const wanted = vertices;
    var emptied: ?[]const u8 = null;
    while (vertices > ui_vertices or indices > ui_vertices * 3) {
        var most = lists[0];
        for (lists) |l| {
            if (l.*.VtxBuffer.Size > most.*.VtxBuffer.Size) most = l;
        }
        if (most.*.VtxBuffer.Size == 0) break;
        vertices -= most.*.VtxBuffer.Size;
        indices -= most.*.IdxBuffer.Size;
        most.*.CmdBuffer.Size = 0;
        most.*.VtxBuffer.Size = 0;
        most.*.IdxBuffer.Size = 0;
        emptied = if (most.*._OwnerName != null) std.mem.span(most.*._OwnerName) else "a window";
    }
    defer e.ui_cut_told = emptied != null;
    if (emptied) |name| {
        if (!e.ui_cut_told) e.console.err("the interface needs {d} vertices this frame and the editor draws {d}: {s} is left empty until it fits", .{ wanted, ui_vertices, name });
    }
}

fn postFrame(ctx: ?*anyopaque, shot: gfx.ShotTarget) void {
    const e = self(ctx orelse return);
    e.fitUi();
    sokol.imgui.flush();
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 0.07, .g = 0.07, .b = 0.08, .a = 1 } };
    // sokol_imgui draws once per frame, so on the frame of a screenshot (Metal) the interface goes
    // into the screenshot image and the window shows an empty frame for that one frame.
    if (shot.att) |att| {
        var at = sg.Attachments{};
        at.colors[0] = att;
        if (shot.depth) |dv| at.depth_stencil = dv;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sokol.imgui.draw();
        sg.endPass();
        if (!shot.window) return;
        sg.beginPass(.{ .action = pa, .swapchain = e.gx.frameSwapchain() });
        sg.endPass();
        return;
    }
    sg.beginPass(.{ .action = pa, .swapchain = e.gx.frameSwapchain() });
    sokol.imgui.draw();
    if (shot.gl_path) |p| e.gx.captureNow(p);
    sg.endPass();
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
    _ = @import("pickers_tests.zig");
    _ = @import("polish_tests.zig");
    _ = @import("handles2d_tests.zig");
    _ = @import("hierarchy_tests.zig");
    _ = @import("key_transform_tests.zig");
    _ = @import("selection_tests.zig");
    _ = @import("picking_tests.zig");
    _ = @import("collider2d.zig");
    _ = @import("clipboard_tests.zig");
    _ = @import("assets_tests.zig");
    _ = @import("asset_refs.zig");
    _ = @import("clip_refs.zig");
    _ = @import("stamp_tests.zig");
    _ = @import("tilepaint_tests.zig");
    if (profile.has3d) _ = @import("scatter_tests.zig");
    if (profile.has3d) _ = @import("tests3d.zig");
    _ = @import("quality_tests.zig");
    _ = @import("anim_debug_tests.zig");
    _ = @import("nav2d_tests.zig");
    _ = @import("camera2d_tests.zig");
    _ = @import("anim_editor_tests.zig");
    _ = @import("skel2d_editor_tests.zig");
    _ = @import("sheet_tests.zig");
    _ = @import("project_settings_tests.zig");
    if (profile.has3d) _ = @import("bonemap_editor_tests.zig");
}
