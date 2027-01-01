# Input and gamepads

`enginex.input` has an action map. A game declares its own action enum and
binds keys, mouse buttons, gamepad buttons and stick or trigger directions to
each action, in code or in [`project.zon`](project-settings.md):

```zig
{{#include ../../snippets/input.zig:bind}}
```

The runner owns the keyboard, mouse and pad state of the run as an
`input.State`, and a game gets it as `ctx.input`. Once per tick, before the
game's `tick` and the systems, the runner calls `map.update(ctx.input)` on
each `input.ActionMap` field of the game. Then `pressed`, `justPressed`,
`justReleased`, `strength` and `axis(neg, pos)` read the state. A map the
runner does not see, in a struct the game points to or in a tool with its own
loop, is updated by its owner once per tick. Actions listen to every connected
pad. Courier's bindings are in
`examples/courier/controls.zig` in the engine repository.

`ctx.input` also answers direct questions: `keyDown`, `keyJustPressed`,
`mouseDelta`, `mouseScroll`, `mousePos`, `mouseDown`, and `look(dt)`, which
turns the mouse and the right stick into radians for a 3D camera rig. A test
that drives a game presses keys, buttons and actions by name with
`Harness.press`, `release` and `tap`, as [Testing your
game](../build/testing-your-game.md) shows. A test of the action map alone
makes its own `input.State` and feeds it events with `onEvent`:

```zig
{{#include ../../snippets/input.zig:event}}
```

## Systems and scripts

Each `input.ActionMap` field of the game is a resource of every world the
runner makes. A system takes `ecs.Res(input.ActionMap(Act))`, and a script
reads it with `go.world().resource(input.ActionMap(Act))`. The runner updates
the map before the world updates, so the systems and scripts of a tick read
the input of that tick:

```zig
{{#include ../../snippets/input.zig:systems}}
```

A system names a map by its type, so a game whose two fields have one map type
does not compile. The error names both fields. Give each map its own action
enum, as two players with the same actions would do with `P1` and `P2`. A game
that owns its world borrows each map its systems read with
`world.borrowResource(input.ActionMap(Act), &g.controls)`.

## Actions by name

Code that knows an action only by its name finds it through
`input.Actions`, a resource of the world. It holds a view of each action map:
the names of its actions and whether each was just pressed, is held, and how
strongly. `justPressed(name)`, `pressed(name)`, `strength(name)` and
`axis(.{ .neg = name, .pos = name })` read the first action of that name, and
give false or 0 when no map has one. The runner gives every world it makes a
view of each `input.ActionMap` field of the game. The `OnAction` rules of
[Rules](behaviour.md#an-input-action) read it, so a scene file names an
action as `project.zon` does. A game that owns its world inserts the
resource, as [Rules](behaviour.md#install) shows.

## Gamepads

`ctx.input.pads` is an `enginex.gamepad.Pads` and gives direct access to up
to four pads with an Xbox layout. The engine polls them once per tick and logs
connects and disconnects at the `info` level.

| Platform | Backend                  | Pads                                                                                                           |
| -------- | ------------------------ | -------------------------------------------------------------------------------------------------------------- |
| macOS    | GameController framework | Xbox, PlayStation and Switch Pro controllers over USB or Bluetooth                                             |
| Windows  | XInput                   | Xbox pads                                                                                                      |
| Linux    | evdev                    | Xbox pads and pads with the same layout, read from `/dev/input`. The user needs read access to the event nodes. |

On another platform the build compiles `src/gamepad/gamepad_none.c`, which
reports no pads. Pad support there needs one C function, `gp_native_poll` in
`src/gamepad/gamepad_native.h`, and a line in `enginex-build/game.zig` that
compiles it. `zig build gamepad-probe` prints what the action map sees from
each connected pad.
