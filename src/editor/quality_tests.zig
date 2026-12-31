//! Editor tests of the Quality section of the Render Graph panel. The real section is drawn in a headless
//! Dear ImGui context that is fed mouse events frame by frame: the tests open the lists, click options and
//! "Add to graph", and check the graph afterwards. Names start with "editor:".
const ig = @import("ig.zig");
const log = @import("../log.zig");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const rg = @import("../rendergraph/rendergraph.zig");
const std = @import("std");
const c = ig.c;
const Console = @import("console.zig").Console;
const GraphPanel = @import("GraphPanel.zig");

const alloc = std.testing.allocator;
const q = rg.quality;
const one_output = [_]m.Rect{m.Rect.r(0, 0, 1, 1)};

const Rig = struct {
    reg: rg.effects.Registry,
    host: rg.host.Host,
    ctx: *c.ImGuiContext,
    con: Console,
    panel: GraphPanel,

    fn open(path: [:0]const u8, source: ?[:0]const u8) !*Rig {
        const src: rg.host.Source = if (source) |t| .{ .name = "render.zon", .embedded = t } else .{ .name = "render.zon", .path = path, .write = Rig.discard };
        return openSource(src);
    }

    fn openSource(src: rg.host.Source) !*Rig {
        const r = try alloc.create(Rig);
        errdefer alloc.destroy(r);
        r.reg = try rg.effects.Registry.withBuiltins(alloc);
        errdefer r.reg.deinit();
        var d: rg.schema.Diag = .{};
        r.host = try rg.host.Host.init(alloc, &r.reg, src, &one_output, &d);
        errdefer r.host.deinit();
        r.con = .{};
        r.panel = .{ .console = &r.con };
        r.ctx = c.igCreateContext(null).?;
        const io = ig.io();
        io.*.IniFilename = null;
        io.*.LogFilename = null;
        io.*.DisplaySize = ig.v2(900, 700);
        io.*.DeltaTime = 1.0 / 60.0;
        io.*.BackendFlags |= c.ImGuiBackendFlags_RendererHasTextures;
        for (0..3) |_| r.frame();
        return r;
    }

    fn discard(_: ?*anyopaque, _: [:0]const u8, _: []const u8) bool {
        return true;
    }

    fn close(r: *Rig) void {
        c.igDestroyContext(r.ctx);
        r.host.deinit();
        r.reg.deinit();
        alloc.destroy(r);
    }

    fn frame(r: *Rig) void {
        c.igNewFrame();
        c.igSetNextWindowPos(ig.v2(0, 0), 0);
        c.igSetNextWindowSize(ig.v2(600, 500), 0);
        if (c.igBegin("Render Graph", null, c.ImGuiWindowFlags_NoSavedSettings)) {
            r.panel.quality(&r.host);
            r.panel.passList(&r.host);
        }
        c.igEnd();
        c.igEndFrame();
    }

    fn showPass(r: *Rig, name: []const u8) void {
        r.panel.selectPass(&r.host, name);
        r.settle();
    }

    fn settle(r: *Rig) void {
        r.frame();
        r.frame();
    }

    fn click(r: *Rig, rect: [4]f32) void {
        r.clickAt(rect, 0.4);
    }

    /// Clicks at `fx` of the width of `rect`.
    fn clickAt(r: *Rig, rect: [4]f32, fx: f32) void {
        const p = ig.v2(rect[0] + rect[2] * fx, rect[1] + rect[3] * 0.5);
        c.ImGuiIO_AddMousePosEvent(ig.io(), p.x, p.y);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
        r.settle();
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
        r.settle();
    }

    /// Opens list `list` (0 antialiasing, 1 upscaling), unless it is open.
    fn openList(r: *Rig, list: usize) !void {
        if (r.panel.q_option[list][0][2] > 0) return;
        const rect = r.panel.q_combo[list];
        try std.testing.expect(rect[2] > 0);
        r.click(rect);
        try std.testing.expect(r.panel.q_option[list][0][2] > 0);
    }
};

const hero3d_path: [:0]const u8 = "examples/hero3d/hero3d.zon";

