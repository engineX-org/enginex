# Text

`enginex.text` draws TrueType text into a canvas, such as the HUD layer of the
[render graph](render-graph.md). Each glyph is a signed distance field in one
atlas that all fonts share, so text stays sharp at any size and gets outlines,
shadows and a heavier weight without another font file.

## Canvas units

A canvas measures positions and sizes in canvas units, not in pixels. At the
start of each frame the engine fits the canvas to the framebuffer. The
framebuffer is the window in pixels, or the fixed-size image that a lockstep
screenshot run or an offscreen run draws into. The `.view` of
[`project.zon`](project-settings.md), an `e.gfx.ViewPolicy`, says how:

```zig
{{#include ../../snippets/text_view.zon}}
```

- `base` is the canvas size at the shape it was made for, 1280 by 720 by
  default.
- `aspect = .expand`, the default, grows the canvas on the long side to fill
  a window of another shape. One side is `base` and the other is as long or
  longer.
- `aspect = .keep` keeps the canvas at `base` and shows black bars on two
  sides of a window of another shape.
- `scale = .fractional`, the default, gives a canvas unit as many pixels as
  fill the window. The scale is the smaller of the framebuffer width over the
  base width and its height over the base height.
- `scale = .integer` gives a canvas unit a whole number of pixels, the largest
  that fits, and centres the canvas with black bars around it. Pixel art drawn
  with nearest filtering then has pixels of one size. A window smaller than
  `base` scales by a fraction.

| Framebuffer in pixels | Policy | Pixels per unit | Canvas in units |
| --- | --- | --- | --- |
| 1600 x 900 | default | 1.25 | 1280 x 720 |
| 2560 x 1600 | default | 2 | 1280 x 800 |
| 1216 x 1024 | default | 0.95 | 1280 x 1077.9 |
| 800 x 800 | base 320 x 180, `keep` | 2.5 | 320 x 180, bars above and below |
| 800 x 800 | base 320 x 180, `expand` | 2.5 | 320 x 320 |
| 1000 x 700 | base 320 x 180, `keep`, `integer` | 3 | 320 x 180, bars on every side |
| 1000 x 700 | base 320 x 180, `expand`, `integer` | 3 | 333 x 233 |

`ctx.canvasSize()` is the canvas size of the frame. A screen-space layer, such
as the HUD, has 0, 0 at the top left of the canvas and `canvasSize()` at the
bottom right. `ctx.mouseCanvas()` is the canvas point under the mouse, below 0
or past `canvasSize()` on a bar. In the editor it is the point under the mouse
in the Game view. `ViewPolicy.fit` gives the pixel rectangle the
canvas fills in a window of a given size, and `ctx.gfx.view_policy` changes
the policy between frames, for a settings menu.

`ctx.gfx.windowSize()` is in pixels. On a high-density display a window of
1280 by 800 points is 2560 by 1600 pixels, and its default canvas is 1280 by
800 units. Lay out a HUD in `canvasSize()`. A layout scaled from
`windowSize()` applies the pixels per unit twice and runs off the screen on a
high-density window.

## Fonts

`ctx.assets.fonts.load(path)` reads a `.ttf` file below the asset root and
bakes its glyphs. A font loaded before comes back as it was. A `FontVar` is a
font with an `embolden` amount, which thickens the glyphs, and extra `spacing`
in canvas units between them:

```zig
{{#include ../../snippets/text.zig:hud}}
```

`load` bakes the code points 32 to 255 and the common typographic marks, such
as curly quotes, dashes and the ellipsis. Each glyph costs about 1 ms of CPU
at load, so `loadUpTo(path, 126)` bakes only ASCII for a font that needs no
more. A code point that was not baked, such as one above 255 or above the
`last` of `loadUpTo`, draws as the font's `?`. A baked code point that the
font has no glyph for draws the font's missing glyph, which is often an empty
box or nothing. A run with no graphics device,
such as `--headless` or a test, bakes nothing and draws nothing, and
`FontVar.measure` then gives half the size for each byte and
`text.lineHeight` gives the size.

## Drawing

A `Style` is a font, a size in canvas units, a colour, an outline and a drop
shadow. The outline draws when `outline_size` is above 0, and the shadow when
`shadow_color` is not transparent.

- `text.drawLine(cv, style, pos, s, max_chars)` draws one line with the top
  left of its box at `pos` and returns its width. `max_chars` stops after that
  many characters, for a typewriter effect.
- `text.label(.{ .cv, .st, .pos, .width, .al, .s })` draws lines split at
  `\n`, each aligned `.left`, `.center` or `.right` inside `width`, and returns
  the total height.
- `FontVar.measure(size, s)`, `text.lineHeight(font, size)` and
  `text.labelHeight(style, s)` give the size of text before it is drawn, to fit
  a panel behind it.

## Rich text

`text.rich` draws centred text, wrapped at word boundaries to `width`, with
`[i]` for the italic style and `[b]` for the bold style of a `RichStyles`. Any
other tag, such as `[/i]`, goes back to the normal style. `visible` limits the
characters drawn, and `text.richCharCount` counts the characters without the
tags, so a dialogue box can reveal a line over time. With `cv` null it only
measures and returns the height:

```zig
{{#include ../../snippets/text.zig:rich}}
```
