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
- `play` takes `volume_db`, `pitch`, `loop` and `bus`, and plays on `sfx` by
  default. `stream` takes `volume_db`, `loop` and `bus`, and loops on `music`
  by default.
- `play` and `stream` return a `Handle`, or null when every voice is busy. The
  mixer has 12 voices for sounds and 8 for streams.
- `stop`, `isPlaying`, `setVolumeDb`, `fadeTo` and `fadeOut` take the handle.
  `fadeOut` fades to silence over the given seconds, then ends the voice.
- `setBusDb(bus, db)` sets the volume of a whole bus.
- Only the `sfx` bus goes through the reverb and the compressor.

A game keeps the handle and passes it to everything else. Two systems that
both stream get two voices. A handle whose voice ended does nothing, even when
another sound has taken the voice since.

A mixer without an audio device, under `--headless` or with
`Options.audio = false`, still starts and ends voices, and `activeVoices()`
and `activeStreams()` report them. `mixer.open(.{ .on = true, .device = false
})` decodes and mixes with no device, and the caller pulls the samples with
`mix`.

## Audio in a scene

An `AudioSource` component plays a sound or a stream from a scene file. The
file name decides which: an `.mp3` streams and a `.wav` plays as a sound. It
has no position, so the sound is heard the same everywhere.

```zig
{{#include ../../snippets/project/scenes/cave.scene}}
```

| Field | Default | Meaning |
| --- | --- | --- |
| `asset` | `""` | A `.wav` or `.mp3` file below the asset root. The editor lists such files. |
| `volume_db` | 0 | The voice's volume. A change applies on the next tick while it plays. |
| `loop` | `false` | Repeat until stopped. A sound that does not loop ends and sets `playing` to false. |
| `play_on_start` | `true` | Whether the entity starts playing on its first tick. |
| `bus` | `.sfx` | `music`, `ambience` or `sfx`. |

`asset`, `loop` and `bus` apply when the voice starts.

A game starts or stops a source with its `playing` field, which is not saved.
`source.playing = true` plays, again if a sound ended, and `false` stops. The
field works from code, from a tween and from the editor alike, and the voice
handle stays inside the component. Destroying the entity or removing the
component stops the voice.

The runner installs the system that plays `AudioSource` components. A game
that makes its own world calls `ctx.audio.install(&world)`. Courier's ambient
loops are `AudioSource` components in its `outpost` and `mine` scenes, and its
music crossfades in code, with handles.
