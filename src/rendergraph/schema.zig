//! The render graph file (`.zon`). The types below are the schema: `std.zon` rejects unknown and
//! missing fields with file, line and column. `plan.compile` checks the rest (names, formats,
//! lifetimes).
//!
//!     .{
//!         .layers = .{ .{ .name = "bg" }, .{ .name = "world" } },
//!         .targets = .{ .{ .name = "scene", .clear = .{ 0, 0, 0, 1 } } },
//!         .passes = .{
//!             .{ .name = "bg", .kind = .{ .canvas = .{ .layer = "bg", .space = .screen, .targets = .{"scene"} } } },
//!             .{ .name = "present", .kind = .{ .present = .{ .effect = "builtin:post", .inputs = .{.{ .slot = "screen", .target = "scene" }} } } },
//!         },
//!     }
const math = @import("../math.zig");
const profile = @import("../profile.zig");
const std = @import("std");

/// `depth` is a 32 bit float depth buffer (3D passes); the others are colour formats.
pub const Format = enum { rgba8, rgba16f, rgba32f, r8, rg8, r16f, rg16f, depth };

pub const Space = enum {
    /// Logical canvas pixels of the output, origin top left.
    screen,
    /// World pixels through the view of the output (centre, zoom).
    world,
};

pub const Layer = struct {
    /// Games draw into it with `ctx.gfx.layer(name)`. Its position in the list is its bit in
    /// `View.mask`.
    name: []const u8,
    /// Each output has its own canvas for this layer (a background that follows each camera).
    /// Other layers are recorded once and drawn by every output.
    per_output: bool = false,
};

pub const Target = struct {
    name: []const u8,
    /// A line of documentation, written above the target by the editor's Save.
    note: []const u8 = "",
    format: Format = .rgba8,
    /// Size relative to the pixel size of the output. Ignored when `size` is set.
    scale: f32 = 1.0,
    /// Fixed size in pixels.
    size: ?math.Size = null,
    /// Colour the target is cleared to when the first pass of a frame writes it. Without it the
    /// first pass loads the old contents, so only a pass that covers every pixel may write first.
    clear: ?[4]f32 = null,
    /// Samples per pixel: 1, 2, 4 or 8. Above 1 the target is multisampled, and only `canvas` and
    /// `scene3d` passes may draw into it. Every pass that reads a multisampled colour target sees
    /// the resolved, single-sample image: the engine resolves it at the end of the last pass that
    /// draws into it, so nothing in the file names the resolve. A multisampled `depth` target is read
    /// through the resolve of a `scene3d` pass with `depth_resolve` before the reader.
    /// Shadow maps stay single-sample. The count is lowered to what the backend supports.
    samples: u8 = 1,
    /// The size also follows the graph's `render_scale`: the pixel size is `scale` times the output's
    /// times `render_scale`. The 3D scene targets set it; targets that hold the final image and
    /// everything the HUD draws into do not, so they stay at the output's size. Not with `size`.
    scaled: bool = false,
};

/// Initial value of a uniform field of a fullscreen or present pass. The game can change it later through
/// `ctx.gfx.uniform("<pass>.<field>")` and `ctx.gfx.setUniform`.
pub const Constant = struct {
    name: []const u8,
    value: []const f32,
};

pub const TextureInput = struct {
    /// Texture slot of the effect.
    slot: []const u8,
    target: []const u8,
};

pub const CanvasPass = struct {
    layer: []const u8,
    space: Space = .world,
    /// One target, or two for the lit world (colour and lit mask).
    targets: []const []const u8,
};

pub const LightsPass = struct {
    target: []const u8,
    /// Soft lights (`lights2d`): point and directional lights with soft shadows, normal maps and light
    /// masks. Off, the pass draws the classic lights: a linear falloff and hard shadows from rects.
    soft: bool = false,
    /// The lit world target (second target of the world canvas pass). A soft pass reads the light mask
    /// of each pixel from it. Empty: every light lights every pixel.
    lit: []const u8 = "",
    /// An `rgba8` target that holds the normals of the sprites drawn with `lights2d.drawSprite` (rgb
    /// the normal, alpha the coverage), cleared to `.{ 0.5, 0.5, 1, 0 }`. Empty: no normal maps.
    normal: []const u8 = "",
    /// An `rgba8` target that holds the specular maps of the sprites drawn with `lights2d.drawQuad` (rgb the
    /// highlight colour, alpha the shininess exponent over 255), cleared to `.{ 0, 0, 0, 0 }`. Empty: no
    /// highlights. Needs `soft = true`.
    specular: []const u8 = "",
};

