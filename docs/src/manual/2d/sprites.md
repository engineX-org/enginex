# Sprites

`enginex.sprite2d` draws sprites and 2D lights from scene files, with no drawing
code in the game. Its components are built in, so every game registers them. A
game opts in by installing the module on its world. The engine then draws the
world every frame, before the game's `render` callback, which keeps the HUD.

```zig
{{#include ../../../snippets/sprites.zig:install}}
```

In a 2D build `e.installDefaults(ctx.world)` makes the same three calls and
also installs the [timers](../time.md#timers) and the [UI](../ui.md). The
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

The [components reference](../../reference/components.md#sprite2d) lists every
field of `Sprite2D` with its default.

At scale 1 a texel is one world unit. At camera zoom 1 a world unit is one
canvas unit. The canvas has the base size of the `.view` of `project.zon`, 1280 by 720
units by default, fitted to the window as
[Canvas units](../text.md#canvas-units) explains. A texel is therefore one
screen pixel only when the framebuffer has one pixel per unit, such as a 1280
by 720 window with the default policy. A zoom of 2 draws each texel over 2
canvas units. For pixel art, set `.scale = .integer` in the `.view` of `project.zon`, so a canvas
unit is a whole number of pixels and every texel at a whole zoom has the same
size on screen. `ctx.canvasSize()` is the canvas size, and a world layer at
zoom `z` shows `canvasSize()` over `z` in world units. `camera2d.fit`, in
[2D cameras](cameras.md#fitting-a-board), sets the zoom that shows a whole
board. The entity's `Transform2D` scales and
turns the sprite around its pivot. A `PrevTransform2D` makes the sprite move
smoothly between ticks. The scene derives it, and `transform.install2D` and
`physics2d.install` save it each tick.

## Spawning a sprite from code

`world.spawn` makes the same sprite as a scene file does:

```zig
{{#include ../../../snippets/sprites.zig:spawn}}
```

Like the scene loader, `world.spawn`, `world.add` and their `Commands`
versions add the components that the new ones derive (`scene_derives`, and what
those derive in turn). A `Transform2D` gets its
`GlobalTransform2D`, which already holds the world transform, under the parent
too for an entity with a `ChildOf`. A `Sprite2D` gets its `PrevTransform2D`.
The sprite is drawn at its place from its first frame. A sprite with a
`SpriteAnimator2D` shows its clip's frame on the frame it is spawned, also when
a system spawns it after the animators stepped.

## Lit sprites

A lit sprite goes through the soft lights when the graph has a soft `lights`
pass and a layer named by `normal_layer`. The colour goes into the lit world
canvas and the normal map into the normals canvas, with the same quad, region
and flips. Without them the sprite is a plain textured quad, lit by the classic
lights of the canvas when `lit` is set. The graph needs a `normals` layer and
pass, a `normal` target and a soft `lights` pass, as
[2D lights](lights.md) shows. The template made by `enginex init --2d` has
them, and its crate and its lamp, which is off, are scene entities.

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
of a `Sprite2D`, unlit and dimmed, in place of the marker. In a clone of the
engine, `zig build sprite2d` runs the example in `examples/sprite2d`.
