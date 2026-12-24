//! Tests of the antialiasing and upscaling settings through `quality.zig`: every mode on the graph of the
//! hero3d example and on the graph of the `enginex init --3d` template, after "Add to graph". Graph files
//! are read from the repository (the tests run from its root). No GPU.
const std = @import("std");
const m = @import("../math.zig");
const profile = @import("../profile.zig");
const schema = @import("schema.zig");
const plan_mod = @import("plan.zig");
const fx = @import("effects.zig");
const host_mod = @import("host.zig");
const writer_mod = @import("writer.zig");
const q = @import("quality.zig");

const gpa = std.testing.allocator;
const one_output = [_]m.Rect{m.Rect.r(0, 0, 1, 1)};

const hero3d_path: [:0]const u8 = "examples/hero3d/hero3d.zon";
const template_path: [:0]const u8 = "tools/enginex/templates/3d/src/render.zon";

var written: std.ArrayList([]u8) = .empty;

fn captureWrite(path: [:0]const u8, data: []const u8) bool {
    _ = data;
    const copy = gpa.dupe(u8, path) catch return false;
    written.append(gpa, copy) catch return false;
    return true;
}

fn clearWritten() void {
    for (written.items) |p| gpa.free(p);
    written.clearAndFree(gpa);
}

fn wasWritten(suffix: []const u8) bool {
    for (written.items) |p| if (std.mem.endsWith(u8, p, suffix)) return true;
    return false;
}

const Rig = struct {
    reg: fx.Registry,
    host: host_mod.Host,

    fn open(path: [:0]const u8) !*Rig {
        return openSource(.{ .name = "render.zon", .path = path, .write = captureWrite });
    }

    fn openSource(src: host_mod.Source) !*Rig {
        const path = src.path orelse "embedded graph";
        const r = try gpa.create(Rig);
        errdefer gpa.destroy(r);
        r.reg = fx.Registry.withBuiltins();
        var d: schema.Diag = .{};
        r.host = host_mod.Host.init(gpa, &r.reg, src, &one_output, &d) catch |err| {
            std.debug.print("{s}: {s}\n", .{ path, d.message() });
            return err;
        };
        return r;
    }

    fn close(r: *Rig) void {
        r.host.deinit();
        gpa.destroy(r);
    }

    fn h(r: *Rig) *host_mod.Host {
        return &r.host;
    }
};

const graphs = [_][:0]const u8{ hero3d_path, template_path };

fn expectNoWarnings(h: *host_mod.Host) !void {
    for (h.plan.warnings) |w| std.debug.print("warning: {s}\n", .{w});
    try std.testing.expectEqual(@as(usize, 0), h.plan.warnings.len);
}

fn addAll(h: *host_mod.Host) !void {
    for (std.enums.values(q.Feature)) |f| q.addToGraph(h, f) catch |err| {
        std.debug.print("adding {s}: {s}\n", .{ @tagName(f), h.diag.message() });
        return err;
    };
}

fn passOn(h: *host_mod.Host, name: []const u8) bool {
    for (h.plan.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return h.isEnabled(i);
    return false;
}

test "rendergraph: quality: every antialiasing mode can be set after adding what it needs, and reads back" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try addAll(h);
        const modes = [_]q.Antialiasing{
            .none,          .fxaa,          .{ .smaa = .low }, .{ .smaa = .medium }, .{ .smaa = .high }, .{ .smaa = .ultra },
            .{ .msaa = 2 }, .{ .msaa = 4 }, .{ .msaa = 8 },    .taa,                 .none,
        };
        for (modes) |mode| {
            q.setAntialiasing(h, mode) catch |err| {
                std.debug.print("{s}: {any}: {s}\n", .{ path, mode, h.diag.message() });
                return err;
            };
            try std.testing.expectEqualDeep(mode, q.antialiasing(h));
            try expectNoWarnings(h);
            try std.testing.expect(h.dirty);
        }
        // Each mode's passes are the ones that are on.
        try q.setAntialiasing(h, .taa);
        try std.testing.expect(passOn(h, "taa") and passOn(h, "velocity"));
        try std.testing.expect(!passOn(h, "fxaa") and !passOn(h, "smaa"));
        try std.testing.expect(h.plan.history_step != null);
        try q.setAntialiasing(h, .none);
        try std.testing.expect(!passOn(h, "taa") and !passOn(h, "velocity"));
        try std.testing.expect(h.plan.history_step != null and !h.parsed.graph.passes[h.plan.steps[h.plan.history_step.?].pass].enabled);
    }
}

test "rendergraph: quality: every upscaler can be set, off is the native resolution" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try addAll(h);
        const native = r.host.plan.slots[sceneSlot(h)].size.pixels(1000, 600);
        const modes = [_]q.Upscaler{
            .{ .render_scale = 0.75 }, .{ .render_scale = 1.5 },        .{ .fsr2 = .quality }, .{ .fsr2 = .balanced },
            .{ .fsr2 = .performance }, .{ .fsr2 = .ultra_performance }, .off,
        };
        for (modes) |mode| {
            q.setUpscaler(h, mode) catch |err| {
                std.debug.print("{s}: {any}: {s}\n", .{ path, mode, h.diag.message() });
                return err;
            };
            try std.testing.expectEqualDeep(mode, q.upscaler(h));
            try expectNoWarnings(h);
        }
        // FSR2 draws the scene at the size its mode says.
        try q.setUpscaler(h, .{ .fsr2 = .balanced });
        try std.testing.expectApproxEqAbs(1.0 / 1.7, h.plan.render_scale, 1e-6);
        const px = h.plan.slots[sceneSlot(h)].size.pixels(1000, 600);
        try std.testing.expect(px[0] < 1000 and px[0] > 500);
        try std.testing.expect(passOn(h, "fsr2") and passOn(h, "velocity"));
        // Off: render scale 1, the FSR2 pass off, the scene as large as before anything was set.
        try q.setUpscaler(h, .off);
        try std.testing.expectEqual(@as(f32, 1), h.parsed.graph.render_scale);
        try std.testing.expectEqual(@as(f32, 1), h.plan.render_scale);
        try std.testing.expect(!passOn(h, "fsr2") and !passOn(h, "resample"));
        try std.testing.expectEqual(native, h.plan.slots[sceneSlot(h)].size.pixels(1000, 600));
        try std.testing.expectEqual(q.Upscaler.off, q.upscaler(h));
    }
}

/// The slot of the target the lit scene is drawn into.
fn sceneSlot(h: *host_mod.Host) usize {
    for (h.parsed.graph.passes) |p| if (p.kind == .scene3d and p.kind.scene3d.stage == .opaque_pass) {
        for (h.plan.targets) |t| if (std.mem.eql(u8, t.name, p.kind.scene3d.color)) return t.slot.?;
    };
    unreachable;
}