pub const FullscreenPass = struct {
    /// A built-in or registered effect. Give this or `material`.
    effect: []const u8 = "",
    /// A material file (`.material`, path relative to the graph's folder).
    material: []const u8 = "",
    inputs: []const TextureInput = &.{},
    target: []const u8,
    blend: ?@import("effects.zig").BlendMode = null,
    set: []const Constant = &.{},
};

pub const PresentPass = struct {
    effect: []const u8 = "",
    material: []const u8 = "",
    inputs: []const TextureInput = &.{},
    blend: ?@import("effects.zig").BlendMode = null,
    set: []const Constant = &.{},
    /// Layers drawn on top in screen space, in order.
    layers: []const []const u8 = &.{},
};

/// What a `scene3d` pass does with the meshes of the frame (`render3d`).
pub const Stage3D = enum {
    /// Meshes into a `depth` target only.
    depth_prepass,
    /// The cascades of the sun's shadow map into a `depth` target (a 2 x 2 atlas).
    sun_shadow,
    /// The shadow maps of the spot lights into a `depth` target (a 2 x 2 atlas).
    spot_shadows,
    /// The six faces of up to four point lights, one tile each, into a `depth` target (a 6 x 4
    /// grid of square tiles: the tile is the smaller of width / 6 and height / 4). A graph
    /// without this stage has no point light shadows.
    point_shadows,
    /// Assigns the lights to the clusters of the view in a compute shader. Draws nothing.
    light_binning,
    /// Opaque meshes, lit, into `color` with `depth` tested.
    opaque_pass,
    /// Blended meshes, back to front, into `color`; depth is tested, not written.
    transparent_pass,
    /// The sky of the scene's `Environment` into `color`, in the pixels the meshes drawn so far left
    /// at the far plane of `depth`: put it after `opaque_pass`, with the same `color` and `depth`. It
    /// replaces the target's clear colour there. A graph with this stage also lights its meshes from
    /// the environment (ambient and reflections); a graph without it, or a scene without an
    /// `Environment`, gets a fixed sky and ground ambient light.
    sky,
    /// Volumetric fog on a grid of cells along the view: fills a 3D volume (engine owned, nothing to
    /// name but the shadow maps in `reads`, at most one of each: sun, spot and point) with the light the
    /// `Environment`'s fog and its `FogVolume`s scatter, lit by the sun, the clustered lights and the
    /// ambient light. The opaque, sky and transparent passes after it apply it instead of the distance
    /// fog. Put it after `light_binning` and the shadow stages and before `opaque_pass`. Off in the graph, or in a
    /// scene with no fog density and no `FogVolume`, the distance fog stays.
    volumetric_fog,
    /// Screen space reflections of the `Environment` (`ssr`): draws the opaque meshes again into engine
    /// owned images (normal, roughness, how much of the pixel's light is reflection), marches the
    /// reflection ray of each glossy pixel through the depth, takes the colour of the hit from `reads[0]`
    /// (the lit scene, a colour target the opaque and sky passes drew, resolved if multisampled) blurred by
    /// roughness, and writes the scene to `color` with the reflection in place of the environment's
    /// specular light where the ray hit. `reads[1]`, optional, is the ambient occlusion map of the opaque
    /// pass. Put it after `transparent_pass`; `color` is a single-sample `rgba16f` target of the size of
    /// `reads[0]`, which later passes read in place of it. Off in the graph, the pass
    /// copies `reads[0]`.
    ssr,
    /// Screen space indirect lighting of the `Environment` (`ssil`): one bounce of diffuse light from what
    /// is on the screen. `reads[0]` is a single-sample `depth` target that a `depth_prepass` wrote before the
    /// stage; `reads[1]` is the lit scene colour (an `rgba16f` target the opaque and sky passes draw into,
    /// resolved if multisampled), which the stage takes as the last frame ended: a later pass draws it, and no
    /// other target shares its image. `color` is a single-sample `rgba16f` target of the size of both: the
    /// light that the surfaces around each pixel bounce to it (rgb) and how open the hemisphere above it is
    /// (a). Put it before `opaque_pass`, which lists `color` in its `reads` to add the light to its ambient
    /// light and occlude the environment's ambient light with the openness. Off in the graph, the stage
    /// draws nothing and the opaque pass lights without it.
    ssil,
    /// Signed distance field global illumination of the `Environment` (`sdfgi`, see `render3d/sdfgi.zig`): voxelises
    /// the meshes whose `gi_mode` is `.static` into nested camera centred grids, builds a distance field of
    /// each, lights the voxels with the sun and the lights and traces probes through the field. The opaque
    /// and transparent passes after it read the probes for their ambient diffuse light and part of their
    /// ambient reflections. The stage has no `color`, `depth`, `reads` or `material`; put it before
    /// `opaque_pass`. Off in the graph, the meshes keep the sky's ambient light.
    sdfgi,
    /// GPU particles (`GpuParticles3D`, see `render3d/particles.zig`): simulates every emitter in compute shaders and
    /// draws the particles as camera facing quads, alpha blended or added, into `color` against `depth`
    /// (neither is cleared by this stage unless it says so). Put it after `transparent_pass`, with the same
    /// `color` and `depth`: it takes no `reads` and no `material`. A scene without emitters draws as
    /// the graph without the stage does.
    particles,
    /// Screen space motion of the opaque meshes (and of the sky, from the camera alone) into `color`,
    /// a single-sample `rg16f` target, with its own single-sample `depth` that it clears and fills. The
    /// value is the clip space position of the pixel this frame minus where the same surface point was in
    /// the last frame, halved: the camera and each mesh's own motion, skinned meshes included, without the
    /// jitter. The `taa` material reads it. Without an enabled temporal pass the
    /// motion is zero, and the stage still fills its depth.
    velocity,
    /// Glow (bloom) of the `Environment` (`glow`, see `render3d/glow.zig`): filters `reads[0]` (the HDR scene, after the
    /// temporal pass or FSR2 when the graph has one) down into up to 7 blurred levels, adds them with the
    /// Environment's weights and writes the result to `color`, a single-sample `rgba16f` target of the size of
    /// `reads[0]`, which the tonemap reads in place of it. The stage owns its images. Put it after the temporal pass
    /// and before the tonemap. Off in the graph, the pass copies `reads[0]`.
    glow,
    /// Depth of field of the live camera (`Camera3D.dof`, see `render3d/dof.zig`): blurs `reads[0]` (the HDR scene, after the
    /// temporal pass or FSR2 when the graph has one) by the distance of each pixel, read from `reads[1]` (a
    /// single-sample depth target a `depth_prepass` wrote, which may have the size of the render rather than the one
    /// of the scene when FSR2 upscaled it), and writes the result to `color`, a single-sample `rgba16f` target of
    /// the size of `reads[0]`. The stage owns its images. Put it after the temporal pass and before the glow and
    /// the tonemap. Off in the graph, or a camera without depth of field, the pass copies `reads[0]`.
    dof,
    /// Exposure of the camera and auto exposure (`Camera3D.exposure`, see `render3d/exposure.zig`): multiplies `reads[0]` (the
    /// HDR scene, after the temporal pass or FSR2 when the graph has one) by the camera's exposure and, when the
    /// camera asks for it, by a factor that follows the brightness of the image over time, and writes the result to
    /// `color`, a single-sample `rgba16f` target of the size of `reads[0]`. Put it after the temporal pass and before
    /// the glow stage and the tonemap. Off in the graph, or with a camera that has neither, the pass copies `reads[0]`.
    exposure,
};

