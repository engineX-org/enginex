//! The Render Graph panel: the passes of the running render graph in order with a switch each, the
//! settings of a pass (the fields of its effect, or the parameters of its material) editable live,
//! and a viewer for any render target of the frame. Save writes `render.zon` canonically, and the
//! selected pass's material back to its `.material` file.
//!
//! The Quality section at the top picks the antialiasing and the upscaling by name (`rendergraph.quality`),
//! greys out what the graph or the device cannot do with the reason as a tooltip, and adds the passes a
//! missing mode needs. Below it, the Targets list sets the samples of each target (1, 2, 4 or 8:
//! multisampling); the pass list switches single passes, and the settings edit their quality and that
//! of every other effect.
//!
//! Edits change the graph in memory (`rendergraph.host.Host`); the graph file reload of the engine
//! keeps working, so saving the file and editing it by hand are both fine. A value the game sets
//! every frame (`post.danger`) is overwritten again on the next frame.
//!
//! Also here: the messages of shader hot reload. They go to the Console, and an error to a toast in
//! the corner of the window, so a shader that does not compile is not missed.
const fixed_text = @import("../fixed_text.zig");
const gfx = @import("../gfx.zig");
const hot = @import("../material/hot.zig");
const ig = @import("ig.zig");
const profile = @import("../profile.zig");
const rg = @import("../rendergraph/rendergraph.zig");
const std = @import("std");
const c = ig.c;
const Console = @import("console.zig").Console;

const Editor = @import("Editor.zig");
const widgets = @import("widgets.zig");
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);

const Ui = @This();

marks: widgets.State = .{},
selected: usize = 0,
target: usize = 0,
target_name: [64]u8 = @splat(0),
channel: gfx.PeekChannel = .rgb,
ev: f32 = 0,
toast: [320]u8 = @splat(0),
toast_ok: bool = true,
toast_until: f64 = 0,
status: [160]u8 = @splat(0),
/// A scripted session (`--editor-shots`) floats the panel so it can be photographed.
scripted: bool = false,
/// Where the target preview was drawn last frame: x, y, w, h in window pixels. Zero w: none.
preview: [4]f32 = @splat(0),
scroll_to_selected: bool = false,
/// Where the Quality section drew its combos and their options last frame: x, y, w, h in ImGui
/// points, zero w when not drawn. Index 0 is the antialiasing list, 1 the upscaling list.
q_combo: [2][4]f32 = @splat(@splat(0)),
q_option: [2][max_options][4]f32 = @splat(@splat(@splat(0))),
q_option_on: [2][max_options]bool = @splat(@splat(false)),
q_add: [2][max_options][4]f32 = @splat(@splat(@splat(0))),
/// The Volumetric fog checkbox and its Add to graph button, zero w when not drawn.
q_volfog: [4]f32 = @splat(0),
q_volfog_add: [4]f32 = @splat(0),
/// The Screen-space reflections checkbox and its Add to graph button, zero w when not drawn.
q_ssr: [4]f32 = @splat(0),
q_ssr_add: [4]f32 = @splat(0),
/// The Screen-space indirect lighting checkbox and its Add to graph button, zero w when not drawn.
q_ssil: [4]f32 = @splat(0),
q_ssil_add: [4]f32 = @splat(0),
q_glow: [4]f32 = @splat(0),
q_glow_add: [4]f32 = @splat(0),
q_dof: [4]f32 = @splat(0),
q_dof_add: [4]f32 = @splat(0),
q_exposure: [4]f32 = @splat(0),
q_exposure_add: [4]f32 = @splat(0),
/// The SDFGI checkbox and its Add to graph button, zero w when not drawn.
q_sdfgi: [4]f32 = @splat(0),
q_sdfgi_add: [4]f32 = @splat(0),
/// The GPU particles checkbox and its Add to graph button, zero w when not drawn.
q_particles: [4]f32 = @splat(0),
q_particles_add: [4]f32 = @splat(0),
/// Where the pass list drew the switch of each pass last frame (x, y, w, h in ImGui points, zero w when
/// not drawn), and the note it showed next to the name: "used by: ..." while enabled passes need it.
pass_box: [max_pass_rows][4]f32 = @splat(@splat(0)),
pass_note: [max_pass_rows][note_len]u8 = @splat(@splat(0)),
script_hidden: bool = false,
/// Where shader reload and the saves of the panel report. It must outlive the panel.
console: *Console,

const max_pass_rows = 64;
const note_len = 160;
const max_options = 16;

fn setToast(ui: *Ui, o: struct { ok: bool = false, text: []const u8 }) void {
    const n = @min(o.text.len, ui.toast.len - 1);
    @memcpy(ui.toast[0..n], o.text[0..n]);
    ui.toast[n] = 0;
    ui.toast_ok = o.ok;
    ui.toast_until = c.igGetTime() + (if (o.ok) @as(f64, 2.5) else 8.0);
}

fn setStatus(ui: *Ui, comptime fmt: []const u8, args: anytype) void {
    fixed_text.printZ(&ui.status, fmt, args);
}

fn drainReload(ui: *Ui, watch: *hot.Watch) void {
    var ev: hot.Event = undefined;
    while (watch.nextEvent(&ev)) {
        if (ev.ok) {
            ui.console.info("shaders: {s}", .{ev.slice()});
            ui.setToast(.{ .ok = true, .text = ev.slice() });
        } else {
            ui.console.lines(.err, ev.slice());
            const first = std.mem.sliceTo(ev.slice(), '\n');
            ui.setToast(.{ .text = first });
        }
    }
}

