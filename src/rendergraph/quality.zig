//! Antialiasing and upscaling as settings. A game or a settings menu picks "SMAA" or "FSR2 Balanced"
//! in one call; the functions here flip the passes, targets and constants of the running graph so
//! the caller never edits a pass list. `gfx.setAntialiasing` and `gfx.setUpscaler` call these on
//! the running graph, and so does the Quality section of the Render Graph panel.
//!
//! A mode the graph lacks the passes for is refused with a reason (`antialiasingAvailability`),
//! never replaced by another one. `addToGraph` puts the passes a feature needs into a graph that
//! lacks them. Modes that do not go together are resolved by the setter that is called last:
//!
//!     | Setting                   | Switches off                                            |
//!     |---------------------------|---------------------------------------------------------|
//!     | antialiasing .taa         | FXAA, SMAA, MSAA of the scene colour, FSR2              |
//!     | antialiasing .fxaa        | SMAA, TAA, MSAA of the scene colour, FSR2               |
//!     | antialiasing .smaa        | FXAA, TAA, MSAA of the scene colour, FSR2               |
//!     | antialiasing .msaa        | FXAA, SMAA, TAA, FSR2                                   |
//!     | antialiasing .none        | FXAA, SMAA, TAA, MSAA of the scene colour               |
//!     | upscaler .fsr2            | FXAA, SMAA, TAA, MSAA of the scene colour, render scale |
//!     | upscaler .render_scale    | FSR2                                                    |
//!     | upscaler .off             | FSR2, render scale (back to 1)                          |
//!
//! FSR2 and TAA resolve the image themselves, MSAA and the filters would soften or repeat it.
//! Switching FSR2 off, by any of these, restores the native resolution.
const std = @import("std");
const profile = @import("../profile.zig");
const schema = @import("schema.zig");
const plan_mod = @import("plan.zig");
const fx = @import("effects.zig");
const host_mod = @import("host.zig");

const Host = host_mod.Host;

pub const SmaaPreset = enum { low, medium, high, ultra };

pub const Antialiasing = union(enum) {
    none,
    fxaa,
    smaa: SmaaPreset,
    /// 2, 4 or 8 samples per pixel on the scene colour.
    msaa: u8,
    /// Temporal antialiasing with the velocity stage's motion.
    taa,
};

/// FSR2's quality modes: the scene is drawn 1.5, 1.7, 2 or 3 times smaller per axis.
pub const Fsr2Mode = enum {
    quality,
    balanced,
    performance,
    ultra_performance,
    /// FSR2 at the graph's `render_scale`.
    custom,
};

pub const Upscaler = union(enum) {
    /// The scene is drawn at the output's size.
    off,
    /// The scene is drawn at this factor of the output's size and resampled with a contrast adaptive
    /// sharpen (above 1: supersampled and filtered down). Reads back as `off` at 1.
    render_scale: f32,
    fsr2: Fsr2Mode,
};

/// What a graph can gain with `addToGraph`.
pub const Feature = enum {
    /// The `fxaa` effect on the tonemapped image.
    fxaa,
    /// The `smaa` effect as the present pass.
    smaa,
    /// The velocity stage and the temporal pass.
    taa,
    /// The velocity stage and the `fsr2` pass.
    fsr2,
    /// Scaled scene targets and the `resample` pass after the tonemap.
    render_scale,
    /// The `volumetric_fog` stage before the opaque pass.
    volumetric_fog,
    /// The `ssr` stage after the blended meshes, and the target the tonemap (or the temporal pass) reads in place of the scene.
    ssr,
    /// The `ssil` stage before the opaque pass, which reads its target, with a single-sample depth for it.
    ssil,
    /// The `sdfgi` stage before the opaque pass.
    sdfgi,
    /// The `glow` stage before the tonemap (after the temporal pass or FSR2), and the target the tonemap reads in place of the scene.
    glow,
    /// The `dof` stage after the temporal pass (or FSR2) and before the glow and the tonemap, with a single-sample depth for it, and
    /// the target the next pass reads in place of the scene.
    dof,
    /// The `exposure` stage before the glow stage (or the tonemap), after the temporal pass or FSR2, and the target the next pass reads in place of the scene.
    exposure,
    /// The `particles` stage after the last mesh pass that draws into the scene colour.
    particles,
};

pub const Error = error{
    /// The mode is not available; `h.diag` holds the reason.
    Unavailable,
    /// The plan refused the change; `h.diag` holds why and the graph is as before.
    PlanRejected,
};

pub const AddError = error{ Refused, OutOfMemory };

const max_passes = 128;
const max_targets = 64;

// ------------------------------------------------------------------------------ the graph's shape

fn refName(p: schema.Pass) []const u8 {
    return switch (p.kind) {
        .fullscreen => |fp| schema.effectRef(fp.effect, fp.material),
        .present => |pp| schema.effectRef(pp.effect, pp.material),
        else => "",
    };
}

fn effectOf(h: *const Host, p: schema.Pass) ?*const fx.EffectDesc {
    const n = refName(p);
    if (n.len == 0) return null;
    const i = h.reg.find(n) orelse return null;
    return &h.reg.items[i];
}

fn isFxaa(h: *const Host, p: schema.Pass) bool {
    return std.mem.eql(u8, refName(p), "fxaa") and effectOf(h, p) != null;
}

fn isSmaa(h: *const Host, p: schema.Pass) bool {
    return p.kind == .present and std.mem.eql(u8, refName(p), "smaa") and effectOf(h, p) != null;
}

fn isFsr2(h: *const Host, p: schema.Pass) bool {
    const e = effectOf(h, p) orelse return false;
    return p.kind == .fullscreen and e.fsr2;
}

fn isTaa(h: *const Host, p: schema.Pass) bool {
    const e = effectOf(h, p) orelse return false;
    return p.kind == .fullscreen and !e.fsr2 and e.usesHistory();
}

fn isResample(h: *const Host, p: schema.Pass) bool {
    if (p.kind != .fullscreen) return false;
    const mat = h.findMaterial(p.kind.fullscreen.material) orelse return false;
    return std.mem.eql(u8, mat.file.shader, "resample");
}

fn targetIdx(g: *const schema.Graph, name: []const u8) ?usize {
    for (g.targets, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return i;
    return null;
}

fn passIdx(g: *const schema.Graph, name: []const u8) ?usize {
    for (g.passes, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return i;
    return null;
}

fn inputTarget(p: schema.Pass, slot: []const u8) ?[]const u8 {
    const inputs = switch (p.kind) {
        .fullscreen => |fp| fp.inputs,
        .present => |pp| pp.inputs,
        else => return null,
    };
    for (inputs) |i| if (std.mem.eql(u8, i.slot, slot)) return i.target;
    return null;
}

/// The targets a pass draws into, up to two.
fn writtenBy(p: schema.Pass, out: *[2][]const u8) usize {
    switch (p.kind) {
        .scene3d => |sp| {
            var n: usize = 0;
            if (sp.color.len > 0) {
                out[n] = sp.color;
                n += 1;
            }
            if (sp.depth.len > 0) {
                out[n] = sp.depth;
                n += 1;
            }
            return n;
        },
        .fullscreen => |fp| {
            out[0] = fp.target;
            return 1;
        },
        else => return 0,
    }
}

/// What the scene part of a 3D graph looks like: the lit colour and depth, the passes that carry the
/// colour to the tonemap, and the tonemap itself.
const Scene = struct {
    color: usize,
    depth: usize,
    tone: usize,
    /// The input of the tonemap that reads the scene colour (or what the temporal passes made of it).
    tone_slot: usize,
    tone_out: usize,
    taa: ?usize,
    fsr2: ?usize,
    /// The `glow` stage between the scene (or the temporal pass) and the tonemap.
    glow: ?usize,
    /// The `dof` stage between the scene (or the temporal pass) and the glow or the tonemap.
    dof: ?usize,
    /// The `exposure` stage between the scene (or the temporal pass) and the glow stage or the tonemap.
    exposure: ?usize,
    vel: ?usize,
};

const SceneResult = union(enum) { ok: Scene, no: []const u8 };

const no_scene = "expected a scene3d pass with stage .opaque_pass into a colour and a depth target, followed by a fullscreen pass (the tonemap) that reads that colour and writes an rgba8 target";

fn scene(h: *const Host) SceneResult {
    const g = &h.parsed.graph;
    var opaque_i: ?usize = null;
    for (g.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .opaque_pass and
        p.kind.scene3d.color.len > 0 and p.kind.scene3d.depth.len > 0)
    {
        opaque_i = i;
    };
    const oi = opaque_i orelse return .{ .no = no_scene };
    const sp = g.passes[oi].kind.scene3d;
    const color = targetIdx(g, sp.color) orelse return .{ .no = no_scene };
    const depth = targetIdx(g, sp.depth) orelse return .{ .no = no_scene };
    var cur: []const u8 = sp.color;
    var taa: ?usize = null;
    var fsr2: ?usize = null;
    var glow_at: ?usize = null;
    var dof_at: ?usize = null;
    var exposure_at: ?usize = null;
    var i = oi + 1;
    while (i < g.passes.len) : (i += 1) {
        const p = g.passes[i];
        if (p.kind == .scene3d and (p.kind.scene3d.stage == .ssr or p.kind.scene3d.stage == .glow or p.kind.scene3d.stage == .dof or p.kind.scene3d.stage == .exposure) and p.kind.scene3d.reads.len > 0 and std.mem.eql(u8, p.kind.scene3d.reads[0], cur)) {
            if (p.kind.scene3d.stage == .glow) glow_at = i;
            if (p.kind.scene3d.stage == .dof) dof_at = i;
            if (p.kind.scene3d.stage == .exposure) exposure_at = i;
            cur = p.kind.scene3d.color;
            continue;
        }
        if (p.kind != .fullscreen) continue;
        const fp = p.kind.fullscreen;
        var slot: ?usize = null;
        for (fp.inputs, 0..) |inp, k| if (std.mem.eql(u8, inp.target, cur)) {
            slot = k;
            break;
        };
        const s = slot orelse continue;
        if (isTaa(h, p) or isFsr2(h, p)) {
            if (isTaa(h, p)) taa = i else fsr2 = i;
            cur = fp.target;
            continue;
        }
        const out = targetIdx(g, fp.target) orelse return .{ .no = no_scene };
        if (g.targets[out].format != .rgba8 or g.targets[out].size != null) return .{ .no = no_scene };
        var vel: ?usize = null;
        for (g.passes, 0..) |q, k| if (q.kind == .scene3d and q.kind.scene3d.stage == .velocity and
            q.kind.scene3d.color.len > 0 and q.kind.scene3d.depth.len > 0)
        {
            vel = k;
            break;
        };
        return .{ .ok = .{ .color = color, .depth = depth, .tone = i, .tone_slot = s, .tone_out = out, .taa = taa, .fsr2 = fsr2, .glow = glow_at, .dof = dof_at, .exposure = exposure_at, .vel = vel } };
    }
    return .{ .no = no_scene };
}

fn findFxaa(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (isFxaa(h, p)) return i;
    return null;
}

fn findSmaa(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (isSmaa(h, p)) return i;
    return null;
}

fn findResample(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (isResample(h, p)) return i;
    return null;
}

fn findVolfog(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .volumetric_fog) return i;
    return null;
}

fn findSsr(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .ssr) return i;
    return null;
}

