# lights2d

A 2D game with no art that shows the soft lights of `enginex.lights2d`: point and
directional lights, shadows from occluder polygons that soften with the size of the light,
normal mapped sprites and light masks. It is also their rendered check.

```sh
zig build lights2d -- --scene=soft_big            # falloff shadow soft_small soft_big dir_small dir_big normal masks series
zig build lights2d -- --scene=normal --shot=/abs/file.png --lockstep
zig build test-lights2d                           # window and GPU: measures every scene
zig build -Doptimize=ReleaseFast lights2d -- --bench=out.json --lights=16 --occluders=500 \
    --frames=600 --warmup=120 --no-vsync --unthrottled
```

Keys: 1 to 9 pick a scene, Esc quits.

The check saves a picture per scene and reads pixel values back: the falloff of a point light, a
shadow behind a wall, the width of the penumbra for two light sizes (point and directional), the
side of a normal mapped dome that faces the light, light masks, and the largest change of a 16 x 16
block from one frame to the next while a light and an occluder move. See `check.zig`.
