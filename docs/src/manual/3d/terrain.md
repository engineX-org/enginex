# Terrain

A terrain is a grid of heights that the renderer draws as ground. Up to four
layers of texture cover it, blended by a splat map. Far ground draws with fewer
triangles than near ground. Physics gives the same grid a collider, and a game
reads the height of the ground at any point.

A terrain is an entity with a `Terrain3D` component and a `Transform3D`:

```zig
{{#include ../../../snippets/terrain.scene:spawn}}
```

The grid is centred on the entity. The entity's transform moves, turns and
scales it, as it does a mesh: the sizes and heights below are before the scale.
Each scale must be above 0. The heights rise along the terrain's own +y, its up
axis.

| `Terrain3D` field | Default | Meaning |
| --- | --- | --- |
| `heights` | empty | The height image, relative to the asset root. Empty is a flat grid of `resolution` samples a side. |
| `resolution` | 65 | Samples a side of the flat grid when `heights` names no file. |
| `size` | 64, 64 | Metres the grid covers along x and along z. |
| `height_min` | 0 | The height of black in the image, in metres above the entity. |
| `height_max` | 10 | The height of white, in metres above the entity. |
| `splat` | empty | The splat map, relative to the asset root. Empty is layer 0 everywhere. |
| `layers` | none | The surfaces, at most 4. None draws a light grey. |
| `lod_distance` | 0 | Metres from the camera within which the finest level of detail draws. See below. |
| `visible` | true | False hides the terrain. It still casts a shadow while `cast_shadows` is true. |
| `cast_shadows` | true | The terrain casts a shadow. |
| `render_layers` | 1 | The layers of the terrain for decals and reflection probes, as `layers` of `Mesh3D`. |
| `collision_layer` | empty | The physics layer of the collider. Empty is no collider. The Inspector lists the layers of the game's `Collider3D`, with None first. |
| `friction` | 0.6 | The friction of the collider. |

## The height image

A height image is square, with one more than a power of two pixels a side: 17,
33, 65, up to 4097. A sample sits at each pixel. The top row of the image is
the edge of the grid at -z, and the left column the edge at -x.

The engine reads two kinds of file:

- A PNG of 16 bits a pixel, or of 8. A colour PNG is read as its luminance. 16
  bits give 65536 steps between `height_min` and `height_max`, 1.5 mm over
  100 m. Terrain tools export it, and it is smaller on disk than raw samples.
- A `.r16` file: the samples as little-endian 16-bit numbers, row by row, with
  no header. Some terrain tools export only this.

There is no floating-point format: the collider stores heights in 16 bits
(see below), so finer samples would not reach physics.

## Layers and the splat map

Each layer is a tiling colour texture and a normal texture:

| `Layer` field | Default | Meaning |
| --- | --- | --- |
| `albedo` | empty | The colour texture (sRGB). Empty is white. |
| `normal` | empty | The normal texture, OpenGL convention (green up). Empty is flat. |
| `color` | white | An sRGB colour that multiplies the colour texture. |
| `tile` | 4 | Metres one repeat of the textures covers. |
| `roughness` | 0.9 | The roughness of the layer. |

The splat map is an RGBA image of any size, stretched over the grid. Its red
channel is the weight of layer 0, green of layer 1, blue of layer 2 and alpha
of layer 3. The weights of a pixel are divided by their sum. A layer the
terrain does not have weighs nothing.

The terrain is lit like a `Mesh3D` with the PBR material: the sun and its
shadows, point and spot lights, the environment's ambient light, reflection
probes, screen-space reflections and fog. The light comes from a normal map
with one texel per sample, so it does not change with the level of detail.

SDFGI bakes the terrain as it bakes a static mesh, so the terrain bounces and
blocks that light. It bakes the triangles of level 0 at the entity's
transform. The light bounces off them in the colour of the ground: the colour
of each layer times the mean colour of its colour texture, blended by the
splat map. A hidden terrain is not baked. A change of the transform, and a
change of the grid that `changed` names, bakes the chunks again.

## Level of detail

The renderer cuts the grid into chunks of up to 32 by 32 cells and draws each chunk
at a level of detail picked by its distance from the camera. Level 0 draws
every sample, level 1 every second sample, up to a single cell a chunk. Level 0
reaches to `lod_distance` metres, and each further level reaches twice as far.

Vertices that the next level drops slide onto that level's triangles over the
last quarter of a level's reach. A chunk therefore looks like the coarser level
when it changes to it, so the ground does not pop. Two chunks side by side
never differ by more than one level, and a vertex on the edge of the finer
chunk has slid onto the edge of the coarser one, so no gap opens between them.

The depth prepass, the shadow maps and the images of screen-space reflections
draw the vertices where they slid to. The motion that temporal antialiasing
reprojects with takes each vertex from where it slid to in the last frame, by
the last frame's camera, so the ground moves as drawn while the camera moves.

Distances are in world metres, after the entity's scale. A `lod_distance` below
twice the diagonal of a chunk's box in the world is raised to that, which keeps
neighbouring chunks within one level. 0 picks that least distance.

Every chunk has the same layout of vertices, so all the chunks of a terrain
share one list of indices for each level.

## Memory and loading

The renderer keeps the chunks of a terrain in models of up to 21 MB of
vertices, about 320 chunks each, and uploads at most one such model a frame.
A terrain of 4097 samples has 16384 chunks in 52 models: it appears over its
first 52 frames and takes about 2.3 GB of GPU memory, for its vertices and
their copy of the last frame. Each model takes three buffers from the buffer
pool (`app.Options.buffer_pool_size`). A terrain that the pool cannot hold logs
one error with its number of samples, the buffers it needs and the pool's free
buffers, draws nothing, and the game goes on.

## Height and collision

`render3d.terrain.Terrain` reads the grid of a terrain. Its `heightAt` gives
the height of the ground under a world point, and `normalAt` the world normal of
the triangle there. Both return null off the grid:

```zig
{{#include ../../../snippets/terrain.zig:query}}
```

`heightAt` follows the line through the point along the terrain's up axis to the
surface. It returns where the line meets the surface, measured along the up
axis: `dot(q, up)` for that surface point `q`, with `up` from `Terrain.up`. On a
terrain that is not turned this is the world y of the ground under the point. A
point `p` is `dot(p, up) - heightAt(p)` metres above the ground.

`Terrain.raycast` finds where a ray first meets the surface. The editor picks a
terrain with it.

Each cell is two triangles split from its corner at the lower x and z to the
opposite corner. `heightAt`, the triangles drawn at level 0 and the collider
have the same triangles.

With `physics3d.install` and a `collision_layer` that names a tag of the game's
layer enum, the terrain gets a static height field body in Jolt, turned and
scaled with the entity. A change of the transform builds it again. Contacts and
queries name the terrain's entity. Jolt stores the heights in 16 bits over
their range, so the collider is within (highest - lowest) / 65534 of the grid.
A name the layer enum lacks logs a warning and makes no collider.

`nav3d.collectStatic` adds the triangles of each terrain with a collision layer
of the game to a navigation bake.

## Changing the grid

`Terrain.data` holds the heights in metres and the RGBA bytes of the splat
map. A game changes them, then calls `changed` with the samples it changed. The
next frame builds the chunks that hold them again, and the next tick builds the
collider again. The changes stay in memory: nothing writes them back to the
files.
