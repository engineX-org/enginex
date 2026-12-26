//! The editor's state: the document, the scene view's camera and the small bits of UI state the
//! panels share. One instance lives for the run (`Editor.create`, then `run`).
const anim_debug = @import("anim_debug.zig");
const app = @import("../app.zig");
const cam3 = @import("cam3.zig");
const console = @import("console.zig");
const doc_mod = @import("doc.zig");
const ecs = @import("../ecs/ecs.zig");
const fileio = @import("../fileio.zig");
const fixed_text = @import("../fixed_text.zig");
const focus = @import("focus.zig");
const gfx = @import("../gfx.zig");
const gizmo = @import("gizmo.zig");
const host_mod = @import("host.zig");
const ig = @import("ig.zig");
const inspector = @import("inspector.zig");
const m = @import("../math.zig");
const m3 = @import("../math3d.zig");
const panels = @import("panels.zig");
const profile = @import("../profile.zig");
const session_mod = @import("session.zig");
const std = @import("std");
const transform = @import("../transform.zig");

const AnimEditor = @import("AnimEditor.zig");
const BonemapEditor = if (profile.has3d) @import("BonemapEditor.zig") else struct {};
const GraphPanel = @import("GraphPanel.zig");
const Skel2dEditor = @import("Skel2dEditor.zig");

const Allocator = std.mem.Allocator;
const Vec2 = m.Vec2;

pub const Options = struct {
    /// The host the editor edits through. Null until `Editor.bind` sets it for a game that is its own host.
    host: ?host_mod.Host = null,
    /// The scene file, relative to the game's source ("scenes/chapter1.scene").
    scene_path: []const u8,
    /// The folder the scene and prefab files are in: the project folder the build recorded.
    source_dir: []const u8 = fileio.project_dir,
    /// Components (by name) a new empty entity starts with.
    new_entity_components: []const []const u8 = &.{"Transform2D"},
    /// World units between grid lines of the scene view, and the step of snapping.
    grid: f32 = 16,
    /// The render graph layer the game's world is drawn into: the context preview joins it.
    world_layer: []const u8 = "world",
    /// Where an asset path of a field is looked for, to mark a missing file: `assetExists(path)`.
    assetExists: ?*const fn (path: []const u8) bool = null,
    /// A scripted session (`--editor-shots=<dir>` in the examples): the editor calls the hook once per frame
    /// with a `Session` (see `session.zig`), so a game takes the pictures of its own scenes.
    script: Script = .none,
    /// The same for a 3D scene (`--editor-shots=<dir>` of a 3D game).
    script3: ?Script3 = null,

    /// Panics when no host is bound yet.
    pub fn boundHost(o: Options) host_mod.Host {
        return o.host orelse @panic("editor: the game is its own host, but no host was bound before the editor needed it");
    }
};

pub const Script = union(enum) {
    none,
    hook: session_mod.Hook,
    /// The session is scripted and the hook is the game's `editorScript`, taken once the game exists.
    from_game,

    pub fn active(s: Script) ?session_mod.Hook {
        return switch (s) {
            .hook => |h| h,
            .none, .from_game => null,
        };
    }
};

/// A scripted session on a 3D scene: shots of the Scene view without overlays, with a selection and
/// each gizmo, with the overlays, and of the Game view with the overlays on and off, then quits.
pub const Script3 = struct {
    dir: []const u8,
    /// A scene id with a model: selected for the gizmo shots.
    select: u32,
    /// A scene id of a light: selected for the overlay shot.
    light: u32 = 0,
    /// Instead of the session above: a file opened in a tab for shots of its context in the Scene
    /// view (off, on) and of the Game view (on, off).
    context_file: ?[]const u8 = null,
};

pub const Hit = struct { sid: u32, z: i32, area: f32 };

pub const Camera = focus.Camera;

pub const CamDrag = enum { none, fly, orbit, pan };

/// A 3D pick: the entity and the distance along the ray.
pub const Hit3 = struct { sid: u32, t: f32, surface: bool = false };

/// The transform gizmo while a handle is held. `mat` is the matrix ImGuizmo edits; it stays here
/// between frames so that the drag does not feed on the rounding of what was written to the world.
pub const GizmoDrag = struct {
    active: bool = false,
    sid: u32 = 0,
    op: gizmo.Op = .translate,
    mat: m3.Mat4 = m3.Mat4.identity,
    start_world: transform.GlobalTransform3D = .{},
    start_local: transform.Transform3D = .{},
    parent: transform.GlobalTransform3D = .{},
};

/// The matrices of the 3D Scene view as the last frame drew it.
pub const View3Frame = struct {
    view: m3.Mat4 = m3.Mat4.identity,
    proj: m3.Mat4 = m3.Mat4.identity,
};

