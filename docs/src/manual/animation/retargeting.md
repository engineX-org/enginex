# Retargeting

A clip made for one humanoid rig plays on another with different joint names,
proportions and rest pose. The engine bakes the clip for the target skeleton
once, when the [library](clip-libraries.md) loads. Playback,
[level of detail](lod.md), [IK](ik.md) and
[joint attachments](attachments.md) then see an ordinary clip.

```zig
{{#include ../../../snippets/retargeting.zig:retarget}}
```

There is no field to set. A library is retargeted when fewer than half of the
joints it animates have a joint of the same name in the model. The `.bonemap`
of the library can force it with `.retarget = .always`. A library that cannot
be retargeted, and whose clips do not animate the model's root joint, is
refused. The message says which roles are missing.

## Roles

A rig fills 56 roles:

- `root`, `hips`, `spine`, `chest`, `upper_chest`, `neck`, `head`, `jaw`,
  `eye_l` and `eye_r`.
- Per side: `shoulder`, `upper_arm`, `lower_arm`, `hand`, `upper_leg`,
  `lower_leg`, `foot` and `toes`, written `upper_arm_l`.
- Per side, fifteen finger bones: `thumb_metacarpal`, `thumb_proximal`,
  `thumb_distal`, and `proximal`, `intermediate` and `distal` for `index`,
  `middle`, `ring` and `little`.

Left is the +x side of the model, which faces +z as in glTF. Both rigs need
the hips, the spine, both upper and lower arms and both upper and lower legs.
`anim.humanoid.Role.all` lists the roles.

## The bone map

A `.bonemap` file beside a model maps roles to joint names: `human.glb` has
`human.bonemap`. A library has its own beside it. Both files are optional.
Without one, the map is a guess from the joint names. The guess knows Mixamo,
Blender Rigify (`DEF-` bones), MakeHuman and MPFB, the mannequin naming of
`character.glb` and a generic set. It picks the scheme that explains the most
joints. `.guess = false` turns it off.

```zig
{{#include ../../../snippets/retargeting.bonemap}}
```

- An entry with an empty joint, like `jaw` above, leaves its role without a
  joint whatever the guess says.
- `keep_translation` lists roles that carry their local displacement from the
  source.
- `hips_scale` replaces the ratio of the hips heights, which scales the
  translation of `root` and `hips`.

The file is ZON, like scenes, materials and render graphs. It belongs to a rig,
so every entity and library that uses the rig shares it.

## How a clip is carried over

For each role both rigs fill, the engine turns the target's bone onto the
source's bone at rest, for example an A-pose onto a T-pose. It then gives the
bone the source joint's rotation away from its rest rotation, in model space.
The bones point where the source bones point, whatever the local axes of
either rig are.

The translation of `root` and `hips` is the source's displacement from its
rest position, times the ratio of the hips heights above the feet or
`hips_scale`. Roles in `keep_translation` carry their displacement the same
way. Every other translation and every scale track is dropped.

Target joints without a role keep their rest pose. Source joints without a
role are ignored.

## Checking a map

The Inspector of an `Animator3D` lists the library that was retargeted, the
scheme of each rig and the roles one rig lacks. It also lists each entry of a
`.bonemap` that names no joint, names a joint twice, sits on the other side of
the model or breaks a limb chain.

The Bone Map panel of the engine [editor](../editor.md) edits the file. An
editor of your own uses the same calls:

- `render3d.retarget.mappingOf(arena, &ctx.assets.files, model)` gives the
  joints, the map in use, the guess and the issues.
- `render3d.retarget.save(&ctx.assets.files, path, file)` writes the file
  beside the model, below the asset folder.
- `ctx.assets.clips.preview` retargets one clip with maps given as values and
  touches no clip a game plays.

## Reloading and cost

While `ctx.gfx.hot_reload` is on, the bake runs again when the library, the
model or either `.bonemap` changes. A clip is baked once per library, skeleton
and bone map, and every entity of that skeleton shares it. A baked clip costs
nothing per tick, so the engine does not retarget at run time.

## Limits

Both rigs must use +y up and +z forward. The rest alignment uses the direction
between joints. A rig whose joints are not where their names say, such as a
hips joint with no bone below it, needs an explicit map.

`examples/anim3d` in the engine repository has a test pair: `character.glb`,
with 65 joints in a T-pose, and a MakeHuman character with 163 joints in an
A-pose, whose explicit map is `human.bonemap`.
