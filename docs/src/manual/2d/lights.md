# 2D lights

`enginex.lights2d` lights a 2D game with point and directional lights. Shadows
come from occluder polygons and soften with the size of the light. Sprites can
have normal maps, specular maps and light masks.

## Turn on soft lights

A game opts in with `soft = true` on the `lights` pass of its render graph:

```zig
{{#include ../../../snippets/lights_2d.zon:passes}}
```

`lit` is the second target of the world pass. The lights pass reads the light
mask of each pixel from it. `normal` is an `rgba8` target cleared to
`.{ 0.5, 0.5, 1, 0 }` that holds the normal maps. Both are optional. Without
`soft = true` the pass draws the classic lights: a linear falloff and hard
shadows from the `ctx.gfx.occluders` rectangles. A 3D game has no `lights` pass
and pays nothing for it. The graph made by `enginex init --2d` has soft lights,
and in a clone of the engine `zig build lights2d` runs the example in
`examples/lights2d`. The [render graph](../render-graph.md) page explains
passes and targets.

## Ambient light

The `modulate` field of the composite pass is the ambient light: a lit pixel
shows `albedo * (modulate + lights)`. A `modulate` below 1 shows art darker than
it was drawn until a light reaches it. The graph made by `enginex init --2d`
starts with a white `modulate` and its lamp off, so sprites show as drawn. To
light a scene, lower the ambient light and turn lights on. The `Ambient` swatch
of the editor's toolbar and the Render Graph panel edit `modulate`. Unlit in
the toolbar shows the Scene view with a `modulate` of 1 and no lights, see
[Ambient and Unlit](../editor.md#ambient-and-unlit).

A `CanvasModulate` component gives one scene its own ambient light. While the
world has one, each frame draws the composite pass with the component's
`color` as the `modulate`. The `modulate` of the graph stays as it is. A scene
without a `CanvasModulate` draws with the `modulate` of the graph, and so does
the frame after the component is removed. A game that does not use the ECS
calls `ctx.gfx.setFrameModulate` each frame for the same result.

## Lights and occluders

Each light and occluder is a component on an entity with a `Transform2D`. The
spawn or the scene load adds its `GlobalTransform2D`. `lights2d.install(&world)`
adds a render hook that turns them into the lights and occluders of the frame.
`sprite2d.install` and `skel2d.install` call it for you.

```zig
{{#include ../../../snippets/lights_2d.zig:spawn}}
```

The [components reference](../../reference/components.md#pointlight2d) lists
the fields of `PointLight2D`, `DirectionalLight2D`, `LightOccluder2D` and
`CanvasModulate` with their defaults.

A game that does not use the ECS fills `ctx.gfx.lights` itself and calls
`ctx.gfx.addOccluder` for each polygon.

## How a pixel is lit

A light adds `colour * intensity * falloff * facing * shadow` to a pixel. The
falloff is `(1 - distance / range) ^ falloff`.

- `facing` is 1 for a sprite without a normal map. With one it is
  `max(N.L, 0)`, with `L = normalize(to_light_xy, height)`. A normal map has red
  for +x, green for up the screen and blue for out of the screen. A light at
  `height` 0 does not light a flat normal at all, so raise it for normal mapped
  sprites.
- `lights2d.drawSprite(.{ .world, .normals, .speculars, .tex, .r, .tint,
  .light_layers })`
  draws a lit sprite by hand. The colour goes into the lit world canvas and the
  normal map into the normals canvas. `speculars` is null for a graph without a
  specular target. `lights2d.drawQuad(world, normals, speculars, tex, quad)`
  draws a part of a texture the same way, and `lights2d.drawMesh` draws a
  triangle mesh.
- `light_layers` sets `Canvas.light_layers`: bits 0 to 7 that a light's
  `light_mask` is tested against. 0 is every light. Light masks are 8 bits wide
  because the lit target is an `rgba8` image.
- An occluder blocks a light when `shadow_layers & shadow_mask != 0`.

## Soft shadows

`size` is the radius of a point light in px. For a directional light,
`size_deg` is its angular radius in degrees. The half width of the penumbra at a
pixel is `size * (receiver - blocker) / blocker`, or
`tan(size_deg) * (receiver - blocker)` for a directional light, plus
`shadow_filter_smooth`. A shadow is sharp at the foot of its occluder and widens
away from it. `shadow_filter = .hard` ignores the penumbra and cuts the edge on
one shadow map ray.

The limits:

- Up to 32 lights cast shadows in a frame
  (`lights2d.max_shadow_lights`). More lights still light, without shadows.
- A light sees at most 1024 occluder edges within its range
  (`lights2d.max_segments`) and drops the rest.
- A point light's shadow map has 2048 rays for a range of 512 px or more, 1024
  from 192 px, and 512 below that. With `size` 0 the shadow edge is as wide as
  the gap between two rays.
- A directional light has a shadow map for each view that shows it. The map
  covers that view plus 5 %. `max_distance` is how far from the view an
  occluder may be and still cast a shadow into it.
- `lights2d.shadow_bias` (1.5 px) keeps a surface from shadowing itself where it
  meets its polygon.

## Specular highlights

A `specular` target adds highlights. It is an `rgba8` target cleared to zero:

```zig
{{#include ../../../snippets/lights_2d_specular.zon:target}}
```

A canvas pass of the `speculars` layer draws it, and the lights pass names it:

```zig
{{#include ../../../snippets/lights_2d_specular.zon:passes}}
```

`Sprite2D.specular_texture` is read with the sprite's region and flips. Its rgb
times `specular_color` is the colour of the highlight. `specular_shininess`, 1
to 255, is the exponent of `max(N.H, 0)`, where H is halfway between the
direction to the light and the viewer. The `height` of the light sets how
strongly the normals show.

A sprite without a specular map has no highlight. Where it is opaque it
overwrites the normal with a flat one and the specular with none, so each pixel
is lit by the topmost sprite. `Mesh2D` and `Skeleton2D` take `specular_art`,
`specular_color` and `specular_shininess` the same way. A graph without the
target logs one line that names what to add. `examples/sprite2d` in the engine
repository has such a graph.
