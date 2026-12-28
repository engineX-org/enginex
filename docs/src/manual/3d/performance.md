# 3D performance

Four tools keep a large 3D world cheap to draw. A draw distance leaves out
what is far away, levels of detail draw coarser meshes there, occlusion
culling leaves out what is hidden, and asset streaming keeps only the nearby
models in memory. All four are off until a game turns them on.

## Draw distance

A `Mesh3D` can be drawn only within a range of distances from the camera, and
can stop casting shadows past a distance. Without these fields a mesh is drawn
and casts shadows at every distance.

```zig
{{#include ../../../snippets/performance_3d.scene:range}}
```

| Field                           | Default     | Meaning                                                                            |
| ------------------------------- | ----------- | ---------------------------------------------------------------------------------- |
| `visibility_range_begin`        | 0           | Metres from the camera to the centre of the mesh's bounds from which it is drawn. |
| `visibility_range_end`          | 0           | Metres past which it is not drawn. 0 is no limit.                                  |
| `visibility_range_begin_margin` | 0           | Fades in over this many metres past the begin.                                     |
| `visibility_range_end_margin`   | 0           | Fades out over this many metres before the end.                                    |
| `visibility_range_fade_mode`    | `.disabled` | `.disabled`, `.self` or `.dependencies`.                                           |
| `visibility_parent`             | none        | An entity with `.dependencies` whose fade this mesh follows.                       |
| `shadow_distance`               | 0           | Metres past which it casts no shadow. 0 is no limit.                               |
| `shadow_distance_margin`        | 2           | The shadow fades out over this many metres before `shadow_distance`.               |

The fade modes:

- `.disabled`: the mesh is drawn or not. A margin is hysteresis: a hidden mesh
  comes back only that far inside the range, and a shown one stays that far
  outside it, so a camera resting on a limit does not make it flicker.
- `.self`: the mesh fades itself over the margins.
- `.dependencies`: the mesh is drawn or not, as with `.disabled`. The meshes
  that name it as their `visibility_parent` fade by what its fade leaves: gone
  while it is solid, whole when it is out of range. Give a far proxy of a group
  `.dependencies` and make the detailed meshes of the group its dependents, and
  the detail crosses over to the proxy without a hole.

A mesh outside its range casts no shadow. Inside it, `shadow_distance` limits
the shadow alone. The camera's `far` plane still applies. SDFGI ignores the
range: a static mesh stays in its field whether it is drawn or not.

A fade draws a share of the mesh's pixels in an 8 x 8 pattern fixed on the
screen, so it has 64 steps and needs no extra pass and no sorting. Without
temporal antialiasing the pattern shows as a fine screen door. With it the
pattern averages out. A mesh in a fade is its own draw, so a few fading meshes
cost a few more draws. The depth prepass, the motion vectors and the shadow
maps use the same pattern, so ambient occlusion and shadows agree with the
picture.

## Mesh level of detail

A model can carry coarser versions of its meshes. The renderer draws the
coarsest one whose error, projected on the screen, stays under a threshold,
so a far prop costs a share of its triangles. Level of detail is off until a
game turns it on; with it off no level is made and every mesh draws level 0.

```zig
{{#include ../../../snippets/performance_3d.zig:lod}}
```

`Mesh3D.lod_bias` (default 1) sets it for one object. 2 holds the mesh to half
the error, and 0.5 allows twice as much:

```zig
{{#include ../../../snippets/performance_3d.scene:lod_bias}}
```

The levels come from one of two places:

- The file's own levels, from glTF `MSFT_lod`. A node that names other nodes
  in `ids` takes their meshes as its levels, and the level nodes are not drawn
  on their own. The node's `extras.MSFT_screencoverage` says where each level
  starts, as a share of the screen height. Without it a level starts at half
  the coverage of the one before.
- Levels made at import, when the file has none. The meshoptimizer simplifier
  makes up to `levels` coarser index lists of every primitive. It never moves
  or adds a vertex, so a switch changes one draw range. Texture seams and hard
  edges cost more to collapse than flat parts. A level that saves under 10 % of
  the one before is dropped.

A skinned mesh takes no `MSFT_lod` levels, only the ones made at import. A
mesh with morph targets gets no levels at all.

