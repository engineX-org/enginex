# hud

A HUD made of UI elements (`enginex.ui`) in `scenes/level.scene`: a coin
counter in the top left corner, a title at the top, a hint at the bottom and a
framed banner in the middle while the game is paused. The crate turns and the
coins count up in `.game` systems. The system that writes the count into its
label and shows the banner is in `.ui`, so a pause stops the coins and the
HUD goes on.

```sh
zig build hud                  # play: P pauses and goes on, Esc quits
zig build hud -- --editor      # the scene in the editor (Debug builds)
zig build test-hud             # window and GPU: the rendered check
```

`zig build test` runs the tests in `main_test.zig` through `e.app.Harness`. They
pause and go on, read the label and the banner, and save the scene. The
rendered check in `check_main.zig` draws `scenes/check.scene` at three window
sizes, each with fractional and integer scale, and lists what it measures at
the top of the file.

`tools/make_hud_art.py` writes the coin icon, the nine-slice frame and the
four-texel image of the check. See `assets/LICENSES.md`.
