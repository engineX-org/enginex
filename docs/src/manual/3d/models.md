# Models

A `Mesh3D` draws a model at its entity's world transform. `mesh` is a glTF 2.0
file, `.glb` or `.gltf`, relative to the asset root, or one of the meshes the
engine makes. `material` names a `.material` file that replaces the material
of the pass for this entity ([Mesh
materials](../materials-and-shaders.md#mesh-materials)).

## glTF files

The engine reads a file with cgltf and takes from it:

- the meshes, with their normals and tangents;
- one skin and its animation clips ([Skeletal
  animation](../animation/skeletal.md));
- morph targets ([Morph targets](../animation/morph-targets.md));
- metal-roughness materials: the base colour, metallic, roughness, emissive,
  alpha mode and double-sided flags, and their textures;
- textures embedded in a `.glb` or in files next to the `.gltf`.

The metallic-roughness texture holds the occlusion in its red channel, the
roughness in green and the metalness in blue. The normal map is in the OpenGL
convention. A primitive with the `MASK` alpha mode is cut out at its alpha
cutoff, and one with `BLEND` draws in the transparent pass.

A file that breaks a limit fails to load with an error that names it:

- triangle lists only;
- one skin per file;
- at most 256 joints in the skin;
- at most 1024 nodes in a skinned file.

A vertex keeps up to 8 joint weights from `JOINTS_0` and `JOINTS_1`. A file
with more sets keeps the 8 largest weights of each vertex.

## Built-in meshes

Two meshes need no file:

- `builtin:ground` is a 2 x 2 m stone floor on y = 0. Scale it with the
  `Transform3D`; its texture repeats every metre.
- `builtin:cube` is a 1 m grey cube with its base on y = 0.

Their material factors are the neutral ones of glTF, so a `.material` file on
them means what it says.

## Textures

A texture gets a full mip chain when it loads. The renderer samples it
trilinear, with 8x anisotropic filtering. A texture larger than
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
