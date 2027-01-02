//! Soft 2D lights: point and directional lights with soft shadows from occluder polygons, normal
//! mapped sprites and light masks, for any 2D game. Exported as `enginex.lights2d`.
//!
//! A game opts in: a `lights` pass of the render graph with `soft = true`. Without it the pass draws
//! the classic lights (a linear falloff, hard shadows from rects) and nothing here runs.
//!
//!     .{ .name = "lights", .kind = .{ .lights = .{ .target = "light", .soft = true,
//!         .lit = "lit", .normal = "normal" } } },
//!
//! `.specular = "specular"` adds the target that the specular maps of sprites draw into (`Quad.specular`).
//!
//! The game puts its lights and occluders into the frame, either by calling `ctx.gfx.lights.append` and
//! `ctx.gfx.addOccluder` itself or from components, by installing the module on the world (`sprite2d.install`
//! and `skel2d.install` do it):
//!
//!     lights2d.install(&world);                  // a render hook gathers the components every frame
//!
//! How it draws, in two steps. First a shadow map per shadow casting light: a 2048 x 32 `r32f` image,
//! one row per light, one column per ray (an angle for a point light, a step across the view for a
//! directional one). A texel holds the distance to the first occluder segment on that ray. A fragment
//! shader finds it by looping over the occluder segments of the light, so the cost is columns times
//! the segments within the range of each light. A second
//! pass keeps the smallest and largest depth of 1 to 32 columns from every texel.
//! Then each light is one additive quad. A pixel looks up the levels around its own angle: no blocker
//! in the window is full light. Otherwise the nearest blocker gives the penumbra,
//! `size * (receiver - blocker) / blocker` wide, so a shadow is sharp at the foot of its occluder and
//! widens away from it, and a larger light gives a wider penumbra. If the levels show the penumbra's
//! own window is all lit or all blocked that is the answer; else the lit columns of the window are
//! counted by following the levels down to the edge, a dozen fetches however wide the penumbra is.
const log = @import("log.zig");
const sokol = @import("sokol");
const std = @import("std");
const sg = sokol.gfx;
const ecs = @import("ecs/ecs.zig");
const fileio = @import("fileio.zig");
const gfx = @import("gfx.zig");
const m = @import("math.zig");
const profile = @import("profile.zig");
const reflect = @import("scene/reflect.zig");
const shd = @import("shd_light2d");
const transform = @import("transform.zig");

const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;
const alloc = fileio.alloc;

pub const Kind = gfx.LightKind;
pub const ShadowFilter = gfx.ShadowFilter;

/// Columns of a shadow map: rays per light.
pub const map_columns = 2048;
/// Shadow casting lights per frame. More lights still light, without shadows.
pub const max_shadow_lights = 32;
/// Levels of the min and max depth of a map row: windows of 1, 2, 4 to 32 columns.
const levels = 6;

/// Occluder segments one light's shadow map looks at. A light in range of more drops the rest.
pub const max_segments = 1024;

/// How far in px a receiver may sit in front of an occluder's depth and still count as lit. It keeps
/// a surface from shadowing itself where it touches the polygon.
pub const shadow_bias: f32 = 1.5;

