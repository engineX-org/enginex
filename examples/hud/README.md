# hud

A HUD made of UI elements (`enginex.ui`) in `scenes/level.scene`: a coin
counter in the top left corner, a title at the top, a hint at the bottom and a
framed pause menu in the middle while the game is paused, with a Resume and a
Quit button in a column. The crate turns and the coins count up in `.game`
systems. The system that writes the count into its label and shows the menu
is in `.ui`, so a pause stops the coins and the HUD goes on.

```sh
zig build hud                  # play: P pauses, Esc quits; arrows or the mouse pick a menu button, Enter or a click presses it
zig build hud -- --editor      # the scene in the editor (Debug builds)
zig build test-hud             # window and GPU: the rendered check
```

`zig build test` runs the tests in `main_test.zig` through `e.app.Harness`. They
pause and go on, work the pause menu with the keys and the mouse, read the
label, and save the scene. The rendered check in `check_main.zig` draws
`scenes/check.scene` at three window sizes, each with fractional and integer
scale, and `scenes/check_menu.scene`, a menu of buttons, a row, a grid and a
wrapped label, at the same sizes. It lists what it measures at the top of the
file.

`tools/make_hud_art.py` writes the coin icon, the nine-slice frame and the
four-texel image of the check. See `assets/LICENSES.md`.
