# Joint attachments

`render3d.JointAttachment` makes an entity follow a joint of a skinned model: a
sword in a hand, a hat on a head, a light on a lantern.

```zig
{{#include ../../../snippets/attachments.zig:attach}}
```

- `target` is the entity with the skinned `Mesh3D`.
- `joint` is the joint's glTF node name.
- `offset` places the entity relative to the joint.

The entity's world transform is the target's world transform, times the
joint's position and rotation, times `offset`. The joint's scale is dropped.
The entity needs a `Transform3D`. Its own `Transform3D` and `ChildOf` are
ignored while the attachment resolves. Its children follow it through the
[hierarchy](../transforms.md), so a particle emitter, a light or a collider
under the sword moves with it.

## Joint names

A scene file saves the joint's name, never an index:

```zig
{{#include ../../../snippets/attachments.scene:scene}}
```

The joint is resolved when the target's model loads, and again when the model,
its file or the name changes. A name the model lacks is reported once, in
`ctx.lastReport()` and the editor's console:

```text
render3d: JointAttachment of entity 7: 'hero.glb' has no joint 'Elbow'
```

The entity then stays at the target's origin, with the offset, and the
Inspector shows the problem under the component.

## What it follows

The attachment follows the pose the skin is drawn with, with [IK](ik.md)
applied. [Level of detail](lod.md) interpolation, a pose held under a budget, a
shared pose and the catch-up of a mesh that was hidden are all in it, so the
entity is never a frame behind the skin. A target that is skipped as hidden
keeps its last joint and moves with its entity. An `Animator3D` with `lod_pin`
is never hidden or slowed.

The attachment is placed twice:

- In the tick, after every transform propagation, from the tick's palette and
  world transform. Gameplay, cameras, trails and physics read it in the same
  tick.
- In each frame, before anything is drawn, from the target's world transform
  at the frame's `alpha` and the palette the draw uses. The frame's values are
  undone at the start of the next tick, so a render never changes what the
  simulation reads.

## Joints for gameplay

Gameplay that needs a joint where the logic puts it, such as a hit box or a
muzzle, reads `render3d.attach.jointWorldLogic(world, target, name)`, as
`handInTheWorld` does above. For a matrix in model space there are
`render3d.anim.jointWorldLogic(animator, model, index)` and
`render3d.anim_graph.jointWorldLogic(graph, model, index)`.

These calls read the logic state of the animator or the graph, with no level of
detail, budget, sharing, hiding or IK. They give the same bytes for 0 and N
workers. Like every pose, they are not bit-identical across CPUs, so a lockstep
game across machines should not drive state from them. See
[Skeletal animation](skeletal.md#determinism).

To read one joint of one clip, `Clip.sampleJoint(joint, time)` gives its local
transform.

## In the editor

The Inspector lists the target's joints in a searchable combo, and a name that
is not in the list can be typed too. While the attachment is selected, the
Scene view draws the joint, its axes and a line to the entity.

## Cost

A world with no `JointAttachment` pays one component count a tick and a frame.
With attachments, each placement walks the entities with `ChildOf` once per
level of children below an attached entity.
