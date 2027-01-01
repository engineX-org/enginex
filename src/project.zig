//! The project settings of a game, in `project.zon` in its project folder: the window, the canvas, the
//! scene the game starts on, the bindings of its input actions and which collision layers touch. The runner reads the file when the
//! game starts, from the project folder in a build that has one and from the files compiled in otherwise,
//! so a change needs no rebuild. A game with no file runs with the defaults of `Project`.
//!
//!     .{
//!         .version = 1,
//!         .window = .{ .title = "Crate", .width = 1280, .height = 720 },
//!         .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer },
//!         .start_scene = "scenes/main.scene",
//!         .actions = .{
//!             .jump = .{ .{ .key = .SPACE }, .{ .button = .a } },
//!             .left = .{ .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } },
//!             .fire = .{ .{ .mouse = .left } },
//!         },
//!         .collisions = .{
//!             .player = .{ .world, .pickup },
//!             .enemy = .{ .world, .player },
//!         },
//!     }
//!
//! Every field but `.version` may be left out. An action is a tag of the enum of an `input.ActionMap`
//! field of the game type. The runner gives each action of the file its bindings after the game is made,
//! in place of the ones the game bound in code, and stops with the file and the line when no map of the
//! game has the action. An action the file does not name keeps its bindings from code.
//!
//! A row of `.collisions` is a collision layer and the layers it touches. The layers are the tags of the
//! enum the game makes its colliders with, and `collisionMatrix` gives the matrix for `physics2d.install`
//! and `physics3d.install`. The runner logs a warning at the start of a game whose file has `.collisions`
//! while its physics runs with another matrix or with none. A game that is its own editor host keeps
//! its colliders in its own registry, so the runner does not warn it about a file with no collider.
const gfx = @import("gfx.zig");
const input = @import("input.zig");
const log = @import("log.zig");
const physics_layers = @import("physics2d/layers.zig");
const reflect = @import("scene/reflect.zig");
const scene_parse = @import("scene/parse.zig");
const source = @import("scene/source.zig");
const std = @import("std");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const file_name = "project.zon";

pub const Error = error{ InvalidProject, OutOfMemory };

pub const Window = struct {
    /// The window title. Empty: the name of the game, `Options.name`.
    title: []const u8 = "",
    /// The window size in points. `--res` overrides it for one run.
    width: i32 = 1600,
    height: i32 = 900,
};

pub const Action = struct {
    name: []const u8,
    sources: []const input.Source,
    /// Where the action is in the file, from 1. 0 for an action that no file gave.
    line: u32 = 0,
    column: u32 = 0,
};

/// A collision layer and the layers it touches.
pub const Collision = struct {
    layer: []const u8,
    with: []const []const u8,
    /// Where the row is in the file, from 1. 0 for a row that no file gave.
    line: u32 = 0,
    column: u32 = 0,
};

