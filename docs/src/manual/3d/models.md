# Models

A `Mesh3D` draws a model at its entity's world transform. `mesh` is a glTF 2.0
file, `.glb` or `.gltf`, relative to the asset root, one of the meshes the
engine makes, or a model the game makes. `material` names a `.material` file
that replaces the material
of the pass for this entity ([Mesh
materials](../materials-and-shaders.md#mesh-materials)), and `materials` gives
a surface of the model a material of its own ([materials per
surface](#materials-per-surface)).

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

A file that cgltf refuses fails with `not a valid glTF file` and cgltf's
result, such as `cgltf_result_invalid_json`, with what that result means. A
scene that lists a node that is also a child of another node is refused by
cgltf, so the engine repairs it before cgltf reads the file: the scene lists
the top ancestor of each such node instead. The model then has the instances
of the repaired file, and a warning says that the file was repaired.

A model that fails to load logs one line for its path, however many entities
name it. Later entities that name the path do not read the file again.
`Assets.forget` on the path, which the editor calls when the file changes,
lets the next load read it, and the entities that name it load it again.

The engine builds only the meshes that a node of the file draws. A mesh that
no node uses takes no memory and no GPU buffer.

A skinned model on an entity without an `Animator3D` draws in the rest pose of
its skeleton, with the transforms of the nodes above its joints applied. It
looks the same as with an `Animator3D` that plays no clip.

## GPU pools

A loaded model takes GPU objects from three pools, and `app.Options` sets the
size of each:

| Pool   | Option             | Default | What a model takes from it |
| ------ | ------------------ | ------- | -------------------------- |
| Buffer | `buffer_pool_size` | 4096    | Two per mesh, or two per part of a mesh split as below, one or two more per skinned mesh, two more per mesh with morph targets, three for a model made by `fromVertices` |
| Image  | `image_pool_size`  | 4096    | One per texture, two when materials read it both as colour and as data |
| View   | `view_pool_size`   | 8192    | One per texture, two or three per skinned mesh, three per mesh with morph targets |

The render graph's targets take images and views from the same pools. The
defaults hold a scene of a few hundred models with four textures each. A game
with more sets larger pools:

```zig
{{#include ../../../snippets/models.zig:pool}}
```

The pools are sized when the graphics device starts. A model load leaves
`render3d.assets.PoolNeed.reserve` free in each pool for the renderer. A
model that does not fit fails to load, and the log names the model, the pool, what the model
needs, the pool's size and what is free. The model draws nothing, and the game
goes on.

## Buffer size

A mesh keeps its vertices in one GPU buffer and its indices in another.
`gfx.bufferLimits()` gives the largest buffer the device makes, and the
largest it binds as a storage buffer:

| Backend     | Buffer                                                     | Storage buffer                     |
| ----------- | ---------------------------------------------------------- | ---------------------------------- |
| Metal       | the device's `maxBufferLength`                             | the same                           |
| Vulkan      | the least of `maxMemoryAllocationSize` and `maxBufferSize` | `maxStorageBufferRange`            |
| Direct3D 11 | 128 MiB, the resource size every device holds              | the same                           |
| OpenGL      | 2 GiB less one byte                                        | `GL_MAX_SHADER_STORAGE_BLOCK_SIZE` |

Neither is ever more than 2 GiB less one byte, the largest size sokol takes.
A Vulkan build without the Vulkan headers takes the least values the
specification allows, 1 GiB and 128 MiB. A vertex takes 64 bytes and an index
4, so 1 GiB holds about 16.7 million vertices or 268 million indices.
`Models.max_buffer_bytes` sets a lower limit for both, and null keeps the
device's.

A mesh larger than the limit splits into parts, each with its own vertex and
index buffer. A part holds the primitives that follow each other in the file
while their vertices and indices fit, the levels of detail included. It draws
the same, with one draw per primitive as before. A change to the level of
detail settings splits the mesh again for its new indices.

A skinned mesh and one with morph targets bind their vertices as a storage
buffer, so their vertices, joint weights and morph targets must each fit one
storage buffer, and they do not split. Such a mesh that does not fit fails to
load, and so does a mesh with a primitive larger than the limit alone. The
log names the file, the primitive or mesh, the limit and its size. The model
draws nothing, and the game goes on.

When new levels of detail make a skinned mesh's indices larger than the
limit, or the buffer pool has no room for the new parts, the mesh keeps its
first level where its indices do not fit, and a warning in the log names it.

## Import settings

Models from different sources come in at different sizes, turned different
ways and with their origins in different places. A file beside the model,
named after it with `.import` added, sets how the model loads: `boat.glb` reads
`boat.glb.import`. It is ZON, and a field left out changes nothing:

```zig
{{#include ../../../snippets/models_boat.glb.import}}
```

The settings apply in this order:

1. `up` is the axis that points up in the file: `.y`, as glTF has it, or `.z`,
   which turns the model by -90 degrees about x so that its +z points up.
2. `scale` is the scale along x, y and z. Three equal numbers scale the model
   evenly. Each is above 0.
3. `rot_deg` turns the model by a pitch, a yaw and a roll in degrees, as
   `Transform3D.rot_deg` does.
4. `origin` moves the model's origin: `.file` keeps the file's, `.center`
   puts it at the centre of the model's box and `.bottom_center` at the middle
   of the box's bottom, so the model stands on y = 0. The box is the one after
   the steps above.
5. `offset` is added to that move.

The model loads already corrected. Its meshes, skins, joints, clips, box,
root motion and the colliders made from it are all those of the corrected
model, so nothing that uses it needs to know. A file that does not parse, or
that sets a scale of 0 or less, is reported once in the log and the model
loads as the file has it.

`e.render3d.modelBounds` gives the box of an entity's model in its bind pose,
after the import settings, in the model's space (`local`) and where the
entity's world transform puts it (`world`). The box of a skinned model is the
one its skeleton draws with no `Animator3D`, so it takes in the transforms of
the armature and of the mesh node, such as a scale of 100 from a file made in
centimetres. Culling starts from the same box. `modelBounds` loads the model
when the renderer has not loaded it yet:

```zig
{{#include ../../../snippets/models.zig:bounds}}
```

The editor's Inspector shows the import settings of a `Mesh3D`'s model below
the component. Save writes the `.import` file as one undo step, and the model
loads again with them.

## Built-in meshes

Seven meshes need no file. All but the ground are 1 m across and grey:

| Mesh               | Shape                                                         |
| ------------------ | ------------------------------------------------------------- |
| `builtin:cube`     | A cube with its base on y = 0.                                |
| `builtin:sphere`   | A sphere of diameter 1 with its base on y = 0.                |
| `builtin:cylinder` | 1 m tall and 1 m across, standing along y, base on y = 0.     |
| `builtin:capsule`  | 1 m tall and 0.5 m across, standing along y, base on y = 0.   |
| `builtin:plane`    | 1 x 1 m on y = 0, centred on the origin, facing up (+y).      |
| `builtin:quad`     | 1 x 1 m on z = 0, centred on the origin, facing +z.           |
| `builtin:ground`   | A 2 x 2 m stone floor on y = 0, facing up.                    |

The plane lies on the ground and the quad stands facing the camera, the way a
sign or a billboard does. Scale any of them with the `Transform3D`. The
ground's texture repeats every metre, so a scaled ground keeps its stones the
same size.

Each mesh has normals, tangents and texture coordinates, so a material with a
normal map lights it. A face of the cube, the plane, the quad and each cap of
the cylinder maps the whole texture, upright as seen from outside. On the
sphere, the cylinder and the capsule the texture wraps once around y, its top
row at the top. Its left and right edges meet at the back, on -z. The capsule
spreads the texture along the length of its outline. A normal map that tilts
every normal one way, as one made for a flat surface can, turns round the
poles of the sphere and the capsule with the texture. The meshes draw one side:
the plane and the quad show nothing from behind.

Each mesh is one surface named `builtin` and one node named as the mesh, such
as `builtin:sphere`. `materials` and `hidden_nodes` on `Mesh3D` use these
names. Their material factors are the neutral ones of glTF, so a `.material`
file on them means what it says. The editor's Add menu adds each of them where
the Scene view looks, and the picker of a model field lists them before the
model files.

A `ModelCollider` in `.hull` mode on `builtin:sphere`, `builtin:capsule` or
`builtin:cylinder` is the exact round shape: a sphere, a capsule or a cylinder
of the mesh's size, scaled with the entity. A ball of `builtin:sphere` rolls
on one point of contact, not on the facets of its mesh. A scale that stretches
the round part out of a circle gives the convex hull of the mesh instead: a
sphere scaled more along one axis than another, a capsule or a cylinder scaled
differently along x and z, or a capsule scaled shorter than its two caps. On the
other built-in meshes `.hull` is the convex hull, and `.box` is the mesh's box
on all of them.

## Materials per surface

The surfaces of a model are the materials of its glTF file, by the names the
file gives them. `Model.surfaceName` gives a material without a name the name
`#<index>`, and two materials of one name are one surface. `materials` on
`Mesh3D` names a `.material` file for each surface it lists. A surface it does
not list draws with `material`, and an entry with an empty `material` draws
its surface with the pass's material. This knight is steel but for its red
cloth and its skin, which keeps the look of the file:

```zig
{{#include ../../../snippets/models_surfaces.scene:surfaces}}
```

The Inspector lists the surfaces of the model under `Surfaces`, each with the
material it draws with and a button that picks another from the `.material`
files below the render graph's folder. Below it, each material the entity
draws with has a section that edits its parameters. When the model is
exported again with fewer surfaces or a renamed one, an entry for a surface the
model no longer has changes nothing. The Inspector lists it in red with a
Remove button. The surfaces of all entities that share a model and a material
still draw in one instanced draw, with each entity's `tint` and `params`, and
`ctx.gfx.setUniform` on the material's path changes every surface that draws
with it ([mesh materials](../materials-and-shaders.md#mesh-materials)).

## Hidden nodes

`hidden_nodes` on `Mesh3D` names nodes of the model that do not show. A
hidden node takes every node below it along: its meshes do not draw, cast
shadows, occlude or light SDFGI, they do not count in the bounds that culling,
`modelBounds` and the editor's box use, and the editor's picking passes
through them. The names are those of the file, with the rule of surfaces for a
node without a name (`#<index>`) and for two nodes of one name
(`Model.nodeName`). A character pack that puts every weapon on the hand nodes
shows one at a time by hiding the others:

```zig
{{#include ../../../snippets/models.zig:hidden}}
```

The list changes from frame to frame without a reload or a new pipeline, and
knights that show different items still draw their meshes in shared instanced
draws. In a skinned model the node of a skinned mesh is the node that holds the
mesh: hiding it hides that mesh. A joint that is hidden hides the meshes
parented to it, such as a sword on a hand bone, but not the skinned vertices
it moves. A skinned model keeps the box of all its poses when it plays clips,
hidden meshes included. The Inspector lists the nodes of the model as a tree
under `Nodes`, each with a tick box that shows or hides it. A name the model
does not have hides nothing and is listed in red with a Remove button.

## Tint and parameters

`tint` on `Mesh3D` is a colour that multiplies the base colour of the
standard material, alpha included, so trees of one model can differ in their
green and a hit enemy can flash. `params` holds four numbers of the entity's
own, which the standard material ignores and a game's mesh shader reads
([Materials and shaders](../materials-and-shaders.md#mesh-shaders)). Both
change from frame to frame without a new model or pipeline, and meshes of one
model and material still draw in one instanced draw whatever their values.
The tint also colours the light the mesh bounces in SDFGI. Its alpha scales
the alpha that a masked material tests against its cutoff, in the colour pass
and in the motion of temporal antialiasing alike. This flash turns a mesh red
and fades it back to white in 0.2 s:

```zig
{{#include ../../../snippets/models.zig:look}}
```

## Meshes made by the game

`ctx.assets.models.fromVertices` makes a model from positions and triangle
indices. Its name starts with `runtime:`, and a `Mesh3D` names it in `mesh`
the way it names a file. A `Mesh3D` whose model the game has not made yet
draws nothing and shows the model once it exists. Normals, uvs, a second
set of uvs (`uvs1`) and vertex colours (`colors`, linear RGBA that
multiplies the base colour) are optional: without normals each vertex takes
the normals of its triangles, weighted by their areas. `material` sets the
colour, metallic, roughness,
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

A frame uploads 64 MB of these models (`render3d.assets.upload_per_frame`):
the vertices twice, as they are and as they were last frame, and the indices
once. A larger model uploads alone in its frame. The models past that upload
in the next frames. Until then each draws its last triangles, or nothing when
its buffers must grow. A model larger than what the backend writes in one
frame (`render3d.assets.uploadLimit`: 128 MB on Vulkan, 2 GB elsewhere) logs an
error and draws nothing.

`fromVertices` returns the model's handle, and `models.unload` frees the
model. After that, `models.alive` is false for the handle, even when a later
model takes the same slot. A `Mesh3D` that still holds the handle draws
nothing and looks its model up again by name.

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
| `.hull` | The convex hull of all vertices. Cheap, and fills hollows. The default. On a round [built-in mesh](#built-in-meshes), the exact sphere, capsule or cylinder. |
| `.mesh` | The triangles themselves, for static bodies such as arches.            |
| `.box`  | The box around the model, in the model's own axes.                     |

The system loads the model, bakes the entity's scale into the shape and gives
the entity a static `Body3D` and a `Collider3D`. `source` names another model
than the entity's `Mesh3D`. Props of the same model and scale share one
physics mesh. A scene file keeps the small `ModelCollider`, because the id of
a physics mesh exists only at run time. Every world that loads the scene
builds the collider again. A collider made from the entity's `Mesh3D` leaves
out the nodes that `hidden_nodes` hides, and is made again when the mesh or
the hidden nodes change.

`shapeFor` makes the same shape for code that spawns bodies itself:

```zig
{{#include ../../../snippets/models.zig:shape}}
```

[3D physics](../physics-3d.md) has the bodies, layers and queries.
