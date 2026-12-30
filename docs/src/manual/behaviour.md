# Rules

A rule is a component that makes something happen in the game with no code of
its own. `enginex.behaviour` has one, `OnTouch`: when another entity starts to
touch the entity of the rule, it runs a list of actions. A rule lives in a scene
or prefab file, so the editor writes it and a change to it needs no rebuild.

## A touch rule in a scene

```zig
{{#include ../../snippets/behaviour.scene}}
```

The seed goes when an entity with a `Player` component touches it.

| Field | What it holds |
| --- | --- |
| `.other_has` | The name of a component, as scene files write it. The rule runs only when the other entity has it. Empty: any entity. |
| `.actions` | Up to four actions, run in order. |

The one action is `.destroy`, which takes `.self`, the entity of the rule, or
`.other`, the entity that touched it. The entity goes at the end of the phase,
as with `GameObject.destroy`.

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

## Install

```zig
{{#include ../../snippets/behaviour.zig:install}}
```

`behaviour.install` takes the registry the scenes load with, to find the
component `.other_has` names. A game from `enginex init` calls it. `OnTouch` is
a built-in component, so the game does not list it in `components`.

## In code

A game builds the same rule with `world.spawn`:

```zig
{{#include ../../snippets/behaviour.zig:spawn}}
```

`e.scene.nameOf(Player)` is the name scene files use for the type, so a
renamed type does not leave a stale string behind.

`OnTouch` is a script with the hooks `onTriggerEnter` and `onCollisionEnter`.
A game that needs more than the actions offer writes its own component with
those hooks, as [2D physics](physics-2d.md) shows. An entity can have both.

## In the editor

Add component lists `OnTouch` under Behaviour. `other_has` is picked from the
components of the game, its own first. `actions` is a list: add a row, then
pick the entity it destroys.

The Inspector notes what stops the rule from running:

- The entity has no body or no collider.
- `other_has` names a component the game does not have. The field also
  draws the name in red.
- The rule has no actions.
- The game does not call `behaviour.install`.

A running game reports a rule whose `other_has` names no component once, and
that rule never runs.

## What it does not do yet

- A rule starts on a touch only. There is no rule for the end of a touch, a
  timer, the start of a scene, an input action or an animation event.
- The condition is one component of the other entity.
- The only action is `destroy`. A rule cannot send an event to game code,
  change a field, spawn a prefab, play a sound or change the scene.
- Rules hold no game state such as a score.