fn findGlow(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .glow) return i;
    return null;
}

fn findDof(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .dof) return i;
    return null;
}

fn findExposure(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .exposure) return i;
    return null;
}

fn findSdfgi(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .sdfgi) return i;
    return null;
}

fn findParticles(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .particles) return i;
    return null;
}

fn findSsil(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .ssil) return i;
    return null;
}

/// The mesh pass the fog stage goes in front of: the first `opaque_pass`.
fn findOpaque(h: *const Host) ?usize {
    for (h.parsed.graph.passes, 0..) |p, i| if (p.kind == .scene3d and p.kind.scene3d.stage == .opaque_pass) return i;
    return null;
}

fn anyScaled(h: *const Host) bool {
    for (h.parsed.graph.targets) |t| if (t.scaled) return true;
    return false;
}

/// Whether the graph already has what `f` needs.
pub fn has(h: *const Host, f: Feature) bool {
    return switch (f) {
        .fxaa => findFxaa(h) != null,
        .smaa => findSmaa(h) != null,
        .taa => switch (scene(h)) {
            .ok => |s| s.taa != null and s.vel != null,
            .no => false,
        },
        .fsr2 => switch (scene(h)) {
            .ok => |s| s.fsr2 != null and s.vel != null,
            .no => false,
        },
        .render_scale => findResample(h) != null and anyScaled(h),
        .volumetric_fog => findVolfog(h) != null,
        .ssr => findSsr(h) != null,
        .ssil => findSsil(h) != null,
        .sdfgi => findSdfgi(h) != null,
        .glow => findGlow(h) != null,
        .dof => findDof(h) != null,
        .exposure => findExposure(h) != null,
        .particles => findParticles(h) != null,
    };
}

// ------------------------------------------------------------------------------ availability

const only_3d = "this project has no 3D renderer (2D profile)";
const volfog_needs_compute = "volumetric fog needs compute shaders (OpenGL 4.1 has none)";
const volfog_needs_stage = "this graph has no volumetric_fog stage: add it to the graph first";
const volfog_needs_opaque = "this graph has no 3D scene (a scene3d pass with stage .opaque_pass) to put the volumetric_fog stage before";
const ssr_needs_stage = "this graph has no ssr stage: add it to the graph first";
const sdfgi_needs_compute = "SDFGI needs compute shaders (OpenGL 4.1 has none)";
const sdfgi_needs_stage = "this graph has no sdfgi stage: add it to the graph first";
const sdfgi_needs_opaque = "this graph has no 3D scene (a scene3d pass with stage .opaque_pass) to put the sdfgi stage before";
const particles_needs_stage = "this graph has no particles stage: add it to the graph first";
const particles_needs_opaque = "this graph has no 3D scene (a scene3d pass with stage .opaque_pass) to put the particles stage after";
const ssil_needs_stage = "this graph has no ssil stage: add it to the graph first";
const volfog_needs_opaque_for_ssil = "this graph has no 3D scene (a scene3d pass with stage .opaque_pass) to put the ssil stage before";
const glow_needs_stage = "this graph has no glow stage: add it to the graph first";
const dof_needs_stage = "this graph has no dof stage: add it to the graph first";
const exposure_needs_stage = "this graph has no exposure stage: add it to the graph first";
const own_depth_name = "ssil_depth";
const dof_depth_name = "dof_depth";
const no_graph_scene = "this graph has no 3D scene (a scene3d pass with stage .opaque_pass)";
const needs_velocity = "this graph has no velocity stage: add TAA/FSR2 to the graph first";

/// Null when the mode can be set now, else why not.
pub fn antialiasingAvailability(h: *const Host, mode: Antialiasing) ?[]const u8 {
    switch (mode) {
        .none => return null,
        .fxaa => return if (has(h, .fxaa)) null else "this graph has no FXAA pass: add it to the graph first",
        .smaa => {
            return if (has(h, .smaa)) null else "this graph has no SMAA pass: add it to the graph first";
        },
        .msaa => |n| {
            if (!profile.has3d) return only_3d;
            if (n != 2 and n != 4 and n != 8) return "MSAA takes 2, 4 or 8 samples";
            if (scene(h) == .no) return no_graph_scene;
            if (n > plan_mod.max_samples) return switch (n) {
                8 => "this graphics device does not multisample 8x",
                else => "this graphics device does not multisample at this count",
            };
            return null;
        },
        .taa => {
            if (!profile.has3d) return only_3d;
            const s = switch (scene(h)) {
                .ok => |s| s,
                .no => return no_graph_scene,
            };
            if (s.vel == null) return needs_velocity;
            if (s.taa == null) return "this graph has no temporal pass: add TAA to the graph first";
            return null;
        },
    }
}

/// Null when the mode can be set now, else why not.
pub fn upscalerAvailability(h: *const Host, mode: Upscaler) ?[]const u8 {
    switch (mode) {
        .off => return null,
        .render_scale => |v| {
            if (!profile.has3d) return only_3d;
            if (!(v >= plan_mod.min_render_scale and v <= plan_mod.max_render_scale)) return "the render scale must be between 0.25 and 4";
            if (scene(h) == .no) return no_graph_scene;
            return if (has(h, .render_scale)) null else "this graph's scene does not follow the render scale: add it to the graph first";
        },
        .fsr2 => {
            if (!profile.has3d) return only_3d;
            if (!plan_mod.has_compute) return "FSR2 needs compute shaders (OpenGL 4.1 has none)";
            const s = switch (scene(h)) {
                .ok => |s| s,
                .no => return no_graph_scene,
            };
            if (s.vel == null) return needs_velocity;
            if (s.fsr2 == null) return "this graph has no FSR2 pass: add it to the graph first";
            return null;
        },
    }
}

/// The feature `addToGraph` would have to add for the mode to become available, or null when the graph
/// has it already, or when the mode is unavailable for another reason (the device, a 2D project).
pub fn antialiasingNeeds(h: *const Host, mode: Antialiasing) ?Feature {
    if (antialiasingAvailability(h, mode) == null) return null;
    return switch (mode) {
        .fxaa => .fxaa,
        .smaa => .smaa,
        .taa => if (profile.has3d and scene(h) == .ok) .taa else null,
        else => null,
    };
}

pub fn upscalerNeeds(h: *const Host, mode: Upscaler) ?Feature {
    if (upscalerAvailability(h, mode) == null) return null;
    return switch (mode) {
        .render_scale => if (profile.has3d and scene(h) == .ok) .render_scale else null,
        .fsr2 => if (profile.has3d and plan_mod.has_compute and scene(h) == .ok) .fsr2 else null,
        .off => null,
    };
}

// ------------------------------------------------------------------------------ reading the state

fn passOn(h: *const Host, i: ?usize) bool {
    const k = i orelse return false;
    return h.parsed.graph.passes[k].enabled;
}

