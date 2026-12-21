//! Compiles a `Graph` into a flat execution list for a number of outputs, and assigns the
//! render targets to a small set of images. Nothing here touches the GPU, so tests run headless.
//!
//! Every output (one camera view, one split-screen part) runs all passes in order. The steps of
//! output 0 come first. A target is one image per output, but images of equal size and format are
//! shared by targets whose lifetimes do not overlap. Consecutive steps that draw into the same
//! attachments without clearing share one GPU pass.
const std = @import("std");
const m = @import("../math.zig");
const prof = @import("../profiler.zig");
const schema = @import("schema.zig");
const fx = @import("effects.zig");

pub const max_outputs = 4;
pub const max_layers = 32;
pub const max_inputs = 8;
pub const max_blocks = 2;
pub const max_mrt = 2;
/// Targets a `scene3d` pass lists in `reads`.
pub const max_reads = 5;
pub const min_render_scale: f32 = 0.25;
pub const max_render_scale: f32 = 4;

pub const Diag = schema.Diag;
pub const Format = schema.Format;

/// Size of an image: relative to the pixel size of an output viewport, or fixed.
pub const SizeKey = struct {
    fixed: ?[2]u32 = null,
    scale: f32 = 1,
    /// Viewport size as a fraction of the window (0 when `fixed`).
    vp_w: f32 = 1,
    vp_h: f32 = 1,

    pub fn eql(a: SizeKey, b: SizeKey) bool {
        if (a.fixed != null or b.fixed != null) {
            const fa = a.fixed orelse return false;
            const fb = b.fixed orelse return false;
            return fa[0] == fb[0] and fa[1] == fb[1];
        }
        return a.scale == b.scale and a.vp_w == b.vp_w and a.vp_h == b.vp_h;
    }

    /// Pixel size for a window of `fb_w` x `fb_h`.
    pub fn pixels(k: SizeKey, fb_w: i32, fb_h: i32) [2]i32 {
        if (k.fixed) |f| return .{ @intCast(f[0]), @intCast(f[1]) };
        const w = viewportPx(k.vp_w, fb_w);
        const h = viewportPx(k.vp_h, fb_h);
        return .{ scaled(w, k.scale), scaled(h, k.scale) };
    }

    fn scaled(px: i32, s: f32) i32 {
        const v: i32 = @intFromFloat(@floor(@as(f32, @floatFromInt(px)) * s));
        return @max(1, v);
    }
};

pub fn viewportPx(frac: f32, total: i32) i32 {
    const v: i32 = @intFromFloat(@round(frac * @as(f32, @floatFromInt(total))));
    return @max(1, v);
}

/// One image of the pool.
pub const Slot = struct {
    size: SizeKey,
    format: Format,
    /// Requested samples per pixel (the renderer lowers it to what the backend supports).
    samples: u8 = 1,
    /// A compute pass writes the image (the output of FSR2), so it is also a storage image.
    storage: bool = false,
};

pub const AttachUse = struct {
    slot: u16,
    /// Clear colour when this step starts the pass and the target is first written this frame.
    clear: ?[4]f32 = null,
    /// The GPU pass this step starts ends with the resolve of this multisampled colour target
    /// into its single-sample image, which later passes read.
    resolve: bool = false,
};

pub const InputUse = struct {
    /// View slot in the shader.
    view: u8,
    slot: u16,
};

pub const CanvasStep = struct {
    /// Index into `Plan.canvas_ids`: layer * max_outputs + output (0 for shared layers).
    canvas: u16,
    layer_bit: u32,
    space: schema.Space,
    n_targets: u8,
    targets: [max_mrt]AttachUse,
};

/// Whether a camera with `mask` shows the layer of this canvas step.
pub fn visible(cs: CanvasStep, mask: u32) bool {
    return cs.layer_bit & mask != 0;
}

pub const LightsStep = struct {
    target: AttachUse,
    soft: bool = false,
    /// Image slots the soft pass samples: the lit mask target and the normal target.
    lit: ?u16 = null,
    normal: ?u16 = null,
};

pub const FullscreenStep = struct {
    effect: u16,
    /// The effect keeps an image of its result for the next frame (`EffectDesc.usesHistory`). Such a step is
    /// its own GPU pass.
    history: bool = false,
    /// The effect is FSR2 (`EffectDesc.fsr2`): a chain of compute passes, or a resample of `color` when
    /// `Plan.fsr2_fallback` is set. Not a draw, so it is its own GPU pass.
    fsr2: bool = false,
    blend: fx.BlendMode,
    target: AttachUse,
    n_inputs: u8,
    inputs: [max_inputs]InputUse,
};

pub const none_effect: u16 = 0xffff;

/// A pass of the 3D renderer (`r3d`). The meshes, lights and views of the frame come from there.
pub const Scene3DStep = struct {
    stage: schema.Stage3D,
    color: ?AttachUse = null,
    depth: ?AttachUse = null,
    n_reads: u8 = 0,
    /// Image slots of the targets the pass samples (shadow maps, the ambient occlusion map, the indirect light).
    reads: [max_reads]u16 = @splat(0),
    /// Registry index of the material for static and for skinned meshes, or `none_effect`.
    material: u16 = none_effect,
    skinned_material: u16 = none_effect,
};

pub const PresentStep = struct {
    effect: u16,
    blend: fx.BlendMode,
    n_inputs: u8,
    inputs: [max_inputs]InputUse,
    /// Canvas ids drawn on top.
    n_overlay: u8,
    overlay: [4]u16,
    first: bool,
    last: bool,
    /// The effect is SMAA (`EffectDesc.smaa`): the edge and weight passes run before this one draws.
    smaa: bool = false,
};

pub const Step = struct {
    output: u8,
    /// Index in `Graph.passes`.
    pass: u16,
    zone: u16,
    /// This step starts a GPU pass / ends it. Offscreen steps only; a present step is its own pass.
    begin: bool = true,
    end: bool = true,
    data: Data,

    pub const Data = union(enum) {
        scene3d: Scene3DStep,
        canvas: CanvasStep,
        lights: LightsStep,
        fullscreen: FullscreenStep,
        present: PresentStep,
    };
};

/// The values of one uniform block of a pass (what the game sets), as raw floats.
pub const BlockValues = struct {
    effect_block: u8,
    data: []align(16) u8,
};

pub const PassInfo = struct {
    name: []const u8,
    effect: ?u16,
    blocks: []BlockValues,
};

/// Where a target of the graph lives for the viewer (output 0): the image of the pool it is in,
/// and the step after which its content is final until the image is reused.
pub const TargetInfo = struct {
    name: []const u8,
    format: Format,
    samples: u8 = 1,
    /// Index in `Plan.slots`; null when no pass uses the target.
    slot: ?u16,
    last_write: u32,
};

pub const UniformDecl = struct {
    /// "<pass>.<field>".
    name: []const u8,
    pass: u16,
    block: u8,
    field: u8,
};

pub const Plan = struct {
    arena: std.heap.ArenaAllocator,
    steps: []Step,
    slots: []Slot,
    passes: []PassInfo,
    uniforms: []UniformDecl,
    targets: []TargetInfo,
    layers: []const schema.Layer,
    /// Canvas ids that some step draws. Index = layer * max_outputs + output.
    canvas_used: [max_layers * max_outputs]bool,
    outputs: u8,
    viewports: [max_outputs]m.Rect,
    /// The first enabled step of output 0 whose effect keeps a history (temporal antialiasing) or is FSR2
    /// that can run: the pass that wants the jittered projection. Without an enabled one, the first
    /// such step.
    history_step: ?u32 = null,
    /// What the graph allows but does not recommend, in words, for the log and the panel.
    warnings: []const []const u8 = &.{},
    /// The factor the `scaled` targets were sized with: the graph's `render_scale`, or the one of the
    /// `quality` of an enabled `fsr2` pass.
    render_scale: f32 = 1,
    /// An enabled `fsr2` pass could not run because the context has no compute shaders: it resamples
    /// its `color` input instead, and the scene is not jittered.
    fsr2_fallback: bool = false,

    pub fn deinit(p: *Plan) void {
        p.arena.deinit();
    }

    pub fn layerIndex(p: *const Plan, name: []const u8) ?u8 {
        for (p.layers, 0..) |l, i| if (std.mem.eql(u8, l.name, name)) return @intCast(i);
        return null;
    }

    pub const SetError = error{ UnknownUniform, WrongSize };

    /// Sets a user field by "<pass>.<field>". `vals` has the field's float count.
    pub fn setUniform(p: *Plan, reg: []const fx.EffectDesc, name: []const u8, vals: []const f32) SetError!void {
        for (p.uniforms) |u| {
            if (!std.mem.eql(u8, u.name, name)) continue;
            const pi = p.passes[u.pass];
            const f = reg[pi.effect.?].blocks[pi.blocks[u.block].effect_block].fields[u.field];
            if (vals.len != f.count) return error.WrongSize;
            const dst = pi.blocks[u.block].data;
            for (vals, 0..) |v, i| {
                const at = f.offset + i * 4;
                const x = v * f.scale;
                @memcpy(dst[at..][0..4], std.mem.asBytes(&x));
            }
            return;
        }
        return error.UnknownUniform;
    }

    /// Reads a user field back (what `setUniform` or the graph put there, before the scale).
    pub fn getUniform(p: *const Plan, reg: []const fx.EffectDesc, name: []const u8, out: *[4]f32) ?u8 {
        for (p.uniforms) |u| {
            if (!std.mem.eql(u8, u.name, name)) continue;
            const pi = p.passes[u.pass];
            const f = reg[pi.effect.?].blocks[pi.blocks[u.block].effect_block].fields[u.field];
            const src = pi.blocks[u.block].data;
            for (0..f.count) |i| {
                var x: f32 = 0;
                @memcpy(std.mem.asBytes(&x), src[f.offset + i * 4 ..][0..4]);
                out[i] = if (f.scale != 0) x / f.scale else x;
            }
            return f.count;
        }
        return null;
    }

    /// Copies user values of `old` into this plan for every uniform with the same name and size.
    pub fn inheritUniforms(p: *Plan, reg: []const fx.EffectDesc, old: *const Plan) void {
        p.inheritUniformsExcept(reg, old, &.{});
    }

    /// Like `inheritUniforms`, but the passes that use one of the effects `fresh` keep the values
    /// they were compiled with (their defaults and the graph's constants).
    pub fn inheritUniformsExcept(p: *Plan, reg: []const fx.EffectDesc, old: *const Plan, fresh: []const u16) void {
        var tmp: [4]f32 = undefined;
        for (p.uniforms) |u| {
            if (std.mem.indexOfScalar(u16, fresh, p.passes[u.pass].effect.?) != null) continue;
            const n = old.getUniform(reg, u.name, &tmp) orelse continue;
            p.setUniform(reg, u.name, tmp[0..n]) catch {};
        }
    }
};

