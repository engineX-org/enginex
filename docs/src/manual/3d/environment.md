# Environment

The `Environment` component holds what surrounds a 3D scene: the sky, the
ambient light and reflections it casts, the fog, and the settings of the
lighting effects. A scene has one, on any entity. The renderer uses the first
enabled one it finds. The component is for 3D scenes, so a 2D project's
editor does not offer it.

Each effect has one switch, its stage in the render graph. The `Environment`
holds its parameters and has no switch of its own, so a stage that is on shows
the effect in every scene with an `Environment` ([3D
effects](../quality-settings.md#3d-effects)).
This page has the sky, ambient occlusion and the distance fog. The effects
with their own stages have their own pages:

- [Volumetric fog](volumetric-fog.md)
- [Screen-space reflections](screen-space-reflections.md)
- [Indirect light](indirect-light.md): screen-space indirect lighting and SDFGI
- [Post effects](post.md): glow, depth of field, exposure and the tonemap curve

## Colours

Every `Color` is sRGB as written, in a scene file (`"6e8bb3"` or
`.{ 0.43, 0.55, 0.7 }`) and in Zig:

```zig
{{#include ../../../snippets/environment.zig:colours}}
```

`Color.hex` and the scene parser store each channel over 255 and convert
nothing. A colour is the same number whichever way it is written, and the
Inspector shows and saves what is stored.

- 2D draws a colour as it is. A sprite, text, the UI and a 2D light show the
  colour they were given.
- 3D lights with the linear value. The renderer converts each colour it
  lights with once, when it uploads it, with `Color.toLinear()`: the sRGB
  transfer function on each channel, alpha unchanged. A channel above 1
  follows the same curve. `Color.fromLinear(r, g, b)` goes the other way, for
  a colour whose linear value is known. The tonemap converts the lit image back
  to sRGB for the window.
- 3D converts the `color` of the three lights; the `Environment` colours
  `zenith`, `horizon`, `ground`, `ground_horizon`, `ambient_color`,
  `fog_color`, `volumetric_fog_albedo` and `volumetric_fog_emission`; and the
  `albedo` and `emission` of a `FogVolume`.
- 3D does not convert the parameters of a `.material` file. They are numbers
  for the shader and linear as always: `base_color`, `emissive` and any
  `// @color` parameter. The glTF factors and textures keep their own rules.

A colour of 0.5 therefore lights with 0.21. To light with a known linear value
`L`, write `Color.fromLinear(L, L, L)` or the numbers of its sRGB form. A
uniform sky of colour `C` lights a white matte floor with `C.toLinear()`. A
sun of colour `C` and intensity `I` lights a white matte surface with
`C.toLinear() * I * N.L / pi`.

## Sky, ambient light and reflections

Add a `sky` stage to the graph after the opaque pass, with the same `color`
and `depth`, and an `Environment` to the scene:

```zig
{{#include ../../../snippets/environment.zon:sky}}
```

```zig
{{#include ../../../snippets/environment.scene:sky}}
```

Without the stage, or without the component, the meshes get a fixed sky and
ground ambient light and no sky is drawn.

The sky fields of the `Environment` are in the [components
reference](../../reference/components.md#environment), with their defaults.

The first `DirectionalLight3D` of the scene places and colours the sun's
disc. The disc is darker towards its edge and fades over the outer third of
its radius. At the default exposure and tonemap it shows as a bright gradient;
a `sun_energy` near 10 puts all of it past the shoulder of the tonemap, as a
white disc. The sun is not in the sky's ambient light or reflections: the
`DirectionalLight3D` lights the meshes.

The procedural gradient has a sky half and a ground half. With `y` the sine of
a direction's elevation, the share of the near colour is
`(1 - |y|)^(1 / curve)` above the horizon, from `horizon` towards `zenith`,
and `(1 - |y|)^(1 / ground_curve)` below it, from `ground_horizon` towards
`ground`. With the defaults the ground half uses `curve` and `horizon`. Turn
`ground_follow_horizon` off to give the ground its own colour at the horizon.
A small `ground_curve` such as 0.03 keeps that colour to a thin band. The sky
you see and the light it casts come from the same image, so one gradient
serves both. The ambient light blurs a bright band at the horizon by a few per
cent.

The engine bakes the sky on the first frame. It bakes it again only when the
sky kind, its colours, `curve`, the ground fields, the panorama or
`rotation_deg` change, so editing them in the Inspector updates the scene
live. The brightness fields bake nothing.

A material's shader reads the baked sky as a texture with
`.path = "builtin:sky"`, so a water or glass shader reflects the same sky the
engine draws. The [sky](../../reference/material-format.md#the-sky) section of
the material format shows the lookup.

The tonemap curve is `Environment.tonemap`, and the exposure is on `Camera3D`
([Post effects](post.md)). The scene has no reflection probes; see
[Screen-space reflections](screen-space-reflections.md) for reflections of
the scene itself.

## Ambient occlusion

Ambient occlusion darkens creases and contacts, where the surfaces around a
point hide part of the sky's light. It is three passes of the render graph
and three targets. A graph without them draws none.

```zig
{{#include ../../../snippets/environment.zon:ao_targets}}
```

```zig
{{#include ../../../snippets/environment.zon:ao_passes}}
```

The opaque pass lists the `ao` target in `reads`:

```zig
{{#include ../../../snippets/environment.zon:opaque}}
```

`ssao` measures, for each pixel, how much of its hemisphere the visible
surface around it hides, within `radius` metres. It reads the surface the
camera sees, so an 8 cm pole 11 cm from a wall darkens the wall, and a flat
surface stays exactly unoccluded. A near object leaves no halo on what is
behind it. `ssao_blur` averages 5 x 5 pixels, each weighted by how close its
depth is to the centre's, so the pattern goes and the edges stay. An
orthographic camera gives no occlusion.

Both are `fullscreen` passes with materials, so their settings are the
parameters of `ssao.material`. They show in the Render Graph panel and change
live. A material gives every parameter of its shader; these are the values of
hero3d:

```zig
{{#include ../../../snippets/materials/ssao.material}}
```

| `ssao.material` parameter | hero3d | Meaning                                                                                                  |
| ------------------------- | ------ | -------------------------------------------------------------------------------------------------------- |
| `radius`                  | 1.0    | Reach in metres.                                                                                         |
| `intensity`               | 1.75   | Gain on the occlusion before the power.                                                                  |
| `power`                   | 1.5    | Exponent of the result: higher darkens creases more and leaves the open parts alone.                    |
| `bias`                    | 0.01   | Share of the distance the pixel moves towards the camera, so depth rounding does not shade a flat surface. |
| `samples`                 | 6      | Pairs of taps per pixel, 1 to 16. The cost is linear in it.                                              |
| `horizon`                 | 0.06   | Cosine under which a point does not occlude. 0 shades flat surfaces a little at grazing angles.         |
| `detail`                  | 0.5    | Weight of the four neighbouring texels, for creases finer than the radius. 0 is off.                    |
| `fade_from`, `fade_to`    | 50, 300 | Distances in metres between which the occlusion fades out.                                              |

The `scale` of the `ao_raw` and `ao` targets sets the size: 0.5 is half, 1 is
full. The lit passes read `ao` with a linear filter, so at half size it can
halo a little at silhouettes. A mesh pass that lists an `r8` target in `reads`
multiplies it into the ambient and the sky's light only. Direct light,
emission and the sky are untouched. Put it on the opaque pass; a blended
surface would take the occlusion of what is behind it. With the passes
switched off in the panel, `ao` stays cleared to white and the effect is gone.

The map also multiplies the light of [SDFGI](indirect-light.md#sdfgi). With
the `ssil` stage on, the diffuse ambient light takes the smaller of the map
and the stage's own occlusion, so a crevice is not darkened twice.

The passes read the scene's multisampled `depth` through the resolve of the
depth prepass, `.depth_resolve = .min`: each pixel takes the depth of the
nearest of its samples, see [MSAA](../antialiasing.md#msaa). The opaque pass
tests against the multisampled depth, so the vertices are drawn once for the
depth and once for the colour. Without MSAA the resolve is a copy of the
depth.

`ctx.gfx.r3d.settings.debug = .ao` shows the occlusion map in place of the
picture, white where nothing is occluded. `.unlit` shows the base colour of
every mesh, as the editor's Unlit switch does. hero3d steps through the debug
views with the G key.

```zig
{{#include ../../../snippets/environment.zig:ao_view}}
```

## Distance fog

Distance fog is a part of the `Environment`. It needs no stage of its own,
not even `sky`:

```zig
{{#include ../../../snippets/environment_fog.scene:fog}}
```

The fields whose names start with `fog_` set it, as the [components
reference](../../reference/components.md#environment) lists them.

A surface's colour is mixed towards the fog colour by
`1 - exp(-density * length)`, the length of the ray from the camera through
the fog after `fog_start`. The lit passes add it at the end of their shader,
so it works with MSAA and costs a few instructions per pixel. Nothing
scatters the light of the lamps; that is the [volumetric
fog](volumetric-fog.md).
The sky is fogged as if it lay at the far plane, so with a height falloff the
horizon takes the fog colour, the zenith stays clear, and the fog meets the
sky without a seam. `fog_sky_affect = 0` leaves the sky out.
