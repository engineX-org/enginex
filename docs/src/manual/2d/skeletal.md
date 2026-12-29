# 2D skeletal animation

`enginex.skel2d` deforms 2D meshes with bones. A `Skeleton2D` component names a
rig and its clips. A bone is data in the rig, not an entity. A character is one
component, saves as one component, and steps in the same order for any number
of workers.

## Set up

Install the animation module and `skel2d` with the source the game loads scenes
from:

```zig
{{#include ../../../snippets/skeletal_2d.zig:install}}
```

`skel2d.install` also registers the render hook that draws every `Skeleton2D`
in the canvas of its `layer`, and its normal map in the canvas of its
`normal_layer`. It calls `lights2d.install`, so the skeletons are lit by the
[2D lights](lights.md). A scene entity then holds the skeleton:

```zig
{{#include ../../../snippets/skeletal_2d.scene:hero}}
```

Without an `AnimGraph` on the entity, `Skeleton2D.clip` plays on its own, with
`playing`, `loop` and `speed`. `play` switches clips:

```zig
{{#include ../../../snippets/skeletal_2d.zig:play}}
```

With an `AnimGraph` component on the same entity, its `.animgraph` file runs the
clips by name. States, blends, layers and bone masks work as in 3D, and the
joints of a mask are bone names. The
[animation graph](../animation/graph.md) page explains the file.

## The rig

A `.skel2d` file holds the bones and the parts. A parent bone comes before its
children, and `parent` names it. A part is a triangle mesh in the rest pose, in
the local space of the entity. Parts draw in their order, and all of them use
the component's `art`. Angles are radians, lengths are pixels, and y grows
down.

```zig
{{#include ../../../snippets/skeletal_2d.skel2d}}
```

A vertex lists up to 4 bones, as indices into `.bones`, and a weight for each.
Weights are normalised to sum to 1 when a rig loads. A vertex with no bone, a
missing bone, a negative weight or a sum of 0 is an error that names the part
and the vertex. A rig has at most 64 bones.

A bone's `tip` is the point where it ends, in its own space. The editor draws
the bone from its joint to its tip and weights vertices by their distance to
that segment. Skinning does not use it.

## The clips

A `.clips2d` file holds rotate, translate and scale keys per bone, by bone name.
A key's value replaces the bone's rest value. A bone without a track holds its
rest pose. A `duration` of 0 is the time of the last key. A track's
`rotate_interp`, `translate_interp` and `scale_interp` are `.linear`, the
default, or `.step`.

```zig
{{#include ../../../snippets/skeletal_2d.clips2d}}
```

A rotation between two keys takes the shorter way, so a turn of 180 degrees or
more needs a key in between. Draw order and slot switches are not clip data,
and 2D has no animation level of detail.

## Skinning and time

Each frame the bone palettes of the last two ticks are blended by the render
alpha. The vertices are skinned on the CPU with linear blend skinning. A
character of a few hundred vertices costs far less than its draw. The normal of
each vertex turns with its bones and with a negative scale of the entity, so a
normal map keeps its lit side while a bone turns half way round.

The step runs once per tick in `.update`, after the `anim` step, and reads only
the world's `dt`. Poses and skinning are presentation. They are the same on
every run on one machine and binary, but not bit-identical across CPUs, so a
lockstep game must not drive gameplay from a bone. `skel2d.vertexHash(world)`
hashes the skinned vertices of every skeleton of a world for replay checks.

`Skeleton2D.boneLocal(name)` reads a bone's transform at the last tick, in the
entity's local space, to attach something to it. `palette()` gives every bone.

## Editing rigs

The Skeleton 2D panel of the [editor](../editor.md) edits bones, binding and
weights. It saves a rig where the game reads it: below the source folder, or
below the asset folder for a game that installs with
`skel2d.install(world, .{ .source = source, .root = .assets })`.
`skel2d.writeRig` writes a rig in the form the editor saves, one bone and one
vertex per line. In a clone of the engine, `zig build skel2d` runs the example
in `examples/skel2d`.
