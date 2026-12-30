# Audio

`enginex.audio` mixes WAV, MP3 and OGG Vorbis sounds and streams on three buses: `music`,
`ambience` and `sfx`. The runner owns the `audio.Mixer` of a run, and a game
gets it as `ctx.audio`. Its asset files are `ctx.assets.files`.

```zig
{{#include ../../snippets/audio.zig:play}}
```

- `Sound.load` decodes a `.wav`, `.mp3` or `.ogg` file whole. A WAV may be
  8, 16, 24 or 32-bit integer or 32 or 64-bit float, and every file has one or
  two channels. `StreamData.load` opens a file that a stream decodes in chunks
  as it plays. Both return an error that says why a file did not load:
  `FileNotFound`, `UnsupportedFormat`, `UnsupportedWavEncoding`,
  `UnsupportedChannels` or `Corrupt`.
- A file plays at its own sample rate. The mixer runs at the rate of the audio
  device, `mixer.sample_rate`, and resamples each sound and stream to it by
  linear interpolation, so a 22.05 kHz or 48 kHz file keeps its speed and
  pitch.
- A stream opens a WAV or an MP3 once and reads it a chunk at a time through
  the asset store's `readAt`, so it never holds the file. It closes the file
  when the voice ends. An OGG holds its compressed file while it plays.
- `play` takes `volume_db`, `pitch`, `pan`, `loop`, `bus` and `effects`, and
  plays on `sfx` by default. `stream` takes `volume_db`, `pitch`, `pan`, `loop`,
  `bus` and `effects`, and loops on `music` by default.
- `play` and `stream` return a `Handle`, or null when every voice is busy. The
  mixer has 12 voices for sounds and 8 for streams.
- `stop`, `isPlaying`, `setVolumeDb`, `setPitch`, `setPan`, `fadeTo` and
  `fadeOut` take the handle. `fadeOut` fades to silence over the given seconds,
  then ends the voice.

## Changing a voice while it plays

`setPitch`, `setPan` and `setVolumeDb` change a voice that is already playing,
a sound or a stream, so a game never restarts a sound to change it. A fishing
reel keeps one looping click and follows the line:

```zig
{{#include ../../snippets/audio.zig:controls}}
```

- Pitch is a speed factor: 1 is the file's own, 2 is an octave up and twice as
  fast, 0.5 an octave down. It is kept between 0.01 and 16.
- Pan runs from -1, all left, through 0, centre, to 1, all right. The side the
  sound moves away from falls to silence and the other keeps its level, so a
  centred sound is unchanged, a mono sound goes to one side and a stereo sound
  is balanced.
- Each change reaches its value over `audio.control_ramp_ms`, 20 milliseconds,
  in a straight line, so it makes no click. A fade from `fadeTo` and `fadeOut`
  moves through the same ramp.
- A handle whose voice ended, or `Handle.none`, does nothing, and neither does
  a handle whose slot another sound has taken.

A game keeps the handle and passes it to everything else. Two systems that
both stream get two voices. A handle whose voice ended does nothing, even when
another sound has taken the voice since.

A mixer without an audio device, under `--headless` or with
`Options.audio = false`, still starts and ends voices, and `activeVoices()`
and `activeStreams()` report them. `mixer.open(.{ .on = true, .device = false
})` decodes and mixes with no device, and the caller pulls the samples with
`mix`.

## Buses and effects

Every voice belongs to one bus, and the three buses feed the master output.
The master output has no settings of its own. A voice runs its sound through
its own chain of effects, then adds it to its bus. The bus takes its volume,
runs the sum through the bus's chain and passes it to the master output.

A chain holds up to four effects, `audio.max_effects`, in order. An
`audio.Effect` is one of these:

| Effect        | What it does                                                        |
| ------------- | ------------------------------------------------------------------- |
| `.none`       | Passes the sound on unchanged.                                      |
| `.reverb`     | A room: `room`, `damping`, `wet` and `dry`.                         |
| `.compressor` | Turns loud parts down: `threshold_db`, `ratio`, `attack_ms`, `release_ms`. |
| `.custom`     | An effect type the game registered, with its parameters.            |

Each effect has an `on` field, so an effect can be switched off and keep its
place. A game sets the volume and the chain of each bus on the mixer:

```zig
{{#include ../../snippets/audio.zig:buses}}
```