/// How a pass resolves its multisampled depth: each pixel keeps the nearest of its samples (`min`) or the farthest
/// (`max`).
pub const DepthResolve = enum { min, max };

pub const Scene3DPass = struct {
    stage: Stage3D,
    /// The colour target of `opaque_pass`, `transparent_pass`, `sky`, `particles`, `velocity`, `ssr`, `ssil`, `glow`,
    /// `dof` and `exposure`.
    color: []const u8 = "",
    /// The depth target the stage draws into or tests against. `light_binning`, `volumetric_fog`, `ssr`, `ssil`,
    /// `sdfgi`, `glow`, `dof` and `exposure` take none.
    depth: []const u8 = "",
    /// Targets the pass samples: the shadow maps and, for a mesh pass, one `r8` target that is its
    /// ambient occlusion map, multiplied into the ambient light, and one `rgba16f` target that an `ssil`
    /// stage wrote (its indirect light). The pass runs after the passes that write them.
    reads: []const []const u8 = &.{},
    /// Material (`layout = .static_mesh`) for meshes without a material of their own. Required by `opaque_pass` and
    /// `transparent_pass`.
    material: []const u8 = "",
    /// `transparent_pass` only: before the meshes draw, copy `color` and `depth` into images the engine owns, which
    /// mesh shaders sample as the scene behind them (`enginex_scene_color` and `enginex_scene_depth` of
    /// `enginex/mesh.glsl`), for refraction. There are no copies, and the shaders see black and the far plane,
    /// when either target is multisampled or the two differ in size.
    scene_copy: bool = false,
    /// After the pass, resolve its `depth` into a single-sample image: the passes after it that read the target
    /// read that image, until a pass writes the depth again. A pass that only tests against the depth (`sky`,
    /// `transparent_pass`, `particles`) keeps the resolve, and can read it while it tests against the depth: a
    /// `particles` stage through its `reads`, the meshes of a `transparent_pass` as the scene depth. On a
    /// single-sample depth, such as the scene's after MSAA is switched off, the resolve is a copy.
    depth_resolve: ?DepthResolve = null,
};

