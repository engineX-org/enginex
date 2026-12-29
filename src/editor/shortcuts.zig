//! `Primary` is Cmd on macOS and Ctrl elsewhere. Dear ImGui reports Cmd as its Ctrl modifier on macOS,
//! so one chord serves every platform.
const builtin = @import("builtin");
const ig = @import("ig.zig");
const c = ig.c;

pub const primary_name = if (builtin.os.tag == .macos) "Cmd" else "Ctrl";

const Mod = enum { none, primary, primary_shift };

const Spec = struct { key: c.ImGuiKey, mod: Mod, name: []const u8 };

pub const Shortcut = enum {
    open,
    save,
    undo,
    redo,
    redo_alt,
    cut,
    copy,
    paste,
    duplicate,
    delete,
    frame,
    frame_all,
    rename,
    select_all,
    select_tool,
    move_tool,
    rotate_tool,
    scale_tool,
    restart,

    fn spec(s: Shortcut) Spec {
        return switch (s) {
            .open => .{ .key = c.ImGuiKey_O, .mod = .primary, .name = "O" },
            .save => .{ .key = c.ImGuiKey_S, .mod = .primary, .name = "S" },
            .undo => .{ .key = c.ImGuiKey_Z, .mod = .primary, .name = "Z" },
            .redo => .{ .key = c.ImGuiKey_Z, .mod = .primary_shift, .name = "Z" },
            .redo_alt => .{ .key = c.ImGuiKey_Y, .mod = .primary, .name = "Y" },
            .cut => .{ .key = c.ImGuiKey_X, .mod = .primary, .name = "X" },
            .copy => .{ .key = c.ImGuiKey_C, .mod = .primary, .name = "C" },
            .paste => .{ .key = c.ImGuiKey_V, .mod = .primary, .name = "V" },
            .duplicate => .{ .key = c.ImGuiKey_D, .mod = .primary, .name = "D" },
            .delete => .{ .key = c.ImGuiKey_Delete, .mod = .none, .name = "Del" },
            .frame => .{ .key = c.ImGuiKey_F, .mod = .none, .name = "F" },
            .frame_all => .{ .key = c.ImGuiKey_Home, .mod = .none, .name = "Home" },
            .rename => .{ .key = c.ImGuiKey_F2, .mod = .none, .name = "F2" },
            .select_all => .{ .key = c.ImGuiKey_A, .mod = .primary, .name = "A" },
            .select_tool => .{ .key = c.ImGuiKey_Escape, .mod = .none, .name = "Esc" },
            .move_tool => .{ .key = c.ImGuiKey_W, .mod = .none, .name = "W" },
            .rotate_tool => .{ .key = c.ImGuiKey_E, .mod = .none, .name = "E" },
            .scale_tool => .{ .key = c.ImGuiKey_R, .mod = .none, .name = "R" },
            .restart => .{ .key = c.ImGuiKey_R, .mod = .primary, .name = "R" },
        };
    }

    /// True on the frame the shortcut's key goes down. A shortcut without a modifier does not fire
    /// while Ctrl or Cmd is held.
    pub fn pressed(s: Shortcut) bool {
        const sp = s.spec();
        return switch (sp.mod) {
            .none => c.igIsKeyPressed(sp.key) and !ig.io().*.KeyCtrl and !ig.io().*.KeySuper,
            .primary => c.igIsKeyChordPressed(ig.ctrlChord(sp.key)),
            .primary_shift => c.igIsKeyChordPressed(ig.ctrlShiftChord(sp.key)),
        };
    }

    /// Writes the shortcut's text into `buf` and returns a slice of it: "Cmd+S" on macOS, "Ctrl+S"
    /// elsewhere.
    pub fn label(s: Shortcut, buf: []u8) [:0]const u8 {
        const sp = s.spec();
        return switch (sp.mod) {
            .none => ig.labelf(buf, "{s}", .{sp.name}),
            .primary => ig.labelf(buf, "{s}+{s}", .{ primary_name, sp.name }),
            .primary_shift => ig.labelf(buf, "{s}+Shift+{s}", .{ primary_name, sp.name }),
        };
    }
};

pub const Modifier = enum {
    erase,

    pub fn held(mod: Modifier) bool {
        return switch (mod) {
            .erase => ig.io().*.KeyShift,
        };
    }

    pub fn name(mod: Modifier) []const u8 {
        return switch (mod) {
            .erase => "Shift",
        };
    }
};
