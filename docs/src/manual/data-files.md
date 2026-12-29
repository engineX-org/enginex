# Data files

A data file holds one struct in a text file next to the scenes, such as the
look of a terrain. `scene.Store(T)` reads it through the same `scene.Source`
as scenes and prefabs, with the same reflection as components. The editor
shows its fields, with colours as pickers and texture paths with a thumbnail,
and writes it back in canonical form.

```zig
{{#include ../../snippets/data-files.zig:style}}
```

The file holds `.version`, then the fields that differ from the type's
defaults, one per line, in declaration order. A new field in the struct
therefore does not touch old files.

```zig
{{#include ../../snippets/project/styles/rock_mine.style}}
```

```zig
{{#include ../../snippets/data-files.zig:store}}
```

- `get` reads a file on first use and returns the same pointer after that.
  The pointer stays valid until `deinit`.
- A missing or wrong file is an error with the file, line and column in the
  `diag`. A field the struct does not have is an error that lists the fields
  it has.
- `reload` reads the file again over the live value, which keeps its address.
- `writeText` writes the canonical text of a value.

Courier keeps its terrain looks in `examples/courier/styles/` in the engine
repository.

## Fields that apply to one kind

The `when` hint shows a field in the Inspector only while a sibling enum or
bool field has one of the listed values. In the style above, `walkway` shows
only for `.plank` and `.timber`. A component works the same way, and a bool
sibling takes `.when = .{ .locked = .{true} }`. A field whose sibling is not an
enum or a bool is always shown. Hidden fields keep their values and stay in the
file. Only the panel changes.

## Editing data files in the editor

A game hands its stores to the editor with the `editorData` hook, as
`scene.DataSet` values made by `store.dataSet("style", ".style")`. The Assets
panel then lists the files that end in `.style`, and a double click opens one
in the Style panel. `editorDataChanged` runs after an edit and can ask for a
rebuild of the scene. [Editor hooks](editor-hooks.md) lists both.

A string field with the hint `.asset = .data`, such as Courier's
`Terrain.style`, gets an expandable Style section in the Inspector with the
style's fields. An edit there redraws at once, is one undo step and is written
by Ctrl+S next to the scene.

The animation module registers `.timeline`, `.animgraph` and `.anim2d` files
as data sets over the stores the runtime loads them from. The asset picker
lists them and the Inspector accepts them. They have no Style section, since
their tracks, states and clips are lists of structs.
