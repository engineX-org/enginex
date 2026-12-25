# skel2d

A jointed 2D character of `enginex.skel2d` walking under a point light, with a
normal map that turns with its
bones. An animation graph plays idle and walk by a speed and waves the right arm
through a masked layer. The rendered check of 2D
skeletal animation is in `check_main.zig`.

```sh
zig build skel2d -- --scene=hero          # hero still seam plate_rest plate_turned plate_ref plate_mirror
zig build skel2d -- --scene=hero --shot=/abs/file.png --lockstep --offscreen
zig build test-skel2d-render              # rendered check, offscreen
```

Keys: hold D or Right to walk, W to wave, Esc quits.

The rig, clips and graph are in `assets/rig`, the art in `assets/art`;
`tools/make_skel2d_art.py` writes all of
them. `golden/hero_walk.png` is the reference frame of the walk on tick 60;
replace it by the shot of the check
(`zig-out/skel2d_hero_walk.png`) when the art or the clips change on purpose.
See `check.zig` for what is measured.