pub const Options = struct {
    /// Share images between targets with disjoint lifetimes.
    alias: bool = true,
    /// Merge consecutive steps with the same attachments into one GPU pass.
    merge: bool = true,
    /// The context has compute shaders, which `fsr2` needs. Null takes `has_compute`.
    compute: ?bool = null,
};

/// What the graphics context can do, set by `gfx` once the device exists: whether compute shaders and
/// enough storage images are there. Plans are made for it unless `Options.compute` says otherwise.
pub var has_compute: bool = true;

/// The largest sample count the graphics device multisamples, set by `gfx` once the device exists.
pub var max_samples: u8 = 8;

/// The render scale a graph's enabled `fsr2` passes ask for with `quality`, or null when none does.
pub fn fsr2Scale(graph: *const schema.Graph, reg: []const fx.EffectDesc) ?f32 {
    for (graph.passes) |p| {
        if (!p.enabled or p.kind != .fullscreen) continue;
        const fp = p.kind.fullscreen;
        const e = find(fx.EffectDesc, reg, schema.effectRef(fp.effect, fp.material)) orelse continue;
        if (!reg[e].fsr2) continue;
        var q: f32 = 0;
        for (reg[e].blocks) |b| for (b.fields) |f| {
            if (std.mem.eql(u8, f.name, "quality")) q = f.default[0];
        };
        for (fp.set) |k| if (std.mem.eql(u8, k.name, "quality") and k.value.len == 1) {
            q = k.value[0];
        };
        if (fx.fsr2Ratio(fx.fsr2QualityOf(q))) |ratio| return 1.0 / ratio;
    }
    return null;
}

const Err = error{ InvalidGraph, OutOfMemory };

fn find(comptime T: type, items: []const T, name: []const u8) ?usize {
    for (items, 0..) |it, i| if (std.mem.eql(u8, it.name, name)) return i;
    return null;
}

fn names(comptime T: type, items: []const T, d: *Diag) void {
    d.print(" (known:", .{});
    for (items) |it| d.print(" {s}", .{it.name});
    d.print(")", .{});
}

fn namesOfStrings(items: []const []const u8, d: *Diag) void {
    d.print(" (known:", .{});
    for (items) |it| d.print(" {s}", .{it});
    d.print(")", .{});
}

const Use = struct { first: u32 = std.math.maxInt(u32), last: u32 = 0, last_write: u32 = 0, written: bool = false, read: bool = false };

pub fn validSamples(n: u8) bool {
    return n == 1 or n == 2 or n == 4 or n == 8;
}