pub const Project = struct {
    window: Window = .{},
    /// The canvas: its size in canvas units, how it fills a window of another shape and whether a canvas unit
    /// takes a whole number of pixels. The HUD, the 2D world, the 3D scene, the mouse position, screenshots
    /// and the editor's Game view follow it. A headless run draws at `view.base`.
    view: gfx.ViewPolicy = .{},
    /// The scene the runner loads first, relative to the project folder. Empty: the game owns its world.
    start_scene: []const u8 = "",
    actions: []const Action = &.{},
    /// Which collision layers touch. Two layers touch when either row names the other.
    collisions: []const Collision = &.{},

    /// Reads the text of a `project.zon`. Strings and lists go to `arena`. A failure leaves in `diag` the
    /// file `name`, the line and the column, and what is wrong there.
    pub fn parse(o: struct { gpa: Allocator, arena: Allocator, name: []const u8 = file_name, text: [:0]const u8, diag: *reflect.Diag }) Error!Project {
        var parsed = scene_parse.parse(o.gpa, o.name, o.text, o.diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidScene, error.FileNotFound => return error.InvalidProject,
        };
        defer parsed.deinit(o.gpa);
        var no_removes: std.ArrayList(std.zig.Zoir.Node.Index) = .empty;
        var ctx: reflect.ReadCtx = .{ .arena = o.arena, .doc = parsed.doc(o.name), .diag = o.diag, .gpa = o.gpa, .unknown_removes = &no_removes };
        var p: Project = .{};
        p.read(&ctx) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidScene, error.FileNotFound => return error.InvalidProject,
        };
        return p;
    }

    fn read(p: *Project, ctx: *reflect.ReadCtx) scene_parse.LoadError!void {
        const root = try scene_parse.Pairs.of(ctx, .root, "the file");
        try scene_parse.checkVersion(ctx, root);
        for (root.names, 0..) |_, i| {
            const key = root.name(ctx, i);
            const node = root.val(i);
            if (std.mem.eql(u8, key, "version")) continue;
            if (std.mem.eql(u8, key, "window")) {
                try reflect.readValue(Window, .{ .ctx = ctx, .node = node, .out = &p.window, .into = .existing });
                if (p.window.width <= 0 or p.window.height <= 0) return ctx.fail(ctx.doc.loc(node), "the window is {d} by {d}; both sides are at least 1", .{ p.window.width, p.window.height });
            } else if (std.mem.eql(u8, key, "view")) {
                try reflect.readValue(gfx.ViewPolicy, .{ .ctx = ctx, .node = node, .out = &p.view, .into = .existing });
                if (p.view.base.w <= 0 or p.view.base.h <= 0) return ctx.fail(ctx.doc.loc(node), "the base of the view is {d} by {d}; both sides are at least 1", .{ p.view.base.w, p.view.base.h });
            } else if (std.mem.eql(u8, key, "start_scene")) {
                try reflect.readValue([]const u8, .{ .ctx = ctx, .node = node, .out = &p.start_scene, .into = .fresh });
            } else if (std.mem.eql(u8, key, "actions")) {
                const pairs = try scene_parse.Pairs.of(ctx, node, ".actions");
                const actions = try ctx.arena.alloc(Action, pairs.names.len);
                for (actions, 0..) |*a, k| {
                    const at = ctx.doc.nameLoc(pairs.val(k));
                    a.* = .{ .name = try ctx.arena.dupe(u8, pairs.name(ctx, k)), .sources = &.{}, .line = @intCast(at.line + 1), .column = @intCast(at.column + 1) };
                    try reflect.readValue([]const input.Source, .{ .ctx = ctx, .node = pairs.val(k), .out = &a.sources, .into = .fresh });
                    if (a.sources.len > input.max_sources) return ctx.fail(at, "the action .{s} has {d} bindings; an action takes at most {d}", .{ a.name, a.sources.len, input.max_sources });
                }
                p.actions = actions;
            } else if (std.mem.eql(u8, key, "collisions")) {
                const pairs = try scene_parse.Pairs.of(ctx, node, ".collisions");
                const rows = try ctx.arena.alloc(Collision, pairs.names.len);
                for (rows, 0..) |*row, k| {
                    const at = ctx.doc.nameLoc(pairs.val(k));
                    const items: std.zig.Zoir.Node.Index.Range = switch (pairs.val(k).get(ctx.doc.zoir)) {
                        .array_literal => |range| range,
                        .empty_literal => .{ .start = pairs.val(k), .len = 0 },
                        else => return ctx.fail(ctx.doc.loc(pairs.val(k)), "expected a list of layers, as .{{ .world, .pickup }}", .{}),
                    };
                    const with = try ctx.arena.alloc([]const u8, items.len);
                    for (with, 0..) |*name, j| {
                        const item = items.at(@intCast(j));
                        name.* = switch (item.get(ctx.doc.zoir)) {
                            .enum_literal => |tag| try ctx.arena.dupe(u8, tag.get(ctx.doc.zoir)),
                            else => return ctx.fail(ctx.doc.loc(item), "expected a layer, as .world", .{}),
                        };
                    }
                    row.* = .{ .layer = try ctx.arena.dupe(u8, pairs.name(ctx, k)), .with = with, .line = @intCast(at.line + 1), .column = @intCast(at.column + 1) };
                }
                p.collisions = rows;
            } else return ctx.fail(ctx.doc.nameLoc(node), "unknown field .{s} (a project file has: version, window, view, start_scene, actions, collisions)", .{key});
        }
    }

    /// Reads `project.zon` from `files`. A source without the file gives the defaults.
    pub fn load(o: struct { gpa: Allocator, arena: Allocator, files: source.Source, diag: *reflect.Diag }) Error!Project {
        const text = o.files.read(o.gpa, file_name) orelse return .{};
        defer o.gpa.free(text);
        return Project.parse(.{ .gpa = o.gpa, .arena = o.arena, .text = text, .diag = o.diag });
    }

    /// The text of the file as the editor saves it: the window, the view, then the start scene, the
    /// actions and the collisions when there are any. `parse` of it gives `p` again.
    pub fn write(p: *const Project, w: *Writer) reflect.WriteError!void {
        var dummy: u8 = 0;
        const names: reflect.EntityNames = .{ .ctx = &dummy, .idOf = noEntity };
        try w.writeAll(".{\n    .version = 1,\n    .window = .{ ");
        if (p.window.title.len > 0) try w.print(".title = \"{f}\", ", .{std.zig.fmtString(p.window.title)});
        try w.print(".width = {d}, .height = {d} }},\n    .view = ", .{ p.window.width, p.window.height });
        try reflect.writeValue(gfx.ViewPolicy, w, names, &p.view);
        try w.writeAll(",\n");
        if (p.start_scene.len > 0) try w.print("    .start_scene = \"{f}\",\n", .{std.zig.fmtString(p.start_scene)});
        if (p.actions.len > 0) {
            try w.writeAll("    .actions = .{\n");
            for (p.actions) |a| {
                try w.print("        .{f} = ", .{std.zig.fmtId(a.name)});
                try reflect.writeValue([]const input.Source, w, names, &a.sources);
                try w.writeAll(",\n");
            }
            try w.writeAll("    },\n");
        }
        if (p.collisions.len > 0) {
            try w.writeAll("    .collisions = .{\n");
            for (p.collisions) |row| {
                try w.print("        .{f} = .{{", .{std.zig.fmtId(row.layer)});
                for (row.with, 0..) |name, i| try w.print("{s} .{f}", .{ if (i == 0) "" else ",", std.zig.fmtId(name) });
                try w.writeAll(if (row.with.len == 0) "},\n" else " },\n");
            }
            try w.writeAll("    },\n");
        }
        try w.writeAll("}\n");
    }

    /// The bindings the file gives the action `name`, or null when it does not name the action.
    pub fn action(p: *const Project, name: []const u8) ?[]const input.Source {
        for (p.actions) |a| if (std.mem.eql(u8, a.name, name)) return a.sources;
        return null;
    }

    /// Whether the file lets the layers `a` and `b` touch: the row of one names the other.
    pub fn touches(p: *const Project, a: []const u8, b: []const u8) bool {
        for (p.collisions) |row| {
            const other = if (std.mem.eql(u8, row.layer, a)) b else if (std.mem.eql(u8, row.layer, b)) a else continue;
            for (row.with) |name| if (std.mem.eql(u8, name, other)) return true;
        }
        return false;
    }

    /// The collision matrix the file gives the layers of `Layer`, the enum the game makes its colliders
    /// with, for `physics2d.install` and `physics3d.install`. A file with no `.collisions` gives a matrix
    /// in which no two layers touch. A layer that `Layer` lacks is logged with the file and the line.
    pub fn collisionMatrix(p: *const Project, Layer: type) error{InvalidProject}!physics_layers.Layers(Layer).Matrix {
        var matrix = physics_layers.Layers(Layer).Matrix.none();
        for (p.collisions) |row| {
            const layer = std.meta.stringToEnum(Layer, row.layer) orelse return noLayer(Layer, row, row.layer);
            for (row.with) |name| matrix.collide(layer, std.meta.stringToEnum(Layer, name) orelse return noLayer(Layer, row, name));
        }
        return matrix;
    }
};

