const behaviour = @import("../behaviour.zig");
const fileio = @import("../fileio.zig");
const ig = @import("ig.zig");
const std = @import("std");
const widgets = @import("widgets.zig");
const c = ig.c;

const Editor = @import("Editor.zig");
const NewComponent = @This();

pub const Kind = enum {
    component,
    action,

    fn title(k: Kind) [:0]const u8 {
        return switch (k) {
            .component => "New component",
            .action => "New action",
        };
    }

    fn list(k: Kind) []const u8 {
        return switch (k) {
            .component => "components",
            .action => "actions",
        };
    }
};

kind: Kind = .component,
shown: bool = false,
opening: bool = false,
name: [64:0]u8 = @splat(0),
message: [200:0]u8 = @splat(0),
marks: widgets.State = .{},

pub fn open(nc: *NewComponent, kind: Kind) void {
    nc.kind = kind;
    nc.shown = true;
    nc.opening = true;
    nc.name = @splat(0);
    nc.message = @splat(0);
}

/// The file name of the component `name`, without `.zig`: `EnemySpawner` gives `enemy_spawner`.
/// Null when it does not fit in `buf`.
pub fn fileStem(buf: []u8, name: []const u8) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    for (name, 0..) |ch, i| {
        const upper = std.ascii.isUpper(ch);
        const after_lower = i > 0 and std.ascii.isLower(name[i - 1]);
        const starts_word = i > 0 and i + 1 < name.len and std.ascii.isUpper(name[i - 1]) and std.ascii.isLower(name[i + 1]);
        if (upper and (after_lower or starts_word)) w.writeByte('_') catch return null;
        w.writeByte(std.ascii.toLower(ch)) catch return null;
    }
    return w.buffered();
}

/// The tuple is spaced as `zig fmt` spaces one. Null when the file has no such tuple. The caller frees the
/// text with `gpa`.
pub fn register(gpa: std.mem.Allocator, o: struct { source: [:0]const u8, list: []const u8, entry: []const u8 }) !?[]u8 {
    const Tag = std.zig.Token.Tag;
    const head = [_]Tag{ .keyword_pub, .keyword_const, .identifier, .equal, .period, .l_brace };
    const source = o.source;
    const entry = o.entry;
    var tokens = std.zig.Tokenizer.init(source);
    var matched: usize = 0;
    var depth: usize = 0;
    var prev: std.zig.Token = .{ .tag = .invalid, .loc = .{ .start = 0, .end = 0 } };
    var open_end: usize = 0;
    while (true) {
        const tok = tokens.next();
        if (tok.tag == .eof) return null;
        if (depth == 0) {
            const named = tok.tag != .identifier or std.mem.eql(u8, source[tok.loc.start..tok.loc.end], o.list);
            matched = if (tok.tag == head[matched] and named) matched + 1 else @intFromBool(tok.tag == head[0]);
            if (matched == head.len) {
                depth = 1;
                open_end = tok.loc.end;
            }
            prev = tok;
            continue;
        }
        if (tok.tag == .l_brace) depth += 1;
        if (tok.tag == .r_brace) depth -= 1;
        if (depth > 0) {
            prev = tok;
            continue;
        }
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        const at = if (prev.tag == .l_brace) tok.loc.start else prev.loc.end;
        if (prev.tag != .l_brace and prev.tag != .comma and at == tok.loc.start and !std.ascii.isWhitespace(source[open_end])) {
            try out.appendSlice(gpa, source[0..open_end]);
            try out.append(gpa, ' ');
            try out.appendSlice(gpa, source[open_end..at]);
            try out.appendSlice(gpa, ", ");
            try out.appendSlice(gpa, entry);
            try out.append(gpa, ' ');
            try out.appendSlice(gpa, source[at..]);
            return try out.toOwnedSlice(gpa);
        }
        try out.appendSlice(gpa, source[0..at]);
        if (prev.tag == .l_brace) {
            try out.appendSlice(gpa, entry);
        } else if (prev.tag == .comma) {
            const line = if (std.mem.findScalarLast(u8, source[0..prev.loc.start], '\n')) |nl| nl + 1 else 0;
            const indent = std.mem.findNone(u8, source[line..], " \t") orelse 0;
            try out.append(gpa, '\n');
            try out.appendSlice(gpa, source[line..][0..indent]);
            try out.appendSlice(gpa, entry);
            try out.append(gpa, ',');
        } else {
            try out.appendSlice(gpa, ", ");
            try out.appendSlice(gpa, entry);
        }
        try out.appendSlice(gpa, source[at..]);
        return try out.toOwnedSlice(gpa);
    }
}

