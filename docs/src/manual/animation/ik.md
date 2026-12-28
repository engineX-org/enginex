# Inverse kinematics and constraints

A `render3d.IkRig` runs constraints on the pose of an
[`Animator3D`](skeletal.md), with or without an [`AnimGraph`](graph.md). The
constraints run after the clip or the graph made the pose and before the
palette is built, so the skin, the motion vectors and every
[joint attachment](attachments.md) see the result.

```zig
{{#include ../../../snippets/ik.zig:rig}}
```

`render3d.ik.install(world, mask)` sets the physics layers that the rays of
`foot` constraints hit. Without the call they hit every layer.

One component holds a list of constraints, because a character has two legs
and two arms and an entity has one component of a type. The rig keeps its own
copy of the list, so the array passed to `.init` can be a local value. A rig
holds up to 8 constraints. A constraint holds up to 8 `joints`, and up to 7
`twist_joints`, because the twist's chain also holds its source. That is as
many as the solver's plan has room for. A scene file with more fails to load.
A scene file saves the list, and the Inspector edits its fields and hides the
ones a kind does not use.

| `kind`     | Joints                                          | What it does |
| ---------- | ----------------------------------------------- | ------------ |
| `two_bone` | `root`, `mid`, `tip`                            | The tip reaches the target. The mid joint bends towards the pole (`use_pole`, `pole`, `pole_pos`), or keeps the plane the animation had. `soft` eases the limb into full extension. A target out of reach leaves the limb straight and pointing at it. `match_rotation` turns the tip to the target entity's rotation. |
| `look_at`  | `joints`, parent first                          | The `aim_axis` of the last joint turns to the target. Later joints take more of the turn. `max_angle_deg` limits the whole turn and `limit_deg` each joint. |
| `chain`    | `joints`, parent first                          | Cyclic coordinate descent moves the last joint to the target. Every joint but the last stays within `limit_deg` of the animation. |
| `twist`    | `tip` is the source, `twist_joints` the others  | The twist of the source about its bone is spread over the twist joints, the last of them taking all of it. |
| `foot`     | `root`, `mid`, `tip`                            | A ray goes down from the animated foot. The foot is raised or lowered by the height of the ground over the entity's origin, and tilts to the ground's normal while it is planted (`max_tilt_deg`, `plant_height`). The rig's `hips` joint drops by the largest drop of its feet, at most `max_drop`, so both feet reach. |

## Targets

`target` is an entity or null. `target_pos` is a point in that entity's space,
or in the world when there is no entity. `smooth` is a time in seconds: the
target the solver sees follows the real one with that lag, so a target that
jumps does not snap the limb. A target entity that is gone disables the
constraint.

## Joints

Joints are named by their glTF node name, as for a joint attachment. They are
resolved when the model loads, and again when a name or the model changes. A
name the model lacks, or joints that are not parent and child in order, show in
the Inspector and disable that constraint. The Inspector also says when the
entity has no `Animator3D` or foot placement has no physics world.

## Solvers

Two-bone IK is closed form, so the tip lands exactly on a reachable target. A
`two_bone` limb keeps the world rotation of its tip as the animation had it,
unless `match_rotation` or the foot tilt sets it. A `chain` turns one joint at a
time, so a limit is a clamp on one rotation. For the short chains of a tail, a
spine or an arm it converges in a few passes, and slowly only near full
extension. A `chain` tip follows its parent.

## Weights

A constraint has a `weight`, and the rig has one for all of them. A weight of 0
skips the step, so the pose is bit-equal to the entity without IK. In between,
each joint's rotation is a blend from the animation's to the solved one, so
ramping a weight moves joints smoothly.

## In the tick

The animation system first gathers every rig in one serial pass, in query
order. It resolves names, reads target entities, casts the foot rays and
smooths the targets. The evaluation then applies each entity's plan to its pose
in parallel, so no result depends on a thread. The foot rays start from the
pose the animation made in the tick before.

An entity whose [level of detail](lod.md) rate reaches `base_rate` skips IK.
An entity with IK shares a pose only with entities that have the same plan. A
hidden entity is not gathered, and the frame that draws it again evaluates its
pose with IK.

## Gameplay reads the clip

`jointWorldLogic`, of `render3d.attach` and `render3d.anim`, stays the pose of
the clip or graph without IK. Gameplay reads it, and it is the same for 0 and N
workers and every level of detail. IK depends on the physics world and the
tick history. A game that needs the displayed joint reads the palette with
`render3d.anim.FramePalettes.current`, or attaches an entity to the joint.

## In the editor

The Scene view draws the rig of the selected entity on top of the meshes. Each
constraint gets its chain where the skin shows it, a sphere at its target and a
box at its pole. A `look_at` gets a cone of `max_angle_deg` about the
animation's aim, and a `chain` a cone of `limit_deg` at each joint but the last.
A `foot` gets its ray and, where the ray hits, a cross and an arrow along the
normal. A constraint with weight 0 is drawn dim. In edit mode the targets are
where they are now, and while the game runs they are the smoothed ones the
solver uses.

`render3d.ik.probe(world, entity, index, smoothed)` returns the same points in
world space and writes nothing.

## Limits

There is no IK on a model without an `Animator3D`, no spring bones and no pole
for `look_at`. Foot placement assumes that the entity's origin is on the floor
the animation was made for, as a character controller has it. It has no foot
lock: a planted foot follows the animation's own motion.