fn noLayer(Layer: type, row: Collision, name: []const u8) error{InvalidProject} {
    const layers = comptime blk: {
        var out: []const u8 = "";
        for (@typeInfo(Layer).@"enum".field_names, 0..) |tag, i| out = out ++ (if (i > 0) ", " else "") ++ tag;
        break :blk out;
    };
    log.err(file_name ++ ":{d}:{d}: error: the game has no collision layer .{s} (its layers are: " ++ layers ++ ")\n", .{ row.line, row.column, name });
    return error.InvalidProject;
}

fn noEntity(_: *anyopaque, _: reflect.Entity) error{UnsavedReference}!?u32 {
    return null;
}

const canonical: [:0]const u8 =
    \\.{
    \\    .version = 1,
    \\    .window = .{ .title = "Crate \"two\"", .width = 1280, .height = 720 },
    \\    .view = .{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer },
    \\    .start_scene = "scenes/main.scene",
    \\    .actions = .{
    \\        .jump = .{ .{ .key = .SPACE }, .{ .button = .a } },
    \\        .left = .{ .{ .key = .A }, .{ .axis = .{ .axis = .left_x, .dir = -1 } } },
    \\        .fire = .{ .{ .mouse = .left } },
    \\    },
    \\    .collisions = .{
    \\        .player = .{ .world, .pickup },
    \\        .enemy = .{ .world, .player },
    \\        .pickup = .{},
    \\    },
    \\}
    \\