A level's error is the largest distance its surface strays from the full mesh.
The renderer projects it on the screen with the object's scale, its distance,
the camera's field of view and the height of the picture. A level is used
while the error is within `threshold_px / (bias * lod_bias)` pixels.

| Setting (`ctx.assets.models.lod`) | Default | Meaning                                                                         |
| --------------------------------- | ------- | ------------------------------------------------------------------------------- |
| `enabled`                         | false   | Make levels for every model and pick them when drawing.                         |
| `threshold_px`                    | 1       | Screen error a level may have, in pixels.                                       |
| `bias`                            | 1       | Multiplier on quality: above 1 keeps finer levels, below 1 takes coarser ones. |
| `hysteresis`                      | 0.15    | A level changes once the error is this share past the threshold.               |
| `shadow_scale`                    | 2       | Shadow maps allow this many times the error, so they use coarser levels.       |
| `levels`                          | 3       | Coarser levels to make, at most 5.                                              |
| `ratio`                           | 0.5     | The share of indices a level keeps of the one before.                           |
| `max_error`                       | 0.05    | Error limit of a level, as a share of the primitive's size.                     |

Turning level of detail on or off while models are loaded works. At the start
of the next frame the loaded models get their levels made, or dropped; a
file's own levels stay. A change of `levels`, `ratio` or `max_error` makes the
levels again. All of it happens in one frame: about 45 ms for the hero of
hero3d and 100 ms for its whole level in ReleaseFast. Change these settings at
a load screen, not during play.

There is no crossfade between levels. At the default threshold a switch
changes the outline and the shading by under a pixel, and the hysteresis keeps
a camera resting at a threshold from flipping a mesh between two levels. The
depth prepass, the motion vectors and the shadow maps draw the same level as
the colour pass. SDFGI uses level 0.

`Asset.finest_lod` (default 0) is a floor on the level of one model. A
streamer that has loaded only the coarse data of a model raises it, and sets
it back when the rest arrives.

## Occlusion culling

A mesh that the meshes in front of it hide completely is left out of the draw
lists. It is off by default.

```zig
{{#include ../../../snippets/performance_3d.zig:occlusion}}
```

| Setting (`ctx.gfx.r3d.settings`) | Default | Meaning                                                                                     |
| -------------------------------- | ------- | ------------------------------------------------------------------------------------------- |
| `occlusion_culling`              | `false` | Turns it on.                                                                                |
| `occlusion_width`                | 256     | Texels across the depth buffer; the height follows the aspect. Fewer is faster and culls less. |
| `occlusion_triangles`            | 30000   | Triangles the occluders of one view may use.                                                |
| `occlusion_min_screen_share`     | 0.004   | A mesh is an occluder when its bounds cover this share of the screen or more.               |

The large opaque meshes of the view are drawn on the CPU into a small depth
buffer, the largest on the screen first, until the triangle budget is spent.
A mesh that does not fit in what is left is not an occluder. The bounds of
every mesh are then tested against that buffer. Nothing is read back from the
GPU and nothing is kept from the last frame, so the result is the same on every
backend, and a camera cut or a fast turn needs no special case.

Only opaque meshes with the material of the pass occlude. A skinned mesh, a
mesh with morph targets, a mesh with its own material and a mesh in a fade
occlude nothing, and the blended and alpha tested primitives of a mesh are
left out of the buffer. All of them can still be hidden. A one-sided mesh
occludes only from its front, as it is drawn.

The test never leaves out what can show. The cost is that a mesh peeking out
by less than a texel of the buffer, about 0.4 % of the screen width, is drawn
though it is hidden.

Shadows keep their own culling: a hidden mesh still casts into the shadow
maps. SDFGI, decals and asset streaming do not look at occlusion either. The
editor's context world neither occludes nor is culled.

## Asset streaming

Models load when the camera comes near and unload when it leaves, on a worker
thread, under a memory budget. Their textures start small and grow as the
camera nears. It is off by default, and then models load when their entity
first shows up.

```zig
{{#include ../../../snippets/performance_3d.zig:streaming}}
```