pub const Pass = struct {
    /// Benchmarks: every shadow pass and every light is drawn this many times, so a frame's cost is the one the
    /// lights make and not the display's pacing.
    bench_repeat: u32 = 1,
    soft_used: bool = false,
    stats: Stats = .{},
    specular_wanted: bool = false,
    specular_warned: bool = false,
    gpu: Gpu = .{},
    all_segs: std.ArrayList(Seg) = .empty,
    /// The shadow map row of each light of `Gfx.lights` for each view, or -1.
    row_of: [max_views]std.ArrayList(i8) = @splat(.empty),
    rows_used: u32 = 0,
    row_uniform: [max_shadow_lights * 3][4]f32 = @splat(@splat(0)),
    seg_texels: [][4]f32 = &.{},

    fn ensureGpu(self: *Pass) void {
        const gpu = &self.gpu;
        if (gpu.ready) return;
        gpu.ready = true;
        gpu.supported = sg.queryPixelformat(.R32F).render and sg.queryPixelformat(.RG32F).render and sg.queryPixelformat(.RGBA32F).sample;
        gpu.smp_fetch = sg.makeSampler(.{ .min_filter = .NEAREST, .mag_filter = .NEAREST, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        gpu.smp_lin = sg.makeSampler(.{ .min_filter = .LINEAR, .mag_filter = .LINEAR, .wrap_u = .CLAMP_TO_EDGE, .wrap_v = .CLAMP_TO_EDGE });
        const white = [4]u8{ 255, 255, 255, 255 };
        const flat = [4]u8{ 128, 128, 255, 0 };
        gpu.flat_lit_img = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &white, .size = 4 } });
        gpu.flat_lit = sg.makeView(.{ .texture = .{ .image = gpu.flat_lit_img } });
        gpu.flat_normal_img = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &flat, .size = 4 } });
        gpu.flat_normal = sg.makeView(.{ .texture = .{ .image = gpu.flat_normal_img } });
        const none = [4]u8{ 0, 0, 0, 0 };
        gpu.flat_specular_img = sg.makeImage(.{ .width = 1, .height = 1, .pixel_format = .RGBA8, .data = .{ .ptr = &none, .size = 4 } });
        gpu.flat_specular = sg.makeView(.{ .texture = .{ .image = gpu.flat_specular_img } });
        if (!gpu.supported) return;
        self.seg_texels = alloc.alloc([4]f32, max_shadow_lights * max_segments) catch @panic("oom");
        @memset(self.seg_texels, @splat(0));
        gpu.map_img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = map_columns, .height = max_shadow_lights, .pixel_format = .R32F });
        gpu.map_att = sg.makeView(.{ .color_attachment = .{ .image = gpu.map_img } });
        gpu.map_tex = sg.makeView(.{ .texture = .{ .image = gpu.map_img } });
        gpu.seg_img = sg.makeImage(.{ .usage = .{ .write_transient = true }, .width = max_segments, .height = max_shadow_lights, .pixel_format = .RGBA32F });
        gpu.seg_tex = sg.makeView(.{ .texture = .{ .image = gpu.seg_img } });
        gpu.lev_img = sg.makeImage(.{ .usage = .{ .color_attachment = true }, .width = map_columns, .height = max_shadow_lights * levels, .pixel_format = .RG32F });
        gpu.lev_att = sg.makeView(.{ .color_attachment = .{ .image = gpu.lev_img } });
        gpu.lev_tex = sg.makeView(.{ .texture = .{ .image = gpu.lev_img } });
        self.makePipes();
        // Vulkan: an image must be written before a pass samples it.
        var pa = sg.PassAction{};
        pa.colors[0] = .{ .load_action = .CLEAR, .clear_value = .{ .r = 1e9, .g = 1e9, .b = 0, .a = 0 } };
        inline for (.{ gpu.map_att, gpu.lev_att }) |att| {
            var at = sg.Attachments{};
            at.colors[0] = att;
            sg.beginPass(.{ .action = pa, .attachments = at });
            sg.endPass();
        }
    }

    fn makePipes(self: *Pass) void {
        const gpu = &self.gpu;
        gpu.shader = sg.makeShader(shd.light2dShadowShaderDesc(sg.queryBackend()));
        var d: sg.PipelineDesc = .{ .shader = gpu.shader, .color_count = 1 };
        d.colors[0].pixel_format = .R32F;
        d.sample_count = 1;
        d.depth.pixel_format = .NONE;
        gpu.pipe = sg.makePipeline(d);
        gpu.lev_shader = sg.makeShader(shd.light2dLevelsShaderDesc(sg.queryBackend()));
        d = .{ .shader = gpu.lev_shader, .color_count = 1 };
        d.colors[0].pixel_format = .RG32F;
        d.sample_count = 1;
        d.depth.pixel_format = .NONE;
        gpu.lev_pipe = sg.makePipeline(d);
    }

    pub fn invalidate(self: *Pass) void {
        const gpu = &self.gpu;
        if (!gpu.ready or !gpu.supported) return;
        if (gpu.pipe.id != 0) sg.destroyPipeline(gpu.pipe);
        if (gpu.shader.id != 0) sg.destroyShader(gpu.shader);
        if (gpu.lev_pipe.id != 0) sg.destroyPipeline(gpu.lev_pipe);
        if (gpu.lev_shader.id != 0) sg.destroyShader(gpu.lev_shader);
        self.makePipes();
    }

    /// Frees the memory of the pass. Its device objects end with the device.
    pub fn deinit(self: *Pass) void {
        self.all_segs.deinit(alloc);
        for (&self.row_of) |*list| list.deinit(alloc);
        alloc.free(self.seg_texels);
    }

    pub fn warnNoSpecularTarget(self: *Pass) void {
        if (self.specular_warned) return;
        self.specular_warned = true;
        log.warn("lights2d: a specular map is drawn but the graph has no specular target: add an `rgba8` target cleared to zero, a canvas pass for the layer `speculars` and `.specular = \"specular\"` to the soft lights pass\n", .{});
    }
};
pub const Stats = struct { rows: u32 = 0, segments: u32 = 0, dropped: u32 = 0 };

// ------------------------------------------------------------------------------ components

pub const light_bits = "light2d";
pub const shadow_bits = "shadow2d";

/// A point light. Needs `Transform2D`; a `PrevTransform2D` next to it makes
/// it move smoothly between ticks.
pub const PointLight2D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"2d";
    pub const scene_derives = .{transform.PrevTransform2D};
    pub const scene_hints = .{
        .intensity = .{ .min = 0, .max = 4, .step = 0.05 },
        .range = .{ .min = 1, .max = 2000, .step = 4 },
        .height = .{ .min = 0, .max = 500, .step = 1 },
        .falloff = .{ .min = 0.1, .max = 8, .step = 0.05 },
        .size = .{ .min = 0, .max = 200, .step = 0.5 },
        .shadow_filter_smooth = .{ .min = 0, .max = 64, .step = 0.5 },
        .light_mask = .{ .bits = light_bits },
        .shadow_mask = .{ .bits = shadow_bits },
    };
    /// The colour of the light. Its alpha is ignored.
    color: Color = .white,
    /// Multiplies the colour. At 0.001 or less the light is off.
    intensity: f32 = 1,
    /// Distance in px where the light has faded out.
    range: f32 = 128,
    /// Height above the canvas in px. Only normal mapped sprites care: a light at height 0 lights a
    /// flat normal not at all.
    height: f32 = 0,
    /// Exponent of the falloff, `(1 - distance / range) ^ falloff`. 1 is linear.
    falloff: f32 = 1,
    /// Moves the light from the entity.
    offset: Vec2 = .{},
    enabled: bool = true,
    cast_shadows: bool = false,
    /// What the shadow multiplies the light by; its alpha is how dark the shadow is.
    shadow_color: Color = .black,
    /// `.soft` blends the shadow edge across the penumbra of `size` and `shadow_filter_smooth`.
    /// `.hard` cuts the edge on one shadow map ray and ignores both.
    shadow_filter: ShadowFilter = .soft,
    /// Half width in px of the penumbra every shadow gets, added to the one `size` gives. Ignored with
    /// `shadow_filter = .hard`.
    shadow_filter_smooth: f32 = 0,
    /// Radius of the light in px. 0 is a point: the shadow edge is as wide as the filter.
    size: f32 = 0,
    /// Which bits (0 to 7) of a sprite's light layers the light touches (`Canvas.light_layers`).
    light_mask: u8 = 255,
    /// Occluders whose `shadow_layers` shares a bit with this cast a shadow.
    shadow_mask: u32 = 1,
};

