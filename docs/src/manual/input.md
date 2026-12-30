# Input and gamepads

`enginex.input` has an action map. A game declares its own action enum and
binds keys, mouse buttons, gamepad buttons and stick or trigger directions to
each action, in code or in [`project.zon`](project-settings.md):

```zig
{{#include ../../snippets/input.zig:bind}}
```

The runner owns the keyboard, mouse and pad state of the run as an
`input.State`, and a game gets it as `ctx.input`. Call `map.update(ctx.input)`
at the start of each physics tick. Then `pressed`, `justPressed`,
`justReleased`, `strength` and `axis(neg, pos)` read the state. Actions listen
to every connected pad. Courier's bindings are in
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

## Actions by name

Code that knows an action only by its name finds it through
`input.Actions`, a resource of the world. It holds a view of each action map:
the names of its actions and whether each was just pressed. The runner gives
every world it makes a view of each `input.ActionMap` field of the game. The
`OnAction` rules of [Rules](behaviour.md#an-input-action) read it, so a scene
file names an action as `project.zon` does. A game that owns its world inserts
the resource, as [Rules](behaviour.md#install) shows.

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