Set it before the first update. The streamed models are those of the `Mesh3D`s
whose `mesh` is a file, not a `builtin:` mesh. A model path is one unit. Its
distance is the distance from the camera to the nearest entity that uses it,
less that entity's bounding radius. `ctx.assets.streaming.setFocus(pos)`
streams around another point, such as a map screen, and `setFocus(null)`
goes back to the camera.

| Setting                | Default | Meaning                                                                                    |
| ---------------------- | ------- | ------------------------------------------------------------------------------------------ |
| `enabled`              | false   | Off: no model is streamed.                                                                 |
| `memory_budget_mb`     | 512     | What the streamed models hold: CPU data, buffers, textures and what waits for its upload. |
| `load_radius`          | 150     | Metres. A model loads when the nearest entity is this close.                               |
| `unload_radius`        | 200     | Metres. A model is freed when the nearest entity is farther. The gap is the hysteresis.    |
| `max_jobs`             | 2       | Reads, decodes and texture upgrades at the same time on the workers.                       |
| `streaming_mipmaps`    | true    | Textures load at `initial_texture_size` and grow with the camera.                          |
| `initial_texture_size` | 256     | Longest side of a texture at load.                                                         |
| `min_texture_size`     | 64      | The smallest size the camera asks a texture to grow to.                                    |
| `mip_margin`           | 2       | A texture is kept this many times larger than the object looks on the screen.             |
| `upload_mb_per_frame`  | 8       | What the main thread sends to the GPU in one update; one model or image always goes through. |

- A model is read and its images decoded on a worker, so a frame never waits
  for it. The main thread then makes the buffers and textures. Until then the
  model's entities are not drawn. Pick a `load_radius` larger than the
  camera's far plane, plus the biggest model, plus what the camera travels
  while a model loads, and nothing pops into the view. With `--workers=0` the
  main thread runs one job per update.
- A load that would not fit in the budget first frees the models farthest from
  the camera that are outside `load_radius`. When nothing is left to free it
  waits, and `stats.starved` counts it. The working memory of a worker while it
  decodes one image is not in the budget.
- A texture is kept at least `mip_margin` times larger than the object looks
  on the screen, so the levels the GPU samples are in it and a swap to a larger
  one changes no pixel. Textures never shrink while the model stays; the whole
  model is freed at once. A texture upgrade uploads one image at most per
  update, up to 22 MB for a 2048 x 2048 image.
- A `Mesh3D` whose `visibility_range_end` puts it out of the picture, and past
  its `shadow_distance` when it casts shadows, does not count as near. Meshes
  with no range are always near. Begin ranges are not used.
- A model that something else loaded, such as `ctx.assets.models.load` or a
  `ModelCollider`, stays where it is and is not counted.
- `app.Options.asset_io` reads the model files on a platform with its own file
  system: an interface of two functions, `read` and `size`, called from worker
  threads. Without one the files below the asset root are read. The external
  `.bin` buffers of a `.gltf` are read by cgltf itself.

`ctx.assets.streaming.stats` has what is loaded, the bytes, the largest bytes
ever held, the loads, unloads and upgrades, the loads that did not fit, the
main thread time of the last and of the longest update, and the longest a
worker spent on a model. The profiler has the zone `render3d.streaming` and
the counters `stream.resident_mb` and `stream.in_flight`.

Streaming does not do regions, only distances. It does not stream audio or
the `.bin` buffers of a `.gltf` through `asset_io`, cannot cancel a job whose
model is no longer wanted, and does not shrink the textures of a model that
stays.

## Counting what was drawn

`ctx.gfx.r3d.stats` holds the counts of the frame being built:

| Field                                         | Counts                                                         |
| --------------------------------------------- | -------------------------------------------------------------- |
| `visible`                                     | Meshes in view, after every kind of culling.                   |
| `range_culled`, `faded`, `shadow_culled`      | Meshes the draw distance left out, meshes in a fade, and shadows it dropped. |
| `triangles`, `shadow_triangles`               | Triangles sent to the camera and to the shadow maps, after level of detail. |
| `occlusion_culled`, `occluders`, `occluder_triangles` | Meshes occlusion culling left out, and the occluders it drew. |

The profiler has the zone `render3d.occlusion`. A game plots the counts with
`prof.counter`, as hero3d does ([Profiling](../profiling.md)).