fn drawToast(ui: *Ui) void {
    if (c.igGetTime() > ui.toast_until) return;
    const vp = c.igGetMainViewport();
    c.igSetNextWindowPosEx(ig.v2(vp.*.WorkPos.x + vp.*.WorkSize.x - 12, vp.*.WorkPos.y + 44), c.ImGuiCond_Always, ig.v2(1, 0));
    c.igSetNextWindowBgAlpha(0.92);
    const flags = c.ImGuiWindowFlags_NoDecoration | c.ImGuiWindowFlags_AlwaysAutoResize | c.ImGuiWindowFlags_NoInputs |
        c.ImGuiWindowFlags_NoFocusOnAppearing | c.ImGuiWindowFlags_NoSavedSettings | c.ImGuiWindowFlags_NoDocking | c.ImGuiWindowFlags_NoNav;
    if (c.igBegin("##shader_toast", null, flags)) {
        const col = if (ui.toast_ok) ig.v4(0.55, 0.9, 0.55, 1) else ig.v4(1, 0.45, 0.4, 1);
        ig.textColoredf(col, "{s}", .{std.mem.sliceTo(&ui.toast, 0)});
    }
    c.igEnd();
}

pub fn draw(ui: *Ui, ed: *Editor) void {
    ui.drainReload(&ed.run_assets.hot);
    ui.drawToast();
    if (ed.opts.script != .none) {
        ui.scripted = !ui.script_hidden;
        if (ui.script_hidden) return;
    }

    if (ui.scripted) {
        const vp = c.igGetMainViewport();
        c.igSetNextWindowPosEx(ig.v2(vp.*.WorkPos.x + vp.*.WorkSize.x * 0.22, vp.*.WorkPos.y + vp.*.WorkSize.y * 0.36), c.ImGuiCond_Always, ig.v2(0, 0));
        c.igSetNextWindowSize(ig.v2(vp.*.WorkSize.x * 0.76, vp.*.WorkSize.y * 0.6), c.ImGuiCond_Always);
    }
    const win_flags: c.ImGuiWindowFlags = if (ui.scripted) c.ImGuiWindowFlags_NoDocking else 0;
    if (!ed.beginPanel(.{ .panel = .render_graph, .flags = win_flags })) return;
    defer c.igEnd();
    const h = ed.gx.graphHost() orelse {
        ig.textColoredf(dim, "No render graph is loaded.", .{});
        return;
    };
    if (ui.selected >= h.parsed.graph.passes.len) ui.selected = 0;

    ui.toolbar(.{ .ed = ed, .h = h });
    c.igSeparator();
    ui.quality(h);

    const avail = c.igGetContentRegionAvail();
    const left_w = @min(@max(avail.x * 0.5, 300), @max(avail.x - 260, avail.x * 0.4));
    if (c.igBeginChild("##passes", ig.v2(left_w, 0), 0, 0)) {
        ui.passList(h);
        c.igSeparator();
        ui.settings(h);
        c.igSeparator();
        ui.targetList(ed.gx, h);
    }
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##viewer", ig.v2(0, 0), 0, 0)) ui.viewer(ed.gx, h, ed.dpi());
    c.igEndChild();
}

fn toolbar(ui: *Ui, o: struct { ed: *Editor, h: *rg.host.Host }) void {
    const h = o.h;
    if (c.igButton("Save graph")) {
        if (h.save()) {
            o.ed.doc.noteWritten();
            ui.setStatus("saved {s}", .{h.source.path.?});
            ui.console.info("render graph: saved {s}", .{h.source.path.?});
        } else |err| {
            ui.console.err("render graph: cannot save: {s}", .{@errorName(err)});
            ui.setToast(.{ .text = "cannot save the render graph (no file in this build?)" });
        }
    }
    c.igSameLine();
    const pass = h.parsed.graph.passes[ui.selected];
    const mat_name = materialOf(pass);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (mat_name.len == 0) c.igBeginDisabled(true);
    if (c.igButton("Save material")) {
        if (h.saveMaterial(mat_name)) {
            o.ed.doc.noteWritten();
            ui.setStatus("saved {s}", .{mat_name});
            ui.console.info("render graph: saved material {s}", .{mat_name});
        } else |err| {
            ui.console.err("render graph: cannot save {s}: {s}", .{ mat_name, @errorName(err) });
            ui.setToast(.{ .text = "cannot save the material" });
        }
    }
    if (mat_name.len == 0) c.igEndDisabled();
    c.igSameLine();
    if (h.dirty or h.mat_dirty) {
        ig.textColoredf(ig.v4(1, 0.82, 0.35, 1), "{s}{s}unsaved", .{ if (h.dirty) "graph " else "", if (h.mat_dirty) "material " else "" });
    } else {
        const st = std.mem.sliceTo(&ui.status, 0);
        ig.textColoredf(dim, "{s}", .{if (st.len > 0) st else "up to date"});
    }
    if (h.diag.len > 0) {
        c.igSameLine();
        ig.textColoredf(ig.v4(1, 0.45, 0.4, 1), "last reload failed, see Console", .{});
    }
}

const quality_api = rg.quality;

const AaOption = struct { label: [:0]const u8, mode: quality_api.Antialiasing };

const aa_smaa = [_]AaOption{
    .{ .label = "SMAA Low", .mode = .{ .smaa = .low } },
    .{ .label = "SMAA Medium", .mode = .{ .smaa = .medium } },
    .{ .label = "SMAA High", .mode = .{ .smaa = .high } },
    .{ .label = "SMAA Ultra", .mode = .{ .smaa = .ultra } },
};

const aa_options_2d = [_]AaOption{
    .{ .label = "None", .mode = .none },
    .{ .label = "FXAA", .mode = .fxaa },
} ++ aa_smaa;

