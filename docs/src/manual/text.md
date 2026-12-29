# Text

`enginex.text` draws TrueType text into a canvas, such as the HUD layer of the
[render graph](render-graph.md). Each glyph is a signed distance field in one
atlas that all fonts share, so text stays sharp at any size and gets outlines,
shadows and a heavier weight without another font file.

## Canvas units

A canvas measures positions and sizes in canvas units, not in pixels. At the
start of each frame the engine fits a base of 1280 by 720 units to the
framebuffer. The framebuffer is the window in pixels, or the fixed-size image
that a lockstep screenshot run or an offscreen run draws into. The scale, in
pixels per unit, is the smaller of the framebuffer width over 1280 and its
height over 720. The canvas is the framebuffer divided by that scale, so one
side is 1280 or 720 units and the other is as long or longer, at the shape of
the window. `ctx.gfx.view_w` and `ctx.gfx.view_h` hold the canvas size of the
frame. A screen-space layer, such as the HUD, has 0, 0 at the top left and
`view_w`, `view_h` at the bottom right.

| Framebuffer in pixels | Pixels per unit | Canvas in units |
| --- | --- | --- |
| 1280 x 720 | 1 | 1280 x 720 |
| 1600 x 900 | 1.25 | 1280 x 720 |
| 2560 x 1600 | 2 | 1280 x 800 |
| 1216 x 1024 | 0.95 | 1280 x 1077.9 |

`ctx.gfx.windowSize()` is in pixels. On a high-density display a window of
1280 by 800 points is 2560 by 1600 pixels, and its canvas is 1280 by 800
units. Lay out a HUD in `view_w` and `view_h`. A layout scaled from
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
`FontVar.measure` then gives half the size for each byte.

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
