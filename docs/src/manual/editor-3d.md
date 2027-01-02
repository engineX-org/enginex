# The 3D editor

A tab is 3D when its entities carry `Transform3D` and none carries
`Transform2D`. An empty file follows `new_entity_components` of the game's
editor options. The Scene view of a 3D tab draws the world through the 3D
renderer, from an editor camera, into an image of the panel's size. The Game
view keeps the game's camera and never shows an overlay. hero3d in the engine
repository opens in it with `zig build hero3d -- --editor`.

Everything else in [The editor](editor.md), such as the Hierarchy, the
Inspector, tabs, undo and Play, works the same in 3D.

## The camera

| Action | Input |
| --- | --- |
| Look | Right drag |
| Fly | WASD while the right button is held, Q and E down and up, Shift faster. The wheel changes the speed. |
| Orbit the pivot | Alt and left drag |
| Pan | Middle drag |
| Dolly | The wheel, toward the cursor |
| Turn the view | The view cube, top right |
| Frame the selection | F, or a double click in the Hierarchy. A single click there selects and leaves the camera where it is. |

The camera is editor state and is never saved. The first view frames the whole
scene, and framing eases the camera to its new place.

Preview in the toolbar draws the view from a `Camera3D` of the scene instead.
See [The camera preview](editor.md#the-camera-preview).

The view draws 600 m deep, or as far as the far side of the scene when that is
more, so a terrain a kilometre across is drawn to its far edge from wherever
the camera is. The near plane moves out in the same proportion, from 0.1 m at
600 m.

Framing fits the box of each selected entity: its model or terrain, its
collider, its reflection probe, its fog volume or its decal. For a particle
emitter the box is the space its particles reach in one lifetime from their
start shape, their initial speed and gravity.

## Picking

A left click casts a ray into the scene. It hits:

- model triangles, or the bounding box of a model with more than 400,000
  triangles;
- colliders without a model, by their shape, for any `Collider3D` layer enum;
- lights, cameras and empty entities, by their icon.

Clicking the same spot again cycles through the hits. The Hierarchy follows
the selection.

Shift and a click adds an entity to the selection or takes it out. A left
drag pulls out a box that selects the entities whose centre is inside it, and
with Shift held it adds them. Ctrl (Cmd) is the snap key and does not change
the selection. Ctrl+A (Cmd+A) selects every entity. See
[Selecting several entities](editor.md#selecting-several-entities).

A click and a box pass over a locked entity and the entities below it, and a
locked entity has no gizmo. A dropped prefab or model still lands on a locked model.
See [The Hierarchy](editor.md#the-hierarchy).

While the stamp tool is on, a left click or drag places instances of the
picked prefab on the ground plane and the gizmo is hidden. See
[Stamping in a 3D scene](#stamping-in-a-3d-scene).
The [scatter brush](#scattering-prefabs) takes the left button and hides the
gizmo in the same way.

## The gizmo

The Move, Rotate and Scale buttons of the toolbar pick the mode of the gizmo,
and the toolbar shows it. X, or the button next to them, switches between
global and local axes. Hold Ctrl (Cmd) to snap:
one grid step when moving, 15 degrees when rotating and 0.1 when scaling.
The field next to the Grid checkbox of the toolbar is the grid step in
metres. It starts at 0.5 m, or at the `grid` the game sets in the editor
options, see [Editor hooks](editor-hooks.md). The editor does not save a
changed step. A drag
changes the entity's local `Transform3D` through its parent, and only the part
the mode changes. A drag is one undo step. Nothing can be edited while the
game runs.

The gizmo sits on the entity selected last. The other selected entities move
by the same amount, turn around the gizmo, or scale by the same factor in
place.

Hold Alt (Option) while dragging a handle to duplicate the selection and move
the copies. The entities stay where they were, and the whole drag is one undo
step. Alt and a left drag anywhere else in the view orbits.

## Keyboard transforms

G moves the selection, R turns it and S scales it from the pointer, without
the gizmo. The keys, the typed number, snapping, Enter, Esc and the two mouse
buttons work as in a 2D scene, see
[Keyboard transforms](editor.md#keyboard-transforms). A 3D scene adds this:

- Distances are in metres, and a move snaps to the grid step of the toolbar.
- X, Y and Z keep a move or a scale to that axis. Shift and an axis key keeps
  it to the plane of the other two.
- A move with no axis key stays in the plane that faces the camera through
  the middle of the selection.
- A turn with no axis key is about the line of sight, and a positive typed
  angle turns clockwise on the screen. X, Y or Z turns about that axis, and a
  positive typed angle is then counterclockwise seen from the tip of the axis.
- A second press of an axis key uses that axis of the entity selected last,
  whatever the global and local switch of the gizmo says.
- While a transform runs the gizmo is hidden, X is an axis key, and a right
  click cancels the transform and does not fly the camera.
- With Surface on, a move [snaps to a surface](#snapping-to-a-surface) as a
  gizmo move does. With no axis key the selection follows the model face
  under the pointer. A move kept to Y, or to a plane that holds Y, does not
  snap, and a move with a number typed for Y does not.
- The keys do nothing while the stamp tool or the scatter brush is on.

## Overlays

The view draws:

- an XZ grid that fades with distance, switched with Grid;
- light icons with the sun's direction, a point light's range and a spot
  light's cones;
- camera frusta, and the boxes of fog volumes and decals;
- collider wireframes, switched with Outlines;
- the box of each selected entity and the hovered object.

The view draws the glyphs, wireframes and boxes of as many entities as fit in 120,000 vertices
in one frame. When the entities in view need more, it leaves the rest out,
writes "Some outlines are left out" in its corner and adds one line to the
Console. Zoom in to see them.

### Collider handles

With Outlines on, the `Collider3D` of the entity selected last has six square
handles, one on each side along its own x, y and z. A drag on one changes the
size and leaves the centre where it is. Each drag is one undo step.

| Shape | Handles |
| --- | --- |
| Box | Each handle sets the half extent along its axis. |
| Sphere | Every handle sets the radius. |
| Capsule | The handles on y set the half height, and the other four the radius. |
| Cylinder | The same as a capsule. |

A convex hull or mesh collider has no handles. With snap on, the changed
length is a multiple of half the grid step. The handles are hidden while the
game runs, while a paint tool or a keyboard transform is on, for a locked
entity and for a collider that another component sets. Where a handle and the
gizmo overlap, the gizmo takes the drag, so use the handle on the other side.

Unlit in the toolbar draws the Scene view without lighting: every mesh shows
its base colour, and the tonemap pass shows that colour without exposure or
a curve. The Game view keeps the lighting. The switch is off in a scene tab
and on in a prefab tab. Particles, trails and the sky are drawn as before,
and so are the stages after the meshes, such as reflections and glow. A
game's mesh shader takes part when it ends with `enginex_finish`.

## Adding scenes and models

Drag a scene file from Assets into the view to add an instance of it. Drag a
`.glb` or `.gltf` file to add an entity named after the file, with a
`Transform3D` and a `Mesh3D` that draws the file. The new entity is selected,
and the drop is one undo step.

The pivot of the new entity goes to the point of a model or a terrain under
the cursor. Where no model is under the cursor it goes to the ground plane,
y = 0. With snap on, x and z are rounded to the grid step, and an entity that
was dropped on a model goes to the triangle below the rounded point.

Add to scene in Assets, as the button or in the menu of a row, takes a
selected scene file or model file. It and a drop in the Hierarchy have no
cursor in the view.
They use the place where the pointer last stood still in the Scene view for a
quarter of a second, and find the point under it in the same way. Before the
pointer has stood still in the view, they use the middle of the view. To
place several props, rest the pointer where the next one goes, then press Add
to scene.

The Add menu of the menu bar lists the
[built-in meshes](3d/models.md#built-in-meshes): Cube, Sphere, Cylinder,
Capsule, Plane, Quad and Ground. Each adds an entity named after the shape,
such as `sphere`, with a `Transform3D` and a `Mesh3D` of the mesh, at the same
place as Add to scene. The entries are disabled in a 2D scene. The file picker
of a `Mesh3D`'s `mesh` and of a `ModelCollider`'s `source` lists the built-in
meshes above the model files.

## Snapping to a surface

Surface in the toolbar puts an entity on the model below it. It applies to:

- a scene file or a model dropped into the view or added from Assets, and a
  built-in mesh from the Add menu;
- a move with the gizmo, for every selected entity;
- a [keyboard move](#keyboard-transforms), for every selected entity;
- a paste and a duplicate, also the duplicate of an Alt drag.

The editor casts a ray straight down from 2 m above the entity's pivot and
moves the pivot to the first triangle the ray hits. When nothing is below that
point, the pivot goes to the topmost triangle of the column, so an entity
under a hill comes up onto it. The entity itself and its children do not
count, and neither do the entities a copy was made from, so a copy lands
beside its source and not on it. Over no model the entity stays where it is. The ray tests model
triangles and needs no collider and no physics.

During a gizmo move the ray starts above the height the entity has reached,
so a drag climbs a slope that has a floor under it. The gizmo follows the
entity onto the surface. A drag of a handle that moves along the gizmo's Y
axis is not snapped: the Y arrow, the XY and YZ squares and the centre. The
entity then goes where you drag it. The X and Z arrows and the XZ square snap.

Align, next to Surface, also turns the entity so its up axis follows the
normal of that triangle. The turn is the shortest one, so the entity keeps
its heading.

The snap is part of the undo step of the move, drop, paste or duplicate.

## Stamping in a 3D scene

[Stamping a prefab](editor.md#stamping-a-prefab) describes the stamp tool.
In a 3D scene it has a cell size and a turn.

- The field next to the Stamp list of the toolbar is the side of a cell in
  metres. Picking a prefab sets it to the larger of the width and the depth
  of the prefab's models, rounded to the grid step and at least one step. A
  4 m floor tile gets 4 m cells, so a stroke places one tile every 4 m. A
  prefab without a model gets a cell of one grid step. A streamed model that
  is not loaded at the pick sets the cell once it loads.
- Type or drag another size to change it. The size stays until you pick
  another prefab. The editor does not save it in the scene or between
  sessions.
- T turns the next instances a quarter turn about the up axis, on top of the
  rotation the prefab's root has. Four presses give the first direction
  again, and picking another prefab takes the turn back. The key does
  nothing while the game plays.
- The outline under the pointer is the box the prefab's models fill in that
  cell, on the ground plane, so a piece whose origin is at a corner shows
  where it lands. A line from the centre of the outline to its front side,
  the -z axis of the piece, shows the turn. A prefab without a model gets
  the outline of the cell. The line at the top of the view shows the cell
  size and the turn in degrees.
- A stroke over a cell whose instance is turned another way replaces that
  instance, in the undo step of the stroke. An instance with the same turn
  stays.

## Scattering prefabs

The scatter brush places many instances of prefabs on the models of a scene,
such as trees and rocks on a terrain.

1. Press Scatter in the toolbar and tick the prefab files. The brush is on
   while a file is ticked. The file of the active tab is not offered.
2. Click on a model to fill the brush, or hold the left button and drag. A
   drag paints again each time the pointer has moved half a radius.
3. Hold Shift when you press the button to erase instead. The stroke deletes
   the instances of the ticked prefabs inside the brush and nothing else.
4. Press Esc, Select, or the toolbar button of a gizmo mode to end it.

The brush is a sphere around the point under the pointer. The view draws its
outline on the surface. The Scatter popup holds its settings:

| Setting | Meaning |
| --- | --- |
| Radius | The radius of the brush in metres. |
| Density | Instances per square metre. A full brush holds density times the area of its disc, rounded, and at least one. Painting adds instances until the brush is full, so a second stroke over a full place adds nothing. |
| Smallest scale, Largest scale | Each instance multiplies the scale of its prefab's root by a random factor in this range. |
| Random turn | Each instance gets a random yaw. |
| Align to the surface | The up axis of each instance follows the normal of the triangle it stands on. |
| Seed | The same seed and the same stroke place the same instances. |

- Each instance sits on the triangle below a random point of the brush. The
  brush ignores instances of the ticked prefabs, so they never stack.
- An instance is a random one of the ticked prefabs. A prefab's root needs a
  `Transform3D`.
- The instances go under the parent of the primary, or to the top level when
  nothing is selected. In a prefab tab they go under the root. Erasing only
  deletes instances with that parent.
- A whole stroke is one undo step.
- Ticking a prefab ends the stamp tool, and picking a stamp prefab ends the
  brush.

## Temporal antialiasing and the context

A render graph with an enabled `taa` pass runs it in the 3D Scene view too.
Each view keeps its own history, so the Scene view's camera is jittered and
reprojected like the game's. The history starts again when the editor camera
jumps more than 5 m or about 50 degrees in a frame, when the view was not drawn
the frame before, as in a hidden tab, and at `ctx.gfx.r3d.resetHistory()`.
Moving a model in the Scene view is reprojected. FSR2 keeps no history in the
Scene view and does not jitter it.

The [context preview](editor-hooks.md#context-preview) of a 3D tab needs no
game hooks. The renderer draws the context scene's models after the tab's own,
in the Scene view only, with their colour and light dimmed by
`render3d.render.context_dim`, 0.6. An effect with a shader other than the PBR
shader
draws them undimmed. The context's lights and sun light the whole view and its
models cast shadows. It is never ticked, so animated models stand in their
bind pose, and the temporal antialiasing draws them still.

`zig build hero3d -- --editor --editor-shots=<dir> --editor-context=<file>`
opens a file in a tab and saves pictures of the Scene view with the context
off and on, and of the Game view with it on and off.