/// A light that shines the whole view from one direction. Its direction
/// is the entity's rotation: 0 shines towards +y (down the screen).
pub const DirectionalLight2D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"2d";
    pub const scene_hints = .{
        .intensity = .{ .min = 0, .max = 4, .step = 0.05 },
        .height = .{ .min = 0, .max = 500, .step = 1 },
        .max_distance = .{ .min = 16, .max = 20000, .step = 16 },
        .size_deg = .{ .min = 0, .max = 30, .step = 0.1 },
        .shadow_filter_smooth = .{ .min = 0, .max = 64, .step = 0.5 },
        .light_mask = .{ .bits = light_bits },
        .shadow_mask = .{ .bits = shadow_bits },
    };
    /// The colour of the light. Its alpha is ignored.
    color: Color = .white,
    /// Multiplies the colour. At 0.001 or less the light is off.
    intensity: f32 = 1,
    /// How steeply the light falls on normal mapped sprites: the rise of its direction for a run of 1 along the
    /// canvas. 0 grazes the canvas and lights a flat normal not at all; 1 is 45 degrees.
    height: f32 = 0,
    enabled: bool = true,
    /// How far from the view a blocker may be and still cast a shadow into it.
    max_distance: f32 = 2000,
    cast_shadows: bool = false,
    /// What the shadow multiplies the light by; its alpha is how dark the shadow is.
    shadow_color: Color = .black,
    /// `.soft` blends the shadow edge across the penumbra of `size_deg` and `shadow_filter_smooth`.
    /// `.hard` cuts the edge on one shadow map ray and ignores both.
    shadow_filter: ShadowFilter = .soft,
    /// Half width in px of the penumbra every shadow gets, added to the one `size_deg` gives. Ignored with
    /// `shadow_filter = .hard`.
    shadow_filter_smooth: f32 = 0,
    /// Angular radius of the light in degrees; the penumbra is `tan(size_deg) * (receiver - blocker)`.
    size_deg: f32 = 0,
    /// Which bits (0 to 7) of a sprite's light layers the light touches (`Canvas.light_layers`).
    light_mask: u8 = 255,
    /// Occluders whose `shadow_layers` shares a bit with this cast a shadow.
    shadow_mask: u32 = 1,
};

/// A polygon that blocks light. The points are local to the entity.
pub const LightOccluder2D = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"2d";
    /// The points in px, moved, rotated and scaled by the entity's transform. Fewer than 2 points block nothing.
    polygon: []const Vec2 = &.{},
    /// Joins the last point to the first. Off, the polygon is a polyline (a wall).
    closed: bool = true,
    /// Lights whose `shadow_mask` shares a bit with this are blocked.
    shadow_layers: u32 = 1,

    pub const scene_hints = .{ .shadow_layers = .{ .bits = shadow_bits } };
};

/// Tints the whole canvas: what the lit world shows where no light reaches. While the world has one, each frame
/// draws the graph's composite pass with its colour as the `modulate`. Without one the pass draws with the
/// `modulate` of the graph again.
pub const CanvasModulate = struct {
    pub const scene_group = "Lighting";
    pub const scene_dims = .@"2d";
    /// The light every pixel of the lit world gets before the lights add theirs. White shows the canvas as
    /// drawn, black leaves it dark where no light reaches. Its alpha is ignored.
    color: Color = .white,
    /// The name of the pass with the `builtin:composite` effect.
    pass: []const u8 = "composite",

    pub const scene_hints = .{ .pass = .{ .pick = .{ .render_pass = .{ .effect = "builtin:composite" } } } };
};

comptime {
    reflect.validate(PointLight2D, "PointLight2D");
    reflect.validate(DirectionalLight2D, "DirectionalLight2D");
    reflect.validate(LightOccluder2D, "LightOccluder2D");
    reflect.validate(CanvasModulate, "CanvasModulate");
}

// ------------------------------------------------------------------------------ the frame's input

/// Whether the shadow maps of a view take the segment: the segments of the context preview only count in the Scene view.
pub fn segmentCounts(s: gfx.OccluderSegment, view_is_context: bool) bool {
    return !s.context or view_is_context;
}

/// Registers the render hook that adds the lights and occluders of the world to the frame's `Gfx.lights`
/// and occluder segments and sets the canvas modulate. It runs before the hooks that draw lit things,
/// whatever order the modules are installed in (`sprite2d.install` and `skel2d.install` call it). Calling it again
/// does nothing.
pub fn install(w: *ecs.World) void {
    @import("render_picks.zig").register(w);
    w.addRenderHook(.gather, gather);
}

fn gather(w: *ecs.World, alpha: f32) void {
    const gx = gfx.Gfx.of(w) orelse return;
    gatherWorld(.{ .gfx = gx, .w = w, .alpha = alpha });
    var it = w.query(.{CanvasModulate}).chunks();
    while (it.next()) |ch| {
        for (ch.slice(CanvasModulate)) |c| gx.setFrameModulate(.{ .pass = c.pass, .color = c.color }) catch |err| {
            const graph = if (gx.graphHost()) |h| h.generation else 0;
            if (gx.modulate_warned_graph != graph) {
                for (gx.modulate_warned.items) |name| alloc.free(name);
                gx.modulate_warned.clearRetainingCapacity();
                gx.modulate_warned_graph = graph;
            }
            const warned = for (gx.modulate_warned.items) |name| {
                if (std.mem.eql(u8, name, c.pass)) break true;
            } else false;
            if (warned) continue;
            gx.modulate_warned.append(alloc, alloc.dupe(u8, c.pass) catch @panic("oom")) catch @panic("oom");
            log.warn("lights2d: a CanvasModulate cannot set {s}.modulate: {s}\n", .{ c.pass, @errorName(err) });
        };
    }
}

