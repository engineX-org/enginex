# Audio

`enginex.audio` mixes WAV sounds and MP3 streams on three buses: `music`,
`ambience` and `sfx`. The runner owns the `audio.Mixer` of a run, and a game
gets it as `ctx.audio`. Its asset files are `ctx.assets.files`.

```zig
{{#include ../../snippets/audio.zig:play}}
```

- `Sound.load` reads a 16-bit `.wav` file. `StreamData.load` reads an `.mp3`
  file, which a stream decodes as it plays. Both return null when the file
  cannot be read.
- `play` takes `volume_db`, `pitch`, `loop`, `bus` and `effects`, and plays on
  `sfx` by default. `stream` takes `volume_db`, `loop`, `bus` and `effects`,
  and loops on `music` by default.
- `play` and `stream` return a `Handle`, or null when every voice is busy. The
  mixer has 12 voices for sounds and 8 for streams.
- `stop`, `isPlaying`, `setVolumeDb`, `fadeTo` and `fadeOut` take the handle.
  `fadeOut` fades to silence over the given seconds, then ends the voice.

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
effect plays on after its sound ends, until its tail falls silent, and
`isPlaying` stays true until then. `stop` ends the voice and its tail at once.

## Audio in a scene

An `AudioSource` component plays a sound or a stream from a scene file. The
file name decides which: an `.mp3` streams and a `.wav` plays as a sound. It
has no position, so the sound is heard the same everywhere. Its `mixer.effects`
is its chain: four slots, each an `Effect`, run before the bus.

```zig
{{#include ../../snippets/project/scenes/cave.scene}}
```

The [components reference](../reference/components.md#audiosource) lists its
fields with their types and defaults.

`asset`, `loop` and `bus` apply when the voice starts. `volume_db` and the
parameters of the chain apply on the next tick while the sound plays.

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

## Custom effects

A custom effect is a struct with a `process` function. `process` changes a
block of interleaved samples in place. A block is at most 1024 frames of 2
channels:

```zig
{{#include ../../snippets/audio.zig:custom}}
```

`Tremolo` moves the level up and down `rate_hz` times a second. With `depth`
0 the sound passes unchanged. With 1 the level falls to silence once per
cycle.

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
