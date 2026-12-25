# lights2d

A 2D game with no art that shows the soft lights of `enginex.lights2d`: point and
directional lights, shadows from occluder polygons that soften with the size of the light,
normal mapped sprites and light masks. Its rendered check and bench are in `check_main.zig`.

```sh
zig build lights2d -- --scene=soft_big            # falloff shadow soft_small soft_big dir_small dir_big normal masks series
zig build lights2d -- --scene=normal --shot=/abs/file.png --lockstep
zig build test-lights2d                           # window and GPU: measures every scene
zig build -Doptimize=ReleaseFast lights2d-check -- --bench=out.json --lights=16 --occluders=500 \
    --frames=600 --warmup=120 --no-vsync --unthrottled --res=1600x900 --repeat=8
```

Keys: 1 to 9 pick a scene, Esc quits.

`--res=WxH` opens a window of that many pixels (one pixel per point, at most the screen). `--repeat=N`
draws the shadow passes and the lights N times per frame: a display that paces frames hides a cost
under a frame, so bench at `--repeat=4` and `--repeat=8` and divide the difference by 4.

The check saves a picture per scene and reads pixel values back: the falloff of a point light, a
shadow behind a wall, the width of the penumbra for two light sizes (point and directional), the
side of a normal mapped dome that faces the light, light masks, and the largest change of a 16 x 16
block from one frame to the next while a light and an occluder move. See `check.zig`.
