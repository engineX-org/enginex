# UI

`enginex.ui` places HUD and menu elements on the canvas and draws them. An
element is an entity with a `UiNode`, which places it, and any of `Panel`,
`Image` and `Label`, which draw it. They are scene components, so a scene file
holds a HUD with no game code, and the editor's Inspector edits them.
`e.installDefaults` installs the module with `e.ui.install`.

```zig
{{#include ../../snippets/ui_hud.scene}}
```

## The screen layer

Every element draws into the render graph layer its `UiNode.layer` names,
`hud` by default. The `enginex init` templates and the examples list a `hud`
layer in the `.layers` of their present pass. A present pass draws its layers
in screen space after its effect, so the UI covers the 2D world, the 3D scene
and the post effects, and the effect does not touch it. See
[Render graph](render-graph.md).

A screen-space layer measures in canvas units. Its top left is 0, 0 and its
bottom right is `ctx.canvasSize()`. The `.view` of `project.zon` fits the
canvas to the window, as [Text](text.md#canvas-units) describes. Its two scale
modes apply to the UI:

- `scale = .fractional` gives a canvas unit as many pixels as fill the window,
  so the UI grows with the window.
- `scale = .integer` gives a canvas unit a whole number of pixels, so a pixel
  art HUD keeps square pixels.

The UI lays out in each frame for the canvas of that frame, so elements follow
a resized window. The edges of each element are rounded to whole pixels, which
keeps the edges of a panel sharp at a fractional scale.

## Placing an element

`UiNode.anchor` names one of nine points: the corners, the middles of the
edges and the centre. That point of the element sits on the same point of the
parent's rectangle, moved by `offset` in canvas units, y down. A
`bottom_right` element with an offset of -16, -16 has its bottom right corner
16 units in from the bottom right corner of its parent.

`size` is the width and height in canvas units. A size of 0 on an axis takes
the size of what the entity draws: the lines of its `Label` or the region of
its `Image`. A label with no size is as wide as its longest line.

An element whose `ChildOf` names another element is placed in that element's
rectangle. Any other element is placed in the canvas. `visible = false` hides
an element and every element under it. A `Panel`, `Image` or `Label` on an
entity without a `UiNode` is placed as a `UiNode` with its defaults, at the top
left of its parent.

Parents draw before their children. Elements with one parent draw in scene
order: by scene id, then the entities without one in the order they were
made. On one entity the `Panel` draws first, then the `Image`, then the
`Label`, so one entity can be a framed box with an icon or a text.

## Elements

- `Panel` fills the element with `color`. `border` draws a border of that many
  canvas units inside the edge, in `border_color`. With a `texture` it draws
  the texture tinted by `color`, cut in nine by `slice`: the corners keep their
  size, one texel to one canvas unit, the edges stretch along their length and
  the middle stretches both ways.
- `Image` stretches the `region` of its `texture` over the element and
  multiplies it by `color`. A region with no area is the whole texture.
- `Label` draws `text` with a `font` file, a `size` in canvas units, a
  `color` and an optional outline. Lines split at `\n`. `halign` aligns each
  line, `.left`, `.center` or `.right`, and `valign` places the block of
  lines, `.top`, `.center` or `.bottom`. The text is not wrapped: a long line
  runs past the element. The glyphs come from `enginex.text`, as
  [Text](text.md) describes.

`Panel.filter` and `Image.filter` read the texture as `Sprite2D.filter` does:
`.nearest` for sharp pixel art, `.linear` for smooth scaling.

## Changing the UI from code

Code changes an element by writing its components. `e.ui.Label.setText(world,
entity, text)` gives a label a copy of `text`, and `e.ui.Label.print(world,
entity, fmt, args)` formats one. The world keeps the copy until the text
changes again or the entity goes, so the text can come from a buffer the game
reuses. A copy of the entity, made by a spawn, a prefab, a paste or a
duplicate, shows the same text until either label changes. A text that a scene
file gives a label needs no call:

```zig
{{#include ../../snippets/ui.zig:score}}
```

The layout and the drawing run in a render hook, not in a system, so a world
paused with `World.pause` still shows its UI. Put the systems that change the
UI in the `.ui` set: a pause stops the sets it names, and a game leaves `.ui`
out of them. See [Time, timers and pause](time.md).

`e.ui.Layout.of(world)` gives where the last frame drawn placed the elements:
`rect(entity)` is the element's rectangle in canvas units and
`textRect(entity)` the box of its label's lines. It is null before the first
frame.

## In the editor

The Inspector lists the fields of each element. `Label.font` and the textures
have file pickers, and `UiNode.layer` lists the layers of the graph. The Game
view lays out the UI for its own size and shows it. The Scene view draws no
screen-space layer, so it shows no UI, and elements are not moved with the
mouse there.

The `examples/hud/` example has a HUD of a coin counter, a title, a hint and a
framed banner that shows while the game is paused. Its rendered check measures
the elements at three window sizes with each scale mode.
