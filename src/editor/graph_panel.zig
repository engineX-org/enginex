//! The Render Graph panel: the passes of the running render graph in order with a switch each, the
//! settings of a pass (the fields of its effect, or the parameters of its material) editable live,
//! and a viewer for any render target of the frame. Save writes `render.zon` canonically, and the
//! selected pass's material back to its `.material` file.
//!
//! The Targets list sets the samples of each target (1, 2, 4 or 8: multisampling); the pass list
//! switches passes, FXAA and temporal antialiasing included, and the settings below it edit their
//! quality and that of every other effect. A graph with `scaled` targets has a Render scale slider
//! above the passes, and the notes of the plan (an antialiasing mix that costs more than it helps).
//!
//! Edits change the graph in memory (`rendergraph.host.Host`); the graph file reload of the engine
//! keeps working, so saving the file and editing it by hand are both fine. A value the game sets
//! every frame (`post.danger`) is overwritten again on the next frame.
//!
//! Also here: the messages of shader hot reload. They go to the Console, and an error to a toast in
//! the corner of the window, so a shader that does not compile is not missed.
const std = @import("std");
const gfx = @import("../gfx.zig");
const rg = @import("../rendergraph/rendergraph.zig");
const profile = @import("../profile.zig");
const ig = @import("ig.zig");
const c = ig.c;
const state = @import("state.zig");
const console = @import("console.zig");

const Editor = state.Editor;
const dim = ig.v4(0.6, 0.6, 0.65, 1.0);

const Ui = struct {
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
    /// A script selected a pass: scroll the list to its row.
    scroll_to_selected: bool = false,
};
pub var ui: Ui = .{};
/// A scripted session has ended the floating panel (`Session.hideGraphPanel`).
pub var script_hidden = false;

fn setToast(ok: bool, text: []const u8) void {
    const n = @min(text.len, ui.toast.len - 1);
    @memcpy(ui.toast[0..n], text[0..n]);
    ui.toast[n] = 0;
    ui.toast_ok = ok;
    ui.toast_until = c.igGetTime() + (if (ok) @as(f64, 2.5) else 8.0);
}

fn setStatus(comptime fmt: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintSentinel(&ui.status, fmt, args, 0) catch {};
}

/// Moves the messages of shader reload to the Console and the toast.
fn drainReload() void {
    var ev: gfx.reload_events.Event = undefined;
    while (gfx.reload_events.nextEvent(&ev)) {
        if (ev.ok) {
            console.info("shaders: {s}", .{ev.slice()});
            setToast(true, ev.slice());
        } else {
            console.lines(.err, ev.slice());
            // First line of the message: it starts with file:line.
            const first = std.mem.sliceTo(ev.slice(), '\n');
            setToast(false, first);
        }
    }
}