;

test "project: (a file format, too many inputs to reach through a game) a file holds the window, the view, the start scene, the actions and the collisions, and is written back as it was read" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var diag: reflect.Diag = .{};
    const p = try Project.parse(.{ .gpa = std.testing.allocator, .arena = arena_state.allocator(), .text = canonical, .diag = &diag });
    try std.testing.expectEqualStrings("Crate \"two\"", p.window.title);
    try std.testing.expectEqual(@as(i32, 1280), p.window.width);
    try std.testing.expectEqual(@as(i32, 720), p.window.height);
    try std.testing.expectEqual(gfx.ViewPolicy{ .base = .{ .w = 320, .h = 180 }, .aspect = .keep, .scale = .integer }, p.view);
    try std.testing.expectEqualStrings("scenes/main.scene", p.start_scene);
    try std.testing.expectEqual(@as(usize, 3), p.actions.len);
    try std.testing.expectEqualStrings("left", p.actions[1].name);
    try std.testing.expectEqual(@as(u32, 8), p.actions[1].line);
    try std.testing.expectEqual(input.Source{ .axis = .{ .axis = .left_x, .dir = -1 } }, p.actions[1].sources[1]);
    try std.testing.expectEqual(input.Source{ .mouse = .left }, p.actions[2].sources[0]);
    const Layer = enum { world, player, enemy, pickup };
    const matrix = try p.collisionMatrix(Layer);
    for (std.enums.values(Layer)) |a| {
        for (std.enums.values(Layer)) |b| {
            const pair = [2]Layer{ a, b };
            const touch = for ([_][2]Layer{ .{ .player, .world }, .{ .player, .pickup }, .{ .enemy, .world }, .{ .enemy, .player } }) |want| {
                if (std.meta.eql(want, pair) or std.meta.eql(want, [2]Layer{ b, a })) break true;
            } else false;
            try std.testing.expectEqual(touch, matrix.collides(a, b));
        }
    }
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try p.write(&out.writer);
    try std.testing.expectEqualStrings(canonical, out.written());
}

test "project: a file with only a version gives the defaults, and they are written in full" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var diag: reflect.Diag = .{};
    const p = try Project.parse(.{ .gpa = std.testing.allocator, .arena = arena_state.allocator(), .text = ".{ .version = 1 }", .diag = &diag });
    try std.testing.expectEqual(Window{}, p.window);
    try std.testing.expectEqual(gfx.ViewPolicy{}, p.view);
    try std.testing.expectEqualStrings("", p.start_scene);
    try std.testing.expectEqual(@as(usize, 0), p.actions.len);
    try std.testing.expectEqual((try p.collisionMatrix(enum { world, player })).rows, @as([physics_layers.max_layers]u64, @splat(0)));
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try p.write(&out.writer);
    try std.testing.expectEqualStrings(
        \\.{
        \\    .version = 1,
        \\    .window = .{ .width = 1600, .height = 900 },
        \\    .view = .{ .base = .{ .w = 1280, .h = 720 }, .aspect = .expand, .scale = .fractional },
        \\}
        \\
    , out.written());
}

