# UI

`enginex.ui` places HUD and menu elements on the canvas and draws them. An
element is an entity with a `UiNode`, which places it, and any of `Panel`,
`Image` and `Label`, which draw it. A `Container` places the elements under it
in a column, a row or a grid, and a `Button` takes the focus and sends an event
when it is pressed. They are scene components, so a scene file holds a HUD or a
menu with no game code, and the editor's Inspector edits them.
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
the size of what the entity holds: the lines of its `Label`, the region of its
`Image` or the children its `Container` places. A label with no size is as
wide as its longest line. `fill` names the axes on which the element takes all
the room it is given instead: `.width`, `.height` or `.both`. Under a plain
element that room is the parent's width or height, so an element with
`fill = .both` covers its parent, or the whole canvas, as a dimmed backdrop
does.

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
  lines, `.top`, `.center` or `.bottom`. With `wrap` the lines also break
  between words to fit the element's width, which comes from `size`, `fill`
  or a container; a label whose width comes from its text has nothing to wrap
  to. A word longer than the width keeps a line of its own and runs past the
  element. The glyphs come from `enginex.text`, as [Text](text.md) describes.

`Panel.filter` and `Image.filter` read the texture as `Sprite2D.filter` does:
`.nearest` for sharp pixel art, `.linear` for smooth scaling.

## Containers

A `Container` places the elements whose `ChildOf` names it, in scene order,
inside its rectangle less its `padding`. Their `anchor` and `offset` are not
used, and a child that is not `visible` takes no room.

- `arrange = .column` puts them one under another, `spacing` units apart.
- `arrange = .row` puts them one beside another.
- `arrange = .grid` puts them in rows of `columns` cells. Every cell is as
  wide as the widest child, or as a share of the container's width when the
  container has one. Each row is as high as its highest child.

A child takes its `size`, or the size of what it holds. With `fill` on the
main axis of a column or a row, the child takes a share of the room the other
children leave, split evenly between the children that fill. With `fill` on
the other axis it takes the whole inside of the container. In a grid, `fill`
fills the child's cell. `child_align` places a child that does not fill:
`.start`, `.center` or `.end` across the column or the row, or in its cell. A
container with a `size` of 0 on an axis is as large as its children and its
padding.

## Buttons and focus

A `Button` on an element makes it a button, and `name` names it. One button at
a time has the focus, `e.ui.Focus.of(world).entity`:

- The mouse gives the focus to the button it moves over, read through the
  canvas mapping of the view policy, so it hits what the player sees. In the
  editor it reads the mouse in the Game view.
- The input actions of `e.ui.Navigation.of(world)`, `up`, `down`, `left` and
  `right` by default, move the focus to the nearest button in that direction.
  When no button has the focus, the first press of one gives it to the first
  button. A game names its own actions by changing the names.
- The `accept` action, or a click on a button, presses it. A pressed button
  sends an `e.ui.Pressed` event, which names the button, into
  `e.ecs.Events(e.ui.Pressed)`.

The actions are found by name in `e.input.Actions`, the action maps of the
game, so `project.zon` binds them to keys and gamepad buttons as it binds any
action. See [Input](input.md#actions-by-name).

A button with `disabled = true` takes no focus and is not pressed. Each
button has a look for each state, `normal_look`, `focused_look`,
`pressed_look` and `disabled_look`. A look gives the entity's `Panel` its
`color` and `border_color`, and its `Label` its colour. A button shows
`pressed_look` while the mouse button is held on it and for a moment after the
accept action pressed it. `e.ui.Focus.of(world).set(entity)` gives a button
the focus from code, as a pause menu does with its first button. The system
that moves the focus is in the `.ui` set, so a menu works while the game is
paused.

```zig
{{#include ../../snippets/ui_menu.scene}}
```

A game reads the presses with a cursor of its own:

```zig
{{#include ../../snippets/ui.zig:menu}}
```

There is no clipping: a child larger than its container draws past it.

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
have file pickers, and `UiNode.layer` lists the layers of the graph.
`Container.columns` shows only for a grid, and the four looks of a `Button`
sit under a closed Looks header. The Game
view lays out the UI for its own size and shows it. The Scene view draws no
screen-space layer, so it shows no UI, and elements are not moved with the
mouse there.

The `examples/hud/` example has a HUD of a coin counter, a title, a hint and a
framed pause menu with a button that resumes and one that quits. Its rendered
check measures the elements at three window sizes with each scale mode, and a
menu of buttons, a row, a grid and a wrapped label at three window sizes.