const aa_options_3d = [_]AaOption{
    .{ .label = "None", .mode = .none },
    .{ .label = "FXAA", .mode = .fxaa },
} ++ aa_smaa ++ [_]AaOption{
    .{ .label = "MSAA 2x", .mode = .{ .msaa = 2 } },
    .{ .label = "MSAA 4x", .mode = .{ .msaa = 4 } },
    .{ .label = "MSAA 8x", .mode = .{ .msaa = 8 } },
    .{ .label = "TAA", .mode = .taa },
};

const UpOption = struct { label: [:0]const u8, mode: quality_api.Upscaler };

const default_render_scale: f32 = 0.75;

const up_options = [_]UpOption{
    .{ .label = "Off", .mode = .off },
    .{ .label = "Render scale", .mode = .{ .render_scale = default_render_scale } },
    .{ .label = "FSR2 Quality", .mode = .{ .fsr2 = .quality } },
    .{ .label = "FSR2 Balanced", .mode = .{ .fsr2 = .balanced } },
    .{ .label = "FSR2 Performance", .mode = .{ .fsr2 = .performance } },
    .{ .label = "FSR2 Ultra Performance", .mode = .{ .fsr2 = .ultra_performance } },
};

fn graphIs3d(h: *const rg.host.Host) bool {
    if (!profile.visible(.@"3d")) return false;
    for (h.parsed.graph.passes) |p| if (p.kind == .scene3d) return true;
    return false;
}

fn rectOf() [4]f32 {
    const lo = c.igGetItemRectMin();
    const hi = c.igGetItemRectMax();
    return .{ lo.x, lo.y, hi.x - lo.x, hi.y - lo.y };
}

const Row = struct { clicked: bool = false, add: bool = false };

fn optionRow(ui: *Ui, o: struct { list: usize, i: usize, label: [:0]const u8, selected: bool, reason: ?[]const u8, addable: bool }) Row {
    var r = Row{};
    const off = o.reason != null;
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (off) c.igBeginDisabled(true);
    const clicked = c.igSelectableEx(o.label.ptr, o.selected, c.ImGuiSelectableFlags_AllowOverlap, ig.v2(0, 0));
    if (o.i < max_options) {
        ui.q_option[o.list][o.i] = rectOf();
        ui.q_option_on[o.list][o.i] = !off;
    }
    if (off) c.igEndDisabled();
    if (off and c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
        var tb: [320]u8 = undefined;
        c.igSetTooltip(ig.labelf(&tb, "{s}", .{o.reason.?}).ptr);
    }
    if (!off) r.clicked = clicked;
    if (off and o.addable) {
        c.igSameLine();
        c.igPushIDInt(@intCast(o.i));
        if (c.igSmallButton("Add to graph")) r.add = true;
        if (o.i < max_options) ui.q_add[o.list][o.i] = rectOf();
        c.igPopID();
    }
    return r;
}

fn addToGraph(ui: *Ui, h: *rg.host.Host, f: quality_api.Feature) void {
    quality_api.addToGraph(h, f) catch |err| {
        const msg = if (err == error.Refused) h.diag.message() else "out of memory";
        ui.console.lines(.err, msg);
        ui.setToast(.{ .text = std.mem.sliceTo(msg, '\n') });
        return;
    };
    ui.setStatus("added {s} to the graph", .{@tagName(f)});
}

fn qualityError(ui: *Ui, h: *rg.host.Host) void {
    const msg = h.diag.message();
    ui.console.lines(.err, msg);
    ui.setToast(.{ .text = std.mem.sliceTo(msg, '\n') });
}

fn aaLabel(mode: quality_api.Antialiasing, buf: []u8) [:0]const u8 {
    return switch (mode) {
        .none => "None",
        .fxaa => "FXAA",
        .smaa => |p| ig.labelf(buf, "SMAA {s}", .{switch (p) {
            .low => "Low",
            .medium => "Medium",
            .high => "High",
            .ultra => "Ultra",
        }}),
        .msaa => |n| ig.labelf(buf, "MSAA {d}x", .{n}),
        .taa => "TAA",
    };
}

fn upLabel(mode: quality_api.Upscaler) [:0]const u8 {
    return switch (mode) {
        .off => "Off",
        .render_scale => "Render scale",
        .fsr2 => |q| switch (q) {
            .quality => "FSR2 Quality",
            .balanced => "FSR2 Balanced",
            .performance => "FSR2 Performance",
            .ultra_performance => "FSR2 Ultra Performance",
            .custom => "FSR2 (graph scale)",
        },
    };
}

