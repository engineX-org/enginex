# The editor

`enginex.editor` is a scene editor that wraps a game. It edits the scene file
the game loads, with the game's own component types, and runs the game's own
tick on Play. Every game takes `--editor`:

```sh
zig build run -- --editor                        # a game made by enginex init
zig build courier -- --editor                    # Courier, in the engine repository
zig build -Doptimize=ReleaseFast -Deditor=true   # a Release build with the editor
zig build -Deditor=false                         # no editor and no Dear ImGui in the binary
```

`-Deditor` defaults to true for Debug builds and false otherwise. Without it,
`enginex.editor` is an empty struct and the editor adds nothing to the binary.
A tab of a 3D scene opens the [3D Scene view](editor-3d.md).
A scene opens with everything it holds in view, and a new scene tab starts
with its origin in view. The zoom and the mouse position are drawn over the view
on a dark backing.
[Editor hooks](editor-hooks.md) covers what a game can give the editor.

## Panels

The panels are docked: Hierarchy on the left, Scene and Game in the middle,
Inspector on the right, and Assets, Console, Profiler and Render Graph below
the views, with Assets the open tab of that bottom dock. A 3D build has
Animation Graph below the Inspector. Animation Graph Editor, Skeleton 2D,
Sprite Sheet, Tile Palette, Bone Map and Project Settings are tabs of the
bottom dock too. The first run builds this layout. After that, `imgui.ini` in
the game's user data folder keeps the layout the user made. View > Reset
layout goes back to the first one. It docks every panel in its first place,
including a panel dragged out into its own window, and opens the closed
panels except Project Settings. A panel has a
close button on its tab. The Window menu lists every panel with a check mark
for the open ones and brings a closed one back. A panel that has nothing to
show in the open scene, such as Skeleton 2D without a skeleton, is listed but
greyed out. Sprite Sheet needs a game that calls `anim.install`. Project
Settings starts closed, and Window > Project Settings opens it. The folder is
named after the game's `Options.name`:

| Platform | Folder |
| --- | --- |
| macOS | `~/Library/Application Support/<name>` |
| Windows | `%APPDATA%\<name>` |
| Linux | `$XDG_CONFIG_HOME/<name>`, else `~/.config/<name>` |

The file is per user and per game, so it is not in the project folder and does
not show up in version control. A scripted session, the editor check
(`ENGINEX_EDITOR_CHECK`) and a run that `--shots` with `--shot-frames` ends
neither read nor write it. They start from the first-run layout, so their
pictures do not depend on a user's layout.

The same folder keeps `recent_scenes.txt`, the scenes behind File > Open
recent.

