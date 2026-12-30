# Render graph format

A render graph is a ZON file, `render.zon` by default. The
[render graph](../manual/render-graph.md) page explains how a game uses it.
The engine parses the file with `std.zon`, so an unknown field or a missing
required field is an error with the file, the line and the column. A field
without a default below is required.

## The file

| Field          | Type             | Default | Meaning                                                                                                                                 |
| -------------- | ---------------- | ------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `passes`       | list of passes   |         | The passes, in the order they run. The last one is the only `present` pass.                                                            |
| `layers`       | list of layers   | empty   | The layers the game draws into.                                                                                                         |
| `targets`      | list of targets  | empty   | The render targets.                                                                                                                     |
| `render_scale` | float            | `1.0`   | The size of the `scaled` targets as a factor of the output, 0.25 to 4. See [resolution and upscaling](../manual/resolution-and-upscaling.md). |
| `note`         | string           | `""`    | Documentation of the file. Save writes it as the first field.                                                                           |

## Layers

| Field        | Type   | Default | Meaning                                                                                                     |
| ------------ | ------ | ------- | ----------------------------------------------------------------------------------------------------------- |
| `name`       | string |         | The name of `ctx.gfx.layer(name)`. Its position in the list is its bit in `Camera2D.mask`. At most 32 layers. |
| `per_output` | bool   | `false` | Each output has its own canvas for this layer. The other layers are recorded once and drawn by every output. |

## Targets

| Field     | Type          | Default  | Meaning                                                                                                                                             |
| --------- | ------------- | -------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| `name`    | string        |          | The name passes use.                                                                                                                                |
| `format`  | enum          | `.rgba8` | `rgba8`, `rgba16f`, `rgba32f`, `r8`, `rg8`, `r16f`, `rg16f`, or `depth`, a 32 bit float depth buffer.                                               |
| `scale`   | float         | `1.0`    | The size as a factor of the output's pixels. Ignored when `size` is set.                                                                           |
| `size`    | `.{ .w, .h }` | null     | A fixed size in pixels.                                                                                                                             |
| `clear`   | 4 floats      | null     | The colour the target is cleared to when the first pass of a frame writes it. Without it the first pass loads the old content.                    |
| `samples` | integer       | `1`      | 1, 2, 4 or 8. Above 1 the target is multisampled. See [antialiasing](../manual/antialiasing.md).                                                   |
| `scaled`  | bool          | `false`  | The size also follows the graph's `render_scale`. Not with `size`.                                                                                  |
| `note`    | string        | `""`     | Documentation. The Render Graph panel shows it as a tooltip.                                                                                        |

## Passes

| Field     | Type   | Default | Meaning                                                                                                                                       |
| --------- | ------ | ------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `name`    | string |         | The name of the pass: the prefix of its uniforms and its profiler zone, `gfx.<name>`.                                                         |
| `kind`    | union  |         | One of `.canvas`, `.lights`, `.scene3d`, `.fullscreen` and `.present`, with the fields below.                                               |
| `enabled` | bool   | `true`  | `false` skips the pass's drawing. Its target is still cleared. A present pass can be switched off only when its effect copies its input then. |
| `note`    | string | `""`    | Documentation. The Render Graph panel shows it as a tooltip.                                                                                   |

### `canvas`

| Field     | Type            | Default  | Meaning                                                                  |
| --------- | --------------- | -------- | ------------------------------------------------------------------------ |
| `layer`   | string          |          | The layer it draws.                                                      |
| `targets` | list of strings |          | One target, or two for the lit world: colour and lit mask.               |
| `space`   | enum            | `.world` | `.world` draws through the view of the output, `.screen` in canvas pixels. |

### `lights`

| Field      | Type   | Default | Meaning                                                                                                                                 |
| ---------- | ------ | ------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `target`   | string |         | The target the lights are added into.                                                                                                   |
| `soft`     | bool   | `false` | Soft point and directional lights with soft shadows, normal maps and light masks. Off, the pass draws linear falloff and hard shadows. |
| `lit`      | string | `""`    | The lit mask target of the world canvas pass. A soft pass reads each pixel's light mask from it. Empty: every light lights every pixel. |
| `normal`   | string | `""`    | An `rgba8` target with the normals of the sprites, cleared to `.{ 0.5, 0.5, 1, 0 }`. Empty: no normal maps.                            |
| `specular` | string | `""`    | An `rgba8` target with the specular maps of the sprites, cleared to `.{ 0, 0, 0, 0 }`. Needs `soft = true`. Empty: no highlights.      |

### `fullscreen` and `present`

| Field      | Type            | Default | Meaning                                                                                              |
| ---------- | --------------- | ------- | ---------------------------------------------------------------------------------------------------- |
| `effect`   | string          | `""`    | A built-in effect or one the game registered. Give this or `material`.                              |
| `material` | string          | `""`    | A `.material` file, relative to the graph's folder. See [material format](material-format.md).      |
| `inputs`   | list of inputs  | empty   | `.{ .slot = "<texture slot>", .target = "<target>" }` for each texture slot of the effect. At most 8. |
| `target`   | string          |         | `fullscreen` only: the target it draws into.                                                         |
| `layers`   | list of strings | empty   | `present` only: the layers drawn on top in screen space, in order.                                  |
| `blend`    | enum            | null    | `none`, `alpha`, `add` or `premul`. Null keeps the effect's own blend.                               |
| `set`      | list            | empty   | `.{ .name = "<field>", .value = .{ ... } }`: the first values of uniform fields.                     |

### `scene3d`

