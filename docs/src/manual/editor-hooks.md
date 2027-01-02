# Editor hooks

The editor works with any game that the runner runs. A game whose
`project.zon` names a `.start_scene` needs nothing more: the runner owns the world and the scene and
hands them to the editor. Optional methods on the game type let it tell the
editor more about its own components.

## Methods a game may have

Each method is optional. On a game that the runner hosts, the `editor*`
methods other than `editorScript` take the run's `ctx` after the game:

```zig
{{#include ../../snippets/editor-hooks.zig:tier1}}
```

| Method | What it does |
| --- | --- |
| `editorFinalize(g, ctx, e) editor.Rebuild` | Runs after an edit of entity `e`. `.scene` asks for a rebuild when the edit changes what other entities derive from, such as Courier's solids, zones and spawn points. The editor rebuilds once the edit ends, not on every frame of a drag. |
| `editorPlay(g, ctx)` | Runs after Play rebuilt the scene, for instance to skip a title screen. |
| `editorShapes(g, ctx, e, out)` | Outlines of `e` to draw and to pick by, added to the rectangle the editor gives a `Sprite2D`, `Mesh2D`, `Skeleton2D` or `TileMap2D` and to the shape of a `Collider2D`: areas, markers and what the game draws itself. An entity with no outline shows as a cross at its `Transform2D`. |
| `editorShapesIn(g, ctx, world, e, out)` | The same for an entity of another world, the context preview's. |
| `editorData(g, ctx) []const scene.DataSet` | The [data files](data-files.md) the Inspector edits. |
| `editorDataChanged(g, ctx, set, path) editor.Rebuild` | Runs after an edit of a data file. |
| `editorOverlay(g, ctx, world)` | Runs once per frame while the Scene view is visible. What it draws with `debug.of(world)` shows in the Scene view only, as [Debug drawing](debug-drawing.md) describes. |
| `editorContextPrepare`, `editorContextDraw`, `editorContextFree` | Draw the context preview, below. |
| `configureEditor(o, flags)` | Sets the `editor.Options` before the game exists. |
| `editorScript(g) ?editor.ScriptHook` | The hook of a scripted session, below. |

`configureEditor` sets fields of `e.editor.Options`, the editor's options:

| Field | Meaning |
| --- | --- |
| `scene_path` | The scene file, relative to the source folder. The runner sets it from the start scene of `project.zon`. |
| `source_dir` | The folder of the scene and prefab files: the project folder the build recorded. |
| `new_entity_components` | The components, by name, that a new empty entity starts with. `.{"Transform3D"}` for a 3D game. |
| `grid` | The snap step in world units. In a 2D scene it is also the space between the grid lines. In a 3D scene the gizmo moves by it and a stamp cell is rounded to it. Null, the default, is 16 in a 2D scene and 0.5 in a 3D one. |
| `world_layer` | The render graph layer the game's world is drawn into. The context preview joins it. |
| `script`, `script3` | A scripted session. |

`Options.editor` of the runner sets `new_entity_components`, `grid` and
`world_layer` too.

The editor moves, parents and places entities through the engine's
`Transform2D`, `Transform3D` and `ChildOf`. It finds them in the registry by
type, so an alias is fine. A game that registers none of them can still edit
fields, but has no moving, no parenting and no context placement.

## A game that owns its world

A game whose `project.zon` names no `.start_scene` makes its own world, and is its own editor
host. It has these four methods, without `ctx`, and the optional methods above
without `ctx` too:

```zig
{{#include ../../snippets/editor-hooks.zig:tier2}}
```

- `editorReload` must tear the world down and build it again from `bytes`,
  reading the prefab files again, since the editor writes them. A game that
  keeps its `Prefabs` across a reload gets them refreshed by the editor first.
  Every later load must read `bytes` instead of the file.
- `editorReload` may tick the world it builds with `world.update`. Give the
  world the run's link, `.link = &ctx.run.link`. The editor sets
  `ctx.run.link.editing` before each rebuild, so `world.editing()` is true
  in that tick in edit mode and false in the rebuild that starts Play. A
  camera rig then writes its camera's transform only when Play starts.
- `editorFiles` is required, and a host without it does not compile. It
  returns a `scene.Source` the game owns, `scene.Source.none` until the editor
  sets it. The editor points it at the files it serves from memory: a prefab
  it wrote where the game does not read, or the old text of a prefab while an
  undo went back past its save. The game reads the slot ahead of its own
  source in every `Prefabs` it builds. The editor prints an error in its
  console when a file it serves does not read back through the game's
  `Prefabs`.
- A game that reads through `ctx.source` returns `ctx.editor_files`.
- `editorHost(g) editor.Host` hands over a host made by
  `editor.Host.from(T, &value)` for another type `T`. Courier does this.

`configureEditor` sets `scene_path` for such a game. Without it, the editor
has no scene to edit.

## Driving the editor from code

The editor's commands are methods of its document, `editor.Doc`, which has no
interface code. A test or a script drives it without a window:

```zig
{{#include ../../snippets/editor-hooks.zig:commands}}
```