test "editor: the Quality section sets the antialiasing, greys out a mode the graph lacks and adds it on request" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    // hero3d starts with MSAA 4x.
    try std.testing.expectEqualDeep(q.Antialiasing{ .msaa = 4 }, q.antialiasing(h));

    // FXAA is in the graph: one click.
    try r.openList(0);
    try std.testing.expect(ui.q_option_on[0][1]);
    r.click(ui.q_option[0][1]);
    try std.testing.expectEqual(q.Antialiasing.fxaa, q.antialiasing(h));
    try std.testing.expect(h.dirty);

    // TAA is not: greyed, and a click on it changes nothing.
    try r.openList(0);
    const taa = 9;
    try std.testing.expect(!ui.q_option_on[0][taa]);
    try std.testing.expect(ui.q_add[0][taa][2] > 0);
    r.clickAt(ui.q_option[0][taa], 0.95);
    try std.testing.expectEqual(q.Antialiasing.fxaa, q.antialiasing(h));
    try std.testing.expect(!q.has(h, .taa));
    try r.openList(0);

    // "Add to graph" puts the passes in; the option is selectable afterwards and the graph is unsaved.
    r.click(ui.q_add[0][taa]);
    try std.testing.expect(q.has(h, .taa));
    try std.testing.expect(h.dirty);
    try r.openList(0);
    try std.testing.expect(ui.q_option_on[0][taa]);
    try std.testing.expect(ui.q_add[0][taa][2] == 0);
    r.click(ui.q_option[0][taa]);
    try std.testing.expectEqual(q.Antialiasing.taa, q.antialiasing(h));
    for (h.plan.warnings) |w| log.warn("{s}\n", .{w});
    try std.testing.expectEqual(@as(usize, 0), h.plan.warnings.len);
}

test "editor: the Quality section's upscaling list drives FSR2 and the render scale, and Off restores the native size" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;

    try r.openList(1);
    // Off is always there; the others need passes.
    try std.testing.expect(ui.q_option_on[1][0]);
    try std.testing.expect(!ui.q_option_on[1][3]);
    r.click(ui.q_add[1][3]);
    try r.openList(1);
    try std.testing.expect(ui.q_option_on[1][3]);
    r.click(ui.q_option[1][3]);
    try std.testing.expectEqual(q.Upscaler{ .fsr2 = .balanced }, q.upscaler(h));
    try std.testing.expect(h.plan.render_scale < 0.6);
    // MSAA went off with FSR2.
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(h));

    try r.openList(1);
    r.click(ui.q_option[1][0]);
    try std.testing.expectEqual(q.Upscaler.off, q.upscaler(h));
    try std.testing.expectEqual(@as(f32, 1), h.plan.render_scale);

    // Render scale: add, pick, and the slider is there.
    try r.openList(1);
    r.click(ui.q_add[1][1]);
    try r.openList(1);
    r.click(ui.q_option[1][1]);
    try std.testing.expectEqual(@as(f32, 0.75), h.parsed.graph.render_scale);
    try std.testing.expect(q.upscaler(h) == .render_scale);
}

test "editor: the Quality section's Volumetric fog checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_volfog[2] > 0);
    // Not in the graph: a click on the box changes nothing, "Add to graph" puts the stage in, off.
    try std.testing.expect(ui.q_volfog_add[2] > 0);
    r.click(ui.q_volfog);
    try std.testing.expect(!q.has(h, .volumetric_fog));
    r.click(ui.q_volfog_add);
    try std.testing.expect(q.has(h, .volumetric_fog));
    try std.testing.expect(ui.q_volfog_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .volumetric_fog));
    r.click(ui.q_volfog);
    try std.testing.expect(q.stageEnabled(h, .volumetric_fog));
    r.click(ui.q_volfog);
    try std.testing.expect(!q.stageEnabled(h, .volumetric_fog));
}

