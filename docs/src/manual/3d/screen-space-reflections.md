# Screen-space reflections

Screen-space reflections let glossy surfaces reflect what the camera sees.
Where a ray misses or leaves the picture, the reflection of the sky stays
([Sky, ambient light and
reflections](environment.md#sky-ambient-light-and-reflections)),
so there is no hole.

Add an `ssr` stage to the graph after the blended meshes, with a target of its
own, and point the tonemap, or the temporal pass, at that target:

```zig
{{#include ../../../snippets/screen_space_reflections.zon:target}}
```

```zig
{{#include ../../../snippets/screen_space_reflections.zon:passes}}
```

`reads` is the lit scene colour, read through its resolve when it is
multisampled, and optionally the ambient occlusion map of the opaque pass.
`color` is a single-sample `rgba16f` target of the same size. The graph needs
the `sky` stage, because the reflections replace the environment's specular
light. Without it the plan warns, and the stage copies its input:

```text
gfx: warning: pass 'ssr': screen space reflections replace the environment's specular light, and the graph has no sky stage, so no environment lights the meshes: the pass copies the scene
```

`ctx.gfx.addToGraph(.ssr)` puts the stage and its target into a running graph,
switched off. `ctx.gfx.setStage(.{ .s = .ssr, .on = true })` or the
Screen-space reflections checkbox of the Render Graph panel switches it on
([Quality settings](../quality-settings.md)). A graph without the stage, a
stage that is off and a scene without an `Environment` draw no screen-space
reflections.

The `Environment` holds the settings:

```zig
{{#include ../../../snippets/screen_space_reflections.scene:fields}}
```

| `Environment` field    | Default | Meaning                                                                                                                    |
| ---------------------- | ------- | -------------------------------------------------------------------------------------------------------------------------- |
| `ssr_max_steps`        | 64      | Steps of the march, 8 to 256. The stride is the ray's length on the screen over this, at least one pixel.                 |
| `ssr_fade_in`          | 0.15    | Metres of ray from the surface over which the reflection fades in, which hides the contact line.                          |
| `ssr_fade_out`         | 2.0     | Exponent of the fade towards the end of the ray: the reflection is `1 - (distance / length)^fade_out` strong. 0 does not fade. |
| `ssr_depth_tolerance`  | 0.2     | Metres behind a surface within which a ray counts as hitting it. A ray that goes farther behind goes on.                  |
| `ssr_roughness_cutoff` | 0.5     | Surfaces rougher than this get no reflection. It fades out over the last 30 %.                                            |
| `ssr_half_resolution`  | off     | Traces at half the size of the picture and upsamples the result.                                                          |

## How it looks

The stage draws the opaque meshes of the camera a second time, without
lights, to get their normals and roughness, then marches each ray in screen
space. A rough surface takes a blurred reflection and a mirror stays sharp.
The reflection fades with the ray's length, near the edge of the screen, with
the roughness towards the cutoff, and for rays that head back at the camera.
The result takes the place of the environment's specular light where a ray
hit, in proportion to how sure the hit is.

A still camera gives the same picture every frame. With TAA or FSR2 in the
graph the start of each ray changes every frame and their history averages
it. The stage goes in front of them, so they take the reflections as part of
the scene. `render_scale` below 1 shrinks the stage's images with the scene's.

## Limits

- Anything the picture does not show is not reflected. A mirror shows the
  environment where an object is behind the camera or off the screen.
- The stride can skip an object thinner than a few pixels at 64 steps on a
  long ray.
- Reflected silhouettes are soft, by about 3 pixels.
- Blended surfaces draw before the stage, so they show in reflections and get
  none. A blended surface in front of a glossy one gets the reflection added
  to the whole pixel.
- The sky behind opaque surfaces gets no reflection. An orthographic camera
  gets none.

## Cost

A graph without the stage pays nothing. The stage switched off costs a copy of
the scene. Switched on, it costs a fixed part, the second mesh pass and the
filters, and the trace, which grows with `ssr_max_steps` and with the glossy
surface in view. MSAA does not change the cost.