A command takes the scene ids it acts on as a slice, so the same call serves
one entity and a selection: `doc.selection.items` is the editor's selection.
`doc.reparent` with `.keep = .world`, the default, keeps each entity where it
is in the world, and `.local` keeps its local transform. A null parent moves
it to the top level, or to the root in a prefab tab. `zig build test-editor`
runs the editor's own tests this way.

## Scripted sessions

A scripted session takes pictures or runs a smoke test. `configureEditor` sets
`o.script = .from_game`, and the editor then takes the hook from
`editorScript` once the game exists. It calls the hook's `step` once per
frame, with the frame number from 0:

```zig
{{#include ../../snippets/editor-hooks.zig:script}}
```

`o.script = .{ .hook = h }` gives a hook that does not need the game.
`e.editor.Session` has, among others, `select`, `selectAndFrame`, `idNamed`,
`screenshot`, `openTab`, `switchTab`, `scrollInspectorTo`, `setContext`,
`openRowMenu`, `selectGraphTarget`, `selectGraphPass`, `setMaterialParam`,
`hideGraphPanel`, `quit` and the document through `session.doc()`.
`mouse`, `wheel`, `key` and `text` send window events: a mouse button pressed
or let go at a pixel of the window, wheel steps, a key with its modifiers, and
typed characters. They go to the editor or the running game as the events of
the window do, see
[The keyboard while the game plays](editor.md#the-keyboard-while-the-game-plays).
`focusedWidget` tells whether the keyboard focus of the editor moved. The
Render Graph panel starts floating in a scripted session, so a script that
photographs other panels calls `hideGraphPanel` first. Courier's script is
`examples/courier/editor_script.zig` in the engine repository.

## Inspector hints

`scene_hints` on a component or a data type tells the Inspector how to show
each field:

| Hint | What it does |
| --- | --- |
| `.min`, `.max`, `.step` | The range and step of a number field. |
| `.asset = .texture` | A string field that names a file below the asset root: `.texture`, `.sound`, `.font`, `.data`, `.panorama` or `.other`. The `...` button lists the files of that kind. A name with no file shows in red. |
| `.asset = .scene` | A string field that names a scene or a prefab below the source folder. The `...` button lists them with their pictures. |
| `.ext = .{ ".glb", ".gltf" }` | With `asset`: the picker lists only files with these endings, and the Inspector marks another name. |
| `.when = .{ .kind = .{.rock} }` | Shows the field only while a sibling enum or bool has one of these values. [Data files](data-files.md) has an example. |
| `.hidden = true` | The field is saved and loaded but not listed. |
| `.pick = ...` | The value comes from a list, below. |
| `.reported = true` | With `pick`: the component's `sceneNotes` says when the value is wrong, so the Inspector adds no line of its own. |
| `.bits = "light2d"` | An integer that is a set of bits, shown as a checkbox per bit. |
| `.layers_of = "Collider3D"` | An integer that is a set of collision layers, shown as a checkbox per layer of the collider type registered under that name. |

The hint of a list field is the hint of its elements, and a struct inside a
list keeps its own hints. A tagged union gives its variants' values hints in
its own `scene_hints`, named by variant: `NavAgent2D.Goal` has
`.entity = .{ .pick = .{ .entity_with = .{ .component = Transform2D } } }`. A
hint that names a field the struct does not have is a compile error.

### Fields picked from a list

A field with a `pick` hint shows a list with a filter instead of a text box.
It still takes a typed value, and the Inspector adds a red line under the
component when the value is not in the list. Each kind names the sibling
fields it reads:

| Pick | Lists |
| --- | --- |
| `.layer` | A layer of the render graph. |
| `.{ .render_pass = .{ .effect = "builtin:composite" } }` | A pass that runs the effect. |
| `.{ .joint = .{ .model_of = "target" } }` | A joint of the model of the entity in the sibling `target`. `.{ .joint = .{} }` is the entity's own model. |
| `.{ .clip = .{ .set = "sheet", .from = .{"sheet"} } }` | A clip of a clip set, which reads the siblings in `from`. With `.variant_of = "clip"`, the variants of the clip that sibling names. |
| `.{ .entity_with = .{ .component = Transform2D } }` | An entity with that component. `.named_by = "path"` takes the component from the start of a sibling string. |
| `.output` | An output of the camera brain. |
| `.{ .collision_layer = .{ .collider = "Collider2D" } }` | A layer of the collider type registered under that name: a tag of the layer enum the game made the type with. With `.none = true` the list starts with None, which gives the empty name, for a field whose empty value means no collider. |
| `.{ .field_path = .{ .target = "target", .value = "to" } }` | An animatable field of the entity in `target`. Picking one writes the field's value into the sibling `value`. |

The engine's clip sets are `"model"` for an `Animator3D`, `"skel2d"` and
`"sheet"`. The module that owns the values lists them. It registers a function
in the pick table of the world in its `install`. The function gets the struct
that holds the field, and its bytes:

```zig
{{#include ../../snippets/editor-hooks.zig:pick}}
```

`.listed` means the list is every value the runtime takes now. `.unknown`
means the source of the list is not there, such as a model that is not loaded,
and then the Inspector judges no value. `out.put(choice)` adds a
`scene.Choice` with a dimmed detail, a group heading, or a sibling value that
is written in the same undo step.

A `Tween` uses all of this. `target` lists the entities that have a
component, or the component that `path` names. `path` lists the animatable
fields of the target's components with their kinds. Picking a path sets `to`
to the field's current value, and the kind list of `to` offers only what the
field takes. The lines under the component say which field the path names, or
why the tween will not run. A tween that fails at run time puts the same text
in the `name` of its `tween_failed` event.

### Bits

A field with a `bits` hint is a row of checkboxes. The game names the bits of
a group when it builds its world, as `nameBits` above does. Bits without a
name show their number.

| Group | Fields |
| --- | --- |
| `lights2d.light_bits` | A light's `light_mask`, and the `light_layers` of sprites, meshes, skeletons and emitters |
| `lights2d.shadow_bits` | A light's `shadow_mask`, and an occluder's `shadow_layers` |
| `render3d.mesh_bits` | A mesh's `layers`, and a decal's `mask` |
| `steering.agent_bits` | An agent's `layers` and `mask` |

A `Camera2D.mask` is named after the layers of the render graph.

A field with a `layers_of` hint is the same row of checkboxes, named by the
tags of the layer enum the game made the collider type with, read from the
scene registry. `ThirdPersonOrbit.collision_layers` has
`.layers_of = "Collider3D"`.

## Context preview

A scene or prefab tab can show the scene that instances its file, greyed out
behind it. Courier's `mine.scene` opens with `chapter1.scene` around it. The
toolbar's Context switch turns it on or off for all tabs, and a menu picks the
scene when several hold the file.

A tab opens with a context only when the file is placed in an open scene. That
is the scene of the tab it was opened from, or else the scene the editor was
started on. A file that only other scenes hold opens alone, with the Context
switch unticked. Ticking the switch shows the first scene of the menu.

The editor builds the preview for any game. It loads the context scene into a
world of its own, with the game's registry and prefab source, and never ticks
it. The instances of the edited file are left out, and the scene is placed so
the file sits where it does in the parent, with the instance's move, turn and
scale undone. The preview is not in the Hierarchy, cannot be picked and is
never saved.

A scene counts when it holds the file directly, with `.prefab = "<file>"`, or
through other files, up to 8 files deep. Opening `hero.scene`, which
`stage.scene` holds, which `chapter1.scene` holds, offers `chapter1.scene` too.
Files that name each other are walked once. The menu lists the editor's main
scene first when it qualifies, then the nearest scenes first. It labels an
indirect one with the files between, outermost first:
`scenes/chapter1.scene (via scenes/stage.scene)`. When the scene holds the
file more than once, the preview uses the
first, by the lowest scene id of the holder and then file order, and the
toolbar says `N instances, the first is shown`.

Only the Scene view shows the preview. In 2D its commands go into the canvas of
the world layer, marked `gfx.Canvas.context` and drawn behind the tab's own.
Their lights and shadow casters are marked `gfx.Light.context` and
`gfx.OccluderSegment.context`. The Game view and every frame without an editor
run the same canvas without them, so the Game view is the same with the switch
on and off. [The 3D editor](editor-3d.md) covers a 3D tab.

A 2D game decides what its context looks like through three optional hooks
about its own world data. A game that is its own host leaves out `ctx`:

```zig
{{#include ../../snippets/editor-hooks.zig:context}}
```

- `editorContextPrepare` sets up the game's state for the context world, as
  its spawn code would, and returns it.
- `editorContextDraw` draws the context world with the game's own renderers.
  `cv` is already set up with the tint, shift and z bias. `style.alpha` is how
  much of their light the game keeps for lights of the context, and
  `style.shift` how far the context is moved.
- `editorContextFree` frees the state.

A game that draws its own lights in the context adds them with
`lights2d.gatherWorld(.{ .gfx = ctx.gfx, .w = world, .alpha = alpha,
.context = true, .shift = ..., .dim = ... })`. Courier's `editorContextDraw`
runs the same drawing code as the real world against the context world:
terrain, props, enemies and NPCs in their first frame, lanterns, crystals,
planks and lights.

A game with none of the hooks gets what the editor knows of any game. Every
entity with a `GlobalTransform2D` shows the texture of its
[`Sprite2D`](2d/sprites.md), the outline of its `Collider2D` and the shapes
`editorShapesIn` gives, and an entity with none of them shows a marker. The engine draws no lights or terrain in
the preview, so a game that wants those implements `editorContextDraw`.

A `Sprite2D` with a `SpriteAnimator2D` shows the frame its animator starts on.
The editor sets it once when it builds the preview, from the sheets of the
game's `anim.Anim`, before `editorContextPrepare` runs. A game without
`anim.install` has no sheets, so its animated sprites show their whole texture
in the preview, as they do in the game.
