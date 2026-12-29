# Animation graph format

An `.animgraph` file is ZON. [Animation graph](../manual/animation/graph.md)
explains how a game runs one. This is the graph of `examples/hero3d` in the
engine repository:

```zig
{{#include ../../snippets/animation-graph.animgraph}}
```

## The file

| Field     | Default | Meaning                                                                                       |
| --------- | ------- | --------------------------------------------------------------------------------------------- |
| `version` |         | 1.                                                                                            |
| `params`  | none    | The parameters, at most 16.                                                                   |
| `masks`   | none    | Named joint masks for layers.                                                                 |
| `nodes`   | none    | The nodes, at most 128.                                                                       |
| `output`  | 0       | The id of the `output` node.                                                                  |
| `next_id` | 0       | The lowest id an editor gives a new node. A file written by hand leaves it out; the game ignores it. |

A parameter has a `name`, a `kind` (`.float`, `.bool`, `.int` or `.trigger`,
default `.float`) and a `default` value (0). Two parameters cannot have the
same name.

A mask has a `name`, the `joints` it names, and `children` (true), which also
takes every joint below them.

## Nodes

Every node has an `id`, unique in the file, and a `kind`. `pos` is its place on
the editor's canvas (`.{ 0, 0 }`), and `comment` and `group` are optional
strings. The graph the runtime sees is the tree below `output`. A node may have
one parent only, and nodes that `output` does not reach are ignored. Nesting is
at most 10 levels deep.

| Kind          | Fields                                                                                                 |
| ------------- | ------------------------------------------------------------------------------------------------------ |
| `clip`        | `clip` (the clip's name), `speed` (1), `loop` (true), `sync` (a group name, empty for none), `events` |
| `blend1d`     | `param`, `entries`: each `.{ .node = id, .at = value }`                                               |
| `blend2d`     | `x`, `y` (parameter names), `entries`: each `.{ .node = id, .x = value, .y = value }`, at most 64     |
| `state`       | `name`, `motion` (the id of any node)                                                                  |
| `machine`     | `entry` (a state id), `states` (state ids), `transitions`                                              |
| `layer`       | `input`, `weight` (1), `weight_param` (a float parameter, empty for none), `mask` (empty for every joint), `additive` (false) |
| `output`      | `layers`: layer ids, the first being the base                                                          |
| `pose_source` | `source` (the name given to `Anim.addPoseSource`), `arg` (0)                                          |

A clip event is `.{ .t = time, .name = "swing" }`, with `t` the normalised time
in the clip, from 0 to 1. An event at 0 fires on each wrap of a loop, not on
entry. A graph has at most 16 clip nodes, 32 states, 8 machines and 4 layers.
The base layer ignores its weight and mask.

`blend1d` entries are sorted by `at`. Below the first or above the last, the
end clip plays alone. A `blend2d` with fewer than three points that are not on
a line plays the nearest entry alone.

## Transitions

| Field        | Default   | Meaning                                                                              |
| ------------ | --------- | ------------------------------------------------------------------------------------ |
| `from`       | 0         | The state it leaves. Ignored when `any` is set.                                      |
| `any`        | false     | The transition leaves the machine's any state.                                       |
| `to`         |           | The state it enters.                                                                 |
| `duration`   | 0.2       | Seconds of crossfade.                                                                |
| `exit_time`  | -1        | Normalised time in the state that has to be reached first. Negative for none.        |
| `priority`   | 0         | Transitions are tried highest first, then in file order. The first that holds starts. |
| `ease`       | `.linear` | `.linear` or `.smooth`.                                                              |
| `conditions` | none      | All of them have to hold. Alternatives are separate transitions.                     |

A condition is `.{ .param = name, .op = op, .value = number }`. `op` is one of
`.gt`, `.ge`, `.lt`, `.le`, `.eq`, `.ne`, `.is_true`, `.is_false` and
`.fired`. `.fired` needs a trigger, and consumes it when the transition starts.
While a machine crossfades, it starts no new transition.

## Errors

`Anim.loadGraph` refuses a file and puts the reason in `Anim.diag` when two
nodes or parameters share an id or name, a node refers to a node that does not
exist, a node has two parents or is its own ancestor, a limit above is passed,
an event is outside 0 to 1, a name refers to no parameter or mask, a
transition leaves or enters a node that is not a state of its machine, goes
from a state to itself or has a negative duration.