test "editor: the Quality section's Screen-space reflections checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_ssr[2] > 0);
    // Not in the graph: a click on the box changes nothing, "Add to graph" puts the stage in, off.
    try std.testing.expect(ui.q_ssr_add[2] > 0);
    r.click(ui.q_ssr);
    try std.testing.expect(!q.has(h, .ssr));
    r.click(ui.q_ssr_add);
    try std.testing.expect(q.has(h, .ssr));
    try std.testing.expect(ui.q_ssr_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .ssr));
    r.click(ui.q_ssr);
    try std.testing.expect(q.stageEnabled(h, .ssr));
    r.click(ui.q_ssr);
    try std.testing.expect(!q.stageEnabled(h, .ssr));
}

test "editor: the Quality section's Screen-space indirect lighting checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_ssil[2] > 0);
    // Not in the graph: a click on the box changes nothing, "Add to graph" puts the stage in, off.
    try std.testing.expect(ui.q_ssil_add[2] > 0);
    r.click(ui.q_ssil);
    try std.testing.expect(!q.has(h, .ssil));
    r.click(ui.q_ssil_add);
    try std.testing.expect(q.has(h, .ssil));
    try std.testing.expect(ui.q_ssil_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .ssil));
    r.click(ui.q_ssil);
    try std.testing.expect(q.stageEnabled(h, .ssil));
    r.click(ui.q_ssil);
    try std.testing.expect(!q.stageEnabled(h, .ssil));
}

test "editor: the Quality section's Glow checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_glow[2] > 0);
    try std.testing.expect(ui.q_glow_add[2] > 0);
    r.click(ui.q_glow);
    try std.testing.expect(!q.has(h, .glow));
    r.click(ui.q_glow_add);
    try std.testing.expect(q.has(h, .glow));
    try std.testing.expect(ui.q_glow_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .glow));
    r.click(ui.q_glow);
    try std.testing.expect(q.stageEnabled(h, .glow));
    r.click(ui.q_glow);
    try std.testing.expect(!q.stageEnabled(h, .glow));
}

test "editor: the Quality section's Auto exposure checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_exposure[2] > 0);
    try std.testing.expect(ui.q_exposure_add[2] > 0);
    r.click(ui.q_exposure);
    try std.testing.expect(!q.has(h, .exposure));
    r.click(ui.q_exposure_add);
    try std.testing.expect(q.has(h, .exposure));
    try std.testing.expect(ui.q_exposure_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .exposure));
    r.click(ui.q_exposure);
    try std.testing.expect(q.stageEnabled(h, .exposure));
    r.click(ui.q_exposure);
    try std.testing.expect(!q.stageEnabled(h, .exposure));
}

test "editor: the Quality section's Depth of field checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_dof[2] > 0);
    try std.testing.expect(ui.q_dof_add[2] > 0);
    r.click(ui.q_dof);
    try std.testing.expect(!q.has(h, .dof));
    r.click(ui.q_dof_add);
    try std.testing.expect(q.has(h, .dof));
    try std.testing.expect(ui.q_dof_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .dof));
    r.click(ui.q_dof);
    try std.testing.expect(q.stageEnabled(h, .dof));
    r.click(ui.q_dof);
    try std.testing.expect(!q.stageEnabled(h, .dof));
}

test "editor: the Quality section's SDFGI checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_sdfgi[2] > 0);
    try std.testing.expect(ui.q_sdfgi_add[2] > 0);
    r.click(ui.q_sdfgi);
    try std.testing.expect(!q.has(h, .sdfgi));
    r.click(ui.q_sdfgi_add);
    try std.testing.expect(q.has(h, .sdfgi));
    try std.testing.expect(ui.q_sdfgi_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .sdfgi));
    r.click(ui.q_sdfgi);
    try std.testing.expect(q.stageEnabled(h, .sdfgi));
    r.click(ui.q_sdfgi);
    try std.testing.expect(!q.stageEnabled(h, .sdfgi));
}

test "editor: the Quality section's GPU particles checkbox is greyed until the stage is added, then switches it" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    try std.testing.expect(ui.q_particles[2] > 0);
    try std.testing.expect(ui.q_particles_add[2] > 0);
    r.click(ui.q_particles);
    try std.testing.expect(!q.has(h, .particles));
    r.click(ui.q_particles_add);
    try std.testing.expect(q.has(h, .particles));
    try std.testing.expect(ui.q_particles_add[2] == 0);
    try std.testing.expect(!q.stageEnabled(h, .particles));
    r.click(ui.q_particles);
    try std.testing.expect(q.stageEnabled(h, .particles));
    r.click(ui.q_particles);
    try std.testing.expect(!q.stageEnabled(h, .particles));
}