A `scene3d` pass needs a project with the 3D profile.

| Field      | Type            | Default | Meaning                                                                                                                          |
| ---------- | --------------- | ------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `stage`    | enum            |         | What the pass does, see below.                                                                                                   |
| `color`    | string          | `""`    | The colour target of `opaque_pass`, `transparent_pass`, `sky`, `particles`, `velocity`, `ssr`, `ssil`, `glow`, `dof` and `exposure`. |
| `depth`    | string          | `""`    | The depth target the stage draws into or tests against. `light_binning`, `volumetric_fog`, `ssr`, `ssil`, `sdfgi`, `glow`, `dof` and `exposure` take none. |
| `reads`    | list of strings | empty   | The targets the stage samples, at most 5: shadow maps, an `r8` ambient occlusion map, the light of an `ssil` stage.              |
| `material` | string          | `""`    | A material of the `static_mesh` layout for meshes without one of their own. Required by `opaque_pass` and `transparent_pass`.   |
| `scene_copy` | bool          | `false` | `transparent_pass` only: copy `color` and `depth` before the meshes draw, for mesh shaders that refract the scene behind them. Both targets single-sample; a multisampled one gets no copies and a warning. |
| `depth_resolve` | enum       | null    | `min` or `max`: after the pass, resolve its `depth` to the nearest or the farthest sample of each pixel, a copy on a single-sample depth. The passes after it read that image until a pass writes the depth again; a `particles` stage through its `reads` and the meshes of a `transparent_pass` as the scene depth, while they test against the depth. See [antialiasing](../manual/antialiasing.md#msaa). |

| Stage              | What it draws                                                                                                          |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| `depth_prepass`    | Meshes into a `depth` target only.                                                                                     |
| `sun_shadow`       | The cascades of the sun's shadow into a `depth` target, a 2 x 2 atlas.                                                 |
| `spot_shadows`     | The shadow maps of the spot lights into a `depth` target, a 2 x 2 atlas.                                               |
| `point_shadows`    | Six faces for each of up to four point lights into a `depth` target, a 6 x 4 grid of tiles. Without it, point lights cast no shadows. |
| `light_binning`    | Sorts the lights into the clusters of the view. Draws nothing.                                                         |
| `opaque_pass`      | Opaque meshes, lit, into `color`, tested against `depth`.                                                              |
| `transparent_pass` | Blended meshes, back to front, into `color`. Depth is tested and not written.                                          |
| `sky`              | The sky of the scene's `Environment` where no mesh is. Put it after `opaque_pass` with the same `color` and `depth`.   |
| `volumetric_fog`   | Fog on a grid of cells, lit by the sun and the lights. Put it before `opaque_pass`; `reads` names the shadow maps.      |
| `ssr`              | Screen space reflections. Put it after `transparent_pass`.                                                             |
| `ssil`             | Screen space indirect light, one bounce. Put it before `opaque_pass`, which lists its `color` in `reads`.              |
| `sdfgi`            | Global illumination from signed distance fields. Put it before `opaque_pass`.                                          |
| `particles`        | GPU particles into `color` against `depth`. Put it after `transparent_pass`.                                           |
| `velocity`         | Screen space motion into an `rg16f` `color`, with its own single-sample `depth`. TAA and FSR2 read it.                 |
| `glow`             | Glow of the HDR scene. Put it after the temporal pass and before the tonemap.                                         |
| `dof`              | Depth of field of the live camera. Put it after the temporal pass and before the glow and the tonemap.                |
| `exposure`         | Exposure and auto exposure of the camera. Put it after the temporal pass and before the glow and the tonemap.         |

The pages of the 3D manual describe the stages of each effect and their
targets.

## The canonical layout

The editor's Save writes the file in one canonical layout, and a saved file
reads back to the same bytes. It writes the top fields one per line, in this
order: `note`, `layers`, `render_scale`, `targets` and `passes`. In a list
with more than one element, or one that holds a comment, each layer, target
and pass starts on a line of its own. A list with one element and no comment
follows the rule below, so `.layers = .{.{ .name = "hud" }}` stays on one line
when it fits. Fields equal to their default are left out.

A layer, a target, a pass, or any struct or list inside one stays on one line
when that line, with its trailing comma, fits in 100 columns. When it does not,
it is wrapped the way `zig fmt` writes a multi-line struct: one field or list
element per line, indented by 4, each with a trailing comma. A wrapped `kind`
keeps its tag on the line it opens, and the values inside it follow the same
rule at their own indentation:

```zig
.{
    .name = "post",
    .kind = .{ .present = .{
        .effect = "builtin:post",
        .inputs = .{.{ .slot = "screen", .target = "scene" }},
        .layers = .{"hud"},
    } },
},
```

A line is longer than 100 columns only when a single value on it is, such as a
long `note`.

Save keeps the `//` comments of the file. Each comment goes on a line of its
own next to the field or the list element it was written with:

- A comment before a top field, a layer, a target or a pass stays above it,
  and moves with it when the field moves to its place in the order.
- A comment inside an element, or at the end of its line, goes above the
  element.
- A comment before a closing brace stays before that brace.

A comment is for someone who reads the file. A `note` is for someone who uses
the Render Graph panel. The panel shows the note of a pass or a target as a
tooltip.

Every game takes two flags for this. `--graph-fmt=<file>` rewrites a file in
the canonical layout and keeps its comments. `--graph-check=<file>` exits with
1 when the file is not in it. `zig build test` runs the check on every render
graph of the repository: the examples, the checks, the `enginex init`
templates and the guide's snippets.