/// Adds the lights and occluders of `w` to the frame of `gfx`, as the render hook does for the game's own world. A game
/// that draws a world other than its own (the editor's context preview) calls it for that world. With `context` they
/// belong to the context preview, so only the Scene view uses them. They are moved by minus `shift`, for a world that is
/// drawn shifted, and `dim` multiplies the intensity of the lights.
pub fn gatherWorld(o: struct { gfx: *gfx.Gfx, w: *ecs.World, alpha: f32, context: bool = false, shift: Vec2 = .{}, dim: f32 = 1 }) void {
    const gx = o.gfx;
    const w = o.w;
    const alpha = o.alpha;
    const G = transform.GlobalTransform2D;
    const P = transform.PrevTransform2D;
    {
        var it = w.query(.{ G, ?P, PointLight2D }).chunks();
        while (it.next()) |ch| {
            const prevs = ch.slice(P);
            for (ch.slice(G), ch.slice(PointLight2D), 0..) |g, l, i| {
                if (!l.enabled or l.intensity <= 0.001) continue;
                const t = if (prevs.len > 0) G.interpolate(prevs[i], g, alpha) else g.local();
                gx.lights.append(alloc, .{
                    .pos = t.pos.add(l.offset).sub(o.shift),
                    .color = .{ .r = l.color.r, .g = l.color.g, .b = l.color.b, .a = 1 },
                    .intensity = l.intensity * o.dim,
                    .context = o.context,
                    .radius = l.range,
                    .shadow = if (l.cast_shadows) l.shadow_color.a else 0,
                    .kind = .point,
                    .height = l.height,
                    .falloff = l.falloff,
                    .size = l.size,
                    .filter = l.shadow_filter,
                    .smooth = l.shadow_filter_smooth,
                    .shadow_color = l.shadow_color,
                    .light_mask = l.light_mask,
                    .shadow_mask = l.shadow_mask,
                }) catch @panic("oom");
            }
        }
    }
    {
        var it = w.query(.{ G, DirectionalLight2D }).chunks();
        while (it.next()) |ch| {
            for (ch.slice(G), ch.slice(DirectionalLight2D)) |g, l| {
                if (!l.enabled or l.intensity <= 0.001) continue;
                gx.lights.append(alloc, .{
                    .pos = .{},
                    .color = .{ .r = l.color.r, .g = l.color.g, .b = l.color.b, .a = 1 },
                    .intensity = l.intensity * o.dim,
                    .context = o.context,
                    .radius = l.max_distance,
                    .shadow = if (l.cast_shadows) l.shadow_color.a else 0,
                    .kind = .directional,
                    .direction = v2(-@sin(g.rot), @cos(g.rot)),
                    .height = l.height,
                    .size = l.size_deg,
                    .filter = l.shadow_filter,
                    .smooth = l.shadow_filter_smooth,
                    .shadow_color = l.shadow_color,
                    .light_mask = l.light_mask,
                    .shadow_mask = l.shadow_mask,
                }) catch @panic("oom");
            }
        }
    }
    {
        var it = w.query(.{ G, LightOccluder2D }).chunks();
        var pts: std.ArrayList(Vec2) = .empty;
        defer pts.deinit(alloc);
        while (it.next()) |ch| {
            for (ch.slice(G), ch.slice(LightOccluder2D)) |g, occ| {
                if (occ.polygon.len < 2) continue;
                pts.clearRetainingCapacity();
                const cs = @cos(g.rot);
                const sn = @sin(g.rot);
                for (occ.polygon) |p| {
                    const q = p.mul(g.scale);
                    pts.append(alloc, v2(g.pos.x + q.x * cs - q.y * sn - o.shift.x, g.pos.y + q.x * sn + q.y * cs - o.shift.y)) catch break;
                }
                gx.addOccluder(.{ .points = pts.items, .closed = occ.closed, .shadow_layers = occ.shadow_layers, .context = o.context });
            }
        }
    }
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ PointLight2D, DirectionalLight2D, LightOccluder2D, CanvasModulate };

/// The textures of a lit sprite or mesh. Each map is read with the UVs and wrap of the diffuse texture.
pub const CanvasTexture = struct {
    diffuse: *const gfx.Texture,
    /// The normal map: red is +x, green is up on the screen, blue is out of it, as most tools write it.
    /// Without one the pixel is lit as a flat surface facing every light.
    normal: ?*const gfx.Texture = null,
    /// The specular map: its rgb times `specular_color` is the colour of the highlight, a texel with alpha
    /// below one half has none. Without one there is no highlight.
    specular: ?*const gfx.Texture = null,
    specular_color: Color = .white,
    /// The exponent of the highlight, 1 to 255: `max(dot(N, H), 0) ^ specular_shininess`, with H halfway
    /// between the direction to the light and the viewer.
    specular_shininess: f32 = 32,
};

/// Draws `tex` into `r` on `world` (the canvas of the lit world pass), its normal map on `normals` (the
/// canvas of the pass that draws the graph's `normal` target) and its specular map on `speculars` (the
/// canvas of the pass that draws the `specular` target, null for a graph without one) with the same
/// transform and z. The sprite is lit by the lights whose `light_mask` shares a bit with `light_layers`
/// (0 is every light). Where the sprite is opaque and has no normal or specular map it overwrites the
/// normal with a flat one and the specular with none, so each pixel is lit by the topmost sprite.
pub fn drawSprite(o: struct { world: *gfx.Canvas, normals: *gfx.Canvas, speculars: ?*gfx.Canvas, tex: CanvasTexture, r: Rect, tint: Color, light_layers: u8 }) void {
    drawQuad(o.world, o.normals, o.speculars, o.tex, .{ .rect = o.r, .tint = o.tint, .light_layers = o.light_layers });
}

/// A textured rectangle for `drawQuad`. The UVs run over the corners: `uv0` is the top left of `rect`
/// and `uv1` the bottom right, so swapping the two mirrors the texels.
pub const Quad = struct {
    rect: Rect,
    uv0: Vec2 = .{},
    uv1: Vec2 = .{ .x = 1, .y = 1 },
    tint: Color = .white,
    light_layers: u8 = 0,
    wrap: gfx.Wrap = .clamp,
};

const flat_normal = Color{ .r = 0.5, .g = 0.5, .b = 1, .a = 0 };
const no_specular = Color{ .r = 0, .g = 0, .b = 0, .a = 0 };

