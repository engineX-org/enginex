# Clip libraries

A character does not have to carry its clips. `Animator3D.libraries` lists
`.glb` files whose clips play on the entity's model when it has the same
skeleton:

```zig
{{#include ../../../snippets/clip-libraries.zig:library}}
```

In a scene file:

```zig
{{#include ../../../snippets/clip-libraries.scene:scene}}
```

The [animation graph](graph.md) of the entity binds its clip nodes through the
same list.

## How a library binds

A library is a glTF file with animations. Its channels bind to the model's
skeleton by node name, so the order of the joints or nodes in either file does
not matter. A library may keep a mesh, a skin and joints of its own. A joint
that the skeleton has and the clip does not animate keeps its rest pose, as in
a clip of the model's own file.

A channel that animates a joint the skeleton lacks, such as a prop bone or a
renamed joint, is dropped, and the rest of the clip plays. One warning per
library and model names the first 8 dropped joints and the number of the
others:

```text
clip library: lib.glb: the channels of the joints 'Prop' are dropped, model.glb has no joint of that name
```

When the library has a skin, only the joints of that skin count. Without one,
every animated node does.

## When a library does not fit

The engine compares the joints a library animates with the model's joints by
name:

- When at least half of them exist in the model, or a clip animates the
  model's root joint, the library binds by name.
- When fewer than half exist, the engine tries to
  [retarget](retargeting.md) the library, which works when both rigs are
  humanoid.
- When retargeting fails and no clip animates the model's root joint, the
  library is refused. The message names both files and says why, and the model
  keeps its own clips.

## Names

A name is looked up in the model's own clips first, then in the libraries in
list order. A clip that an earlier source hides is not played, and the first
time it is hidden a message says which source won. The Inspector lists every
clip the entity can play, library clips included, in the picker of `clip`.

## Morph weights

A `weights` channel of a library clip moves the [morph
targets](morph-targets.md)
of the mesh when the target count is the same and, where both files name their
targets, the names match in order. Otherwise the channel is dropped with a
message, since weights are positional and would move the wrong shapes. A model
without a skeleton takes no libraries.

## Cost and reloading

A clip is baked once per library file and skeleton, which is the joint names,
parents and rest pose. Every model with that skeleton shares the bake, whatever
file its mesh is in, so two characters of one rig cost one set of baked clips.
The clips of a model go when its asset unloads, and a baked library clip goes
with the last model that uses it.

While `ctx.gfx.hot_reload` is on, in Debug builds outside lockstep runs, the
renderer checks the size and modification time of the library files once a
second. It reads the files that differ and bakes again those whose bytes
changed. The entities that play a clip of a changed library keep their place by
clip name.

A file with more than one skin fails to load, since a library binds to one
skeleton at a time.

`tools/trim_glb.py --mesh-only` and `--clips-only`, in the engine repository,
split a file into a mesh and a library.