fn drawToast() void {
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

pub fn draw(ed: *Editor) void {
    drainReload();
    drawToast();
    // A scripted session floats the panel until the script hides it, so the later shots show the other panels.
    if (ed.opts.script != null) {
        ui.scripted = !script_hidden;
        if (script_hidden) return;
    }

    if (ui.scripted) {
        const vp = c.igGetMainViewport();
        c.igSetNextWindowPosEx(ig.v2(vp.*.WorkPos.x + vp.*.WorkSize.x * 0.22, vp.*.WorkPos.y + vp.*.WorkSize.y * 0.36), c.ImGuiCond_Always, ig.v2(0, 0));
        c.igSetNextWindowSize(ig.v2(vp.*.WorkSize.x * 0.76, vp.*.WorkSize.y * 0.6), c.ImGuiCond_Always);
    }
    const win_flags: c.ImGuiWindowFlags = if (ui.scripted) c.ImGuiWindowFlags_NoDocking else 0;
    if (!c.igBegin("Render Graph", null, win_flags)) {
        c.igEnd();
        return;
    }
    defer c.igEnd();
    const h = gfx.graphHost() orelse {
        ig.textColoredf(dim, "No render graph is loaded.", .{});
        return;
    };
    if (ui.selected >= h.parsed.graph.passes.len) ui.selected = 0;

    toolbar(h);
    c.igSeparator();
    renderScale(h);

    const avail = c.igGetContentRegionAvail();
    // The settings get half of the panel, at least 300 points, but the viewer keeps 260 in a small window.
    const left_w = @min(@max(avail.x * 0.5, 300), @max(avail.x - 260, avail.x * 0.4));
    if (c.igBeginChild("##passes", ig.v2(left_w, 0), 0, 0)) {
        passList(h);
        c.igSeparator();
        settings(h);
        c.igSeparator();
        targetList(h);
    }
    c.igEndChild();
    c.igSameLine();
    if (c.igBeginChild("##viewer", ig.v2(0, 0), 0, 0)) viewer(h);
    c.igEndChild();
}

fn toolbar(h: *rg.host.Host) void {
    if (c.igButton("Save graph")) {
        if (h.save()) {
            setStatus("saved {s}", .{h.source.path.?});
            console.info("render graph: saved {s}", .{h.source.path.?});
        } else |err| {
            console.err("render graph: cannot save: {s}", .{@errorName(err)});
            setToast(false, "cannot save the render graph (no file in this build?)");
        }
    }
    c.igSameLine();
    const pass = h.parsed.graph.passes[ui.selected];
    const mat_name = materialOf(pass);
    if (mat_name.len == 0) c.igBeginDisabled(true);
    if (c.igButton("Save material")) {
        if (h.saveMaterial(mat_name)) {
            setStatus("saved {s}", .{mat_name});
            console.info("render graph: saved material {s}", .{mat_name});
        } else |err| {
            console.err("render graph: cannot save {s}: {s}", .{ mat_name, @errorName(err) });
            setToast(false, "cannot save the material");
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

/// The graph's render scale, when some target follows it: 1 is the window's size, above it the scene is
/// supersampled, below it drawn smaller. Changed in steps of 0.05, because every change makes the scene
/// targets again.
fn renderScale(h: *rg.host.Host) void {
    var any = false;
    for (h.parsed.graph.targets) |t| if (t.scaled) {
        any = true;
    };
    for (h.plan.warnings) |w| ig.textColoredf(ig.v4(1, 0.82, 0.35, 1), "{s}", .{w});
    if (!any) return;
    var v = h.parsed.graph.render_scale;
    c.igSetNextItemWidth(220);
    if (c.igSliderFloat("Render scale", &v, rg.plan.min_render_scale, 2.0)) {
        const q = @round(v * 20) / 20;
        if (q != h.parsed.graph.render_scale) _ = setRenderScale(h, q);
    }
    c.igSameLine();
    if (c.igButton("1.0")) _ = setRenderScale(h, 1);
    c.igSameLine();
    ig.textColoredf(dim, "scene targets {d:.2}x the window", .{h.plan.render_scale});
    if (h.plan.render_scale != h.parsed.graph.render_scale) ig.textColoredf(dim, "the quality of the FSR2 pass sets this; 0 gives the slider back", .{});
    c.igSeparator();
}

fn materialOf(p: rg.schema.Pass) []const u8 {
    return switch (p.kind) {
        .fullscreen => |fp| fp.material,
        .present => |pp| pp.material,
        else => "",
    };
}

fn effectOf(p: rg.schema.Pass) []const u8 {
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

fn passList(h: *rg.host.Host) void {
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
        if (locked) c.igBeginDisabled(true);
        if (c.igCheckbox("##on", &on)) _ = setPassEnabled(h, i, on);
        if (locked) c.igEndDisabled();
        _ = c.igTableSetColumnIndex(1);
        var lb: [96]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{p.name}).ptr, ui.selected == i, c.ImGuiSelectableFlags_SpanAllColumns, ig.v2(0, 0))) ui.selected = i;
        if (ui.scroll_to_selected and ui.selected == i) {
            c.igSetScrollHereY(0.5);
            ui.scroll_to_selected = false;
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

// ---------------------------------------------------------------------------- settings

fn settings(h: *rg.host.Host) void {
    const p = h.parsed.graph.passes[ui.selected];
    const eff_name = effectOf(p);
    if (eff_name.len == 0) {
        ig.textColoredf(dim, "{s}: {s} pass, nothing to set. Its target, layer and space are in render.zon.", .{ p.name, kindName(p) });
        return;
    }
    const ei = h.reg.find(eff_name) orelse return;
    const ed = &h.reg.items[ei];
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
        const full = std.fmt.bufPrint(&nm, "{s}.{s}", .{ p.name, f.name }) catch continue;
        var v = [4]f32{ 0, 0, 0, 0 };
        const n = h.plan.getUniform(h.reg.slice(), full, &v) orelse continue;
        var hint = rg.material.Hint{};
        if (f.range[1] > f.range[0]) hint = .{ .has_range = true, .min = f.range[0], .max = f.range[1] };
        if (mat) |m| for (m.params) |pi| if (std.mem.eql(u8, pi.name, f.name)) {
            hint = pi.hint;
        };
        const changed = if (f.choices.len > 0 and n == 1) editChoice(f.name, &v[0], f.choices) else editFloats(f.name, v[0..n], hint);
        if (changed) {
            if (mat != null) {
                _ = rg.host.setMaterialParam(h, mat_name, f.name, v[0..n]);
            } else _ = h.setConstant(ui.selected, f.name, v[0..n]);
        }
    };
    if (shown == 0) ig.textColoredf(dim, "This effect has no settings.", .{});
}

/// A field that takes the whole numbers 0, 1, ... and names them: a list instead of a slider.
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

fn editFloats(name: []const u8, v: []f32, hint: rg.material.Hint) bool {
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

// ---------------------------------------------------------------------------- targets

const sample_choices = [_]u8{ 1, 2, 4, 8 };

fn targetList(h: *rg.host.Host) void {
    if (!c.igCollapsingHeader("Targets", c.ImGuiTreeNodeFlags_DefaultOpen)) return;
    const flags = c.ImGuiTableFlags_RowBg | c.ImGuiTableFlags_SizingStretchProp | c.ImGuiTableFlags_BordersInnerV;
    if (!c.igBeginTableEx("targets", 3, flags, ig.v2(0, 0), 0)) return;
    defer c.igEndTable();
    c.igTableSetupColumnEx("target", c.ImGuiTableColumnFlags_WidthStretch, 2, 0);
    c.igTableSetupColumnEx("format", c.ImGuiTableColumnFlags_WidthStretch, 1, 0);
    c.igTableSetupColumnEx("samples", c.ImGuiTableColumnFlags_WidthStretch, 2, 0);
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
                if (c.igSelectableEx(ig.labelf(&ob, "{d}x", .{n}).ptr, n == t.samples, 0, ig.v2(0, 0))) _ = setTargetSamples(h, i, n);
            }
            c.igEndCombo();
        }
        const real = gfx.effectiveSamples(t.samples, t.format);
        if (real != t.samples) {
            c.igSameLine();
            ig.textColoredf(dim, "{d}x here", .{real});
        }
    }
}

// ---------------------------------------------------------------------------- target viewer

const channel_names = [_][:0]const u8{ "RGB", "R", "G", "B", "A" };

fn isFloatFormat(f: rg.schema.Format) bool {
    return switch (f) {
        .rgba16f, .rgba32f, .r16f, .rg16f => true,
        else => false,
    };
}

/// The target list of the viewer is the graph's targets, then the final image of the view.
const output_entry = gfx.output_target;

fn viewer(h: *rg.host.Host) void {
    ui.preview = @splat(0);
    const targets = h.plan.targets;
    if (targets.len == 0) return;
    // Keep the choice by name when the graph reloads.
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
    if (c.igBeginCombo("target", ig.labelf(&cb, "{s}", .{if (is_output) output_entry else targets[idx].name}).ptr, 0)) {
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
    var ch_i: c_int = @intFromEnum(ui.channel);
    if (c.igBeginCombo("channel", channel_names[@intCast(ch_i)].ptr, 0)) {
        for (channel_names, 0..) |nme, i| {
            if (c.igSelectableEx(nme.ptr, @as(c_int, @intCast(i)) == ch_i, 0, ig.v2(0, 0))) ch_i = @intCast(i);
        }
        c.igEndCombo();
    }
    ui.channel = @enumFromInt(@as(u8, @intCast(ch_i)));

    const float = isFloatFormat(t.format);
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
    gfx.peekTarget(t.name, ui.channel, ui.ev);
    if (gfx.peekImage()) |img| {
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
        const flip = gfx.viewFlipped();
        c.igImageEx(ig.imageRef(img.view), ig.v2(w, hh), ig.v2(0, if (flip) 1 else 0), ig.v2(1, if (flip) 0 else 1));
        const lo = c.igGetItemRectMin();
        const hi = c.igGetItemRectMax();
        const k = ig.dpi();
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

/// What the pass checkbox does. A pass with multisampled targets in the graph replans the frame.
pub fn setPassEnabled(h: *rg.host.Host, pass: usize, on: bool) bool {
    return h.setEnabled(pass, on);
}

/// What the render scale slider does.
pub fn setRenderScale(h: *rg.host.Host, scale: f32) bool {
    if (h.setRenderScale(scale)) return true;
    console.err("render graph: render scale {d} is not accepted: {s}", .{ scale, h.diag.message() });
    return false;
}

/// What the samples selector does: sets the samples of target `index` (and of the targets drawn
/// together with it). A graph that refuses the count keeps the old one and the reason goes to the
/// Console and a toast.
pub fn setTargetSamples(h: *rg.host.Host, index: usize, samples: u8) bool {
    if (h.setSamples(index, samples)) return true;
    const msg = h.diag.message();
    console.lines(.err, msg);
    setToast(false, std.mem.sliceTo(msg, '\n'));
    return false;
}

pub fn selectTarget(name: []const u8) void {
    const n = @min(name.len, ui.target_name.len - 1);
    @memcpy(ui.target_name[0..n], name[0..n]);
    ui.target_name[n] = 0;
}

pub fn selectPass(h: *rg.host.Host, name: []const u8) void {
    for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) {
        ui.selected = i;
        ui.scroll_to_selected = true;
    };
}