/// A canvas that draws a map of the sprite on the transform and z of the sprite's canvas.
const Borrowed = struct {
    xf: gfx.Xform,
    z: i32,
    modulate: Color,

    fn begin(cv: *gfx.Canvas, world: *const gfx.Canvas) Borrowed {
        const was: Borrowed = .{ .xf = cv.xf, .z = cv.z, .modulate = cv.modulate };
        cv.xf = world.xf;
        cv.z = world.z;
        cv.modulate = .white;
        return was;
    }

    fn end(was: Borrowed, cv: *gfx.Canvas) void {
        cv.xf = was.xf;
        cv.z = was.z;
        cv.modulate = was.modulate;
    }
};

/// `drawSprite` for a part of the texture. The normal map is read with the same UVs and wrap as the
/// diffuse texture, and its x is mirrored when the UVs run right to left and its y when they run
/// bottom to top; the transform of `world` then turns the normals with the sprite, so a mirrored or turned
/// sprite is lit from the right side. The specular map is read the same way. Without `normals`, the diffuse
/// texture is still lit, as by a sprite without a normal map.
pub fn drawQuad(world: *gfx.Canvas, normals: ?*gfx.Canvas, speculars: ?*gfx.Canvas, tex: CanvasTexture, q: Quad) void {
    const was_lit = world.lit;
    const was_mask = world.light_layers;
    world.lit = true;
    world.light_layers = q.light_layers;
    quadOn(world, tex.diffuse, q, q.tint);
    world.lit = was_lit;
    world.light_layers = was_mask;
    const e = q.rect.end();
    const pts = [4]Vec2{ q.rect.pos, v2(e.x, q.rect.pos.y), e, v2(q.rect.pos.x, e.y) };
    const uvs = [4]Vec2{ q.uv0, v2(q.uv1.x, q.uv0.y), q.uv1, v2(q.uv0.x, q.uv1.y) };
    const cover = q.tint.a * world.modulate.a;
    if (normals) |nc| {
        const was = Borrowed.begin(nc, world);
        if (tex.normal) |n| {
            nc.normalQuad(.{ .tex = n, .wrap = q.wrap, .p = pts, .uv = uvs, .flip_x = q.uv1.x < q.uv0.x, .flip_y = q.uv1.y < q.uv0.y });
        } else {
            nc.fillQuad(.{ .tex = tex.diffuse, .wrap = q.wrap, .p = pts, .uv = uvs, .colour = flat_normal, .coverage = cover });
        }
        was.end(nc);
    }
    if (tex.specular != null) {
        world.specular_drawn = true;
        if (speculars == null and normals != null) world.specular_unmet = true;
    }
    if (speculars) |sc| {
        const was = Borrowed.begin(sc, world);
        if (tex.specular) |sp| {
            sc.specularQuad(.{ .tex = sp, .wrap = q.wrap, .p = pts, .uv = uvs, .colour = tex.specular_color, .shininess = tex.specular_shininess });
        } else {
            sc.fillQuad(.{ .tex = tex.diffuse, .wrap = q.wrap, .p = pts, .uv = uvs, .colour = no_specular, .coverage = cover });
        }
        was.end(sc);
    }
}

fn quadOn(cv: *gfx.Canvas, tex: *const gfx.Texture, q: Quad, col: Color) void {
    const e = q.rect.end();
    cv.quadWrap(.{ .tex = tex, .repeat = q.wrap, .p = .{ q.rect.pos, v2(e.x, q.rect.pos.y), e, v2(q.rect.pos.x, e.y) }, .uv = .{ q.uv0, v2(q.uv1.x, q.uv0.y), q.uv1, v2(q.uv0.x, q.uv1.y) }, .col = .{ col, col, col, col } });
}

/// `drawSprite` for a triangle mesh: `world` gets the mesh with `tex.diffuse`, `normals` the same
/// triangles with `tex.normal` (vertex colours do not tint normals) and `speculars` with `tex.specular`, all
/// with the transform and z of `world`; the transform turns the normals with the mesh. The UVs address
/// every texture.
pub fn drawMesh(o: struct { world: *gfx.Canvas, normals: ?*gfx.Canvas, speculars: ?*gfx.Canvas, tex: CanvasTexture, wrap: gfx.Wrap, verts: []const gfx.MeshVertex, indices: []const u32, light_layers: u8 }) void {
    const was_lit = o.world.lit;
    const was_mask = o.world.light_layers;
    o.world.lit = true;
    o.world.light_layers = o.light_layers;
    o.world.mesh(o.tex.diffuse, o.wrap, o.verts, o.indices);
    o.world.lit = was_lit;
    o.world.light_layers = was_mask;
    drawMaps(.{ .world = o.world, .normals = o.normals, .speculars = o.speculars, .tex = o.tex, .wrap = o.wrap, .verts = o.verts, .turns = null, .indices = o.indices });
}

/// The maps of `drawMesh` without the diffuse mesh, for a game that draws the diffuse mesh itself. `turns`
/// is one 2 x 2 matrix per vertex, row by row, that turns the normal of the map before the transform of
/// `world` does (a skinned mesh turns each normal with its bones); null leaves the normals as the map has them.
pub fn drawMaps(o: struct { world: *gfx.Canvas, normals: ?*gfx.Canvas, speculars: ?*gfx.Canvas, tex: CanvasTexture, wrap: gfx.Wrap, verts: []const gfx.MeshVertex, turns: ?[]const [4]f32, indices: []const u32 }) void {
    const cover = o.world.modulate.a;
    if (o.normals) |nc| {
        const was = Borrowed.begin(nc, o.world);
        if (o.tex.normal) |n| {
            nc.normalMesh(.{ .tex = n, .wrap = o.wrap, .verts = o.verts, .turns = o.turns, .indices = o.indices });
        } else {
            nc.fillMesh(.{ .tex = o.tex.diffuse, .wrap = o.wrap, .verts = o.verts, .indices = o.indices, .colour = flat_normal, .coverage = cover });
        }
        was.end(nc);
    }
    if (o.tex.specular != null) {
        o.world.specular_drawn = true;
        if (o.speculars == null and o.normals != null) o.world.specular_unmet = true;
    }
    if (o.speculars) |sc| {
        const was = Borrowed.begin(sc, o.world);
        if (o.tex.specular) |sp| {
            sc.specularMesh(.{ .tex = sp, .wrap = o.wrap, .verts = o.verts, .indices = o.indices, .colour = o.tex.specular_color, .shininess = o.tex.specular_shininess });
        } else {
            sc.fillMesh(.{ .tex = o.tex.diffuse, .wrap = o.wrap, .verts = o.verts, .indices = o.indices, .colour = no_specular, .coverage = cover });
        }
        was.end(sc);
    }
}

