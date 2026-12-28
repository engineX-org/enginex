# Text

`enginex.text` draws TrueType text into a canvas, such as the HUD layer of the
[render graph](render-graph.md). Each glyph is a signed distance field in one
atlas that all fonts share, so text stays sharp at any size and gets outlines,
shadows and a heavier weight without another font file.

## Fonts

`ctx.assets.fonts.load(path)` reads a `.ttf` file below the asset root and
bakes its glyphs. A font loaded before comes back as it was. A `FontVar` is a
font with an `embolden` amount, which thickens the glyphs, and extra `spacing`
in pixels between them:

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

A `Style` is a font, a size in pixels, a colour, an outline and a drop shadow.
The outline draws when `outline_size` is above 0, and the shadow when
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