fn uniform(h: *const Host, pass: []const u8, field: []const u8) ?f32 {
    var nm: [160]u8 = undefined;
    const full = std.fmt.bufPrint(&nm, "{s}.{s}", .{ pass, field }) catch return null;
    var v: [4]f32 = undefined;
    _ = h.plan.getUniform(h.reg.slice(), full, &v) orelse return null;
    return v[0];
}

fn scenePasses(h: *const Host) ?Scene {
    return switch (scene(h)) {
        .ok => |s| s,
        .no => null,
    };
}

/// What the graph does about antialiasing now. When several are on, the first of: temporal, SMAA,
/// FXAA, MSAA. FSR2 resolves the image itself and is reported by `upscaler`; with it on, this is
/// `.none` unless a filter is on as well.
pub fn antialiasing(h: *const Host) Antialiasing {
    const sc = scenePasses(h);
    if (sc) |s| if (passOn(h, s.taa)) return .taa;
    if (findSmaa(h)) |i| if (h.parsed.graph.passes[i].enabled) {
        const p = uniform(h, h.parsed.graph.passes[i].name, "preset") orelse 2;
        return .{ .smaa = @fromBackingInt(@intCast(@as(u8, @intFromFloat(std.math.clamp(@round(p), 0, 3))))) };
    };
    if (findFxaa(h)) |i| if (h.parsed.graph.passes[i].enabled) return .fxaa;
    if (sc) |s| {
        const n = h.parsed.graph.targets[s.color].samples;
        if (n > 1) return .{ .msaa = n };
    }
    return .none;
}

/// What the graph does about the resolution now.
pub fn upscaler(h: *const Host) Upscaler {
    if (scenePasses(h)) |s| if (passOn(h, s.fsr2)) {
        const q = uniform(h, h.parsed.graph.passes[s.fsr2.?].name, "quality") orelse 0;
        return .{ .fsr2 = switch (fx.fsr2QualityOf(q)) {
            .quality => .quality,
            .balanced => .balanced,
            .performance => .performance,
            .ultra_performance => .ultra_performance,
            else => .custom,
        } };
    };
    const rs = h.parsed.graph.render_scale;
    if (rs != 1) return .{ .render_scale = rs };
    return .off;
}

fn fsr2Quality(m: Fsr2Mode) f32 {
    return switch (m) {
        .custom => 0,
        .quality => 1,
        .balanced => 2,
        .performance => 3,
        .ultra_performance => 4,
    };
}

// ------------------------------------------------------------------------------ setting

const Want = struct {
    taa: bool = false,
    fxaa: bool = false,
    smaa: bool = false,
    fsr2: bool = false,
    resample: bool = false,
    /// Samples of the scene colour; 0 leaves them.
    samples: u8 = 0,
    render_scale: f32 = 1,
};

const Snapshot = struct {
    enabled: [max_passes]bool = undefined,
    samples: [max_targets]u8 = undefined,
    render_scale: f32,
    n_passes: usize,
    n_targets: usize,

    fn take(h: *const Host) Snapshot {
        const g = &h.parsed.graph;
        var s: Snapshot = .{ .render_scale = g.render_scale, .n_passes = g.passes.len, .n_targets = g.targets.len };
        for (g.passes, 0..) |p, i| s.enabled[i] = p.enabled;
        for (g.targets, 0..) |t, i| s.samples[i] = t.samples;
        return s;
    }

    fn restore(s: *const Snapshot, h: *Host) void {
        const g: *schema.Graph = @constCast(&h.parsed.graph);
        for (0..s.n_passes) |i| h.passMut(i).enabled = s.enabled[i];
        const targets: []schema.Target = @constCast(g.targets);
        for (0..s.n_targets) |i| targets[i].samples = s.samples[i];
        g.render_scale = s.render_scale;
    }
};

fn tooBig(h: *Host) bool {
    if (h.parsed.graph.passes.len > max_passes or h.parsed.graph.targets.len > max_targets) {
        h.diag.reset();
        h.diag.print("the graph has more than {d} passes or {d} targets: too large to switch modes\n", .{ max_passes, max_targets });
        return true;
    }
    return false;
}

fn fail(h: *Host, reason: []const u8) Error {
    h.diag.reset();
    h.diag.print("{s}\n", .{reason});
    return error.Unavailable;
}

/// Applies the wanted state of the passes the graph has, and plans once. A pass the graph lacks is left
/// out (the mode checks have made sure the wanted ones exist).
fn apply(h: *Host, w: Want) Error!void {
    if (tooBig(h)) return error.PlanRejected;
    const snap = Snapshot.take(h);
    const g: *schema.Graph = @constCast(&h.parsed.graph);
    const sc = scenePasses(h);
    var changed = false;
    if (sc) |s| {
        if (s.taa) |i| changed = setOn(h, i, w.taa) or changed;
        if (s.fsr2) |i| changed = setOn(h, i, w.fsr2) or changed;
        if (w.samples != 0 and g.targets[s.color].samples != w.samples) {
            h.applySamples(s.color, w.samples);
            changed = true;
        }
        if (s.vel) |v| if (!velocityShared(h, s, v)) {
            changed = setOn(h, v, w.taa or w.fsr2) or changed;
        };
    }
    if (findFxaa(h)) |i| changed = setOn(h, i, w.fxaa) or changed;
    if (findSmaa(h)) |i| changed = setOn(h, i, w.smaa) or changed;
    if (findResample(h)) |i| changed = setOn(h, i, w.resample) or changed;
    if (g.render_scale != w.render_scale) {
        g.render_scale = w.render_scale;
        changed = true;
    }
    if (!changed) return;
    h.diag.reset();
    if (!h.recompile(&.{})) {
        snap.restore(h);
        _ = h.recompile(&.{});
        return error.PlanRejected;
    }
    h.dirty = true;
}

fn setOn(h: *Host, i: usize, on: bool) bool {
    const p = h.passMut(i);
    if (p.enabled == on) return false;
    p.enabled = on;
    return true;
}

/// Another pass reads the depth of the velocity stage (ambient occlusion): the stage then stays on.
fn velocityShared(h: *const Host, s: Scene, vel: usize) bool {
    const g = &h.parsed.graph;
    const depth = g.passes[vel].kind.scene3d.depth;
    for (g.passes, 0..) |p, i| {
        if (i == vel or i == s.taa or i == s.fsr2) continue;
        switch (p.kind) {
            .fullscreen => |fp| for (fp.inputs) |inp| if (std.mem.eql(u8, inp.target, depth)) return true,
            .scene3d => |sp| {
                if (std.mem.eql(u8, sp.depth, depth)) return true;
                for (sp.reads) |r| if (std.mem.eql(u8, r, depth)) return true;
            },
            else => {},
        }
    }
    return false;
}

fn currentWant(h: *const Host) Want {
    const g = &h.parsed.graph;
    var w: Want = .{ .render_scale = g.render_scale };
    if (scenePasses(h)) |s| {
        w.taa = passOn(h, s.taa);
        w.fsr2 = passOn(h, s.fsr2);
    }
    w.fxaa = passOn(h, findFxaa(h));
    w.smaa = passOn(h, findSmaa(h));
    w.resample = passOn(h, findResample(h));
    return w;
}

/// Sets the antialiasing. The modes that go with it are switched off (see the table at the top); FSR2 is
/// switched off by every mode but `.none`, which restores the native resolution. Errors: `Unavailable`
/// (the reason is in `h.diag`, and `antialiasingAvailability` returns it), `PlanRejected`.
pub fn setAntialiasing(h: *Host, mode: Antialiasing) Error!void {
    if (antialiasingAvailability(h, mode)) |why| return fail(h, why);
    var w = currentWant(h);
    w.taa = false;
    w.fxaa = false;
    w.smaa = false;
    w.samples = 1;
    switch (mode) {
        .none => {},
        .fxaa => w.fxaa = true,
        .smaa => w.smaa = true,
        .msaa => |n| w.samples = n,
        .taa => w.taa = true,
    }
    if (mode != .none and w.fsr2) {
        w.fsr2 = false;
        w.resample = false;
        w.render_scale = 1;
    }
    try apply(h, w);
    switch (mode) {
        .smaa => |preset| if (findSmaa(h)) |i| {
            _ = h.setConstant(i, "preset", &.{@floatFromInt(@backingInt(preset))});
        },
        else => {},
    }
}

/// Sets the resolution the scene is drawn at. `.off` is the native resolution: render scale 1 and FSR2 off.
/// FSR2 switches off the antialiasing modes. Errors as `setAntialiasing`.
pub fn setUpscaler(h: *Host, mode: Upscaler) Error!void {
    if (upscalerAvailability(h, mode)) |why| return fail(h, why);
    var w = currentWant(h);
    switch (mode) {
        .off => {
            w.fsr2 = false;
            w.resample = false;
            w.render_scale = 1;
        },
        .render_scale => |v| {
            w.fsr2 = false;
            w.resample = true;
            w.render_scale = v;
        },
        .fsr2 => {
            w.fsr2 = true;
            w.taa = false;
            w.fxaa = false;
            w.smaa = false;
            w.resample = false;
            w.samples = 1;
        },
    }
    try apply(h, w);
    switch (mode) {
        .fsr2 => |q| if (scenePasses(h)) |s| if (s.fsr2) |i| {
            _ = h.setConstant(i, "quality", &.{fsr2Quality(q)});
        },
        else => {},
    }
}