test "project: a file that is wrong fails with its name, the line, the column and the reason" {
    const cases = [_]struct { text: [:0]const u8, message: []const u8 }{
        .{ .text = ".{ .window = .{} }", .message = "project.zon:1:1: error: missing .version" },
        .{ .text = ".{ .version = 2 }", .message = "project.zon:1:15: error: unsupported version 2 (this build reads 1)" },
        .{ .text = ".{ .version = 1,\n .title = \"x\" }", .message = "project.zon:2:3: error: unknown field .title (a project file has: version, window, view, start_scene, actions, collisions)" },
        .{ .text = ".{ .version = 1, .window = .{ .width = 0 } }", .message = "project.zon:1:28: error: the window is 0 by 900; both sides are at least 1" },
        .{ .text = ".{ .version = 1, .view = .{ .base = .{ .w = 320, .h = 0 } } }", .message = "project.zon:1:26: error: the base of the view is 320 by 0; both sides are at least 1" },
        .{ .text = ".{ .version = 1,\n .actions = .{\n  .jump = .{ .{ .key = .SPACEBAR } },\n } }", .message = "project.zon:3:24: error: unknown value .SPACEBAR for Keycode (expected one of: .INVALID, .SPACE," },
        .{ .text = ".{ .version = 1, .actions = .{ .jump = .{ .{ .wheel = .up } } } }", .message = "project.zon:1:47: error: unknown variant .wheel of Source (expected one of: .key, .button, .axis, .mouse)" },
        .{ .text = ".{ .version = 1, .actions = .{ .a = .{ .{ .key = .A }, .{ .key = .B }, .{ .key = .C }, .{ .key = .D }, .{ .key = .E }, .{ .key = .F }, .{ .key = .G }, .{ .key = .H }, .{ .key = .I } } } }", .message = "project.zon:1:33: error: the action .a has 9 bindings; an action takes at most 8" },
        .{ .text = ".{ .version = 1, .collisions = .{ .player = .world } }", .message = "project.zon:1:45: error: expected a list of layers, as .{ .world, .pickup }" },
        .{ .text = ".{ .version = 1, .collisions = .{ .player = .{ .world, \"pickup\" } } }", .message = "project.zon:1:56: error: expected a layer, as .world" },
        .{ .text = ".{ .version = 1, ", .message = "project.zon:1:18: error: expected" },
    };
    for (cases) |c| {
        var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena_state.deinit();
        var diag: reflect.Diag = .{};
        try std.testing.expectError(error.InvalidProject, Project.parse(.{ .gpa = std.testing.allocator, .arena = arena_state.allocator(), .text = c.text, .diag = &diag }));
        std.testing.expect(std.mem.startsWith(u8, diag.message(), c.message)) catch |err| {
            log.err("project: want {s}\n got {s}\n", .{ c.message, diag.message() });
            return err;
        };
    }
}

test "project: a collision layer the game lacks, as a row or in a row, fails with the file, the line and the layers there are" {
    const Layer = enum { world, player };
    const cases = [_]struct { text: [:0]const u8, message: []const u8 }{
        .{ .text = ".{ .version = 1, .collisions = .{\n .player = .{ .world },\n .plyer = .{ .world } } }", .message = "project.zon:3:3: error: the game has no collision layer .plyer (its layers are: world, player)" },
        .{ .text = ".{ .version = 1, .collisions = .{\n .player = .{ .wrld } } }", .message = "project.zon:2:3: error: the game has no collision layer .wrld (its layers are: world, player)" },
    };
    for (cases) |c| {
        var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena_state.deinit();
        var diag: reflect.Diag = .{};
        const p = try Project.parse(.{ .gpa = std.testing.allocator, .arena = arena_state.allocator(), .text = c.text, .diag = &diag });
        log.expectErr(.{ .contains = c.message });
        try std.testing.expectError(error.InvalidProject, p.collisionMatrix(Layer));
        try std.testing.expect(log.endExpectedErr());
    }
}