/// The Quality section: antialiasing, upscaling, and the render scale and sharpness that go with them.
pub fn quality(ui: *Ui, h: *rg.host.Host) void {
    ui.q_combo = @splat(@splat(0));
    ui.q_option = @splat(@splat(@splat(0)));
    ui.q_option_on = @splat(@splat(false));
    ui.q_add = @splat(@splat(@splat(0)));
    ui.q_volfog = @splat(0);
    ui.q_volfog_add = @splat(0);
    ui.q_ssr = @splat(0);
    ui.q_ssr_add = @splat(0);
    ui.q_ssil = @splat(0);
    ui.q_ssil_add = @splat(0);
    ui.q_glow = @splat(0);
    ui.q_glow_add = @splat(0);
    ui.q_dof = @splat(0);
    ui.q_dof_add = @splat(0);
    ui.q_exposure = @splat(0);
    ui.q_exposure_add = @splat(0);
    ui.q_sdfgi = @splat(0);
    ui.q_sdfgi_add = @splat(0);
    ui.q_particles = @splat(0);
    ui.q_particles_add = @splat(0);
    c.igSeparatorText("Quality");
    const is3d = graphIs3d(h);
    const aa_options: []const AaOption = if (is3d) &aa_options_3d else &aa_options_2d;

    const cur_aa = quality_api.antialiasing(h);
    var lb: [48]u8 = undefined;
    c.igSetNextItemWidth(220);
    if (c.igBeginCombo("Antialiasing", aaLabel(cur_aa, &lb).ptr, c.ImGuiComboFlags_HeightLarge)) {
        ui.q_combo[0] = rectOf();
        for (aa_options, 0..) |o, i| {
            const reason = quality_api.antialiasingAvailability(h, o.mode);
            const need = quality_api.antialiasingNeeds(h, o.mode);
            const addable = need != null and quality_api.canAdd(h, need.?) == null;
            const row = ui.optionRow(.{ .list = 0, .i = i, .label = o.label, .selected = std.meta.eql(o.mode, cur_aa), .reason = reason, .addable = addable });
            if (row.add) ui.addToGraph(h, need.?);
            if (row.clicked) quality_api.setAntialiasing(h, o.mode) catch ui.qualityError(h);
        }
        c.igEndCombo();
    } else ui.q_combo[0] = rectOf();

    if (is3d) {
        const cur_up = quality_api.upscaler(h);
        c.igSetNextItemWidth(220);
        const open = c.igBeginCombo("Upscaling", upLabel(cur_up).ptr, c.ImGuiComboFlags_HeightLarge);
        ui.q_combo[1] = rectOf();
        if (open) {
            for (up_options, 0..) |o, i| {
                var mode = o.mode;
                if (mode == .render_scale and cur_up == .render_scale) mode = cur_up;
                const reason = quality_api.upscalerAvailability(h, mode);
                const need = quality_api.upscalerNeeds(h, mode);
                const addable = need != null and quality_api.canAdd(h, need.?) == null;
                const same = std.meta.activeTag(mode) == std.meta.activeTag(cur_up) and
                    (mode != .fsr2 or mode.fsr2 == cur_up.fsr2);
                const row = ui.optionRow(.{ .list = 1, .i = i, .label = o.label, .selected = same, .reason = reason, .addable = addable });
                if (row.add) ui.addToGraph(h, need.?);
                if (row.clicked) quality_api.setUpscaler(h, mode) catch ui.qualityError(h);
            }
            c.igEndCombo();
        }
        c.igSameLine();
        if (h.plan.render_scale != 1) {
            ig.textColoredf(dim, "({d:.2}x)", .{h.plan.render_scale});
        } else ig.textColoredf(dim, "(native)", .{});

        switch (cur_up) {
            .render_scale => |v| {
                var x = v;
                c.igSetNextItemWidth(220);
                if (c.igSliderFloat("Render scale", &x, plan_min_scale, 2.0)) {
                    const qv = @round(x * 20) / 20;
                    if (qv != v) quality_api.setUpscaler(h, .{ .render_scale = qv }) catch ui.qualityError(h);
                }
            },
            .fsr2 => ig.textColoredf(dim, "Render scale   set by FSR2 ({d:.2}x)", .{h.plan.render_scale}),
            .off => {},
        }
        if (cur_up != .off) if (quality_api.sharpness(h)) |sv| {
            var x = sv;
            c.igSetNextItemWidth(220);
            if (c.igSliderFloat("Sharpness", &x, 0, 1)) _ = quality_api.setSharpness(h, x);
        };
    }
    if (is3d) ui.volumetricFogRow(h);
    if (is3d) ui.ssrRow(h);
    if (is3d) ui.ssilRow(h);
    if (is3d) ui.sdfgiRow(h);
    if (is3d) ui.dofRow(h);
    if (is3d) ui.exposureRow(h);
    if (is3d) ui.glowRow(h);
    if (is3d) ui.particlesRow(h);
    for (h.plan.warnings) |w| ig.textColoredf(ig.v4(1, 0.82, 0.35, 1), "{s}", .{w});
    c.igSeparator();
}

fn volumetricFogRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .volumetric_fog);
    var on = quality_api.stageEnabled(h, .volumetric_fog);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("Volumetric fog", &on);
    ui.q_volfog = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .volumetric_fog) and quality_api.canAdd(h, .volumetric_fog) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph")) ui.addToGraph(h, .volumetric_fog);
            ui.q_volfog_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .volumetric_fog, .on = on }) catch ui.qualityError(h);
}

fn ssrRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .ssr);
    var on = quality_api.stageEnabled(h, .ssr);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("Screen-space reflections", &on);
    ui.q_ssr = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .ssr) and quality_api.canAdd(h, .ssr) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##ssr")) ui.addToGraph(h, .ssr);
            ui.q_ssr_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .ssr, .on = on }) catch ui.qualityError(h);
}

fn ssilRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .ssil);
    var on = quality_api.stageEnabled(h, .ssil);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("Screen-space indirect lighting", &on);
    ui.q_ssil = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .ssil) and quality_api.canAdd(h, .ssil) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##ssil")) ui.addToGraph(h, .ssil);
            ui.q_ssil_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .ssil, .on = on }) catch ui.qualityError(h);
}

fn exposureRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .exposure);
    var on = quality_api.stageEnabled(h, .exposure);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("Auto exposure", &on);
    ui.q_exposure = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .exposure) and quality_api.canAdd(h, .exposure) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##exposure")) ui.addToGraph(h, .exposure);
            ui.q_exposure_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .exposure, .on = on }) catch ui.qualityError(h);
}

fn dofRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .dof);
    var on = quality_api.stageEnabled(h, .dof);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("Depth of field", &on);
    ui.q_dof = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .dof) and quality_api.canAdd(h, .dof) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##dof")) ui.addToGraph(h, .dof);
            ui.q_dof_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .dof, .on = on }) catch ui.qualityError(h);
}

