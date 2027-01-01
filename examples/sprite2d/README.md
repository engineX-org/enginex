# sprite2d

A 2D game with no drawing code that shows the built-in sprites and lights of
`enginex.sprite2d`. Each
scene is a scene file of `Sprite2D`, light and occluder entities, drawn by
the engine. Their rendered
check is in `check_main.zig`.

```sh
zig build sprite2d -- --scene=lit              # lit lit_flat regions regions_lit order shadow anim anim_lit turned_lit specular specular_moved
zig build sprite2d -- --scene=regions_lit --shot=/abs/file.png --lockstep
zig build test-sprite2d                        # window and GPU: measures every scene and each view policy
zig build test-sprite2d-editor                 # window and GPU: the editor's context preview and Game view
```

Keys: 1 to 9 pick one of the first nine scenes, Esc quits.

`sprite2d-check --editor` opens `scenes/placed.scene` in the editor. The scene
places `prefabs/walker.scene` among four animated sprites. The check in
`editor_check.zig` opens the prefab in a tab and compares the Scene view with
the context preview on and off. The preview must come up by itself and must
change the picture only inside the one frame each animated sprite shows. The
pictures are in `zig-out/sprite2d_editor`.

The art is in `assets/art`: an 8 x 8 sheet of four 4 x 4 regions with its normal
and specular maps, a dome with its
normal and specular maps and a flat floor. `walk.png` and `walk_n.png` are the
sheet of the animated scenes:
4 x 2 frames of 16 x 16 texels with no gap, each frame in its own band of red
(by column) and green (by
row), played by `assets/anim/walk.anim2d`. Every texel of the sheet is
different, so a flipped
region has one right
answer. See `assets/LICENSES.md`. The check reads the art files to know what
each pixel must show. See
`check.zig` for what is measured.

`turned_lit` shows sheet regions turned by 30 to 270 degrees, flipped and drawn
with a negative scale,
with the sheet's normal map and `sheet_s.png`, a specular map whose colour
differs in every texel. The
check gives each texel the colour `albedo * (ambient + I * (N.L + S * N.H ^
shininess))` from the art
files. `specular` and `specular_moved` draw three domes under a point light
before and after it moves: one
with a tinted map, one with none and one with a tight highlight. Every texel is
measured against the
formula, the highlight is where the formula puts it, and the dome without a map
shows none.

`sprite2d-check --check --view=<case>` draws a canvas of 320 by 180 units with
`keep` or `expand`, fractional or integer scale, in a window of another shape
or of a size that is not a multiple of the base. `view_check.zig` measures the
bars, the corners of the canvas, the size of each canvas unit in pixels and the
canvas point the mouse reads at a known pixel. `zig build test-sprite2d` runs
every case.

`sprite2d-check --editor --editor-view=<case>` opens the editor on the same
picture, for `keep` and `expand`. The check in `editor_view_check.zig` reads
the shot `--check --view=<case>` took of the game's window and sets the Game
view to a window of that size. The canvas and the magenta square must be at
the same place in the Game view as in the shot. While the game runs, a click on
the square must read back as its canvas point. `zig build test-sprite2d-editor`
runs both cases after the shots they read.

`sprite2d-check --editor --editor-unlit` opens `scenes/lit.scene` in the
editor, a sprite under a dark ambient light. The check in
`editor_unlit_check.zig` switches Unlit on for the Scene view. The Scene view
must then show the sprite at its texture colours, and the Game view must not
change. `zig build test-sprite2d-editor` runs it too.
