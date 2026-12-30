# Models

A `Mesh3D` draws a model at its entity's world transform. `mesh` is a glTF 2.0
file, `.glb` or `.gltf`, relative to the asset root, one of the meshes the
engine makes, or a model the game makes. `material` names a `.material` file that replaces the material
of the pass for this entity ([Mesh
materials](../materials-and-shaders.md#mesh-materials)).

## glTF files

The engine reads a file with cgltf and takes from it:

- the meshes, with their normals, tangents, two sets of texture coordinates
  (`TEXCOORD_0` and `TEXCOORD_1`) and vertex colours (`COLOR_0`, which
  multiply the base colour);
- its skins and animation clips, including clips that move nodes without a
  skin ([Skeletal animation](../animation/skeletal.md));
- morph targets ([Morph targets](../animation/morph-targets.md));
- metal-roughness materials: the base colour, metallic, roughness, emissive,
  alpha mode and double-sided flags, and their textures, each with the set of
  texture coordinates it names, its `KHR_texture_transform` and its sampler;
- quantized attributes (`KHR_mesh_quantization`);
- textures embedded in a `.glb` or in files next to the `.gltf`.

A texture that names a set of texture coordinates above 1 reads `TEXCOORD_0`,
and the load prints a warning.

The metallic-roughness texture holds the occlusion in its red channel, the
roughness in green and the metalness in blue. The normal map is in the OpenGL
convention. A primitive with the `MASK` alpha mode is cut out at its alpha
cutoff, and one with `BLEND` draws in the transparent pass.

A file that breaks a limit fails to load with an error that names it:

- triangle lists only;
- at most 256 joints over all skins and the nodes that clips move;
- at most 1024 nodes in a file with joints.

A vertex keeps up to 8 joint weights from `JOINTS_0` and `JOINTS_1`. A file
with more sets keeps the 8 largest weights of each vertex.

## Built-in meshes

Two meshes need no file:

- `builtin:ground` is a 2 x 2 m stone floor on y = 0. Scale it with the
  `Transform3D`; its texture repeats every metre.
- `builtin:cube` is a 1 m grey cube with its base on y = 0.

Their material factors are the neutral ones of glTF, so a `.material` file on
them means what it says.

## Meshes made by the game

`ctx.assets.models.fromVertices` makes a model from positions and triangle
indices. Its name starts with `runtime:`, and a `Mesh3D` names it in `mesh`
the way it names a file. A `Mesh3D` whose model the game has not made yet
draws nothing and shows the model once it exists. Normals, uvs, a second
set of uvs (`uvs1`) and vertex colours (`colors`, linear RGBA that
multiplies the base colour) are optional: without normals each vertex takes
the normals of its triangles, weighted by their areas. `material` sets the colour, metallic, roughness,
emission and whether both sides are drawn.

This flag is a 2 x 2 m cloth of 3 x 3 points that waves every tick. A
flag entity's `Mesh3D` names its model, `runtime:flag`:

```zig
{{#include ../../../snippets/models.zig:vertices}}
```

A second call with the same name gives the model new triangles. It can run
every tick, with more or fewer vertices than before. The next frame draws the
new triangles and culls them by their new bounds. The GPU buffers stay while
the triangles fit and grow when they do not, and a call that changes nothing
uploads nothing. While the vertex count stays the same, the velocity target
holds the motion of each vertex, so temporal antialiasing and motion vectors
follow the change. Such a model has no levels of detail, and SDFGI never bakes
it: it receives indirect light as a `.dynamic` mesh does.

## Lines

A `Line3D` draws a ribbon of `width` through `points`, in the entity's space.
The entity needs a `Transform3D`. It gets a `Mesh3D` that draws the ribbon,
which the line sets every tick and a scene file does not hold. The ribbon is
lit, fogged and hidden by what stands in front of it, casts a shadow while
`cast_shadows` is on, and its points have their motion in the velocity
target. Moving the points every tick is what a line is for. This fishing
line sags from the rod tip to the float through 16 points on a curve, which
the game gives the `Line3D` every tick:

```zig
{{#include ../../../snippets/models.zig:line}}
```

`facing` turns the flat ribbon. `.camera` turns it towards the camera around
the line, so a rope looks as wide from every side. `.up` turns its front
towards `up`, for a strip on the ground. `color`, `metallic` and `roughness`
set its look, or `material` names a `.material` file as for `Mesh3D`. Its
`u` runs along the line in metres and its `v` across it from 0 to 1. A line
with fewer than two points draws nothing. In the editor the Inspector lists
the points, and its `+` and `-` buttons add a point at the end or take the
last one off.

A `Trail3D` is a different ribbon: it records the path of a moving entity
over time ([3D particles and trails](particles-and-trails.md)).

## Textures

A texture gets a full mip chain when it loads. The renderer samples it as the
file's sampler says: repeating, clamped or mirrored on each axis, and with
nearest or linear filters and mips. A texture without a sampler repeats and
is sampled trilinear, with 8x anisotropic filtering, and so is one whose
sampler is linear throughout. A texture larger than
`app.Options.max_texture_size`, 2048 by default, is halved until it fits.

The images of the models that load together decode in parallel on the worker
pool, and their textures upload together. `--report-startup` prints where the
launch time goes.

Level of detail and asset streaming change what a model holds while the game
runs. Both are on [3D performance](performance.md).

## Colliders from models

`render3d.collider` gives a prop a physics shape made from its own geometry.
Make `ModelCollider` with the game's layer enum, register it as a component of
the game, and install its system next to the physics. The order of the
`install` calls does not matter:

```zig
{{#include ../../../snippets/models.zig:collider}}
```

A prop then names how its shape is made:

```zig
{{#include ../../../snippets/models.zig:entities}}
```

| Mode    | Shape                                                                  |
| ------- | ---------------------------------------------------------------------- |
| `.hull` | The convex hull of all vertices. Cheap, and fills hollows. The default. |
| `.mesh` | The triangles themselves, for static bodies such as arches.            |
| `.box`  | The box around the model, in the model's own axes.                     |

The system loads the model, bakes the entity's scale into the shape and gives
the entity a static `Body3D` and a `Collider3D`. `source` names another model
than the entity's `Mesh3D`. Props of the same model and scale share one
physics mesh. A scene file keeps the small `ModelCollider`, because the id of
a physics mesh exists only at run time. Every world that loads the scene
builds the collider again.

`shapeFor` makes the same shape for code that spawns bodies itself:

```zig
{{#include ../../../snippets/models.zig:shape}}
```

[3D physics](../physics-3d.md) has the bodies, layers and queries.
