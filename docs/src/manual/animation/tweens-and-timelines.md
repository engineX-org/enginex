# Tweens and timelines

`enginex.anim` animates any field of a registered component by its path, in 2D
and in 3D. It handles floats, ints, bools, `Vec2`, `Vec3`, `Quat` and `Color`. A
tween is one field moving to a value. A timeline is a `.timeline` file with
tracks of keys and event keys, played by a component.

Install it once, with the registry and the source the game loads scenes with.
`Tween`, `DelayedCall`, `TimelinePlayer`, `AnimGraph` and `SpriteAnimator2D` are
built-in components, so scenes can hold them in every game.

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:install}}
```

## Tweens

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:tween}}
```

The path is `Component.field`, with the names scene files use. A vector,
quaternion or colour field opens its channels: `Transform3D.pos.y`,
`PointLight3D.color.a`. The value has the field's kind, and an integer also
fills a float field. `ease` defaults to `.linear` and `delay` to 0. `tag` is a
number of the game's that comes back in the events. A path that names nothing,
or a value of the wrong kind, is an error when you call `tween`. The reason is
in `an.message()`:

```text
anim: 'Door.speed': Door has no field 'speed' (fields: open, height)
anim: 'Door.open' is a bool field, but the value is a float
```

A tween is an entity with a `Tween` component, removed when it ends. It goes
through `Commands`, so it exists after the next sync point. Its time counts from
the tick it was made in, by whatever system or code made it, so it ends on the
tick its duration says.

- **Ends exactly.** A tween of 0.5 s at 60 Hz ends on tick 30 with the field set
  to `to` bit for bit, and raises `tween_done` on that tick.
- **Interruption.** A tween that starts takes its field over. It begins at the
  field's current value, so nothing jumps. A tween running on the same field
  (same entity, component and offset) ends with `tween_cancelled`.
  `an.cancel(entity, path)` stops tweens by hand and leaves the field where it
  is. A tween whose entity is destroyed ends with `tween_cancelled` too.
- **Sequences and groups.** `an.sequence(&cmd)` runs its steps one after another
  and `an.parallel(&cmd)` runs them all at once. `group.tween(...)` takes the
  same arguments as `an.tween`, and `sequence.wait(seconds)` adds a pause.
  `group_done` comes on the tick the last step ends: after the sum of the
  durations of a sequence, or the longest step of a parallel group.

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:sequence}}
```

`seq.id` is the `group` of the events. `Ease` has `linear`, `smooth` and
`smoother`, and `in_`, `out_` and `in_out_` forms of `quad`, `cubic`, `quart`,
`quint`, `sine`, `expo`, `circ`, `back`, `elastic` and `bounce`. Every curve is
0 at 0 and 1 at 1. The camera blends use the same enum.

`an.set` writes a value into a field at once, with the path and the value
`tween` takes:

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:set}}
```

The tweens made before the call on that field end with `tween_cancelled`, and a
tween made after it runs from the new value. A target without the component is
`error.NoComponent`. `an.check` takes the same arguments and gives the same
errors without writing, for code that wants to know before it starts a tween.

## A value that is not a component field

A tween reaches a value by `Component.field`. A game keeps the values it
animates, such as a screen fade, a HUD alpha or a music volume, as fields of a
component of its own on one named entity:

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:components}}
```

A path that starts with `#` names an entity of the scene, so the tween can be
made from any entity:

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:fade}}
```

The game reads `Fade.alpha` where it draws. A pointer to a plain field would
dangle when its owner moves, could not be saved with the scene, and could not
be cancelled by field, so tweens have no pointer target. The
[timeline format](../../reference/timeline-format.md) page explains how a `#`
name is found.

