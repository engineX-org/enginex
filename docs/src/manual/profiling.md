# Profiling

F3 toggles the profiler overlay, which shows the CPU zones of the recent
frames and, where the platform has a GPU timer, the GPU time.
`-Dprofiler=false`, or `.profiler = false` in `GameOptions`, compiles the
profiler out, and every call then does nothing.

## Zones and counters

`enginex.profiler.zone("name")` times a block of code. `profiler.counter`
sets a value for the frame, and the last write wins. `profiler.add` sums into a
value that
starts at zero every frame. Engine and game code call them on the main thread.
A zone's name must be known at compile time:

```zig
{{#include ../../snippets/profiling.zig:zones}}
```

## Reading the measurements

What a run measured is its `profiler.Stats`, which a game reads as
`ctx.run.profiler`:

- `recentFrame()` and `recentZone("tick")` give the average, the median, the
  95th percentile and the maximum, in milliseconds, over the last 240 frames.
- `recentZones(rows)` fills rows of every zone.
- `frameTimes(out)` copies the recent frame times.
- `counterLast("gpu.ms")` is a counter's value at the end of the last frame.
- `writeReport(writer, info)` writes the JSON report of the whole run.

A tool with no app loop makes its own `Stats` and calls `frameBegin()` and
`frameEnd()` around each frame, as `tools/ecs_bench.zig` in the engine
repository does:

```zig
{{#include ../../snippets/profiling.zig:stats}}
```

## Benchmark reports

`--bench=<out.json>` with `--frames=<n>` and `--warmup=<n>` runs a game for a
fixed number of frames and writes a report to `out.json`. The defaults are
600 measured frames after 60 frames of warmup. `--bench` needs a build with
the profiler. The format of the report is in `src/profiler.zig`.

Every game also takes these flags for timing runs:

- `--lowdpi` draws one pixel per point.
- `--res=WxH` opens a window of exactly that many pixels.
- `--no-vsync` does not wait for vblank, and with `--unthrottled` on macOS the
  run renders as fast as the GPU allows.

Courier also takes `--pass-off=a,b`, which switches render graph passes off.

The engine repository has benchmark steps. Run them with
`-Doptimize=ReleaseFast`:

```sh
zig build -Doptimize=ReleaseFast bench                  # Courier, headless: zig-out/bench/headless.json
zig build -Doptimize=ReleaseFast ecs-bench              # ECS and transform benchmark: zig-out/bench/ecs.json
zig build -Doptimize=ReleaseFast audio-bench            # the audio mixer on Courier's sounds and music, no device
zig build -Doptimize=ReleaseFast profiler-bench         # ns per profiler zone, counter write and frame
zig build -Doptimize=ReleaseFast debug-bench            # ns per debug drawing handle, segment and frame merge
zig build -Doptimize=ReleaseFast boids-bench            # 10k to 200k boids: zig-out/bench/boids_*.json
zig build -Doptimize=ReleaseFast physics3d-bench        # 10k boxes and 100 characters
zig build -Doptimize=ReleaseFast det-bench              # deterministic math against the builtins
zig build install-examples; zig-out/bin/bench-compare a.json b.json   # compare two reports, exit 1 on regression
```

For screenshots that repeat byte for byte, see
[Headless runs and CI](../platforms/headless-and-ci.md).