test "rendergraph: quality: modes that do not go together are resolved by the last setter" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try addAll(h);

    // hero3d starts with 4x MSAA.
    try std.testing.expectEqualDeep(q.Antialiasing{ .msaa = 4 }, q.antialiasing(h));

    // FSR2 switches off MSAA and the filters; TAA switches FSR2 off and restores the native size.
    try q.setAntialiasing(h, .fxaa);
    try q.setUpscaler(h, .{ .fsr2 = .balanced });
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(h));
    try std.testing.expect(!passOn(h, "fxaa"));
    try std.testing.expectEqual(@as(u8, 1), h.parsed.graph.targets[colorTarget(h)].samples);
    try q.setAntialiasing(h, .taa);
    try std.testing.expectEqual(q.Upscaler.off, q.upscaler(h));
    try std.testing.expectEqual(@as(f32, 1), h.plan.render_scale);
    try std.testing.expect(!passOn(h, "fsr2") and passOn(h, "taa"));

    // FSR2 again switches TAA off.
    try q.setUpscaler(h, .{ .fsr2 = .quality });
    try std.testing.expect(!passOn(h, "taa") and passOn(h, "fsr2"));
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(h));

    // A filter or MSAA switches FSR2 off.
    inline for (.{ q.Antialiasing.fxaa, q.Antialiasing{ .smaa = .high }, q.Antialiasing{ .msaa = 4 } }) |mode| {
        try q.setUpscaler(h, .{ .fsr2 = .performance });
        try q.setAntialiasing(h, mode);
        try std.testing.expectEqual(q.Upscaler.off, q.upscaler(h));
        try std.testing.expectEqualDeep(mode, q.antialiasing(h));
    }

    // FXAA and SMAA replace each other, MSAA replaces both.
    try q.setAntialiasing(h, .fxaa);
    try q.setAntialiasing(h, .{ .smaa = .low });
    try std.testing.expect(!passOn(h, "fxaa") and passOn(h, "smaa"));
    try q.setAntialiasing(h, .fxaa);
    try std.testing.expect(passOn(h, "fxaa") and !passOn(h, "smaa"));
    try q.setAntialiasing(h, .{ .msaa = 2 });
    try std.testing.expect(!passOn(h, "fxaa") and !passOn(h, "smaa"));
    try std.testing.expectEqual(@as(u8, 2), h.parsed.graph.targets[colorTarget(h)].samples);

    // The render scale upscaler keeps the antialiasing, FSR2 off keeps it too.
    try q.setAntialiasing(h, .taa);
    try q.setUpscaler(h, .{ .render_scale = 0.8 });
    try std.testing.expectEqual(q.Antialiasing.taa, q.antialiasing(h));
    try std.testing.expectEqual(@as(f32, 0.8), h.parsed.graph.render_scale);
}

fn colorTarget(h: *host_mod.Host) usize {
    for (h.parsed.graph.passes) |p| if (p.kind == .scene3d and p.kind.scene3d.stage == .opaque_pass) {
        for (h.parsed.graph.targets, 0..) |t, i| if (std.mem.eql(u8, t.name, p.kind.scene3d.color)) return i;
    };
    unreachable;
}

test "rendergraph: quality: a mode the graph lacks is refused with a reason and changes nothing" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    const before = try h.graphText(gpa);
    defer gpa.free(before);
    const gen = h.generation;

    try std.testing.expect(std.mem.indexOf(u8, q.antialiasingAvailability(h, .taa).?, "no velocity stage") != null);
    try std.testing.expect(q.antialiasingAvailability(h, .{ .smaa = .high }) != null);
    try std.testing.expect(q.antialiasingAvailability(h, .{ .msaa = 3 }) != null);
    try std.testing.expect(q.upscalerAvailability(h, .{ .fsr2 = .balanced }) != null);
    try std.testing.expect(q.upscalerAvailability(h, .{ .render_scale = 0.5 }) != null);
    try std.testing.expect(q.upscalerAvailability(h, .{ .render_scale = 9 }) != null);
    try std.testing.expect(q.antialiasingAvailability(h, .fxaa) == null);
    try std.testing.expect(q.antialiasingAvailability(h, .{ .msaa = 8 }) == null);
    try std.testing.expectError(error.Unavailable, q.setAntialiasing(h, .taa));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "no velocity stage") != null);
    try std.testing.expectError(error.Unavailable, q.setUpscaler(h, .{ .fsr2 = .quality }));
    try std.testing.expectError(error.Unavailable, q.setUpscaler(h, .{ .render_scale = 0.5 }));
    try std.testing.expectEqual(gen, h.generation);
    try std.testing.expect(!h.dirty);
    const after = try h.graphText(gpa);
    defer gpa.free(after);
    try std.testing.expectEqualStrings(before, after);

    // What `addToGraph` would add is named for the mode.
    try std.testing.expectEqual(@as(?q.Feature, .taa), q.antialiasingNeeds(h, .taa));
    try std.testing.expectEqual(@as(?q.Feature, .smaa), q.antialiasingNeeds(h, .{ .smaa = .high }));
    try std.testing.expectEqual(@as(?q.Feature, .fsr2), q.upscalerNeeds(h, .{ .fsr2 = .balanced }));
    try std.testing.expectEqual(@as(?q.Feature, .render_scale), q.upscalerNeeds(h, .{ .render_scale = 0.5 }));
    try std.testing.expectEqual(@as(?q.Feature, null), q.antialiasingNeeds(h, .{ .msaa = 3 }));

    try q.addToGraph(h, .fsr2);
    try q.addToGraph(h, .taa);
    try q.setAntialiasing(h, .taa);

    // A sample count above what the device does.
    const had_samples = plan_mod.max_samples;
    defer plan_mod.max_samples = had_samples;
    plan_mod.max_samples = 4;
    try std.testing.expect(q.antialiasingAvailability(h, .{ .msaa = 8 }) != null);
    try std.testing.expectError(error.Unavailable, q.setAntialiasing(h, .{ .msaa = 8 }));
    try q.setAntialiasing(h, .{ .msaa = 4 });
}

test "rendergraph: quality: a graph with no 3D scene refuses what needs one" {
    if (!profile.has3d) return error.SkipZigTest;
    const src: [:0]const u8 =
        \\.{
        \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
        \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .layers = .{"hud"} } } },
        \\    },
        \\}
    ;
    var reg = fx.Registry.withBuiltins();
    var d: schema.Diag = .{};
    var h = try host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = src }, &one_output, &d);
    defer h.deinit();
    const before = try h.graphText(gpa);
    defer gpa.free(before);
    for (std.enums.values(q.Feature)) |f| {
        if (f == .fxaa or f == .smaa) continue;
        try std.testing.expectError(error.Refused, q.addToGraph(&h, f));
        try std.testing.expect(h.diag.len > 0);
    }
    try std.testing.expectError(error.Refused, q.addToGraph(&h, .taa));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "opaque_pass") != null);
    try std.testing.expect(q.antialiasingAvailability(&h, .{ .msaa = 4 }) != null);
    const after = try h.graphText(gpa);
    defer gpa.free(after);
    try std.testing.expectEqualStrings(before, after);
}

test "rendergraph: quality: add to graph plans and round-trips through the canonical writer" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        for (std.enums.values(q.Feature)) |feature| {
            const r = try Rig.open(path);
            defer r.close();
            const h = r.h();
            const was = q.has(h, feature);
            q.addToGraph(h, feature) catch |err| {
                std.debug.print("{s}: add {s}: {s}\n", .{ path, @tagName(feature), h.diag.message() });
                return err;
            };
            try std.testing.expect(q.has(h, feature));
            try std.testing.expect(h.dirty or was);
            try expectNoWarnings(h);
            try expectRoundTrip(h);
            // Adding again changes nothing.
            const text = try h.graphText(gpa);
            defer gpa.free(text);
            try q.addToGraph(h, feature);
            const again = try h.graphText(gpa);
            defer gpa.free(again);
            try std.testing.expectEqualStrings(text, again);
        }
        // All together, in the other order too.
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        for ([_]q.Feature{ .render_scale, .fsr2, .taa, .smaa, .fxaa }) |f| try q.addToGraph(h, f);
        try expectNoWarnings(h);
        try expectRoundTrip(h);
        // The picture is unchanged until a mode is chosen: nothing added is on.
        for (h.parsed.graph.passes) |p| if (std.mem.eql(u8, p.name, "taa") or std.mem.eql(u8, p.name, "fsr2") or
            std.mem.eql(u8, p.name, "resample") or std.mem.eql(u8, p.name, "velocity") or std.mem.eql(u8, p.name, "smaa"))
        {
            try std.testing.expect(!p.enabled);
        };
    }
}

