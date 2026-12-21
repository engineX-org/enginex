# sprite2d

A 2D game with no drawing code that shows the built-in sprites and lights of
`enginex.sprite2d`. Each
scene is a scene file of `Sprite2D`, light and occluder entities, drawn by
`sprite2d.draw`. It is also
their rendered check.

```sh
zig build sprite2d -- --scene=lit              # lit lit_flat regions regions_lit order shadow anim anim_lit
zig build sprite2d -- --scene=regions_lit --shot=/abs/file.png --lockstep
zig build test-sprite2d                        # window and GPU: measures every scene
```

Keys: 1 to 8 pick a scene, Esc quits.

The art is in `assets/art`: an 8 x 8 sheet of four 4 x 4 regions with its normal
map, a dome with its
normal map and a flat floor. `walk.png` and `walk_n.png` are the sheet of the animated scenes:
4 x 2 frames of 16 x 16 texels with no gap, each frame in its own band of red (by column) and green (by
row), played by `assets/anim/walk.anim2d`. Every texel of the sheet is different, so a flipped
region has one right
answer. See `assets/LICENSES.md`. The check reads the art files to know what
each pixel must show. See
`check.zig` for what is measured.
