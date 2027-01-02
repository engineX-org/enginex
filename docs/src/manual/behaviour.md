# Rules

A rule is a component that makes something happen in the game with no code of
its own. It has a trigger and a list of actions, and runs the actions when the
trigger happens. `enginex.behaviour` has five components, and each holds a list
of rules. The rules of `OnTouch` run when another entity starts or stops
touching its entity. Those of `OnAction` run when an input action is pressed,
and those of `OnAnimEvent` when an animation of the entity sends an event. Those
of `OnStart` run when the entity is loaded or spawned, and those of `OnTimer`
after a wait. A rule lives in a scene or prefab file, so the editor writes it
and a change to it needs no rebuild.

## A touch rule in a scene

```zig
{{#include ../../snippets/behaviour.scene}}
```

The seed goes when an entity with a `Player` component touches it. Each rule of
`.rules` has these fields:

| Field | What it holds |
| --- | --- |
| `.on` | `.enter`, the default, runs the rule when the touch starts. `.exit` runs it when the touch ends. |
| `.other_has` | The name of a component, as scene files write it. The rule runs only when the other entity has it. Empty: any entity. |
| `.actions` | Up to four actions, run in order. |

`.destroy` removes its target, here the seed itself. [Actions](#actions) lists
every action and the targets it takes.

The physics raises the touch, so three things have to be there:

- The entity of the rule has a body and a collider: `Body2D` and `Collider2D`,
  or `Body3D` and `Collider3D`.
- The layers of the two colliders touch. [Project
  settings](project-settings.md#collision-layers) says where a game keeps that.
- The pair is one the physics raises events for. A trigger sees every body
  that is not static. [2D physics](physics-2d.md) and [3D
  physics](physics-3d.md) list the pairs.

A rule on a prefab reaches every instance. An instance overrides `.rules` as it
overrides any field, and then holds the whole list.

## Triggers

| Component | A rule runs its actions when | The other entity |
| --- | --- | --- |
| `OnTouch` | Another entity starts to touch this one, or stops. | The entity that touched it. |
| `OnAction` | Its input action is pressed. | With `.touching`, the entity that touches this one. Without it, none. |
| `OnAnimEvent` | An animation of this entity sends its event. | None. |
| `OnStart` | This entity is loaded or spawned. | None. |
| `OnTimer` | Its wait is over. | None. |

Each component holds up to four rules in `.rules`, each with its own trigger
fields and its own `.actions`, so one entity reacts to several input actions,
events or waits. Rules run in the order of the list, and two rules can have the
same trigger. Every rule runs its `.actions` the same way, and
[Actions](#actions) describes them. An action whose `.target` is `.other` in a
rule with no other entity does nothing and is reported once.

### The end of a touch

This pad opens a door while the player stands on it. Its first rule runs when
the player starts to touch it, and its second when the player leaves:

```zig
{{#include ../../snippets/behaviour_time.scene:pad}}
```

An `.exit` rule runs once for each touch that ends, in the tick the physics
reports the end. The entity that left is the `.other` of its actions.
`.other_has` is checked when the touch ends. A touch also ends when the other
entity is destroyed. `.other_has` is then checked as it was when the touch
began. The rule's actions on `.other` are skipped without a report, and its
other actions run.

### An input action

This door plays its timeline when the player stands at it and presses `use`.
A second rule locks it on `lock`, wherever the player is:

```zig
{{#include ../../snippets/behaviour_triggers.scene:door}}
```

Each rule of `.rules` has these fields:

| Field | What it holds |
| --- | --- |
| `.action` | The name of an input action: a tag of the enum of an `input.ActionMap` of the game, as `project.zon` writes it. |
| `.touching` | The rule runs only while another entity touches this one. |
| `.other_has` | With `.touching`: only an entity with this component counts. Empty: any entity. |
| `.actions` | Up to four actions, run in order. |

A rule runs once per press, in the tick in which the press starts. It does
not run again while the action is held. A press is what `justPressed` of the
action map gives after the runner's update of the map at the start of the
tick. A map that the game updates itself, one that is not a field of the game,
runs no rule in a tick in which the game does not update it.

With `.touching` the entity needs a body and a collider, as for `OnTouch`, and
the rule runs only while an entity that fits `.other_has` touches it. That
entity is the `.other` of the actions. When several touch it, it is the one
that began first.

The world finds the action by its name through `enginex.input.Actions`. The
game runner gives every world it makes a view of each `input.ActionMap` field
of the game, so a game from `enginex init` has nothing to do. [Input](input.md)
describes action maps, and [Project settings](project-settings.md) their
bindings.

### An animation event

The same door sets `Door.open` when its timeline sends `opened`. This walker
spawns a puff on the frame of its clip that has the event `step`, and turns
round on the frame that has `stop`:

```zig
{{#include ../../snippets/behaviour_triggers.scene:walker}}
```

Each rule of `.rules` has these fields:

| Field | What it holds |
| --- | --- |
| `.event` | The name of the event. |
| `.actions` | Up to four actions, run in order. |

A rule runs for three kinds of event, each sent by a component of the same
entity:

| Component | The event |
| --- | --- |
| `TimelinePlayer` | An event key of its timeline. [Tweens and timelines](animation/tweens-and-timelines.md) describes them. |
| `SpriteAnimator2D` | A frame event of the clip it plays. [Sprite animation](animation/sprite-animation.md) describes them. |
| `AnimGraph` | An event of a clip of its graph. [Animation graphs](animation/graph.md) describes them. |

A rule runs once for each event, in the tick in which the animation sends
it, after the animation step. A looping clip sends its event on every pass, so
the rule runs on every pass. The game calls `anim.install`.

### The start of an entity and a timer

This spawner makes a puff when its scene starts and one every half second. After
two seconds it destroys itself, which ends both waits:

```zig
{{#include ../../snippets/behaviour_time.scene:spawner}}
```

A rule of `OnStart` has only `.actions`. The rules run once for each entity, in
the first update of the world that has the entity, after the systems of
`.update`, where scripts run:

- An entity of a scene runs them in the first tick after the scene loads. A
  scene that loads again, as `ctx.scenes.change` and `ctx.reloadScene` load it,
  makes new entities, and they run them again.
- An entity made from a prefab runs them in the first update after it is made,
  whether code or a `.spawn` action made it. Each instance runs them once.
- `e.scene.reload` keeps what the entities of a scene hold, so they do not run
  the rules again. The component saves that its rules ran in `.ran`, and a
  scene file saved while the game runs holds it.
- The editor does not tick the game while it edits, so no rule runs there.
  Play builds the game from the scene, and the rules run in the first tick of
  Play.
- While the set `.game` is paused the rules wait, as scripts do.

Each rule of an `OnTimer` has these fields:

| Field | What it holds |
| --- | --- |
| `.seconds` | The wait before the first run, and between two runs. |
| `.times` | How many times the rule runs, 1 by default. 0 runs it until the entity or the component goes. |
| `.clock` | `.scaled`, the default, waits in game time. `.unscaled` waits in real time. |
| `.actions` | Up to four actions, run in order. |

Each rule waits with a timer of its own, as [Time, timers and
pause](time.md#timers) describes:

- The wait starts in the first update of the world that has the entity. At 60
  ticks a second a rule of 0.5 s on an entity of the start scene runs in tick
  30, and a repeating one again every 30 ticks.
- A rule runs in the tick its timer fires, in `.update`, in the set `.time`,
  after the timer step and before `.game`.
- A `.scaled` rule waits in game time. `time_scale` slows it, and it stops
  while the world is paused, whatever sets the pause names.
- An `.unscaled` rule goes on through a time scale and a pause, and runs its
  actions in the pause.
- A pause that names the set `.time` stops every timer, so no rule runs. The
  waits go on from where they were when the pause ends.
- The timers end with the entity or the component. `e.scene.reload` keeps
  them, and a rule runs on the tick it would have.

The timer of a rule is an `e.timer.Timer` on an entity of its own, made with
`.send = false`. It sends no `e.timer.Fired`, so a system of the game that
reads those events sees only the timers the game made.

## Actions

An action destroys an entity, changes a field, starts an animation, spawns a
prefab, plays a sound, changes the scene or sends a signal to game code. This
plate opens a door and plays its own `pressed` clip when the player steps on
it:

```zig
{{#include ../../snippets/behaviour_door.scene:plate}}
```

| Action | What it does |
| --- | --- |
| `.destroy` | Destroys the target at the end of the phase, as `GameObject.destroy` does. |
| `.set` | Writes `.to` into the field `.path` now. Tweens that run on the field end with `tween_cancelled`. |
| `.tween` | Starts a tween of the field `.path` to `.to` over `.seconds`, with `.ease`. |
| `.play_timeline` | Plays the timeline of the target's `TimelinePlayer` from its start. |
| `.play_clip` | Plays `.clip` on the target's `SpriteAnimator2D` from its start. An empty `.clip` is the first clip of the sheet. A clip that is playing already goes on. |
| `.spawn` | Makes an entity from the prefab file `.prefab` where the target is, moved by `.offset`, at the end of the phase. |
| `.play_sound` | Plays the sound file `.sound` once, at `.volume_db` and `.pitch`, on `.bus`. With `.positional` it is heard from where the target is, at `.min_distance`, `.max_distance` and `.rolloff`. |
| `.change_scene` | Changes to the scene file `.scene` once the world update of the tick is over. |
| `.send` | Sends a signal called `.name` to game code, with the entity of the rule and the other entity. |
| `.game` | Runs an action the game wrote, as [Your own actions](#your-own-actions) describes. |

Each action but `.change_scene`, `.send` and `.game` names its entity with
`.target`:

| `.target` | The entity |
| --- | --- |
| `.self` | The entity of the rule. The default. |
| `.other` | The other entity of the trigger, as [Triggers](#triggers) lists it. |
| `.entity` | The entity `.entity` holds. A scene file writes its id, as for any entity reference. |

`.path` and `.to` are those of a tween: `Component.field` and a value of the
field's kind, as [Tweens and timelines](animation/tweens-and-timelines.md)
describes. `.ease` takes the same names too. A path such as
`#Door.Transform2D.pos.y` reaches the entity called `Door` from any target, so a
rule on a prefab, which cannot hold an entity id, still reaches an entity of
the scene.

A tween action starts an ordinary tween, so the rule of tweens holds: a tween
that starts takes its field over, and the tween that ran on it ends with
`tween_cancelled`. When two rules tween one field, the field ends on the value
of the rule that ran last. A `.set` followed by a `.tween` of the same field in
one rule runs the tween from the value that was set.

`.set`, `.tween`, `.play_timeline` and `.play_clip` use `enginex.anim`, so the
game calls `anim.install` as well as `behaviour.install`. A timeline the rule
starts sits on the target with `.playing = false` until then.

### Spawn, sound and scene change

This coin spawns a puff above itself and plays a sound when the player takes
it, and the goal changes to the next scene:

```zig
{{#include ../../snippets/behaviour_goal.scene:goal}}
```

`.spawn` puts the root of the prefab at the world position the target has when
the rule runs, plus `.offset` along the world axes. A 2D prefab takes the x and
y of the offset. The root keeps the place its file gives it when the target has
no transform, or a transform of the other kind. The new entity has no parent.
It joins the scene of the rule's entity with `scene.InScene`, as
[Scenes](scenes.md#entities-that-code-spawns) describes: a saved scene leaves
it out, and unloading or changing that scene destroys it. A rule on an entity
that is in no scene spawns an entity that is in none.

`.play_sound` plays the file through `audio.Mixer.playOnce`, with no
`AudioSource`. The sound plays to its end even when the same rule destroys its
entity. With `.positional` the listener hears it from where the target is.
`.min_distance`, `.max_distance` and `.rolloff` work as those of a positional
`AudioSource` do, with the same defaults. Its level and pan are worked out when
it starts and stay as they are. Without `.positional` the
action does not use its target. When every voice of the mixer is busy the sound
does not play, and nothing is reported.

`.change_scene` does what `ctx.scenes.change` does: the scene loads, then every
other one unloads. The change does not run inside the rule. The game runner
makes it after the world update of the tick in which the rule ran, then calls
the game's `sceneLoaded`, so the next tick runs in the new scene. The actions
after `.change_scene` in the same rule still run, in the old scene. When
several rules change the scene in one tick, the rule that ran last wins and the
other scenes are never loaded. Rules run in a fixed order, the same on every
run. A scene file that does not load leaves the scenes as they are.

A game that owns its world calls `behaviour.changeScene` after its world
update. It returns true when the scenes changed:

```zig
{{#include ../../snippets/behaviour.zig:own_world}}
```

### A signal to game code

The score is state of the game, so no action of the engine adds to it. `.send`
tells the game that the rule ran, and the game does the rest. [Your own
actions](#your-own-actions) shows the other way, an action the game writes. This seed sends
`seed_eaten` when the player touches it, then goes:

```zig
{{#include ../../snippets/behaviour_seeds.scene:seed}}
```

The action writes an `e.behaviour.Signal` to the queue
`e.ecs.Events(behaviour.Signal)`, which `behaviour.install` adds:

| Field | What it holds |
| --- | --- |
| `name` | The `.name` of the action. |
| `entity` | The entity of the rule, here the seed. |
| `other` | The other entity of the trigger, here the player. null in a rule that has none. |

`.send` has no `.target`, since the signal holds both entities. The game reads
the queue as it reads any [event](ecs.md#events). A system takes an
`ecs.EventReader`, and `tick` keeps a cursor:

```zig
{{#include ../../snippets/behaviour.zig:score}}
```

`addPoints` adds the points the seed holds, and `tick` counts the seeds.

- Match a name with `std.mem.eql`. A game sends a few signals a tick, so the
  compare costs nothing that shows. A game with many names turns the name
  into an enum with `std.meta.stringToEnum` and switches on it.
- `name` stays valid for as long as the world, so a reader may keep it.
- A signal lives for the update it is sent in and the next one, as every
  event does. Each reader reads it once.
- The rule above destroys the seed, and a destroy happens at the end of the
  phase. A system that runs in the phase of the rule, after the rule, still
  finds the seed and reads its components. A touch rule runs in
  `.post_update`, in the set `.physics`, so `addPoints` is in `.post_update`,
  in the set `.react`.
- A reader that runs later gets the handle of an entity that is gone:
  `world.isAlive` is false and `world.get` gives null. `tick` runs before the
  world updates, so it reads a signal one tick after the rule ran, when the
  seed above is gone. A reader that needs a component of the entity is a
  system in the phase of the rule, or the rule leaves the entity alive and the
  reader destroys it.

Each trigger runs its rules, and so sends its signals, at one place in the
tick:

| Component | Phase and set |
| --- | --- |
| `OnTimer` | `.update`, `.time` |
| `OnAction` | `.update`, `.game` |
| `OnAnimEvent` | `.update`, `.react` |
| `OnStart` | After the systems of `.update`, where scripts run. |
| `OnTouch` | `.post_update`, `.physics` |

A system in `.post_update`, in the set `.react`, reads every signal in the tick
it is sent.

An action that cannot run does nothing, and the actions after it still run. The
game reports it once, in the world's reports and the editor console:

```text
OnTouch of 'plate': the tween action does nothing: the entity it names is gone
OnTouch of 'plate': the set action does nothing: anim: 'Door.speed': Door has no field 'speed' (fields: open, locked)
OnTouch of 'plate': the tween action does nothing: anim: 'Door.open': the entity has no Door
OnTouch of 'plate': the play_clip action does nothing: the entity has no SpriteAnimator2D
OnTouch of 'coin': the spawn action does nothing: no prefab file 'prefabs/puff.scene'
OnTouch of 'coin': the play_sound action does nothing: cannot load the sound file 'sfx/coin.wav'
OnTouch of 'goal': the change_scene action does nothing: scenes/next.scene: error: scene file not found
OnAction of 'lever': the destroy action does nothing: the rule has no other entity
OnTouch of 'seed': the send action does nothing: it has no name
```

A rule whose trigger can never happen is reported once too:

```text
OnTouch: the game has no component 'Plyer', so the rules whose .other_has names it never run
OnAction: the game has no input action 'ues', so the rules that name it never run
OnAction of 'lever': a rule names no input action, so it never runs
OnAction: the world has no input.Actions, so the rules never run
OnAnimEvent of 'walker': a rule names no event, so it never runs
```

## Your own actions

A game writes an action of its own when the engine's actions do not cover what
a rule has to do. The action is a struct with a `run` function. This one adds
points to the score the game keeps:

```zig
{{#include ../../snippets/behaviour.zig:own_action}}
```

- The fields of the struct are what a scene file saves. They take
  `scene_hints` as the fields of a component do, and a `///` comment on a
  field is its tooltip in the Inspector.
- `run` gets the action and an `e.behaviour.Run`. `r.w` is the world,
  `r.self` the entity of the rule and `r.other` the other entity of the
  trigger, the null entity in a rule that has none.
- `r.fail` reports once that the action did nothing, with the name of the
  action and the reason. `r.entityOf` turns a `behaviour.Target` field and an
  entity field into the entity, as the engine's actions do.
- `pub const actions` lists the action types of the game, next to
  `components`. The game runner registers them before it loads a scene. A game
  that owns its world calls `behaviour.registerAction(AddPoints)` before it
  loads one.

A rule holds the action in `.game`, by the name of its type. A type with
`pub const scene_name` has that name instead:

```zig
{{#include ../../snippets/behaviour_points.scene:coin}}
```

The actions of a rule run in order, so the coin gives its points before
`.destroy` removes it.

Two action types with one name stop the game when the second is registered.
A scene file with an action the build has not registered still loads. The
action keeps the text the file has and a save writes it back, so a file from
a newer build of the game loses nothing. The rule skips the action and
reports it once:

```text
OnTouch of 'coin': the game action does nothing: this build has no action 'AddPoints'
```

## Install

```zig
{{#include ../../snippets/behaviour.zig:install}}
```

`behaviour.install` takes the prefabs the scenes load with. A `.spawn` action
reads its file through them, and their registry has the component `.other_has`
names. `anim.install` is there for the actions that
change a field or start an animation. A game from `enginex init` calls both.
The rules are built-in components, so the game does not list them in
`components`. `controls` is the action map `OnAction` reads, and `tick` updates
it.

A game that owns its world gives the world its action maps, or `OnAction` never
runs. It keeps the views as long as the world:

```zig
{{#include ../../snippets/behaviour.zig:own_actions}}
```

## In code

A game builds the same rule with `world.spawn`:

```zig
{{#include ../../snippets/behaviour.zig:spawn}}
```

`e.scene.nameOf(Player)` is the name scene files use for the type, so a
renamed type does not leave a stale string behind.

The plate of the door, with the door as an entity handle and `Value.of` for the
values:

```zig
{{#include ../../snippets/behaviour.zig:plate}}
```

A lever that plays the door's timeline on every press of `use`, wherever the
player is:

```zig
{{#include ../../snippets/behaviour.zig:lever}}
```

A seed that sends `seed_eaten`:

```zig
{{#include ../../snippets/behaviour.zig:send}}
```

A coin with the game's own action. `.of` takes the fields as a value known at
compile time and registers the type:

```zig
{{#include ../../snippets/behaviour.zig:own_action_code}}
```

A spawner whose timer rule waits in real time:

```zig
{{#include ../../snippets/behaviour.zig:spawner}}
```

`OnTouch` is a script with the hooks `onTriggerEnter`, `onTriggerExit`,
`onCollisionEnter` and `onCollisionExit`, and `OnStart` one with `start`.
A game that needs more than the actions offer writes its own component with
those hooks, as [2D physics](physics-2d.md) shows. An entity can have both. In
the same way a system that reads the action map, `ecs.EventReader(anim.Event)`
or the `ecs.EventReader(timer.Fired)` of its own timers does what `OnAction`,
`OnAnimEvent` and `OnTimer` cannot.

## In the editor

Add component lists `OnTouch`, `OnAction`, `OnAnimEvent`, `OnStart` and
`OnTimer` under Behaviour.

- `rules` is a list, edited as `actions` is: add a row for each rule, then
  fill its fields. The first row starts with the defaults of a rule, and each
  later row as a copy of the row above it.
- `on` of a rule of an `OnTouch` is a list of `enter` and `exit`.
- `other_has` is picked from the components of the game, its own first. In a
  rule of an `OnAction` it shows while `touching` is on.
- `seconds`, `times` and `clock` of a rule of an `OnTimer` are two numbers and
  a list of `scaled` and `unscaled`.
- `action` of a rule of an `OnAction` lists the input actions of the game.
- `event` of a rule of an `OnAnimEvent` lists the events of the entity's
  animations: the event keys of the timeline of its `TimelinePlayer`, the frame
  events of every clip of the sheet of its `SpriteAnimator2D`, and the clip
  events of the graph of its `AnimGraph`.

`actions` is a list: add a row, pick the action, then fill its fields.

- `target` is a list of `self`, `other` and `entity`. With `entity` the row
  shows an `entity` field that lists the entities of the scene the action can
  change: for `set` and `tween` those with the component `path` names, for
  `play_timeline` those with a `TimelinePlayer`, for `play_clip` those with a
  `SpriteAnimator2D`.
- `path` lists the fields that can be animated. With `self` they are the
  fields of the components on the entity of the rule, with a picked entity the
  fields of that entity, and with `other` those of every component of the
  game. Picking a field of an entity also sets `to` to the value the field
  has, with the field's kind.
- `clip` lists the clips of the target's sheet when the target is `self` or a
  picked entity.
- `prefab` and `scene` have a file button that lists the scene and prefab
  files of the source folder, and `sound` one that lists the sound files of the
  asset folder. A name with no file is drawn in red.
- `min_distance`, `max_distance` and `rolloff` of a `play_sound` action show
  while `positional` is on.
- A `game` action has a list of the action types the game registered. Pick
  one and the row shows its fields, with the lists their `scene_hints` name.
  An action the build has not registered shows its name and the text the file
  has, and takes no edit. Pick another type or remove the row to replace it.
- `name` of a `send` action lists the names the `send` actions of the open
  tabs have already, so two rules send the same name without a typing slip.
  For a new name, type it in the filter box and pick "Use" below it.

The Inspector notes what stops the rule from running:

- The entity of an `OnTouch`, or of an `OnAction` with a `touching` rule, has
  no body or no collider.
- A component has no rules.
- A rule of an `OnTimer` has `seconds` below 0.
- A rule of an `OnAction` has no action, or one the game does not have.
- A rule of an `OnAnimEvent` has no event, or one the animations of the entity
  do not send.
- The entity of an `OnAnimEvent` has no `TimelinePlayer`, `SpriteAnimator2D` or
  `AnimGraph`, or the game does not call `anim.install`.
- An action has `target` on `other` in a rule that has no other entity.
- `other_has` names a component the game does not have. The field also
  draws the name in red.
- The rule has no actions.
- An action has `target` on `entity` and no entity picked, no path, a path
  that names no field, a value of the wrong kind, an entity without the
  component or a clip the sheet lacks.
- A `spawn` action has no prefab, a `play_sound` action no sound, a
  `change_scene` action no scene or a `send` action no name.
- An action needs `anim.install` and the game does not call it.
- A `game` action has no type picked, or one the build has not registered.
- The game does not call `behaviour.install`.

A running game reports a rule whose `other_has` names no component once, and
that rule never runs.

## What it does not do yet

- There is no rule for the release of an input action.
- The condition is one component of the other entity.
- Rules hold no game state such as a score. A rule sends a signal or runs an
  action of the game, and the game keeps the score.
