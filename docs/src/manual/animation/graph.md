# Animation graph

An `anim.AnimGraph` component runs an `.animgraph` file on a skinned model. A
graph has parameters, hierarchical state machines, 1D and 2D blend spaces,
layers with bone masks, additive layers, clip events and sync groups. The
entity also has an empty [`Animator3D`](skeletal.md), which holds its palette,
and a `Mesh3D`.

```zig
{{#include ../../../snippets/animation-graph.zig:game}}
```

- `anim.install` adds the `Anim` resource that loads graphs.
- `loadGraph` loads and checks the file once. A file that is missing, does not
  parse or does not hold together returns an error, with the message in
  `Anim.diag`.
- `param(name)` resolves a parameter name once, at load. The game then sets
  values every tick with the handle, with no strings: `setFloat`, `setBool`,
  `setInt` and `trigger`.
- A trigger stays set until a transition that waits for it starts.
- A clip event arrives in the queue of `anim.Event`s as a `graph_event`.
  `name` is the event, and `tag` is the id of the clip node.

`AnimGraph` is a built-in component. A scene saves its asset, speed,
parameters and state, never the graph. The clip nodes of a graph also play
clips of the animator's [libraries](clip-libraries.md).

## The file

The file is ZON. Every node has a stable `id` and refers to other nodes by id,
so a node editor can load and save it and a save keeps all of it. This is the
graph of `examples/hero3d` in the engine repository:

```zig
{{#include ../../../snippets/animation-graph.animgraph}}
```

[Animation graph format](../../reference/animgraph-format.md) lists every field
and limit. `examples/anim3d/anim/character.animgraph` is a second example.

## State machines

A state's motion is any node, so a machine inside a state makes the machines
hierarchical. A transition has conditions on parameters and triggers, a
duration, an exit time and a priority. Entering a state restarts everything
below it. A transition that starts on a tick already has `dt / duration` of its
weight.

A machine has an any state of its own. Its transitions apply only while the
machine is active, and never to the state the machine is in.

## Blend spaces

`blend1d` mixes the two clips around the parameter's value. `blend2d`
triangulates its points once at load and mixes the three clips of the triangle
that holds the point. A point outside the triangulation is moved to its nearest
point.

## Layers

A layer has a weight, which a parameter can scale, and a mask of joints, with
or without their children. An additive layer adds the difference between its
pose and the rest pose. A layer whose weight goes from zero to above zero
starts from the beginning, so an action layer plays from its start each time it
is switched on.

## Events and sync groups

A clip event fires on the tick the clip's phase passes it, once, also across
loop wraps and in a sync group. Clips with the same `sync` name share one
normalised phase: the clip of the group with the most weight leads.

## Motion matching

A `pose_source` node takes its pose from code registered with
`Anim.addPoseSource` (`anim.graph.PoseSource`). It is the slot a motion
matching search fills. The engine has no search of its own.

## Determinism

The pose is presentation, like every pose. See
[Skeletal animation](skeletal.md#determinism). The logic is gameplay. The
parameters, active states, transition progress, clip phases and event firing
use plain IEEE arithmetic in one fixed order, so they are the same on every CPU
and for any number of workers.

`AnimGraph.hashInto` hashes exactly `AnimGraph.logic`: the parameter values and
which of them were written, every machine's current and next state, transition
and elapsed time, every clip's phase, which clips were active, the time in each
state, which layers were on and the tick count. Weights, the transition
history, poses and palettes are not hashed. A scene saved mid-run and loaded
again continues with the same hash.

## Cost

The compiled graph is a flat array of nodes with children ahead of their
parents. A tick steps the logic, then evaluates the pose bottom-up in scratch
poses and writes the palette. Nothing allocates.

## In the editor

The Animation Graph Editor panel of the [editor](../editor.md) edits these
files. It saves with `anim.graph_text.write`: one parameter, mask and node per
line, the samples of a blend and the transitions of a machine one per line
below their node, and fields at their default left out. A save of an untouched
file leaves its bytes as they are.

The editor saves a graph where the game reads it: below the source folder, or
below the asset folder for a game that installs with
`anim.install(world, .{ .registry = ctx.registry, .source = ctx.source, .root =
.assets })`.
