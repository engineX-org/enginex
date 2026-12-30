//! The built-in 2D drawing: a `Sprite2D` component and the soft 2D lights, drawn from scene data by the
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
//! The render hook records every `Sprite2D` into the canvas of its layer, ordered by `z`, after the lights,
//! occluders and canvas modulate of the world are gathered (`lights2d.install`). Sprites with the same `z` draw in
//! the order of the scene: by scene id, then the entities without one in the order they were made. A lit sprite goes through the
//! lights pass of a graph that has one with `soft = true` and a `normals` layer (`lights2d.drawQuad`),
//! else it is a plain textured quad. A world without these components draws nothing.
//!
//! Every `TileMap2D` (`tilemap2d`) is drawn in the same order, by `z` and then scene order, as if it were a sprite.
//!
//! A `Parallax2D` on a sprite makes it scroll at a factor of the camera's motion. It reads the views that `gfx`
//! holds, which the camera system sets in its render hook (the hook of `camera2d` runs first, whatever the install order).
const Assets = @import("Assets.zig");
const ecs = @import("ecs/ecs.zig");
const gfx = @import("gfx.zig");
const lights2d = @import("lights2d.zig");
const m = @import("math.zig");
const reflect = @import("scene/reflect.zig");
const scene_components = @import("scene/components.zig");
const std = @import("std");
const tilemap2d = @import("tilemap2d.zig");
const transform = @import("transform.zig");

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
pub const Sprite2D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"2d";
    pub const scene_derives = .{transform.PrevTransform2D};
    pub const scene_hints = .{
        .texture = .{ .asset = .texture },
        .layer = .{ .pick = .layer },
        .pivot = .{ .step = 1, .pivot_of = .{ .rect = "region", .texture = "texture" } },
        .normal_layer = .{ .pick = .layer, .group = "Lighting" },
        .normal_texture = .{ .asset = .texture, .group = "Lighting" },
        .specular_layer = .{ .group = "Lighting" },
        .specular_texture = .{ .asset = .texture, .group = "Lighting" },
        .specular_color = .{ .group = "Lighting" },
        .specular_shininess = .{ .group = "Lighting" },
        .light_layers = .{ .bits = lights2d.light_bits, .group = "Lighting" },
        .lit = .{ .group = "Lighting" },
    };
    /// Path of the image under the asset root. An empty path draws nothing.
    texture: []const u8 = "",
    /// The part of the texture to draw, in texels from its top left. A rect with no area is the whole texture.
    /// A `SpriteAnimator2D` on the entity sets it each frame.
    region: Rect = .{},
    /// The point of the sprite that sits at the entity's position, in texels from the centre of the region, y down:
    /// (0, 0) is the centre, (0, h / 2) the middle of the bottom edge of a region h texels high, (-w / 2, -h / 2)
    /// the top left corner. A texel is one world unit at scale 1, so the pivot scales with the entity. A flip
    /// mirrors the pivot with the texels: `flip_x` negates `pivot.x` and `flip_y` negates `pivot.y`, so the same
    /// point of the image stays at the entity's position.
    pivot: Vec2 = .{},
    /// Mirror the texels inside the region's rectangle.
    flip_x: bool = false,
    flip_y: bool = false,
    /// Multiplies the colour of the texels.
    modulate: Color = .white,
    /// Draw order within the layer: higher is in front. Sprites with the same `z` draw in scene order: by scene
    /// id, then the entities without one in the order they were made.
    z: i32 = 0,
    /// The render graph layer the sprite draws into. A name the graph lacks logs a warning and draws nothing.
    layer: []const u8 = "world",
    /// The layer whose canvas draws the normal map, for a graph with soft lights.
    normal_layer: []const u8 = "normals",
    /// A normal map the size of `texture`, read with the same region and flips. Its x is mirrored for `flip_x` and
    /// its y for `flip_y`, and it turns with the sprite's rotation and scale sign. Empty is a flat sprite.
    normal_texture: []const u8 = "",
    /// The layer whose canvas draws the specular map, for a graph whose lights pass has a `specular` target.
    specular_layer: []const u8 = "speculars",
    /// A specular map the size of `texture`, read with the same region and flips. Empty is no highlight.
    /// Its rgb times `specular_color` is the colour of the highlight, a texel with alpha below one half has none.
    specular_texture: []const u8 = "",
    /// Multiplies the rgb of `specular_texture` to give the colour of the highlight.
    specular_color: Color = .white,
    /// The exponent of the highlight, 1 to 255: `max(dot(N, H), 0) ^ specular_shininess`, with H halfway
    /// between the direction to the light (which has the light's `height`) and the viewer.
    specular_shininess: f32 = 32,
    /// Lights whose `light_mask` shares a bit with this touch the sprite; 0 is every light.
    light_layers: u8 = 0,
    /// Lights touch the sprite. Off, it is drawn as its texture shows.
    lit: bool = true,
    /// `nearest` reads the nearest texel, for sharp pixel art. `linear` blends neighbouring texels and stays half a
    /// texel inside `region`, so the rest of a sheet does not bleed in.
    filter: Filter = .nearest,
    visible: bool = true,
};