// ------------------------------------------------------------------------------ the renderer

const Gpu = struct {
    ready: bool = false,
    supported: bool = false,
    warned: bool = false,
    map_img: sg.Image = .{},
    map_att: sg.View = .{},
    map_tex: sg.View = .{},
    seg_img: sg.Image = .{},
    seg_tex: sg.View = .{},
    lev_img: sg.Image = .{},
    lev_att: sg.View = .{},
    lev_tex: sg.View = .{},
    shader: sg.Shader = .{},
    pipe: sg.Pipeline = .{},
    lev_shader: sg.Shader = .{},
    lev_pipe: sg.Pipeline = .{},
    smp_fetch: sg.Sampler = .{},
    smp_lin: sg.Sampler = .{},
    flat_lit_img: sg.Image = .{},
    flat_lit: sg.View = .{},
    flat_normal_img: sg.Image = .{},
    flat_normal: sg.View = .{},
    flat_specular_img: sg.Image = .{},
    flat_specular: sg.View = .{},
};
const Seg = gfx.OccluderSegment;

/// The most views one frame builds shadows for: the outputs of a game, or the views of an editor.
pub const max_views = @max(@import("rendergraph/plan.zig").max_outputs, gfx.max_views);

/// The view the shadow maps are built for.
pub const View = struct {
    eye: Vec2,
    zoom: f32,
    w: f32,
    h: f32,
    /// The editor's Scene view: lights of the context preview count.
    ctx: bool,
};

/// Columns of the shadow map of a point light: a small light needs fewer rays for the same px between two.
fn columnsFor(range: f32) f32 {
    return if (range >= 512) map_columns else if (range >= 192) map_columns / 2 else map_columns / 4;
}

fn pointVisible(l: gfx.Light, v: View) bool {
    const sx = l.pos.x - v.eye.x;
    const sy = l.pos.y - v.eye.y;
    return !(@abs(sx) - l.radius > v.w * 0.5 / v.zoom or @abs(sy) - l.radius > v.h * 0.5 / v.zoom);
}

fn segDistance(p: Vec2, s: Seg) f32 {
    const e = s.b.sub(s.a);
    const l2 = e.x * e.x + e.y * e.y;
    const t = if (l2 > 0) std.math.clamp(((p.x - s.a.x) * e.x + (p.y - s.a.y) * e.y) / l2, 0, 1) else 0;
    const q = s.a.add(e.scale(t));
    return @sqrt((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y));
}

