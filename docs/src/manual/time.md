# Time, timers and pause

A world has two clocks. Game time moves the game: the runner slows it with
`ctx.run.time_scale`, and it stops while the world is paused. Real time is the
time of the tick before either.

## The time of a tick

`e.ecs.Time` is a resource of every world. A system reads it with
`e.ecs.Res(e.ecs.Time)`:

```zig
{{#include ../../snippets/time.zig:time}}
```

- `dt` is the game time of the tick, in seconds: `app.tick_seconds` times
  `time_scale`, and 0 while the world is paused.
- `real_dt` is the time of the tick before the time scale and the pause.
- `elapsed` and `real_elapsed` are their sums since the world was made, and
  `paused` says whether the world is paused.

`world.updateScaled(dt, real_dt)` sets it before the first phase.
`world.update(dt)` passes `dt` twice. A system that takes `*ecs.World`, and
code outside the systems, reads it with `world.time()`.

## Timers

`e.timer.install(world)` adds the `e.timer.Timers` resource, the event queue
`e.ecs.Events(e.timer.Fired)` and the step, and `e.installDefaults` calls it.
`timers.after` makes a timer and needs no `Commands`, so `create`, `tick`
and systems all call it:

```zig
{{#include ../../snippets/time.zig:game}}
```

- `.seconds` is the time to wait, and between two firings.
- `.times` is how many times it fires, 1 by default. 0 fires until
  `timers.cancel(id)` ends it.
- `.clock = .scaled`, the default, runs on game time: `time_scale` slows it
  and a pause stops it. `.clock = .unscaled` runs on real time, through a
  hit-stop or a pause.
- `.tag` is a number of the game's, handed back in the event.
- `.send = false` keeps the firings out of the event queue. A system that runs
  after the step asks `timers.firedCount(id)` how many times the timer has
  fired. It is null once the timer ended in an earlier tick.

Each firing sends one `e.timer.Fired`, with the timer's `entity`, `id`,
`tag`, `count` (1 on the first firing) and `last`. A system reads it with
`e.ecs.EventReader(e.timer.Fired)`, as [ECS](ecs.md#events) describes. The
step runs in `.update`, in the set `.time`, before `.game`, so a `.game`
system reads a firing in the tick it happens.

A timer of `seconds` made during tick N fires on the tick where the time it
has seen reaches `seconds`, whether the game made it before the update or a
system made it before or after the step: 0.5 s at 60 Hz fires on tick N + 29.
A repeating timer keeps the time past each firing, so it does not drift, and a
tick longer than the interval fires it more than once.

A timer is a `Timer` component, so scenes save it and a reloaded scene fires
it on the same tick. `timers.after` puts it on an entity of its own, which goes
when the timer ends. A `Timer` that a scene puts on another entity ends by
removing only the component. A timer loaded without an `id` gets the next free
one when the step first sees it, in the order the timers were made.

A scene waits without code through the rules of an `OnTimer`, which
[Rules](behaviour.md#the-start-of-an-entity-and-a-timer) describes.

## Pause

`world.pause(sets)` pauses the world from the next update on, until
`world.unpause()`:

- The systems of the sets in `sets` do not run. Scripts stop with `.game`.
- Game time stops for every system: `dt` and `Time.dt` are 0, so scaled
  timers, tweens, sprite animators and the physics do not advance even in a
  set that runs.
- Real time goes on. Systems of the other sets read `Time.real_dt`, unscaled
  timers fire and unscaled tweens play. The set `.ui` is for game code that
  runs in a pause: menus and the HUD.

The `game` above pauses `.game`, `.anim`, `.physics`, `.nav` and `.steering`
while its menu is open, and its blinking timer runs on real time. Leaving
`.anim` out of the list keeps the unscaled tweens of a pause menu playing
while the scaled ones wait. `pause(&.{})` stops only game time.

`time_scale` and the pause are separate. A time scale of 0 stops game time
too, but every system still runs. A pause keeps the time scale, which applies
again after `unpause`. The pause belongs to the world: a world made again, as
`ctx.reloadScene` does, starts unpaused. The render hooks run in a pause, so
the paused world is still drawn.
