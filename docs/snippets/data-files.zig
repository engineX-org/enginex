const e = @import("enginex");
const std = @import("std");

const scene = e.scene;
const m = e.math;
const gpa = std.testing.allocator;

const rock_text = @embedFile("project/styles/rock_mine.style");
const files = [_]scene.EmbeddedFile{.{ .path = "styles/rock_mine.style", .bytes = rock_text }};
const embedded: scene.EmbeddedSource = .{ .files = &files };

// ANCHOR: style
pub const TerrainStyle = struct {
    kind: enum { rock, plank, timber } = .rock,
    fill: m.Color = .white,
    rock: []const u8 = "",
    rock_tint: m.Color = .white,
    walkway: []const u8 = "",
    roughness: f32 = 1,
    tufts: bool = false,

    pub const scene_hints = .{
        .rock = .{ .asset = .texture, .when = .{ .kind = .{.rock} } },
        .rock_tint = .{ .when = .{ .kind = .{.rock} } },
        .walkway = .{ .asset = .texture, .when = .{ .kind = .{ .plank, .timber } } },
        .roughness = .{ .min = 0, .max = 10, .step = 0.5 },
    };
};
// ANCHOR_END: style

test "data files: a store reads a style once and writes it back as it was" {
    var diag: scene.Diag = .{};
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const writer = &out.writer;

    // ANCHOR: store
    var styles = scene.Store(TerrainStyle).init(gpa, embedded.source());
    defer styles.deinit();
    const style = try styles.get("styles/rock_mine.style", &diag);
    try scene.Store(TerrainStyle).writeText(writer, style);
    // ANCHOR_END: store

    try std.testing.expectEqual(@as(f32, 5), style.roughness);
    try std.testing.expectEqualStrings("art/rock_mine.png", style.rock);
    try std.testing.expectEqual(style, try styles.get("styles/rock_mine.style", &diag));
    try std.testing.expectEqualStrings(rock_text, out.written());
}

test "data files: a field with a when hint names its sibling" {
    var styles = scene.Store(TerrainStyle).init(gpa, embedded.source());
    defer styles.deinit();
    const set = styles.dataSet("style", ".style");
    try std.testing.expect(set.owns("styles/rock_mine.style"));
    for (set.fields.fields) |f| {
        if (!std.mem.eql(u8, f.name, "walkway")) continue;
        try std.testing.expectEqualStrings("kind", f.hint.when.?.field);
        try std.testing.expectEqual(@as(usize, 2), f.hint.when.?.values.len);
    }
    if (comptime e.build_options.editor) try expectHidden(&styles, &set.fields);
}

fn expectHidden(styles: *scene.Store(TerrainStyle), fields: *const scene.Field) !void {
    var diag: scene.Diag = .{};
    const style = try styles.get("styles/rock_mine.style", &diag);
    const bytes = std.mem.asBytes(style);
    for (fields.fields) |*f| {
        const shown = e.editor.fields.shown(fields, bytes, f);
        if (std.mem.eql(u8, f.name, "walkway")) try std.testing.expect(!shown);
        if (std.mem.eql(u8, f.name, "rock")) try std.testing.expect(shown);
    }
}