/// Which edges of a `Parallax2D` sprite stay outside the view on one axis.
pub const Cover = enum {
    none,
    /// The sprite's top (left) edge is not drawn inside the view: it is moved up (left) until it is at the view's edge.
    low,
    /// The sprite's bottom (right) edge is not drawn inside the view: it is moved down (right) until it is at the view's edge.
    high,
    both,
};

/// Makes the `Sprite2D` on the same entity scroll at a factor of the camera's motion. The sprite is drawn
/// where its transform puts it plus `(view - origin) * (1 - factor)`, so it sits at its own place when the
/// view is at `origin`, and on the screen it moves by `factor` times what the view moves. A factor of 1
/// pins the sprite to the world, 0 pins it to the screen, and a factor between them makes it a far layer.
/// It moves the sprite it is on only; the entity's transform is not changed.
///
/// `cover_x` and `cover_y` keep a sprite that is at least as big as the view on that axis from leaving a gap at the
/// view's edge, however the factor moves it (a tall backdrop whose top must not sink below the top of the screen).
///
/// `repeat` tiles the sprite: a period above 0 on an axis draws copies at multiples of it, enough to cover the view
/// at any camera position. On a layer with `per_output` in the graph, each output draws the sprite from its own view
/// (split screen); on any other layer the sprite is drawn once, from output 0.
pub const Parallax2D = struct {
    pub const scene_group = "Rendering";
    pub const scene_dims = .@"2d";
    pub const scene_hints = .{
        .factor = .{ .step = 0.01 },
    };
    /// On each axis, the sprite moves on the screen by this times what the view moves. 1 pins it to the world,
    /// 0 to the screen.
    factor: Vec2 = .{ .x = 0.5, .y = 0.5 },
    /// The view centre in world units at which the sprite sits where its transform puts it.
    origin: Vec2 = .{},
    /// The distance in world units between copies on each axis; 0 draws one copy on that axis.
    repeat: Vec2 = .{},
    /// Which of the sprite's left (`low`) and right (`high`) edges stay at or past the view's edge. It applies
    /// only while the sprite is at least as wide as the view.
    cover_x: Cover = .none,
    /// Which of the sprite's top (`low`) and bottom (`high`) edges stay at or past the view's edge. It applies
    /// only while the sprite is at least as high as the view.
    cover_y: Cover = .none,

    fn base(px: Parallax2D, o: struct { gx: *gfx.Gfx, t: transform.Transform2D, quad: Rect, output: u8 }) Vec2 {
        const view = o.gx.outputView(o.output);
        var at = o.t.pos.add(view.center.sub(px.origin).mul(Vec2.one.sub(px.factor)));
        const half = m.v2(o.gx.frame.canvas.x, o.gx.frame.canvas.y).scale(0.5 / @max(view.zoom, 1e-6));
        const size = o.quad.size.mul(.{ .x = @abs(o.t.scale.x), .y = @abs(o.t.scale.y) });
        const lo = o.quad.pos.mul(o.t.scale);
        at.x = covered(.{ .base = at.x, .low_offset = lo.x, .extent = size.x, .view_lo = view.center.x - half.x, .view_hi = view.center.x + half.x, .mode = px.cover_x });
        at.y = covered(.{ .base = at.y, .low_offset = lo.y, .extent = size.y, .view_lo = view.center.y - half.y, .view_hi = view.center.y + half.y, .mode = px.cover_y });
        return at;
    }

    /// Where `output` draws a sprite at `t` whose rectangle is `quad` (`quadOf`): its position with the
    /// shift and the cover of this parallax. With `repeat` it is the copy nearest the middle of the view.
    pub fn drawnAt(px: Parallax2D, o: struct { gx: *gfx.Gfx, t: transform.Transform2D, quad: Rect, output: u8 }) Vec2 {
        const centre = o.gx.outputView(o.output).center;
        var at = px.base(.{ .gx = o.gx, .t = o.t, .quad = o.quad, .output = o.output });
        if (px.repeat.x > 0) at.x -= @round((at.x - centre.x) / px.repeat.x) * px.repeat.x;
        if (px.repeat.y > 0) at.y -= @round((at.y - centre.y) / px.repeat.y) * px.repeat.y;
        return at;
    }
};

