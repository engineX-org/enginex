const console_mod = @import("console.zig");
const doc_mod = @import("doc.zig");
const fileio = @import("../fileio.zig");
const gamepad = @import("../gamepad.zig");
const gfx = @import("../gfx.zig");
const ig = @import("ig.zig");
const input = @import("../input.zig");
const m = @import("../math.zig");
const physics_layers = @import("../physics2d/layers.zig");
const project = @import("../project.zig");
const scene = @import("../scene/scene.zig");
const state = @import("state.zig");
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
    const give = ed.doc.host.collisions orelse return;
    var known_state = std.heap.ArenaAllocator.init(ed.gpa);
    defer known_state.deinit();
    const known = known_state.allocator();
    var rows: std.ArrayList(project.Collision) = .empty;
    for (read.collisions) |row| {
        if (lackedBy(ed.doc.reg, row.layer) != .all_have) continue;
        var with: std.ArrayList([]const u8) = .empty;
        for (row.with) |name| {
            if (lackedBy(ed.doc.reg, name) == .all_have) with.append(known, name) catch return;
        }
        rows.append(known, .{ .layer = row.layer, .with = with.items, .line = row.line, .column = row.column }) catch return;
    }
    give(ed.doc.host.ctx, rows.items);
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
pub fn setAction(ui: *Ui, o: struct { ed: *Editor, name: []const u8, sources: ?[]const input.Source }) doc_mod.Error!void {
    const ed = o.ed;
    const name = o.name;
    const sources = o.sources;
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

pub fn removeLayer(ui: *Ui, o: struct { ed: *Editor, name: []const u8 }) doc_mod.Error!void {
    var arena_state = std.heap.ArenaAllocator.init(o.ed.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var rows: std.ArrayList(project.Collision) = .empty;
    for (ui.value.collisions) |row| {
        if (std.mem.eql(u8, row.layer, o.name)) continue;
        var with: std.ArrayList([]const u8) = .empty;
        for (row.with) |other| {
            if (!std.mem.eql(u8, other, o.name)) try with.append(arena, other);
        }
        if (with.items.len == row.with.len or with.items.len > 0) try rows.append(arena, .{ .layer = row.layer, .with = with.items });
    }
    var next = ui.value;
    next.collisions = rows.items;
    try ui.set(o.ed, next);
}

pub fn setCollision(ui: *Ui, o: struct { ed: *Editor, a: []const u8, b: []const u8, touch: bool }) doc_mod.Error!void {
    const ed = o.ed;
    if (ui.value.touches(o.a, o.b) == o.touch) return;
    var arena_state = std.heap.ArenaAllocator.init(ed.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var rows: std.ArrayList(project.Collision) = .empty;
    if (o.touch) {
        try rows.appendSlice(arena, ui.value.collisions);
        var at: ?usize = null;
        var other = o.b;
        for ([2][2][]const u8{ .{ o.a, o.b }, .{ o.b, o.a } }) |pair| {
            if (at != null) break;
            for (rows.items, 0..) |row, k| {
                if (!std.mem.eql(u8, row.layer, pair[0])) continue;
                at = k;
                other = pair[1];
                break;
            }
        }
        if (at) |k| {
            rows.items[k].with = try std.mem.concat(arena, []const u8, &.{ rows.items[k].with, &.{other} });
        } else try rows.append(arena, .{ .layer = o.a, .with = try arena.dupe([]const u8, &.{o.b}) });
    } else for (ui.value.collisions) |row| {
        const other = if (std.mem.eql(u8, row.layer, o.a)) o.b else if (std.mem.eql(u8, row.layer, o.b)) o.a else {
            try rows.append(arena, row);
            continue;
        };
        var with: std.ArrayList([]const u8) = .empty;
        for (row.with) |name| {
            if (!std.mem.eql(u8, name, other)) try with.append(arena, name);
        }
        if (with.items.len == row.with.len or with.items.len > 0) try rows.append(arena, .{ .layer = row.layer, .with = with.items });
    }
    var next = ui.value;
    next.collisions = rows.items;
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

fn lackedBy(reg: *const scene.Registry, name: []const u8) union(enum) { all_have, none_have, lacked_by: []const u8 } {
    var lacking: ?[]const u8 = null;
    var having: usize = 0;
    for (reg.entries) |*one| {
        if (one.collision_layers.len == 0) continue;
        for (one.collision_layers) |layer| {
            if (std.mem.eql(u8, layer, name)) break;
        } else {
            lacking = one.name;
            continue;
        }
        having += 1;
    }
    if (having == 0) return .none_have;
    return if (lacking) |collider| .{ .lacked_by = collider } else .all_have;
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    ui.sync(ed);
    if (!ed.beginPanel(.{ .panel = .project_settings })) return;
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

    c.igSeparatorText("Collision layers");
    const reg = ed.doc.reg;
    var first: ?*const scene.Entry = null;
    var second: ?*const scene.Entry = null;
    var layers: [physics_layers.max_layers][]const u8 = undefined;
    var layer_n: usize = 0;
    var uneven = false;
    for (reg.entries) |*one| {
        if (one.collision_layers.len == 0) continue;
        if (first == null) {
            first = one;
            for (one.collision_layers) |name| {
                if (lackedBy(reg, name) == .all_have and layer_n < layers.len) {
                    layers[layer_n] = name;
                    layer_n += 1;
                } else uneven = true;
            }
        } else if (second == null) second = one;
        uneven = uneven or one.collision_layers.len != layer_n;
    }
    if (first == null) {
        c.igTextDisabled("The game registers no Collider2D or Collider3D.");
    } else if (second == null) {
        ig.textf("The layers of {s}. Two layers with a tick touch.", .{first.?.name});
    } else {
        ig.textf("The layers of {s} and {s}, which share the rows of the file. Two layers with a tick touch.", .{ first.?.name, second.?.name });
        if (uneven) c.igTextDisabled("A layer that one of them lacks is not in the grid: a row of the file names layers both have.");
    }
    var collision_edit: ?struct { a: []const u8, b: []const u8, touch: bool } = null;
    if (layer_n > 0 and c.igBeginTable("##collisions", @intCast(layer_n + 1), c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingFixedFit)) {
        _ = c.igTableNextColumn();
        for (layers[0..layer_n]) |name| {
            _ = c.igTableNextColumn();
            ig.textf("{s}", .{name});
        }
        for (layers[0..layer_n]) |a| {
            _ = c.igTableNextColumn();
            ig.textf("{s}", .{a});
            c.igPushIDStr(a.ptr, a.ptr + a.len);
            for (layers[0..layer_n]) |b| {
                _ = c.igTableNextColumn();
                c.igPushIDStr(b.ptr, b.ptr + b.len);
                c.igSetCursorPosX(c.igGetCursorPosX() + @max(0, (c.igGetContentRegionAvail().x - c.igGetFrameHeight()) * 0.5));
                if (ui.w.checkbox("collide:{s}:{s}", .{ a, b }, "##touch", ui.value.touches(a, b))) |touch| collision_edit = .{ .a = a, .b = b, .touch = touch };
                var tb: [160]u8 = undefined;
                if (c.igIsItemHovered(0)) ui.w.showTip(std.mem.print(&tb, "{s} and {s}", .{ a, b }) catch a);
                c.igPopID();
            }
            c.igPopID();
        }
        c.igEndTable();
    }
    var layer_removed: ?[]const u8 = null;
    var noted: [physics_layers.max_layers][]const u8 = undefined;
    var noted_n: usize = 0;
    for (ui.value.collisions) |row| {
        for (0..row.with.len + 1) |k| {
            const name = if (k == 0) row.layer else row.with[k - 1];
            const lacking = lackedBy(reg, name);
            if (lacking == .all_have) continue;
            const seen = for (noted[0..noted_n]) |before| {
                if (std.mem.eql(u8, before, name)) break true;
            } else false;
            if (seen or noted_n == noted.len) continue;
            noted[noted_n] = name;
            noted_n += 1;
            switch (lacking) {
                .all_have => unreachable,
                .none_have => ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "{s} (not a layer of the game; the file keeps it)", .{name}),
                .lacked_by => |collider| ig.textColoredf(ig.v4(1, 0.4, 0.4, 1), "{s} (not a layer of {s}; the file keeps it)", .{ name, collider }),
            }
            ui.w.mark("layer:{s}:unknown", .{name});
            c.igSameLine();
            c.igPushIDStr(name.ptr, name.ptr + name.len);
            if (ui.w.smallButton("layer:{s}:remove", .{name}, "Remove")) layer_removed = name;
            c.igPopID();
        }
    }
    c.igTextDisabled("The collision layers take effect at the next Play. The window, the start scene and the actions take effect the next time the game starts.");
    if (changed) ed.report("project settings", ui.set(ed, next));
    if (layer_removed) |name| ed.report("project settings", ui.removeLayer(.{ .ed = ed, .name = name }));
    if (collision_edit) |x| ed.report("project settings", ui.setCollision(.{ .ed = ed, .a = x.a, .b = x.b, .touch = x.touch }));
    if (action_edit) |x| ed.report("project settings", ui.setAction(.{ .ed = ed, .name = x.name, .sources = if (x.remove_from_file) null else x.sources[0..x.len] }));
}
