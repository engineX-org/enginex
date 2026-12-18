# physics3d

physics3d runs Jolt through `enginex.physics3d` with no window. It prints a
trace that is the same on every run and every worker count.

The world has a floor, five ramps of 10 to 70 degrees with a character walking
up each, a staircase with a landing, a sensor zone on the landing, a steep ramp
behind it, a stack of boxes and a hero who walks a scripted path. The ramps over
50 degrees stop the characters at the foot.

The trace prints positions every N ticks, the events when they happen and a hash
of everything at the end. Compare two runs or two worker counts with `diff`.

## Run

From the repository root:

```sh
zig build physics3d -- --ticks=1500 --every=60 --workers=3 --seed=1
zig build -Doptimize=ReleaseFast physics3d-bench -- --boxes=10000 --characters=100 --workers-list=0,3
zig build test-physics3d      # the Jolt tests of the engine
```

`zig build test` runs the trace with `--ticks=900 --every=300`.

`physics3d-demo` is the old name of the `physics3d` step and still works.