pub fn declare(gpa: std.mem.Allocator, o: struct { source: [:0]const u8, list: []const u8, entry: []const u8 }) !?[]u8 {
    const Tag = std.zig.Token.Tag;
    const head = [_]Tag{ .keyword_pub, .keyword_const, .identifier, .equal };
    const source = o.source;
    var tokens = std.zig.Tokenizer.init(source);
    var matched: usize = 0;
    var depth: usize = 0;
    var first: usize = 0;
    while (true) {
        const tok = tokens.next();
        if (tok.tag == .eof) return null;
        if (matched < head.len) {
            const named = tok.tag != .identifier or std.mem.eql(u8, source[tok.loc.start..tok.loc.end], "components");
            matched = if (tok.tag == head[matched] and named) matched + 1 else @intFromBool(tok.tag == head[0]);
            if (matched == 1) first = tok.loc.start;
            continue;
        }
        switch (tok.tag) {
            .l_brace, .l_paren, .l_bracket => depth += 1,
            .r_brace, .r_paren, .r_bracket => depth -|= 1,
            else => {},
        }
        if (tok.tag != .semicolon or depth > 0) continue;
        const line = if (std.mem.findScalarLast(u8, source[0..first], '\n')) |nl| nl + 1 else 0;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.appendSlice(gpa, source[0..tok.loc.end]);
        try out.append(gpa, '\n');
        try out.appendSlice(gpa, source[line..][0 .. std.mem.findNone(u8, source[line..], " \t") orelse 0]);
        try out.appendSlice(gpa, "pub const ");
        try out.appendSlice(gpa, o.list);
        try out.appendSlice(gpa, " = .{");
        try out.appendSlice(gpa, o.entry);
        try out.appendSlice(gpa, "};");
        try out.appendSlice(gpa, source[tok.loc.end..]);
        return try out.toOwnedSlice(gpa);
    }
}

fn refuse(nc: *NewComponent, comptime fmt: []const u8, args: anytype) bool {
    nc.message = @splat(0);
    _ = std.mem.print(nc.message[0 .. nc.message.len - 1], fmt, args) catch nc.message[0..0];
    return false;
}

