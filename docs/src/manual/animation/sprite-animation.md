# Sprite animation

A `SpriteAnimator2D` plays named clips of a `.anim2d` sheet file on the
`Sprite2D` of its entity. It sets the sprite's `region` and flips every tick,
so the normal map, the lights and the flips of [sprites](../2d/sprites.md) work
on every frame with no extra code. `anim.install` runs the animators:

```zig
{{#include ../../../snippets/sprite_animation.zig:install}}
```

A scene entity holds the sprite and its animator:

```zig
{{#include ../../../snippets/sprite_animation.scene:hero}}
```

The sheet file is a [data file](../data-files.md):

```zig
{{#include ../../../snippets/sprite_animation.anim2d}}
```

## Clips

- **Texture.** `.texture` is the path of the sheet image under the asset
  root. The editor draws the frames over it and offers the sheet to a
  `Sprite2D` with that texture. The animator does not read it: the frames play
  on the `texture` of the `Sprite2D`. A sheet with an `.atlas` leaves it out,
  and one with both is an error.
- **Frames.** A sheet has a `.grid`, whose frames are numbered row by row, a
  `.regions` list of rects in texels, or an `.atlas`. A clip lists its frames
  with `.frames`, as indices into that table. It can instead take a grid
  `.row`, with `.count` frames (default every column), or list atlas frames by
  `.names`. A clip's `.fps` defaults to the sheet's. In code, a
  `sprite_anim.Grid` gives the rect of a cell with `cellRect(index)` and the
  cell under a texel with `cellAt(texel)`. `fitCounts` gives the grid with the
  columns and rows that fit an image.
- **Modes.** `.loop`, `.once` and `.ping_pong`. Ping-pong over three frames
  plays 0 1 2 1 0 1 2, so each end shows once per pass. A `once` clip stops on
  its last frame, with `playing` false.
- **Time.** `time` is seconds into the clip and grows by `dt * speed` each
  tick. The frame shown is `floor(time * fps)` frames in, so 12 fps at 60 Hz
  changes frame on ticks 5, 10, 15 and so on, whatever the frame rate of the
  window. The animators step inside the `anim` step, after tweens and
  timelines, so a timeline can drive `speed` or `playing`.
- **Variants.** With `variant = "left"`, the clip `walk` plays as `walk_left`
  when the sheet has it, else as `walk`. A variant is a clip of its own: it can
  reuse the frames of its clip and set `flip_x`, and it has its own events.
  Changing `variant` while playing keeps `time`, so a turn does not restart the
  cycle.
- **Flips.** The sprite's `flip_x` is the clip's `flip_x` xor the animator's
  own, and the same for y.

## Events

Each frame entered raises `sprite_frame_event` for its event keys, with the
key's name in `name` and the frame's position in the clip in `tag`. It is once
per frame entered, not once per tick, and a frame that comes round again after
a loop wrap or a ping-pong turn raises its events again. When a tick crosses
several frames, for a clip faster than 60 fps, the events of the frames in
between are raised too, in order, all on that tick. The events of a clip's first
frame come on the first tick it plays.

A `once` clip raises `sprite_clip_done`, with the clip in `name`, on the tick
its last frame has been shown for its whole time. A sheet that fails to load
stops the animator with `sprite_failed` and the message, and logs the message
once, at the error level. The
[events](tweens-and-timelines.md#events) section says which systems see them.

## Code

```zig
{{#include ../../../snippets/sprite_animation.zig:play}}
```

`animator.play("hit")` restarts a clip, and does nothing for the clip that is
playing. `restart()` starts the current clip again. An empty `clip` plays the
first clip of the sheet. `anim.sprite_anim.pose(an, animator, sprite)` sets a
sprite to what an animator shows at its `time` without stepping it. It is for a
world that is only drawn, and for a game that picks the time itself with
`speed = 0`. `clip.frameAt(seconds)`, on a clip of a loaded sheet, is the
position in `clip.regions` of the frame shown that many seconds in.

`an.loadSheet(path)` reads and checks a file. No frames, a row outside the
grid, a frame index or an event past the end, a repeated name and a bad fps are
errors with the file and the clip.

## Atlases

`.atlas = ".enginex/hero.atlas"` names a data file with the packed image, a
pivot and the frames by name:
`.{ .version = 1, .image = ".enginex/hero.png", .pivot = .{ 0, 40 }, .frames =
.{ .{ .name = "idle_0", .rect = .{ 0, 0, 64, 96 } } } }`.
The animator sets the sprite's `texture` to the image and the region to the
frame. It sets the `pivot` to the clip's `.pivot` (texels from the centre of the
frame, like `Sprite2D.pivot`), else to the atlas's, else leaves the sprite's
own.

A folder of trimmed frame images becomes an atlas at build time. List it in
`GameOptions.sheets`:
`.{ .name = "hero", .frames = "assets/art/hero", .anchors =
"assets/art/hero/anchors.json" }`.
The build then runs `sheetpack`, which puts every frame in a cell of one size
with its anchor on the same point. `anchors.json` maps a frame name to `[x, y]`
pixels from its top left. A frame without an anchor is anchored at the middle
of its bottom edge. `sheetpack` writes `.enginex/hero.png` and
`.enginex/hero.atlas` in the project folder, and the atlas's `pivot` is the
anchor point, so one pivot lines up every frame.

The files are generated, so a project lists `.enginex/` in its `.gitignore`, as
the templates do. A run from the source tree reads them from the project
folder. The install step copies them to `assets/.enginex` for a run from
`zig-out`. Each atlas is also in `@import("game_files").files` as
`.enginex/<name>.atlas`, read from the step that makes it, so a compile never
needs the project folder to have it. A game embeds it from there and never names
a `.enginex/` path in `@embedFile`.

## Saving and the editor

A scene saves the animator's `sheet`, `clip`, `variant`, `playing`, `speed`,
flips, `time` and `begun`, not the frames. The sprite's `region` is saved as it
is on that tick and rewritten on the next one. A scene saved in the middle of a
run and loaded again continues with the same bits.

The [Sprite Sheet panel](../editor.md#sprite-sheet) of the editor makes and
edits a sheet file: the texture, the grid, the clips, their frames picked on
the image, and a preview. A clip renamed there is renamed with its variants,
and in the animators of the scene files that play them.

The Inspector lists the clips of the sheet under the component, the playing one
marked with `>`, or the reason the sheet or the clip is wrong. In edit mode the
Scene and Game views play the animators on a copy of their state, so the scene,
its undo history and the saved file never hold a preview frame. A `once` clip
starts again when it ends. The Game view runs the real animators while Play is
on.
