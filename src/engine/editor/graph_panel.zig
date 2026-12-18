//! The Render Graph panel: the passes of the running render graph in order with a switch each, the
//! settings of a pass (the fields of its effect, or the parameters of its material) editable live,
//! and a viewer for any render target of the frame. Save writes `render.zon` canonically, and the
//! selected pass's material back to its `.material` file.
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
};
var ui: Ui = .{};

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
    scriptStep(ed);
    // The scripted session is over after the graph shots: the panel goes, so the later editor shots
    // show the other panels.
    if (ed.opts.script != null and ed.frame_no >= 130) return;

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

    const avail = c.igGetContentRegionAvail();
    const left_w = @max(avail.x * 0.5, 300);
    if (c.igBeginChild("##passes", ig.v2(left_w, 0), 0, 0)) {
        passList(h);
        c.igSeparator();
        settings(h);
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
        c.igTableNextRow();
        c.igPushIDInt(@intCast(i));
        defer c.igPopID();
        _ = c.igTableSetColumnIndex(0);
        var on = h.isEnabled(i);
        const locked = p.kind == .present;
        if (locked) c.igBeginDisabled(true);
        if (c.igCheckbox("##on", &on)) _ = h.setEnabled(i, on);
        if (locked) c.igEndDisabled();
        _ = c.igTableSetColumnIndex(1);
        var lb: [96]u8 = undefined;
        if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{p.name}).ptr, ui.selected == i, c.ImGuiSelectableFlags_SpanAllColumns, ig.v2(0, 0))) ui.selected = i;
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
        if (mat) |m| for (m.params) |pi| if (std.mem.eql(u8, pi.name, f.name)) {
            hint = pi.hint;
        };
        if (editFloats(f.name, v[0..n], hint)) {
            if (mat != null) {
                _ = rg.host.setMaterialParam(h, mat_name, f.name, v[0..n]);
            } else _ = h.setConstant(ui.selected, f.name, v[0..n]);
        }
    };
    if (shown == 0) ig.textColoredf(dim, "This effect has no settings.", .{});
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

// ---------------------------------------------------------------------------- target viewer

const channel_names = [_][:0]const u8{ "RGB", "R", "G", "B", "A" };

fn isFloatFormat(f: rg.schema.Format) bool {
    return switch (f) {
        .rgba16f, .rgba32f, .r16f, .rg16f => true,
        else => false,
    };
}

fn viewer(h: *rg.host.Host) void {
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
    if (!found) {
        idx = @min(ui.target, targets.len - 1);
    }
    var cb: [96]u8 = undefined;
    c.igSetNextItemWidth(170);
    if (c.igBeginCombo("target", ig.labelf(&cb, "{s}", .{targets[idx].name}).ptr, 0)) {
        for (targets, 0..) |t, i| {
            if (t.slot == null) continue;
            var lb: [96]u8 = undefined;
            if (c.igSelectableEx(ig.labelf(&lb, "{s}", .{t.name}).ptr, i == idx, 0, ig.v2(0, 0))) idx = i;
        }
        c.igEndCombo();
    }
    ui.target = idx;
    const t = targets[idx];
    const n = @min(t.name.len, ui.target_name.len - 1);
    @memcpy(ui.target_name[0..n], t.name[0..n]);
    ui.target_name[n] = 0;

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
        ig.textColoredf(dim, "{s}   {d} x {d}   {s}   after '{s}'", .{ t.name, img.w, img.h, @tagName(t.format), lastWriter(h, t) });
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
    } else {
        ig.textColoredf(dim, "Waiting for a frame...", .{});
    }
}

fn lastWriter(h: *rg.host.Host, t: rg.plan.TargetInfo) []const u8 {
    if (t.last_write >= h.plan.steps.len) return "?";
    return h.plan.passes[h.plan.steps[t.last_write].pass].name;
}

// ---------------------------------------------------------------------------- scripted session

/// With `--editor-shots=<dir>` the editor's own script takes three pictures; this one adds two of
/// the Render Graph panel: the light mask target, and a material being edited.
fn scriptStep(ed: *Editor) void {
    const sc = ed.opts.script orelse return;
    ui.scripted = ed.frame_no < 130;
    var pb: [600]u8 = undefined;
    const h = gfx.graphHost() orelse return;
    switch (ed.frame_no) {
        20 => selectTarget("lit"),
        80 => gfx.requestScreenshot(std.fmt.bufPrint(&pb, "{s}/graph_light_mask.png", .{sc.dir}) catch return),
        100 => {
            selectPass(h, "post");
            _ = rg.host.setMaterialParam(h, "materials/post.material", "vignette", &.{0.85});
            _ = rg.host.setMaterialParam(h, "materials/post.material", "grain", &.{0.12});
            _ = rg.host.setMaterialParam(h, "materials/post.material", "darkness", &.{0.55});
            selectTarget("post");
        },
        125 => gfx.requestScreenshot(std.fmt.bufPrint(&pb, "{s}/graph_material.png", .{sc.dir}) catch return),
        else => {},
    }
}

fn selectTarget(name: []const u8) void {
    const n = @min(name.len, ui.target_name.len - 1);
    @memcpy(ui.target_name[0..n], name[0..n]);
    ui.target_name[n] = 0;
}

fn selectPass(h: *rg.host.Host, name: []const u8) void {
    for (h.parsed.graph.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) {
        ui.selected = i;
    };
}