fn expectRoundTrip(h: *host_mod.Host) !void {
    const text = try h.graphText(gpa);
    defer gpa.free(text);
    const src = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(src);
    var d: schema.Diag = .{};
    var parsed = schema.parse(gpa, "again.zon", src, &d) catch |err| {
        std.debug.print("{s}\n{s}\n", .{ d.message(), text });
        return err;
    };
    defer parsed.deinit();
    const out = try writer_mod.toOwned(gpa, parsed.graph);
    defer gpa.free(out);
    try std.testing.expectEqualStrings(text, out);
    var plan = plan_mod.compile(gpa, "again.zon", &parsed.graph, h.reg.slice(), &one_output, &d, .{}) catch |err| {
        std.debug.print("{s}\n", .{d.message()});
        return err;
    };
    plan.deinit();
}

test "rendergraph: quality: add to graph writes the materials it made next to the graph on save" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    // The template has neither the taa nor the resample material; hero3d has both on disk.
    const r = try Rig.open(template_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .taa);
    try q.addToGraph(h, .render_scale);
    try std.testing.expect(h.findMaterial("materials/taa.material") != null);
    try h.save();
    try std.testing.expect(wasWritten("render.zon"));
    try std.testing.expect(wasWritten("materials/taa.material"));
    try std.testing.expect(wasWritten("materials/resample.material"));
    try std.testing.expect(!h.dirty);

    clearWritten();
    const r2 = try Rig.open(hero3d_path);
    defer r2.close();
    try q.addToGraph(r2.h(), .taa);
    try r2.h().save();
    try std.testing.expect(wasWritten("hero3d.zon"));
    try std.testing.expect(!wasWritten("taa.material"));
}

test "rendergraph: quality: the sharpness follows what upscales the scene" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try std.testing.expectEqual(@as(?f32, null), q.sharpness(h));
    try std.testing.expect(!q.setSharpness(h, 0.3));
    try addAll(h);
    try q.setUpscaler(h, .{ .render_scale = 0.7 });
    try std.testing.expect(q.setSharpness(h, 0.3));
    try std.testing.expectEqual(@as(?f32, 0.3), q.sharpness(h));
    try q.setUpscaler(h, .{ .fsr2 = .balanced });
    try std.testing.expectEqual(@as(?f32, 0.5), q.sharpness(h));
    try std.testing.expect(q.setSharpness(h, 0.8));
    try std.testing.expectEqual(@as(?f32, 0.8), q.sharpness(h));
    try std.testing.expect(!q.setSharpness(h, 1.5));
}

test "rendergraph: quality: the temporal pass that is on gets the jitter, whatever the order in the graph" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try addAll(h);
    try q.setUpscaler(h, .{ .fsr2 = .balanced });
    const st = h.plan.steps[h.plan.history_step.?];
    try std.testing.expect(st.data.fullscreen.fsr2);
    try q.setAntialiasing(h, .taa);
    const st2 = h.plan.steps[h.plan.history_step.?];
    try std.testing.expect(st2.data.fullscreen.history);
}

fn passIndex(h: *host_mod.Host, name: []const u8) usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return i;
    unreachable;
}

test "rendergraph: quality: volumetric fog is added before the opaque pass, off, and switches with its checks" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .volumetric_fog));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .volumetric_fog).?, "no volumetric_fog stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .volumetric_fog, true));
        try std.testing.expect(!q.stageEnabled(h, .volumetric_fog));
        try q.setStage(h, .volumetric_fog, false);

        try q.addToGraph(h, .volumetric_fog);
        try std.testing.expect(q.has(h, .volumetric_fog));
        try std.testing.expect(h.dirty);
        const fog = passIndex(h, "volumetric_fog");
        try std.testing.expect(fog < passIndex(h, "opaque"));
        // After the shadow stage whose map it reads.
        try std.testing.expect(fog > passIndex(h, "sun_shadow"));
        const sp = h.parsed.graph.passes[fog].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.volumetric_fog, sp.stage);
        try std.testing.expect(sp.reads.len >= 1);
        try std.testing.expect(!h.parsed.graph.passes[fog].enabled);
        // Adding it again changes nothing.
        try q.addToGraph(h, .volumetric_fog);
        try std.testing.expectEqual(fog, passIndex(h, "volumetric_fog"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .volumetric_fog));
        try q.setStage(h, .volumetric_fog, true);
        try std.testing.expect(q.stageEnabled(h, .volumetric_fog));
        try expectNoWarnings(h);
        try q.setStage(h, .volumetric_fog, false);
        try std.testing.expect(!q.stageEnabled(h, .volumetric_fog));
    }
}

/// The target a pass reads in the input slot `slot`.
fn inputOf(h: *host_mod.Host, pass: []const u8, slot: []const u8) []const u8 {
    for (h.parsed.graph.passes[passIndex(h, pass)].kind.fullscreen.inputs) |inp| if (std.mem.eql(u8, inp.slot, slot)) return inp.target;
    unreachable;
}

test "rendergraph: quality: SDFGI is added before the opaque pass, off, and switches with its checks" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .sdfgi));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .sdfgi).?, "no sdfgi stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .sdfgi, true));
        try std.testing.expect(!q.stageEnabled(h, .sdfgi));
        try q.setStage(h, .sdfgi, false);

        try q.addToGraph(h, .sdfgi);
        try std.testing.expect(q.has(h, .sdfgi));
        try std.testing.expect(h.dirty);
        const gi = passIndex(h, "sdfgi");
        try std.testing.expect(gi < passIndex(h, "opaque"));
        const sp = h.parsed.graph.passes[gi].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.sdfgi, sp.stage);
        try std.testing.expectEqual(@as(usize, 0), sp.reads.len);
        try std.testing.expect(!h.parsed.graph.passes[gi].enabled);
        // Adding it again changes nothing.
        try q.addToGraph(h, .sdfgi);
        try std.testing.expectEqual(gi, passIndex(h, "sdfgi"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .sdfgi));
        try q.setStage(h, .sdfgi, true);
        try std.testing.expect(q.stageEnabled(h, .sdfgi));
        try expectNoWarnings(h);
        try q.setStage(h, .sdfgi, false);
        try std.testing.expect(!q.stageEnabled(h, .sdfgi));
    }
}

test "rendergraph: quality: particles are added after the transparent pass, off, and switch with their checks" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .particles));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .particles).?, "no particles stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .particles, true));
        try q.setStage(h, .particles, false);

        try q.addToGraph(h, .particles);
        try std.testing.expect(q.has(h, .particles));
        const pi = passIndex(h, "particles");
        try std.testing.expect(pi > passIndex(h, "opaque"));
        const sp = h.parsed.graph.passes[pi].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.particles, sp.stage);
        try std.testing.expect(!h.parsed.graph.passes[pi].enabled);
        try q.addToGraph(h, .particles);
        try std.testing.expectEqual(pi, passIndex(h, "particles"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .particles));
        try q.setStage(h, .particles, true);
        try std.testing.expect(q.stageEnabled(h, .particles));
        try q.setStage(h, .particles, false);
        try std.testing.expect(!q.stageEnabled(h, .particles));
    }
}