test "editor: a 2D game's Quality section adds SMAA and sets a preset, and there are no 3D options" {
    if (!profile.has_smaa) return error.SkipZigTest;
    const src: [:0]const u8 =
        \\.{
        \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
        \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "fxaa", .kind = .{ .present = .{ .effect = "builtin:fxaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .layers = .{"hud"} } } },
        \\    },
        \\}
    ;
    const r = try Rig.open("", src);
    defer r.close();
    const ui = &r.panel;
    try r.openList(0);
    for (0..6) |i| try std.testing.expect(ui.q_option[0][i][2] > 0);
    try std.testing.expect(ui.q_option[0][6][2] == 0);
    try std.testing.expect(ui.q_combo[1][2] == 0);
    try std.testing.expect(ui.q_add[0][4][2] > 0);
    r.click(ui.q_add[0][4]);
    try r.openList(0);
    r.click(ui.q_option[0][4]);
    try std.testing.expectEqual(q.Antialiasing{ .smaa = .high }, q.antialiasing(&r.host));
    try std.testing.expectEqual(@as(usize, 0), r.host.plan.warnings.len);
}

test "editor: the Quality section adds FXAA and SMAA to Courier's graph, which ends in a bloom present pass" {
    if (!profile.has_smaa) return error.SkipZigTest;
    const r = try Rig.open("examples/courier/render.zon", null);
    defer r.close();
    const ui = &r.panel;
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(&r.host));
    try r.openList(0);
    try std.testing.expect(ui.q_add[0][1][2] > 0);
    try std.testing.expect(ui.q_add[0][4][2] > 0);
    r.click(ui.q_add[0][1]);
    try r.openList(0);
    r.click(ui.q_option[0][1]);
    try std.testing.expectEqual(q.Antialiasing.fxaa, q.antialiasing(&r.host));
    try std.testing.expectEqual(@as(usize, 0), r.host.plan.warnings.len);
    try r.openList(0);
    try std.testing.expect(ui.q_add[0][4][2] > 0);
    r.click(ui.q_add[0][4]);
    try r.openList(0);
    r.click(ui.q_option[0][4]);
    try std.testing.expectEqual(q.Antialiasing{ .smaa = .high }, q.antialiasing(&r.host));
    try std.testing.expectEqual(@as(usize, 0), r.host.plan.warnings.len);
}

test "editor: the pass list's checkbox cannot stop the depth prepass while a pass reads it, and says which" {
    if (!profile.has3d) return error.SkipZigTest;
    const r = try Rig.open(hero3d_path, null);
    defer r.close();
    const h = &r.host;
    const ui = &r.panel;
    const prepass = passIndex(h, "depth_prepass");
    const ao = passIndex(h, "ssao");
    const blur = passIndex(h, "ssao_blur");

    r.showPass("depth_prepass");
    try std.testing.expect(ui.pass_box[prepass][2] > 0);
    try std.testing.expectEqualStrings("", noteOf(r, prepass));
    r.click(ui.pass_box[prepass]);
    try std.testing.expect(!h.parsed.graph.passes[prepass].enabled);
    try std.testing.expect(h.isEnabled(prepass));
    try std.testing.expectEqualStrings("used by: ssao, ssao_blur", noteOf(r, prepass));

    r.showPass("ssao");
    r.click(ui.pass_box[ao]);
    try std.testing.expectEqualStrings("used by: ssao_blur", noteOf(r, prepass));
    try std.testing.expect(h.isEnabled(prepass));

    r.showPass("ssao_blur");
    r.click(ui.pass_box[blur]);
    r.showPass("depth_prepass");
    try std.testing.expect(!h.isEnabled(prepass));
    try std.testing.expectEqualStrings("", noteOf(r, prepass));

    try q.addToGraph(h, .dof);
    try q.setStage(h, .{ .s = .dof, .on = true });
    r.showPass("depth_prepass");
    try std.testing.expect(h.isEnabled(prepass));
    try std.testing.expectEqualStrings("used by: dof", noteOf(r, prepass));
    r.click(ui.pass_box[prepass]);
    try std.testing.expect(h.isEnabled(prepass));
    try q.setStage(h, .{ .s = .dof, .on = false });
    r.showPass("depth_prepass");
    try std.testing.expect(!h.isEnabled(prepass));
}