fn glowRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .glow);
    var on = quality_api.stageEnabled(h, .glow);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("Glow", &on);
    ui.q_glow = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .glow) and quality_api.canAdd(h, .glow) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##glow")) ui.addToGraph(h, .glow);
            ui.q_glow_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .glow, .on = on }) catch ui.qualityError(h);
}

fn sdfgiRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .sdfgi);
    var on = quality_api.stageEnabled(h, .sdfgi);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("SDFGI", &on);
    ui.q_sdfgi = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .sdfgi) and quality_api.canAdd(h, .sdfgi) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##sdfgi")) ui.addToGraph(h, .sdfgi);
            ui.q_sdfgi_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .sdfgi, .on = on }) catch ui.qualityError(h);
}

fn particlesRow(ui: *Ui, h: *rg.host.Host) void {
    const reason = quality_api.stageAvailability(h, .particles);
    var on = quality_api.stageEnabled(h, .particles);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (reason != null) c.igBeginDisabled(true);
    const clicked = c.igCheckbox("GPU particles", &on);
    ui.q_particles = rectOf();
    if (reason != null) c.igEndDisabled();
    if (reason) |why| {
        if (c.igIsItemHovered(c.ImGuiHoveredFlags_AllowWhenDisabled)) {
            var tb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&tb, "{s}", .{why}).ptr);
        }
        if (!quality_api.has(h, .particles) and quality_api.canAdd(h, .particles) == null) {
            c.igSameLine();
            if (c.igSmallButton("Add to graph##particles")) ui.addToGraph(h, .particles);
            ui.q_particles_add = rectOf();
        }
    } else if (clicked) quality_api.setStage(h, .{ .s = .particles, .on = on }) catch ui.qualityError(h);
}

const plan_min_scale = rg.plan.min_render_scale;

fn materialOf(p: rg.schema.Pass) []const u8 {
    return switch (p.kind) {
        .fullscreen => |fp| fp.material,
        .present => |pp| pp.material,
        .scene3d => |sp| sp.material,
        else => "",
    };
}

pub fn effectOf(p: rg.schema.Pass) []const u8 {
    return switch (p.kind) {
        .fullscreen => |fp| rg.schema.effectRef(fp.effect, fp.material),
        .present => |pp| rg.schema.effectRef(pp.effect, pp.material),
        else => "",
    };
}

fn kindName(p: rg.schema.Pass) []const u8 {
    return switch (p.kind) {
        .scene3d => "scene3d",
        .canvas => "canvas",
        .lights => "lights",
        .fullscreen => "fullscreen",
        .present => "present",
    };
}

pub fn passList(ui: *Ui, h: *rg.host.Host) void {
    const flags = c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_ScrollY | c.ImGuiTableFlags_BordersInnerV;
    const rows: f32 = @floatFromInt(@min(h.parsed.graph.passes.len, 9) + 1);
    if (!c.igBeginTableEx("passes", 4, flags, ig.v2(0, rows * c.igGetTextLineHeightWithSpacing() + 6), 0)) return;
    defer c.igEndTable();
    c.igTableSetupColumnEx("on", c.ImGuiTableColumnFlags_WidthFixed, 28, 0);
    c.igTableSetupColumnEx("pass", c.ImGuiTableColumnFlags_WidthStretch, 2, 0);
    c.igTableSetupColumnEx("kind", c.ImGuiTableColumnFlags_WidthStretch, 1, 0);
    c.igTableSetupColumnEx("draws with", c.ImGuiTableColumnFlags_WidthStretch, 3, 0);
    c.igTableSetupScrollFreeze(0, 1);
    c.igTableHeadersRow();
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (!profile.visible(rg.schema.dims(p.kind))) continue;
        c.igTableNextRow();
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        _ = c.igTableSetColumnIndex(0);
        var on = h.isEnabled(i);
        const locked = p.kind == .present and !h.canBypass(p);
        // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
        if (locked) c.igBeginDisabled(true);
        if (c.igCheckbox("##on", &on)) _ = setPassEnabled(.{ .h = h, .pass = i, .on = on });
        if (i < max_pass_rows) ui.pass_box[i] = rectOf();
        if (locked) c.igEndDisabled();
        _ = c.igTableSetColumnIndex(1);
        var lb: [96]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{p.name}).ptr, ui.selected == i, c.ImGuiSelectableFlags_SpanAllColumns, ig.v2(0, 0))) ui.selected = i;
        if (ui.scroll_to_selected and ui.selected == i) {
            c.igSetScrollHereY(0.5);
            ui.scroll_to_selected = false;
        }
        const note = usedBy(h, i, if (i < max_pass_rows) &ui.pass_note[i] else null);
        if (note.len > 0) {
            c.igSameLine();
            ig.textColoredf(dim, "{s}", .{note});
        }
        if (c.igIsItemHovered(0) and p.note.len > 0) {
            var nb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&nb, "{s}", .{p.note}).ptr);
        }
        _ = c.igTableSetColumnIndex(2);
        ig.textf("{s}", .{kindName(p)});
        _ = c.igTableSetColumnIndex(3);
        const m = materialOf(p);
        if (m.len > 0) {
            ig.textColoredf(ig.v4(0.5, 0.8, 1.0, 1.0), "{s}", .{m});
        } else ig.textf("{s}", .{effectOf(p)});
    }
}