pub const Kind = union(enum) {
    scene3d: Scene3DPass,
    canvas: CanvasPass,
    lights: LightsPass,
    fullscreen: FullscreenPass,
    present: PresentPass,
};

/// The profiles whose editor lists a pass of this kind. A `scene3d` pass needs the 3D renderer; a canvas
/// or lights pass draws the 2D world.
pub fn dims(k: Kind) profile.Dims {
    return switch (k) {
        .scene3d => .@"3d",
        .canvas, .lights => .@"2d",
        .fullscreen, .present => .any,
    };
}

pub const Pass = struct {
    /// Profiler zone `gfx.<name>` and the prefix of its uniforms.
    name: []const u8,
    /// A line of documentation.
    note: []const u8 = "",
    /// false skips the pass's drawing (its target is still cleared). The render graph panel
    /// toggles it; a present pass cannot be disabled.
    enabled: bool = true,
    kind: Kind,
};

fn silentWhenOff(p: Pass) bool {
    return p.kind == .scene3d and (p.kind.scene3d.stage == .depth_prepass or p.kind.scene3d.stage == .velocity);
}

fn readsTarget(p: Pass, target: []const u8) bool {
    switch (p.kind) {
        .fullscreen => |fp| for (fp.inputs) |inp| if (std.mem.eql(u8, inp.target, target)) return true,
        .present => |pp| for (pp.inputs) |inp| if (std.mem.eql(u8, inp.target, target)) return true,
        .scene3d => |sp| for (sp.reads, 0..) |r, k| {
            if (sp.stage == .ssil and k == 1) continue;
            if (std.mem.eql(u8, r, target)) return true;
        },
        else => {},
    }
    return false;
}

/// The enabled passes that read what the pass `i` writes, when `i` draws nothing while it is off: they need it
/// running. Names go to `out`; the count is returned (all of them, however small `out` is).
pub fn readersOf(g: *const Graph, i: usize, out: [][]const u8) usize {
    const w = g.passes[i];
    if (!silentWhenOff(w)) return 0;
    var n: usize = 0;
    for (g.passes, 0..) |r, ri| {
        if (ri == i or !r.enabled) continue;
        const sp = w.kind.scene3d;
        const hit = (sp.depth.len > 0 and readsTarget(r, sp.depth)) or (sp.stage == .velocity and sp.color.len > 0 and readsTarget(r, sp.color));
        if (!hit) continue;
        if (n < out.len) out[n] = r.name;
        n += 1;
    }
    return n;
}

