# Morph targets

A glTF mesh with morph targets, also called blend shapes, draws with the
weights of its entity's `render3d.MorphWeights`. An entity without the
component draws with the file's default weights.

```zig
{{#include ../../../snippets/morph-targets.zig:weights}}
```

`MorphWeights.weights` holds 64 weights, one per target in the order of the
file. A target after the 64th blends at weight 0. A tween or a `.timeline`
track addresses one weight as `MorphWeights.weights.3`, as the tween above
does. See [Tweens and timelines](tweens-and-timelines.md). The Inspector shows
the component.

## What the loader reads

The loader reads the position and normal deltas of every target, sparse
accessors included, and the mesh's default weights. It does not read tangent
deltas. A sparse target costs what it moves, and the number of targets does not
limit the blend.

A file fails to load with a message when a target accessor cannot be read, or
when its meshes have different numbers of targets, since an entity has one set
of weights.

## The blend

A vertex is blended as `position + sum(weight * delta)` and
`normalize(normal + sum(weight * normal delta))`. The tangent and the texture
coordinates stay the mesh's. A skinned mesh is morphed first and skinned after,
so a target moves with the joints.

The bounds of an entity for culling grow by the sum over the targets of
`|weight|` times the target's longest delta. A weight of 2 or -1 does not lose
the mesh at the edge of the view.

The renderer blends on the GPU into a per-frame vertex buffer that the camera
and the shadow maps draw. An entity whose mesh has targets is one draw of its
own, not an instance of a batch. The last frame's blended vertices are kept, so
temporal antialiasing sees the motion of a morph like any other movement.

## Clips with weights

The `weights` channel of a glTF clip, with step, linear or cubic spline keys,
plays through the entity's [`Animator3D`](skeletal.md). While such a clip
plays, it writes the targets it animates and no others, so a tween or the game
can drive the rest. A crossfade into it starts from the weights as they were,
or from the weights of the clip it fades from when that one animates them. A
clip without a `weights` channel leaves the weights as they are.

The [animation graph](graph.md) evaluates poses only and does not drive
weights. An `Animator3D` on a model without joints runs only when the model has
a clip with weights.

## Limits

A mesh with morph targets has no levels of detail and is never an occluder.
SDFGI bakes its shape at rest.