/// The sharpness of what upscales the scene: FSR2's RCAS while FSR2 is on, else the contrast adaptive
/// sharpen of the resample pass. Null when neither exists in the graph. 0 to 1.
pub fn sharpness(h: *const Host) ?f32 {
    if (scenePasses(h)) |s| if (passOn(h, s.fsr2)) return uniform(h, h.parsed.graph.passes[s.fsr2.?].name, "sharpness");
    if (findResample(h)) |i| return uniform(h, h.parsed.graph.passes[i].name, "sharpen");
    return null;
}

/// Sets `sharpness`. False when the graph has neither FSR2 nor the resample pass, or for a value
/// outside 0 to 1.
pub fn setSharpness(h: *Host, value: f32) bool {
    if (!(value >= 0 and value <= 1)) return false;
    if (scenePasses(h)) |s| if (passOn(h, s.fsr2)) return h.setConstant(s.fsr2.?, "sharpness", &.{value});
    const i = findResample(h) orelse return false;
    const p = h.parsed.graph.passes[i];
    return host_mod.setMaterialParam(h, p.kind.fullscreen.material, "sharpen", &.{value});
}

// ------------------------------------------------------------------------------ adding to the graph

// ------------------------------------------------------------------------------ screen space reflections

/// Null when `setSsr(h, true)` works now, else why not. The stage needs no compute shaders.
pub fn ssrAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findSsr(h) == null) return ssr_needs_stage;
    return null;
}

/// Whether the graph's `ssr` stage is on. The `Environment` of the scene still has to ask for it.
pub fn ssr(h: *const Host) bool {
    return passOn(h, findSsr(h));
}

/// Switches the `ssr` stage. Turning it on is refused (`error.Unavailable`, the reason in `h.diag`) when the
/// graph has no such stage; turning it off never is.
pub fn setSsr(h: *Host, on: bool) Error!void {
    const i = findSsr(h) orelse {
        if (!on) return;
        return fail(h, ssrAvailability(h).?);
    };
    if (on) if (ssrAvailability(h)) |why| return fail(h, why);
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ screen space indirect lighting

/// Null when `setSsil(h, true)` works now, else why not. The stage needs no compute shaders.
pub fn ssilAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findSsil(h) == null) return ssil_needs_stage;
    return null;
}

/// Whether the graph's `ssil` stage is on. The `Environment` of the scene still has to ask for it.
pub fn ssil(h: *const Host) bool {
    return passOn(h, findSsil(h));
}

/// The depth prepass `addToGraph` put in for the stage, if the stage has one of its own: it runs only while
/// the stage does.
fn ssilOwnDepth(h: *const Host, stage: usize) ?usize {
    const reads = h.parsed.graph.passes[stage].kind.scene3d.reads;
    if (reads.len == 0) return null;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (p.kind != .scene3d or p.kind.scene3d.stage != .depth_prepass) continue;
        if (std.mem.eql(u8, p.name, own_depth_name) and std.mem.eql(u8, p.kind.scene3d.depth, reads[0])) return i;
    }
    return null;
}

/// Switches the `ssil` stage (and the depth prepass `addToGraph` made for it). Turning it on is refused
/// (`error.Unavailable`, the reason in `h.diag`) when the graph has no such stage; turning it off never is.
pub fn setSsil(h: *Host, on: bool) Error!void {
    const i = findSsil(h) orelse {
        if (!on) return;
        return fail(h, ssilAvailability(h).?);
    };
    if (on) if (ssilAvailability(h)) |why| return fail(h, why);
    if (ssilOwnDepth(h, i)) |d| _ = h.setEnabled(d, on);
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ glow

/// Null when `setGlow(h, true)` works now, else why not. The stage needs no compute shaders.
pub fn glowAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findGlow(h) == null) return glow_needs_stage;
    return null;
}

/// Whether the graph's `glow` stage is on. The `Environment` of the scene still has to ask for it.
pub fn glow(h: *const Host) bool {
    return passOn(h, findGlow(h));
}

/// Switches the `glow` stage. Turning it on is refused (`error.Unavailable`, the reason in `h.diag`) when the
/// graph has no such stage; turning it off never is.
pub fn setGlow(h: *Host, on: bool) Error!void {
    const i = findGlow(h) orelse {
        if (!on) return;
        return fail(h, glowAvailability(h).?);
    };
    if (on) if (glowAvailability(h)) |why| return fail(h, why);
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ depth of field

/// Null when `setDof(h, true)` works now, else why not. The stage needs no compute shaders.
pub fn dofAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findDof(h) == null) return dof_needs_stage;
    return null;
}

/// Whether the graph's `dof` stage is on. The live camera still has to ask for blur (`Camera3D.dof`).
pub fn dof(h: *const Host) bool {
    return passOn(h, findDof(h));
}

/// The depth prepass that writes the depth the stage reads: the one `addToGraph` put in for the stage (`own`, it runs
/// only while the stage does) or one the graph had.
fn dofDepthPass(h: *const Host, stage: usize) ?struct { i: usize, own: bool } {
    const reads = h.parsed.graph.passes[stage].kind.scene3d.reads;
    if (reads.len < 2) return null;
    for (h.parsed.graph.passes, 0..) |p, i| {
        if (p.kind != .scene3d or p.kind.scene3d.stage != .depth_prepass) continue;
        if (std.mem.eql(u8, p.kind.scene3d.depth, reads[1])) return .{ .i = i, .own = std.mem.eql(u8, p.name, dof_depth_name) };
    }
    return null;
}

/// Switches the `dof` stage (and the depth prepass `addToGraph` made for it). Turning it on is refused
/// (`error.Unavailable`, the reason in `h.diag`) when the graph has no such stage; turning it off never is.
pub fn setDof(h: *Host, on: bool) Error!void {
    const i = findDof(h) orelse {
        if (!on) return;
        return fail(h, dofAvailability(h).?);
    };
    if (on) if (dofAvailability(h)) |why| return fail(h, why);
    if (dofDepthPass(h, i)) |d| if (on or d.own) {
        _ = h.setEnabled(d.i, on);
    };
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ auto exposure

/// Null when `setAutoExposure(h, true)` works now, else why not. The stage needs no compute shaders.
pub fn exposureAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findExposure(h) == null) return exposure_needs_stage;
    return null;
}

/// Whether the graph's `exposure` stage is on. The camera still has to ask for auto exposure (`Camera3D.exposure`).
pub fn autoExposure(h: *const Host) bool {
    return passOn(h, findExposure(h));
}

/// Switches the `exposure` stage. Turning it on is refused (`error.Unavailable`, the reason in `h.diag`) when the
/// graph has no such stage; turning it off never is.
pub fn setAutoExposure(h: *Host, on: bool) Error!void {
    const i = findExposure(h) orelse {
        if (!on) return;
        return fail(h, exposureAvailability(h).?);
    };
    if (on) if (exposureAvailability(h)) |why| return fail(h, why);
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ volumetric fog

/// Null when `setVolumetricFog(h, true)` works now, else why not.
pub fn volumetricFogAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findVolfog(h) == null) return volfog_needs_stage;
    if (!plan_mod.has_compute) return volfog_needs_compute;
    return null;
}

/// Whether the graph's `volumetric_fog` stage is on. The `Environment` of the scene still has to ask for it.
pub fn volumetricFog(h: *const Host) bool {
    return passOn(h, findVolfog(h));
}

/// Switches the `volumetric_fog` stage. Turning it on is refused (`error.Unavailable`, the reason in
/// `h.diag`) when the graph has no such stage or the device has no compute shaders; turning it off never is.
pub fn setVolumetricFog(h: *Host, on: bool) Error!void {
    const i = findVolfog(h) orelse {
        if (!on) return;
        return fail(h, volumetricFogAvailability(h).?);
    };
    if (on) if (volumetricFogAvailability(h)) |why| return fail(h, why);
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ particles

/// Null when `setParticles(h, true)` works now, else why not. Without compute shaders the particles run on the CPU.
pub fn particlesAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findParticles(h) == null) return particles_needs_stage;
    return null;
}

/// Whether the graph's `particles` stage is on.
pub fn particles(h: *const Host) bool {
    return passOn(h, findParticles(h));
}

/// Switches the `particles` stage. Turning it on is refused (`error.Unavailable`, the reason in `h.diag`) when the
/// graph has no such stage; turning it off never is.
pub fn setParticles(h: *Host, on: bool) Error!void {
    const i = findParticles(h) orelse {
        if (!on) return;
        return fail(h, particlesAvailability(h).?);
    };
    if (on) if (particlesAvailability(h)) |why| return fail(h, why);
    _ = h.setEnabled(i, on);
}

// ------------------------------------------------------------------------------ sdfgi

/// Null when `setSdfgi(h, true)` works now, else why not.
pub fn sdfgiAvailability(h: *const Host) ?[]const u8 {
    if (!profile.has3d) return only_3d;
    if (findSdfgi(h) == null) return sdfgi_needs_stage;
    if (!plan_mod.has_compute) return sdfgi_needs_compute;
    return null;
}