/// Builds the shadow maps of the lights each of the views shows: every output of the game, or every view
/// of an editor. Call it outside a pass, once per frame, before the steps of any view; `Run.view` is the
/// index in `views`. The map is uploaded once per frame, so at most `max_views` views share its
/// `max_shadow_lights` rows. A point light's map depends on the view only through the context preview, so
/// views that see the same occluders share its row; a directional light has a row for each view. Does
/// nothing when no light casts a shadow.
pub fn buildShadows(gx: *gfx.Gfx, views: []const View) void {
    const st = &gx.lights2d;
    for (&st.row_of) |*list| list.clearRetainingCapacity();
    st.rows_used = 0;
    var stats: Stats = .{};
    defer st.stats = stats;
    st.ensureGpu();
    const gpu = &st.gpu;
    const lights = gx.lights.items;
    var row_light: [max_shadow_lights]u32 = undefined;
    var row_view: [max_shadow_lights]u8 = undefined;
    var want: u32 = 0;
    var context_segments = false;
    for (gx.occluder_segments.items) |s| context_segments = context_segments or s.context;
    for (lights, 0..) |l, i| {
        var shared_rows = [2]i8{ -1, -1 };
        for (views, 0..) |vw, o| {
            const casts = l.shadow > 0 and (!l.context or vw.ctx) and (l.kind == .directional or pointVisible(l, vw));
            const shared = &shared_rows[@intFromBool(context_segments and vw.ctx)];
            var row: i8 = -1;
            if (casts and l.kind == .point and shared.* >= 0) {
                row = shared.*;
            } else if (casts) {
                if (want < max_shadow_lights) {
                    row = @intCast(want);
                    row_light[want] = @intCast(i);
                    row_view[want] = @intCast(o);
                }
                want += 1;
                if (l.kind == .point) shared.* = row;
            }
            st.row_of[o].append(alloc, row) catch return;
        }
    }
    if (want == 0) return;
    if (!gpu.supported) {
        if (!gpu.warned) log.warn("gfx: warning: soft shadows need a 32 bit float render target, the lights draw without shadows\n", .{});
        gpu.warned = true;
        for (st.row_of[0..views.len]) |*list| @memset(list.items, -1);
        return;
    }
    st.rows_used = @min(want, max_shadow_lights);

    st.all_segs.clearRetainingCapacity();
    for (gx.occluders.items) |o| {
        const e = o.end();
        const c = [4]Vec2{ o.pos, v2(e.x, o.pos.y), e, v2(o.pos.x, e.y) };
        for (0..4) |k| st.all_segs.append(alloc, .{ .a = c[k], .b = c[(k + 1) % 4], .mask = 1 }) catch return;
    }
    st.all_segs.appendSlice(alloc, gx.occluder_segments.items) catch return;

    const texels = st.seg_texels;
    for (0..st.rows_used) |r| {
        const l = lights[row_light[r]];
        const rv = views[row_view[r]];
        const half_diag = 0.5 * @sqrt(rv.w * rv.w + rv.h * rv.h) / rv.zoom * 1.05;
        const base = r * max_segments;
        var n: usize = 0;
        var dropped: u32 = 0;
        const dir_to = if (l.kind == .directional) l.direction.scale(-1).normalized() else Vec2{};
        const perp = v2(-dir_to.y, dir_to.x);
        for (st.all_segs.items) |s| {
            if (s.mask & l.shadow_mask == 0 or !segmentCounts(s, rv.ctx)) continue;
            if (l.kind == .point) {
                if (segDistance(l.pos, s) > l.radius) continue;
            } else {
                const ua = s.a.sub(rv.eye).dot(perp);
                const ub = s.b.sub(rv.eye).dot(perp);
                if (@max(ua, ub) < -half_diag or @min(ua, ub) > half_diag) continue;
                const sa = s.a.sub(rv.eye).dot(dir_to);
                const sb = s.b.sub(rv.eye).dot(dir_to);
                if (@min(sa, sb) > l.radius) continue;
            }
            if (n == max_segments) {
                dropped += 1;
                continue;
            }
            texels[base + n] = .{ s.a.x, s.a.y, s.b.x, s.b.y };
            n += 1;
        }
        stats.segments += @intCast(n);
        stats.dropped += dropped;
        if (l.kind == .point) {
            st.row_uniform[r * 3] = .{ l.pos.x, l.pos.y, l.radius, 0 };
            st.row_uniform[r * 3 + 1] = .{ 0, 0, @floatFromInt(n), 0 };
            st.row_uniform[r * 3 + 2] = .{ columnsFor(l.radius), 0, 0, 0 };
        } else {
            st.row_uniform[r * 3] = .{ rv.eye.x, rv.eye.y, l.radius, 1 };
            st.row_uniform[r * 3 + 1] = .{ dir_to.x, dir_to.y, @floatFromInt(n), half_diag };
            st.row_uniform[r * 3 + 2] = .{ map_columns, 0, 0, 0 };
        }
    }
    stats.rows = st.rows_used;

    sg.writeImageTransient(.{
        .src = .{ .data = .{ .ptr = st.seg_texels.ptr, .size = st.seg_texels.len * @sizeOf([4]f32) }, .bytes_per_row = max_segments * 16 },
        .dst = .{ .image = gpu.seg_img },
        .size = .{ .width = max_segments, .height = max_shadow_lights, .num_slices = 1 },
    });
    var pa = sg.PassAction{};
    pa.colors[0] = .{ .load_action = .DONTCARE, .store_action = .STORE };
    var at = sg.Attachments{};
    var rep_n: u32 = 0;
    while (rep_n < st.bench_repeat) : (rep_n += 1) {
        at.colors[0] = gpu.map_att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyPipeline(gpu.pipe);
        var fsp = std.mem.zeroes(shd.ShadowParams);
        fsp.info = .{ 0, @floatFromInt(st.rows_used), 0, 0 };
        @memcpy(fsp.rows[0 .. max_shadow_lights * 3], st.row_uniform[0 .. max_shadow_lights * 3]);
        sg.applyUniforms(shd.UB_shadow_params, sg.asRange(&fsp));
        var bind = sg.Bindings{};
        bind.views[shd.VIEW_seg_tex] = gpu.seg_tex;
        bind.samplers[shd.SMP_seg_smp] = gpu.smp_fetch;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();

        // The levels: the min and max depth of 2^k columns from each texel, so a pixel looks at a whole
        // window of the map in a few fetches.
        at.colors[0] = gpu.lev_att;
        sg.beginPass(.{ .action = pa, .attachments = at });
        sg.applyPipeline(gpu.lev_pipe);
        var lp = std.mem.zeroes(shd.LevelParams);
        lp.info = .{ 0, @floatFromInt(st.rows_used), levels, 0 };
        @memcpy(lp.rows[0 .. max_shadow_lights * 3], st.row_uniform[0 .. max_shadow_lights * 3]);
        sg.applyUniforms(shd.UB_level_params, sg.asRange(&lp));
        bind = .{};
        bind.views[shd.VIEW_map_tex] = gpu.map_tex;
        bind.samplers[shd.SMP_map_smp] = gpu.smp_fetch;
        sg.applyBindings(bind);
        sg.draw(0, 3, 1);
        sg.endPass();
    }
}