test "rendergraph: an sdfgi stage takes no targets and no material" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .sdfgi);
    const gi = passIndex(h, "sdfgi");
    const keep = h.parsed.graph.passes[gi].kind.scene3d;
    h.passMut(gi).kind = .{ .scene3d = .{ .stage = .sdfgi, .reads = &.{"sun_shadow"} } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage sdfgi reads nothing") != null);
    h.passMut(gi).kind = .{ .scene3d = .{ .stage = .sdfgi, .material = "materials/pbr.material" } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage sdfgi draws no meshes") != null);
    h.passMut(gi).kind = .{ .scene3d = .{ .stage = .sdfgi, .depth = "depth" } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage sdfgi draws no depth") != null);
    h.passMut(gi).kind = .{ .scene3d = keep };
    try std.testing.expect(h.recompile(&.{}));
}

test "rendergraph: quality: screen space reflections are added after the meshes, off, and switch with their checks" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .ssr));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .ssr).?, "no ssr stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .ssr, true));
        try std.testing.expect(!q.stageEnabled(h, .ssr));
        try q.setStage(h, .ssr, false);

        try q.addToGraph(h, .ssr);
        try std.testing.expect(q.has(h, .ssr));
        try std.testing.expect(h.dirty);
        const stage = passIndex(h, "ssr");
        try std.testing.expect(stage > passIndex(h, "opaque"));
        try std.testing.expect(stage < passIndex(h, "tonemap"));
        const sp = h.parsed.graph.passes[stage].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.ssr, sp.stage);
        try std.testing.expectEqualStrings("hdr_ssr", sp.color);
        try std.testing.expectEqualStrings("hdr", sp.reads[0]);
        try std.testing.expect(!h.parsed.graph.passes[stage].enabled);
        // The tonemap reads what the stage wrote in place of the scene.
        const tone = h.parsed.graph.passes[passIndex(h, "tonemap")].kind.fullscreen;
        try std.testing.expectEqualStrings("hdr_ssr", tone.inputs[0].target);
        // Adding it again changes nothing.
        try q.addToGraph(h, .ssr);
        try std.testing.expectEqual(stage, passIndex(h, "ssr"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .ssr));
        try q.setStage(h, .ssr, true);
        try std.testing.expect(q.stageEnabled(h, .ssr));
        try q.setStage(h, .ssr, false);
        try std.testing.expect(!q.stageEnabled(h, .ssr));
    }
}

test "rendergraph: quality: screen space reflections go in front of the temporal pass, whichever was added first" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for ([_][2]q.Feature{ .{ .ssr, .taa }, .{ .taa, .ssr }, .{ .ssr, .fsr2 }, .{ .fsr2, .ssr } }) |order| {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, order[0]);
        try q.addToGraph(h, order[1]);
        try expectRoundTrip(h);
        try expectNoWarnings(h);
        const temporal = if (order[0] == .taa or order[1] == .taa) "taa" else "fsr2";
        try std.testing.expect(passIndex(h, "ssr") < passIndex(h, temporal));
        try std.testing.expectEqualStrings("hdr_ssr", inputOf(h, temporal, "color"));
        // Both are still found as the scene's stages.
        try std.testing.expect(q.has(h, .ssr));
        try std.testing.expect(q.has(h, if (std.mem.eql(u8, temporal, "taa")) .taa else .fsr2));
        try q.setStage(h, .ssr, true);
        try q.setAntialiasing(h, if (std.mem.eql(u8, temporal, "taa")) .taa else .none);
        try expectNoWarnings(h);
    }
}

test "rendergraph: quality: screen space reflections follow the render scale" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .ssr);
    try q.addToGraph(h, .render_scale);
    try q.setUpscaler(h, .{ .render_scale = 0.5 });
    try expectNoWarnings(h);
    for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "hdr_ssr")) try std.testing.expect(t.scaled);
}

test "rendergraph: quality: glow is added before the tonemap, off, and switches with its check" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .glow));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .glow).?, "no glow stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .glow, true));
        try std.testing.expect(!q.stageEnabled(h, .glow));
        try q.setStage(h, .glow, false);

        try q.addToGraph(h, .glow);
        try std.testing.expect(q.has(h, .glow));
        const stage = passIndex(h, "glow");
        try std.testing.expect(stage > passIndex(h, "opaque"));
        try std.testing.expect(stage < passIndex(h, "tonemap"));
        const sp = h.parsed.graph.passes[stage].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.glow, sp.stage);
        try std.testing.expectEqualStrings("hdr_glow", sp.color);
        try std.testing.expectEqualStrings("hdr", sp.reads[0]);
        try std.testing.expect(!h.parsed.graph.passes[stage].enabled);
        const tone = h.parsed.graph.passes[passIndex(h, "tonemap")].kind.fullscreen;
        try std.testing.expectEqualStrings("hdr_glow", tone.inputs[0].target);
        try q.addToGraph(h, .glow);
        try std.testing.expectEqual(stage, passIndex(h, "glow"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .glow));
        try q.setStage(h, .glow, true);
        try std.testing.expect(q.stageEnabled(h, .glow));
        try q.setStage(h, .glow, false);
        try std.testing.expect(!q.stageEnabled(h, .glow));
    }
}

test "rendergraph: quality: glow goes after the temporal pass and the reflections, whichever was added first" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const orders = [_][3]q.Feature{
        .{ .glow, .taa, .ssr },  .{ .taa, .glow, .ssr },  .{ .ssr, .taa, .glow },  .{ .glow, .ssr, .taa },
        .{ .glow, .fsr2, .ssr }, .{ .fsr2, .glow, .ssr }, .{ .ssr, .glow, .fsr2 },
    };
    for (orders) |order| {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        for (order) |f| try q.addToGraph(h, f);
        try expectRoundTrip(h);
        try expectNoWarnings(h);
        const temporal = if (order[0] == .taa or order[1] == .taa or order[2] == .taa) "taa" else "fsr2";
        try std.testing.expect(passIndex(h, "ssr") < passIndex(h, temporal));
        try std.testing.expect(passIndex(h, temporal) < passIndex(h, "glow"));
        try std.testing.expect(passIndex(h, "glow") < passIndex(h, "tonemap"));
        // The glow reads what the temporal pass wrote and the tonemap what the glow wrote.
        const sp = h.parsed.graph.passes[passIndex(h, "glow")].kind.scene3d;
        const tp = h.parsed.graph.passes[passIndex(h, temporal)].kind.fullscreen;
        try std.testing.expectEqualStrings(tp.target, sp.reads[0]);
        try std.testing.expectEqualStrings(sp.color, inputOf(h, "tonemap", "hdr"));
        try std.testing.expect(q.has(h, .glow));
        try q.setStage(h, .glow, true);
        if (std.mem.eql(u8, temporal, "taa")) try q.setAntialiasing(h, .taa);
        try expectNoWarnings(h);
    }
}

test "rendergraph: quality: glow follows the render scale and an FSR2 output" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .glow);
        try q.addToGraph(h, .render_scale);
        try q.setUpscaler(h, .{ .render_scale = 0.5 });
        try expectNoWarnings(h);
        for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "hdr_glow")) try std.testing.expect(t.scaled);
    }
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .glow);
        try q.addToGraph(h, .fsr2);
        try q.setUpscaler(h, .{ .fsr2 = .balanced });
        try expectNoWarnings(h);
        for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "hdr_glow")) try std.testing.expect(!t.scaled);
    }
}