pub fn make(nc: *NewComponent, ed: *Editor, name: []const u8) bool {
    const what = @tagName(nc.kind);
    const list = nc.kind.list();
    const root = ed.opts.game_root;
    if (root.len == 0) return nc.refuse("this build does not know the game's root source file", .{});
    if (!std.zig.isValidId(name) or std.zig.primitives.isPrimitive(name) or std.mem.eql(u8, name, "_")) return nc.refuse("'{s}' is not a Zig identifier", .{name});
    const taken = switch (nc.kind) {
        .component => ed.doc.reg.find(name) != null,
        .action => behaviour.GameAction.scene_dynamic.find(name) != null,
    };
    if (taken) return nc.refuse("the game has {s} {s} called {s} already", .{ if (nc.kind == .action) "an" else "a", what, name });
    var stem_buf: [128]u8 = undefined;
    var file_buf: [140]u8 = undefined;
    var root_buf: [1100]u8 = undefined;
    var path_buf: [1100]u8 = undefined;
    const stem = fileStem(&stem_buf, name) orelse return nc.refuse("the name is too long", .{});
    const file = std.mem.print(&file_buf, "{s}.zig", .{stem}) catch return nc.refuse("the name is too long", .{});
    const root_z = std.mem.printSentinel(&root_buf, "{s}", .{root}, 0) catch return nc.refuse("the path of the root source file is too long", .{});
    const path = fileio.pathIn(&path_buf, std.Io.Dir.path.dirname(root) orelse ".", file) orelse return nc.refuse("the path of the root source file is too long", .{});
    if (fileio.exists(path)) return nc.refuse("{s} exists already", .{file});
    const bytes = fileio.readFile(root_z) orelse return nc.refuse("cannot read {s}", .{root});
    defer fileio.alloc.free(bytes);
    var entry_buf: [256]u8 = undefined;
    const entry = std.mem.print(&entry_buf, "@import(\"{s}\").{s}", .{ file, name }) catch return nc.refuse("the name is too long", .{});
    const source = ed.gpa.dupeSentinel(u8, bytes, 0) catch return nc.refuse("out of memory", .{});
    defer ed.gpa.free(source);
    const added = register(ed.gpa, .{ .source = source, .list = list, .entry = entry }) catch return nc.refuse("out of memory", .{});
    const registered = added orelse if (nc.kind == .action) declare(ed.gpa, .{ .source = source, .list = list, .entry = entry }) catch return nc.refuse("out of memory", .{}) else null;
    defer if (registered) |text| ed.gpa.free(text);
    var stub_buf: [1024]u8 = undefined;
    const made = switch (nc.kind) {
        .component => std.mem.print(&stub_buf,
            \\//! {s}, a component of the game. The editor lists it under Add component and shows its fields
            \\//! in the Inspector, each with its `///` comment as the tooltip.
            \\
            \\pub const {s} = struct {{
            \\    /// Replace this field with the component's own.
            \\    value: f32 = 0,
            \\}};
            \\
        , .{ name, name }),
        .action => std.mem.print(&stub_buf,
            \\//! {s}, a rule action of the game. The editor lists it in the `game` action of a rule and shows its
            \\//! fields in the Inspector, each with its `///` comment as the tooltip.
            \\const enginex = @import("enginex");
            \\
            \\pub const {s} = struct {{
            \\    /// Replace this field with the action's own.
            \\    value: f32 = 0,
            \\
            \\    /// Runs when a rule that holds the action does. `r.w` is the world, `r.self` the entity of the rule
            \\    /// and `r.other` the other entity of its trigger.
            \\    pub fn run(a: *const {s}, r: *enginex.behaviour.Run) void {{
            \\        _ = a;
            \\        _ = r;
            \\    }}
            \\}};
            \\
        , .{ name, name, name }),
    };
    const stub = made catch return nc.refuse("the name is too long", .{});
    if (!fileio.writeFile(path, stub)) return nc.refuse("cannot write {s}", .{path});
    const root_name = std.Io.Dir.path.basename(root);
    const text = registered orelse {
        ed.console.warn("new {s}: wrote {s}. {s} has no `pub const {s} = .{{ ... }};`, so add {s} to the game's {s} by hand", .{ what, file, root_name, list, entry, list });
        return true;
    };
    if (!fileio.writeFile(root_z, text)) return nc.refuse("wrote {s}, but cannot write {s}", .{ file, root });
    ed.console.info("new {s}: wrote {s} and added {s} to the {s} in {s}. Rebuild and restart to use it", .{ what, file, name, list, root_name });
    return true;
}

pub fn draw(nc: *NewComponent, ed: *Editor) void {
    nc.marks.begin();
    if (!nc.shown) return;
    if (nc.opening) {
        _ = c.igOpenPopup(nc.kind.title(), 0);
        nc.opening = false;
    }
    if (!c.igBeginPopupModal(nc.kind.title(), null, c.ImGuiWindowFlags_AlwaysAutoResize)) {
        nc.shown = false;
        return;
    }
    defer c.igEndPopup();
    c.igTextUnformatted(switch (nc.kind) {
        .component => "Name of the component, a Zig identifier such as Health",
        .action => "Name of the action, a Zig identifier such as AddPoints",
    });
    c.igSetNextItemWidth(360);
    if (c.igIsWindowAppearing()) c.igSetKeyboardFocusHere();
    const enter = c.igInputText("##name", &nc.name, nc.name.len, c.ImGuiInputTextFlags_EnterReturnsTrue);
    nc.marks.mark("name", .{});
    const message = std.mem.sliceTo(&nc.message, 0);
    if (message.len > 0) ig.textColoredf(ig.v4(1, 0.5, 0.45, 1), "{s}", .{message});
    const create = nc.marks.button("create", .{}, "Create") or enter;
    c.igSameLine();
    const cancel = nc.marks.button("cancel", .{}, "Cancel");
    const made = create and nc.make(ed, std.mem.sliceTo(&nc.name, 0));
    if (made or cancel) {
        nc.shown = false;
        c.igCloseCurrentPopup();
    }
}