/// Whether the graph's `sdfgi` stage is on. The `Environment` of the scene still has to ask for it.
pub fn sdfgi(h: *const Host) bool {
    return passOn(h, findSdfgi(h));
}

/// Switches the `sdfgi` stage. Turning it on is refused (`error.Unavailable`, the reason in `h.diag`) when
/// the graph has no such stage or the device has no compute shaders; turning it off never is.
pub fn setSdfgi(h: *Host, on: bool) Error!void {
    const i = findSdfgi(h) orelse {
        if (!on) return;
        return fail(h, sdfgiAvailability(h).?);
    };
    if (on) if (sdfgiAvailability(h)) |why| return fail(h, why);
    _ = h.setEnabled(i, on);
}

const taa_material_name = "materials/taa.material";
const taa_material =
    \\.{
    \\    .shader = "taa",
    \\    .sampler = .{ .filter = .nearest },
    \\    .note = "Temporal antialiasing: reprojects last frame's result with the velocity, clips it to the colours around the pixel and blends. blend is the share of the new frame, variance_clip the width of the clip box in standard deviations, sharpen undoes some of the softness, phases the length of the jitter sequence (1 turns the jitter off).",
    \\    .params = .{
    \\        .{ .name = "blend", .value = .{0.1} },
    \\        .{ .name = "variance_clip", .value = .{1.0} },
    \\        .{ .name = "sharpen", .value = .{0.25} },
    \\        .{ .name = "phases", .value = .{8} },
    \\    },
    \\}
    \\
;

const resample_material_name = "materials/resample.material";
const resample_material =
    \\.{
    \\    .shader = "resample",
    \\    .note = "Scene size to window size. sharpen applies when the scene is not larger than the window.",
    \\    .params = .{
    \\        .{ .name = "sharpen", .value = .{0.5} },
    \\    },
    \\}
    \\
;