`setBusEffects` keeps the state of an effect that stays in its place with the
same kind, so a game can call it every tick to move a parameter without any
allocation. Courier does this to make the sfx reverb grow as the player goes
down the mine. An effect that changes kind gets new state, which the game
thread allocates. The mix itself never allocates.

A bus has no chain until the game sets one. Bus chains belong to the mixer,
not to a scene, so they last across scene changes and reloads.

## One-shot sounds with effects

`play` and `stream` take an `effects` list of their own. The voice runs it
before its bus:

```zig
{{#include ../../snippets/audio.zig:one_shot}}
```

The mixer copies the effects when the voice starts. Each voice has its own
reverb state. The game thread frees that state once the voice ends, in
`stop` or in the next `advance`. A voice whose chain has a reverb or a custom
effect plays on after its sound ends, until its output has been silent for
longer than the effects can stay quiet, and `isPlaying` stays true until then.
A reverb's time is its longest delay and a custom effect's is its `tailFrames`. `stop` ends the voice and its tail at once.

## A sound by its file name

`audio.Mixer.playOnce` plays a file once through the mixer of a world, with no
`Sound` to load and no `AudioSource` to hold it:

```zig
{{#include ../../snippets/audio.zig:play_once}}
```

A file over `stream_threshold_bytes` streams. With `.at`, the listener hears
the sound from where that entity is, as [Positional sound](#positional-sound)
describes, with `.min_distance`, `.max_distance` and `.rolloff` to set the
distances. The level and the pan are worked out when the sound starts and stay
as they are, so the sound plays on when the entity is destroyed. The call
returns the `Handle` of the voice, or an error:

| Error | Why |
| --- | --- |
| `NotInstalled` | The world has no mixer or no assets. The runner installs both in the world it makes. |
| `NotLoaded` | The file is missing or the mixer cannot read it. |
| `NoVoice` | Every voice is busy. |

The `.play_sound` action of a [rule](behaviour.md#actions) plays its sound
this way.

## Audio in a scene

An `AudioSource` component plays a sound or a stream from a scene file. The
size of the file decides which: a file over `audio.stream_threshold_bytes`, 1 MiB, streams and a smaller one plays as a sound. A
source that is not `positional` is heard the same everywhere. Its `mixer.effects`
is its chain: four slots, each an `Effect`, run before the bus.

```zig
{{#include ../../snippets/project/scenes/cave.scene}}
```

The [components reference](../reference/components.md#audiosource) lists its
fields with their types and defaults.

`asset`, `loop` and `bus` apply when the voice starts. `volume_db`, `pitch`,
`pan`, the distances and the parameters of the chain apply in the same tick
while the sound plays, through the same ramp as the handle's setters. The
system runs in `.post_update`, in the set `.view`, after the transforms and the
cameras.

The source keeps its own state for its effects: the system makes it on the
first tick and frees it with the component. Playing the source again uses the
same state. Changing an effect's kind in a slot makes new state for that slot
on the next tick.

A game starts or stops a source with its `playing` field, which is not saved.
`source.playing = true` plays, again if a sound ended, and `false` stops. The
field works from code, from a tween and from the editor alike, and the voice
handle stays inside the component. Destroying the entity or removing the
component stops the voice.

The runner installs the system that plays `AudioSource` components. A game
that makes its own world calls `ctx.audio.install(&world)`. Courier's ambient
loops are `AudioSource` components in its `outpost` and `mine` scenes, and its
music crossfades in code, with handles.

### In the editor

Add an `AudioSource` with **Add component** in the Inspector. Open
`mixer.effects` to see its four slots. Each slot has a list of the effect
kinds, and the parameters of the chosen kind below it. A `custom` slot has a
second list with the effect types the game registered, then that type's
fields. An edit is saved with the scene and can be undone like any other.

## Positional sound

A source with `positional = true` is heard from where its entity is. Surf
sounds from the beach and a splash from the float:

```zig
{{#include ../../snippets/project/scenes/beach.scene}}
```

Each tick the system measures the source's distance from the listener and
sets the voice's level and pan through `setVolumeDb` and `setPan`. The 20 ms
ramp of those setters means a moving source makes no click.

- The listener is the entity with an `AudioListener` component. A listener with
  a `Transform2D` hears the sources that have a `Transform2D`, and one with a
  `Transform3D` hears the sources that have a `Transform3D`.
- Without an `AudioListener` of the kind, the live camera listens: output 0 of
  the 2D camera brain, or the 3D camera brain. The sound follows the camera as
  it moves and blends.
- With two or more listeners of one kind, the one with the lowest entity index
  listens. The world's reports get one line about it, which the runner prints.
- A source plays at full level up to `min_distance` and is silent from
  `max_distance` on. The distances are in metres in 3D and in world pixels in
  2D. A distance left null takes the default of the source's kind, in the
  table below.
- `rolloff` sets how the level falls between the two distances. The table
  below gives both laws.
- Pan is the source's distance along the listener's right divided by its
  distance. A 3D listener's right is +x turned by its rotation. A 2D listener
  pans along world x. A source nearer than `min_distance` pans towards the
  centre, so a sound that passes through the listener does not jump from one
  side to the other.
- The source's own `volume_db` and `pan` add to what its place gives.
- A stereo source keeps both channels, and pan balances them as `setPan` does.
- A source beyond `max_distance` is silent and its voice keeps playing, so a
  loop is at the right place when the listener comes back.
- A positional source with no transform, or with no listener and no live
  camera of its kind, plays as a source that is not positional.

The engine does not shift the pitch of a moving source.

| Kind | Default `min_distance`  | Default `max_distance`  | Constant                |
| ---- | ----------------------- | ----------------------- | ----------------------- |
| 3D   | 1 metre                 | 50 metres               | `audio.distances_3d`    |
| 2D   | 128 pixels              | 1280 pixels             | `audio.distances_2d`    |

1280 pixels is the width of the default canvas. A 2D source at the edge of that
canvas, 640 pixels from its centre, plays at about -19 dB with `.inverse`. The
2D defaults are fixed numbers, not read from the canvas, so a sound is as loud
in a headless run as in a window. A game with a larger world or a zoomed
camera sets the distances on its sources.

| Rolloff    | Level at distance `d`                                  |
| ---------- | ------------------------------------------------------ |
| `.inverse` | `(min / d - min / max) / (1 - min / max)`, the default |
| `.linear`  | `1 - (d - min) / (max - min)`                          |

`.inverse` falls as `min / d`, the way sound falls in the open. It is lowered
and scaled so it reaches silence at `max_distance`.

## Custom effects

A custom effect is a struct with a `process` function. `process` changes a
block of interleaved samples in place and is told the channel count, always 2,
and the mixer's sample rate, so an effect that depends on time stays in tune on
any device. A block is at most 1024 frames:

```zig
{{#include ../../snippets/audio.zig:custom}}
```

`Tremolo` moves the level up and down `rate_hz` times a second. With `depth`
0 the sound passes unchanged. With 1 the level falls to silence once per
cycle.

An effect that goes on sounding after its input falls silent, as an echo does,
also declares how long it can stay quiet. Its optional `tailFrames` returns the
most frames of silence before it sounds again, and a voice lives until its
output has been silent that long. Without `tailFrames` an effect gets one block,
1024 frames:

```zig
{{#include ../../snippets/audio.zig:tail}}
```

`Slapback` repeats the sound once, `seconds` later at `level`, so its tail is
the delay. The first echo of a short sound comes after the voice's sound has
ended, and the voice stays alive until it has played.

- Its fields are its parameters. Scene files save them and the Inspector
  shows them, with `scene_hints` as for a component.
- Fields in `scene_skip` are the effect's state between blocks. Every voice
  and every bus that runs the effect has its own copy of the struct.
- `audio.registerEffect(T)` makes the type known by name, its `scene_name` or
  its short type name. Register it in the game's `install`, before a scene
  that names it loads. A scene that names a type nobody registered fails to
  load and says so.
- `audio.Effect.of(T, &params)` makes a `.custom` effect and registers `T`.
  `play`, `stream` and `setBusEffects` copy its parameters before they
  return, so `params` can be a local value.
- `source.setEffect(.{ .slot = i, .effect = e })` puts an effect in a slot of
  an `AudioSource` from code. It copies a custom effect's parameters into
  memory the source owns and frees with it. Setting new parameters for the
  same type in the same slot allocates nothing. A custom effect from
  `Effect.of` assigned to `mixer.effects` directly stops the game with a
  panic on the next tick that names `setEffect`.

The mixer calls `process` once per block for each voice or bus that runs the
effect, on the audio thread, under the mixer's lock. It must not allocate.