comptime {
    reflect.validate(Sprite2D, "Sprite2D");
    reflect.validate(Parallax2D, "Parallax2D");
}

/// The components a scene file can hold; `scene.builtin_components` registers them for every game.
pub const components = .{ Sprite2D, Parallax2D };

pub fn quadOf(sp: Sprite2D, tex: *const gfx.Texture) lights2d.Quad {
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
    const pivot = v2(if (sp.flip_x) -sp.pivot.x else sp.pivot.x, if (sp.flip_y) -sp.pivot.y else sp.pivot.y);
    return .{
        .rect = .{ .pos = reg.size.scale(0.5).add(pivot).scale(-1), .size = reg.size },
        .uv0 = a,
        .uv1 = b,
        .tint = sp.modulate,
        .light_layers = sp.light_layers,
        .wrap = if (sp.filter == .nearest) .clamp_nearest else .clamp,
    };
}

pub fn drawIn(o: struct { assets: *Assets, cv: *gfx.Canvas, normals: ?*gfx.Canvas = null, speculars: ?*gfx.Canvas = null, t: transform.Transform2D, sp: Sprite2D }) void {
    const cv = o.cv;
    const t = o.t;
    const sp = o.sp;
    if (!sp.visible or sp.texture.len == 0) return;
    const tex = o.assets.texture(sp.texture);
    const q = quadOf(sp, tex);
    const was = .{ cv.xf, cv.z, cv.lit };
    cv.xf = was[0].mul(gfx.Xform.make(t.pos, t.rot, t.scale));
    cv.z = sp.z;
    if (sp.lit) {
        const n: ?*const gfx.Texture = if (o.normals != null and sp.normal_texture.len > 0) o.assets.texture(sp.normal_texture) else null;
        const spec: ?*const gfx.Texture = if (sp.specular_texture.len > 0) o.assets.texture(sp.specular_texture) else null;
        lights2d.drawQuad(cv, o.normals, o.speculars, .{ .diffuse = tex, .normal = n, .specular = spec, .specular_color = sp.specular_color, .specular_shininess = sp.specular_shininess }, q);
    } else {
        cv.lit = false;
        cv.quadWrap(.{ .tex = tex, .repeat = q.wrap, .p = .{ q.rect.pos, v2(q.rect.end().x, q.rect.pos.y), q.rect.end(), v2(q.rect.pos.x, q.rect.end().y) }, .uv = .{ q.uv0, v2(q.uv1.x, q.uv0.y), q.uv1, v2(q.uv0.x, q.uv1.y) }, .col = @splat(q.tint) });
    }
    cv.xf = was[0];
    cv.z = was[1];
    cv.lit = was[2];
}

/// Installs the lights of the world and registers the render hook that records every `Sprite2D` in the
/// canvas of its layer. The hook runs after the cameras gave `gfx` their views and the lights were gathered, whatever order
/// the modules are installed in. Calling it again does nothing.
pub fn install(w: *ecs.World) void {
    lights2d.install(w);
    w.addRenderHook(.draw, drawHook);
}

