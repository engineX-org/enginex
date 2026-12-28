# Sprites

`enginex.sprite2d` draws sprites and 2D lights from scene files, with no drawing
code in the game. Its components are built in, so every game registers them. A
game opts in by installing the module on its world. The engine then draws the
world every frame, before the game's `render` callback, which keeps the HUD.

```zig
{{#include ../../../snippets/sprites.zig:install}}
```

In a 2D build `e.installDefaults(ctx.world)` makes the same three calls. The
scene file then holds the sprites and the lights:

```zig
{{#include ../../../snippets/sprites.scene:entities}}
```

`sprite2d.components` is `Sprite2D` and `Parallax2D`. `lights2d.components` is
`PointLight2D`, `DirectionalLight2D`, `LightOccluder2D` and `CanvasModulate`. A
game that has its own `Sprite` component can register it next to them. The
render hook of `sprite2d.install` runs after the one of `lights2d.install`,
which gathers the lights, occluders and canvas modulate. It then records every
`Sprite2D` into the canvas of its layer.

## Sprite2D

| Field                | Default            | Meaning                                                                                                                                                                                                                                                                                                                                                   |
| -------------------- | ------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `texture`            | empty              | Image path under the asset root. An empty path draws nothing.                                                                                                                                                                                                                                                                                             |
| `region`             | `.{ 0, 0, 0, 0 }`  | Part of the texture in texels (x, y, w, h). A region with no area is the whole texture. A sprite animator sets it each frame.                                                                                                                                                                                                                             |
| `pivot`              | `.{ 0, 0 }`        | The texel of the region that sits at the entity's position, in texels from the centre of the region, y down. `.{ 0, h / 2 }` is the middle of the bottom edge of a region h texels high, `.{ -w / 2, -h / 2 }` the top left corner. It scales with the entity. `flip_x` negates `pivot.x` and `flip_y` negates `pivot.y`, so the same point of the image stays at the entity. |
| `flip_x`, `flip_y`   | false              | Mirror the texels inside the sprite's rectangle.                                                                                                                                                                                                                                                                                                          |
| `modulate`           | white              | Tint.                                                                                                                                                                                                                                                                                                                                                     |
| `z`                  | 0                  | Draw order inside the layer, higher in front. Sprites with the same `z` draw in scene order: by scene id, then the entities without one in the order they were made.                                                                                                                                                                                    |
| `layer`              | `"world"`          | The canvas layer that draws the sprite.                                                                                                                                                                                                                                                                                                                   |
| `normal_layer`       | `"normals"`        | The layer that draws the normal map.                                                                                                                                                                                                                                                                                                                      |
| `normal_texture`     | empty              | Normal map with the size of `texture`. It is read with the same region and flips as `texture`. Its x is mirrored for `flip_x` and its y for `flip_y`, and it turns with the sprite's rotation and scale sign.                                                                                                                                            |
| `specular_layer`     | `"speculars"`      | The layer that draws the specular map.                                                                                                                                                                                                                                                                                                                    |
| `specular_texture`   | empty              | Specular map with the size of `texture`, read with the same region and flips. Its rgb times `specular_color` is the colour of the highlight. A texel with alpha below one half has none. Empty is no highlight.                                                                                                                                         |
| `specular_color`     | white              | Multiplies the map.                                                                                                                                                                                                                                                                                                                                       |
| `specular_shininess` | 32                 | Exponent of the highlight, 1 to 255.                                                                                                                                                                                                                                                                                                                      |
| `light_layers`       | 0                  | Bits 0 to 7 tested against a light's `light_mask`. 0 is every light.                                                                                                                                                                                                                                                                                      |
| `lit`                | true               | Lights touch the sprite. Off, it shows its texture as it is.                                                                                                                                                                                                                                                                                              |
| `filter`             | `.nearest`         | `.nearest` reads whole texels, so a region never shows its neighbours. `.linear` smooths a scaled sprite and keeps the region half a texel off its edge.                                                                                                                                                                                                 |
| `visible`            | true               | Off, the sprite is not drawn.                                                                                                                                                                                                                                                                                                                             |

At scale 1 a texel is one world unit. The entity's `Transform2D` scales and
turns the sprite around its pivot. A `PrevTransform2D` makes the sprite move
smoothly between ticks. The scene derives it, and `transform.install2D` and
`physics2d.install` save it each tick.

## Lit sprites

A lit sprite goes through the soft lights when the graph has a soft `lights`
pass and a layer named by `normal_layer`. The colour goes into the lit world
canvas and the normal map into the normals canvas, with the same quad, region
and flips. Without them the sprite is a plain textured quad, lit by the classic
lights of the canvas when `lit` is set. The graph needs a `normals` layer and
pass, a `normal` target and a soft `lights` pass, as
[2D lights](lights.md) shows. The template made by `enginex init --2d` has
them, and its crate and lamp are scene entities.

## Parallax

A `Parallax2D` on the entity makes the sprite scroll at a factor of the
camera's motion:

```zig
{{#include ../../../snippets/sprites.scene:parallax}}
```

- `factor` is per axis, default `.{ 0.5, 0.5 }`. The sprite is drawn at its
  position plus `(view - origin) * (1 - factor)`. On the screen it moves by
  `factor` times what the view moves: 1 pins it to the world, 0 to the screen,
  and a value between makes a far layer. The entity's transform does not
  change.
- `origin` is the view centre at which the sprite sits where its transform puts
  it. The default is the world origin.
- `repeat` is a period in world units per axis, 0 for none. It tiles the sprite
  with copies at multiples of the period, enough to cover the view at any
  camera position.
- `cover_x` and `cover_y` are `.none`, `.low`, `.high` or `.both`. They keep a
  sprite at least as big as the view on that axis from leaving a gap at the
  view's edge. `.low` moves it up (or left) while its top (or left) edge would
  be inside the view. `.high` moves it down (or right) while its bottom (or
  right) edge would be. A sprite smaller than the view stays where the factor
  puts it.

The views are the ones the [camera system](cameras.md) gives the renderer. Its
render hook runs before the sprite hook, whatever the install order. On a layer
with `per_output` in the graph, each output draws the sprite from its own view
for split screen. On any other layer it is drawn once, from output 0.

## Drawing by hand

`lights2d.drawQuad(world, normals, speculars, tex, .{ .rect, .uv0, .uv1, .tint,
.light_layers, .wrap })`
draws a part of a texture as a lit sprite. `gfx.Wrap.clamp_nearest` clamps and
reads the nearest texel. In the editor, the context preview draws the texture
of a `Sprite2D`, unlit and dimmed, in place of the marker. `zig build sprite2d`
runs the example in `examples/sprite2d`.
