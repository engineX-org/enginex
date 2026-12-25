# sprite2d

A 2D game with no drawing code that shows the built-in sprites and lights of
`enginex.sprite2d`. Each
scene is a scene file of `Sprite2D`, light and occluder entities, drawn by
the engine. Their rendered
check is in `check_main.zig`.

```sh
zig build sprite2d -- --scene=lit              # lit lit_flat regions regions_lit order shadow anim anim_lit turned_lit specular specular_moved
zig build sprite2d -- --scene=regions_lit --shot=/abs/file.png --lockstep
zig build test-sprite2d                        # window and GPU: measures every scene
```

Keys: 1 to 9 pick one of the first nine scenes, Esc quits.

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
