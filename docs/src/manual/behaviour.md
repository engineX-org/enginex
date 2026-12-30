# Rules

A rule is a component that makes something happen in the game with no code of
its own. It has a trigger and a list of actions, and runs the actions when the
trigger happens. `enginex.behaviour` has three components: `OnTouch` is a rule
that runs when another entity starts to touch its entity. `OnAction` holds
rules that run when an input action is pressed, and `OnAnimEvent` rules that
run when an animation of the entity sends an event. A rule lives in a scene or
prefab file, so the editor writes it and a change to it needs no rebuild.

## A touch rule in a scene

```zig
{{#include ../../snippets/behaviour.scene}}
```

The seed goes when an entity with a `Player` component touches it.

| Field | What it holds |
| --- | --- |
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

A rule on a prefab reaches every instance, and an instance overrides `.actions`
or `.other_has` as it overrides any field.

## Triggers

| Component | A rule runs its actions when | The other entity |
| --- | --- | --- |
| `OnTouch` | Another entity starts to touch this one. | The entity that touched it. |
| `OnAction` | Its input action is pressed. | With `.touching`, the entity that touches this one. Without it, none. |
| `OnAnimEvent` | An animation of this entity sends its event. | None. |

`OnTouch` is one rule. `OnAction` and `OnAnimEvent` hold up to four in `.rules`,
each with its own name and its own `.actions`, so one entity reacts to several
input actions and several events. Rules run in the order of the list, and two
rules can have the same name. Every rule runs its `.actions` the same way, and
[Actions](#actions) describes them. An action whose `.target` is `.other` in a
rule with no other entity does nothing and is reported once.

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
action map gives after the game's `update` of the map, so a tick in which the
game does not update the map runs no rule.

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

## Actions

An action destroys an entity, changes a field, starts an animation, spawns a
prefab, plays a sound or changes the scene. This plate opens a door and plays its own `pressed` clip when the player steps on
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

Each action but `.change_scene` names its entity with `.target`:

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
```

A rule whose trigger can never happen is reported once too:

```text
OnTouch: the game has no component 'Plyer', so the rules whose .other_has names it never run
OnAction: the game has no input action 'ues', so the rules that name it never run
OnAction of 'lever': a rule names no input action, so it never runs
OnAction: the world has no input.Actions, so the rules never run
OnAnimEvent of 'walker': a rule names no event, so it never runs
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

`OnTouch` is a script with the hooks `onTriggerEnter` and `onCollisionEnter`.
A game that needs more than the actions offer writes its own component with
those hooks, as [2D physics](physics-2d.md) shows. An entity can have both. In
the same way a system that reads the action map or `ecs.EventReader(anim.Event)`
does what `OnAction` and `OnAnimEvent` cannot.

## In the editor

Add component lists `OnTouch`, `OnAction` and `OnAnimEvent` under Behaviour.

- `rules` of an `OnAction` and of an `OnAnimEvent` is a list, edited as
  `actions` is: add a row for each rule, then fill its fields.
- `other_has` is picked from the components of the game, its own first. In a
  rule of an `OnAction` it shows while `touching` is on.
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

The Inspector notes what stops the rule from running:

- The entity of an `OnTouch`, or of an `OnAction` with a `touching` rule, has
  no body or no collider.
- An `OnAction` or an `OnAnimEvent` has no rules.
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
- A `spawn` action has no prefab, a `play_sound` action no sound or a
  `change_scene` action no scene.
- An action needs `anim.install` and the game does not call it.
- The game does not call `behaviour.install`.

A running game reports a rule whose `other_has` names no component once, and
that rule never runs.

## What it does not do yet

- There is no rule for the end of a touch, a timer, the start of a scene or the
  release of an input action.
- The condition is one component of the other entity.
- A rule cannot send an event to game code.
- Rules hold no game state such as a score.
