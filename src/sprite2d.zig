//! The built-in 2D drawing: a `Sprite` component and the soft 2D lights, drawn from scene data by the
//! engine. Exported as `enginex.sprite2d`.
//!
//! A game opts in by registering the components and installing the module on its world; the engine then
//! draws the world every frame, before the game's render callback:
//!
//!     scene.Registry.init(.{ Transform2D, Camera2D } ++ e.sprite2d.components)
//!     e.sprite2d.install(&world);
//!
//! A scene file then holds the sprites and lights, with no game code:
//!
//!     .{ .Transform2D = .{ .pos = .{ 0, 40 } },
//!        .Sprite2D = .{ .texture = "art/crate.png", .normal_texture = "art/crate_n.png" } },
//!     .{ .Transform2D = .{ .pos = .{ 140, -90 } }, .PointLight2D = .{ .height = 80 } },
//!
//! The render hook records every `Sprite` into the canvas of its layer, ordered by `z`, after the lights,
//! occluders and canvas modulate of the world are gathered (`lights2d.install`). A lit sprite goes through the
//! lights pass of a graph that has one with `soft = true` and a `normals` layer (`lights2d.drawQuad`),
//! else it is a plain textured quad. A world without these components draws nothing.
const std = @import("std");
const m = @import("math.zig");
const gfx = @import("gfx.zig");
const ecs = @import("ecs/ecs.zig");
const transform = @import("transform.zig");
const lights2d = @import("lights2d.zig");
const reflect = @import("scene/reflect.zig");

const Vec2 = m.Vec2;
const Color = m.Color;
const Rect = m.Rect;
const v2 = m.v2;

/// How a sprite reads its texture. `nearest` reads whole texels, so a region never mixes in the
/// texels next to it. `linear` smooths a scaled sprite; a region then keeps half a texel off its edge.
pub const Filter = enum { nearest, linear };

/// A textured sprite. Needs `Transform2D`: its position, turn and scale place the sprite, and a
/// `PrevTransform2D` next to it (derived) makes it move smoothly between ticks. The sprite is
/// `region` texels wide and high at scale 1, one world unit per texel, and `pivot` is the point of it
/// that sits at the entity's position.
pub const Sprite = struct {
    pub const scene_dims = .@"2d";
    pub const scene_name = "Sprite2D";
    pub const scene_derives = .{transform.PrevTransform2D};
    pub const scene_hints = .{
        .texture = .{ .asset = .texture },
        .normal_texture = .{ .asset = .texture },
        .layer = .{ .pick = .layer },
        .normal_layer = .{ .pick = .layer },
        .light_mask = .{ .bits = lights2d.light_bits },
    };
    /// Path of the image under the asset root. An empty path draws nothing.
    texture: []const u8 = "",
    /// The part of the texture to draw, in texels from its top left. A rect with no area is the whole texture.
    region: Rect = .{},
    /// Fractions of the region: (0.5, 0.5) is its centre, (0.5, 1) the middle of its bottom edge.
    pivot: Vec2 = .{ .x = 0.5, .y = 0.5 },
    /// Mirror the texels inside the region's rectangle.
    flip_x: bool = false,
    flip_y: bool = false,
    modulate: Color = .white,
    /// Draw order within the layer: higher is in front.
    z: i32 = 0,
    layer: []const u8 = "world",
    /// The layer whose canvas draws the normal map, for a graph with soft lights.
    normal_layer: []const u8 = "normals",
    /// A normal map the size of `texture`, read with the same region and flips. Empty is a flat sprite.
    normal_texture: []const u8 = "",
    /// Lights whose `cull_mask` shares a bit with this touch the sprite; 0 is every light.
    light_mask: u8 = 0,
    /// Lights touch the sprite. Off, it is drawn as its texture shows.
    lit: bool = true,
    filter: Filter = .nearest,
    visible: bool = true,
};

comptime {
    reflect.validate(Sprite, "Sprite");
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{Sprite};

pub fn quadOf(sp: Sprite, tex: *const gfx.Texture) lights2d.Quad {
    const whole = sp.region.size.x <= 0 or sp.region.size.y <= 0;
    const reg: Rect = if (whole) .{ .size = tex.size() } else sp.region;
    var a = v2(reg.pos.x / tex.w, reg.pos.y / tex.h);
    var b = v2((reg.pos.x + reg.size.x) / tex.w, (reg.pos.y + reg.size.y) / tex.h);
    if (sp.filter == .linear and !whole) {
        a = a.add(v2(0.5 / tex.w, 0.5 / tex.h));
        b = b.sub(v2(0.5 / tex.w, 0.5 / tex.h));
    }
    if (sp.flip_x) std.mem.swap(f32, &a.x, &b.x);
    if (sp.flip_y) std.mem.swap(f32, &a.y, &b.y);
    return .{
        .rect = .{ .pos = reg.size.mul(sp.pivot).scale(-1), .size = reg.size },
        .uv0 = a,
        .uv1 = b,
        .tint = sp.modulate,
        .light_mask = sp.light_mask,
        .wrap = if (sp.filter == .nearest) .clamp_nearest else .clamp,
    };
}

/// Records one sprite at `t` into `cv`. `normals` is the canvas that draws the normal map of a lit sprite.
pub fn drawIn(cv: *gfx.Canvas, normals: ?*gfx.Canvas, t: transform.Transform2D, sp: Sprite) void {
    if (!sp.visible or sp.texture.len == 0) return;
    const tex = gfx.texture(sp.texture);
    const q = quadOf(sp, tex);
    const was = .{ cv.xf, cv.z, cv.lit };
    cv.xf = was[0].mul(gfx.Xform.make(t.pos, t.rot, t.scale));
    cv.z = sp.z;
    if (sp.lit) {
        const n: ?*const gfx.Texture = if (normals != null and sp.normal_texture.len > 0) gfx.texture(sp.normal_texture) else null;
        lights2d.drawQuad(cv, normals, .{ .diffuse = tex, .normal = n }, q);
    } else {
        cv.lit = false;
        cv.quadWrap(tex, q.wrap, .{ q.rect.pos, v2(q.rect.end().x, q.rect.pos.y), q.rect.end(), v2(q.rect.pos.x, q.rect.end().y) }, .{ q.uv0, v2(q.uv1.x, q.uv0.y), q.uv1, v2(q.uv0.x, q.uv1.y) }, @splat(q.tint));
    }
    cv.xf = was[0];
    cv.z = was[1];
    cv.lit = was[2];
}

/// Installs the lights of the world and registers the render hook that records every `Sprite` in the
/// canvas of its layer. Call it once per world, after `transform.install`; the sprite animator
/// (`anim.install`) steps before the hook reads `Sprite.region`.
pub fn install(w: *ecs.World) void {
    lights2d.install(w);
    w.addRenderHook(drawHook);
}

fn drawHook(w: *ecs.World, alpha: f32) void {
    const G = transform.GlobalTransform2D;
    const P = transform.PrevTransform2D;
    var it = w.query(.{ G, ?P, Sprite }).chunks();
    while (it.next()) |ch| {
        const prevs = ch.slice(P);
        for (ch.slice(G), ch.slice(Sprite), 0..) |g, sp, i| {
            const t = if (prevs.len > 0) G.interpolate(prevs[i], g, alpha) else g.local();
            const cv = gfx.layer(sp.layer);
            const normals: ?*gfx.Canvas = if (sp.lit and lights2d.soft_used) gfx.tryLayer(sp.normal_layer, 0) else null;
            drawIn(cv, normals, t, sp);
        }
    }
}