## Delayed calls

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:after}}
```

`an.after(&cmd, seconds, .{ .tag = n })` waits, then sends a `call_done` event
with the tag. With `.callback` set it also runs the callback. The result is an
id, and `an.cancelCall(id)` stops the call before it fires, which ends it with
`call_cancelled`. A call is an entity with a `DelayedCall` component, spawned
through `Commands`. Its time counts from the tick it was made in, and it fires
once, on the tick its time ends, as a tween does.

A callback is `.{ .f = fn (ctx: *anyopaque, tag: u32) void, .ctx = ptr }`. It
runs inside the anim step, so it changes the world through `Commands`. The
callback is not saved: a call loaded from a scene sends its event only. A call
loaded from a scene without an `id` gets the next free one when the step first
sees it, in the order the calls were made. Read it from the `DelayedCall`
component.

## Unscaled time

A game that slows or stops time, for a hit-stop or a pause, calls
`world.updateScaled(scaled_dt, real_dt)`. The runner does this with
`app.tick_seconds * ctx.run.time_scale` and `app.tick_seconds`, and
`world.update(dt)` passes `dt` twice. Systems read the second as
`World.real_dt`. A tween or a delayed call made with `.unscaled = true`
advances by `real_dt` and keeps running under a time scale of 0, while the
others wait. `unscaled` is saved with the tween or the call.

A game that pauses by not calling `world.update` stops anim too, the unscaled
tweens and calls included. They go on when the world updates again. To keep
unscaled time running in a pause, call `world.updateScaled(0, real_dt)`.

## Timelines

A `.timeline` file is a [data file](../data-files.md), read through the same
`Source` as scenes. A `TimelinePlayer` component names it and plays it on its
entity, or on its `target`:

```zig
{{#include ../../../snippets/tweens_and_timelines.scene:player}}
```

`TimelinePlayer` has `asset`, `target`, `playing`, `loop`, `speed` and `time`,
and the methods `play`, `pause`, `restart` and `seek`. `seek` moves without
firing the events in between. Scenes save the player, not the tracks. A player
that does not loop stops on its last key with `timeline_done`, the tracks at
their last values. A looping one fires the keys of each lap, the ones at time 0
included. A player added during tick N runs from tick N + 1 on. The
[timeline format](../../reference/timeline-format.md) page has the file, the
paths and the errors.

## Events

`anim.install` adds the event queue `e.ecs.Events(anim.Event)`, and the step
sends what happened to it. A system reads the events with
`e.ecs.EventReader(anim.Event)`, as [ECS](../ecs.md#events) describes:

```zig
{{#include ../../../snippets/tweens_and_timelines.zig:events}}
```

The kinds are `tween_done`, `tween_cancelled`, `tween_failed`, `call_done`,
`call_cancelled`, `group_done`, `timeline_event`, `timeline_done`,
`timeline_failed`, `sprite_frame_event`, `sprite_clip_done`, `sprite_failed` and
`graph_event`. The step runs in `.update`. Systems in the set `.react`
(`world.addSystemIn(.update, .react, "name", f)`), and everything in
`.post_update` and `.render_extract`, read this tick's events, whatever order
they were added in. Other `.update` systems read them on the next tick. Code
outside the systems keeps an `Events(anim.Event).Cursor` and reads with
`world.resource(e.ecs.Events(anim.Event)).?.read(&cursor)`.

A timeline, an animation graph or a sheet that fails to load also logs its
message, naming the file, once at the error level, and the engine does not read the file
again until the editor writes files or reloads the scene. The failure event stays
for a game that reacts to it.

## Determinism

Time is the world's `dt` added once per tick, so a tween ends on a tick that
depends only on the duration and the tick length, never on a clock. Easing and
curves use `enginex.math.det`. Tweens run in the order they were made and
players in entity order, whatever the worker count. The state of tweens and
players is saved in scenes, a tween's target by scene id. A scene saved in the
middle of a run and loaded again goes on with the same bits. The
[determinism](../determinism.md) page covers the rest of the engine.

Tweens made in code have no scene id, so a scene saves the tweens that came
from a file and not the ones a game added while it ran. Paths in a loaded scene
stay valid while its `LoadResult` lives.

The curve sampler, `anim.curve`, is for tweens and timelines. The skeletal
sampler has its own, as [skeletal animation](skeletal.md) explains.
