# tiles2d

A room of 40 x 22 cells drawn from one `TileMap2D` (`enginex.tilemap2d`). The
tile set `assets/tiles/tiles.tileset` marks walls and crates as solid, so the
hero stops at them. Water and sand are not solid. The ledge is a `one_way`
tile: the hero crosses it going up the screen and stops on it coming down. The
spikes are `trigger` tiles. The game reads the trigger event of the map, asks
`Map.flagged` which trigger tiles the hero touches, and sends the hero back to
the start when one is named "spikes".

```sh
zig build tiles2d                  # play: arrow keys or WASD walk, Esc quits
zig build tiles2d -- --editor      # the scene in the editor (Debug builds)
zig build test-tiles2d             # window and GPU: the rendered check
zig build test-tiles2d-editor      # window and GPU: the keyboard during Play in the editor
```

`zig build test` runs the tests in `main_test.zig` through `e.app.Harness`. They
set, read and convert cells, walk the hero into a wall and over water, through
the ledge and into the spikes, paint a wall at run time, and save and load the
scene. The rendered check in
`check_main.zig` compares each cell's pixels with the atlas, and it lists what
it measures at the top of the file. `scenes/check_order.scene` and
`scenes/check_lit.scene` are its cases for draw order and light.
`scenes/check_wide.scene` has turned cells of `tiles/wide.tileset`, whose tiles
are 18 x 8 texels, and `scenes/check_normals.scene` has flipped and turned cells
of `tiles/slope.tileset` around lamps, with the normal map `tiles/tiles_n.png`.

`editor_check.zig` is the editor check. It presses Play and sends keys as
window events. The game must see them, and the tools and the keyboard focus of
the editor must stay as they were until Stop.

`tools/make_tiles2d_art.py` writes the atlas: 4 x 2 tiles of 8 x 8 texels with a
1 texel margin and 2 texels between tiles, and its normal map `tiles_n.png`,
whose tiles all lean towards +x. The margin and the gaps are magenta.
Every texel
of a tile is different, so a pixel from the wrong place shows. See
`assets/LICENSES.md`.