test "rendergraph: a glow stage reads one target and draws no meshes" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .glow);
    const gi = passIndex(h, "glow");
    const keep = h.parsed.graph.passes[gi].kind.scene3d;
    h.passMut(gi).kind = .{ .scene3d = .{ .stage = .glow, .color = keep.color, .reads = &.{ "hdr", "ao" } } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage glow reads the HDR scene colour") != null);
    h.passMut(gi).kind = .{ .scene3d = .{ .stage = .glow, .color = keep.color, .reads = keep.reads, .depth = "depth" } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage glow draws no depth") != null);
    h.passMut(gi).kind = .{ .scene3d = keep };
    try std.testing.expect(h.recompile(&.{}));
}

test "rendergraph: quality: exposure is added before the tonemap, off, and switches with its check" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .exposure));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .exposure).?, "no exposure stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .exposure, true));
        try std.testing.expect(!q.stageEnabled(h, .exposure));
        try q.setStage(h, .exposure, false);

        try q.addToGraph(h, .exposure);
        try std.testing.expect(q.has(h, .exposure));
        const stage = passIndex(h, "exposure");
        try std.testing.expect(stage > passIndex(h, "opaque"));
        try std.testing.expect(stage < passIndex(h, "tonemap"));
        const sp = h.parsed.graph.passes[stage].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.exposure, sp.stage);
        try std.testing.expectEqualStrings("hdr_exposed", sp.color);
        try std.testing.expectEqualStrings("hdr", sp.reads[0]);
        try std.testing.expect(!h.parsed.graph.passes[stage].enabled);
        try std.testing.expectEqualStrings("hdr_exposed", inputOf(h, "tonemap", "hdr"));
        try q.addToGraph(h, .exposure);
        try std.testing.expectEqual(stage, passIndex(h, "exposure"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .exposure));
        try q.setStage(h, .exposure, true);
        try std.testing.expect(q.stageEnabled(h, .exposure));
        try q.setStage(h, .exposure, false);
        try std.testing.expect(!q.stageEnabled(h, .exposure));
    }
}

test "rendergraph: quality: exposure goes after the temporal pass and the reflections and before the glow, whichever was added first" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const orders = [_][4]q.Feature{
        .{ .exposure, .glow, .taa, .ssr },  .{ .glow, .exposure, .taa, .ssr },  .{ .taa, .glow, .exposure, .ssr },
        .{ .ssr, .taa, .exposure, .glow },  .{ .glow, .ssr, .taa, .exposure },  .{ .exposure, .fsr2, .glow, .ssr },
        .{ .glow, .fsr2, .ssr, .exposure }, .{ .fsr2, .exposure, .ssr, .glow },
    };
    for (orders) |order| {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        for (order) |f| try q.addToGraph(h, f);
        try expectRoundTrip(h);
        try expectNoWarnings(h);
        var temporal: []const u8 = "fsr2";
        for (order) |f| if (f == .taa) {
            temporal = "taa";
        };
        try std.testing.expect(passIndex(h, "ssr") < passIndex(h, temporal));
        try std.testing.expect(passIndex(h, temporal) < passIndex(h, "exposure"));
        try std.testing.expect(passIndex(h, "exposure") < passIndex(h, "glow"));
        try std.testing.expect(passIndex(h, "glow") < passIndex(h, "tonemap"));
        // Each stage reads what the one before it wrote, and the tonemap what the glow wrote.
        const ex = h.parsed.graph.passes[passIndex(h, "exposure")].kind.scene3d;
        const gl = h.parsed.graph.passes[passIndex(h, "glow")].kind.scene3d;
        const tp = h.parsed.graph.passes[passIndex(h, temporal)].kind.fullscreen;
        try std.testing.expectEqualStrings(tp.target, ex.reads[0]);
        try std.testing.expectEqualStrings(ex.color, gl.reads[0]);
        try std.testing.expectEqualStrings(gl.color, inputOf(h, "tonemap", "hdr"));
        try q.setStage(h, .exposure, true);
        try q.setStage(h, .glow, true);
        if (std.mem.eql(u8, temporal, "taa")) try q.setAntialiasing(h, .taa);
        try expectNoWarnings(h);
    }
}

test "rendergraph: quality: exposure follows the render scale and an FSR2 output" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .exposure);
        try q.addToGraph(h, .render_scale);
        try q.setUpscaler(h, .{ .render_scale = 0.5 });
        try expectNoWarnings(h);
        for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "hdr_exposed")) try std.testing.expect(t.scaled);
    }
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .exposure);
        try q.addToGraph(h, .fsr2);
        try q.setUpscaler(h, .{ .fsr2 = .balanced });
        try expectNoWarnings(h);
        for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "hdr_exposed")) try std.testing.expect(!t.scaled);
    }
}

test "rendergraph: quality: screen space indirect lighting goes in before the opaque pass, off, and switches with its depth" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .ssil));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .ssil).?, "no ssil stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .ssil, true));
        try std.testing.expect(!q.stageEnabled(h, .ssil));
        try q.setStage(h, .ssil, false);

        try q.addToGraph(h, .ssil);
        try std.testing.expect(q.has(h, .ssil));
        try std.testing.expect(h.dirty);
        const stage = passIndex(h, "ssil");
        const op = passIndex(h, "opaque");
        try std.testing.expect(stage < op);
        const sp = h.parsed.graph.passes[stage].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.ssil, sp.stage);
        try std.testing.expectEqualStrings("ssil", sp.color);
        try std.testing.expectEqualStrings("hdr", sp.reads[1]);
        try std.testing.expect(!h.parsed.graph.passes[stage].enabled);
        // The depth it reads is single-sample, written before it, and is not the scene's own.
        const opaque_depth = h.parsed.graph.passes[op].kind.scene3d.depth;
        try std.testing.expect(!std.mem.eql(u8, sp.reads[0], opaque_depth));
        // The opaque pass reads what the stage wrote.
        var read_it = false;
        for (h.parsed.graph.passes[op].kind.scene3d.reads) |rn| if (std.mem.eql(u8, rn, "ssil")) {
            read_it = true;
        };
        try std.testing.expect(read_it);
        // Adding it again changes nothing.
        try q.addToGraph(h, .ssil);
        try std.testing.expectEqual(stage, passIndex(h, "ssil"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .ssil));
        try q.setStage(h, .ssil, true);
        try std.testing.expect(q.stageEnabled(h, .ssil));
        try q.setStage(h, .ssil, false);
        try std.testing.expect(!q.stageEnabled(h, .ssil));
    }
}

test "rendergraph: quality: the depth prepass added for the indirect light runs with the stage, and the graph's own is shared" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    // hero3d has a single-sample depth of its ambient occlusion: the stage reads that one and adds no prepass.
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .ssil);
        const sp = h.parsed.graph.passes[passIndex(h, "ssil")].kind.scene3d;
        try std.testing.expectEqualStrings("depth_ao", sp.reads[0]);
        try std.testing.expectEqual(@as(usize, passIndex(h, "ssil") + 1), passIndex(h, "opaque"));
        for (h.parsed.graph.passes) |p| try std.testing.expect(!std.mem.eql(u8, p.name, "ssil_depth"));
    }
    // A graph with only the scene's depth gets a prepass of its own, off until the stage is, and MSAA does not break it.
    {
        const r = try Rig.open("checks/3d/aa.zon");
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .ssil);
        const sp = h.parsed.graph.passes[passIndex(h, "ssil")].kind.scene3d;
        try std.testing.expectEqualStrings("depth_ssil", sp.reads[0]);
        try std.testing.expect(!passOn(h, "ssil_depth"));
        try q.setStage(h, .ssil, true);
        try std.testing.expect(passOn(h, "ssil_depth") and passOn(h, "ssil"));
        try q.setAntialiasing(h, .{ .msaa = 4 });
        try expectNoWarnings(h);
        try q.setStage(h, .ssil, false);
        try std.testing.expect(!passOn(h, "ssil_depth") and !passOn(h, "ssil"));
    }
}