pub fn settings(ui: *Ui, h: *rg.host.Host) void {
    const p = h.parsed.graph.passes[ui.selected];
    const eff_name = effectOf(p);
    if (eff_name.len == 0) {
        const mat_name = materialOf(p);
        const mat = if (mat_name.len > 0) h.findMaterial(mat_name) else null;
        if (mat) |mt| {
            ig.textf("{s}   material {s}   shader {s}", .{ p.name, mat_name, mt.file.shader });
            c.igSeparator();
            materialParams(.{ .h = h, .name = mat_name, .marks = &ui.marks });
            return;
        }
        ig.textColoredf(dim, "{s}: {s} pass, nothing to set. Its target, layer and space are in render.zon.", .{ p.name, kindName(p) });
        return;
    }
    const ei = h.reg.find(eff_name) orelse return;
    const ed = h.reg.get(ei);
    const mat_name = materialOf(p);
    const mat = if (mat_name.len > 0) h.findMaterial(mat_name) else null;
    if (mat) |m| {
        ig.textf("{s}   material {s}   shader {s}", .{ p.name, mat_name, m.file.shader });
    } else ig.textf("{s}   effect {s}", .{ p.name, ed.name });
    c.igSeparator();
    var shown: usize = 0;
    var nm: [160]u8 = undefined;
    for (ed.blocks) |b| for (b.fields) |f| {
        if (f.kind != .user) continue;
        shown += 1;
        const full = std.mem.print(&nm, "{s}.{s}", .{ p.name, f.name }) catch continue;
        const buf = h.gpa.alloc(f32, f.floats()) catch continue;
        defer h.gpa.free(buf);
        const index = h.plan.uniformIndex(full) orelse continue;
        const v = h.plan.getUniform(h.reg.slice(), index, buf) catch continue;
        var hint = rg.material.Hint{};
        if (f.range[1] > f.range[0]) hint = .{ .has_range = true, .min = f.range[0], .max = f.range[1] };
        if (mat) |m| for (m.params) |pi| if (std.mem.eql(u8, pi.name, f.name)) {
            hint = pi.hint;
        };
        const changed = if (f.choices.len > 0 and v.len == 1) editChoice(f.name, &v[0], f.choices) else editFloats(f.name, v, hint, f.count);
        if (changed) {
            if (mat != null) {
                _ = h.setMaterialParam(.{ .material = mat_name, .field = f.name, .vals = v });
            } else _ = h.setConstant(ui.selected, f.name, v);
        }
    };
    if (shown == 0) ig.textColoredf(dim, "This effect has no settings.", .{});
}

/// The parameters of the material `name` of `h`, each with its widget. An edit changes the material for good, as
/// `Host.setMaterialParam` does: every mesh and pass that draws with it shows it, and Save material writes it.
pub fn materialParams(o: struct { h: *rg.host.Host, name: []const u8, marks: *widgets.State }) void {
    const mat = o.h.findMaterial(o.name) orelse return;
    if (mat.params.len == 0) ig.textColoredf(dim, "This material has no parameters.", .{});
    for (mat.params) |pi| {
        const v = for (mat.values) |val| {
            if (std.mem.eql(u8, val.name, pi.name)) break val.value;
        } else continue;
        const buf = o.h.gpa.dupe(f32, v) catch continue;
        defer o.h.gpa.free(buf);
        const changed = editFloats(pi.name, buf, pi.hint, @min(pi.floats, 4));
        o.marks.mark("param:{s}", .{pi.name});
        if (changed) _ = o.h.setMaterialParam(.{ .material = o.name, .field = pi.name, .vals = buf });
    }
}

fn editChoice(name: []const u8, v: *f32, choices: []const []const u8) bool {
    var lb: [96]u8 = undefined;
    const label = ig.labelf(&lb, "{s}", .{name});
    const top: f32 = @floatFromInt(choices.len - 1);
    const cur: usize = @intFromFloat(std.math.clamp(@round(v.*), 0, top));
    var cb: [64]u8 = undefined;
    var changed = false;
    c.igSetNextItemWidth(-130);
    if (c.igBeginCombo(label.ptr, ig.labelf(&cb, "{s}", .{choices[cur]}).ptr, 0)) {
        for (choices, 0..) |ch, i| {
            var ob: [64]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&ob, "{s}", .{ch}).ptr, i == cur, 0, ig.v2(0, 0))) {
                v.* = @floatFromInt(i);
                changed = true;
            }
        }
        c.igEndCombo();
    }
    return changed;
}

fn editFloats(name: []const u8, v: []f32, hint: rg.material.Hint, per: usize) bool {
    if (v.len > 4) {
        const row = @min(per, 4);
        var changed = false;
        var i: usize = 0;
        while (i < v.len) : (i += row) {
            var rb: [96]u8 = undefined;
            const row_name = std.mem.print(&rb, "{s}[{d}]", .{ name, i / row }) catch name;
            if (editFloats(row_name, v[i .. i + row], hint, row)) changed = true;
        }
        return changed;
    }
    var lb: [96]u8 = undefined;
    const label = ig.labelf(&lb, "{s}", .{name});
    c.igSetNextItemWidth(-130);
    if (hint.color and v.len == 3) return c.igColorEdit3(label.ptr, v.ptr, 0);
    if (hint.color and v.len == 4) return c.igColorEdit4(label.ptr, v.ptr, 0);
    if (hint.has_range and v.len == 1) return c.igSliderFloat(label.ptr, v.ptr, hint.min, hint.max);
    const speed: f32 = if (hint.has_range) (hint.max - hint.min) / 400 else 0.005;
    const lo: f32 = if (hint.has_range) hint.min else 0;
    const hi: f32 = if (hint.has_range) hint.max else 0;
    return switch (v.len) {
        1 => c.igDragFloatEx(label.ptr, v.ptr, speed, lo, hi, "%.4f", 0),
        2 => c.igDragFloat2Ex(label.ptr, v.ptr, speed, lo, hi, "%.4f", 0),
        3 => c.igDragFloat3Ex(label.ptr, v.ptr, speed, lo, hi, "%.4f", 0),
        else => c.igDragFloat4Ex(label.ptr, v.ptr, speed, lo, hi, "%.4f", 0),
    };
}