The project keeps the rest of a session. See
[Session restore](#session-restore).

| Panel | What it does |
| --- | --- |
| Scene | The world through the game's render graph, with the editor camera, a grid, outlines of colliders and triggers, picking and moving. See below. |
| Game | What the game's camera shows, with its HUD, in a window of the size its selector names. See [The Game view](#the-game-view). |
| Hierarchy | The entities that have a scene id, as a tree by `ChildOf`, and during Play the entities the game spawned in code. See below. |
| Inspector | Every registered component of the selection. See below. |
| Assets | The scenes, data files, images, sounds, fonts and models of the project, with file commands. Stamp paints the selected scene onto the grid, see [Stamping a prefab](#stamping-a-prefab). See [The Assets panel](#the-assets-panel). |
| Style | The data file picked in Assets: its fields, Save and Revert. |
| Console | The editor's messages, scene load warnings and errors, and the graphics log. |
| Profiler | The [profiler](profiling.md)'s frame times, GPU time and busiest zones. |
| Render Graph | The passes of the render graph and the quality settings. See [Panels for animation and rendering](#panels-for-animation-and-rendering). |
| Tile Palette | The tile set of the selected `TileMap2D` and the tile tools. See [Painting a tile map](#painting-a-tile-map). |

## The 2D Scene view

| Action | Input |
| --- | --- |
| Pan | Middle or right drag, or Space and left drag |
| Zoom | The wheel, at the cursor |
| Frame the selection | F, or View > Frame selection |
| Frame everything | Home, or View > Frame all. An empty scene frames its origin. |
| Select | Left click. Click the same spot again to cycle through what lies there. |
| Add to the selection, or take out of it | Shift and left click |
| Box select | Left drag from empty space. With Shift held, a left drag from anywhere adds what the box holds. |
| Select all | Ctrl+A (Cmd+A), or Edit > Select all |
| Move | Left drag a selected entity. Every selected entity moves with it. |
| Move along one axis | With the Move tool, left drag the red arrow for x or the green arrow for y |
| Rotate | With the Rotate tool, left drag the ring |
| Scale | With the Scale tool, left drag a bar for one axis or the centre square for both |
| Move, turn or scale from the keyboard | G, R or S with the pointer over the Scene view. See [Keyboard transforms](#keyboard-transforms). |
| Move a copy | Hold Alt (Option) and left drag an entity. The selection is duplicated when the drag starts, and the copies move. The whole drag is one undo step. |
| Snap | Hold Ctrl (Cmd), or tick Snap in the toolbar. A move snaps to the grid step of the toolbar, a turn to 15 degrees and a scale to 0.1. Ctrl (Cmd) never changes the selection in the Scene view. |
| Resize a collider | With Outlines on, left drag a square handle on the outline of the selected entity's `Collider2D` |

A click on what an entity draws selects it. The editor picks by the rectangle
of its `Sprite2D`, `Mesh2D`, `Skeleton2D` or `TileMap2D`, with the entity's
turn, scale and flips. A sprite with a `SpriteAnimator2D` has the rectangle of
the frame it shows, and a sprite with a `Parallax2D` has it where the game's
view draws the sprite. Where two of them overlap, the click picks the one
drawn on top: the higher `z`, then the later one in the scene.

A `TileMap2D` is picked on its painted cells only. A click on an empty cell
passes through the map, and a box select can start there. The box takes the
map when it touches a painted cell. A map with no painted cell is selected in
the Hierarchy.

The editor also picks by the box, circle or capsule of a `Collider2D`, at the
entity's position and turn. Collider sizes do not follow the scale. A game
adds outlines of its own through `editorShapes`. An entity with no outline
shows as a cross at its `Transform2D`, and a click on the cross selects it.

A locked entity is not picked, box selected or moved in the Scene view. See
[The Hierarchy](#the-hierarchy).

### The handles

| Tool | Handles |
| --- | --- |
| Move | A red arrow along x and a green arrow along y. A drag on an arrow moves along that axis only. |
| Rotate | A ring. A drag around it turns the entity by the angle the pointer sweeps. |
| Scale | A red bar along the entity's x axis, a green bar along its y axis and a square at the centre. A bar scales one axis and the square scales both. |

The toolbar has a button for each tool and shows the tool. The handles sit on
the `Transform2D` of the entity selected last. A left drag on an entity moves
it with any tool. The handles are hidden while the game runs, while the stamp
tool or a tool of the Skeleton 2D panel is on, and for an entity whose
`Transform2D` another component sets.

A drag on a handle changes every selected entity and is one undo step. The
Move tool moves them all by the same amount. The Rotate tool turns them all by
the same angle around the entity selected last. The Scale tool scales each by
the same factor about its own `Transform2D`. Hold Alt (Option) when the drag
starts to duplicate the selection and change the copies.

Each selected entity has a yellow outline, and the entity under the mouse has
a white one. With Outlines on, colliders are green, triggers orange and
crosses purple.

The view draws the outlines of as many entities as fit in 120,000 vertices
in one frame. When the entities in view need more, it leaves the rest out,
writes "Some outlines are left out" in its corner and adds one line to the
Console. Zoom in to see them.

### Collider handles

With Outlines on, the `Collider2D` of the entity selected last has four
square handles. A drag on one changes the size and leaves the centre where it
is. Each drag is one undo step.

| Shape | Handles |
| --- | --- |
| Box | The middle of each side. A drag sets the half extent along that axis. |
| Circle | Four points on the circle. A drag sets the radius. |
| Capsule | The tip of each cap and the middle of each side. A tip moves its end along the capsule's axis, and a side sets the radius. |

With snap on, the changed length is a multiple of half the grid step. The
handles are hidden when the transform handles are, and for a collider that
another component sets. Where a collider handle and a transform handle
overlap, the collider handle takes the drag.

### Keyboard transforms

G moves the selection, R turns it and S scales it, without a handle. Press the
key with the pointer over the Scene view. The selection then follows the
pointer until you end the transform.

| Input | What it does |
| --- | --- |
| G, R or S | Begins a move, a turn or a scale. Another of the three keys switches to it and starts again from the pointer. |
| The pointer | A move follows it. A turn takes the angle the pointer sweeps around the middle of the selection. A scale takes the pointer's distance from that middle, as a multiple of the distance at the start, and mirrors the selection once the pointer is on the other side of the middle. |
| A number | Sets the amount: world units for a move, degrees for a turn, a factor for a scale. The pointer then changes nothing. Minus flips the sign, and Backspace deletes the last character. |
| Tab | Moves the typing of a move or a scale to the next axis it is free on, so each axis has its own number. An axis with no number does not move, or keeps its scale. |
| X or Y | Keeps a move or a scale to that world axis. A second press uses that axis of the entity selected last, and a third press frees the transform. |
| Shift and X or Y | Leaves that axis out, so a 2D move or scale keeps to the other one. |
| Ctrl (Cmd), or Snap in the toolbar | A move goes in grid steps, a turn in steps of 15 degrees and a scale in steps of 0.1. A typed number is not snapped. |
| Enter or a left click | Ends the transform as one undo step. |
| Esc or a right click | Ends the transform and puts every entity back where it was. No undo step is left. |

- The middle of the selection is the mean position of the selected entities
  that have no selected parent. A turn and a scale move the entities around
  it. A child keeps its place under a parent that moves.
- A typed distance with no axis key goes along x. A positive angle turns
  clockwise on the screen.
- A scale along a world axis changes the `scale` of a turned entity on the
  axes of the entity that lie along it.
- The text at the top left of the view names the transform, the axes it is
  kept to, the typed number after `=` and the amount. After Tab it lists the
  number of each axis, with the one being typed in brackets. A line through
  the middle of the selection shows the one axis it is kept to.
- The handles differ in two ways: the Rotate tool turns around the entity
  selected last, and the Scale tool scales each entity about its own
  `Transform2D`.
- The keys do nothing while the game runs, while a text field has the
  keyboard, with nothing selected, with the pointer outside the Scene view,
  and while the stamp tool, a tile tool or a tool of the Skeleton 2D panel is
  on. While a transform runs, no other shortcut does.

## Selecting several entities

The selection is a set of entities. The one selected last is the primary. It
has a dot at each corner of its outline in the 2D Scene view and the thicker
box in the 3D one. The gizmo sits on it and the Inspector shows its values. F
frames the whole selection.

- A box select takes every entity whose outline the box overlaps and every
  cross inside it. In the 3D Scene view it takes the entities whose centre is
  inside the box.
- A click on one entity of the selection keeps the selection, so a drag can
  follow. Letting go without a drag selects that entity alone.
- A move, in either Scene view, changes every selected entity by the same
  amount and is one undo step. An entity whose parent is selected too is left
  to follow its parent. The 2D Rotate tool and the 3D gizmo turn the others
  around the primary and scale each one in place.
- Duplicate and Delete act on the whole selection, each as one undo step. A
  reference from one copied entity to another points at its copy. A duplicate
  sits one grid step right of and below its source in a 2D scene, and 0.5
  units along x and z in a 3D one. A copy whose parent is copied too keeps its
  place under the parent's copy.
- Undo and redo bring back the selection a step had.

## Copy, cut and paste

Edit > Copy (Ctrl+C, Cmd+C) copies the selection with its children and prefab
trees. Edit > Cut (Ctrl+X, Cmd+X) copies it and deletes it. Edit > Paste
(Ctrl+V, Cmd+V) adds the copy to the active tab, so a copy made in one tab
pastes into any other. The row menu of the Hierarchy has the same three
entries.

- A paste goes under the parent of the primary, or to the top level when
  nothing is selected or the primary has no parent. Each pasted entity keeps
  its local transform and sits one step away, like a duplicate. Pasting the
  same copy again puts it one step further each time. The pasted entities
  become the selection.
- A reference from one copied entity to another points at the pasted copy. A
  reference to an entity outside the copy is empty in the paste, and the
  Console says how many were dropped.
- Cut and Paste are one undo step each.
- The copy is scene text, as [the scene format](../reference/scene-format.md)
  describes, and it is on the system clipboard, so it pastes into a text
  editor. Paste reads the system clipboard. Text that is not a scene is
  refused with a line in the Console. A copy of 1 MiB or more stays out of the
  system clipboard and pastes in the editor only.
- A node of a prefab instance is copied with its instance, not on its own.
- In a prefab tab, a paste adds nodes to the file, under the root when the
  primary is the root. A node of the file copies as an entity of its own. The
  root and a node that comes from a nested prefab cannot be copied.

Moving a parent in the Scene view or the Inspector moves its children, since
the views draw world transforms and the editor brings them up to date every
frame.

A selected 2D camera shows its rig, in the Scene view only: its view
rectangle, its `CameraDeadZone2D` zone, the limits and regions of its
`CameraConfiner2D`, and a line to its `CameraFollow2D` target.
[2D cameras](2d/cameras.md#in-the-editor) lists the colours. Frame selection
fits the rig, without the line to the target.

`--select=<name>` opens the editor with the first entity of that name selected
and framed, as in `zig build run -- --editor --select=camera`. With `--shots`
and `--shot-frames` the run takes a picture of that selection and quits after
the last one, so `--offscreen` runs it with no window.

The toolbar also switches the Grid, the Outlines, the Debug shapes of
[Debug drawing](debug-drawing.md), the navigation mesh, and the Context
preview of [Editor hooks](editor-hooks.md#context-preview).

### The camera preview

Preview in the toolbar draws the Scene view from a camera of the scene instead
of from the editor camera. The editor draws the picture with the game's render
graph, as it draws the Game view, so the picture has the screen-space layers
and the post effects. The picture has the shape of the window the
[Game view](#the-game-view) is set to, with black bars on the sides that are
left over. With a view policy that keeps the shape of the canvas, it has the
shape of the canvas.

The list beside the box picks the camera: every `Camera2D` of a 2D scene or
every `Camera3D` of a 3D scene, by entity name. The list is as wide as its
longest name. A name too long for the toolbar is cut, and the tooltip of the
list starts with the whole name of the camera it shows.

- Until you pick one, the list shows the camera the game shows, or the first
  camera of the scene when the game shows none yet.
- Each tab keeps its own pick. The pick is not saved in the scene.
- When the picked camera is deleted, the list goes back to the camera it
  started with and the Console says so. In a scene with no camera, Preview
  turns itself off and the Console says so.
- View > Preview and View > Preview camera are the same box and the same
  list.

The preview does not depend on the selection, so you edit the scene while you
watch it:

- A click selects the entity under the pointer, through the previewed camera.
- The handles of the 2D view and the gizmo of the 3D view move the selection,
  and an edit in the Inspector shows in the next frame.
- The outlines, the light icons, the collider wireframes and the debug shapes of
  the Scene view are drawn over the picture. The grid, the view cube and the
  text in the corner of the view are not.
- The frustum, the selection box and the gizmo of the previewed `Camera3D`
  itself are not drawn, since they sit at the eye. Move that camera in the
  Inspector, or turn Preview off.
- A camera that a rig places, such as a `Camera3D` with a `CameraSwingArm3D`
  or a `Camera2D` with a `CameraFollow2D`, is shown where the rig puts it on
  the first tick of the game, and an edit of the rig in the Inspector moves
  the picture. See [Camera rigs in the editor](#camera-rigs-in-the-editor).

Moving the view turns Preview off: a fly, orbit, pan or wheel in the Scene
view, and Frame selection or Frame all. The editor camera is then where you
left it, and a drag that turned Preview off moves it from there.

View > Align camera to view moves the picked camera to the editor camera, as
one undo step, with Preview on or off. In a 3D scene the camera takes the
editor camera's position and rotation. In a 2D scene it moves to the point in
the middle of the editor camera's view. Its field of view and its zoom stay.
The entry is disabled, and its tooltip says why, for a locked camera and for
a camera a rig places.

### Camera rigs in the editor

A rig places its camera while the game runs: a `CameraSwingArm3D` or a
`FirstPerson` on a `Camera3D`, and a `CameraFollow2D` with a target or a
playing `CameraPath2D` on a `Camera2D`. In edit mode the rig writes nothing,
also when the game snaps its cameras in `sceneLoaded` or ticks a world it
builds in `editorReload`. The editor shows the camera where the rig would put
it on the first tick:

- The Scene view draws the camera's frustum or view rectangle there, and
  Preview and the Game view show the picture from there.
- The camera's transform is read-only in the Inspector, with "placed by the
  camera rig" in its header, and the camera has no gizmo or handles. Save
  writes the transform the scene holds.
- The Scene view draws the arm of a `CameraSwingArm3D` as a line from its root
  above the target to the camera, with a sphere of `collision_radius` at the
  camera. The place is the arm at rest, without its lag.
- A `CameraSwingArm3D` stops at a wall as it does in the game, at the layers
  its `collision_layers` box per layer names. The colliders of the scene have
  their physics bodies in edit mode, where the bodies follow their entities
  and nothing is simulated.
- A `CameraSwingArm3D` with no target places nothing. Its camera is shown at
  its `Transform3D`, which can be edited, and the Inspector says so under the
  rig. A `FirstPerson` with no target turns the camera where it stands.
- A `CameraConfiner2D` alone keeps the shown camera inside its regions and
  limits, and its `Transform2D` can still be edited.
- The place is `camera3d.rigPose` and `camera2d.rigPose` in code.

### Ambient and Unlit

A graph with a `builtin:composite` pass adds two controls to the toolbar.

The Ambient swatch edits the `modulate` of that pass, the ambient light of
[2D lights](2d/lights.md#ambient-light). The value is in the render graph
file, because it is a field of a pass, so every scene of the game gets it. An
edit is an undo step. It marks the active tab and the path in the toolbar
with `*`, Ctrl+S writes the graph file with the scene, and the editor asks
before a quit or a restart drops it. An edit made while the game plays is not
an undo step. A scene with a `CanvasModulate` draws with that component's
colour as the ambient light. There the swatch still shows the value of the
graph file, and an edit changes the graph file and not the picture.

Unlit draws the Scene view without lighting, so a scene with a dark ambient
light can be edited. The light passes do not run for the Scene view and the
composite pass takes a `modulate` of 1 there, so every sprite shows its
texture colours. Nothing is added to the graph and no shader is compiled for
it. The Game view and the graph file keep the lighting, and the Game view
costs what it did. The switch is off in a scene tab and on in a prefab tab,
where the lights of the scene are missing. The editor remembers one setting
for scene tabs and one for prefab tabs until it closes.

## Stamping a prefab

The stamp tool fills grid cells with instances of one prefab, for a level
made of tiles or blocks.

1. Pick the prefab. Select a scene file in Assets and press Stamp, or choose
   the file in the Stamp list of the toolbar. The file of the active tab is
   not offered. A prefab whose root has no `Transform2D` or `Transform3D` is
   refused with a line in the Console, since every instance would sit in the
   same place.
2. Click in the Scene view to place one instance, or hold the left button and
   drag to place one in every cell the pointer crosses.
3. Hold Shift when you press the button to erase instead. The stroke deletes
   the instances of the picked prefab in the cells it crosses and nothing
   else.
4. Press Esc or the Select button of the toolbar to go back to selecting. The
   Move, Rotate and Scale buttons of the toolbar end it too.

- A cell is centred on a multiple of its side. In a 2D scene the cell is one
  grid step wide, so a stamped instance sits where a snapped drag would put
  it. In a 3D scene the cells are on the ground plane, y = 0, and the toolbar
  has a field for their side. See
  [Stamping in a 3D scene](editor-3d.md#stamping-in-a-3d-scene).
- A cell takes one instance of the prefab. A drag back over a filled cell
  adds nothing. A cell is filled when an instance of the picked prefab with
  the same parent sits at its centre.
- The instances go under the parent of the primary, or to the top level when
  nothing is selected or the primary has no parent. In a prefab tab they go
  under the root in that case. The parent is the one at the press, and the
  selection stays as it was.
- One stroke, from the press to letting go, is one undo step.
- While the tool is on, the Scene view outlines the cell under the pointer,
  yellow to place and red to erase, and a click does not select. The camera
  moves as before.

## Painting a tile map

The tile tools change the cells of a
[`TileMap2D`](2d/tile-maps.md) in the 2D Scene view. They work on the map of
the primary, so select the map first, with a click on it or in the Hierarchy.
The Tile Palette
panel and the Tiles list of the toolbar appear once the scene holds a
`TileMap2D`.

The Tile Palette shows the tile set of that map, cut into its tiles in the
order of the atlas. A click on a tile makes it the picked tile, outlined in
yellow, and turns the brush on unless the line, the rectangle or the fill is
on. A drag over tiles picks the block of tiles between the press and the
pointer, and the tools then put the block down as the tile set shows it. The
line beside the tools names the picked tile, or the size of the block and its
first tile, and how it is flipped and turned. A hovered tile shows its index, `name`, `value`, `collision`, `walkable`,
`one_way` and `trigger`. The number field beside the tools sets how large the tiles are
drawn. A map whose tile set does not load shows the error of the file there,
and a map that names no tile set says where
[New tile set...](#making-and-changing-a-tile-set) is.

| Tool | Key | What a left press in the Scene view does |
| --- | --- | --- |
| Brush | B | Puts the picked tile in every cell the pointer crosses until the button is let go. A fast drag leaves no gaps. A block goes down whole with its top left at the cell of the press, and a drag repeats it side by side, so copies never overlap. |
| Line | L | Puts the picked tile in the straight line of cells between the press and where the button is let go. A block is repeated along the line, a block apart. |
| Rectangle | U | Fills the rectangle of cells between the press and where the button is let go. With Alt (Option) held at the press, only its outline. A block repeats across the rectangle from the cell of the press. |
| Fill | G, while a tile tool is on | Puts the picked tile in the clicked cell and in every cell joined to it by an edge through cells that held the same tile the same way round. A block repeats across those cells from the clicked cell. |
| Erase | D | Empties every cell the pointer crosses. |
| Pick | I | Makes the tile of the clicked cell the picked tile, flipped and turned as it is there, then turns the brush on. An empty cell picks no tile, and the brush then empties cells. |

Pick a tool with its key, its button in the Tile Palette, or the Tiles list of
the toolbar. Each tooltip names the key and the modifiers. With no tile tool
on, G begins a [keyboard move](#keyboard-transforms).

- While a tile tool is on, X flips what is picked left to right and Z turns it
  a quarter turn clockwise. A block is flipped and turned as a whole: its tiles
  change places and each one is flipped and turned too. The Scene view shows
  the result under the pointer before the press, and its status line names
  both keys. A new pick in the Tile Palette is plain again. Save writes a
  flipped or turned cell with `h` and `r` after its tile, as
  [Tile maps](2d/tile-maps.md#the-map) describes.
- Hold Shift at the press to erase with the brush, the line, the rectangle or
  the fill. Erasing empties single cells, also while a block is picked.
- One stroke, from the press to letting go, is one undo step. A stroke that
  changes no cell adds none.
- Cells outside the map are left alone. No tool makes the map larger. Set
  `columns` and `rows` in the Inspector for that.
- While a tool is on, the Scene view outlines the map and the cell under the
  pointer, yellow to paint and red to erase, and shows the picked tile in that
  cell. A line or a rectangle shows its cells while the button is held. A
  click does not select, and the camera moves as before.
- A press with no `TileMap2D` selected, or on a map whose tile set does not
  load, changes nothing, and the Console says why.
- Esc or the Select button of the toolbar goes back to selecting. The Move,
  Rotate and Scale tools and the stamp tool end the tile tool too.

### Making and changing a tile set

New tile set..., under the `tile_set` field of a `TileMap2D` in the Inspector,
opens a small window. Choose the image of the tiles and type the width and the
height of a tile in texels. Margin is the texels around the tiles at the edge
of the image, and Spacing is the texels between two tiles. The window offers
the name of the image with `.tileset` as the name of the file, and the name can
be changed. It shows how many tiles the image holds, or why it cannot make the
file: no image, an image that holds no tile of that size, a name that does not
end in `.tileset`, or a file that is there already. Create writes the file
below the asset folder and names it in the field. Undo empties the field again
and leaves the file.

The Collision button of the Tile Palette changes what a click on a tile does.
While it is on, the palette marks in red what of each tile blocks bodies, and a
click on a tile changes its `collision`:

| The tile has | A click gives it |
| --- | --- |
| No collision | `.full`, the whole tile |
| `.full` | `.{ .rect = .{ 0, 0.5, 1, 0.5 } }`, the lower half |
| The lower half | No collision |
| Another `rect` | The same `rect`. The tooltip of the tile says so, and the fields of the tile change it. |

Each click is one undo step, called Tile collision. It changes the entry of
that tile in the tile set file and no other byte: the entry is replaced where
it is, a tile with no entry gets a line before the entry of the next tile, and
a tile left with no value of its own loses its entry. Comments and blank lines
stay. The maps that use the tile set build their colliders again. Click
Collision again to pick tiles.

The One-way and Trigger buttons work the same way for the `one_way` and the
`trigger` of a tile. While One-way is on, the palette marks the platforms in
blue, and a click on a tile makes it a platform or an ordinary tile again.
While Trigger is on, it marks the triggers in green, and a click makes the tile
a trigger or an ordinary tile again. A tile is one or the other, so turning one
on turns the other off. The marked area is the `collision` of the tile, or the
whole tile when it has none. The undo steps are called Tile one-way and Tile
trigger. [Tile maps](2d/tile-maps.md#platforms-and-triggers) says what the
physics makes of both.

The first fields above the tiles edit the tile set itself:

| Field | What it edits |
| --- | --- |
| atlas | The image of the tiles, picked from the images of the asset folder. |
| normal_atlas | The normal map of the atlas, or none. |
| tile w, tile h | The size of a tile in texels. |
| margin, spacing | The texels around the tiles at the edge of the image, and between two tiles. |

The line beside them shows how many tiles the atlas holds. Each edit is one
undo step, such as Tile set spacing, and changes the line of that field in the
tile set file and no other byte. A field the file does not have gets a line of
its own. A change is refused, with a red line that says why, when the image
would hold no tile, or when it would hold fewer tiles than the entries of the
file need. The line names how many entries would be lost. Clear those tiles in
the fields below first. A change of the size, the margin or the spacing gives
the tile indices other pictures, in the tile set and in every map that uses
it.

The next fields edit the picked tile, or the top left tile of a picked block:

| Field | What it edits |
| --- | --- |
| name | The `name` of the tile. The edit ends with Enter or a click elsewhere. |
| value | The `value`, a whole number. |
| walkable | Whether `Map.walkable` reports the tile's cells as walkable. |
| collision | None, full or rect. Rect starts as the lower half. |
| x, y, w, h | The numbers of a rect, in tile units. They show while the collision is a rect. |
| one-way, trigger | The two flags. Turning one on turns the other off. |

Each edit is one undo step named after its field, such as Tile name, and
changes the entry of the tile in the tile set file the way a Collision click
does. A rect needs an area inside `0 0 1 1`. The fields refuse any other one,
leave the file as it is and say so in a red line below them.

## The Hierarchy

- A row starts with an icon for the first of these kinds that the entity has
  a component of: camera, light, tile map, UI, sprite, mesh. The root of an
  instance with none of them has the prefab icon, and any other entity has
  no icon.
- The arrow of a row closes and opens its children. The editor keeps the
  closed rows of each scene file in the session file, so a scene opens with
  the rows as they were left. See [Session restore](#session-restore).
- An entity the editor could not read in full is red. See
  [A scene the game cannot read](#a-scene-the-game-cannot-read).
- Instances of scene files are marked `instance`. An instance nested in
  another file's tree shows its file name, such as `hero.scene`, and the other
  nodes of an instance show `node`.
- A click selects and leaves the Scene view where it is. A double click or F
  moves the view to the entity in 0.15 s and zooms to fit its sprite, collider
  or area. An entity with no extent is centred on its transform.
- The padlock at the left of a row locks the entity. The Scene view does not
  pick, box select or move a locked entity or the entities below it, and the
  Hierarchy still selects it. A locked entity keeps its values in the
  Inspector. The row menu has Lock and Unlock for the whole selection. Each is
  one undo step. The lock is the `EditorLock` component, so the scene file
  holds it as `.EditorLock = .{}` and the game ignores it. Every
  `scene.Registry` has `EditorLock`, whatever components the game lists.
- Ctrl (Cmd) and a click adds a row to the selection or takes it out. Shift and
  a click selects the rows from the primary to the clicked one, as the tree
  shows them. Ctrl+A (Cmd+A) selects every entity, without the root in a prefab
  tab.
- Drag a row onto another to make it a child. It keeps its place in the world.
  Hold Alt (Option) to keep its local transform instead, so it moves with the
  new parent. Drop it on the empty space to take it out of its parent. This
  works for `Transform2D` and `Transform3D` entities, when both have the same
  kind, and onto a prefab instance or any node of one. A move that cannot be
  done says why in the Console. Each move is one undo step. Dragging a
  selected row moves every selected entity in that one step.
- + Entity adds an entity at the centre of the Scene view. F2 or the row menu
  renames the primary. Ctrl+D
  duplicates the selection, and Del or Backspace deletes it.
- Right click a row for its menu. Open scene has one entry per file behind the
  row: the file that defines it, the files that hold or layer on it, then the
  tab's file. Each opens in its own tab.

### Generated and runtime entities

The Hierarchy has a section below the rows of the scene, with a scroll bar of
its own, whenever the game's world holds an entity that the open scene does
not: an entity that code spawned, which has no scene id, or an entity of
another scene that the game loaded beside this one. The section is headed
Generated in edit mode and Runtime while the game plays or is paused. It
takes the lower 40% of the panel, the header alone while it is closed, and
the whole panel when the scene has no entity.

In edit mode the section lists what the game spawned in `create` and
`sceneLoaded` and what its
[edit systems](ecs.md#systems-in-the-editors-edit-mode) generated. The Scene
view and the Game view draw these entities, so the editor shows the grass or
the props a game builds in code.

- The section is a tree by `ChildOf`. A row shows the entity's `Name`, or
  `entity` and its index when it has none. An entity spawned below an entity
  of the scene is at the top of the section, marked `under` with the name of
  its parent.
- A click on a row selects the entity in place of the scene selection.
  During Play, so does a click on the entity in the 2D or the 3D Scene view,
  when no entity of the scene is in front of it there. In edit mode a click
  in the Scene view selects scene entities only, so generated entities never
  get in the way of a click or a box select. The Scene view outlines the
  selected entity as it outlines a selected scene entity. It has no gizmo, a
  drag does not move it, and G, R and S do nothing to it.
- The Inspector shows every registered component of the selected entity,
  with the values the game gives them. The fields are greyed out and nothing
  edits them. Delete, duplicate, copy and undo do not reach these entities.
- When the game destroys the selected entity, nothing is selected. The
  selection never moves to an entity that takes its slot.
- The filter box applies to the section too.
- The section draws only the rows in view, so it stays fast with thousands of
  spawned entities.
- Save never writes these entities. Every rebuild of the scene, which Undo,
  Play and Stop cause, clears the selection of the section and opens every
  row again. After Stop the section lists what the game generates in edit
  mode.

Passes a game adds to the render graph with `ctx.gfx.addToGraph` in `create`
or `sceneLoaded` draw in the Scene view and the Game view in edit mode, each
view with its own history. The graph file does not get them. Depth of field
and auto exposure follow the settings of a `Camera3D`, so they show in the
Game view and not in the Scene view, which has its own camera.

## The Assets panel

The panel shows two folders as trees: the source folder with the scenes and
data files, and the asset folder with the images, sounds, fonts, models and
the data files the game reads from there. A game that keeps both in one
folder has one tree. It lists the files whose ending the
engine reads, and the files of the game's own data sets. The list updates after
each file the editor writes, and every two seconds it picks up files that
other programs added or removed.

An image has a small picture on its row. A scene or prefab shows its
`Sprite2D` entities, each where the file puts it, with a `SpriteAnimator2D`
on its first frame. A file without a sprite, such as a 3D prefab, has no
picture. Hover a picture to see it larger.

| Action | Input |
| --- | --- |
| Open a scene in a tab | Double click it, or select it and press Open |
| Edit a style | Double click the data file. It opens in the Style panel. |
| Edit a sprite sheet | Double click the `.anim2d` file. It opens in the [Sprite Sheet](#sprite-sheet) panel. |
| Instance a scene | Drag it into the Scene view or the Hierarchy. In the Scene view it lands at the drop position. |
| Make a sprite | Drag an image into the Scene view or the Hierarchy |
| Place a model | In a 3D scene, drag a `.glb` or `.gltf` file into the Scene view or the Hierarchy, or select it and press Add to scene |
| Move a file or folder | Drag it onto a folder of the same tree |
| File commands | Right click a row: Rename, Delete, New folder, Reveal in file manager |

A tab takes no instance of its own file, and none of a file that instances
the tab's file, directly or through other files. The file would contain
itself. Add to scene and Stamp are disabled for such a file, with a tooltip.
A drop, the stamp tool, the scatter brush, Paste and Prefab path... of a
placeholder refuse it and change nothing. Save As refuses the path of a file
the scene instances. The Console names the chain of files:

```text
scenes/level.scene cannot hold an instance of prefabs/camp.scene: the file would contain itself (scenes/level.scene -> prefabs/camp.scene -> prefabs/tent.scene -> scenes/level.scene)
```

An image dropped into a 2D scene makes an entity named after the file, with a
`Transform2D` at the drop position and a `Sprite2D` that draws the image. It
is one undo step. A 3D scene takes no sprite: the drop changes nothing and the
Console says so.

A model dropped into a 3D scene makes an entity named after the file, with a
`Transform3D` and a `Mesh3D` that draws the file. It is selected, and it is
one undo step. See
[Adding scenes and models](editor-3d.md#adding-scenes-and-models) for where
it lands. A 2D scene takes no model: the drop changes nothing and the Console
says so, and Add to scene is disabled for a model with a tooltip that says
why.

Rename and a move are one undo step each. The step moves the file and writes
every scene, prefab and data file of the two folders that names it with the
new path. The open tabs get the new path too, and keep their unsaved edits. A
string names a file when it is the file's whole path, so a field of a game's
own component that holds a scene path follows the rename. A folder takes the
paths below it along. A file keeps its ending, and a path that is taken is
refused with a line in the Console. A data file with unsaved edits that the
step would write or move stops it: save the file first.

Nothing keeps the old path. The textures, fonts, sounds, models, clip
libraries, decals, sky and data files loaded under it are dropped and read
again on their next use, so a new file under the old name is a file of its
own. The undo steps of every tab, File > Open recent, the Style panel and the
Animation Graph Editor, Skeleton 2D and Bone Map panels follow the new path.
Undo of a rename is refused while another file has the old name.

Delete asks first and lists the scenes, prefabs and data files that still name
the file. Undo writes the file again. A scene that is open in a tab cannot be
deleted. Only the undo of the delete brings the file back: an older step
of another tab that would write the deleted file is refused with a line in
the Console and stays in its history. A panel that had the file open closes
it. A folder is deleted only when it is empty, and undo does not bring it
back. New folder makes `new_folder` and starts its rename. It is not an undo
step.

Reveal in file manager shows the file in Finder on macOS and in Explorer on
Windows. On Linux it opens the file's folder with `xdg-open`.

## The Inspector

The Inspector draws every registered component of the selection from the
registry's field description: ints, floats, bools, enums, `Vec2`, colours,
rectangles, arrays, optionals, nested structs, strings and entity pickers. The
`min`, `max` and `step` hints apply. A slice or a bounded list opens to its
items, and its `+` and `-` buttons add a copy of the last item at the end or
take the last item off, each as one undo step.

- With several entities selected, the Inspector shows the components that
  all of them have, with the values of the primary. A field whose value
  differs among them is marked "(mixed)". An edit writes the field to every
  selected entity as one undo step. For a vector, a colour or a rectangle it
  writes only the numbers that changed, so setting `pos.x` leaves each
  entity's `pos.y`. Add component adds to every selected entity that lacks
  the component, and Remove component takes it from all of them, each as one
  undo step. The name box, the instance buttons and the R button of a field
  act on the primary.
- Right click a component's header for its menu. Copy component values keeps
  the component's values. Paste component values writes them to that component
  of every selected entity that has it, as one undo step. An entity reference
  among the values is kept in the tab it was copied in and empty in any other.
- A component can put consecutive fields under a header that is closed until
  clicked: a `Sprite2D` keeps its lighting fields under Lighting. Its pivot has
  a row of nine buttons for the corners, the edge middles and the centre of the
  region, or of the texture while the region has no area.
- A field that overrides its prefab is bold, with an R button that reverts it.
- Components the game derives are read only.
- Add component and remove buttons change the set of components. The Add
  component list has a filter box and groups the components by area, with the
  game's own under "Game" at the top. A component the entity has stays in
  the list, greyed out and marked as present.
- A string field with an asset hint has a `...` picker of the files of that
  kind, filtered by folder and text. The `(none)` row at the top empties the
  field. A texture field shows a thumbnail of its image, and its picker shows
  a picture on each row.
- A field with a `pick` hint shows a list with a filter, as
  [Editor hooks](editor-hooks.md#fields-picked-from-a-list) describes.
- A `Sprite2D` with a texture has Pick region..., which opens the region
  picker of the [Sprite Sheet](#sprite-sheet) panel. The `sheet` field of a
  `SpriteAnimator2D` has New sheet... and the component has Edit sheet. A
  `Sprite2D` with no animator has Add SpriteAnimator2D when a sheet names its
  texture.
- The `tile_set` field of a `TileMap2D` has
  [New tile set...](#making-and-changing-a-tile-set), and its
  `collision_layer` lists the layers of the game's `Collider2D`.
- On a prefab instance, Apply to scene file writes the instance's values into
  the prefab file, and Revert to scene file puts the prefab's values back.
  Revert keeps the position of a 2D root, and the position, rotation and
  scale of a 3D root, and it is one undo step.

Slices cannot be resized in the Inspector. A node of a prefab tree cannot be
deleted on its own in a scene tab. A prefab tab can delete it from the file.

## A scene the game cannot read

A scene can name a component the game does not have, a field a component
does not have, or a prefab file that is missing or does not load. A load keeps
each of them unread and goes on, as [Scenes](scenes.md) describes. A run of
the game logs a warning for each with its file, line and column, and
`--scene-check` fails on the file. The editor lists every such error in the
Console and shows what the load kept:

| In the file | In the editor |
| --- | --- |
| A component the game does not have | A red block on its entity in the Inspector, headed `(unknown component)`, with the error and the text of the file |
| A component whose value does not read, such as one with an unknown field | The same block, headed `(does not read)`. The entity does not have the component, or has the value of its prefab. |
| A `.remove` entry that names a component the game does not have | The same block, headed `(removes an unknown component)` |
| An instance of a prefab that is missing or does not load | A placeholder entity, red in the Hierarchy and marked `prefab did not load`. The 2D and the 3D Scene view draw a crossed box with the file name at its transform. |

The Hierarchy shows an entity with a block in red, marked `has unread blocks`.

Each block has two buttons:

- Remove takes the block out of the scene.
- Rename to... gives a component block another name and keeps its text. When
  the game has a component of that name and the text reads as its value, the
  block becomes that component. A `.remove` entry has no rename.

Both are one undo step. The Inspector refuses to add a component while a block
of the same name is there.

A placeholder has the `Transform2D`, `Transform3D` and `ChildOf` of its block
when they read without the prefab, so it keeps its place and its children.
Its Inspector shows the path, the error and the block's text. Prefab path...
sets another path. When that file loads, the entity becomes an instance of it
with the overrides the block had. A placeholder can be renamed and deleted.
The editor refuses to move it, duplicate it, give it a parent or change its
components.

Save writes all of it back as the file had it, so a scene opened and saved
with no edit keeps its bytes when it was in the form the editor saves. A block
of a component the game does not have is written after the entity's other
components.

A prefab file is read the same way. A component the game does not have, a
value that does not read and such a `.remove` entry do not stop the file from
loading, so its instances stay instances. The Console lists the errors with the
prefab file's name. On an instance, the Inspector shows each block of the
prefab's node with its file, such as `(unknown component, in
prefabs/wall.scene)`, and its buttons are off. Open the prefab file in a tab to
settle it. There the root or the node with the block is red, and Remove and
Rename to... write the prefab file at once, as one undo step that puts the
file's bytes back. Ctrl+S in the tab writes the blocks that are left back as
the file had them.

The editor does not open a file that is not valid ZON, or one with an unknown
key or a duplicate id. It prints the error and exits. A prefab file with such
an error, or one that names a prefab that does not load, makes its instances
placeholders and opens in no tab: the Console has its error.

## The Game view

The Game view shows the game as a window of one size shows it. It fits the
canvas to that window with the game's view, the way the game does, so the view
has the same framing and the same bars. The game's view is the `.view` of its
`project.zon`, or the `Gfx.view_policy` its code sets. An edit of the view in
Project Settings replaces the one the code set. The picture is then scaled
to the panel and centred in it.

The selector above the picture names the window:

| Entry | The window |
| --- | --- |
| Game window | The `.window` width and height of the game's `project.zon`, in the pixels of this display. This is the default. An edit in Project Settings changes it at once. |
| 16:9, 16:10, 4:3, 9:16 | The largest window of that shape that the panel holds. |
| 1280 x 720, 1920 x 1080, 3840 x 2160 | A window of that many pixels. |

The two numbers beside the selector are the width and height of the window in
pixels. Type in them for a window of any size.

- A window of a fixed size is drawn at that many pixels, whatever the size of
  the panel. A large window in a small panel costs what the large window costs.
- The view rectangle of a selected `Camera2D` in the Scene view has the size
  of the canvas in this window, also while the Game panel is closed or behind
  another tab.
- The frustum of a `Camera3D` in the 3D Scene view has the shape of that
  canvas.
- While the game runs, the mouse over the picture is the game's mouse.
  `ctx.mouseCanvas()` gives the canvas point under it. A click outside the
  picture does not reach the game.
- The project keeps the selected window. See
  [Session restore](#session-restore).

## Play and Stop

The toolbar has Play. While the game runs it has Stop and Pause, then
Resume. While paused, Step runs exactly one tick of the game per press. The
speed box next to them multiplies the time that passes while the game plays:
0.5 runs it at half speed. The speed stays at what it was set to until the
editor closes.

- Play saves the scene to memory, builds the game from it and runs its normal
  tick.
- Stop builds the scene again from that copy, so nothing the game did stays.
- The Hierarchy lists the entities the game spawns in code. See
  [Generated and runtime entities](#generated-and-runtime-entities).
- Edits and saving are off while the game runs. The tool buttons of the
  toolbar and the Tile Palette are greyed out, and the tool keys do nothing,
  so the tool that was on at Play is on after Stop.

### The keyboard while the game plays

One side has the keyboard at a time, and the toolbar says which: "playing,
keys to the game" or "playing, keys to the editor".

- Play and Resume give the keyboard to the game. The editor then sees no key:
  no shortcut runs, and the keyboard focus of its panels does not move.
- A click outside the picture of the Game view gives the keyboard to the
  editor. The game then sees no key, and a text field takes typing. Stop and
  Pause are buttons, so they work whichever side has the keyboard.
- A click on the picture of the Game view gives the keyboard back to the
  game.
- While the game is paused the editor has the keyboard.
- The side that loses the keyboard sees every held key let go.

## Undo and saving

Ctrl+Z undoes, and Ctrl+Shift+Z or Ctrl+Y redoes, also across Play and Stop.
A drag or a run of typing is one undo step. On macOS these shortcuts use Cmd
in place of Ctrl, and the menus say so.

Ctrl+S writes the scene file in the source folder. Saving an unedited scene
gives the bytes of the file. It also writes the data files with unsaved
edits, and the render graph file after an edit of the toolbar's Ambient
swatch. The File menu has:

- New scene: `scenes/new_scene.scene`, or `new_scene_2.scene` and up when
  that name is taken, in its own tab;
- Open (Ctrl+O): a list of the scenes below the source folder, with a filter
  and a folder list like the asset pickers, and a picture of each scene's
  sprites. The one clicked opens in a tab, or its tab comes forward;
- Open recent: the last 10 scenes opened in a tab, newest first, kept between
  sessions;
- Save as: writes the tab under a new name and keeps editing it under that
  name. The dialog lists the folders of the source folder, and a click on one
  moves the file name into it. It says when the file exists and the save
  overwrites it, and when it adds `.scene` to the name;
- Save selection as scene: writes the selected entities, their `ChildOf`
  descendants and their prefab trees as a scene file, and replaces them with
  an instance of that file;
- Rescan assets (the Assets list also rescans by itself), and Reload files from
  disk;
- New component, New action and Rebuild and restart, see
  [Changing the game's code](#changing-the-games-code).

Save selection as scene suggests `prefabs/<name>.scene` from the name of the
entity, lowercased with each character that is not a letter or a digit changed
to `_`, and the dialog says so when that differs from the name.

A path typed in Save as is a name below the source folder. An absolute path
below that folder is accepted and stored as that name, and an absolute path
outside it is refused.

Save selection as scene puts the entity at the origin of the new file, as its
first entity. The instance keeps the scene id, name, parent and place of the
entity, and anything that pointed at the entity points at the instance. A
selection that points across its edge, or that is pointed at from outside
anywhere but its root, is refused. So is a node of an instance. The editor
serves the new file to the game from memory, so it works whatever the game's
source is. All of it is undoable.

With several entities selected, the file gets a new root named after the
file, and the selected entities go under it where they are in the world. An
entity whose parent is selected too goes with its parent. The root sits at
the origin of the first entity's parent, and every entity needs the kind of
transform a new entity has.

## Session restore

The editor opens where the last session on the project ended. It writes
`.enginex/editor-session.zon` in the source folder when it quits, and every 2
seconds while the session changes. The file holds:

- the open tabs in order, and which one is active;
- the selection of each tab, by scene id;
- the closed Hierarchy rows of each scene file, by scene id, also for a file
  whose tab is closed. A file moved or renamed in Assets keeps its closed
  rows, and Save as gives them to the new file too;
- the Scene view cameras of each tab: the centre and zoom of the 2D view, and
  the eye, direction, orbit distance and fly speed of the 3D view;
- the panels closed with their close button;
- the window of the Game view.

The editor always opens the game's scene as the first tab and opens the other
tabs of the file after it. A tab whose file is gone is skipped, and so is a
selected entity that no longer exists. A file that does not parse changes
nothing. The Console has a line for each of these.

`--select=<name>` selects its entity after the session is restored. A scripted
session, the editor check and a run that ends itself neither read nor write
the file, as with `imgui.ini`.

The file belongs to one checkout and one user. `enginex init` lists
`.enginex/` in the game's `.gitignore`.

## Changing the game's code

A change to the game's Zig code needs a new build. File > Rebuild and restart
(Ctrl+R) does it without losing the session:

1. It asks about unsaved edits like a window close: Save, Discard or Cancel.
2. It saves the session and runs `zig build` with the step that runs the game
   and the `-D` options the editor was built with. A dialog shows while the
   build runs.
3. When the build fails, its errors go to the Console and the editor keeps
   running.
4. When the build passes, the editor quits and the rebuilt editor starts in
   its place with the same arguments, without `--select`. It restores the
   session.

The build knows its step from `GameOptions.run_step`, see
[addGame](../build/add-game.md). The entry is greyed out in a build that named
none.

File > New component asks for a name and writes a component for it:

- The name is a Zig identifier, such as `EnemySpawner`. A name the game
  already has a component for is refused, and so is one whose file exists.
- The file goes next to the game's root source file, named in snake case:
  `enemy_spawner.zig`. It holds a struct of that name with one field to
  replace.
- The first `pub const components = .{ ... };` of the root source file gets
  `@import("enemy_spawner.zig").EnemySpawner` as its last element. A root
  file that lists its components another way gets the file only, and the
  Console says what to add by hand.

The component is in Add component after Rebuild and restart.

File > New action does the same for a [rule action of the
game](behaviour.md#your-own-actions):

- The file holds a struct of that name with one field to replace and an empty
  `run`. A name a registered action has is refused.
- The first `pub const actions = .{ ... };` of the root source file gets the
  new type as its last element. A root file without one gets
  `pub const actions = .{@import("add_points.zig").AddPoints};` on the line
  after its `pub const components`. A root file with neither gets the file
  only, and the Console says what to add by hand.

The action is in the list of a `game` action after Rebuild and restart.

## Tabs

Every open file has a tab over the Scene view. Double click a `.scene` in
Assets, use Open scene in a tab in the Inspector, or Open scene in the row menu
of the Hierarchy. The game has one world,
so only the active tab's entities exist. The other tabs keep their scene as
text, with their own undo history, selection and camera. Switching rebuilds
the game from the other tab's text. A tab shows exactly its file, and the
editor adds nothing to it.

- A scene file, with `.id` entities, opens as a scene. Ctrl+S writes it like
  the main scene.
- A prefab file opens as one instance of itself in an empty scene, with scene
  id 1, and edits the whole file as a tree.

In a prefab tab, + Entity and a prefab dropped in the Hierarchy or the Scene
view go under the selected node, else under the root. A duplicate goes under
its source's parent, and a paste under the parent of the primary, else under
the root. The top level is the root. A move to the top level therefore
means the root, and the root cannot be deleted, copied or given a parent.

Ctrl+S in a prefab tab writes the file with `scene.applyTabToPrefab`: new
nodes with their components and parent, deleted nodes and moved nodes, by
local id. Then the game is built again from the files, so every instance in
the other tabs shows the new prefab when you switch to it, with its overrides
on the other nodes. What the file cannot hold is refused with a Console
message and nothing is written, as [Prefabs](prefabs.md#prefab-tabs) lists. A
file that is a variant of a prefab with children takes no new node. Add it to
the base.

A save is not an undo step. The edit just before it remembers the file text
from before and after. Ctrl+Z on that edit puts the old file text back in
memory and undoes the edit. Only this tab reads that text, the other tabs keep
the file on disk, and the tab shows as unsaved. Redo serves the saved text
again, and the tab is clean once it equals the disk. The disk changes at the
next save.

Apply to scene file, Revert to scene file and Ctrl+S in a prefab tab refuse
with a Console error when the prefab file, or one it is layered on, changed on
disk after the scene loaded it. File > Reload files from disk reads them again.

## Panels for animation and rendering

### Animation Graph

A debugger for the selected entity with an `AnimGraph`. It shows the active
state path, the transition progress of each machine, the layer and clip
weights, the parameters, which can be edited, and the last transitions with
their ticks.

- While the game runs it reads and writes the live component. A game that
  sets a parameter every tick overwrites an edit on the next tick, and Pause
  keeps it.
- In edit mode it runs a preview copy of the saved state, tied to the loaded
  graph as Play would tie it. A time slider from 0 to 20 s, in engine ticks,
  replays the graph from that state with the parameters set in the panel. Each
  preview parameter has a Reset button, and the scene is never changed or
  marked dirty.
- The entity needs a `Mesh3D` with a skinned model and an `Animator3D`, since
  the game runs the graph only then. The panel says what is missing. A 2D
  build has no animation graphs, so its editor has no such panel. It does not
  draw a pose in the Scene
  view.

### Animation Graph Editor

A node editor for `.animgraph` files. The canvas shows one state machine:
states as boxes, transitions as arrows and the any state in the corner. Drag a
state to move it, and double click one to open a nested machine. The buttons
above the canvas add a state, a transition from the selected state or from any
state, set the entry state and delete.

- The left column has the parameters, with name, kind, default and a value
  that drives the preview or the running game, then the layers and the bone
  masks.
- The right column has the settings of the selection. A state and what it
  plays: a clip with speed, loop, sync group and events, a 1D blend with its
  samples on a strip, a 2D blend with a point editor, or a machine. The point
  editor shows the triangulation and the weights and takes drags of the
  samples and of the preview point. A transition has crossfade, exit time,
  priority, ease and conditions. A layer has weight, weight parameter, mask
  and additive. A mask has joints ticked from the model's skeleton or the 2D
  rig's bones.
- Below the canvas a time slider replays the edited graph from the saved state
  of the entity that uses it, with the clip lengths of its model or rig. The
  active state and transition light up with their weights. While the game
  plays, the canvas shows the running graph.
- The problems of the file are listed, and a click shows the node: what the
  game refuses to load, states no transition reaches, transitions to nodes
  that are not states, parameters that are not declared, conditions on a
  parameter of the wrong kind, nodes the output does not reach, and a state
  with more than 8 transitions out of it.

Every change is one undo step. Save writes the file and builds the scene again
so it runs the saved graph. A running game runs the saved file, never unsaved
edits.

### Skeleton 2D

The rig, a `.skel2d` file, of the selected entity with a `Skeleton2D`.

- The Bones column lists the bones as a tree and edits the picked one: name,
  parent, rest position, turn, scale and tip. Add bone puts a child at the tip
  of the picked bone. A bone is deleted with its children, or its children
  take its parent and stay where they are.
- The Mesh column lists the parts and adds a part as a grid of triangles over
  a rectangle. It binds a part or the picked vertices to the picked bone, and
  weights them by their distance to the two nearest bones.
- The Weights column shows up to 4 bones for each picked vertex, with a number
  for each weight.
- The tools take the clicks of the Scene view. Move bones drags a joint or a
  tip. Add bone puts a joint at the click and drags its tip. Pick vertices
  picks the nearest vertex, and Shift adds. Paint weights adds, subtracts or
  smooths the weight of the picked bone under a brush with a radius and a
  strength. A vertex an edit touches is written with weights that sum to 1.
- While the panel is open, the Scene view draws the bones, the picked bone in
  yellow, the edges of the mesh and a dot on each vertex. The dot's colour is
  the weight of the picked bone, from blue at 0 over green to red at 1.
- The clip list samples a clip of the entity's `.clips2d` file on the rig as
  edited, at the time of the slider or playing, and the overlay shows that
  pose. The tools work on the rest pose.

Every change is one undo step. Save writes the file in the form
`skel2d.writeRig` gives it and builds the scene again. A running game runs the
saved file, never unsaved edits.

Clips and masks name bones. Renaming a bone renames it in the `.clips2d` and
`.animgraph` files of the rig: the clips and graph of each entity of the scene
that uses the rig, and the files of the folder that name no bone the rig
lacks. The rig and those files are written at once, as one undo step that puts
back the bytes each file had. Deleting a bone that such a file names asks
first: drop its tracks and mask entries from the files, or leave the files,
which then show as problems in the panel. The line beside Save names the files
written, and a clip or graph file that does not load, which is left as it is,
with its error.

### Project Settings

The window, the view, the start scene, the input actions and the collision
layers of the game's `project.zon`. The collision layers are a grid of
checkboxes, and a tick makes two layers touch. Each edit writes the file at once
and is one undo step, and a change to the view shows in the Game view in the
same frame.
[Project settings](project-settings.md#in-the-editor) describes the panel and
the file.

### Sprite Sheet

A `.anim2d` sheet, drawn over the image its `.texture` names. The panel shows
the sheet of the selected entity's `SpriteAnimator2D`. For a selected
`Sprite2D` with no animator it shows the first sheet whose `.texture` is the
sprite's texture. It keeps the last sheet while another entity is selected. A
double click on a `.anim2d` file in Assets opens that file.

- The Sheet column edits the `texture` path, with a button that takes the
  texture of the selected `Sprite2D`, and the sheet's fps. It edits the grid:
  frame width and height, columns, rows, margin and spacing. A sheet with
  `.regions` says how many it lists, and a sheet with an `.atlas` takes its
  image and its frames from the atlas, so neither has grid fields.
- The Clips list picks a clip. Add clip makes a looping clip of the first
  frame, and Delete clip removes the picked one. Below the list are the clip's
  name, its fps, where 0 is the sheet's fps, and its mode.
- The grid view draws every frame over the image, with the frames of the
  picked clip numbered in play order. A click adds the frame to the end of the
  clip, or takes every use of it out when the clip has it. A clip keeps at
  least one frame. A Shift click adds the frames from the last clicked one up
  to it, in that direction. The frames clicked that way are the selection,
  outlined in white, and Set to selection makes them the frames of the clip.
  The wheel zooms, a drag with the right or the middle button pans, and Fit
  shows the whole image.
- The frame list of the clip has a button for each frame and scrolls. Drag a
  button onto another to move the frame there. Click one and use Remove frame
  to drop it. A clip written with a grid `.row` becomes a `.frames` list when
  its frames change. In an atlas sheet the buttons show the frame names, and
  the clip keeps its `.names` list.
- The preview plays the picked clip as edited, at its fps and mode, with its
  flips. A `once` clip starts again half a second after it ends. A sheet that
  does not load shows its error there.

Every change is one undo step. Save writes the file and builds the scene again
so it plays the saved sheet. A running game runs the saved file, never unsaved
edits. Once a second the panel compares the file on disk with the one it read.
It reads a file another program changed, and builds the scene again. A sheet
with unsaved edits is kept, and the line beside Save says the file changed.

Renaming a clip renames its variant clips with it: with `walk` renamed to
`run`, `walk_left` becomes `run_left`. A name one of the sheet's other clips
has is refused. The rename goes to the animators that play those clips on the
sheet, in the `.scene` files of the source folder and in the open tabs. An
instance that overrides only `.clip` counts when its prefab gives the animator
the sheet. The sheet and those scene files are written at once, as one undo
step that puts back the bytes each file had, and the line beside Save names
them. A scene file that does not load is left as it is and named with its
error.

New sheet..., under the `sheet` field of a `SpriteAnimator2D`, makes the file
for the texture of the entity's `Sprite2D`: `art/hero.png` gets
`art/hero.anim2d`, in the folder the game reads its sheets from. A file that
is there already is kept. The new sheet names the texture in `.texture`, and
has one clip, `clip_1`, of the first row, and a grid guessed from the size of
the image:

- An image that is not square gets the largest square frame that divides both
  sides. A 96 by 64 image gets 32 by 32 frames, and a strip gets frames the
  size of its short side. When that frame is under 8 texels and is not the
  short side, the whole image is one frame.
- A square image gets the largest of 256, 192, 128, 96, 64, 48, 32, 24, 16 and
  8 texels that divides the side into more than one frame. A 128 by 128 image
  gets 64 by 64 frames. When none divides the side, the whole image is one
  frame.

The size of an image does not say how large its frames are, so check the
guess. Typing a frame width or a frame height sets the columns and the rows
to the most whole frames that fit the image, after the margin and with the
spacing between them. A column or row count typed after that is kept until the
next change of the frame size. A sheet whose texture is missing keeps its
counts.

The field then names the file, as one undo step. The file itself is not part
of that step.

Add SpriteAnimator2D, under a `Sprite2D` with no animator, is there when a
sheet of the project names the sprite's texture in `.texture`. It adds the
component on that sheet and its first clip, as one undo step. With several
such sheets the button opens a list of them.

Pick region..., under a `Sprite2D`, shows the image with cells in the same
view. The cells are the grid of the entity's sheet, or of the first sheet that
names the texture, else the grid New sheet... guesses, and the Cells column
changes them without writing a file. A frame size typed there sets the columns
and the rows as it does for a sheet. A click writes the cell into `region`. A
drag writes
the rectangle from the cell pressed to the cell released. Whole texture clears
the region, and Done closes the picker. Each is one undo step of the scene.

### Bone Map

The `.bonemap` of the selected entity's model, or of a clip library its
`Animator3D` names. The rig list picks which.

- The roles are listed by body part, each with its joint, and with the guess
  when the guess differs. A role that an issue names is red, and `*` marks a
  role retargeting needs.
- Pick a role, then click a joint in the joint list to give it to the role.
  The filter narrows the list by name. A joint plays one role, so the entry of
  another role that named it goes.
- Use guess gives the role the joint its name suggests, and Clear leaves it
  without one. Use guess for all drops every entry. Keep translation adds the
  role to `keep_translation`.
- The bar has `guess`, `retarget` and `hips_scale`, and shows the naming
  scheme the guess found.
- The Issues list has what `humanoid.resolve` and `sideIssues` report, and the
  required roles without a joint. These are a joint the rig lacks, a repeated
  joint or role, a joint on the other side of the model, and a joint outside
  its limb chain. A click on an issue picks its role.
- The Scene view marks the joint of the picked role in yellow. With "mark
  every mapped joint" it marks every mapped joint: left roles blue, right roles
  red and centre roles green. The map of a library draws the library's rest
  skeleton at the entity.
- The preview retargets one clip of a library to the model with the maps as
  edited, and poses the model at the time of the slider or playing. The entity
  needs an `Animator3D` for that. The pose goes back when the preview ends.

Every change is one undo step. Save writes the file beside the model in the
form `humanoid.write` gives it, bakes the retargeted clips again and builds
the scene again. A running game runs the saved file, never unsaved edits.

An entry can name a joint the rig no longer has, as after a model came back
with the joint renamed. The Issues column then renames it to a joint of the
rig or drops it, in the map and in everything else that names it for the
model. That is the masks of the graph files, and the fields of scene and
prefab files whose hint is `.pick = .{ .joint = ... }`, such as
`JointAttachment.joint` and `IkRig.hips`, with prefabs, overrides and open tabs
included. Only the name changes in a scene file. A drop leaves a single name
empty, takes the name out of a list, and asks first when such a file names the
joint. A graph, scene or prefab file that does not load is left as it is. The
line beside Save and the Console name it with its error, and the question
before a drop lists it. The map and those files are written at once, as one
undo step that puts back the bytes each file had and removes a file it made.

### Render Graph

A tab next to Profiler.

- A Quality section picks antialiasing and upscaling by name, as
  [Quality settings](quality-settings.md) describes.
- The passes are listed in order, each with an on switch. A disabled pass
  skips its drawing, and its target is still cleared.
- The settings of the selected pass are the fields of its effect, or the
  parameters of its material with sliders and colour pickers, and they apply
  live.
- Save graph writes `render.zon`, and Save material writes the material file.
- The Targets list has a samples selector for each target: 1x, 2x, 4x or 8x.
- The Targets list also has a clear colour for each target: a checkbox turns
  the clear on or off and a colour box sets it. A graph that needs the clear,
  such as a target a canvas pass draws into first, keeps it and the Console
  says why.
- The target viewer shows any render target as the frame left it, or
  `(output)`, the final image of the view. It has a channel select, RGB, R, G,
  B or A, and an exposure in EV for float targets. The viewer draws even when
  no view panel is visible, so it follows every edit at once.

Shader hot reload messages go to the Console and a toast.
