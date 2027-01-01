//! Dear ImGui (docking branch) through the C bindings of floooh/dcimgui, plus the few pieces the
//! translated header lacks: the DockBuilder functions live in `cimgui_internal.h`, which Zig's
//! translate-c cannot read, so they are declared here.
const sokol = @import("sokol");
const std = @import("std");

pub const c = @import("cimgui");
pub const simgui = sokol.imgui;

pub const ImVec2 = c.ImVec2;
pub const ImVec4 = c.ImVec4;

pub inline fn v2(x: f32, y: f32) ImVec2 {
    return .{ .x = x, .y = y };
}

pub inline fn v4(x: f32, y: f32, z: f32, w: f32) ImVec4 {
    return .{ .x = x, .y = y, .z = z, .w = w };
}

/// Packs 8-bit channels like IM_COL32.
pub inline fn col32(r: u8, g: u8, b: u8, a: u8) u32 {
    return @as(u32, a) << 24 | @as(u32, b) << 16 | @as(u32, g) << 8 | @as(u32, r);
}

// DockBuilder (imgui_internal.h), C names from cimgui_internal.h.
pub const dock_node_flag_dockspace: c.ImGuiDockNodeFlags = 1 << 10;
pub extern fn igDockBuilderGetNode(node_id: c.ImGuiID) ?*anyopaque;
pub extern fn igDockBuilderAddNodeEx(node_id: c.ImGuiID, flags: c.ImGuiDockNodeFlags) c.ImGuiID;
pub extern fn igDockBuilderRemoveNode(node_id: c.ImGuiID) void;
pub extern fn igDockBuilderSetNodePos(node_id: c.ImGuiID, pos: ImVec2) void;
pub extern fn igDockBuilderSetNodeSize(node_id: c.ImGuiID, size: ImVec2) void;
pub extern fn igDockBuilderSplitNode(node_id: c.ImGuiID, split_dir: c.ImGuiDir, size_ratio_for_node_at_dir: f32, out_id_at_dir: *c.ImGuiID, out_id_at_opposite_dir: *c.ImGuiID) c.ImGuiID;
pub extern fn igDockBuilderDockWindow(window_name: [*:0]const u8, node_id: c.ImGuiID) void;
pub extern fn igDockBuilderFinish(node_id: c.ImGuiID) void;

/// The window of this title, once a frame has begun it (imgui_internal.h).
pub extern fn igFindWindowByName(name: [*:0]const u8) ?*anyopaque;

/// The id of the widget the keyboard focus is on, 0 when none has it (imgui_internal.h).
pub extern fn igGetFocusID() c.ImGuiID;

/// Text with Zig formatting. Long text is cut.
pub fn textf(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    c.igTextUnformatted(labelf(&buf, fmt, args).ptr);
}

pub fn textColoredf(col: ImVec4, comptime fmt: []const u8, args: anytype) void {
    c.igPushStyleColor(c.ImGuiCol_Text, c.igColorConvertFloat4ToU32(col));
    textf(fmt, args);
    c.igPopStyleColor();
}

/// A label for a widget, formatted into `buf`.
pub fn labelf(buf: []u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    const room = buf[0 .. buf.len - 1];
    const s = std.mem.print(room, fmt, args) catch room;
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

/// ASCII case-insensitive substring search; null when `needle` is not in `hay`.
pub fn indexOfIgnoreCase(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (needle.len > hay.len) return null;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return i;
    }
    return null;
}

pub fn imageRef(view: sokol.gfx.View) c.ImTextureRef {
    return .{ ._TexData = null, ._TexID = simgui.imtextureid(view) };
}

pub fn itemCentre() ImVec2 {
    const lo = c.igGetItemRectMin();
    const hi = c.igGetItemRectMax();
    return .{ .x = 0.5 * (lo.x + hi.x), .y = 0.5 * (lo.y + hi.y) };
}

pub fn payloadSid(pl: *const c.ImGuiPayload) u32 {
    const p: [*]const u8 = @ptrCast(pl.Data.?);
    return std.mem.readInt(u32, p[0..4], .little);
}

pub fn payloadPath(pl: *const c.ImGuiPayload) []const u8 {
    const p: [*]const u8 = @ptrCast(pl.Data.?);
    return std.mem.sliceTo(p[0..@intCast(pl.DataSize)], 0);
}

pub inline fn io() *c.ImGuiIO {
    return c.igGetIO();
}

pub inline fn ctrlChord(key: c.ImGuiKey) c.ImGuiKeyChord {
    return @as(c.ImGuiKeyChord, c.ImGuiMod_Ctrl) | @as(c.ImGuiKeyChord, key);
}

pub inline fn ctrlShiftChord(key: c.ImGuiKey) c.ImGuiKeyChord {
    return @as(c.ImGuiKeyChord, c.ImGuiMod_Ctrl) | @as(c.ImGuiKeyChord, c.ImGuiMod_Shift) | @as(c.ImGuiKeyChord, key);
}