/// The key that orders what is drawn at one `z`: the entity's scene id, else, after every scene id, the order it was made
/// in. The sprites of a world draw in this order, and a game that draws its own things in the same canvas sorts them by it
/// to get the same order (`DrawList`). `scene_id` is the entity's `scene.SceneId.id`, null for an entity without one.
pub fn orderKey(w: *const ecs.World, ent: ecs.Entity, scene_id: ?u32) u64 {
    return if (scene_id) |id| id else (@as(u64, 1) << 32) + w.spawnOrder(ent);
}

/// Things to draw, collected with their `orderKey` and read back in that order. Keep one between frames: it reuses its memory.
pub fn DrawList(P: type) type {
    return struct {
        const Self = @This();
        pub const ListItem = struct { key: u64, p: P };

        list: std.ArrayList(ListItem) = .empty,

        pub fn clear(s: *Self) void {
            s.list.clearRetainingCapacity();
        }

        pub fn deinit(s: *Self) void {
            s.list.deinit(std.heap.c_allocator);
        }

        pub fn add(s: *Self, key: u64, p: P) void {
            s.list.append(std.heap.c_allocator, .{ .key = key, .p = p }) catch @panic("oom");
        }

        /// The items by key, equal keys in the order they were added.
        pub fn sorted(s: *Self) []const ListItem {
            std.mem.sort(ListItem, s.list.items, {}, lessKey);
            return s.list.items;
        }

        fn lessKey(_: void, a: ListItem, b: ListItem) bool {
            return a.key < b.key;
        }
    };
}

const Item = struct {
    key: u64,
    t: transform.Transform2D,
    what: union(enum) {
        sprite: struct { sp: *const Sprite2D, plx: ?Parallax2D },
        map: ecs.Entity,
    },
};

const Ordered = struct {
    gpa: std.mem.Allocator,
    list: std.ArrayList(Item) = .empty,

    fn of(w: *ecs.World) *Ordered {
        if (w.resource(Ordered)) |s| return s;
        w.insertResource(Ordered{ .gpa = w.alloc });
        return w.resource(Ordered).?;
    }

    pub fn deinit(self: *Ordered) void {
        self.list.deinit(self.gpa);
    }
};

fn lessItem(_: void, a: Item, b: Item) bool {
    return a.key < b.key;
}

fn drawHook(w: *ecs.World, alpha: f32) void {
    const gx = gfx.Gfx.of(w) orelse return;
    const loaded = Assets.of(w) orelse return;
    const G = transform.GlobalTransform2D;
    const P = transform.PrevTransform2D;
    const ordered = &Ordered.of(w).list;
    ordered.clearRetainingCapacity();
    var it = w.query(.{ G, ?P, Sprite2D, ?Parallax2D, ?scene_components.SceneId }).chunks();
    while (it.next()) |ch| {
        const prevs = ch.slice(P);
        const parallax = ch.slice(Parallax2D);
        const ids = ch.slice(scene_components.SceneId);
        for (ch.entities(), ch.slice(G), ch.slice(Sprite2D), 0..) |ent, g, *sp, i| {
            const t = if (prevs.len > 0) G.interpolate(prevs[i], g, alpha) else g.local();
            const key = orderKey(w, ent, if (ids.len > 0) ids[i].id else null);
            ordered.append(w.alloc, .{ .key = key, .t = t, .what = .{ .sprite = .{ .sp = sp, .plx = if (parallax.len > 0) parallax[i] else null } } }) catch @panic("oom");
        }
    }
    if (w.resource(tilemap2d.Grids)) |grids| grids.sweep(w);
    var maps = w.query(.{ G, ?P, tilemap2d.TileMap2D, ?scene_components.SceneId }).chunks();
    while (maps.next()) |ch| {
        const prevs = ch.slice(P);
        const ids = ch.slice(scene_components.SceneId);
        for (ch.entities(), ch.slice(G), 0..) |ent, g, i| {
            const t = if (prevs.len > 0) G.interpolate(prevs[i], g, alpha) else g.local();
            const key = orderKey(w, ent, if (ids.len > 0) ids[i].id else null);
            ordered.append(w.alloc, .{ .key = key, .t = t, .what = .{ .map = ent } }) catch @panic("oom");
        }
    }
    std.mem.sort(Item, ordered.items, {}, lessItem);
    for (ordered.items) |item| {
        const what = switch (item.what) {
            .map => |ent| {
                const map = tilemap2d.Map.of(w, ent) orelse continue;
                map.draw(.{ .gx = gx, .assets = loaded, .at = item.t });
                continue;
            },
            .sprite => |s| s,
        };
        if (what.plx) |px| {
            drawParallax(gx, loaded, item.t, what.sp.*, px);
            continue;
        }
        const sp = what.sp.*;
        const normals: ?*gfx.Canvas = if (sp.lit and gx.lights2d.soft_used) gx.tryLayer(sp.normal_layer, 0) else null;
        const speculars: ?*gfx.Canvas = if (sp.lit and gx.lights2d.soft_used) gx.tryLayer(sp.specular_layer, 0) else null;
        drawIn(.{ .assets = loaded, .cv = gx.layer(sp.layer), .normals = normals, .speculars = speculars, .t = item.t, .sp = sp });
    }
}