const Builder = struct {
    h: *Host,
    a: std.mem.Allocator,
    targets: std.ArrayList(schema.Target) = .empty,
    passes: std.ArrayList(schema.Pass) = .empty,
    /// Reason for a refusal.
    why: []const u8 = "",

    fn init(h: *Host) !Builder {
        var b: Builder = .{ .h = h, .a = h.parsed.arena.allocator() };
        try b.targets.appendSlice(b.a, h.parsed.graph.targets);
        try b.passes.appendSlice(b.a, h.parsed.graph.passes);
        return b;
    }

    fn tIdx(b: *const Builder, name: []const u8) ?usize {
        for (b.targets.items, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return i;
        return null;
    }

    fn pIdx(b: *const Builder, name: []const u8) ?usize {
        for (b.passes.items, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return i;
        return null;
    }

    /// `base`, or `base_2`, `base_3` ... when the graph has a target or pass of that name.
    fn unique(b: *Builder, base: []const u8, comptime of_targets: bool) ![]const u8 {
        var n: usize = 1;
        while (true) : (n += 1) {
            const name = if (n == 1) base else try std.fmt.allocPrint(b.a, "{s}_{d}", .{ base, n });
            const taken = if (of_targets) b.tIdx(name) != null else b.pIdx(name) != null;
            if (!taken) return name;
        }
    }

    fn addTarget(b: *Builder, t: schema.Target) ![]const u8 {
        var nt = t;
        nt.name = try b.unique(t.name, true);
        try b.targets.append(b.a, nt);
        return nt.name;
    }

    fn insertPass(b: *Builder, at: usize, p: schema.Pass) !void {
        var np = p;
        np.name = try b.unique(p.name, false);
        try b.passes.insert(b.a, at, np);
    }

    /// Points the input `slot` of pass `i` at `target`.
    fn rewire(b: *Builder, i: usize, slot: usize, target: []const u8) !void {
        const p = &b.passes.items[i];
        switch (p.kind) {
            .scene3d => |*sp| {
                const list = try b.a.dupe([]const u8, sp.reads);
                list[slot] = target;
                sp.reads = list;
            },
            .fullscreen => |*fp| {
                const list = try b.a.dupe(schema.TextureInput, fp.inputs);
                list[slot].target = target;
                fp.inputs = list;
            },
            .present => |*pp| {
                const list = try b.a.dupe(schema.TextureInput, pp.inputs);
                list[slot].target = target;
                pp.inputs = list;
            },
            else => {},
        }
    }

    /// Makes every target a scene pass or fullscreen pass writes before pass `before` follow the render
    /// scale (the shadow maps have a fixed size and stay).
    fn scaleSceneTargets(b: *Builder, before: usize) void {
        for (b.passes.items[0..before]) |p| {
            var w: [2][]const u8 = undefined;
            const n = writtenBy(p, &w);
            for (w[0..n]) |name| {
                const ti = b.tIdx(name) orelse continue;
                if (b.targets.items[ti].size == null) b.targets.items[ti].scaled = true;
            }
        }
    }

    /// The velocity stage and its targets, made when the graph has none. Inserted at `at`; returns the
    /// number of passes inserted (0 or 1).
    fn ensureVelocity(b: *Builder, at: usize) !usize {
        for (b.passes.items) |p| if (p.kind == .scene3d and p.kind.scene3d.stage == .velocity) return 0;
        const depth = try b.addTarget(.{ .name = "depth_vel", .format = .depth, .scaled = true, .clear = .{ 1, 0, 0, 0 }, .note = "Single-sample depth of the velocity stage: what the temporal passes read." });
        const vel = try b.addTarget(.{ .name = "velocity", .format = .rg16f, .scaled = true, .clear = .{ 0, 0, 0, 0 }, .note = "Motion of each pixel since the last frame, in half clip space units." });
        try b.insertPass(at, .{
            .name = "velocity",
            .enabled = false,
            .note = "Motion vectors for TAA and FSR2. Switched on with them.",
            .kind = .{ .scene3d = .{ .stage = .velocity, .color = vel, .depth = depth } },
        });
        return 1;
    }

    fn velocityTargets(b: *const Builder) struct { color: []const u8, depth: []const u8 } {
        for (b.passes.items) |p| if (p.kind == .scene3d and p.kind.scene3d.stage == .velocity) {
            return .{ .color = p.kind.scene3d.color, .depth = p.kind.scene3d.depth };
        };
        unreachable;
    }

    fn commit(b: *Builder) AddError!void {
        const h = b.h;
        const g: *schema.Graph = @constCast(&h.parsed.graph);
        const old_t = g.targets;
        const old_p = g.passes;
        g.targets = b.targets.items;
        g.passes = b.passes.items;
        h.diag.reset();
        if (!h.recompile(&.{})) {
            g.targets = old_t;
            g.passes = old_p;
            _ = h.recompile(&.{});
            return error.Refused;
        }
        h.dirty = true;
    }
};

fn refuse(h: *Host, comptime fmt: []const u8, args: anytype) error{Refused} {
    h.diag.reset();
    h.diag.print(fmt ++ "\n", args);
    return error.Refused;
}

fn material(h: *Host, name: []const u8, text: [:0]const u8) AddError!void {
    var d: schema.Diag = .{};
    h.ensureMaterialOr(name, text, &d) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidGraph => return refuse(h, "cannot load the material '{s}': {s}", .{ name, d.message() }),
    };
}

/// Why `addToGraph` would refuse, or null when it can run (also when the graph has the feature already).
pub fn canAdd(h: *Host, f: Feature) ?[]const u8 {
    if (has(h, f)) return null;
    switch (f) {
        .fxaa, .smaa => {
            return aaPresent(h, f).no;
        },
        else => {
            if (!profile.has3d) return only_3d;
            if (f == .fsr2 and !plan_mod.has_compute) return "FSR2 needs compute shaders (OpenGL 4.1 has none)";
            if (f == .volumetric_fog) {
                if (!plan_mod.has_compute) return volfog_needs_compute;
                if (findOpaque(h) == null) return volfog_needs_opaque;
                return null;
            }
            if (f == .particles) {
                if (findOpaque(h) == null) return particles_needs_opaque;
                return null;
            }
            if (f == .sdfgi) {
                if (!plan_mod.has_compute) return sdfgi_needs_compute;
                if (findOpaque(h) == null) return sdfgi_needs_opaque;
                return null;
            }
            if (f == .ssil) {
                const oi = findOpaque(h) orelse return volfog_needs_opaque_for_ssil;
                const op = h.parsed.graph.passes[oi].kind.scene3d;
                const ci = targetIdx(&h.parsed.graph, op.color) orelse return no_graph_scene;
                if (h.parsed.graph.targets[ci].format != .rgba16f) return "expected the scene colour to be an rgba16f target";
                if (op.reads.len >= plan_mod.max_reads) return "the opaque pass already reads as many targets as a pass can";
                return null;
            }
            if (f == .dof) {
                const s = switch (scene(h)) {
                    .ok => |s| s,
                    .no => |why| return why,
                };
                if (h.parsed.graph.targets[s.color].format != .rgba16f) return "expected the scene colour to be an rgba16f target";
                const feed = targetIdx(&h.parsed.graph, inputAt(h.parsed.graph.passes[s.exposure orelse s.glow orelse s.tone], if (s.exposure != null or s.glow != null) 0 else s.tone_slot)) orelse return no_graph_scene;
                if (h.parsed.graph.targets[feed].format != .rgba16f) return "expected the pass after the scene to read an rgba16f target";
                if (findOpaque(h) == null) return no_graph_scene;
                return null;
            }
            if (f == .glow or f == .exposure) {
                const s = switch (scene(h)) {
                    .ok => |s| s,
                    .no => |why| return why,
                };
                const feed = targetIdx(&h.parsed.graph, inputAt(h.parsed.graph.passes[s.tone], s.tone_slot)) orelse return no_graph_scene;
                if (h.parsed.graph.targets[feed].format != .rgba16f) return "expected the tonemap to read an rgba16f target";
                return null;
            }
            if (f == .ssr) {
                const s = switch (scene(h)) {
                    .ok => |s| s,
                    .no => |why| return why,
                };
                if (h.parsed.graph.targets[s.color].format != .rgba16f) return "expected the scene colour to be an rgba16f target";
                return null;
            }
            const s = switch (scene(h)) {
                .ok => |s| s,
                .no => |why| return why,
            };
            if (f == .render_scale and h.parsed.graph.targets[s.tone_out].scaled) return "expected the tonemap to write a window sized target";
            return null;
        },
    }
}

const AaPresent = struct { no: ?[]const u8 = null, present: usize = 0, src: usize = 0, replaces_other_aa: bool = false };

const no_aa_present = "expected the last pass to be a present pass of an effect that can also run as a fullscreen pass (not SMAA, FSR2 or a temporal pass)";

fn aaPresent(h: *const Host, f: Feature) AaPresent {
    const g = &h.parsed.graph;
    if (g.passes.len == 0) return .{ .no = no_aa_present };
    const i = g.passes.len - 1;
    const p = g.passes[i];
    if (p.kind != .present) return .{ .no = no_aa_present };
    if (swapShape(h, f, g, p)) |src| return .{ .present = i, .src = src, .replaces_other_aa = true };
    const e = effectOf(h, p) orelse return .{ .no = no_aa_present };
    if (isSmaa(h, p) or e.fsr2 or e.usesHistory()) return .{ .no = no_aa_present };
    return .{ .present = i };
}

fn swapShape(h: *const Host, f: Feature, g: *const schema.Graph, p: schema.Pass) ?usize {
    const other = switch (f) {
        .smaa => isFxaa(h, p),
        .fxaa => isSmaa(h, p),
        else => false,
    };
    if (!other or p.kind.present.inputs.len != 1) return null;
    const src = for (p.kind.present.inputs, 0..) |inp, k| {
        if (std.mem.eql(u8, inp.slot, "src")) break k;
    } else return null;
    const ti = targetIdx(g, p.kind.present.inputs[src].target) orelse return null;
    if (g.targets[ti].format != .rgba8 or g.targets[ti].samples != 1 or g.targets[ti].size != null) return null;
    return src;
}

/// Puts into the graph what `f` needs, at the right place, plans it and marks the graph unsaved. The new
/// passes are off, so the picture does not change until a mode is set. It does nothing when the graph has
/// the feature. Refuses (`error.Refused`, the reason in `h.diag`, the graph unchanged) when the graph does
/// not have the shape it patches:
///
/// - `.taa` and `.fsr2` and `.render_scale` need a scene3d `opaque_pass` into a colour and a depth target,
///   and a fullscreen pass after it (the tonemap) that reads the colour and writes an rgba8 target. TAA
///   and FSR2 add the velocity stage with its targets, and a pass before the tonemap (TAA first, then
///   FSR2); render scale adds `resample` after the tonemap. Every target the scene writes before the
///   tonemap follows the render scale. FSR2 makes the tonemap write a window sized target.
/// - `.fxaa` and `.smaa` need the last pass to be a present pass: the one of the other antialiasing effect
///   (the graph cannot have both as its last pass), or of any effect that can also run as a fullscreen
///   pass. It becomes a fullscreen pass into a new rgba8 target of the output's size, which starts
///   black when the pass blends, and the new effect is the present pass, with the old pass's layers
///   (the HUD).
pub fn addToGraph(h: *Host, f: Feature) AddError!void {
    if (has(h, f)) return;
    if (canAdd(h, f)) |why| return refuse(h, "{s}", .{why});
    if (h.parsed.graph.passes.len > max_passes) return refuse(h, "the graph has too many passes", .{});
    var b = try Builder.init(h);
    switch (f) {
        .fxaa, .smaa => try buildAa(&b, f),
        .taa, .fsr2 => try buildTemporal(&b, f),
        .render_scale => try buildRenderScale(&b),
        .volumetric_fog => try buildVolfog(&b),
        .ssr => try buildSsr(&b),
        .ssil => try buildSsil(&b),
        .sdfgi => try buildSdfgi(&b),
        .glow => try buildGlow(&b),
        .dof => try buildDof(&b),
        .exposure => try buildExposure(&b),
        .particles => try buildParticles(&b),
    }
    try b.commit();
}

fn needsBlackClear(h: *const Host, pres: schema.PresentPass) bool {
    const e = h.reg.find(schema.effectRef(pres.effect, pres.material)) orelse return false;
    return (pres.blend orelse h.reg.items[e].blend) != .none;
}

fn buildAa(b: *Builder, f: Feature) AddError!void {
    const h = b.h;
    const ap = aaPresent(h, f);
    const i = ap.present;
    const pres = b.passes.items[i].kind.present;
    if (!ap.replaces_other_aa or f == .smaa) {
        const mid = if (ap.replaces_other_aa)
            try b.addTarget(.{ .name = "ldr_fxaa", .note = "The image between FXAA and SMAA." })
        else
            try b.addTarget(.{ .name = "ldr_aa", .note = "The image the antialiasing pass reads.", .clear = if (needsBlackClear(h, pres)) .{ 0, 0, 0, 1 } else null });
        const old = b.passes.items[i];
        b.passes.items[i] = .{ .name = old.name, .note = old.note, .enabled = old.enabled, .kind = .{ .fullscreen = .{
            .effect = pres.effect,
            .material = pres.material,
            .inputs = pres.inputs,
            .target = mid,
            .blend = pres.blend,
            .set = pres.set,
        } } };
        const inputs = try b.a.dupe(schema.TextureInput, &.{.{ .slot = "src", .target = mid }});
        const name: []const u8 = if (f == .smaa) "smaa" else "fxaa";
        try b.passes.append(b.a, .{
            .name = try b.unique(name, false),
            .enabled = false,
            .note = if (f == .smaa)
                "Off: the pass copies its input to the window. SMAA works on the final image and draws the HUD layers on top."
            else
                "Off: the pass copies its input to the window. FXAA works on the final image and draws the HUD layers on top.",
            .kind = .{ .present = .{ .effect = name, .inputs = inputs, .layers = pres.layers } },
        });
    } else {
        const x = pres.inputs[ap.src].target;
        const mid = try b.addTarget(.{ .name = "ldr_fxaa", .note = "The image between FXAA and SMAA." });
        const inputs = try b.a.dupe(schema.TextureInput, &.{.{ .slot = "src", .target = x }});
        try b.rewire(i, ap.src, mid);
        try b.insertPass(i, .{
            .name = "fxaa",
            .enabled = false,
            .note = "Off: the pass copies its input. FXAA works on the tonemapped image.",
            .kind = .{ .fullscreen = .{ .effect = "fxaa", .inputs = inputs, .target = mid } },
        });
    }
}

fn buildTemporal(b: *Builder, f: Feature) AddError!void {
    const h = b.h;
    const s = scene(h).ok;
    b.scaleSceneTargets(s.tone);
    // The pass goes before FSR2 (TAA) or the tonemap, the velocity stage right before it.
    const glow_color: ?[]const u8 = if (s.glow) |gi| b.passes.items[gi].kind.scene3d.color else null;
    const dof_color: ?[]const u8 = if (s.dof) |di| b.passes.items[di].kind.scene3d.color else null;
    const exposure_color: ?[]const u8 = if (s.exposure) |gi| b.passes.items[gi].kind.scene3d.color else null;
    const after_fsr2 = firstPost(s);
    const consumer_name = b.passes.items[if (f == .taa) (s.fsr2 orelse after_fsr2) else after_fsr2].name;
    _ = try b.ensureVelocity(b.pIdx(consumer_name).?);
    const vel = b.velocityTargets();
    const consumer = b.pIdx(consumer_name).?;
    const slot: usize = if (f == .taa and s.fsr2 != null) colorSlot(b.passes.items[consumer]) else if (after_fsr2 != s.tone) 0 else s.tone_slot;
    const feed = inputAt(b.passes.items[consumer], slot);
    const color_fmt = b.targets.items[b.tIdx(feed).?].format;
    const inputs = try b.a.dupe(schema.TextureInput, &.{
        .{ .slot = "color", .target = feed },
        .{ .slot = "velocity", .target = vel.color },
        .{ .slot = "depth", .target = vel.depth },
    });
    if (f == .taa) {
        try material(h, taa_material_name, taa_material);
        const out = try b.addTarget(.{ .name = "hdr_taa", .format = color_fmt, .scaled = true, .note = "What the temporal pass resolved (a copy of its input while it is off)." });
        try b.rewire(consumer, slot, out);
        try b.insertPass(consumer, .{
            .name = "taa",
            .enabled = false,
            .note = "Temporal antialiasing, in HDR before the tonemap. Off: copies its input.",
            .kind = .{ .fullscreen = .{ .material = taa_material_name, .inputs = inputs, .target = out } },
        });
    } else {
        const out = try b.addTarget(.{ .name = "hdr_up", .format = .rgba16f, .note = "What FSR2 made of the scene, at the window's size." });
        try b.rewire(consumer, slot, out);
        const set = try b.a.dupe(schema.Constant, &.{.{ .name = "sharpness", .value = try b.a.dupe(f32, &.{0.5}) }});
        try b.insertPass(consumer, .{
            .name = "fsr2",
            .enabled = false,
            .note = "FSR2: upscales the scene to the window's size with the velocity and depth, then sharpens. Off: a bilinear copy.",
            .kind = .{ .fullscreen = .{ .effect = "fsr2", .inputs = inputs, .target = out, .set = set } },
        });
        // The tonemap now reads a window sized image, so it writes one, and so does the glow stage in between.
        b.targets.items[s.tone_out].scaled = false;
        for ([_]?[]const u8{ glow_color, dof_color, exposure_color }) |maybe| if (maybe) |name| if (b.tIdx(name)) |ti| {
            b.targets.items[ti].scaled = false;
        };
    }
}

/// The `volumetric_fog` stage in front of the opaque pass, reading the shadow maps the graph has (the first
/// sun, spot and point stage), off until `setVolumetricFog`.
fn buildVolfog(b: *Builder) AddError!void {
    const oi = findOpaque(b.h).?;
    var reads: std.ArrayList([]const u8) = .empty;
    for ([_]schema.Stage3D{ .sun_shadow, .spot_shadows, .point_shadows }) |stage| {
        for (b.passes.items[0..oi]) |p| if (p.kind == .scene3d and p.kind.scene3d.stage == stage and p.kind.scene3d.depth.len > 0) {
            try reads.append(b.a, p.kind.scene3d.depth);
            break;
        };
    }
    try b.insertPass(oi, .{
        .name = "volumetric_fog",
        .enabled = false,
        .note = "Light scattered by the Environment's volumetric fog and the FogVolumes, on a grid of cells along the view. Off: the distance fog. Needs compute shaders.",
        .kind = .{ .scene3d = .{ .stage = .volumetric_fog, .reads = reads.items } },
    });
}

/// The `sdfgi` stage in front of the opaque pass, off until `setSdfgi`.
fn buildSdfgi(b: *Builder) AddError!void {
    const oi = findOpaque(b.h).?;
    try b.insertPass(oi, .{
        .name = "sdfgi",
        .enabled = false,
        .note = "Signed distance field global illumination of the Environment (its sdfgi switch): bounce light and rough reflections from the static meshes, at any distance and off screen. Off: the sky's ambient light. Needs compute shaders.",
        .kind = .{ .scene3d = .{ .stage = .sdfgi } },
    });
}

/// The `particles` stage after the last mesh pass that draws into the colour and depth of the opaque pass,
/// off until `setParticles`.
fn buildParticles(b: *Builder) AddError!void {
    const oi = findOpaque(b.h).?;
    const op = b.passes.items[oi].kind.scene3d;
    var last = oi;
    for (b.passes.items[oi + 1 ..], oi + 1..) |p, i| {
        if (p.kind != .scene3d) continue;
        const sp = p.kind.scene3d;
        const mesh_stage = sp.stage == .sky or sp.stage == .transparent_pass or sp.stage == .particles;
        if (mesh_stage and std.mem.eql(u8, sp.color, op.color) and std.mem.eql(u8, sp.depth, op.depth)) last = i;
    }
    // The soft edges read a single-sample depth that an earlier pass fills: the depth of the occlusion prepass, say.
    var reads: std.ArrayList([]const u8) = .empty;
    for (b.passes.items[0 .. last + 1]) |p| {
        if (p.kind != .scene3d or !p.enabled or reads.items.len > 0) continue;
        const sp = p.kind.scene3d;
        if (sp.stage != .depth_prepass and sp.stage != .velocity) continue;
        const ti = targetIdx(&b.h.parsed.graph, sp.depth) orelse continue;
        const t = b.h.parsed.graph.targets[ti];
        if (t.format == .depth and t.samples == 1 and !std.mem.eql(u8, sp.depth, op.depth)) try reads.append(b.a, sp.depth);
    }
    try b.insertPass(last + 1, .{
        .name = "particles",
        .enabled = false,
        .note = "GPU particles of the GpuParticles3D emitters, simulated in compute shaders and drawn as quads after the meshes, with the ribbons of Trail3D and of particle trails. Off: nothing is drawn.",
        .kind = .{ .scene3d = .{ .stage = .particles, .color = op.color, .depth = op.depth, .reads = reads.items } },
    });
}

/// The `ssr` stage in front of the first pass that reads the scene colour after the meshes (the temporal pass,
/// or the tonemap), reading the colour and the ambient occlusion map of the opaque pass, off until `setSsr`.
fn buildSsr(b: *Builder) AddError!void {
    const h = b.h;
    const s = scene(h).ok;
    const g = &h.parsed.graph;
    const scene_name = g.targets[s.color].name;
    const consumer_i = blk: {
        var first = s.tone;
        if (s.taa) |t| first = @min(first, t);
        if (s.fsr2) |f| first = @min(first, f);
        if (s.glow) |gl| first = @min(first, gl);
        if (s.dof) |df| first = @min(first, df);
        if (s.exposure) |ex| first = @min(first, ex);
        break :blk first;
    };
    const consumer_name = b.passes.items[consumer_i].name;
    const slot = blk: {
        if (b.passes.items[consumer_i].kind == .scene3d) {
            if (std.mem.eql(u8, b.passes.items[consumer_i].kind.scene3d.reads[0], scene_name)) break :blk @as(usize, 0);
        } else for (b.passes.items[consumer_i].kind.fullscreen.inputs, 0..) |inp, k| if (std.mem.eql(u8, inp.target, scene_name)) break :blk k;
        return refuse(h, "expected the pass '{s}' to read the scene colour '{s}'", .{ consumer_name, scene_name });
    };
    var reads: std.ArrayList([]const u8) = .empty;
    try reads.append(b.a, scene_name);
    for (g.passes) |p| if (p.kind == .scene3d and p.kind.scene3d.stage == .opaque_pass) {
        for (p.kind.scene3d.reads) |rn| {
            const ti = targetIdx(g, rn) orelse continue;
            if (g.targets[ti].format == .r8 and g.targets[ti].samples == 1 and reads.items.len == 1) try reads.append(b.a, rn);
        }
    };
    const src = g.targets[s.color];
    const out = try b.addTarget(.{ .name = "hdr_ssr", .format = .rgba16f, .scale = src.scale, .size = src.size, .scaled = src.scaled, .note = "The scene with screen space reflections in place of the environment's specular light (a copy of its input while they are off)." });
    const at = b.pIdx(consumer_name).?;
    try b.rewire(at, slot, out);
    try b.insertPass(at, .{
        .name = "ssr",
        .enabled = false,
        .note = "Screen space reflections of the Environment (its ssr switch). Off: the pass copies the scene.",
        .kind = .{ .scene3d = .{ .stage = .ssr, .color = out, .reads = reads.items } },
    });
}

/// The `ssil` stage in front of the first opaque pass, reading a single-sample depth written before it (the
/// depth prepass of the ambient occlusion if the graph has one at the size of the scene, else a new one; never the
/// scene's own depth, which MSAA makes multisampled) and the
/// scene colour, into a new `ssil` target that the opaque pass reads. Off until `setSsil`.
fn buildSsil(b: *Builder) AddError!void {
    const h = b.h;
    const g = &h.parsed.graph;
    const oi = findOpaque(h).?;
    const op = g.passes[oi].kind.scene3d;
    const scene_t = g.targets[targetIdx(g, op.color).?];
    var depth_name: ?[]const u8 = null;
    for (g.passes[0..oi]) |p| {
        if (p.kind != .scene3d or p.kind.scene3d.stage != .depth_prepass) continue;
        const ti = targetIdx(g, p.kind.scene3d.depth) orelse continue;
        const t = g.targets[ti];
        // The scene's own depth goes multisampled with MSAA: the stage's depth stays single-sample.
        if (std.mem.eql(u8, t.name, op.depth)) continue;
        if (t.samples != 1 or t.format != .depth or t.scaled != scene_t.scaled or t.scale != scene_t.scale) continue;
        if ((t.size == null) != (scene_t.size == null)) continue;
        if (t.size) |sz| if (scene_t.size.?[0] != sz[0] or scene_t.size.?[1] != sz[1]) continue;
        depth_name = t.name;
        break;
    }
    var at = oi;
    if (depth_name == null) {
        depth_name = try b.addTarget(.{ .name = "depth_ssil", .format = .depth, .scale = scene_t.scale, .size = scene_t.size, .scaled = scene_t.scaled, .clear = .{ 1, 0, 0, 0 }, .note = "A single-sample depth for the indirect light: the multisampled one cannot be read." });
        try b.insertPass(at, .{
            .name = own_depth_name,
            .enabled = false,
            .note = "Depth again into the single-sample target for the ssil stage. Switched on with it.",
            .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = depth_name.? } },
        });
        at += 1;
    }
    const out = try b.addTarget(.{ .name = "ssil", .format = .rgba16f, .scale = scene_t.scale, .size = scene_t.size, .scaled = scene_t.scaled, .note = "The light that surfaces around each pixel bounce to it (rgb) and how open its hemisphere is (a), for the opaque pass." });
    const reads = try b.a.dupe([]const u8, &.{ depth_name.?, scene_t.name });
    try b.insertPass(at, .{
        .name = "ssil",
        .enabled = false,
        .note = "Screen space indirect lighting of the Environment (its ssil switch). Reads the lit scene as the last frame left it.",
        .kind = .{ .scene3d = .{ .stage = .ssil, .color = out, .reads = reads } },
    });
    const oi_new = at + 1;
    const op_new = &b.passes.items[oi_new].kind.scene3d;
    const list = try b.a.alloc([]const u8, op_new.reads.len + 1);
    @memcpy(list[0..op_new.reads.len], op_new.reads);
    list[op_new.reads.len] = out;
    op_new.reads = list;
}