test "rendergraph: quality: screen space indirect lighting survives every antialiasing and upscaling mode" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .ssil);
    try q.addToGraph(h, .ssr);
    try q.addToGraph(h, .taa);
    try q.addToGraph(h, .fsr2);
    try q.addToGraph(h, .render_scale);
    try q.setStage(h, .ssil, true);
    try expectRoundTrip(h);
    for ([_]q.Antialiasing{ .taa, .fxaa, .{ .msaa = 4 }, .none }) |mode| {
        try q.setAntialiasing(h, mode);
        try std.testing.expect(q.stageEnabled(h, .ssil));
        try expectNoWarnings(h);
    }
    for ([_]q.Upscaler{ .{ .render_scale = 0.6 }, .{ .fsr2 = .balanced }, .off }) |mode| {
        try q.setUpscaler(h, mode);
        try std.testing.expect(q.stageEnabled(h, .ssil));
        try expectNoWarnings(h);
    }
    // The stage's targets follow the render scale with the scene's.
    try q.setUpscaler(h, .{ .render_scale = 0.5 });
    for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "ssil")) try std.testing.expect(t.scaled);
}

test "rendergraph: quality: a 2D graph refuses volumetric fog" {
    if (!profile.has3d) return error.SkipZigTest;
    const src: [:0]const u8 =
        \\.{
        \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
        \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
        \\    .passes = .{
        \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
        \\        .{ .name = "final", .kind = .{ .present = .{ .effect = "post", .inputs = .{.{ .slot = "screen", .target = "scene" }}, .layers = .{"hud"} } } },
        \\    },
        \\}
    ;
    var reg = fx.Registry.withBuiltins();
    var d: schema.Diag = .{};
    var h = try host_mod.Host.init(gpa, &reg, .{ .name = "render.zon", .embedded = src }, &one_output, &d);
    defer h.deinit();
    try std.testing.expect(std.mem.indexOf(u8, q.canAdd(&h, .volumetric_fog).?, "no 3D scene") != null);
    try std.testing.expectError(error.Refused, q.addToGraph(&h, .volumetric_fog));
    try std.testing.expectError(error.Unavailable, q.setStage(&h, .volumetric_fog, true));
    try std.testing.expect(std.mem.indexOf(u8, q.canAdd(&h, .sdfgi).?, "no 3D scene") != null);
    try std.testing.expectError(error.Refused, q.addToGraph(&h, .sdfgi));
    try std.testing.expectError(error.Unavailable, q.setStage(&h, .sdfgi, true));
    try std.testing.expect(std.mem.indexOf(u8, q.canAdd(&h, .ssr).?, "opaque_pass") != null);
    try std.testing.expectError(error.Refused, q.addToGraph(&h, .ssr));
    try std.testing.expectError(error.Unavailable, q.setStage(&h, .ssr, true));
}

test "rendergraph: quality: the graphs that already have some of the passes take the rest and every mode" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const paths = [_][:0]const u8{ "checks/3d/aa.zon", "checks/3d/fsr2.zon", "checks/3d/smaa.zon" };
    for (paths) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try addAll(h);
        try expectRoundTrip(h);
        for ([_]q.Antialiasing{ .taa, .fxaa, .{ .smaa = .ultra }, .{ .msaa = 4 }, .none }) |mode| {
            try q.setAntialiasing(h, mode);
            try std.testing.expectEqualDeep(mode, q.antialiasing(h));
            try expectNoWarnings(h);
        }
        for ([_]q.Upscaler{ .{ .render_scale = 0.6 }, .{ .fsr2 = .ultra_performance }, .off }) |mode| {
            try q.setUpscaler(h, mode);
            try std.testing.expectEqualDeep(mode, q.upscaler(h));
            try expectNoWarnings(h);
        }
        try std.testing.expectEqual(@as(f32, 1), h.plan.render_scale);
    }
}

test "rendergraph: quality: depth of field is added before the tonemap, off, and switches with its depth" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    for (graphs) |path| {
        const r = try Rig.open(path);
        defer r.close();
        const h = r.h();
        try std.testing.expect(!q.has(h, .dof));
        try std.testing.expect(std.mem.indexOf(u8, q.stageAvailability(h, .dof).?, "no dof stage") != null);
        try std.testing.expectError(error.Unavailable, q.setStage(h, .dof, true));
        try std.testing.expect(!q.stageEnabled(h, .dof));
        try q.setStage(h, .dof, false);

        try q.addToGraph(h, .dof);
        try std.testing.expect(q.has(h, .dof));
        const stage = passIndex(h, "dof");
        try std.testing.expect(stage > passIndex(h, "opaque"));
        try std.testing.expect(stage < passIndex(h, "tonemap"));
        const sp = h.parsed.graph.passes[stage].kind.scene3d;
        try std.testing.expectEqual(schema.Stage3D.dof, sp.stage);
        try std.testing.expectEqualStrings("hdr_dof", sp.color);
        try std.testing.expectEqualStrings("hdr", sp.reads[0]);
        try std.testing.expectEqual(@as(usize, 2), sp.reads.len);
        // The depth is single-sample, though the scene's own may not be.
        for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, sp.reads[1])) {
            try std.testing.expectEqual(@as(u8, 1), t.samples);
        };
        try std.testing.expect(!h.parsed.graph.passes[stage].enabled);
        const tone = h.parsed.graph.passes[passIndex(h, "tonemap")].kind.fullscreen;
        try std.testing.expectEqualStrings("hdr_dof", tone.inputs[0].target);
        try q.addToGraph(h, .dof);
        try std.testing.expectEqual(stage, passIndex(h, "dof"));
        try expectRoundTrip(h);
        try expectNoWarnings(h);

        try std.testing.expectEqual(@as(?[]const u8, null), q.stageAvailability(h, .dof));
        try q.setStage(h, .dof, true);
        try std.testing.expect(q.stageEnabled(h, .dof));
        // The pass that draws the depth runs with the stage.
        for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .depth_prepass and std.mem.eql(u8, p.kind.scene3d.depth, sp.reads[1])) try std.testing.expect(h.isEnabled(i));
        try expectNoWarnings(h);
        try q.setStage(h, .dof, false);
        try std.testing.expect(!q.stageEnabled(h, .dof));
    }
}

test "rendergraph: quality: depth of field goes after the temporal pass and before the glow, whichever was added first" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const orders = [_][4]q.Feature{
        .{ .dof, .taa, .glow, .ssr },  .{ .taa, .dof, .glow, .ssr }, .{ .glow, .dof, .taa, .ssr },  .{ .glow, .taa, .dof, .ssr },
        .{ .ssr, .taa, .glow, .dof },  .{ .dof, .glow, .ssr, .taa }, .{ .dof, .fsr2, .glow, .ssr }, .{ .glow, .fsr2, .dof, .ssr },
        .{ .fsr2, .glow, .dof, .ssr },
    };
    for (orders) |order| {
        const temporal = if (std.mem.indexOfScalar(q.Feature, &order, .taa) != null) "taa" else "fsr2";
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        for (order) |f| try q.addToGraph(h, f);
        try expectRoundTrip(h);
        try expectNoWarnings(h);
        try std.testing.expect(passIndex(h, "ssr") < passIndex(h, temporal));
        try std.testing.expect(passIndex(h, temporal) < passIndex(h, "dof"));
        try std.testing.expect(passIndex(h, "dof") < passIndex(h, "glow"));
        try std.testing.expect(passIndex(h, "glow") < passIndex(h, "tonemap"));
        // The stage reads what the temporal pass wrote, the glow what the stage wrote, the tonemap what the glow wrote.
        const dp = h.parsed.graph.passes[passIndex(h, "dof")].kind.scene3d;
        const gp = h.parsed.graph.passes[passIndex(h, "glow")].kind.scene3d;
        const tp = h.parsed.graph.passes[passIndex(h, temporal)].kind.fullscreen;
        try std.testing.expectEqualStrings(tp.target, dp.reads[0]);
        try std.testing.expectEqualStrings(dp.color, gp.reads[0]);
        try std.testing.expectEqualStrings(gp.color, inputOf(h, "tonemap", "hdr"));
        try q.setStage(h, .dof, true);
        try q.setStage(h, .glow, true);
        if (std.mem.eql(u8, temporal, "taa")) try q.setAntialiasing(h, .taa);
        try expectNoWarnings(h);
    }
}