fn drawParallax(gx: *gfx.Gfx, loaded: *Assets, at: transform.Transform2D, sp: Sprite2D, px: Parallax2D) void {
    if (!sp.visible or sp.texture.len == 0) return;
    const outputs: u8 = if (gx.layerIsPerOutput(sp.layer)) gx.outputCount() else 1;
    const quad = quadOf(sp, loaded.texture(sp.texture)).rect;
    const size = quad.size.mul(.{ .x = @abs(at.scale.x), .y = @abs(at.scale.y) });
    const reach = size.scale(0.5).length();
    for (0..outputs) |o| {
        const out: u8 = @intCast(o);
        const view = gx.outputView(out);
        const base = px.base(.{ .gx = gx, .t = at, .quad = quad, .output = out });
        const half = m.v2(gx.frame.canvas.x, gx.frame.canvas.y).scale(0.5 / @max(view.zoom, 1e-6));
        const tiles_x = tiles(base.x, view.center.x, px.repeat.x, half.x + reach);
        const tiles_y = tiles(base.y, view.center.y, px.repeat.y, half.y + reach);
        const cv = gx.layerFor(sp.layer, out);
        const normals: ?*gfx.Canvas = if (sp.lit and gx.lights2d.soft_used) gx.tryLayer(sp.normal_layer, out) else null;
        const speculars: ?*gfx.Canvas = if (sp.lit and gx.lights2d.soft_used) gx.tryLayer(sp.specular_layer, out) else null;
        var ix: u32 = 0;
        while (ix < tiles_x.count) : (ix += 1) {
            var iy: u32 = 0;
            while (iy < tiles_y.count) : (iy += 1) {
                var t = at;
                t.pos = m.v2(base.x + (tiles_x.first + @as(f32, @floatFromInt(ix))) * px.repeat.x, base.y + (tiles_y.first + @as(f32, @floatFromInt(iy))) * px.repeat.y);
                drawIn(.{ .assets = loaded, .cv = cv, .normals = normals, .speculars = speculars, .t = t, .sp = sp });
            }
        }
    }
}

fn covered(o: struct { base: f32, low_offset: f32, extent: f32, view_lo: f32, view_hi: f32, mode: Cover }) f32 {
    if (o.mode == .none or o.extent < o.view_hi - o.view_lo) return o.base;
    var b = o.base;
    if (o.mode == .low or o.mode == .both) {
        const lo = b + o.low_offset;
        if (lo > o.view_lo) b -= lo - o.view_lo;
    }
    if (o.mode == .high or o.mode == .both) {
        const hi = b + o.low_offset + o.extent;
        if (hi < o.view_hi) b += o.view_hi - hi;
    }
    return b;
}

const max_tiles: f32 = 64;

fn tiles(base: f32, centre: f32, period: f32, reach: f32) struct { first: f32, count: u32 } {
    if (period <= 0) return .{ .first = 0, .count = 1 };
    const nearest = -@round((base - centre) / period);
    const n = @min(@ceil(reach / period), max_tiles);
    return .{ .first = nearest - n, .count = @intFromFloat(2 * n + 1) };
}
