# Timeline format

A `.timeline` file holds tracks of keys that animate component fields over
time, and event keys that fire at times. It is a
[data file](../manual/data-files.md) with `.version = 1`. A `TimelinePlayer`
component plays it, as
[tweens and timelines](../manual/animation/tweens-and-timelines.md) explains.

```zig
{{#include ../../snippets/timeline_format.timeline}}
```

The player is a component of the door's entity:

```zig
{{#include ../../snippets/timeline_format.scene:player}}
```

## Fields

| Field      | Meaning                                                                                       |
| ---------- | --------------------------------------------------------------------------------------------- |
| `duration` | Seconds. 0 means the time of the last key or event.                                           |
| `tracks`   | One track per field: `component`, `field`, an optional `path` and the `keys`.                |
| `events`   | Event keys, each with a time `t` and a `name`. A player raises `timeline_event` with the name. |

`component` is the component's name in scene files and `field` a field path
below it: `pos`, `color.a`, `intensity`.

## Keys

- A key has a time `t`, a `value` and the `curve` that shapes the way to the
  next key. Keys go in time order.
- The curves are `.linear` (the default), `.step` (hold until the next key),
  `.{ .ease = .in_quad }` with any `Ease`, and
  `.{ .bezier = .{ x1, y1, x2, y2 } }`. The Bezier is a cubic through (0,0) and
  (1,1), with x1 and x2 in 0 to 1. The last key's curve is unused.
- Before the first key a track holds the first value, and after the last key
  the last value.
- The value is tagged: `.float`, `.int`, `.bool`, `.vec2`, `.vec3`, `.quat_deg`
  (pitch, yaw and roll in degrees) or `.color`. It has the field's kind, and an
  `.int` also fills a float. Quaternions blend by slerp, ints round, and bools
  hold until the next key.

## Paths

A track changes the player's entity, or its `target`, unless it has a `.path`.
A path is entity names separated by `/`, each a child (`ChildOf`) of the one
before, starting below the player's target. `"Hinge/Lamp"` is the child `Lamp`
of the child `Hinge`. The names are the ones scene files give entities with
`.name`, so a cutscene on one entity can move a door, a lamp and a camera.

A path that starts with `#` names an entity anywhere in the player's own scope,
and may go on down through children: `"#Camera"`, `"#Lamp/Bulb"`. The scope is
the prefab instance the player's entity belongs to, every entity the instance
made, its root included. A door prefab instanced twice finds its own `Lamp` in
each. A player in no prefab instance has its scene as its scope: every entity
of the same `scene.Scenes.load` that is not inside a prefab instance. The root
of an instance is in the scene, and its inner entities are not. Scenes loaded
side by side each have their own scope, so two of them can both hold an entity
called `Gate`. Any name works, with no marker on the entity, but it has to be
unique in the scope.

The paths are resolved once, when the player first steps and again after
`restart()`, not every tick. Reparenting or renaming entities during playback
does not rebind. A name that matches several children takes the one with the
lowest scene id. Entities that were not loaded from a scene come after, by
entity id. The choice is the same on every run and after a save and load.

In code, `an.find(scope_entity, "#Lamp")` returns the entity, or
`error.NotFound` or `error.Ambiguous` with the message in `an.message()`. A path
without `#` goes down from `scope_entity`. A tween path may start with an
entity too: `"#Lamp.PointLight3D.intensity"`. The entity part ends at the first
`.`, so names in paths cannot contain one.

## Errors

`an.load(path)` checks a file. A field that is not there, a key of the wrong
kind or keys out of order is an error with the file, the track and the reason.
A player whose file fails stops and raises `timeline_failed` with the message.
A path that does not resolve stops the player the same way:

```text
anim/door.timeline: track 2 (PointLight3D.intensity): no child 'Lamp' under 'Hinge'
anim/door.timeline: track 3 (Transform3D.rot): no entity called 'Camera' in this scene
anim/door.timeline: track 3 (Transform3D.rot): 'Camera' is called by 2 entities in this scene: scene id 12 (no parent) and scene id 31 (parent 'Hall')
```

The Inspector shows a `TimelinePlayer` with one row per track: the name of the
entity its path reaches, or a red `not found: <name>` or the duplicate message.
The rows are computed when drawn, so renaming an entity into a clash shows at
once. A component of a game gets such rows by declaring
`pub fn sceneNotes(self: *const T, world: *ecs.World, e: Entity, out:
*scene.Notes) void`.