/// Validates `graph` against `reg` and builds the plan for the given output viewports.
pub fn compile(
    gpa: std.mem.Allocator,
    file: []const u8,
    graph: *const schema.Graph,
    reg: []const fx.EffectDesc,
    viewports: []const m.Rect,
    diag: *Diag,
    opt: Options,
) Err!Plan {
    const n_out: usize = viewports.len;
    if (n_out == 0 or n_out > max_outputs) {
        diag.print("{s}: {d} outputs, the engine runs 1 to {d}\n", .{ file, n_out, max_outputs });
        return error.InvalidGraph;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var ok = true;

    // Layers, targets, pass names.
    if (graph.layers.len > max_layers) {
        diag.print("{s}: layers: {d} layers, at most {d} (one bit each in View.layer_mask)\n", .{ file, graph.layers.len, max_layers });
        ok = false;
    }
    for (graph.layers, 0..) |l, i| {
        if (find(schema.Layer, graph.layers[0..i], l.name) != null) {
            diag.print("{s}: layers[{d}]: duplicate layer '{s}'\n", .{ file, i, l.name });
            ok = false;
        }
    }
    if (!(graph.render_scale >= min_render_scale and graph.render_scale <= max_render_scale)) {
        diag.print("{s}: render_scale must be between {d} and {d}, got {d}\n", .{ file, min_render_scale, max_render_scale, graph.render_scale });
        ok = false;
    }
    const rscale = fsr2Scale(graph, reg) orelse graph.render_scale;
    const compute = opt.compute orelse has_compute;
    for (graph.targets, 0..) |t, i| {
        if (t.scaled and t.size != null) {
            diag.print("{s}: targets[{d}] '{s}': 'scaled' follows the output's size, not a fixed 'size'\n", .{ file, i, t.name });
            ok = false;
        }
        if (find(schema.Target, graph.targets[0..i], t.name) != null) {
            diag.print("{s}: targets[{d}]: duplicate target '{s}'\n", .{ file, i, t.name });
            ok = false;
        }
        if (t.size == null and !(t.scale > 0)) {
            diag.print("{s}: targets[{d}] '{s}': scale must be above 0\n", .{ file, i, t.name });
            ok = false;
        }
        if (t.size) |s| if (s[0] == 0 or s[1] == 0) {
            diag.print("{s}: targets[{d}] '{s}': size must not be 0\n", .{ file, i, t.name });
            ok = false;
        };
        if (!validSamples(t.samples)) {
            diag.print("{s}: targets[{d}] '{s}': samples must be 1, 2, 4 or 8, got {d}\n", .{ file, i, t.name, t.samples });
            ok = false;
        }
    }
    for (graph.passes, 0..) |p, i| {
        if (find(schema.Pass, graph.passes[0..i], p.name) != null) {
            diag.print("{s}: passes[{d}]: duplicate pass name '{s}'\n", .{ file, i, p.name });
            ok = false;
        }
    }
    if (graph.passes.len == 0 or graph.passes[graph.passes.len - 1].kind != .present) {
        diag.print("{s}: passes: the last pass must be a 'present' pass\n", .{file});
        ok = false;
    }
    for (graph.passes, 0..) |p, i| {
        if (p.kind == .present and i + 1 != graph.passes.len) {
            diag.print("{s}: passes[{d}] '{s}': only the last pass can be 'present'\n", .{ file, i, p.name });
            ok = false;
        }
    }

    // Per-pass checks and the per-target access order (one output; every output runs the same).
    const nt = graph.targets.len;
    const tgt_written = try gpa.alloc(bool, nt);
    defer gpa.free(tgt_written);
    @memset(tgt_written, false);
    const tgt_read = try gpa.alloc(bool, nt);
    defer gpa.free(tgt_read);
    @memset(tgt_read, false);
    const tgt_velocity = try gpa.alloc(bool, nt);
    defer gpa.free(tgt_velocity);
    @memset(tgt_velocity, false);
    const tgt_storage = try gpa.alloc(bool, nt);
    defer gpa.free(tgt_storage);
    @memset(tgt_storage, false);

    const P = struct {
        file: []const u8,
        graph: *const schema.Graph,
        diag: *Diag,
        ok: *bool,
        written: []bool,
        read: []bool,
        /// Targets a velocity stage writes.
        velocity: []bool,
        /// Targets an `fsr2` pass writes.
        storage: []bool,
        /// The factor the `scaled` targets are sized with.
        rscale: f32,
        i: usize,
        name: []const u8,

        fn bad(c: @This(), comptime fmt: []const u8, args: anytype) void {
            c.diag.print("{s}: passes[{d}] '{s}': " ++ fmt ++ "\n", .{ c.file, c.i, c.name } ++ args);
            c.ok.* = false;
        }

        fn target(c: @This(), what: []const u8, name: []const u8) ?usize {
            if (find(schema.Target, c.graph.targets, name)) |t| return t;
            c.diag.print("{s}: passes[{d}] '{s}': {s} '{s}': unknown target", .{ c.file, c.i, c.name, what, name });
            names(schema.Target, c.graph.targets, c.diag);
            c.diag.print("\n", .{});
            c.ok.* = false;
            return null;
        }

        fn write(c: @This(), t: usize, partial: bool) void {
            if (c.read[t] and c.graph.targets[t].samples > 1) c.bad("target '{s}' is multisampled and an earlier pass already read it: it is resolved once, after the last pass that draws into it", .{c.graph.targets[t].name});
            if (!c.written[t]) {
                if (partial and c.graph.targets[t].clear == null) c.bad("target '{s}' is first drawn into by a pass that does not cover every pixel, so it needs a 'clear' colour", .{c.graph.targets[t].name});
                c.written[t] = true;
            }
        }

        /// A mesh material by name; `what` says which field of the pass it is.
        fn meshMaterial(c: @This(), reg_: []const fx.EffectDesc, what: []const u8, name: []const u8) ?u16 {
            if (name.len == 0) {
                c.bad("needs a '{s}'", .{what});
                return null;
            }
            for (reg_, 0..) |e, i| if (std.mem.eql(u8, e.name, name)) {
                if (e.kind != .mesh_static and e.kind != .mesh_skinned) {
                    c.bad("{s} '{s}' is not a mesh material (its layout must be .static_mesh or .skinned_mesh)", .{ what, name });
                    return null;
                }
                const want_skinned = std.mem.eql(u8, what, "skinned_material");
                if ((e.kind == .mesh_skinned) != want_skinned) {
                    c.bad("{s} '{s}' has the wrong layout (use {s})", .{ what, name, if (want_skinned) ".skinned_mesh" else ".static_mesh" });
                    return null;
                }
                return @intCast(i);
            };
            c.diag.print("{s}: passes[{d}] '{s}': unknown material '{s}'\n", .{ c.file, c.i, c.name, name });
            c.ok.* = false;
            return null;
        }

        fn samples(c: @This(), t: usize) u8 {
            return c.graph.targets[t].samples;
        }

        /// A pass that draws geometry may write a multisampled target; the others may not.
        fn noMsaaWrite(c: @This(), t: usize, what: []const u8) void {
            if (c.samples(t) > 1) c.bad("{s} '{s}' has {d} samples, but this kind of pass cannot draw into a multisampled target (only canvas and scene3d passes can)", .{ what, c.graph.targets[t].name, c.samples(t) });
        }

        /// A multisampled colour target is read through its resolve; depth cannot be resolved.
        fn readable(c: @This(), t: usize, what: []const u8) void {
            const tg = c.graph.targets[t];
            if (tg.samples > 1 and tg.format == .depth) c.bad("{s} '{s}' is a multisampled depth target ({d} samples), which cannot be read: sokol cannot resolve depth. Give the pass a single-sample depth target written by its own depth_prepass", .{ what, tg.name, tg.samples });
        }

        fn depthTarget(c: @This(), what: []const u8, name: []const u8) ?usize {
            if (name.len == 0) {
                c.bad("needs a '{s}' target", .{what});
                return null;
            }
            const t = c.target(what, name) orelse return null;
            if (c.graph.targets[t].format != .depth) {
                c.bad("{s} '{s}' must have format .depth", .{ what, name });
                return null;
            }
            return t;
        }

        fn colorTarget(c: @This(), name: []const u8) ?usize {
            if (name.len == 0) {
                c.bad("needs a 'color' target", .{});
                return null;
            }
            const t = c.target("color", name) orelse return null;
            if (c.graph.targets[t].format == .depth) {
                c.bad("color '{s}' must not have format .depth", .{name});
                return null;
            }
            return t;
        }

        fn effectOf(c: @This(), reg_: []const fx.EffectDesc, effect_name: []const u8, material: []const u8) ?u16 {
            if (effect_name.len > 0 and material.len > 0) {
                c.bad("give either 'effect' or 'material', not both", .{});
                return null;
            }
            if (effect_name.len == 0 and material.len == 0) {
                c.bad("needs an 'effect' or a 'material'", .{});
                return null;
            }
            return c.effect(reg_, schema.effectRef(effect_name, material));
        }

        fn effect(c: @This(), reg_: []const fx.EffectDesc, name: []const u8) ?u16 {
            for (reg_, 0..) |e, i| if (std.mem.eql(u8, e.name, name)) {
                if (e.kind != .fullscreen) {
                    c.bad("effect '{s}' draws inside a canvas (Canvas.effect), not as a pass", .{name});
                    return null;
                }
                return @intCast(i);
            };
            c.diag.print("{s}: passes[{d}] '{s}': unknown effect '{s}' (known:", .{ c.file, c.i, c.name, name });
            for (reg_) |e| if (e.kind == .fullscreen) c.diag.print(" {s}", .{e.name});
            c.diag.print(")\n", .{});
            c.ok.* = false;
            return null;
        }

        fn inputs(c: @This(), reg_: []const fx.EffectDesc, e: u16, ins: []const schema.TextureInput, out_target: ?usize) void {
            const ed = reg_[e];
            if (ins.len > max_inputs) c.bad("{d} inputs, at most {d}", .{ ins.len, max_inputs });
            for (ins) |inp| {
                var slot_ok = false;
                for (ed.textures) |ts| if (std.mem.eql(u8, ts.name, inp.slot)) {
                    slot_ok = true;
                    if (ts.fixed.len > 0) c.bad("texture slot '{s}' of '{s}' is an image file ({s}), not an input", .{ inp.slot, ed.name, ts.fixed });
                    if (ts.history) c.bad("texture slot '{s}' of '{s}' is the pass's own history, not an input", .{ inp.slot, ed.name });
                    if (ts.owned) c.bad("texture slot '{s}' of '{s}' is an image the engine makes, not an input", .{ inp.slot, ed.name });
                };
                if (!slot_ok) {
                    c.diag.print("{s}: passes[{d}] '{s}': effect '{s}' has no texture slot '{s}' (slots:", .{ c.file, c.i, c.name, ed.name, inp.slot });
                    for (ed.textures) |ts| c.diag.print(" {s}", .{ts.name});
                    c.diag.print(")\n", .{});
                    c.ok.* = false;
                }
                if (c.target("input", inp.target)) |t| {
                    c.readable(t, "input");
                    c.read[t] = true;
                    if (!c.written[t]) c.bad("input '{s}' reads target '{s}' before any pass writes it", .{ inp.slot, inp.target });
                    if (out_target != null and out_target.? == t) c.bad("input '{s}' reads target '{s}', which the pass also draws into", .{ inp.slot, inp.target });
                }
            }
            for (ed.textures) |ts| {
                if (ts.fixed.len > 0 or ts.history or ts.owned) continue;
                var given = false;
                for (ins) |inp| if (std.mem.eql(u8, ts.name, inp.slot)) {
                    given = true;
                };
                if (!given) c.bad("effect '{s}' needs an input for slot '{s}'", .{ ed.name, ts.name });
            }
        }

        /// The `ssr` stage: `reads` is the lit scene (rgba16f) and optionally the ambient occlusion map (r8),
        /// `color` a single-sample rgba16f target of the scene's size.
        fn ssrStage(c: @This(), sp: schema.Scene3DPass, color_t: ?usize, vp0: m.Rect) void {
            if (sp.reads.len == 0 or sp.reads.len > 2) {
                c.bad("stage ssr reads the lit scene colour and optionally the ambient occlusion map: 'reads' needs 1 or 2 targets, got {d}", .{sp.reads.len});
                return;
            }
            const out = color_t orelse return;
            const ot = c.graph.targets[out];
            if (ot.format != .rgba16f or ot.samples > 1) c.bad("stage ssr: color '{s}' must be a single-sample .rgba16f target", .{sp.color});
            for (sp.reads, 0..) |rn, k| {
                const t = find(schema.Target, c.graph.targets, rn) orelse continue;
                const tg = c.graph.targets[t];
                if (t == out) c.bad("stage ssr: reads target '{s}', which it also writes", .{rn});
                if (k == 0) {
                    if (tg.format != .rgba16f) c.bad("stage ssr: reads[0] '{s}' is the lit scene and must be an .rgba16f target", .{rn});
                    if (!targetKey(tg, vp0, c.rscale).eql(targetKey(ot, vp0, c.rscale))) c.bad("stage ssr: color '{s}' and the scene '{s}' differ in size", .{ sp.color, rn });
                } else if (tg.format != .r8 or tg.samples > 1) c.bad("stage ssr: reads[1] '{s}' is the ambient occlusion map and must be a single-sample .r8 target", .{rn});
            }
        }

        /// The `glow` and `exposure` stages: `reads[0]` is the HDR scene (rgba16f, resolved if multisampled), `color` a single-sample
        /// rgba16f target of its size.
        fn glowStage(c: @This(), sp: schema.Scene3DPass, color_t: ?usize, vp0: m.Rect) void {
            if (sp.reads.len != 1) {
                c.bad("stage {s} reads the HDR scene colour: 'reads' needs 1 target, got {d}", .{ @tagName(sp.stage), sp.reads.len });
                return;
            }
            const out = color_t orelse return;
            const ot = c.graph.targets[out];
            if (ot.format != .rgba16f or ot.samples > 1) c.bad("stage {s}: color '{s}' must be a single-sample .rgba16f target", .{ @tagName(sp.stage), sp.color });
            const t = find(schema.Target, c.graph.targets, sp.reads[0]) orelse return;
            const tg = c.graph.targets[t];
            if (t == out) c.bad("stage {s}: reads target '{s}', which it also writes", .{ @tagName(sp.stage), sp.reads[0] });
            if (tg.format != .rgba16f) c.bad("stage {s}: reads[0] '{s}' is the HDR scene and must be an .rgba16f target", .{ @tagName(sp.stage), sp.reads[0] });
            if (!targetKey(tg, vp0, c.rscale).eql(targetKey(ot, vp0, c.rscale))) c.bad("stage {s}: color '{s}' and the scene '{s}' differ in size", .{ @tagName(sp.stage), sp.color, sp.reads[0] });
        }

        /// The `dof` stage: `reads[0]` is the HDR scene (rgba16f, resolved if multisampled), `reads[1]` a single-sample
        /// depth target (its size may differ from the scene's: it is read by position), `color` a single-sample
        /// rgba16f target of the size of the scene.
        fn dofStage(c: @This(), sp: schema.Scene3DPass, color_t: ?usize, vp0: m.Rect) void {
            if (sp.reads.len != 2) {
                c.bad("stage dof reads the HDR scene colour and a depth: 'reads' needs 2 targets, got {d}", .{sp.reads.len});
                return;
            }
            const out = color_t orelse return;
            const ot = c.graph.targets[out];
            if (ot.format != .rgba16f or ot.samples > 1) c.bad("stage dof: color '{s}' must be a single-sample .rgba16f target", .{sp.color});
            for (sp.reads, 0..) |rn, k| {
                const t = find(schema.Target, c.graph.targets, rn) orelse continue;
                const tg = c.graph.targets[t];
                if (t == out) c.bad("stage dof: reads target '{s}', which it also writes", .{rn});
                if (k == 0) {
                    if (tg.format != .rgba16f) c.bad("stage dof: reads[0] '{s}' is the HDR scene and must be an .rgba16f target", .{rn});
                    if (!targetKey(tg, vp0, c.rscale).eql(targetKey(ot, vp0, c.rscale))) c.bad("stage dof: color '{s}' and the scene '{s}' differ in size", .{ sp.color, rn });
                } else if (tg.format != .depth or tg.samples > 1) c.bad("stage dof: reads[1] '{s}' must be a single-sample .depth target a depth_prepass wrote (a multisampled depth cannot be read)", .{rn});
            }
        }

        /// The `ssil` stage: `reads[0]` is a single-sample depth target, `reads[1]` the lit scene (rgba16f) as
        /// the last frame left it, `color` a single-sample rgba16f target. All three have the size of the scene.
        fn ssilStage(c: @This(), sp: schema.Scene3DPass, color_t: ?usize, vp0: m.Rect) void {
            if (sp.reads.len != 2) {
                c.bad("stage ssil reads the depth and the lit scene colour: 'reads' needs 2 targets, got {d}", .{sp.reads.len});
                return;
            }
            const out = color_t orelse return;
            const ot = c.graph.targets[out];
            if (ot.format != .rgba16f or ot.samples > 1) c.bad("stage ssil: color '{s}' must be a single-sample .rgba16f target", .{sp.color});
            for (sp.reads, 0..) |rn, k| {
                const t = find(schema.Target, c.graph.targets, rn) orelse continue;
                const tg = c.graph.targets[t];
                if (t == out) c.bad("stage ssil: reads target '{s}', which it also writes", .{rn});
                if (!targetKey(tg, vp0, c.rscale).eql(targetKey(ot, vp0, c.rscale))) c.bad("stage ssil: color '{s}' and '{s}' differ in size", .{ sp.color, rn });
                if (k == 0) {
                    if (tg.format != .depth or tg.samples > 1) c.bad("stage ssil: reads[0] '{s}' must be a single-sample .depth target a depth_prepass wrote (a multisampled depth cannot be read)", .{rn});
                } else if (tg.format != .rgba16f) c.bad("stage ssil: reads[1] '{s}' is the lit scene and must be an .rgba16f target", .{rn});
            }
        }

        /// A pass that keeps a history (temporal antialiasing) reads `color`, `velocity` and `depth` at the
        /// size of its target, which is as large as `color` and holds the same format.
        fn historyPass(c: @This(), ins: []const schema.TextureInput, out_t: ?usize, vp0: m.Rect) void {
            const ot = out_t orelse return;
            const tg = c.graph.targets[ot];
            if (tg.format != .rgba16f and tg.format != .rgba32f) c.bad("target '{s}' keeps a history and must be a float colour format (.rgba16f or .rgba32f), got .{s}", .{ tg.name, @tagName(tg.format) });
            const key = targetKey(tg, vp0, c.rscale);
            for (ins) |inp| {
                const ti = find(schema.Target, c.graph.targets, inp.target) orelse continue;
                const it = c.graph.targets[ti];
                if (!targetKey(it, vp0, c.rscale).eql(key)) c.bad("input '{s}' (target '{s}') must have the size of the target '{s}': give them the same 'scale', and 'scaled' on all or none", .{ inp.slot, it.name, tg.name });
                if (std.mem.eql(u8, inp.slot, "color") and it.format != tg.format) c.bad("input 'color' (target '{s}') must have the format of the target '{s}' (.{s})", .{ it.name, tg.name, @tagName(tg.format) });
                if (std.mem.eql(u8, inp.slot, "velocity")) {
                    if (it.format != .rg16f or !c.velocity[ti]) c.bad("input 'velocity' (target '{s}') must be an .rg16f target written by a scene3d pass with stage .velocity before this pass", .{it.name});
                }
                if (std.mem.eql(u8, inp.slot, "depth")) {
                    if (it.format != .depth) c.bad("input 'depth' (target '{s}') must have format .depth", .{it.name});
                    if (it.samples > 1) c.bad("input 'depth' (target '{s}') is multisampled: give the velocity stage a single-sample depth target and read that", .{it.name});
                }
            }
        }

        /// An FSR2 pass reads `color` (a float colour target), `velocity` and `depth` at the size of the scene
        /// and writes an `rgba16f` target at the size of the output, which is not smaller than the scene.
        fn fsr2Pass(c: @This(), ins: []const schema.TextureInput, out_t: ?usize, vp0: m.Rect) void {
            const ot = out_t orelse return;
            const tg = c.graph.targets[ot];
            if (tg.format != .rgba16f) c.bad("target '{s}' is written by FSR2 and must be .rgba16f, got .{s}", .{ tg.name, @tagName(tg.format) });
            if (tg.samples > 1) c.bad("target '{s}' is written by FSR2 and cannot be multisampled", .{tg.name});
            c.storage[ot] = true;
            var scene: ?SizeKey = null;
            var scene_name: []const u8 = "";
            for (ins) |inp| {
                const ti = find(schema.Target, c.graph.targets, inp.target) orelse continue;
                const it = c.graph.targets[ti];
                const key = targetKey(it, vp0, c.rscale);
                if (scene) |sk| {
                    if (!sk.eql(key)) c.bad("input '{s}' (target '{s}') must have the size of target '{s}': 'color', 'velocity' and 'depth' are all the size of the scene", .{ inp.slot, it.name, scene_name });
                } else {
                    scene = key;
                    scene_name = it.name;
                }
                if (std.mem.eql(u8, inp.slot, "color") and it.format != .rgba16f and it.format != .rgba32f) c.bad("input 'color' (target '{s}') must be a float colour format (.rgba16f or .rgba32f), got .{s}", .{ it.name, @tagName(it.format) });
                if (std.mem.eql(u8, inp.slot, "velocity")) {
                    if (it.format != .rg16f or !c.velocity[ti]) c.bad("input 'velocity' (target '{s}') must be an .rg16f target written by a scene3d pass with stage .velocity before this pass", .{it.name});
                }
                if (std.mem.eql(u8, inp.slot, "depth")) {
                    if (it.format != .depth) c.bad("input 'depth' (target '{s}') must have format .depth", .{it.name});
                    if (it.samples > 1) c.bad("input 'depth' (target '{s}') is multisampled: give the velocity stage a single-sample depth target and read that", .{it.name});
                }
            }
            const out = targetKey(tg, vp0, c.rscale);
            if (scene) |sk| if (sk.fixed == null and out.fixed == null and sk.vp_w == out.vp_w and sk.vp_h == out.vp_h and sk.scale > out.scale) {
                c.bad("the scene (target '{s}') is larger than the target '{s}': FSR2 only upscales", .{ scene_name, tg.name });
            };
        }

        /// An SMAA pass reads `src`, a single-sample tonemapped `rgba8` image of the output's size: the
        /// edge detection compares display values, and the blend moves pixels by whole pixels of the output.
        fn smaaPass(c: @This(), ins: []const schema.TextureInput, vp0: m.Rect) void {
            const window = SizeKey{ .scale = 1, .vp_w = vp0.size.x, .vp_h = vp0.size.y };
            for (ins) |inp| {
                const ti = find(schema.Target, c.graph.targets, inp.target) orelse continue;
                const it = c.graph.targets[ti];
                if (it.samples > 1) c.bad("input '{s}' (target '{s}') is multisampled ({d} samples): SMAA needs a single-sample image. Tonemap into a single-sample target and read that", .{ inp.slot, it.name, it.samples });
                if (it.format != .rgba8) c.bad("input '{s}' (target '{s}') is .{s}: SMAA works on the tonemapped image, an .rgba8 target", .{ inp.slot, it.name, @tagName(it.format) });
                if (!targetKey(it, vp0, c.rscale).eql(window)) c.bad("input '{s}' (target '{s}') is not the size of the output: SMAA blends pixels of the image it shows. Resample to the window's size first, or give the target scale 1 without 'scaled'", .{ inp.slot, it.name });
            }
        }

        fn constants(c: @This(), reg_: []const fx.EffectDesc, e: u16, set: []const schema.Constant) void {
            for (set) |k| {
                var found = false;
                for (reg_[e].blocks) |b| for (b.fields) |f| {
                    if (!std.mem.eql(u8, f.name, k.name)) continue;
                    found = true;
                    if (f.kind != .user and f.kind != .per_texel) {
                        c.bad("field '{s}' is filled by the engine and cannot be set", .{k.name});
                    } else if (f.count != k.value.len) {
                        c.bad("field '{s}' takes {d} numbers, got {d}", .{ k.name, f.count, k.value.len });
                    }
                };
                if (!found) {
                    c.diag.print("{s}: passes[{d}] '{s}': effect '{s}' has no field '{s}' (fields:", .{ c.file, c.i, c.name, reg_[e].name, k.name });
                    for (reg_[e].blocks) |b| for (b.fields) |f| if (f.kind == .user or f.kind == .per_texel) c.diag.print(" {s}", .{f.name});
                    c.diag.print(")\n", .{});
                    c.ok.* = false;
                }
            }
        }
    };

    for (graph.passes, 0..) |p, i| {
        const c = P{ .file = file, .graph = graph, .diag = diag, .ok = &ok, .written = tgt_written, .read = tgt_read, .velocity = tgt_velocity, .storage = tgt_storage, .rscale = rscale, .i = i, .name = p.name };
        switch (p.kind) {
            .scene3d => |sp| {
                const needs_color = sp.stage == .opaque_pass or sp.stage == .transparent_pass or sp.stage == .sky or sp.stage == .particles or sp.stage == .velocity or sp.stage == .ssr or sp.stage == .ssil or sp.stage == .glow or sp.stage == .dof or sp.stage == .exposure;
                const needs_material = sp.stage == .opaque_pass or sp.stage == .transparent_pass;
                const needs_depth = sp.stage != .light_binning and sp.stage != .volumetric_fog and sp.stage != .ssr and sp.stage != .ssil and sp.stage != .sdfgi and sp.stage != .glow and sp.stage != .dof and sp.stage != .exposure;
                if (!needs_color and sp.color.len > 0) c.bad("stage {s} draws no colour: remove 'color'", .{@tagName(sp.stage)});
                if (!needs_depth and sp.depth.len > 0) c.bad("stage {s} draws no depth: remove 'depth'", .{@tagName(sp.stage)});
                if (sp.reads.len > max_reads) c.bad("at most {d} 'reads'", .{max_reads});
                var colour_reads: u32 = 0;
                var ssil_reads: u32 = 0;
                for (sp.reads, 0..) |rn, k| {
                    const t = c.target("read", rn) orelse continue;
                    // The lit scene of the ssil stage is the last frame's: a later pass writes it.
                    if (sp.stage == .ssil and k == 1) continue;
                    if (!tgt_written[t]) c.bad("reads target '{s}' before any pass writes it", .{rn});
                    c.readable(t, "read");
                    tgt_read[t] = true;
                    if (sp.stage == .particles and (graph.targets[t].format != .depth or graph.targets[t].samples > 1)) c.bad("stage particles reads a single-sample depth target for its soft edges: read '{s}' is not one", .{rn});
                    if (sp.stage == .volumetric_fog and graph.targets[t].format != .depth) c.bad("stage volumetric_fog reads shadow maps: read '{s}' must be a depth target", .{rn});
                    if (needs_material and graph.targets[t].format != .depth) {
                        if (graph.targets[t].format != .r8 and graph.targets[t].format != .rgba16f) c.bad("read '{s}' is a colour target with format {s}: a mesh pass takes an r8 target as its ambient occlusion map and an rgba16f target as the indirect light of an ssil stage", .{ rn, @tagName(graph.targets[t].format) });
                        if (graph.targets[t].samples > 1) c.bad("read '{s}' is the ambient occlusion map or the indirect light and cannot be multisampled", .{rn});
                        if (graph.targets[t].format == .rgba16f) ssil_reads += 1 else colour_reads += 1;
                    }
                }
                if (colour_reads > 1) c.bad("at most one ambient occlusion map (an r8 target) in 'reads'", .{});
                if (ssil_reads > 1) c.bad("at most one indirect light map (an rgba16f target an ssil stage wrote) in 'reads'", .{});
                if ((sp.stage == .sky or sp.stage == .velocity) and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage {s} draws with its own shader: remove 'material'", .{@tagName(sp.stage)});
                if (sp.stage == .volumetric_fog and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage volumetric_fog draws no meshes: remove 'material'", .{});
                if (sp.stage == .dof and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage dof draws with its own shader: remove 'material'", .{});
                if (sp.stage == .glow and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage glow draws with its own shader: remove 'material'", .{});
                if (sp.stage == .exposure and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage exposure draws with its own shader: remove 'material'", .{});
                if (sp.stage == .ssr and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage ssr draws with its own shader: remove 'material'", .{});
                if (sp.stage == .ssil and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage ssil draws no meshes: remove 'material'", .{});
                if (sp.stage == .sdfgi and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage sdfgi draws no meshes: remove 'material'", .{});
                if (sp.stage == .sdfgi and sp.reads.len > 0) c.bad("stage sdfgi reads nothing: remove 'reads'", .{});
                if (sp.stage == .particles and (sp.material.len > 0 or sp.skinned_material.len > 0)) c.bad("stage particles draws with its own shader: remove 'material'", .{});
                if (sp.stage == .particles and sp.reads.len > 1) c.bad("stage particles reads at most one target: a single-sample depth for the soft edges", .{});
                if (sp.stage == .velocity and sp.reads.len > 0) c.bad("stage velocity reads nothing: remove 'reads'", .{});
                if (needs_material) {
                    _ = c.meshMaterial(reg, "material", sp.material);
                    if (sp.skinned_material.len > 0) _ = c.meshMaterial(reg, "skinned_material", sp.skinned_material);
                }
                const color_t: ?usize = if (needs_color) c.colorTarget(sp.color) else null;
                const depth_t: ?usize = if (needs_depth) c.depthTarget("depth", sp.depth) else null;
                for (sp.reads) |rn| {
                    const t = find(schema.Target, graph.targets, rn) orelse continue;
                    if (color_t != null and color_t.? == t) c.bad("reads target '{s}', which the pass also draws into", .{rn});
                    if (depth_t != null and depth_t.? == t) c.bad("reads target '{s}', which the pass also draws into", .{rn});
                }
                const shadow_stage = sp.stage == .sun_shadow or sp.stage == .spot_shadows or sp.stage == .point_shadows;
                if (shadow_stage) if (depth_t) |t| if (c.samples(t) > 1) c.bad("stage {s}: depth '{s}' has {d} samples, shadow maps are single-sample", .{ @tagName(sp.stage), sp.depth, c.samples(t) });
                if (color_t != null and depth_t != null and needs_color and c.samples(color_t.?) != c.samples(depth_t.?)) {
                    c.bad("color '{s}' has {d} samples but depth '{s}' has {d}: both must match", .{ sp.color, c.samples(color_t.?), sp.depth, c.samples(depth_t.?) });
                }
                if (sp.stage == .ssr) c.ssrStage(sp, color_t, viewports[0]);
                if (sp.stage == .glow or sp.stage == .exposure) c.glowStage(sp, color_t, viewports[0]);
                if (sp.stage == .dof) c.dofStage(sp, color_t, viewports[0]);
                if (sp.stage == .ssil) c.ssilStage(sp, color_t, viewports[0]);
                if (sp.stage == .velocity) {
                    if (color_t) |t| {
                        if (graph.targets[t].format != .rg16f) c.bad("stage velocity: color '{s}' must have format .rg16f, got .{s}", .{ sp.color, @tagName(graph.targets[t].format) });
                        if (c.samples(t) > 1) c.bad("stage velocity: color '{s}' has {d} samples, the velocity target is single-sample", .{ sp.color, c.samples(t) });
                        tgt_velocity[t] = true;
                    }
                    if (depth_t) |t| if (c.samples(t) > 1) c.bad("stage velocity: depth '{s}' has {d} samples: give it a single-sample depth target of its own", .{ sp.depth, c.samples(t) });
                }
                if (color_t) |t| c.write(t, sp.stage != .ssr and sp.stage != .ssil and sp.stage != .glow and sp.stage != .dof and sp.stage != .exposure);
                if (depth_t) |t| c.write(t, true);
            },
            .canvas => |cp| {
                if (find(schema.Layer, graph.layers, cp.layer) == null) {
                    diag.print("{s}: passes[{d}] '{s}': unknown layer '{s}'", .{ file, i, p.name, cp.layer });
                    names(schema.Layer, graph.layers, diag);
                    diag.print("\n", .{});
                    ok = false;
                }
                if (cp.targets.len == 0 or cp.targets.len > max_mrt) c.bad("'targets' needs 1 or {d} names, got {d}", .{ max_mrt, cp.targets.len });
                var first_key: ?SizeKey = null;
                for (cp.targets, 0..) |tn, k| {
                    const t = c.target("target", tn) orelse continue;
                    const key = targetKey(graph.targets[t], viewports[0], rscale);
                    if (first_key) |fk| {
                        if (!fk.eql(key)) c.bad("targets '{s}' and '{s}' differ in size", .{ cp.targets[0], tn });
                    } else first_key = key;
                    if (k > 0 and std.mem.eql(u8, cp.targets[0], tn)) c.bad("target '{s}' listed twice", .{tn});
                    if (k > 0) if (find(schema.Target, graph.targets, cp.targets[0])) |t0| if (c.samples(t0) != c.samples(t)) c.bad("targets '{s}' and '{s}' differ in samples", .{ cp.targets[0], tn });
                    c.write(t, true);
                }
            },
            .lights => |lp| {
                const out_t = c.target("target", lp.target);
                if (out_t) |t| {
                    c.noMsaaWrite(t, "target");
                }
                if (!lp.soft and (lp.lit.len > 0 or lp.normal.len > 0)) c.bad("'lit' and 'normal' need 'soft = true'", .{});
                for ([_][]const u8{ lp.lit, lp.normal }, [_][]const u8{ "lit", "normal" }) |name, what| {
                    if (name.len == 0) continue;
                    const t = c.target(what, name) orelse continue;
                    c.readable(t, what);
                    c.read[t] = true;
                    if (!c.written[t]) c.bad("{s} '{s}' is read before any pass writes it", .{ what, name });
                    if (out_t != null and out_t.? == t) c.bad("{s} '{s}' is the target the pass draws into", .{ what, name });
                    if (c.samples(t) > 1) c.bad("{s} '{s}' is multisampled; a soft lights pass samples a single-sample target", .{ what, name });
                }
                if (out_t) |t| c.write(t, true);
            },
            .fullscreen => |fp| {
                const out_t = c.target("target", fp.target);
                if (out_t) |t| c.noMsaaWrite(t, "target");
                if (c.effectOf(reg, fp.effect, fp.material)) |e| {
                    if (reg[e].smaa) c.bad("effect '{s}' only runs as the 'present' pass: it draws the antialiased image with the layers on top", .{reg[e].name});
                    c.inputs(reg, e, fp.inputs, out_t);
                    c.constants(reg, e, fp.set);
                    if (reg[e].usesHistory()) c.historyPass(fp.inputs, out_t, viewports[0]);
                    if (reg[e].fsr2) c.fsr2Pass(fp.inputs, out_t, viewports[0]);
                    if (out_t) |t| {
                        const blend = fp.blend orelse reg[e].blend;
                        c.write(t, blend != .none);
                    }
                }
            },
            .present => |pp| {
                if (c.effectOf(reg, pp.effect, pp.material)) |e| {
                    c.inputs(reg, e, pp.inputs, null);
                    c.constants(reg, e, pp.set);
                    if (reg[e].smaa) c.smaaPass(pp.inputs, viewports[0]);
                }
                if (pp.layers.len > 4) c.bad("at most 4 overlay layers", .{});
                for (pp.layers) |ln| if (find(schema.Layer, graph.layers, ln) == null) {
                    diag.print("{s}: passes[{d}] '{s}': unknown layer '{s}'", .{ file, i, p.name, ln });
                    names(schema.Layer, graph.layers, diag);
                    diag.print("\n", .{});
                    ok = false;
                };
            },
        }
    }
    // The lit scene an ssil stage reads is drawn later in the frame.
    for (graph.passes, 0..) |p, i| {
        if (p.kind != .scene3d or p.kind.scene3d.stage != .ssil or p.kind.scene3d.reads.len < 2) continue;
        const t = find(schema.Target, graph.targets, p.kind.scene3d.reads[1]) orelse continue;
        if (!tgt_written[t]) {
            diag.print("{s}: passes[{d}] '{s}': stage ssil: reads[1] '{s}' is the lit scene, which no pass draws into\n", .{ file, i, p.name, p.kind.scene3d.reads[1] });
            ok = false;
        }
    }
    if (!ok) return error.InvalidGraph;

    // ---- steps, one run of passes per output.
    const np = graph.passes.len;
    var steps = try a.alloc(Step, np * n_out);
    const use = try gpa.alloc(Use, nt * n_out);
    defer gpa.free(use);
    @memset(use, .{});
    // The step after which a multisampled target is complete, i.e. its last drawing step. A
    // disabled scene3d pass draws nothing, so it does not count; a canvas pass always runs.
    const res_step = try gpa.alloc(u32, nt * n_out);
    defer gpa.free(res_step);
    @memset(res_step, std.math.maxInt(u32));

    // Target instance = output * nt + target. Slot assignment comes after the lifetimes are known.
    // Steps hold the instance id in `slot` until then.
    var canvas_used: [max_layers * max_outputs]bool = @splat(false);
    var si: usize = 0;
    for (0..n_out) |o| {
        for (graph.passes, 0..) |p, pi| {
            const idx: u32 = @intCast(si);
            const zone = zoneFor(p.name);
            var st = Step{ .output = @intCast(o), .pass = @intCast(pi), .zone = zone, .data = undefined };
            switch (p.kind) {
                .scene3d => |sp| {
                    var ss = Scene3DStep{ .stage = sp.stage };
                    if (sp.color.len > 0) {
                        const t = find(schema.Target, graph.targets, sp.color).?;
                        ss.color = .{ .slot = @intCast(o * nt + t) };
                        touch(use, o * nt + t, idx, true);
                        if (p.enabled) res_step[o * nt + t] = idx;
                    }
                    if (sp.depth.len > 0) {
                        const t = find(schema.Target, graph.targets, sp.depth).?;
                        ss.depth = .{ .slot = @intCast(o * nt + t) };
                        touch(use, o * nt + t, idx, true);
                    }
                    for (sp.reads, 0..) |rn, k| {
                        const t = find(schema.Target, graph.targets, rn).?;
                        ss.reads[k] = @intCast(o * nt + t);
                        touch(use, o * nt + t, idx, false);
                    }
                    ss.n_reads = @intCast(sp.reads.len);
                    if (sp.material.len > 0) ss.material = @intCast(find(fx.EffectDesc, reg, sp.material).?);
                    if (sp.skinned_material.len > 0) ss.skinned_material = @intCast(find(fx.EffectDesc, reg, sp.skinned_material).?);
                    st.data = .{ .scene3d = ss };
                },
                .canvas => |cp| {
                    const li = find(schema.Layer, graph.layers, cp.layer).?;
                    const cid: u16 = @intCast(li * max_outputs + if (graph.layers[li].per_output) o else 0);
                    canvas_used[cid] = true;
                    var cs = CanvasStep{ .canvas = cid, .layer_bit = @as(u32, 1) << @intCast(li), .space = cp.space, .n_targets = @intCast(cp.targets.len), .targets = undefined };
                    for (cp.targets, 0..) |tn, k| {
                        const t = find(schema.Target, graph.targets, tn).?;
                        cs.targets[k] = .{ .slot = @intCast(o * nt + t) };
                        touch(use, o * nt + t, idx, true);
                        res_step[o * nt + t] = idx;
                    }
                    st.data = .{ .canvas = cs };
                },
                .lights => |lp| {
                    const t = find(schema.Target, graph.targets, lp.target).?;
                    var ls = LightsStep{ .target = .{ .slot = @intCast(o * nt + t) }, .soft = lp.soft };
                    if (lp.lit.len > 0) {
                        const lt = find(schema.Target, graph.targets, lp.lit).?;
                        ls.lit = @intCast(o * nt + lt);
                        touch(use, o * nt + lt, idx, false);
                    }
                    if (lp.normal.len > 0) {
                        const nt_ = find(schema.Target, graph.targets, lp.normal).?;
                        ls.normal = @intCast(o * nt + nt_);
                        touch(use, o * nt + nt_, idx, false);
                    }
                    touch(use, o * nt + t, idx, true);
                    st.data = .{ .lights = ls };
                },
                .fullscreen => |fp| {
                    const e: u16 = @intCast(find(fx.EffectDesc, reg, schema.effectRef(fp.effect, fp.material)).?);
                    const t = find(schema.Target, graph.targets, fp.target).?;
                    var fs = FullscreenStep{ .effect = e, .history = reg[e].usesHistory(), .fsr2 = reg[e].fsr2, .blend = fp.blend orelse reg[e].blend, .target = .{ .slot = @intCast(o * nt + t) }, .n_inputs = @intCast(fp.inputs.len), .inputs = undefined };
                    for (fp.inputs, 0..) |inp, k| {
                        const tt = find(schema.Target, graph.targets, inp.target).?;
                        fs.inputs[k] = .{ .view = viewOf(reg[e], inp.slot), .slot = @intCast(o * nt + tt) };
                        touch(use, o * nt + tt, idx, false);
                    }
                    touch(use, o * nt + t, idx, true);
                    st.data = .{ .fullscreen = fs };
                },
                .present => |pp| {
                    const e: u16 = @intCast(find(fx.EffectDesc, reg, schema.effectRef(pp.effect, pp.material)).?);
                    var ps = PresentStep{ .effect = e, .blend = pp.blend orelse reg[e].blend, .n_inputs = @intCast(pp.inputs.len), .inputs = undefined, .n_overlay = @intCast(pp.layers.len), .overlay = undefined, .first = o == 0, .last = o + 1 == n_out, .smaa = reg[e].smaa };
                    for (pp.inputs, 0..) |inp, k| {
                        const tt = find(schema.Target, graph.targets, inp.target).?;
                        ps.inputs[k] = .{ .view = viewOf(reg[e], inp.slot), .slot = @intCast(o * nt + tt) };
                        touch(use, o * nt + tt, idx, false);
                    }
                    for (pp.layers, 0..) |ln, k| {
                        const li = find(schema.Layer, graph.layers, ln).?;
                        const cid: u16 = @intCast(li * max_outputs + if (graph.layers[li].per_output) o else 0);
                        canvas_used[cid] = true;
                        ps.overlay[k] = cid;
                    }
                    st.data = .{ .present = ps };
                },
            }
            steps[si] = st;
            si += 1;
        }
    }

    // ---- slots: greedy by first use.
    var slots: std.ArrayList(Slot) = .empty;
    defer slots.deinit(gpa);
    var slot_busy: std.ArrayList(u32) = .empty; // last step that uses the slot, +1
    defer slot_busy.deinit(gpa);
    const inst_slot = try gpa.alloc(u16, nt * n_out);
    defer gpa.free(inst_slot);
    // Instances ordered by first use are already in step order, so scan steps.
    const done = try gpa.alloc(bool, nt * n_out);
    defer gpa.free(done);
    @memset(done, false);
    // The lit scene of an ssil stage keeps last frame's picture until the stage reads it: no other target
    // shares its image, whatever the lifetimes say.
    const keep = try gpa.alloc(bool, nt * n_out);
    defer gpa.free(keep);
    @memset(keep, false);
    for (steps) |st| if (st.data == .scene3d and st.data.scene3d.stage == .ssil) {
        keep[st.data.scene3d.reads[1]] = true;
    };
    for (0..steps.len) |s| {
        var inst_buf: [max_inputs + max_mrt + 1]usize = undefined;
        var n: usize = 0;
        collectInstances(&steps[s], &inst_buf, &n);
        for (inst_buf[0..n]) |inst| {
            if (done[inst]) continue;
            done[inst] = true;
            const o = inst / nt;
            const t = inst % nt;
            const want = Slot{ .size = targetKey(graph.targets[t], viewports[o], rscale), .format = graph.targets[t].format, .samples = graph.targets[t].samples, .storage = tgt_storage[t] };
            var pick: ?usize = null;
            if (opt.alias and !keep[inst]) {
                for (slots.items, 0..) |sl, k| {
                    if (slot_busy.items[k] <= s and sl.format == want.format and sl.samples == want.samples and sl.storage == want.storage and sl.size.eql(want.size)) {
                        pick = k;
                        break;
                    }
                }
            }
            if (pick == null) {
                try slots.append(gpa, want);
                try slot_busy.append(gpa, 0);
                pick = slots.items.len - 1;
            }
            inst_slot[inst] = @intCast(pick.?);
            slot_busy.items[pick.?] = if (keep[inst]) std.math.maxInt(u32) else use[inst].last + 1;
        }
    }

    // ---- resolve slot ids and clears.
    @memset(done, false);
    const rs = Resolver{ .inst_slot = inst_slot, .done = done, .graph = graph, .nt = nt, .use = use, .res_step = res_step };
    for (steps, 0..) |*st, step_i| {
        switch (st.data) {
            .scene3d => |*ss| {
                for (ss.reads[0..ss.n_reads]) |*r| r.* = inst_slot[r.*];
                if (ss.color) |*cu| rs.resolve(cu, step_i);
                if (ss.depth) |*du| rs.resolve(du, step_i);
            },
            .canvas => |*cs| for (cs.targets[0..cs.n_targets]) |*tu| rs.resolve(tu, step_i),
            .lights => |*ls| {
                if (ls.lit) |*l| l.* = inst_slot[l.*];
                if (ls.normal) |*n| n.* = inst_slot[n.*];
                rs.resolve(&ls.target, step_i);
            },
            .fullscreen => |*fs| {
                for (fs.inputs[0..fs.n_inputs]) |*iu| iu.slot = inst_slot[iu.slot];
                rs.resolve(&fs.target, step_i);
            },
            .present => |*ps| for (ps.inputs[0..ps.n_inputs]) |*iu| {
                iu.slot = inst_slot[iu.slot];
            },
        }
    }
    // Fix: inputs of canvas/lights are none; a present step reads only.

    // ---- merge consecutive offscreen steps with the same attachments.
    if (opt.merge) {
        var i: usize = 1;
        while (i < steps.len) : (i += 1) {
            if (canMerge(&steps[i - 1], &steps[i])) {
                steps[i - 1].end = false;
                steps[i].begin = false;
            }
        }
        // The GPU pass resolves when it ends, but starts with the first step's attachments.
        var first: usize = 0;
        for (steps, 0..) |*st, k| {
            if (st.begin) first = k;
            if (!st.end) continue;
            if (steps[first].data == .canvas and st.data == .canvas) {
                const dst = &steps[first].data.canvas;
                for (dst.targets[0..dst.n_targets], st.data.canvas.targets[0..dst.n_targets]) |*d, e| d.resolve = d.resolve or e.resolve;
            }
        }
    }

    // ---- pass info and uniforms.
    const passes = try a.alloc(PassInfo, np);
    var decls: std.ArrayList(UniformDecl) = .empty;
    defer decls.deinit(gpa);
    for (graph.passes, 0..) |p, pi| {
        var eff: ?u16 = null;
        var sets: []const schema.Constant = &.{};
        switch (p.kind) {
            .fullscreen => |fp| {
                eff = @intCast(find(fx.EffectDesc, reg, schema.effectRef(fp.effect, fp.material)).?);
                sets = fp.set;
            },
            .present => |pp| {
                eff = @intCast(find(fx.EffectDesc, reg, schema.effectRef(pp.effect, pp.material)).?);
                sets = pp.set;
            },
            else => {},
        }
        passes[pi] = .{ .name = try a.dupe(u8, p.name), .effect = eff, .blocks = &.{} };
        const e = eff orelse continue;
        const ed = reg[e];
        const blocks = try a.alloc(BlockValues, ed.blocks.len);
        for (ed.blocks, 0..) |b, bi| {
            const data = try a.alignedAlloc(u8, .@"16", b.size);
            @memset(data, 0);
            blocks[bi] = .{ .effect_block = @intCast(bi), .data = data };
            for (b.fields, 0..) |f, fi| {
                if (f.kind != .user and f.kind != .per_texel) continue;
                for (0..f.count) |k| {
                    const x = f.default[k] * f.scale;
                    @memcpy(data[f.offset + k * 4 ..][0..4], std.mem.asBytes(&x));
                }
                var nm: std.ArrayList(u8) = .empty;
                try nm.print(a, "{s}.{s}", .{ p.name, f.name });
                try decls.append(gpa, .{ .name = nm.items, .pass = @intCast(pi), .block = @intCast(bi), .field = @intCast(fi) });
            }
        }
        passes[pi].blocks = blocks;
    }
    const slots_out = try a.dupe(Slot, slots.items);
    const uniforms_out = try a.dupe(UniformDecl, decls.items);
    const layers_out = try dupeLayers(a, graph.layers);
    const targets_out = try a.alloc(TargetInfo, nt);
    for (graph.targets, 0..) |t, ti| {
        const used = use[ti].first != std.math.maxInt(u32);
        targets_out[ti] = .{ .name = try a.dupe(u8, t.name), .format = t.format, .samples = t.samples, .slot = if (used) inst_slot[ti] else null, .last_write = use[ti].last_write };
    }
    var history_step: ?u32 = null;
    var first_history: ?u32 = null;
    var fsr2_fallback = false;
    var warns: std.ArrayList([]const u8) = .empty;
    for (steps) |st| {
        if (st.output != 0 or st.data != .scene3d or st.data.scene3d.stage != .volumetric_fog or compute) continue;
        const vp = graph.passes[st.pass];
        if (vp.enabled) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': volumetric fog needs compute shaders, which this graphics backend or context does not have: the stage is skipped and the Environment's distance fog is used instead", .{vp.name}));
    }
    for (steps) |st| {
        if (st.output != 0 or st.data != .scene3d or st.data.scene3d.stage != .sdfgi or compute) continue;
        const gp = graph.passes[st.pass];
        if (gp.enabled) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': SDFGI needs compute shaders, which this graphics backend or context does not have: the stage is skipped and the meshes keep the sky's ambient light", .{gp.name}));
    }
    for (steps) |st| {
        if (st.output != 0 or st.data != .scene3d or st.data.scene3d.stage != .particles or compute) continue;
        const pp = graph.passes[st.pass];
        if (pp.enabled) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': GPU particles need compute shaders, which this graphics backend or context does not have: the particles are simulated on the CPU, at most 100000 per emitter", .{pp.name}));
    }
    var has_sky = false;
    for (steps) |st| if (st.output == 0 and st.data == .scene3d and st.data.scene3d.stage == .sky) {
        has_sky = true;
    };
    for (steps) |st| {
        if (st.output != 0 or st.data != .scene3d or st.data.scene3d.stage != .ssr or has_sky) continue;
        const sp = graph.passes[st.pass];
        if (sp.enabled) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': screen space reflections replace the environment's specular light, and the graph has no sky stage, so no environment lights the meshes: the pass copies the scene", .{sp.name}));
    }
    for (steps, 0..) |st, k| {
        if (st.output != 0 or st.data != .fullscreen) continue;
        const fs = st.data.fullscreen;
        if (fs.fsr2 and !compute) {
            const fp = graph.passes[st.pass];
            if (fp.enabled) {
                fsr2_fallback = true;
                try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': FSR2 needs compute shaders, which this graphics backend or context does not have: the pass resamples the scene to the output's size instead, without jitter or history", .{fp.name}));
            }
            continue;
        }
        if (fs.history or fs.fsr2) {
            if (first_history == null) first_history = @intCast(k);
            if (graph.passes[st.pass].enabled) {
                history_step = @intCast(k);
                break;
            }
        }
    }
    if (history_step == null) history_step = first_history;
    if (history_step) |hs| {
        const hp = graph.passes[steps[hs].pass];
        const what: []const u8 = if (steps[hs].data.fullscreen.fsr2) "FSR2" else "temporal antialiasing";
        if (hp.enabled) {
            for (hp.kind.fullscreen.inputs) |inp| {
                if (!std.mem.eql(u8, inp.slot, "color")) continue;
                const ti = find(schema.Target, graph.targets, inp.target).?;
                if (graph.targets[ti].samples > 1) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': {s} on a {d}x multisampled colour target: allowed, but both cost; {s} alone is the usual choice", .{ hp.name, what, graph.targets[ti].samples, what }));
            }
            for (graph.passes) |p| {
                if (p.kind != .present or !p.enabled) continue;
                const ref = schema.effectRef(p.kind.present.effect, p.kind.present.material);
                if (std.mem.eql(u8, ref, "fxaa")) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': FXAA after {s} softens what the pass resolved; use one of them", .{ p.name, what }));
            }
        }
    }
    for (graph.passes) |p| {
        if (!p.enabled) continue;
        const ref = switch (p.kind) {
            .fullscreen => |fp| schema.effectRef(fp.effect, fp.material),
            .present => |pp| schema.effectRef(pp.effect, pp.material),
            else => continue,
        };
        const e = find(fx.EffectDesc, reg, ref) orelse continue;
        if (reg[e].stand_in.len > 0) try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': {s}", .{ p.name, reg[e].stand_in }));
    }
    for (graph.passes) |p| {
        if (p.kind != .present or !p.enabled) continue;
        const pp = p.kind.present;
        const e = find(fx.EffectDesc, reg, schema.effectRef(pp.effect, pp.material)).?;
        if (!reg[e].smaa) continue;
        for (steps) |st| {
            if (st.output != 0 or st.data != .fullscreen) continue;
            const fs = st.data.fullscreen;
            const other = graph.passes[st.pass];
            if (!other.enabled) continue;
            if ((fs.fsr2 and compute) or fs.history) {
                const what: []const u8 = if (fs.fsr2) "FSR2" else "temporal antialiasing";
                try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': SMAA after {s} (pass '{s}') softens what the pass resolved; use one of them", .{ p.name, what, other.name }));
            } else if (std.mem.eql(u8, schema.effectRef(other.kind.fullscreen.effect, other.kind.fullscreen.material), "fxaa")) {
                try warns.append(a, try std.fmt.allocPrint(a, "pass '{s}': SMAA and FXAA (pass '{s}') both blur edges; use one of them", .{ p.name, other.name }));
            }
        }
    }
    // The arena moves into the plan, so nothing may allocate from `a` after this.
    var plan = Plan{
        .arena = arena,
        .steps = steps,
        .slots = slots_out,
        .passes = passes,
        .uniforms = uniforms_out,
        .targets = targets_out,
        .layers = layers_out,
        .canvas_used = canvas_used,
        .outputs = @intCast(n_out),
        .viewports = @splat(m.Rect.r(0, 0, 1, 1)),
        .history_step = history_step,
        .warnings = warns.items,
        .render_scale = rscale,
        .fsr2_fallback = fsr2_fallback,
    };
    for (viewports, 0..) |v, i| plan.viewports[i] = v;
    // Graph constants.
    for (graph.passes) |p| {
        const sets: []const schema.Constant = switch (p.kind) {
            .fullscreen => |fp| fp.set,
            .present => |pp| pp.set,
            else => continue,
        };
        var nm: [128]u8 = undefined;
        for (sets) |k| {
            const full = std.fmt.bufPrint(&nm, "{s}.{s}", .{ p.name, k.name }) catch continue;
            plan.setUniform(reg, full, k.value) catch unreachable;
        }
    }
    return plan;
}

fn dupeLayers(a: std.mem.Allocator, layers: []const schema.Layer) ![]const schema.Layer {
    const out = try a.alloc(schema.Layer, layers.len);
    for (layers, 0..) |l, i| out[i] = .{ .name = try a.dupe(u8, l.name), .per_output = l.per_output };
    return out;
}

var zone_name_buf: [96]u8 = undefined;

fn zoneFor(name: []const u8) u16 {
    const s = std.fmt.bufPrint(&zone_name_buf, "gfx.{s}", .{name}) catch return prof.zoneIdFor("gfx.pass");
    return prof.zoneIdFor(s);
}

fn viewOf(e: fx.EffectDesc, slot: []const u8) u8 {
    for (e.textures) |t| if (std.mem.eql(u8, t.name, slot)) return t.view;
    unreachable;
}

fn targetKey(t: schema.Target, vp: m.Rect, render_scale: f32) SizeKey {
    if (t.size) |s| return .{ .fixed = s };
    return .{ .scale = if (t.scaled) t.scale * render_scale else t.scale, .vp_w = vp.size.x, .vp_h = vp.size.y };
}

fn touch(use: []Use, inst: usize, step: u32, write: bool) void {
    const u = &use[inst];
    u.first = @min(u.first, step);
    u.last = @max(u.last, step);
    if (write) {
        u.written = true;
        u.last_write = @max(u.last_write, step);
    } else u.read = true;
}

/// Instances (before slot assignment) a step touches, in the order they are first needed.
fn collectInstances(st: *const Step, buf: []usize, n: *usize) void {
    n.* = 0;
    switch (st.data) {
        .scene3d => |ss| {
            for (ss.reads[0..ss.n_reads]) |r| push(buf, n, r);
            if (ss.color) |cu| push(buf, n, cu.slot);
            if (ss.depth) |du| push(buf, n, du.slot);
        },
        .canvas => |cs| for (cs.targets[0..cs.n_targets]) |t| push(buf, n, t.slot),
        .lights => |ls| {
            if (ls.lit) |l| push(buf, n, l);
            if (ls.normal) |nm| push(buf, n, nm);
            push(buf, n, ls.target.slot);
        },
        .fullscreen => |fs| {
            for (fs.inputs[0..fs.n_inputs]) |i| push(buf, n, i.slot);
            push(buf, n, fs.target.slot);
        },
        .present => |ps| for (ps.inputs[0..ps.n_inputs]) |i| push(buf, n, i.slot),
    }
}

fn push(buf: []usize, n: *usize, v: usize) void {
    for (buf[0..n.*]) |x| if (x == v) return;
    buf[n.*] = v;
    n.* += 1;
}

const Resolver = struct {
    inst_slot: []const u16,
    done: []bool,
    graph: *const schema.Graph,
    nt: usize,
    use: []const Use,
    res_step: []const u32,

    /// Replaces an instance id with its slot, and records the clear if this is the first write.
    /// A multisampled colour target that some pass reads is resolved at its last drawing step.
    fn resolve(r: Resolver, tu: *AttachUse, step_i: usize) void {
        const inst: usize = tu.slot;
        const tg = r.graph.targets[inst % r.nt];
        if (!r.done[inst]) {
            r.done[inst] = true;
            tu.clear = tg.clear;
        }
        tu.resolve = tg.samples > 1 and tg.format != .depth and r.use[inst].read and r.res_step[inst] == step_i;
        tu.slot = r.inst_slot[inst];
    }
};

fn sameAttach(a: []const AttachUse, b: []const AttachUse) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x.slot != y.slot) return false;
    return true;
}

fn canMerge(prev: *const Step, next: *const Step) bool {
    if (prev.output != next.output) return false;
    const pa = attachments(prev) orelse return false;
    const na = attachments(next) orelse return false;
    if (!sameAttach(pa.slice(), na.slice())) return false;
    for (na.slice()) |u| if (u.clear != null) return false;
    return true;
}

const AttachList = struct {
    items: [max_mrt]AttachUse = undefined,
    n: usize = 0,

    fn slice(l: *const AttachList) []const AttachUse {
        return l.items[0..l.n];
    }
};

fn attachments(st: *const Step) ?AttachList {
    var l = AttachList{};
    switch (st.data) {
        .canvas => |cs| {
            for (cs.targets[0..cs.n_targets]) |t| {
                l.items[l.n] = t;
                l.n += 1;
            }
        },
        .lights => |ls| {
            l.items[0] = ls.target;
            l.n = 1;
        },
        .fullscreen => |fs| {
            if (fs.history or fs.fsr2) return null;
            l.items[0] = fs.target;
            l.n = 1;
        },
        .present, .scene3d => return null,
    }
    return l;
}