const sample_choices = [_]u8{ 1, 2, 4, 8 };

pub fn targetList(ui: *Ui, gx: *gfx.Gfx, h: *rg.host.Host) void {
    ui.marks.begin();
    if (!c.igCollapsingHeader("Targets", c.ImGuiTreeNodeFlags_DefaultOpen)) return;
    const flags = c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_BordersInnerV;
    if (!c.igBeginTableEx("targets", 4, flags, ig.v2(0, 0), 0)) return;
    defer c.igEndTable();
    c.igTableSetupColumnEx("target", c.ImGuiTableColumnFlags_WidthStretch, 2, 0);
    c.igTableSetupColumnEx("format", c.ImGuiTableColumnFlags_WidthStretch, 1, 0);
    c.igTableSetupColumnEx("samples", c.ImGuiTableColumnFlags_WidthStretch, 2, 0);
    c.igTableSetupColumnEx("clear", c.ImGuiTableColumnFlags_WidthStretch, 2, 0);
    c.igTableHeadersRow();
    for (h.parsed.graph.targets, 0..) |t, i| {
        c.igTableNextRow();
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        _ = c.igTableSetColumnIndex(0);
        ig.textf("{s}", .{t.name});
        if (c.igIsItemHovered(0) and t.note.len > 0) {
            var nb: [320]u8 = undefined;
            c.igSetTooltip(ig.labelf(&nb, "{s}", .{t.note}).ptr);
        }
        _ = c.igTableSetColumnIndex(1);
        ig.textf("{s}", .{@tagName(t.format)});
        _ = c.igTableSetColumnIndex(2);
        var lb: [32]u8 = undefined;
        c.igSetNextItemWidth(70);
        if (c.igBeginCombo("##samples", ig.labelf(&lb, "{d}x", .{t.samples}).ptr, 0)) {
            for (sample_choices) |n| {
                var ob: [32]u8 = undefined;
                if (c.igSelectableEx(ig.labelf(&ob, "{d}x", .{n}).ptr, n == t.samples, 0, ig.v2(0, 0))) _ = ui.setTargetSamples(h, i, n);
            }
            c.igEndCombo();
        }
        const real = gx.effectiveSamples(t.samples, t.format);
        if (real != t.samples) {
            c.igSameLine();
            ig.textColoredf(dim, "{d}x here", .{real});
        }
        _ = c.igTableSetColumnIndex(3);
        var has = t.clear != null;
        if (c.igCheckbox("##has_clear", &has)) _ = ui.setTargetClear(.{ .h = h, .target = i, .clear = if (has) .{ 0, 0, 0, 1 } else null });
        ui.marks.mark("clear_on:{s}", .{t.name});
        if (c.igIsItemHovered(0)) c.igSetTooltip("Clear the target to a colour when the first pass of a frame writes it");
        if (t.clear) |col| {
            var edit = col;
            c.igSameLine();
            if (c.igColorEdit4("##clear", &edit, c.ImGuiColorEditFlags_NoInputs | c.ImGuiColorEditFlags_Float | c.ImGuiColorEditFlags_AlphaBar | c.ImGuiColorEditFlags_HDR)) {
                _ = ui.setTargetClear(.{ .h = h, .target = i, .clear = edit });
            }
            ui.marks.mark("clear_color:{s}", .{t.name});
        }
    }
}

const channel_names = [_][:0]const u8{ "RGB", "R", "G", "B", "A" };

fn isFloatFormat(f: rg.schema.Format) bool {
    return switch (f) {
        .rgba16f, .rgba32f, .r16f, .rg16f => true,
        .rgba8, .r8, .rg8, .depth => false,
    };
}

const output_entry = gfx.output_target;