/// The `glow` stage in front of the tonemap, reading what the tonemap read (the scene, or the temporal pass's
/// image) into a new `hdr_glow` target of the same size that the tonemap reads instead. Off until `setGlow`.
fn buildGlow(b: *Builder) AddError!void {
    const h = b.h;
    const s = scene(h).ok;
    const g = &h.parsed.graph;
    const feed = inputAt(g.passes[s.tone], s.tone_slot);
    const src = g.targets[targetIdx(g, feed).?];
    const out = try b.addTarget(.{ .name = "hdr_glow", .format = .rgba16f, .scale = src.scale, .size = src.size, .scaled = src.scaled, .note = "The scene with the glow of the Environment added (a copy of its input while the glow is off)." });
    const at = b.pIdx(g.passes[s.tone].name).?;
    try b.rewire(at, s.tone_slot, out);
    const reads = try b.a.dupe([]const u8, &.{feed});
    try b.insertPass(at, .{
        .name = "glow",
        .enabled = false,
        .note = "Glow (bloom) of the Environment (its glow switch), in HDR before the tonemap. Off: the pass copies the scene.",
        .kind = .{ .scene3d = .{ .stage = .glow, .color = out, .reads = reads } },
    });
}

/// The first pass after the temporal passes that reads the picture: the `dof`, `exposure` or `glow` stage, whichever the graph
/// has first (they run in that order), else the tonemap.
fn firstPost(s: Scene) usize {
    var first = s.tone;
    if (s.glow) |g| first = @min(first, g);
    if (s.dof) |d| first = @min(first, d);
    if (s.exposure) |e| first = @min(first, e);
    return first;
}

