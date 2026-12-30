# Post effects

Post effects change the finished 3D image: glow, depth of field, exposure and
the curve that maps the image to the screen. Each effect is a stage of the
[render graph](../render-graph.md), and a graph without the stage draws no
effect.

## Glow

Glow spreads light from bright pixels into their surroundings. A lamp gets a
halo, and a specular glint spreads a little. A surface under the threshold
does not glow.

The glow stage sits after the temporal pass and before the tonemap. The
tonemap reads its output in place of the scene:

```zig
{{#include ../../../snippets/post.zon:glow}}
```

A game adds the stage to a graph that lacks it, then switches it on:

```zig
{{#include ../../../snippets/post.zig:enable}}
```

`addToGraph` puts the stage in, off, at the right place. It returns an error
when the graph cannot take the stage. `stageAvailability(.glow)` returns the
reason as text, or null when the stage can be switched on now. See
[Quality settings](../quality-settings.md) for the other effects that
`addToGraph` adds.

The fields of the glow sit on the scene's `Environment`:

```zig
{{#include ../../../snippets/post.scene:environment}}
```

| Field | Default | Meaning |
| --- | --- | --- |
| `glow_level_1` to `glow_level_7` | 0, 0.8, 0.4, 0.1, 0, 0, 0 | Weight of each level. Level 1 is half the size of the image, and level 7 is a 128th. |
| `glow_normalized` | false | Divides the weights by their sum. |
| `glow_intensity` | 0.3 | Scales the glow before it is blended. |
| `glow_strength` | 1.0 | Scales each level after its blur, so the glow widens and strengthens. |
| `glow_mix` | 0.05 | The share of the glow in the `mix` blend mode. |
| `glow_bloom` | 0.0 | The share of every pixel that glows, whatever its brightness. |
| `glow_blend_mode` | `.screen` | `.additive`, `.screen`, `.softlight`, `.replace` (the glow alone) or `.mix`. |
| `glow_hdr_threshold` | 1.0 | Linear brightness from which a pixel glows. |
| `glow_hdr_scale` | 2.0 | The glow fades in over this much above the threshold. |
| `glow_hdr_luminance_cap` | 12.0 | The most a pixel contributes to the glow. |
| `glow_map`, `glow_map_strength` | none, 0.8 | An image, such as a lens dirt texture, that the glow is multiplied with, and how much of it. |

- A scene without an `Environment` draws no glow.
- Levels after the last level with a weight above 0.01 are not computed.
- The camera exposure applies before the threshold, so the threshold sees
  what the camera exposes.
- `.screen` lifts colours below white and leaves brighter pixels alone.
- Memory is about 21 bytes per pixel of the image.
- A graph with the stage in it and the stage off copies the image at full
  size. A graph without the stage pays nothing.

## Depth of field

Depth of field blurs what is nearer than a near distance or farther than a
far distance. The blur grows over a transition distance until it reaches
`amount`.

The depth of field stage sits after the temporal pass and before the glow.
A game adds it the same way as the glow stage, with `addToGraph(.dof)` and
`setStage`. The stage reads the depth of the scene: a single sample depth
target, or a multisampled one that an earlier pass resolved. The graph of
this page resolves the scene's depth in its sky pass with
`.depth_resolve = .min`, and the stage reads it:

```zig
{{#include ../../../snippets/post.zon:dof}}
```

The blur settings sit on the `Camera3D` that is live:

```zig
{{#include ../../../snippets/post.scene:camera}}
```

| Field of `Camera3D.dof` | Default | Meaning |
| --- | --- | --- |
| `far`, `near` | false, false | Blur what is beyond `far_distance`, or what is nearer than `near_distance`. |
| `far_distance`, `far_transition` | 10 m, 5 m | Where the far blur begins, and the distance over which it grows to its largest. |
| `near_distance`, `near_transition` | 2 m, 1 m | Where the near blur begins, and the distance over which it grows to its largest. |
| `amount` | 0.1 | The largest blur. 1 is a radius of 64 pixels, whatever the size of the picture. |
| `shape` | `.hexagon` | `.box`, `.hexagon` or `.circle`: the shape of a blurred point. |
| `quality` | `.low` | `.very_low`, `.low`, `.medium` or `.high`: more samples at higher quality. |

- A camera with `far` and `near` off draws no blur. That is the default.
- A negative transition gives the blur of a physical lens. The blur grows with
  the distance from the focus, and it stops at 32 pixels.
- `very_low` and `low` blur at half the size of the picture, and so does the
  circle at every quality. The box and the hexagon at `medium` and `high` blur
  at full size.
- The stage runs after TAA and FSR2. Their history would blur the picture a
  second time.
- Depth of field works with a render scale below 1. The blur scales with the
  picture.

## Exposure and auto exposure

The exposure stage multiplies the scene by the exposure of the live camera.
With `auto` on, the factor follows the brightness of the image, so a dark room
and a sunlit field come out at about the same brightness.

The exposure stage sits after the depth of field stage, when the graph has
one. It sits before the glow and the tonemap:

```zig
{{#include ../../../snippets/post.zon:exposure}}
```

| Field of `Camera3D.exposure` | Default | Meaning |
| --- | --- | --- |
| `multiplier` | 1 | Multiplies the brightness of the scene. |
| `auto` | false | Follows the brightness of the image. |
| `speed` | 0.5 | How fast the exposure follows, per second. |
| `scale` | 0.4 | The mean brightness that the image keeps as it is. |
| `min_sensitivity`, `max_sensitivity` | 0, 800 | The lowest and highest sensitivity, in ISO. A dark scene is lifted up to the highest sensitivity, and a bright one is held at the lowest. |

- The brightness of a frame is the mean over all pixels of the largest colour
  channel. The stage measures the image before its own factor.
- Each frame moves `1 - exp(-speed * dt)` of the way to the target, measured
  in stops, so the pace is the same at any frame rate.
- A camera cut, a resize, `ctx.gfx.r3d.resetHistory()`, the stage coming back
  after it was off, or a view that moves more than 5 m or turns more than 0.9
  radians in one frame sets the exposure at once, with no fade.
- A device without `rgba32f` render targets logs one warning. Only the
  multiplier applies.
- The stage costs one full size read of the image, a few small passes and
  one full size multiply.

## Tonemap curves

The tonemap maps the HDR image to the screen. `Environment.tonemap` picks the
curve, and `Environment.tonemap_white` picks the scene value that maps to
white.

A scene without an `Environment` uses `.aces_fit`.

| `tonemap` | Curve | Uses `tonemap_white` |
| --- | --- | --- |
| `.aces_fit` | The fit of the ACES curve by Narkowicz. | No |
| `.linear` | No curve. The value is clamped at 1. | No |
| `.reinhard` | Reinhard's extended formula. With a white of 1 it clips like `.linear`. | Yes, at least 1 |
| `.filmic` | The filmic curve of Hable. | Yes, at least 1 |
| `.aces` | Hill's fit of the ACES reference rendering and output transform. | Yes, at least 1 |
| `.agx` | Blender's AgX inset and outset matrices around a toe and shoulder curve. It desaturates toward white instead of shifting hue. | Yes, at least 2 |

- `tonemap_white` 0 takes the default of the curve: 1, or 16.29 for `.agx`.
- A tonemap material reads the choice through the engine field `sys_tonemap`.
  The shipped tonemap material does.