fn viewer(ui: *Ui, gx: *gfx.Gfx, h: *rg.host.Host, k: f32) void {
    ui.preview = @splat(0);
    const targets = h.plan.targets;
    if (targets.len == 0) return;
    var idx: usize = 0;
    var found = false;
    const cur = std.mem.sliceTo(&ui.target_name, 0);
    for (targets, 0..) |t, i| if (std.mem.eql(u8, t.name, cur)) {
        idx = i;
        found = true;
    };
    if (std.mem.eql(u8, cur, output_entry)) {
        idx = targets.len;
        found = true;
    }
    if (!found) {
        idx = @min(ui.target, targets.len - 1);
    }
    const is_output = idx == targets.len;
    var cb: [96]u8 = undefined;
    c.igSetNextItemWidth(170);
    const target_label = if (is_output) output_entry else targets[idx].name;
    if (c.igBeginCombo("target", ig.labelf(&cb, "{s}", .{target_label}).ptr, 0)) {
        for (targets, 0..) |t, i| {
            if (t.slot == null) continue;
            var lb: [96]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{t.name}).ptr, i == idx, 0, ig.v2(0, 0))) idx = i;
        }
        if (c.igSelectableEx(output_entry, idx == targets.len, 0, ig.v2(0, 0))) idx = targets.len;
        c.igEndCombo();
    }
    ui.target = idx;
    const name = if (idx == targets.len) output_entry else targets[idx].name;
    const n = @min(name.len, ui.target_name.len - 1);
    @memcpy(ui.target_name[0..n], name[0..n]);
    ui.target_name[n] = 0;
    const t: rg.plan.TargetInfo = if (idx == targets.len) .{ .name = output_entry, .format = .rgba8, .slot = 0, .last_write = 0 } else targets[idx];

    c.igSameLine();
    c.igSetNextItemWidth(90);
    var ch_i: c_int = @backingInt(ui.channel);
    if (c.igBeginCombo("channel", channel_names[@intCast(ch_i)].ptr, 0)) {
        for (channel_names, 0..) |nme, i| {
            if (c.igSelectableEx(nme.ptr, @as(c_int, @intCast(i)) == ch_i, 0, ig.v2(0, 0))) ch_i = @intCast(i);
        }
        c.igEndCombo();
    }
    ui.channel = @fromBackingInt(@intCast(@as(u8, @intCast(ch_i))));

    const float = isFloatFormat(t.format);
    // zlinter-disable-next-line no_literal_args - Dear ImGui C function with a positional bool
    if (!float) c.igBeginDisabled(true);
    c.igSetNextItemWidth(220);
    _ = c.igSliderFloatEx("exposure (EV)", &ui.ev, -6, 6, "%+.1f", 0);
    if (!float) c.igEndDisabled();
    if (!float) ui.ev = 0;

    if (t.slot == null) {
        ig.textColoredf(dim, "No pass uses this target.", .{});
        return;
    }
    if (t.format == .depth) {
        ig.textColoredf(dim, "A depth target cannot be shown.", .{});
        return;
    }
    gx.peekTarget(t.name, ui.channel, ui.ev);
    if (gx.peekImage()) |img| {
        if (idx == targets.len) {
            ig.textColoredf(dim, "{s}   {d} x {d}   what the view shows", .{ t.name, img.w, img.h });
        } else ig.textColoredf(dim, "{s}   {d} x {d}   {s}   after '{s}'", .{ t.name, img.w, img.h, @tagName(t.format), lastWriter(h, t) });
        const avail = c.igGetContentRegionAvail();
        const aspect = @as(f32, @floatFromInt(img.w)) / @as(f32, @floatFromInt(img.h));
        var w = avail.x;
        var hh = w / aspect;
        if (hh > avail.y and avail.y > 40) {
            hh = avail.y;
            w = hh * aspect;
        }
        const flip = gx.viewFlipped();
        c.igImageEx(ig.imageRef(img.view), ig.v2(w, hh), ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
        const lo = c.igGetItemRectMin();
        const hi = c.igGetItemRectMax();
        ui.preview = .{ lo.x * k, lo.y * k, (hi.x - lo.x) * k, (hi.y - lo.y) * k };
    } else {
        ig.textColoredf(dim, "Waiting for a frame...", .{});
    }
}

fn lastWriter(h: *rg.host.Host, t: rg.plan.TargetInfo) []const u8 {
    if (t.last_write >= h.plan.steps.len) return "?";
    return h.plan.passes[h.plan.steps[t.last_write].pass].name;
}

// ---------------------------------------------------------------------------- scripted session

/// "used by: a, b" when the pass is switched off but runs because enabled passes read what it writes; else empty.
/// The text is written to `store` when there is one, and also returned from it.
pub fn usedBy(h: *const rg.host.Host, pass: usize, store: ?*[note_len]u8) []const u8 {
    var local: [note_len]u8 = undefined;
    const buf = store orelse &local;
    @memset(buf, 0);
    if (h.parsed.graph.passes[pass].enabled) return "";
    var names: [8][]const u8 = undefined;
    const n = h.readers(pass, &names);
    if (n == 0) return "";
    var w = std.Io.Writer.fixed(buf[0 .. note_len - 1]);
    fixed_text.writeAll(&w, "used by: ");
    for (names[0..@min(n, names.len)], 0..) |nm, k| {
        if (k > 0) fixed_text.writeAll(&w, ", ");
        fixed_text.writeAll(&w, nm);
    }
    return buf[0..w.end];
}

/// A pass with multisampled targets replans the frame.
pub fn setPassEnabled(o: struct { h: *rg.host.Host, pass: usize, on: bool }) bool {
    return o.h.setEnabled(.{ .pass = o.pass, .on = o.on });
}

pub fn setRenderScale(ui: *Ui, h: *rg.host.Host, scale: f32) bool {
    if (h.setRenderScale(scale)) return true;
    ui.console.err("render graph: render scale {d} is not accepted: {s}", .{ scale, h.diag.message() });
    return false;
}

/// What the samples selector does: sets the samples of target `index` (and of the targets drawn
/// together with it). A graph that refuses the count keeps the old one and the reason goes to the
/// Console and a toast.
pub fn setTargetSamples(ui: *Ui, h: *rg.host.Host, index: usize, samples: u8) bool {
    if (h.setSamples(index, samples)) return true;
    const msg = h.diag.message();
    ui.console.lines(.err, msg);
    ui.setToast(.{ .text = std.mem.sliceTo(msg, '\n') });
    return false;
}

/// Sets the clear colour of target `target` (null: no clear). Returns false when the graph refuses it; the old colour stays and the reason goes to the Console and a toast.
pub fn setTargetClear(ui: *Ui, o: struct { h: *rg.host.Host, target: usize, clear: ?[4]f32 }) bool {
    if (o.h.setClear(.{ .target = o.target, .clear = o.clear })) return true;
    const msg = o.h.diag.message();
    ui.console.lines(.err, msg);
    ui.setToast(.{ .text = std.mem.sliceTo(msg, '\n') });
    return false;
}

pub fn selectTarget(ui: *Ui, name: []const u8) void {
    const n = @min(name.len, ui.target_name.len - 1);
    @memcpy(ui.target_name[0..n], name[0..n]);
    ui.target_name[n] = 0;
}

pub fn selectPass(ui: *Ui, h: *rg.host.Host, name: []const u8) void {
    for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) {
        ui.selected = i;
        ui.scroll_to_selected = true;
    };
}