test "rendergraph: quality: depth of field, exposure and glow come in that order, whichever was added first" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const perms = [_][3]q.Feature{
        .{ .dof, .exposure, .glow }, .{ .dof, .glow, .exposure }, .{ .exposure, .dof, .glow },
        .{ .exposure, .glow, .dof }, .{ .glow, .dof, .exposure }, .{ .glow, .exposure, .dof },
    };
    for ([_]q.Feature{ .taa, .fsr2 }) |temporal_f| {
        for (perms) |perm| for ([_]usize{ 0, 1, 2, 3 }) |at| {
            const r = try Rig.open(hero3d_path);
            defer r.close();
            const h = r.h();
            // The temporal pass and the reflections are added before, between or after the three.
            if (at == 0) {
                try q.addToGraph(h, temporal_f);
                try q.addToGraph(h, .ssr);
            }
            for (perm, 0..) |f, i| {
                if (at == 1 and i == 1) try q.addToGraph(h, temporal_f);
                if (at == 2 and i == 2) try q.addToGraph(h, .ssr);
                try q.addToGraph(h, f);
            }
            if (at == 1) try q.addToGraph(h, .ssr);
            if (at == 2) try q.addToGraph(h, temporal_f);
            if (at == 3) {
                try q.addToGraph(h, .ssr);
                try q.addToGraph(h, temporal_f);
            }
            try expectRoundTrip(h);
            try expectNoWarnings(h);
            const temporal = if (temporal_f == .taa) "taa" else "fsr2";
            try std.testing.expect(passIndex(h, "ssr") < passIndex(h, temporal));
            try std.testing.expect(passIndex(h, temporal) < passIndex(h, "dof"));
            try std.testing.expect(passIndex(h, "dof") < passIndex(h, "exposure"));
            try std.testing.expect(passIndex(h, "exposure") < passIndex(h, "glow"));
            try std.testing.expect(passIndex(h, "glow") < passIndex(h, "tonemap"));
            // Each stage reads what the one before it wrote, and the tonemap what the glow wrote.
            const tp = h.parsed.graph.passes[passIndex(h, temporal)].kind.fullscreen;
            const dp = h.parsed.graph.passes[passIndex(h, "dof")].kind.scene3d;
            const xp = h.parsed.graph.passes[passIndex(h, "exposure")].kind.scene3d;
            const gp = h.parsed.graph.passes[passIndex(h, "glow")].kind.scene3d;
            try std.testing.expectEqualStrings(tp.target, dp.reads[0]);
            try std.testing.expectEqualStrings(dp.color, xp.reads[0]);
            try std.testing.expectEqualStrings(xp.color, gp.reads[0]);
            try std.testing.expectEqualStrings(gp.color, inputOf(h, "tonemap", "hdr"));
            try q.setStage(h, .dof, true);
            try q.setStage(h, .exposure, true);
            try q.setStage(h, .glow, true);
            try expectNoWarnings(h);
        };
    }
}

test "rendergraph: quality: depth of field follows the render scale and an FSR2 output" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .dof);
        try q.addToGraph(h, .render_scale);
        try q.setUpscaler(h, .{ .render_scale = 0.5 });
        try q.setStage(h, .dof, true);
        try expectNoWarnings(h);
        for (h.parsed.graph.targets) |t| if (std.mem.eql(u8, t.name, "hdr_dof")) try std.testing.expect(t.scaled);
    }
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .dof);
        try q.addToGraph(h, .glow);
        try q.addToGraph(h, .fsr2);
        try q.setUpscaler(h, .{ .fsr2 = .balanced });
        try q.setStage(h, .dof, true);
        try expectNoWarnings(h);
        // The picture is the window's size, the depth the render's.
        for (h.parsed.graph.targets) |t| {
            if (std.mem.eql(u8, t.name, "hdr_dof") or std.mem.eql(u8, t.name, "hdr_glow")) try std.testing.expect(!t.scaled);
            if (std.mem.eql(u8, t.name, "depth_ao")) try std.testing.expect(t.scaled);
        }
    }
}

test "rendergraph: a dof stage reads the scene and one single-sample depth and draws no meshes" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .dof);
    const di = passIndex(h, "dof");
    const keep = h.parsed.graph.passes[di].kind.scene3d;
    h.passMut(di).kind = .{ .scene3d = .{ .stage = .dof, .color = keep.color, .reads = &.{"hdr"} } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage dof reads the HDR scene colour and a depth") != null);
    h.passMut(di).kind = .{ .scene3d = .{ .stage = .dof, .color = keep.color, .reads = &.{ "hdr", "depth" } } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "must be a single-sample .depth target") != null);
    h.passMut(di).kind = .{ .scene3d = .{ .stage = .dof, .color = keep.color, .reads = keep.reads, .depth = "depth" } };
    try std.testing.expect(!h.recompile(&.{}));
    try std.testing.expect(std.mem.indexOf(u8, h.diag.message(), "stage dof draws no depth") != null);
    h.passMut(di).kind = .{ .scene3d = keep };
    try std.testing.expect(h.recompile(&.{}));
}

const graph_2d_fxaa: [:0]const u8 =
    \\.{
    \\    .layers = .{ .{ .name = "world" }, .{ .name = "hud" } },
    \\    .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
    \\    .passes = .{
    \\        .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "world", .targets = .{"scene"} } } },
    \\        .{ .name = "fxaa", .kind = .{ .present = .{ .effect = "fxaa", .inputs = .{.{ .slot = "src", .target = "scene" }}, .layers = .{"hud"} } } },
    \\    },
    \\}
;

fn expectSmaaWarning(h: *host_mod.Host, smaa_on: bool) !void {
    if (profile.has_smaa or !smaa_on) return expectNoWarnings(h);
    try std.testing.expectEqual(@as(usize, 1), h.plan.warnings.len);
    try std.testing.expect(std.mem.indexOf(u8, h.plan.warnings[0], "SMAA is not in this build: rebuild to use it") != null);
}

