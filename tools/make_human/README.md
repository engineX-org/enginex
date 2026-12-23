# make_human

Builds `examples/anim3d/assets/human.glb`: a MakeHuman character made in Blender
with MPFB and exported as a glTF binary.

```sh
tools/make_human/make_human.sh examples/anim3d/assets/human.glb
python3 tools/make_human/count_glb.py examples/anim3d/assets/human.glb
```

You need Blender 4.2 or later (`BLENDER=/path/to/Blender` if it is not at
`/Applications/Blender.app` or on the `PATH`), `curl`, `unzip` and `shasum`.

The script downloads the MPFB add-on and the two CC0 asset packs once into
`MAKE_HUMAN_CACHE` (default `${TMPDIR:-/tmp}/make_human`), checks their sha256
against the values in `make_human.sh` and stops on a mismatch. Blender runs with
a throwaway profile (`BLENDER_USER_RESOURCES`) that is deleted on exit, so your
own Blender settings are not read or changed.

## What the file holds

- 163 joints (the MPFB default rig) and up to eight influences per vertex
  (`JOINTS_1`): the script keeps the eight largest weights of a vertex.
- 52 ARKit face targets, in one order, on the body, eyes, teeth, tongue, eyebrows,
  eyelashes and hair. The clothes have none: the engine wants equal counts on the
  meshes that have any.
- The mouth has the `teeth_base` and `tongue01` proxies of the system assets, which
  take the jaw weights of the base mesh. The base mesh's own mouth interior is cut
  away with the other helper geometry.
- The eyes are the low-poly ones: their UVs hit the iris of the packed texture; the
  high-poly ones need another material.
- Opaque skin, eyes, teeth, tongue and clothes; alpha mask on hair, eyebrows and
  eyelashes. Textures at 1024 pixels.
- Two looping 4 s clips at 30 fps: `Idle_Loop` (breath, head turn, finger curls,
  jaw, blinks, a smile) and `Talk_Loop` (sixteen syllables on the jaw bone and
  the `jawOpen`, `mouthFunnel`, `mouthPucker`, `mouthSmile*`, `mouthClose`,
  `mouthPress*`, `brow*`, `eyeWide*`, `eyeBlink*` and `cheekSquint*` targets).
  Clip names end in `Loop`, which makes the `Animator3D` loop them.

`count_glb.py` prints the size, joints, targets per mesh, triangles, clips and
how
many primitives have `JOINTS_1`. The licences and hashes of the sources are in
`examples/anim3d/assets/LICENSES.md`.
