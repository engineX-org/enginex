# 3D overview

`enginex.render3d` draws 3D scenes on the same ECS and render graph as 2D. It is
in a build with the `3d` profile. The `hero3d` example, in `examples/hero3d/` of
the engine repository, uses most of it: a skinned hero and wolf, PBR props,
point and spot lights, and a sun with cascaded shadows.

## A first scene

In a `3d` build, `installDefaults` installs the 3D transforms, the 3D cameras,
the renderer, the [UI](../ui.md) and the [timers](../time.md#timers):

```zig
{{#include ../../../snippets/overview_3d.zig:install}}
```

A scene then needs a camera, a light and something to draw:

```zig
{{#include ../../../snippets/overview_3d.scene:entities}}
```

`builtin:ground`, `builtin:cube` and the other
[built-in meshes](models.md#built-in-meshes) need no file. [Models](models.md) has the
glTF files a game brings. The render graph needs at least an `opaque_pass`
stage, a `scene3d` pass that draws the lit meshes into a target. The
[render graph format](../../reference/render-graph-format.md#scene3d) lists
every stage. `enginex init --3d` makes a project with a scene and a graph
that work ([Your first 3D game](../../start/first-3d-game.md)).

In a scene file a position, a scale or any other `Vec3` field is three
numbers, `.pos = .{ x, y, z }`. A rotation is written in degrees as
`.rot_deg = .{ pitch, yaw, roll }`. The Inspector edits both with drag fields.

## Components

| Component                                     | What it does                                                    | Page                                                 |
| --------------------------------------------- | --------------------------------------------------------------- | ---------------------------------------------------- |
| `Transform3D`                                 | Position, rotation and scale, with the same hierarchy as 2D.    | [Transforms](../transforms.md)                       |
| `Mesh3D`                                      | Draws a glTF model or a built-in mesh.                          | [Models](models.md)                                  |
| `DirectionalLight3D`, `PointLight3D`, `SpotLight3D` | The sun, a lamp and a cone of light.                      | [Lights and shadows](lights-and-shadows.md)          |
| `Environment`                                 | The sky, ambient light, fog and the settings of the 3D effects. | [Environment](environment.md)                        |
| `FogVolume`                                   | A box or an ellipsoid of local fog.                             | [Volumetric fog](volumetric-fog.md)                  |
| `Decal`                                       | Projects textures onto the surfaces in its box.                 | [Decals](decals.md)                                  |
| `ReflectionProbe3D`                           | Captures the scene for the reflections of the surfaces in its box. | [Reflection probes](reflection-probes.md)         |
| `Terrain3D`                                   | Ground from a height grid, with splat layers and a collider.     | [Terrain](terrain.md)                                |
| `Line3D`                                      | A ribbon through a list of points: a rope or a cable.           | [Models](models.md#lines)                            |
| `GpuParticles3D`, `ParticleCollider`, `Trail3D` | Particles, what they bounce off, and trails.                  | [3D particles and trails](particles-and-trails.md)   |
| `Animator3D`                                  | Plays the clips of a skinned model.                             | [Skeletal animation](../animation/skeletal.md)       |
| `MorphWeights`                                | Blends the morph targets of a mesh.                             | [Morph targets](../animation/morph-targets.md)       |
| `JointAttachment`                             | Holds an entity to a joint of a skinned model.                  | [Joint attachments](../animation/attachments.md)     |
| `IkRig`                                       | Inverse kinematics and constraints on a skeleton.               | [Skeletal animation](../animation/skeletal.md)       |
| `Camera3D`, `CameraSwingArm3D`, `FirstPerson`, `CameraShake3D` | The view, the swing arm and first-person rigs, and camera shake. | [3D cameras](cameras.md)                             |

`render3d.components` is the list of all of them that a scene file can hold.

## The frame

The renderer builds a frame from what exists when the frame is drawn. Its
render hook loads the models of new entities and places the cameras, so a game
has no drawing code for its 3D scene.

Each frame sorts the lights into clusters, draws the shadow maps, draws the
opaque meshes and the sky, then the blended meshes, and then the stages of the
effects the graph has. The render graph decides which of these run and in
what order. The effects have their own pages: [Environment](environment.md),
[Post effects](post.md) and [Antialiasing](../antialiasing.md).

`--report-startup` prints where the launch time goes, up to the first frame.

## Limits

- Animation steps at the 60 Hz tick.
- Only output 0 of the render graph draws the 3D scene.
- Masked and blended primitives cast no shadows.
- Normals assume a uniform scale.
- The editor opens 3D scenes; [The 3D editor](../editor-3d.md) describes its
  Scene view.