/// Where the scene view is in the window, in ImGui's logical points.
pub const Panel = struct {
    pos: ig.ImVec2 = .{ .x = 0, .y = 0 },
    size: ig.ImVec2 = .{ .x = 1, .y = 1 },
    hovered: bool = false,
    visible: bool = false,

    pub fn toWorld(p: Panel, cam: Camera, sx: f32, sy: f32) Vec2 {
        return .{
            .x = cam.center.x + (sx - p.pos.x - p.size.x * 0.5) / cam.zoom,
            .y = cam.center.y + (sy - p.pos.y - p.size.y * 0.5) / cam.zoom,
        };
    }

    pub fn toScreen(p: Panel, cam: Camera, w: Vec2) ig.ImVec2 {
        return .{
            .x = p.pos.x + p.size.x * 0.5 + (w.x - cam.center.x) * cam.zoom,
            .y = p.pos.y + p.size.y * 0.5 + (w.y - cam.center.y) * cam.zoom,
        };
    }
};

pub const Drag = struct {
    sid: u32,
    grab: Vec2,
    start_mouse: ig.ImVec2,
    started: bool = false,
};

pub const Editor = struct {
    gpa: Allocator,
    doc: doc_mod.Doc,
    opts: Options,

    cam: Camera = .{},
    /// A pan or zoom to an entity in progress (`focus.zig`).
    cam_move: focus.Move = .{},
    cam_placed: bool = false,
    /// Tab changes the tab bar asked for; they run at the start of the next frame.
    tab_switch: ?usize = null,
    tab_close: ?usize = null,
    /// A file to open and a new scene to start, asked for from inside a panel (`tabs.request`).
    tab_open: [256]u8 = undefined,
    tab_open_len: usize = 0,
    tab_new: bool = false,
    /// The active tab changed from outside the bar: the bar selects it once.
    tab_sync: bool = false,
    /// A component the Inspector scrolls to once (the scripted session uses it).
    inspector_scroll_to: [32:0]u8 = @splat(0),
    /// The camera each tab had when it was left.
    tab_cams: std.ArrayList(?Camera) = .empty,
    scene: Panel = .{},
    game: Panel = .{},

    /// The Scene view shows a 3D scene (`scene3.is3d`); set each frame.
    is3d: bool = false,
    /// The 3D editor camera: editor state, never saved into a scene.
    cam3: cam3.Cam = .{},
    cam3_move: cam3.Move = .{},
    cam3_placed: bool = false,
    tab_cams3: std.ArrayList(?cam3.Cam) = .empty,
    /// A focus asked for while models were still loading; it runs once they are.
    focus3: ?struct { sid: u32, fit: bool } = null,
    gizmo_op: gizmo.Op = .translate,
    /// Gizmo axes follow the world (true) or the entity (false).
    gizmo_world: bool = true,
    gz: GizmoDrag = .{},
    view3: View3Frame = .{},
    hits3: std.ArrayList(Hit3) = .empty,
    /// The mouse drag that moves the 3D camera, from the press to the release.
    cam_drag: CamDrag = .none,
    /// The right mouse button is held in the Scene view: the camera flies.
    flying: bool = false,

    grid: f32,
    show_grid: bool = true,
    show_outlines: bool = true,
    show_nav: bool = false,
    nav_bake_request: bool = false,
    nav_revision: ?u32 = null,
    snap_always: bool = false,

    drag: ?Drag = null,
    /// The scene view's last click, for cycling through what lies under one spot.
    last_click: ig.ImVec2 = .{ .x = -100, .y = -100 },
    cycle: usize = 0,
    hovered_sid: ?u32 = null,

    items: std.ArrayList(doc_mod.Doc.Item) = .empty,
    scroll_hierarchy_to: ?u32 = null,
    renaming: ?u32 = null,
    rename_buf: [128:0]u8 = @splat(0),
    filter_buf: [64:0]u8 = @splat(0),
    /// The file name dialog (Save as, Save selection as scene): which one is open, the name typed,
    /// and the entity a selection is saved from.
    path_dialog: PathDialog = .none,
    path_open_request: bool = false,
    path_buf: [160:0]u8 = @splat(0),
    path_sid: u32 = 0,
    entity_filter: [64:0]u8 = @splat(0),

    assets: std.ArrayList([]u8) = .empty,
    selected_asset: ?usize = null,
    /// Files the Assets panel lists besides scenes: styles.
    style_files: std.ArrayList([]u8) = .empty,
    /// Texture files below the asset root, for the picker (scanned on first use).
    textures: std.ArrayList([]u8) = .empty,
    textures_scanned: bool = false,
    /// Sky panoramas (`.hdr`, `.png`, `.jpg`) below the asset root, for the picker of `Environment`.
    panoramas: std.ArrayList([]u8) = .empty,
    panoramas_scanned: bool = false,
    /// Sound files (`.wav`, `.mp3`) below the asset root, for the picker of `AudioSource`.
    sounds: std.ArrayList([]u8) = .empty,
    sounds_scanned: bool = false,
    texture_filter: [64:0]u8 = @splat(0),
    texture_folder: [64:0]u8 = @splat(0),
    /// The style file the Style panel shows (opened from the Assets panel), or none.
    open_style: [160:0]u8 = @splat(0),

    last_load_id: usize = 0,
    ini_path: [512:0]u8 = @splat(0),
    reset_layout: bool = false,
    /// The previews of edit mode stand still (`Session.freezePreview`).
    freeze_preview: bool = false,
    /// The layout puts the Game view beside the Scene view (`Session.splitViews`).
    split_views: bool = false,
    /// The dock node of the Console, where windows without a saved place open; 0 when it floats.
    bottom_dock: ig.c.ImGuiID = 0,
    quit_asked: bool = false,
    log_level_mask: u8 = 7,
    log_serial: u64 = 0,
    status: [160:0]u8 = @splat(0),
    frame_no: u32 = 0,
    /// The scripted session opens the row menu of this entity, with Open scene open, then closes it.
    script_menu: ?u32 = null,
    script_submenu: bool = false,
    script_close_menu: bool = false,

    console: console.Console = .{},
    hierarchy: panels.Ui = .{},
    inspector: inspector.Ui = .{},
    graph_panel: GraphPanel,
    anim_debug: anim_debug.Panel = .{},
    anim_editor: AnimEditor,
    skel2d_editor: Skel2dEditor,
    bonemap_editor: BonemapEditor,
    /// Points per pixel of the window, for a test without a window.
    dpi_override: ?f32 = null,
    /// The run this editor hosts, from `run` on. A script or the editor check ends the run through it.
    app_run: ?*app.Run = null,

    /// The editor of one session. `run` hosts the app loop with it, and `destroy` frees it. The
    /// document is not open yet: `run` opens it, and a caller without the app loop sets `doc` itself.
    pub fn create(o: struct { gpa: Allocator, config: Options }) !*Editor {
        const ed = try o.gpa.create(Editor);
        ed.* = .{
            .gpa = o.gpa,
            .doc = undefined,
            .opts = o.config,
            .grid = o.config.grid,
            .graph_panel = .{ .console = &ed.console },
            .anim_editor = .{ .console = &ed.console },
            .skel2d_editor = .{ .console = &ed.console },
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

    pub const run = @import("editor.zig").run;

    pub fn dpi(ed: *const Editor) f32 {
        return ed.dpi_override orelse gfx.windowScale();
    }

    pub const PathDialog = enum { none, save_as, save_selection };

    /// Opens the file name dialog with a suggestion: the active scene's path, or `prefabs/<name>.scene`.
    pub fn askPath(ed: *Editor, which: PathDialog, sid: u32) void {
        ed.path_dialog = which;
        ed.path_open_request = true;
        ed.path_sid = sid;
        var tmp: [160]u8 = undefined;
        const suggestion: []const u8 = switch (which) {
            .save_as => ed.doc.activePath(),
            .save_selection => blk: {
                var nb: [96]u8 = undefined;
                const label: []const u8 = if (ed.doc.entity(sid)) |en| (if (ed.doc.world().get(@import("../scene/scene.zig").Name, en)) |nn| nn.str else "selection") else "selection";
                var n: usize = 0;
                for (label) |ch| {
                    if (n == nb.len) break;
                    nb[n] = if (std.ascii.isAlphanumeric(ch)) std.ascii.toLower(ch) else '_';
                    n += 1;
                }
                break :blk std.mem.print(&tmp, "prefabs/{s}.scene", .{nb[0..n]}) catch "prefabs/selection.scene";
            },
            .none => "",
        };
        const l = @min(suggestion.len, ed.path_buf.len - 1);
        @memcpy(ed.path_buf[0..l], suggestion[0..l]);
        ed.path_buf[l] = 0;
    }

    pub fn setStatus(ed: *Editor, comptime fmt: []const u8, args: anytype) void {
        fixed_text.printZ(&ed.status, fmt, args);
    }

    /// Runs a command of the document and reports its failure in the console.
    pub fn report(ed: *Editor, what: []const u8, r: doc_mod.Error!void) void {
        r catch |err| {
            switch (err) {
                error.NotInEditMode => ed.console.warn("{s}: stop the game first", .{what}),
                error.NoTransform => ed.console.err("{s}: both entities need a Transform2D, or both a Transform3D", .{what}),
                error.Cycle => ed.console.err("{s}: an entity cannot go under itself or its own children", .{what}),
                error.PrefabRoot => ed.console.err("{s}: not for the root of a prefab file", .{what}),
                error.NotSavable => ed.console.err("{s}: the prefab file cannot hold this (see the lines above)", .{what}),
                error.NoHierarchy => ed.console.err("{s}: the game does not register ChildOf", .{what}),
                else => ed.console.err("{s}: {s}", .{ what, @errorName(err) }),
            }
        };
    }

    pub fn world(ed: *Editor) *ecs.World {
        return ed.doc.world();
    }
};
