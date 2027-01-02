# Tile maps

`enginex.tilemap2d` draws a grid of tiles from one atlas and gives its solid
tiles colliders. A level of thousands of cells is one entity with a
`TileMap2D`, and its scene file holds the cells as one string. The component is
built in. `sprite2d.install`, which `e.installDefaults` calls in a 2D build,
draws the maps, and `physics2d.install` builds their colliders.
`examples/tiles2d/`
is a room made of one map.

## Tile sets

A tile set is a `.tileset` file in the asset folder. It names the atlas image,
the size of a tile in texels, the texels around and between the tiles, and what
each tile means to the game:

```zig
{{#include ../../../../examples/tiles2d/assets/tiles/tiles.tileset}}
```

Tiles are numbered from the top left of the atlas, along the rows. An entry of
`.tiles` gives the tile `index` these fields, and a tile with no entry has their
defaults:

| Field       | Default | Meaning                                                                                                        |
| ----------- | ------- | -------------------------------------------------------------------------------------------------------------- |
| `value`     | `0`     | A number for the game, such as a damage.                                                                       |
| `name`      | `""`    | A short name for the game, such as `"spikes"`.                                                                 |
| `collision` | `.none` | `.full` blocks the whole tile. `.{ .rect = .{ x, y, w, h } }` blocks a rectangle in tile units, inside `.{ 0, 0, 1, 1 }`. |
| `walkable`  | `true`  | `Map.walkable` reports the cell as walkable.                                                                   |
| `one_way`   | `false` | The tile is a platform that characters pass from below. See [Platforms and triggers](#platforms-and-triggers). |
| `trigger`   | `false` | The tile blocks nothing and sends trigger events. A tile with both `one_way` and `trigger` is an error.        |

`.normal_atlas` names a normal map laid out like the atlas, for lit maps. A
tile set that does not load logs its file, line and column once, and the maps
that use it draw nothing and have no colliders. `TileSets.of(world).get(path)`
gives the loaded `TileSet`: `count` tiles, `rect(index)` for the texels of a
tile
in the atlas and `tile(index)` for its entry.

## The map

The top left corner of cell (0, 0) sits at the entity's position. At scale 1 a
cell is the tile size of the set in world units. The grid turns and scales with
the entity's `Transform2D`. The
[components reference](../../reference/components.md#tilemap2d) lists every
field of `TileMap2D`.

A scene file holds the cells in `cells`, row by row from the top left. Each
token, split by spaces, is a tile index or `.` for an empty cell, with `*n` for
`n` cells in a row of that tile. Cells past the end of the text are empty. The
40 by 22 level of `examples/tiles2d` is about 350 characters on one line:

```zig
.TileMap2D = .{ .tile_set = "tiles/tiles.tileset", .columns = 40, .rows = 22, .cells = "1*41 0*13 1 0*24 1*2 ..." },
```

A cell can hold its tile flipped or turned. After the index, `h` flips the tile
left to right, and `r`, `r2` or `r3` turns it by one, two or three quarter turns
clockwise. The flip comes first, so `7hr` is tile 7 mirrored and then turned
once. A run joins cells of one tile in one orientation: `7r*3`. A tile that is
not square is stretched to the cell by a quarter turn. `tilemap2d.Orient` holds
the flip and the turns in code.

`tilemap2d.Map.of(world, entity)` gives the map with its cells, tile set and
world transform, or null while the entity has no `TileMap2D` or its tile set does
not load. A `Map` stays valid until the next spawn, destroy, add or remove.
Code changes the cells through it. Each change is one call:

| Method                                   | What it does                                                                             |
| ---------------------------------------- | ---------------------------------------------------------------------------------------- |
| `get(x, y)`                              | The tile of a cell, or `tilemap2d.empty` for an empty cell and a cell outside the map.   |
| `set(x, y, tile)`                        | Puts a tile, or `empty`, in a cell, not flipped and not turned. A cell outside the map is left alone. |
| `put(.{ .x, .y, .tile, .orient })`       | Puts a tile in a cell, flipped and turned as the `Orient` says.                          |
| `orient(x, y)`                           | How the tile of a cell is flipped and turned. Plain for an empty cell.                   |
| `fillRect(.{ .x, .y, .w, .h, .tile })`   | Fills the part of a rectangle inside the map, not flipped and not turned.                |
| `joined(.{ .gpa, .x, .y, .out })`        | Lists a cell and the cells joined to it by an edge that hold the same tile in the same orientation. |
| `floodFill(x, y, tile)`                  | Fills the cells `joined` gives, not flipped and not turned. Returns how many changed.    |
| `resize(columns, rows)`                  | Changes the size. Cells inside both sizes keep their tile; new cells are empty.          |

```zig
{{#include ../../../snippets/tile_maps.zig:spawn}}
```

A change shows in the next frame. A saved scene writes `cells` from the grid,
so a level a game builds in code can be saved as a scene file.

The world keeps the cells of each entity, not the component. A copy of a
`TileMap2D` on another entity, by `world.spawn`, a paste, a duplicate or a prefab
instance, starts with the cells of the map it was copied from as they are then,
and changes on its own from there.

## Painting in the editor

The [editor](../editor.md#painting-a-tile-map) paints the cells of a selected
map in its Scene view, with a brush, a line, a rectangle, a fill, an eraser and
a tile picker. The tools put down one tile or a block of tiles picked in the
Tile Palette, flipped and turned with two keys. Its Tile Palette panel shows the tile set cut into tiles, with
the `value`, `name`, `collision` and `walkable` of the hovered one. Each stroke
is one undo step, and Save writes the cells into the scene file.

The editor also writes tile set files. New tile set..., under the `tile_set`
field of a `TileMap2D` in the Inspector, makes a `.tileset` from an image, a
tile size, a margin and a spacing. With Collision on in the Tile Palette, a click on a tile changes its
`collision`, and the fields above the tiles edit the atlas, the tile size, the
margin and the spacing of the tile set and every value of the picked tile. [Making and changing a tile set](../editor.md#making-and-changing-a-tile-set)
describes each. `TileSetFile.write` gives the text of a new file: `.atlas` and
`.tile_size`, the other fields that differ from their defaults, and a line for
each tile that differs from a tile with no entry. `TileSetFile.withTile`
changes the entry of one tile in the text of a file and leaves every other
byte, comments too. `TileSetFile.withField` does the same for a top level field.
`TileSetFile.grid` counts the tiles in a row and in a
column of an atlas.

## World points and tiles

`cellAt(point)` is the cell under a world point, which may be outside the map,
or null for a map with a scale of 0.
`worldOf(cell)` is the middle of a cell. `tile(cell)` is the entry of its tile,
null for an empty cell, and `walkable(cell)` reads its `walkable`.

```zig
{{#include ../../../snippets/tile_maps.zig:read}}
```

The [2D navigation](../navigation-2d.md) bake reads the tile maps of the world
after `nav2d.bakeFrom`. Tiles that are `.full` or not walkable merge into
rectangles that agents walk around, and a collision `rect` of a walkable tile is
an obstacle of its own. Empty cells are not obstacles. A change of the cells
bakes the mesh again, as a moved collider does.

## Drawing

A map draws in the same order as the sprites of its layer: higher `z` in front,
and at equal `z` in scene order. A flipped or turned cell shows its tile
mirrored or turned, with its normal map, as a flipped or turned sprite does. `lit`, `light_layers`, `modulate`, `filter`,
`normal_layer` and `specular_layer` work as on a `Sprite2D`. A map records only
the cells inside the views of the frame, with a cell of margin: every output,
and the editor's Scene view. Its quads are one draw command, since they share a
texture and a `z`.

## Colliders

`physics2d.install` gives each map one static body. Neighbouring `.full` tiles
merge into rectangles, row runs grown down as far as they go, and each tile with
a collision `rect` gets its own box. The `rect` is flipped and turned with the
tile of its cell, and so is the area of a platform or a trigger: `Orient.apply`
gives the rectangle in the cell. The shapes are on the collision layer
`collision_layer`, `"world"` by default, a tag of the layer enum of the game. A
name the enum lacks logs a warning and makes no colliders. The Inspector lists
the layers of the game's `Collider2D` for the field and notes a name that is
not among them. Contacts, raycasts and overlaps name the map's entity.

A tick that finds the cells, the world transform, the layer or the tile set of a
map changed builds that map's body again, whole. A map that does not change
costs nothing.

### Platforms and triggers

A `one_way` or `trigger` tile blocks no body the way a solid tile does. Its
collider covers the `collision` of the tile, or the whole tile when that is
`.none`, and `Tile.area` gives that rectangle. Whole tiles of one kind merge
along their row. A 2D navigation bake leaves both kinds out unless the tile is
not `walkable`.

A `one_way` tile is a platform, as a `Collider2D` with `one_way` is. A
character or a kinematic mover passes it from below and from the sides, and
lands on its top edge when it comes down from above. A dynamic body meets a
solid. The physics ignores the turn of the map for the top edge, as it does for
a collider.

A `trigger` tile is a sensor, as a `Collider2D` with `is_trigger` is. The
physics sends the same `trigger_enter` and `trigger_exit` events, to the event
queue and to the `onTriggerEnter` and `onTriggerExit` hooks of a script on the
map's entity or on the other entity. In an event, `a` is the map's entity and
`b` is the entity that went in or out. A pair gets one enter when the entity
first overlaps a trigger tile of the map and one exit when it overlaps none, so
walking across a row of spikes is one enter and one exit. At the enter the
entity only touches the tile, so its position can still be in the cell beside
it. `Map.flagged` gives the trigger cells, or the `one_way` cells, that a box
in the world overlaps or touches, with the turn and the scale of the map. Give
it the box of the entity to read which tile it touched:

```zig
{{#include ../../../snippets/tile_maps.zig:trigger}}
```

A change of the cells builds the body of the map again. An entity that stands
in a trigger tile before and after the change gets no second enter, and one
whose trigger tile the change took away gets its exit.

## Changing a tile set

`TileSets.of(world).forget(path)` drops a tile set, or every tile set below a
folder or with its atlas there. The maps that use it then draw the new tiles and
build their colliders again. `TileSets.reloadChanged()` drops the tile sets
whose files changed on disk. The editor calls it when it writes, moves or
deletes a file, and when the Assets panel looks at the folders again, every 2
seconds.