/// Whether the pass runs: it is switched on, or an enabled pass reads what it writes and it would write
/// nothing while off (`readersOf`). This is the state the plan draws with.
pub fn running(g: *const Graph, i: usize) bool {
    if (g.passes[i].enabled) return true;
    var none: [0][]const u8 = .{};
    return readersOf(g, i, &none) > 0;
}

/// The effect or material a fullscreen or present pass draws with: the name in the registry.
pub fn effectRef(effect: []const u8, material: []const u8) []const u8 {
    return if (material.len > 0) material else effect;
}

pub const Graph = struct {
    /// Documentation of the file, written at its top by the editor's Save.
    note: []const u8 = "",
    layers: []const Layer = &.{},
    /// Resolution of the targets that have `scaled`, as a factor of the output: above 1 renders the scene
    /// larger and a later pass filters it down (supersampling), below 1 renders it smaller and a later
    /// pass scales it up. 0.25 to 4. A graph that leaves it at 1 is unchanged.
    render_scale: f32 = 1.0,
    targets: []const Target = &.{},
    passes: []const Pass,
};

/// A parsed graph. Owns the strings and slices of `graph`.
pub const Parsed = struct {
    arena: std.heap.ArenaAllocator,
    graph: Graph,

    pub fn deinit(p: *Parsed) void {
        p.arena.deinit();
    }
};

/// Readable error text. Fixed size so loading never needs memory to report a failure.
pub const Diag = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    pub fn message(d: *const Diag) []const u8 {
        return d.buf[0..d.len];
    }

    pub fn reset(d: *Diag) void {
        d.len = 0;
    }

    pub fn print(d: *Diag, comptime fmt: []const u8, args: anytype) void {
        const s = std.mem.print(d.buf[d.len..], fmt, args) catch {
            d.len = d.buf.len;
            return;
        };
        d.len += s.len;
    }
};

pub const ParseError = error{ InvalidGraph, OutOfMemory };

/// Parses `source`. `file` names the file in messages. On `InvalidGraph` the reason is in `diag`. A project
/// built without the 3D half refuses `scene3d` passes.
pub fn parse(gpa: std.mem.Allocator, file: []const u8, source: [:0]const u8, diag: *Diag) ParseError!Parsed {
    return parseFor(.{ .gpa = gpa, .file = file, .source = source, .with3d = profile.has3d, .diag = diag });
}

/// `parse` for a project that has the 3D half or not.
pub fn parseFor(o: struct { gpa: std.mem.Allocator, file: []const u8, source: [:0]const u8, with3d: bool, diag: *Diag }) ParseError!Parsed {
    var arena = std.heap.ArenaAllocator.init(o.gpa);
    errdefer arena.deinit();
    var zd: std.zon.parse.Diagnostics = undefined;
    const graph = std.zon.parse.fromSlice(Graph, .{
        .gpa = o.gpa,
        .arena = arena.allocator(),
        .source = o.source,
        .diagnostics = &zd,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            const room = o.diag.buf[o.diag.len..];
            o.diag.len += (std.mem.print(room, "{f}", .{zd.fmt(o.file)}) catch room).len;
            return error.InvalidGraph;
        },
    };
    try checkProfile(graph, o.file, o.with3d, o.diag);
    return .{ .arena = arena, .graph = graph };
}

/// A project built without the 3D half has no renderer for `scene3d` passes: name the first one and the file.
pub fn checkProfile(graph: Graph, file: []const u8, with3d: bool, diag: *Diag) error{InvalidGraph}!void {
    if (with3d) return;
    for (graph.passes) |p| {
        if (p.kind != .scene3d) continue;
        diag.print("{s}: pass '{s}' is a scene3d pass, but {s}\n", .{ file, p.name, profile.hint_3d });
        return error.InvalidGraph;
    }
}