fn passIndex(h: *rg.host.Host, name: []const u8) usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return i;
    unreachable;
}

fn noteOf(r: *const Rig, pass: usize) []const u8 {
    return std.mem.sliceTo(&r.panel.pass_note[pass], 0);
}

const File = struct {
    bytes: ?[]u8 = null,

    fn read(ctx: ?*anyopaque, path: [:0]const u8, gpa: std.mem.Allocator) ?[]u8 {
        const file: *File = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, path, hero3d_path)) if (file.bytes) |t| return gpa.dupe(u8, t) catch null;
        const fileio = @import("../fileio.zig");
        const data = fileio.readFile(path) orelse return null;
        defer fileio.alloc.free(data);
        return gpa.dupe(u8, data) catch null;
    }

    fn write(ctx: ?*anyopaque, path: [:0]const u8, data: []const u8) bool {
        const file: *File = @ptrCast(@alignCast(ctx.?));
        if (!std.mem.eql(u8, path, hero3d_path)) return false;
        if (file.bytes) |t| alloc.free(t);
        file.bytes = alloc.dupe(u8, data) catch return false;
        return true;
    }
};

const Elements = struct {
    text: []const u8,
    pos: usize = 0,

    fn next(e: *Elements) ?[]const u8 {
        if (e.pos >= e.text.len) return null;
        const rest = e.text[e.pos..];
        const end_mark: []const u8 = if (std.mem.startsWith(u8, rest, "        .{\n")) "\n        },\n" else "\n";
        const end = if (std.mem.find(u8, rest, end_mark)) |i| i + end_mark.len else rest.len;
        e.pos += end;
        return rest[0..end];
    }
};

fn expectOnlyElementsOf(before: []const u8, after: []const u8, names: []const []const u8) !void {
    var a: Elements = .{ .text = before };
    var b: Elements = .{ .text = after };
    var changed: usize = 0;
    while (true) {
        const x = a.next();
        const y = b.next();
        if (x == null or y == null) {
            try std.testing.expect(x == null and y == null);
            break;
        }
        if (std.mem.eql(u8, x.?, y.?)) continue;
        changed += 1;
        var named = false;
        for (names) |n| {
            if (std.mem.find(u8, x.?, n) != null) named = true;
        }
        if (!named) log.err("changed element: {s}\n", .{x.?});
        try std.testing.expect(named);
    }
    try std.testing.expect(changed > 0);
}

test "editor: Save graph writes the sample count and the switches changed at run time, and nothing else" {
    if (!profile.has3d) return error.SkipZigTest;
    var file: File = .{};
    defer if (file.bytes) |t| alloc.free(t);
    const file_source: rg.host.Source = .{ .name = "render.zon", .path = hero3d_path, .ctx = &file, .read = File.read, .write = File.write };
    const r = try Rig.openSource(file_source);
    defer r.close();
    const h = &r.host;
    const canonical = try h.graphText(alloc);
    defer alloc.free(canonical);
    const hdr = for (h.parsed.graph.targets, 0..) |t, i| {
        if (std.mem.eql(u8, t.name, "hdr")) break i;
    } else return error.NoTarget;
    try std.testing.expectEqual(@as(u8, 4), h.parsed.graph.targets[hdr].samples);
    try std.testing.expect(r.panel.setTargetSamples(h, hdr, 2));
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, "ssao") or std.mem.eql(u8, p.name, "ssao_blur")) try std.testing.expect(GraphPanel.setPassEnabled(.{ .h = h, .pass = i, .on = false }));
    }
    try h.save();

    const again = try Rig.openSource(file_source);
    defer again.close();
    const g = &again.host.parsed.graph;
    for (g.targets) |t| {
        if (std.mem.eql(u8, t.name, "hdr") or std.mem.eql(u8, t.name, "depth")) try std.testing.expectEqual(@as(u8, 2), t.samples);
    }
    for (g.passes) |p| {
        if (std.mem.eql(u8, p.name, "ssao") or std.mem.eql(u8, p.name, "ssao_blur")) try std.testing.expect(!p.enabled);
    }
    const saved = try again.host.graphText(alloc);
    defer alloc.free(saved);
    try expectOnlyElementsOf(canonical, saved, &.{ ".name = \"hdr\"", ".name = \"depth\"", ".name = \"ssao\"", ".name = \"ssao_blur\"" });
}

