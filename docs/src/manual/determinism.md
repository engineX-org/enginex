# Determinism

Simulation uses `enginex.math.det`. Rendering may use the builtins.

Two machines that run the same simulation from the same inputs must end in the
same state. Replays, lockstep netplay, a trace compared across a Mac and a
Linux box, and a bug report that says "seed 7, tick 993" all need it. Jolt and
Box2D already give the same bits everywhere. Game code does not when it calls
`@sin`, `@cos`, `@exp`, `@log`, `@tan`, `std.math.atan2` or `@mod` on floats:

- In ReleaseFast on macOS, LLVM merges `@sin(x)` and `@cos(x)` into one call
  of the system library, and `@exp`, `@log` and `@tan` call it too. On Linux
  and in Debug they run Zig's compiler_rt or glibc. These differ in the last
  bit for 1% (sin) to 20% (tan) of inputs.
- `@mod` on floats is lowered by the backend, and Zig's x86_64 backend, the
  Debug default on x86_64 Linux, gives a different result from LLVM for a tiny
  negative `x`. A heading difference of one ulp once turned the hero of hero3d
  by a full circle on Linux and not on macOS.
- `std.math.pow` for f32 differs from the C library in 45% of inputs, though it
  is the same on every machine.

## `math.det`

`enginex.math.det` has these functions in plain Zig, on add, subtract,
multiply, divide, square root, comparisons and bit operations. Zig's float
mode is strict on every target, so there is no fused multiply-add and no
reordering, and the same operations give the same bits on x86_64 and arm64.

```zig
{{#include ../../snippets/determinism.zig:det}}
```

The functions are `sin`, `cos`, `tan`, `sincos`, `atan`, `atan2`, `asin`,
`acos`, `exp`, `log`, `pow`, `sqrt`, `fmod`, `mod`, `fposmod`,
`angleDifference` and `lerpAngle`. Each takes f32 or f64 and returns the same
type, except `angleDifference` and `lerpAngle`, which take f32. `atan2` takes
`y` first, like `std.math.atan2`. `mod(x, y)` gives the bits LLVM's `@mod`
gives, on every backend. For a positive `y` it is in `[0, y)`, and a tiny
negative `x` gives 0.

Each result is within 1 ulp of the correctly rounded result. `pow` is within
0.54 ulp in f64, and the f32 `pow` is the f64 result rounded once. `sqrt` is
the hardware instruction, which IEEE 754 requires to be exact. The code is
copied into the engine, so a Zig upgrade cannot change the bits. The functions
cost about as much as the builtins: `zig build det-bench` prints the
nanoseconds per call of each against its builtin.

The engine calls `det` wherever a value feeds the simulation: `Vec2.angle` and
`fromAngle`, `Quat.axisAngle`, `fromEuler`, `slerp` and `toEuler`, 2D
transform propagation, camera damping, shake, look-ahead and paths, the Box2D
rotation helpers, the Jolt slope angle and the animation clock. Projections,
light clusters, shadow splits, the audio mixer and the editor keep the
builtins, because the last bit does not matter there. Games follow the same
split. Steering, AI, timers, camera rigs and procedural spawns call `det`. A
pulse in a shader uniform may call `@sin`. Do not compute one quantity with
`det` on one machine and with a builtin on another.

## Finding where two runs differ

`det.StateHash` hashes components, structs and floats by bit pattern, so a
difference of one ulp changes the hash. It skips pointers and slices:

```zig
{{#include ../../snippets/determinism.zig:hash}}
```

Hash each subsystem into its own hash, print one line per tick, and diff the
files of two runs. hero3d and Courier do this with `--tick-hash`:

```sh
zig build hero3d -- --headless --autopilot --seed=1 --ticks=1500 --tick-hash=mac.txt
zig build courier-check -- --headless --autopilot=full --seed=1 --tick-hash=mac.txt
# run the same on the other machine into linux.txt, then
diff mac.txt linux.txt | head -1       # the first line is the first differing tick
```

hero3d writes the columns `tick controls hero wolf camera animation crystals`.
Courier writes `tick hero world bodies camera rng`. Compare the columns of the
first differing line to see which subsystem went first, then print its fields
at that tick.

`zig build hero3d-hash` prints the autopilot hash and the state hash of hero3d
for seeds 1 and 7. Run it on each machine and compare.
`zig build test-hero3d-golden` checks them against values pinned in the
repository. Debug and ReleaseFast builds give the same values.

`zig build test-det` checks every `det` function against golden tables: 128
random inputs per function and width, each with the bits the code gave and
the correctly rounded result. The same tables passing on x86_64 and arm64 is
the cross-machine check, so run it on each machine you compare.