pub const Run = struct {
    gfx: *gfx.Gfx,
    pipe: sg.Pipeline,
    vbuf: sg.Buffer,
    /// World to clip space.
    xf: [4]f32,
    eye: Vec2,
    zoom: f32,
    w: f32,
    h: f32,
    /// First vertex of the quad of light 0 (six per light), and of the quad that covers the view.
    light_first: u32,
    view_quad: u32,
    lit: ?sg.View,
    normal: ?sg.View,
    specular: ?sg.View,
    /// The pass target is stored bottom up (OpenGL).
    flipped: bool,
    ctx: bool,
    /// The index of this view in the `views` of the frame's `buildShadows`.
    view: u8 = 0,

    /// Draws the lights of the frame additively into the pass that is open.
    pub fn run(a: Run) void {
        const st = &a.gfx.lights2d;
        if (st.specular_wanted and a.specular == null) st.warnNoSpecularTarget();
        const gpu = &st.gpu;
        const lights = a.gfx.lights.items;
        if (lights.len == 0) return;
        const repeat = st.bench_repeat;
        sg.applyPipeline(a.pipe);
        const u = &a.gfx.uniforms;
        u.apply(.{ .slot = shd.UB_vs_params, .data = sg.asRange(&shd.VsParams{ .xform = a.xf }) });
        var rep_n: u32 = 0;
        while (rep_n < repeat) : (rep_n += 1) {
            for (lights, 0..) |l, i| {
                if (l.context and !a.ctx) continue;
                if (l.kind == .point) {
                    const sx = l.pos.x - a.eye.x;
                    const sy = l.pos.y - a.eye.y;
                    if (@abs(sx) - l.radius > a.w * 0.5 / a.zoom or @abs(sy) - l.radius > a.h * 0.5 / a.zoom) continue;
                }
                const row: i32 = if (i < st.row_of[a.view].items.len) st.row_of[a.view].items[i] else -1;
                var f = std.mem.zeroes(shd.FsParams);
                const e = l.intensity;
                f.light = .{ l.pos.x, l.pos.y, l.radius, if (l.kind == .point) 0 else 1 };
                f.color = .{ l.color.r * e, l.color.g * e, l.color.b * e, l.height };
                f.shape = .{ l.falloff, l.size, l.smooth, switch (l.filter) {
                    .hard => 0,
                    .soft => 1,
                } };
                f.shadow = .{ l.shadow_color.r, l.shadow_color.g, l.shadow_color.b, l.shadow };
                const dir_to = if (l.kind == .directional) l.direction.scale(-1).normalized() else Vec2{};
                if (l.kind == .directional) f.light = .{ a.eye.x, a.eye.y, l.radius, 1 };
                f.dirx = .{ dir_to.x, dir_to.y, if (row >= 0 and l.kind == .directional) st.row_uniform[@as(usize, @intCast(row)) * 3 + 1][3] else 0, @floatFromInt(row) };
                const cols: f32 = if (row >= 0) st.row_uniform[@as(usize, @intCast(row)) * 3 + 2][0] else map_columns;
                f.misc = .{ @floatFromInt(l.light_mask), if (a.flipped) 1 else 0, cols, shadow_bias };
                u.apply(.{ .slot = shd.UB_fs_params, .data = sg.asRange(&f) });
                if (!u.drawable()) continue;
                var bind = sg.Bindings{};
                bind.vertex_buffers[0] = a.vbuf;
                bind.views[shd.VIEW_shadow_tex] = if (gpu.supported) gpu.map_tex else gpu.flat_lit;
                bind.views[shd.VIEW_lit_tex] = a.lit orelse gpu.flat_lit;
                bind.views[shd.VIEW_normal_tex] = a.normal orelse gpu.flat_normal;
                bind.views[shd.VIEW_specular_tex] = a.specular orelse gpu.flat_specular;
                bind.views[shd.VIEW_levels_tex] = if (gpu.supported) gpu.lev_tex else gpu.flat_lit;
                bind.samplers[shd.SMP_fetch_smp] = gpu.smp_fetch;
                bind.samplers[shd.SMP_smp] = gpu.smp_lin;
                sg.applyBindings(bind);
                sg.draw(if (l.kind == .point) a.light_first + @as(u32, @intCast(i)) * 6 else a.view_quad, 6, 1);
            }
        }
    }
};

test "lights2d: gather turns components into lights, occluder edges and a canvas tint" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator });
    defer gx.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx };
    defer link.deinit();
    var w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = &link });
    defer w.deinit();
    const G = transform.GlobalTransform2D;
    const poly = [_]Vec2{ v2(0, 0), v2(10, 0), v2(10, 10) };
    _ = w.spawn(.{ G{ .pos = v2(5, 6) }, PointLight2D{ .range = 90, .cast_shadows = true, .size = 3 } });
    _ = w.spawn(.{ G{ .pos = v2(5, 6) }, PointLight2D{ .enabled = false } });
    _ = w.spawn(.{ G{ .rot = std.math.pi / 2.0 }, DirectionalLight2D{ .intensity = 0.5 } });
    _ = w.spawn(.{ G{ .pos = v2(100, 0) }, LightOccluder2D{ .polygon = &poly, .shadow_layers = 4 } });
    gather(&w, 1);
    try std.testing.expectEqual(@as(usize, 2), gx.lights.items.len);
    var point: ?gfx.Light = null;
    var dir: ?gfx.Light = null;
    for (gx.lights.items) |l| if (l.kind == .point) {
        point = l;
    } else {
        dir = l;
    };
    try std.testing.expectEqual(@as(f32, 90), point.?.radius);
    try std.testing.expectEqual(@as(f32, 1), point.?.shadow);
    try std.testing.expectEqual(@as(f32, 3), point.?.size);
    try std.testing.expectEqual(@as(f32, 5), point.?.pos.x);
    try std.testing.expect(@abs(dir.?.direction.x + 1) < 1e-5 and @abs(dir.?.direction.y) < 1e-5);
    try std.testing.expectEqual(@as(usize, 3), gx.occluder_segments.items.len);
    try std.testing.expectEqual(@as(u32, 4), gx.occluder_segments.items[0].mask);
    try std.testing.expectEqual(@as(f32, 100), gx.occluder_segments.items[0].a.x);
}

test "lights2d: a world drawn for the context preview is shifted, dimmed and seen only by the Scene view" {
    const gx = try gfx.Gfx.create(.{ .gpa = std.testing.allocator });
    defer gx.destroy();
    var link: ecs.RunLink = .{ .gpa = std.testing.allocator, .gfx = gx };
    defer link.deinit();
    var w = try ecs.World.init(.{ .gpa = std.testing.allocator, .threads = 0, .link = &link });
    defer w.deinit();
    const G = transform.GlobalTransform2D;
    const poly = [_]Vec2{ v2(0, 0), v2(10, 0), v2(10, 10) };
    _ = w.spawn(.{ G{ .pos = v2(100, 50) }, PointLight2D{ .intensity = 0.8 } });
    _ = w.spawn(.{ G{ .pos = v2(100, 50) }, LightOccluder2D{ .polygon = &poly } });
    gatherWorld(.{ .gfx = gx, .w = &w, .alpha = 1, .context = true, .shift = v2(40, 20), .dim = 0.5 });
    try std.testing.expectEqual(@as(usize, 1), gx.lights.items.len);
    const l = gx.lights.items[0];
    try std.testing.expect(l.context);
    try std.testing.expectEqual(@as(f32, 60), l.pos.x);
    try std.testing.expectEqual(@as(f32, 30), l.pos.y);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), l.intensity, 1e-6);
    try std.testing.expectEqual(@as(usize, 3), gx.occluder_segments.items.len);
    const sg0 = gx.occluder_segments.items[0];
    try std.testing.expect(sg0.context);
    try std.testing.expectEqual(@as(f32, 60), sg0.a.x);
    try std.testing.expect(segmentCounts(sg0, true));
    try std.testing.expect(!segmentCounts(sg0, false));
    try std.testing.expect(segmentCounts(.{ .a = .{}, .b = .{} }, false));
}
