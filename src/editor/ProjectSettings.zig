//! The Project Settings panel: the window, the view, the start scene and the bindings of the input
//! actions of `project.zon` in the source folder. Each edit writes the file at once and is one undo step
//! of the document. A change of the view shows in the Game view in the same frame. The window, the start
//! scene and the bindings take effect the next time the game starts, with no rebuild.
//!
//!     var next = ed.project_settings.value;
//!     next.window.width = 1280;
//!     try ed.project_settings.set(ed, next);
const console_mod = @import("console.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const gamepad = @import("../gamepad.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const m = @import("../math.zig");
const project = @import("../project.zig");
const scene = @import("../scene/scene.zig");
const std = @import("std");
const widgets = @import("widgets.zig");
const c = ig.c;

const Editor = @import("Editor.zig");
const Project = project.Project;
const Ui = @This();

console: *console_mod.Console,
w: widgets.State = .{},
/// What the file holds, or the defaults when there is no file. Read again after every write of a file.
value: Project = .{},
arena: ?std.heap.ArenaAllocator = null,
seen_writes: ?u32 = null,
/// The file is there and does not parse: the panel shows why and edits nothing.
broken: [512]u8 = undefined,
broken_len: usize = 0,
capture: [64]u8 = undefined,
capture_len: usize = 0,

pub fn reset(ui: *Ui) void {
    if (ui.arena) |*a| a.deinit();
    ui.* = .{ .console = ui.console };
}

/// The window size of the game in points, for the Game view.
pub fn window(ui: *const Ui) m.Size {
    return .{ .w = ui.value.window.width, .h = ui.value.window.height };
}

/// Reads `project.zon` again when a file was written since the last call. When the file's view is not the one
/// read before, gives it to the renderer. The first read gives it nothing: the runner made the renderer with the
/// file's view, and the game's `create` may have set `Gfx.view_policy` since, as it may in its own window.
pub fn sync(ui: *Ui, ed: *Editor) void {
    if (ui.seen_writes == ed.doc.files_written) return;
    const first = ui.seen_writes == null;
    ui.seen_writes = ed.doc.files_written;
    var path_buf: [1024]u8 = undefined;
    const path = ed.doc.sourcePath(&path_buf, project.file_name) catch return;
    const bytes = fileio.readFile(path);
    defer if (bytes) |b| fileio.alloc.free(b);
    var fresh = std.heap.ArenaAllocator.init(ed.gpa);
    var diag: scene.Diag = .{};
    const text = fresh.allocator().dupeSentinel(u8, bytes orelse ".{ .version = 1 }", 0) catch return fresh.deinit();
    const read = Project.parse(.{ .gpa = ed.gpa, .arena = fresh.allocator(), .text = text, .diag = &diag }) catch {
        fresh.deinit();
        const msg = diag.message();
        if (!std.mem.eql(u8, msg, ui.broken[0..ui.broken_len])) ui.console.lines(.err, msg);
        ui.broken_len = @min(msg.len, ui.broken.len);
        @memcpy(ui.broken[0..ui.broken_len], msg[0..ui.broken_len]);
        return;
    };
    if (!first and !std.meta.eql(read.view, ui.value.view)) ed.gx.view_policy = read.view;
    if (ui.arena) |*a| a.deinit();
    ui.arena = fresh;
    ui.value = read;
    ui.broken_len = 0;
}

/// Writes `next` to `project.zon` as one undo step and reads it back.
pub fn set(ui: *Ui, ed: *Editor, next: Project) doc_mod.Error!void {
    ui.sync(ed);
    if (ui.broken_len != 0) return error.SceneError;
    var out: std.Io.Writer.Allocating = .init(ed.gpa);
    defer out.deinit();
    next.write(&out.writer) catch return error.OutOfMemory;
    try ed.doc.commitFiles(.{ .edits = &.{.{ .set = null, .path = project.file_name, .text = out.written() }}, .label = "Edit project settings" });
    ui.sync(ed);
}

/// Gives the action `name` the bindings `sources` in the file. Null takes the action out of the file,
/// so it has the bindings of the game's code again.
pub fn setAction(ui: *Ui, ed: *Editor, name: []const u8, sources: ?[]const input.Source) doc_mod.Error!void {
    var list: std.ArrayList(project.Action) = .empty;
    defer list.deinit(ed.gpa);
    var found = false;
    for (ui.value.actions) |a| {
        if (!std.mem.eql(u8, a.name, name)) {
            try list.append(ed.gpa, a);
            continue;
        }
        found = true;
        if (sources) |s| try list.append(ed.gpa, .{ .name = a.name, .sources = s });
    }
    if (!found) if (sources) |s| try list.append(ed.gpa, .{ .name = name, .sources = s });
    var next = ui.value;
    next.actions = list.items;
    try ui.set(ed, next);
}

const key_runs = [_]struct { from: c.ImGuiKey, to: input.Key, count: u8 }{
    .{ .from = c.ImGuiKey_A, .to = .A, .count = 26 },
    .{ .from = c.ImGuiKey_0, .to = ._0, .count = 10 },
    .{ .from = c.ImGuiKey_F1, .to = .F1, .count = 12 },
    .{ .from = c.ImGuiKey_Keypad0, .to = .KP_0, .count = 10 },
};
const key_pairs = [_]struct { c.ImGuiKey, input.Key }{
    .{ c.ImGuiKey_Space, .SPACE },                .{ c.ImGuiKey_Enter, .ENTER },              .{ c.ImGuiKey_Escape, .ESCAPE },
    .{ c.ImGuiKey_Tab, .TAB },                    .{ c.ImGuiKey_Backspace, .BACKSPACE },      .{ c.ImGuiKey_Insert, .INSERT },
    .{ c.ImGuiKey_Delete, .DELETE },              .{ c.ImGuiKey_LeftArrow, .LEFT },           .{ c.ImGuiKey_RightArrow, .RIGHT },
    .{ c.ImGuiKey_UpArrow, .UP },                 .{ c.ImGuiKey_DownArrow, .DOWN },           .{ c.ImGuiKey_PageUp, .PAGE_UP },
    .{ c.ImGuiKey_PageDown, .PAGE_DOWN },         .{ c.ImGuiKey_Home, .HOME },                .{ c.ImGuiKey_End, .END },
    .{ c.ImGuiKey_CapsLock, .CAPS_LOCK },         .{ c.ImGuiKey_LeftShift, .LEFT_SHIFT },     .{ c.ImGuiKey_RightShift, .RIGHT_SHIFT },
    .{ c.ImGuiKey_LeftCtrl, .LEFT_CONTROL },      .{ c.ImGuiKey_RightCtrl, .RIGHT_CONTROL },  .{ c.ImGuiKey_LeftAlt, .LEFT_ALT },
    .{ c.ImGuiKey_RightAlt, .RIGHT_ALT },         .{ c.ImGuiKey_LeftSuper, .LEFT_SUPER },     .{ c.ImGuiKey_RightSuper, .RIGHT_SUPER },
    .{ c.ImGuiKey_Apostrophe, .APOSTROPHE },      .{ c.ImGuiKey_Comma, .COMMA },              .{ c.ImGuiKey_Minus, .MINUS },
    .{ c.ImGuiKey_Period, .PERIOD },              .{ c.ImGuiKey_Slash, .SLASH },              .{ c.ImGuiKey_Semicolon, .SEMICOLON },
    .{ c.ImGuiKey_Equal, .EQUAL },                .{ c.ImGuiKey_LeftBracket, .LEFT_BRACKET }, .{ c.ImGuiKey_Backslash, .BACKSLASH },
    .{ c.ImGuiKey_RightBracket, .RIGHT_BRACKET }, .{ c.ImGuiKey_GraveAccent, .GRAVE_ACCENT }, .{ c.ImGuiKey_KeypadEnter, .KP_ENTER },
};

const ActionEdit = struct {
    name: []const u8,
    sources: [input.max_sources]input.Source = undefined,
    len: usize = 0,
    remove_from_file: bool = false,
};

fn actionRow(ui: *Ui, o: struct { name: []const u8, known: bool, out: *?ActionEdit }) void {
    const name = o.name;
    const known = o.known;
    const out = o.out;
    const bound = ui.value.action(name);
    var lb: [128]u8 = undefined;
    c.igPushIDStr(name.ptr, name.ptr + name.len);
    defer c.igPopID();
    _ = c.igTableNextColumn();
    if (known) ig.textf("{s}", .{name}) else ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "{s} (not an action of the game)", .{name});
    _ = c.igTableNextColumn();
    const sources = bound orelse &.{};
    if (bound == null) c.igTextDisabled("bound in code");
    for (sources, 0..) |s, i| {
        var sb: [48]u8 = undefined;
        const label = switch (s) {
            .key => |k| std.mem.print(&sb, "{s}", .{@tagName(k)}),
            .button => |b| std.mem.print(&sb, "pad {s}", .{@tagName(b)}),
            .mouse => |b| std.mem.print(&sb, "mouse {s}", .{@tagName(b)}),
            .axis => |a| std.mem.print(&sb, "{s} {s}", .{ @tagName(a.axis), if (a.dir < 0) "-" else "+" }),
        } catch "?";
        c.igPushIDInt(@intCast(i));
        if (ui.w.smallButton("action:{s}:remove:{d}", .{ name, i }, ig.labelf(&lb, "{s}  x", .{label}))) {
            var edit: ActionEdit = .{ .name = name, .len = sources.len - 1 };
            @memcpy(edit.sources[0..i], sources[0..i]);
            @memcpy(edit.sources[i .. sources.len - 1], sources[i + 1 ..]);
            out.* = edit;
        }
        c.igPopID();
        c.igSameLine();
    }
    c.igNewLine();
    _ = c.igTableNextColumn();
    const capturing = std.mem.eql(u8, ui.capture[0..ui.capture_len], name);
    var add: ?input.Source = null;
    c.igBeginDisabled(sources.len >= input.max_sources);
    if (capturing) {
        for (key_runs) |run| {
            for (0..run.count) |i| {
                // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
                if (c.igIsKeyPressedEx(@intCast(@as(usize, @intCast(run.from)) + i), false)) add = .{ .key = @fromBackingInt(@backingInt(run.to) + @as(i32, @intCast(i))) };
            }
        }
        for (key_pairs) |pair| {
            // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
            if (c.igIsKeyPressedEx(pair[0], false)) add = .{ .key = pair[1] };
        }
        if (ui.w.smallButton("action:{s}:cancel", .{name}, "Press a key... (cancel)") or add != null) ui.capture_len = 0;
    } else if (ui.w.smallButton("action:{s}:add_key", .{name}, "Add key")) {
        ui.capture_len = @min(name.len, ui.capture.len);
        @memcpy(ui.capture[0..ui.capture_len], name[0..ui.capture_len]);
    }
    c.igSameLine();
    if (ui.w.combo("action:{s}:mouse", .{name}, "##mouse", "Add mouse", @typeInfo(input.Mouse).@"enum".field_names, 100)) |i| add = .{ .mouse = std.enums.values(input.Mouse)[i] };
    c.igSameLine();
    if (ui.w.combo("action:{s}:pad", .{name}, "##pad", "Add pad", @typeInfo(gamepad.Button).@"enum".field_names, 100)) |i| add = .{ .button = std.enums.values(gamepad.Button)[i] };
    c.igEndDisabled();
    if (bound != null) {
        c.igSameLine();
        const reset_label = if (known) "Reset" else "Remove";
        if (ui.w.smallButton("action:{s}:reset", .{name}, reset_label)) out.* = .{ .name = name, .remove_from_file = true };
        if (known and c.igIsItemHovered(0)) c.igSetTooltip("Takes the action out of project.zon, so it has the bindings of the game's code again.");
    }
    if (add) |s| {
        var edit: ActionEdit = .{ .name = name, .len = sources.len + 1 };
        @memcpy(edit.sources[0..sources.len], sources);
        edit.sources[sources.len] = s;
        out.* = edit;
    }
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    ui.sync(ed);
    if (!ed.beginPanel(.{ .panel = .project_settings, .bottom = .dock_in })) return;
    defer c.igEnd();
    ui.w.begin();
    if (ui.broken_len != 0) {
        ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "{s}", .{ui.broken[0..ui.broken_len]});
        c.igTextWrapped("Fix " ++ project.file_name ++ " in a text editor, then use File, Reload files from disk.");
        return;
    }
    c.igBeginDisabled(!ed.doc.editable());
    defer c.igEndDisabled();
    var next = ui.value;
    var changed = false;

    c.igSeparatorText("Window");
    if (ui.w.textField("title", .{}, "Title", ui.value.window.title, 240)) |v| {
        next.window.title = v;
        changed = true;
    }
    if (ui.value.window.title.len == 0) {
        c.igSameLine();
        c.igTextDisabled("(empty: the name of the game)");
    }
    inline for (.{ "width", "height" }) |side| {
        if (ui.w.floatField(side, .{}, side, @floatFromInt(@field(ui.value.window, side)), 80, "%.0f")) |v| {
            @field(next.window, side) = @intFromFloat(std.math.clamp(@round(v), 1, 16384));
            changed = true;
        }
        if (comptime std.mem.eql(u8, side, "width")) c.igSameLine();
    }

    c.igSeparatorText("View");
    inline for (.{ "w", "h" }, .{ "base width", "base height" }) |side, label| {
        if (ui.w.floatField("base_" ++ side, .{}, label, @floatFromInt(@field(ui.value.view.base, side)), 80, "%.0f")) |v| {
            @field(next.view.base, side) = @intFromFloat(std.math.clamp(@round(v), 1, 16384));
            changed = true;
        }
        if (comptime std.mem.eql(u8, side, "w")) c.igSameLine();
    }
    if (ui.w.enumCombo("aspect", .{}, "aspect", gfx.ViewPolicy.Aspect, ui.value.view.aspect, 120)) |v| {
        next.view.aspect = v;
        changed = true;
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("keep: the canvas is always the base, with bars in a window of another shape. expand: the canvas grows on the long side.");
    c.igSameLine();
    if (ui.w.enumCombo("scale", .{}, "scale", gfx.ViewPolicy.Scale, ui.value.view.scale, 120)) |v| {
        next.view.scale = v;
        changed = true;
    }
    if (c.igIsItemHovered(0)) c.igSetTooltip("integer: a canvas unit takes a whole number of pixels.");

    c.igSeparatorText("Start scene");
    var sb: [300]u8 = undefined;
    const start_label = if (ui.value.start_scene.len == 0) "(none: the game owns its world)" else ui.value.start_scene;
    if (ui.w.button("start_scene", .{}, ig.labelf(&sb, "{s}##start_scene", .{start_label}))) _ = c.igOpenPopup("##start_scene_pick", 0);
    if (c.igBeginPopup("##start_scene_pick", 0)) {
        if (ed.assets.listPicker(.{ .ed = ed, .list = ed.assets.collect(ed, .scenes), .hint = &.{}, .current = ui.value.start_scene, .pictures = .scene, .none = true, .marks = &ui.w })) |picked| {
            next.start_scene = picked;
            changed = true;
            c.igCloseCurrentPopup();
        }
        c.igEndPopup();
    }

    c.igSeparatorText("Input actions");
    if (ed.opts.actions.len == 0 and ui.value.actions.len == 0) c.igTextDisabled("The game type has no input.ActionMap field.");
    var action_edit: ?ActionEdit = null;
    if (c.igBeginTable("##actions", 3, c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingFixedFit)) {
        for (ed.opts.actions) |name| ui.actionRow(.{ .name = name, .known = true, .out = &action_edit });
        for (ui.value.actions) |a| {
            const known = for (ed.opts.actions) |name| {
                if (std.mem.eql(u8, name, a.name)) break true;
            } else false;
            if (!known) ui.actionRow(.{ .name = a.name, .known = false, .out = &action_edit });
        }
        c.igEndTable();
    }
    c.igTextDisabled("The window, the start scene and the actions take effect the next time the game starts.");
    if (changed) ed.report("project settings", ui.set(ed, next));
    if (action_edit) |x| ed.report("project settings", ui.setAction(ed, x.name, if (x.remove_from_file) null else x.sources[0..x.len]));
}