test "rendergraph: quality: a 2D graph adds SMAA, sets its presets and reads them back; a build without SMAA warns" {
    const r = try Rig.openSource(.{ .name = "render.zon", .embedded = graph_2d_fxaa });
    defer r.close();
    const h = r.h();
    try std.testing.expect(q.antialiasingAvailability(h, .{ .smaa = .high }) != null);
    try std.testing.expectEqual(@as(?q.Feature, .smaa), q.antialiasingNeeds(h, .{ .smaa = .high }));
    try std.testing.expectEqual(@as(?[]const u8, null), q.canAdd(h, .smaa));
    try q.addToGraph(h, .smaa);
    try expectSmaaWarning(h, false);
    for ([_]q.SmaaPreset{ .low, .medium, .high, .ultra }) |preset| {
        try q.setAntialiasing(h, .{ .smaa = preset });
        try std.testing.expectEqualDeep(q.Antialiasing{ .smaa = preset }, q.antialiasing(h));
        try expectSmaaWarning(h, true);
    }
    try q.setAntialiasing(h, .fxaa);
    try std.testing.expect(passOn(h, "fxaa") and !passOn(h, "smaa"));
    try expectSmaaWarning(h, false);
    try q.setAntialiasing(h, .none);
    try std.testing.expect(!passOn(h, "fxaa") and !passOn(h, "smaa"));
}

test "rendergraph: quality: FXAA and SMAA go into Courier's graph, whose last pass is a bloom present pass with five inputs and the HUD layer" {
    const r = try Rig.open("examples/courier/render.zon");
    defer r.close();
    const h = r.h();
    const g = &h.parsed.graph;
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(h));
    try expectNoWarnings(h);
    try q.addToGraph(h, .fxaa);
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(h));
    try expectNoWarnings(h);
    const last = g.passes[g.passes.len - 1];
    try std.testing.expectEqualStrings("fxaa", last.kind.present.effect);
    try std.testing.expect(!last.enabled);
    try std.testing.expectEqualSlices(u8, "hud", last.kind.present.layers[0]);
    const fin = g.passes[g.passes.len - 2];
    try std.testing.expectEqualStrings("final", fin.name);
    try std.testing.expectEqualStrings("bloom_final", fin.kind.fullscreen.effect);
    try std.testing.expectEqual(@as(usize, 5), fin.kind.fullscreen.inputs.len);
    try std.testing.expectEqualStrings(fin.kind.fullscreen.target, last.kind.present.inputs[0].target);
    const mid = g.targets[targetIndex(h, fin.kind.fullscreen.target).?];
    try std.testing.expect(mid.format == .rgba8 and mid.samples == 1 and mid.size == null and !mid.scaled);
    try q.addToGraph(h, .smaa);
    try std.testing.expectEqual(q.Antialiasing.none, q.antialiasing(h));
    try expectNoWarnings(h);
    try q.setAntialiasing(h, .{ .smaa = .ultra });
    try std.testing.expectEqualDeep(q.Antialiasing{ .smaa = .ultra }, q.antialiasing(h));
    try expectSmaaWarning(h, true);
    try q.setAntialiasing(h, .fxaa);
    try expectNoWarnings(h);
    try q.setAntialiasing(h, .none);
    try std.testing.expect(!passOn(h, "fxaa") and !passOn(h, "smaa"));
}

fn targetIndex(h: *const host_mod.Host, name: []const u8) ?usize {
    for (h.parsed.graph.targets, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return i;
    return null;
}

fn running(h: *host_mod.Host, name: []const u8) bool {
    return h.isEnabled(passIndex(h, name));
}

fn setSwitch(h: *host_mod.Host, name: []const u8, on: bool) !void {
    try std.testing.expect(h.setEnabled(passIndex(h, name), on));
}

fn switchedOn(h: *host_mod.Host, name: []const u8) bool {
    return h.parsed.graph.passes[passIndex(h, name)].enabled;
}

fn readerCount(h: *host_mod.Host, name: []const u8) usize {
    var names: [8][]const u8 = undefined;
    return h.readers(passIndex(h, name), &names);
}

test "rendergraph: a depth prepass that an enabled pass reads keeps running when it is switched off, and stops with its last reader" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try setSwitch(h, "ssao_depth", false);
        try std.testing.expect(!switchedOn(h, "ssao_depth") and running(h, "ssao_depth"));
        try std.testing.expectEqual(@as(usize, 2), readerCount(h, "ssao_depth"));
        try setSwitch(h, "ssao", false);
        try std.testing.expect(running(h, "ssao_depth"));
        try setSwitch(h, "ssao_blur", false);
        try std.testing.expect(!running(h, "ssao_depth"));
        try setSwitch(h, "ssao", true);
        try std.testing.expect(running(h, "ssao_depth"));
        try std.testing.expectEqual(@as(usize, 1), readerCount(h, "ssao_depth"));
    }
    for ([_][]const u8{ "dof", "ssil", "both" }) |which| {
        const r = try Rig.open(hero3d_path);
        defer r.close();
        const h = r.h();
        try q.addToGraph(h, .dof);
        try q.addToGraph(h, .ssil);
        for ([_][]const u8{ "ssao", "ssao_blur", "ssao_depth" }) |n| try setSwitch(h, n, false);
        try std.testing.expect(!running(h, "ssao_depth"));
        const dof_on = !std.mem.eql(u8, which, "ssil");
        const ssil_on = !std.mem.eql(u8, which, "dof");
        if (dof_on) try q.setStage(h, .dof, true);
        if (ssil_on) try q.setStage(h, .ssil, true);
        try std.testing.expect(running(h, "ssao_depth"));
        try std.testing.expectEqual(@as(usize, @intFromBool(dof_on)) + @intFromBool(ssil_on), readerCount(h, "ssao_depth"));
        try setSwitch(h, "ssao_depth", false);
        try std.testing.expect(running(h, "ssao_depth"));
        if (dof_on) {
            try q.setStage(h, .dof, false);
            try std.testing.expectEqual(ssil_on, running(h, "ssao_depth"));
        }
        if (ssil_on) try q.setStage(h, .ssil, false);
        try std.testing.expect(!running(h, "ssao_depth"));
    }
}

test "rendergraph: the velocity stage runs while the temporal pass reads it, whatever its own switch says" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    const r = try Rig.open(hero3d_path);
    defer r.close();
    const h = r.h();
    try q.addToGraph(h, .taa);
    try std.testing.expect(!running(h, "velocity"));
    try q.setAntialiasing(h, .taa);
    try std.testing.expect(running(h, "velocity"));
    try setSwitch(h, "velocity", false);
    try std.testing.expect(running(h, "velocity"));
    try q.setAntialiasing(h, .none);
    try std.testing.expect(!running(h, "velocity"));
}

var edits: []const [2][]const u8 = &.{};

fn readEdited(path: [:0]const u8, alloc: std.mem.Allocator) ?[]u8 {
    const fileio = @import("../fileio.zig");
    const data = fileio.readFile(path) orelse return null;
    defer fileio.alloc.free(data);
    var text: []u8 = alloc.dupe(u8, data) catch return null;
    if (!std.mem.endsWith(u8, path, ".zon")) return text;
    for (edits) |e| {
        const next = std.mem.replaceOwned(u8, alloc, text, e[0], e[1]) catch return null;
        alloc.free(text);
        text = next;
    }
    return text;
}

test "rendergraph: a graph file that lists the prepass off but has a reader on runs the prepass" {
    if (!profile.has3d) return error.SkipZigTest;
    defer clearWritten();
    edits = &.{.{ ".{ .name = \"ssao_depth\", ", ".{ .name = \"ssao_depth\", .enabled = false, " }};
    defer edits = &.{};
    const r = try Rig.openSource(.{ .name = "render.zon", .path = hero3d_path, .read = readEdited, .write = captureWrite });
    defer r.close();
    const h = r.h();
    try std.testing.expect(!switchedOn(h, "ssao_depth"));
    try std.testing.expect(running(h, "ssao_depth"));
    try setSwitch(h, "ssao", false);
    try setSwitch(h, "ssao_blur", false);
    try std.testing.expect(!running(h, "ssao_depth"));
}
