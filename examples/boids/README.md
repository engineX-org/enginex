# boids

Boids is a flocking simulation on the ECS: tens of thousands of agents, a
spatial grid rebuilt every tick and steering that runs in parallel on the worker
pool.

## Run

From the repository root:

```sh
zig build boids -- --count=50000
zig build boids -- --workers=0              # no worker threads
zig build boids -- --shot=/abs/file.png     # save a screenshot
zig build -Doptimize=ReleaseFast boids-bench
zig build test-boids                        # the grid tests
```

Keys: Up or `+` doubles the count, Down or `-` halves it (gamepad: d-pad up and
down), Space pauses, R resets, F3 shows the profiler, Esc quits.

## Arguments

| Argument | Effect |
|---|---|
| `--count=N` | Number of boids. Default 10000. |
| `--workers=N` | ECS worker count. |
| `--grid=serial\|parallel` | How the grid is built. |
| `--shot=/abs/file.png` | Saves a screenshot. |
| `--headless`, `--bench=<out.json>`, `--frames=N`, `--warmup=N` | A benchmark run without a window. |
| `--table <json files>` | Prints a table of benchmark reports (`zig build boids-check -- --table <json files>`, `check_main.zig`). |
| `--assets=<dir>` | Another asset folder. |

`boids-bench` runs 10k, 50k, 100k and 200k boids with no workers and with all
workers and writes `zig-out/bench/boids_*.json`.

## Assets

`assets/fonts/` holds the font for the on-screen text. Licenses are in
`assets/LICENSES.md`.