const MaterialFile = struct {
    path: []const u8,
    bytes: ?[]u8 = null,

    fn write(ctx: ?*anyopaque, path: [:0]const u8, data: []const u8) bool {
        const file: *MaterialFile = @ptrCast(@alignCast(ctx.?));
        if (!std.mem.endsWith(u8, path, file.path)) return false;
        if (file.bytes) |t| alloc.free(t);
        file.bytes = alloc.dupe(u8, data) catch return false;
        return true;
    }
};

test "editor: the Render Graph panel edits the detail parameters of a 3D pass's pbr material, live and in the file" {
    if (!profile.has3d) return error.SkipZigTest;
    var file: MaterialFile = .{ .path = "materials/pbr.material" };
    defer if (file.bytes) |t| alloc.free(t);
    const r = try Rig.openSource(.{ .name = "render.zon", .path = hero3d_path, .ctx = &file, .write = MaterialFile.write });
    defer r.close();
    const h = &r.host;
    r.panel.selectPass(h, "opaque");
    const Draw = struct {
        fn frame(rig: *Rig) void {
            c.igNewFrame();
            c.igSetNextWindowPos(ig.v2(0, 0), 0);
            c.igSetNextWindowSize(ig.v2(600, 500), 0);
            rig.panel.marks.begin();
            if (c.igBegin("Render Graph", null, c.ImGuiWindowFlags_NoSavedSettings)) rig.panel.settings(&rig.host);
            c.igEnd();
            c.igEndFrame();
        }
    };
    for (0..3) |_| Draw.frame(r);
    const mat = h.findMaterial("materials/pbr.material") orelse return error.NoMaterial;
    const before = mat.get("detail_scale").?[0];
    const rect = r.panel.marks.rect("param:detail_scale") orelse return error.NoWidget;
    try std.testing.expect(r.panel.marks.rect("param:detail_fade") != null);
    const at = ig.v2(rect[0] + rect[2] * 0.75, rect[1] + rect[3] * 0.5);
    c.ImGuiIO_AddMousePosEvent(ig.io(), at.x, at.y);
    Draw.frame(r);
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, true);
    Draw.frame(r);
    c.ImGuiIO_AddMouseButtonEvent(ig.io(), 0, false);
    Draw.frame(r);
    const after = mat.get("detail_scale").?[0];
    log.debug("detail_scale {d} -> {d}", .{ before, after });
    try std.testing.expect(after > 128 and after < 256);
    try std.testing.expect(h.mat_dirty);
    const ei = h.reg.find(mat.name) orelse return error.NoEffect;
    var drawn: ?f32 = null;
    for (h.reg.get(ei).blocks) |b| for (b.fields) |f| if (std.mem.eql(u8, f.name, "detail_scale")) {
        drawn = f.default[0];
    };
    try std.testing.expectEqual(after, drawn.?);
    try h.saveMaterial("materials/pbr.material");
    const text = try alloc.dupeSentinel(u8, file.bytes orelse return error.NotSaved, 0);
    defer alloc.free(text);
    var d: rg.schema.Diag = .{};
    var saved = try rg.material.load(alloc, "pbr.material", text, h.reg, &d);
    defer saved.deinit();
    try std.testing.expectEqual(after, saved.get("detail_scale").?[0]);
}
