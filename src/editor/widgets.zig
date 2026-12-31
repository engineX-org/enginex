//! The widgets the data file editors share (`AnimEditor`, `Skel2dEditor`): fields that commit one
//! edit when the typing or the drag ends, and a name for every widget so that a scripted session or a
//! test finds where it was drawn.
//!
//!     var w: widgets.State = .{};
//!     w.begin();                                          // once per frame, before the first widget
//!     if (w.floatField("speed", .{}, "speed", clip.speed, 80, "%.3f")) |v| try edit.setSpeed(v);
//!     const at = w.rect("speed");                         // x, y, w, h in ImGui points, or null
const ig = @import("ig.zig");
const std = @import("std");
const c = ig.c;

const Mark = struct { key: [80]u8 = undefined, len: u8 = 0, rect: [4]f32 = @splat(0) };

const Pending = struct {
    id: c.ImGuiID = 0,
    f: f32 = 0,
    text: [160:0]u8 = @splat(0),
};

pub const State = struct {
    pend: Pending = .{},
    marks: [512]Mark = undefined,
    mark_n: usize = 0,
    tip: [1024]u8 = undefined,
    tip_len: usize = 0,

    pub fn begin(s: *State) void {
        s.mark_n = 0;
        s.tip_len = 0;
    }

    /// Shows `text` as the tooltip of the hovered item, wrapped, and keeps it for `tooltip`.
    pub fn showTip(s: *State, text: []const u8) void {
        s.tip_len = @min(text.len, s.tip.len - 1);
        @memcpy(s.tip[0..s.tip_len], text[0..s.tip_len]);
        s.tip[s.tip_len] = 0;
        if (!c.igBeginTooltip()) return;
        defer c.igEndTooltip();
        c.igPushTextWrapPos(c.igGetFontSize() * 30);
        c.igTextUnformatted(&s.tip);
        c.igPopTextWrapPos();
    }

    /// The text of the tooltip the last frame showed with `showTip`, empty when it showed none.
    pub fn tooltip(s: *const State) []const u8 {
        return s.tip[0..s.tip_len];
    }

    /// Where the widget called `key` was drawn in the last frame: x, y, w, h in ImGui points.
    pub fn rect(s: *const State, key: []const u8) ?[4]f32 {
        for (s.marks[0..s.mark_n]) |*mk| if (std.mem.eql(u8, mk.key[0..mk.len], key)) return mk.rect;
        return null;
    }

    pub fn markRect(s: *State, r: [4]f32, comptime fmt: []const u8, args: anytype) void {
        if (s.mark_n == s.marks.len) return;
        const mk = &s.marks[s.mark_n];
        const key = std.mem.print(&mk.key, fmt, args) catch return;
        mk.len = @intCast(key.len);
        mk.rect = r;
        s.mark_n += 1;
    }

    pub fn mark(s: *State, comptime fmt: []const u8, args: anytype) void {
        const lo = c.igGetItemRectMin();
        const hi = c.igGetItemRectMax();
        s.markRect(.{ lo.x, lo.y, hi.x - lo.x, hi.y - lo.y }, fmt, args);
    }

    pub fn button(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8) bool {
        const hit = c.igButton(label.ptr);
        s.mark(key, args);
        return hit;
    }

    pub fn smallButton(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8) bool {
        const hit = c.igSmallButton(label.ptr);
        s.mark(key, args);
        return hit;
    }

    pub fn checkbox(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8, current: bool) ?bool {
        var on = current;
        const hit = c.igCheckbox(label.ptr, &on);
        s.mark(key, args);
        return if (hit) on else null;
    }

    /// A number field. The new value comes back once, when the edit ends and the value changed.
    // zlinter-disable-next-line max_positional_args - the comptime key and the anytype args cannot move into an options struct
    pub fn floatField(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8, current: f32, width: f32, format: [:0]const u8) ?f32 {
        const id = c.igGetID(label.ptr);
        var v = if (s.pend.id == id) s.pend.f else current;
        c.igSetNextItemWidth(width);
        _ = c.igInputFloatEx(label.ptr, &v, 0, 0, format.ptr, 0);
        s.mark(key, args);
        if (c.igIsItemActive()) {
            s.pend.id = id;
            s.pend.f = v;
            return null;
        }
        if (s.pend.id != id) return null;
        const done = c.igIsItemDeactivatedAfterEdit();
        s.pend.id = 0;
        if (done and v != current and !std.math.isNan(v)) return v;
        return null;
    }

    /// A text field. The new text comes back once, when the edit ends and the text changed; it is
    /// valid until the next field is edited.
    pub fn textField(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, width: f32) ?[]const u8 {
        const id = c.igGetID(label.ptr);
        var buf: [160:0]u8 = @splat(0);
        if (s.pend.id == id) {
            buf = s.pend.text;
        } else {
            const n = @min(current.len, buf.len - 1);
            @memcpy(buf[0..n], current[0..n]);
        }
        c.igSetNextItemWidth(width);
        _ = c.igInputText(label.ptr, &buf, buf.len, c.ImGuiInputTextFlags_AutoSelectAll);
        s.mark(key, args);
        if (c.igIsItemActive()) {
            s.pend.id = id;
            s.pend.text = buf;
            return null;
        }
        if (s.pend.id != id) return null;
        const done = c.igIsItemDeactivatedAfterEdit();
        s.pend.id = 0;
        const typed = std.mem.sliceTo(&s.pend.text, 0);
        if (done and !std.mem.eql(u8, typed, current)) return typed;
        return null;
    }

    /// A list to pick from. Each option is named `opt:<option>` while the list is open. Returns the
    /// index of the option picked in this frame.
    // zlinter-disable-next-line max_positional_args - the comptime key and the anytype args cannot move into an options struct
    pub fn combo(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8, current: []const u8, options: []const []const u8, width: f32) ?usize {
        var pb: [96]u8 = undefined;
        var picked: ?usize = null;
        c.igSetNextItemWidth(width);
        const is_open = c.igBeginCombo(label.ptr, ig.labelf(&pb, "{s}", .{current}).ptr, 0);
        s.mark(key, args);
        if (is_open) {
            for (options, 0..) |o, i| {
                var ob: [96]u8 = undefined;
                c.igPushIDInt(@intCast(i));
                const shown = if (o.len == 0) "(none)" else o;
                if (c.igSelectableEx(ig.labelf(&ob, "{s}", .{shown}).ptr, std.mem.eql(u8, o, current), 0, ig.v2(0, 0))) picked = i;
                s.mark("opt:{s}", .{o});
                c.igPopID();
            }
            c.igEndCombo();
        }
        return picked;
    }

    // zlinter-disable-next-line max_positional_args - the comptime key, the anytype args and the type parameter cannot move into an options struct
    pub fn enumCombo(s: *State, comptime key: []const u8, args: anytype, label: [:0]const u8, E: type, current: E, width: f32) ?E {
        const vals = comptime std.enums.values(E);
        var names: [vals.len][]const u8 = undefined;
        inline for (vals, 0..) |v, i| names[i] = @tagName(v);
        const picked = s.combo(key, args, label, @tagName(current), &names, width) orelse return null;
        return vals[picked];
    }
};
