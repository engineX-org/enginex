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
| Frame the selection | F, or a double click in the Hierarchy. A single click there centres on it. |

The camera is editor state and is never saved. The first view frames the whole
scene, and framing eases the camera to its new place.

## Picking

A left click casts a ray into the scene. It hits:

- model triangles, or the bounding box of a model with more than 400,000
  triangles;
- colliders without a model, by their shape, for any `Collider3D` layer enum;
- lights, cameras and empty entities, by their icon.

Clicking the same spot again cycles through the hits. The Hierarchy follows
the selection.

Shift, Ctrl or Cmd and a click adds an entity to the selection or takes it
out. A left drag pulls out a box that selects the entities whose centre is
inside it, and with one of those keys held it adds them. Ctrl+A (Cmd+A)
selects every entity. See
[Selecting several entities](editor.md#selecting-several-entities).

While the stamp tool is on, a left click or drag places instances of the
picked prefab on the ground plane and the gizmo is hidden. See
[Stamping a prefab](editor.md#stamping-a-prefab).

## The gizmo

| Key | Mode |
| --- | --- |
| W | Move |
| E | Rotate |
| R | Scale |
| X | Switch between global and local axes |

The toolbar has the same buttons and shows the mode. Hold Ctrl (Cmd) to snap:
0.5 m when moving, 15 degrees when rotating and 0.1 when scaling. A drag
changes the entity's local `Transform3D` through its parent, and only the part
the mode changes. A drag is one undo step. Nothing can be edited while the
game runs.

The gizmo sits on the entity selected last. The other selected entities move
by the same amount, turn around the gizmo, or scale by the same factor in
place.

Hold Alt (Option) while dragging a handle to duplicate the selection and move
the copies. The entities stay where they were, and the whole drag is one undo
step. Alt and a left drag anywhere else in the view orbits.

## Overlays

The view draws:

- an XZ grid that fades with distance, switched with Grid;
- light icons with the sun's direction, a point light's range and a spot
  light's cones;
- camera frusta, and the boxes of fog volumes and decals;
- collider wireframes, switched with Outlines;
- the box of each selected entity and the hovered object.

Dragging a scene file from Assets into the view puts it on the surface under
the cursor, else on y = 0.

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
