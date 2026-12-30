# Skeletal animation

`render3d.Animator3D` plays the clips of a skinned glTF model. The entity also
has a `Transform3D` and a `Mesh3D` with the model:

```zig
{{#include ../../../snippets/skeletal.zig:spawn}}
```

`clip` is the clip that plays when the entity first appears. Empty plays
nothing, and the model stays in its rest pose.

A file can have several skins, as when an exporter writes one skin for each
mesh on an armature. The loader merges them into one skeleton. A node that two
skins name is one joint, so a clip that moves it moves every mesh weighted to
it. Skins with no joint in common, such as two armatures in one file, sit side
by side in the skeleton.

Two skins can bind a shared node in different poses. When one transform maps
one skin's poses onto the other's for every joint they share, the loader moves
that skin's meshes by it. Otherwise the node gets one joint for each pose. The
first one is the joint that the node's animation drives, and each other one
follows it as its child, so clips, IK and attachments move every mesh on the
node.

A clip can also move nodes that no skin names, as a file of rigid parts does:
a door on a hinge, or a box that rises out of another. Each such node becomes
a joint, and so does each mesh node below it that has no skin. The mesh is
skinned to its node's joint alone, so `Animator3D` plays the clip on it as on
a character. A mesh that no clip moves stays where the file puts it. A clip
that moves a node above a skin's joints, such as the armature node, makes it
a joint too, the parent of the skin's root, and the skin follows it. That node
is then the character's root joint.

`root_motion` locks only a character's root joint, the root of a skin's
armature. A clip on a prop, such as a door or a moving platform, slides it as
authored. To lock a prop, name its joint in `root`.

A clip without a name takes the file's name, such as `BoxAnimated` for
`BoxAnimated.glb`, when it is the file's only clip. In a file with several
clips it takes `<file>_<index>`, its place among the file's clips, or the next
free index when a named clip already has that name.

## Joint names

A joint has the name of its node. A component that names a joint, such as a
`JointAttachment`, an `IkRig` constraint or `root`, finds it with
`Model.jointIndex`. A node with several joints answers with the first one.
When joints of more than one armature share a name, such as two `Hips`, that
name finds no joint. Write it as `<root joint>/<joint>`, as in
`Armature_b/Hips`, and the load prints a warning that lists such names.
`Model.joint_names` holds the name of each joint in the form that finds it.

## Playing clips

```zig
{{#include ../../../snippets/skeletal.zig:play}}
```

- `play(name, fade)` crossfades to `name` over `fade` seconds. It loops when
  the name ends in "loop", in any case.
- `playLoop` always loops, and `playOnce` plays the clip once and holds its
  last pose.
- Playing the clip that is already playing does nothing.
- The request takes effect on the next update, when the model is known.
- `finished()` is true when a one-shot clip has reached its end.
- `currentName(model)` is the name of the clip that plays.
- `speed` scales the clip's time and `paused` stops it.

## Root motion

`root_motion` is `.off` by default. The horizontal translation of the root
joint is then held at its value at the start of the clip, so a run cycle stays
in place. `root` names the root joint. It is empty by default, which is the
root of the first skin's armature. In a file with two armatures, name the
other one's root to lock or move by it. `.extract` leaves the pose as the clip has it and puts the root's
horizontal movement of the last update in `root_delta`, in model space.
`.apply` also moves the entity's `Transform3D` by it.

## Determinism

A pose, a palette, a root motion delta and a joint's matrix are the same on one
machine with one binary. They are not bit-identical across CPUs, because the
sampler uses optimized float mode. Poses are presentation and stay out of a
state hash. A lockstep game that runs on different CPUs should not drive
gameplay from root motion or from a joint's position. See
[Determinism](../determinism.md).

## Clips

At load the engine bakes each glTF clip into a uniformly sampled clip. The bake
picks the lowest of 24, 30, 48, 60, 90, 120 and 240 samples per second at which
the clip stays within 1e-4 of its keys, with every step key on a sample.
`Clip.report` says what the bake kept. Cubic spline channels keep their
tangents.

A model may have more than one root joint, and nodes that are not joints
between its joints. A channel that animates a node that is not a joint is
dropped.

## Palettes

An update writes the entity's palette, one 3x4 matrix per joint, into the
frame's palette buffer. `FramePalettes` holds it:

```zig
{{#include ../../../snippets/skeletal.zig:palette}}
```

`current(animator)` is the palette of the last update. `previous(animator)` is
the palette of the last drawn frame, which the velocity pass reads for temporal
antialiasing however many ticks ran between two frames.

## Limits

- A file has at most 256 joints over all its skins, since a vertex names its
  joints with one byte.
- A skinned file has at most 1024 nodes.
- A vertex has up to 8 joint influences, from `JOINTS_0`/`WEIGHTS_0` and
  `JOINTS_1`/`WEIGHTS_1`. The loader rescales the weights to sum to 255. A file
  with more sets keeps the 8 largest weights of each vertex and prints one
  message for the file.

A model over a limit fails to load with an error that names the file.

A mesh with 4 influences keeps its 8-byte skin stream, and a mesh with 8 has a
second one. The choice is per mesh, so a scene of 4-influence models pays
nothing for it.

## Cost

The renderer skins each mesh once a frame, into a skin cache that every pass
draws from. The cache holds 40 bytes for each skinned vertex a frame draws, in
each view, or 52 bytes when the render graph has a `velocity` stage. The hero
model has 17,884 vertices, so 200 heroes in 200 poses take 143 MB, or 186 MB
with the velocity stage. Entities with the same mesh and the same palette share
one skinned output. `ctx.gfx.r3d.last_stats.skin_vertices` counts the vertices
of the last frame.

A skinned mesh draws with the `.static_mesh` material layout, so a custom
[material](../materials-and-shaders.md) needs no skinned variant and sees all
8 influences.

[Animation level of detail](lod.md) cuts the cost of poses for a crowd.