/// The single-sample depth a stage after the scene reads, if the graph has a depth prepass that wrote one at the size
/// of the scene colour: never the scene's own depth, which MSAA makes multisampled.
fn sharedDepth(g: *const schema.Graph, oi: usize) ?[]const u8 {
    const op = g.passes[oi].kind.scene3d;
    const scene_t = g.targets[targetIdx(g, op.color).?];
    for (g.passes[0..oi]) |p| {
        if (p.kind != .scene3d or p.kind.scene3d.stage != .depth_prepass) continue;
        const ti = targetIdx(g, p.kind.scene3d.depth) orelse continue;
        const t = g.targets[ti];
        if (std.mem.eql(u8, t.name, op.depth)) continue;
        if (t.samples != 1 or t.format != .depth or t.scaled != scene_t.scaled or t.scale != scene_t.scale) continue;
        if ((t.size == null) != (scene_t.size == null)) continue;
        if (t.size) |sz| if (scene_t.size.?[0] != sz[0] or scene_t.size.?[1] != sz[1]) continue;
        return t.name;
    }
    return null;
}

/// The `dof` stage in front of the glow stage or the tonemap, reading what that pass read (the scene, or the temporal
/// pass's image) and a single-sample depth (the one of a depth prepass the graph has, else a new prepass of its own
/// that runs with the stage) into a new `hdr_dof` target of the size of the picture, which that pass reads instead. Off
/// until `setDof`.
fn buildDof(b: *Builder) AddError!void {
    const h = b.h;
    const s = scene(h).ok;
    const g = &h.parsed.graph;
    const oi = findOpaque(h).?;
    const scene_t = g.targets[s.color];
    var depth_name = sharedDepth(g, oi);
    const consumer = s.exposure orelse s.glow orelse s.tone;
    const feed = inputAt(g.passes[consumer], if (consumer == s.tone) s.tone_slot else 0);
    const src = g.targets[targetIdx(g, feed).?];
    const out = try b.addTarget(.{ .name = "hdr_dof", .format = .rgba16f, .scale = src.scale, .size = src.size, .scaled = src.scaled, .note = "The scene with the depth of field of the camera applied (a copy of its input while it is off)." });
    const at = b.pIdx(g.passes[oi].name).?;
    if (depth_name == null) {
        depth_name = try b.addTarget(.{ .name = "depth_dof", .format = .depth, .scale = scene_t.scale, .size = scene_t.size, .scaled = scene_t.scaled, .clear = .{ 1, 0, 0, 0 }, .note = "A single-sample depth for the depth of field: the multisampled one cannot be read." });
        try b.insertPass(at, .{
            .name = dof_depth_name,
            .enabled = false,
            .note = "Depth again into the single-sample target for the dof stage. Switched on with it.",
            .kind = .{ .scene3d = .{ .stage = .depth_prepass, .depth = depth_name.? } },
        });
    }
    const cons_i = b.pIdx(g.passes[consumer].name).?;
    try b.rewire(cons_i, if (consumer == s.tone) s.tone_slot else 0, out);
    const reads = try b.a.dupe([]const u8, &.{ feed, depth_name.? });
    try b.insertPass(cons_i, .{
        .name = "dof",
        .enabled = false,
        .note = "Depth of field of the live camera (its dof settings): blur by distance, in HDR before the glow and the tonemap. Off: the pass copies the scene.",
        .kind = .{ .scene3d = .{ .stage = .dof, .color = out, .reads = reads } },
    });
}

/// The `exposure` stage in front of the glow stage (or the tonemap), reading what that pass read (the scene, or the
/// temporal pass's image) into a new `hdr_exposed` target of the same size that the pass reads instead. Off until
/// `setAutoExposure`.
fn buildExposure(b: *Builder) AddError!void {
    const h = b.h;
    const s = scene(h).ok;
    const g = &h.parsed.graph;
    const at_i = s.glow orelse s.tone;
    const slot: usize = if (s.glow != null) 0 else s.tone_slot;
    const feed = inputAt(g.passes[at_i], slot);
    const src = g.targets[targetIdx(g, feed).?];
    const out = try b.addTarget(.{ .name = "hdr_exposed", .format = .rgba16f, .scale = src.scale, .size = src.size, .scaled = src.scaled, .note = "The scene times the camera's exposure and the auto exposure (a copy of its input while they are off)." });
    const at = b.pIdx(g.passes[at_i].name).?;
    try b.rewire(at, slot, out);
    const reads = try b.a.dupe([]const u8, &.{feed});
    try b.insertPass(at, .{
        .name = "exposure",
        .enabled = false,
        .note = "Exposure of the camera (Camera3D.exposure) and auto exposure, in HDR before the glow and the tonemap. Off: the pass copies the scene.",
        .kind = .{ .scene3d = .{ .stage = .exposure, .color = out, .reads = reads } },
    });
}

fn colorSlot(p: schema.Pass) usize {
    if (p.kind == .scene3d) return 0;
    for (p.kind.fullscreen.inputs, 0..) |inp, i| if (std.mem.eql(u8, inp.slot, "color")) return i;
    return 0;
}

/// What the input `slot` of a pass reads: for a fullscreen pass its texture input, for the glow stage `reads[0]`.
fn inputAt(p: schema.Pass, slot: usize) []const u8 {
    if (p.kind == .scene3d) return p.kind.scene3d.reads[slot];
    return p.kind.fullscreen.inputs[slot].target;
}

fn buildRenderScale(b: *Builder) AddError!void {
    const h = b.h;
    const s = scene(h).ok;
    b.scaleSceneTargets(s.tone);
    try material(h, resample_material_name, resample_material);
    const old_out = b.passes.items[s.tone].kind.fullscreen.target;
    const mid = try b.addTarget(.{ .name = "ldr_scene", .scaled = s.fsr2 == null, .note = "The tonemapped scene at the render scale." });
    const tone = &b.passes.items[s.tone];
    tone.kind.fullscreen.target = mid;
    const inputs = try b.a.dupe(schema.TextureInput, &.{.{ .slot = "src", .target = mid }});
    try b.insertPass(s.tone + 1, .{
        .name = "resample",
        .enabled = false,
        .note = "Scene size to window size: a Lanczos filter down from a render scale above 1, bilinear with a contrast adaptive sharpen up from one below. Off: a bilinear copy.",
        .kind = .{ .fullscreen = .{ .material = resample_material_name, .inputs = inputs, .target = old_out } },
    });
}
