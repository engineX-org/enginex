//! The project profile through the places that read it: Add component, render graph files and
//! materials. `profile.visibleIn` takes the halves as arguments, so one build checks all three profiles.
const std = @import("std");
const profile = @import("profile.zig");
const scene = @import("scene/scene.zig");
const tr = @import("transform.zig");
const schema = @import("rendergraph/schema.zig");
const effects = @import("rendergraph/effects.zig");
const material = @import("material/material.zig");

const gpa = std.testing.allocator;

const Plain = struct { v: f32 = 0 };

test "profile: each profile offers its own half and what both halves share" {
    const D = profile.Dims;
    // The halves of the profiles 2d, 3d and both, and what each offers of any, 2d and 3d.
    const halves = [3][2]bool{ .{ true, false }, .{ false, true }, .{ true, true } };
    const offered = [3][3]bool{
        .{ true, true, false },
        .{ true, false, true },
        .{ true, true, true },
    };
    for (halves, offered) |h, want| {
        for ([_]D{ .any, .@"2d", .@"3d" }, want) |d, w| {
            try std.testing.expectEqual(w, profile.visibleIn(d, h[0], h[1]));
        }
    }
}

test "profile: the engine's transforms are tagged and a game's own components are offered everywhere" {
    const reg = scene.Registry.init(.{ tr.Transform2D, tr.Transform3D, Plain });
    try std.testing.expectEqual(profile.Dims.@"2d", reg.entries[0].dims);
    try std.testing.expectEqual(profile.Dims.@"3d", reg.entries[1].dims);
    try std.testing.expectEqual(profile.Dims.any, reg.entries[2].dims);
    // What Add component lists in a 2D project: the 2D transform and the plain component.
    var names: [3][]const u8 = undefined;
    var n: usize = 0;
    for (reg.entries) |en| {
        if (!profile.visibleIn(en.dims, true, false)) continue;
        names[n] = en.name;
        n += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("Transform2D", names[0]);
    try std.testing.expectEqualStrings("Plain", names[1]);
}

test "profile: pass kinds and material layouts carry their dims" {
    try std.testing.expectEqual(profile.Dims.@"3d", schema.dims(.{ .scene3d = .{ .stage = .opaque_pass } }));
    try std.testing.expectEqual(profile.Dims.@"2d", schema.dims(.{ .lights = .{ .target = "t" } }));
    try std.testing.expectEqual(profile.Dims.any, schema.dims(.{ .present = .{} }));
    try std.testing.expectEqual(profile.Dims.@"3d", material.Layout.static_mesh.dims());
    try std.testing.expectEqual(profile.Dims.any, material.Layout.fullscreen.dims());
}

const scene3d_graph =
    \\.{
    \\    .targets = .{ .{ .name = "scene" }, .{ .name = "shadow", .format = .depth } },
    \\    .passes = .{
    \\        .{ .name = "sun", .kind = .{ .scene3d = .{ .stage = .sun_shadow, .depth = "shadow" } } },
    \\        .{ .name = "present", .kind = .{ .present = .{ .effect = "post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
    \\    },
    \\}
;

test "profile: a 2D project refuses a scene3d pass and names the pass and the file" {
    var refused = schema.Diag{};
    try std.testing.expectError(error.InvalidGraph, schema.parseFor(gpa, "render.zon", scene3d_graph, false, &refused));
    try std.testing.expect(std.mem.indexOf(u8, refused.message(), "render.zon: pass 'sun' is a scene3d pass") != null);
    var accepted = schema.Diag{};
    var parsed = try schema.parseFor(gpa, "render.zon", scene3d_graph, true, &accepted);
    parsed.deinit();
}

test "profile: the loader of this build applies its own profile to a graph file" {
    var d = schema.Diag{};
    const result = schema.parse(gpa, "hero.zon", scene3d_graph, &d);
    if (profile.has3d) {
        var parsed = try result;
        parsed.deinit();
    } else {
        try std.testing.expectError(error.InvalidGraph, result);
        try std.testing.expect(std.mem.indexOf(u8, d.message(), "hero.zon: pass 'sun'") != null);
    }
}

test "profile: a 2D build has no 3D shader programs and a 3D build has them" {
    var reg = effects.Registry.withBuiltins();
    try std.testing.expectEqual(profile.has3d, reg.findProgram("pbr") != null);
    try std.testing.expect(reg.findProgram("post") != null);
}

test "profile: a 2D build refuses a mesh material layout and names the layout" {
    if (profile.has3d) return error.SkipZigTest;
    var reg = effects.Registry.withBuiltins();
    var d = schema.Diag{};
    try std.testing.expectError(error.InvalidMaterial, material.load(gpa, "m.material", ".{ .shader = \"post\", .layout = .static_mesh }", &reg, &d));
    try std.testing.expect(std.mem.indexOf(u8, d.message(), "layout .static_mesh is a 3D layout") != null);
}
