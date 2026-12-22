# Asset licenses

| Files | License |
|---|---|
| `character.glb`, `character_clips.glb` | CC0 1.0 (public domain dedication), https://creativecommons.org/publicdomain/zero/1.0/ |
| `human.glb` | CC0 1.0 (public domain dedication), https://creativecommons.org/publicdomain/zero/1.0/ |
| `fonts/Cormorant.ttf` | SIL Open Font License 1.1, copyright 2015 The Cormorant Project Authors. The license text in `fonts/OFL.txt` applies. |

## character.glb and character_clips.glb

- Author: Quaternius.
- Work: Universal Animation Library [Standard], `Unreal-Godot/UAL1_Standard.glb`
  (the file without root motion).
- Source: https://quaternius.itch.io/universal-animation-library, the author's
  own page. It lists the
  license as Creative Commons Zero v1.0 Universal; the pack's `License.txt` and
  the author's pack page,
  https://quaternius.com/packs/universalanimationlibrary.html, say CC0 as well.
- Fetched: 2026-12-21.
- Changes: `tools/trim_glb.py` cut the file to the ten clips the example uses
  (`Idle_Loop`, `Walk_Loop`,
  `Jog_Fwd_Loop`, `Sprint_Loop`, `Jump_Start`, `Jump_Loop`, `Jump_Land`,
  `Interact`, `Spell_Simple_Shoot`,
  `Punch_Jab`) and split it in two. The skin keeps all 65 joints. `character.glb` is the mesh, the skin
  and the skeleton without clips, `character_clips.glb` the clips and the skeleton without the mesh, the
  materials and the images:

  ```sh
  C=Idle_Loop,Walk_Loop,Jog_Fwd_Loop,Sprint_Loop,Jump_Start,Jump_Loop,Jump_Land,Interact,Spell_Simple_Shoot,Punch_Jab
  python3 tools/trim_glb.py UAL1_Standard.glb /tmp/character_all.glb --clips $C
  python3 tools/trim_glb.py /tmp/character_all.glb examples/anim3d/assets/character.glb --mesh-only
  python3 tools/trim_glb.py /tmp/character_all.glb examples/anim3d/assets/character_clips.glb --clips $C --clips-only
  ```

## human.glb

- Work: a MakeHuman character (default rig, 163 joints; low-poly eyes, teeth
  `teeth_base`, tongue `tongue01`, eyebrows, eyelashes, short hair `short02`, `male_casualsuit01`, `shoes01`, skin
  `young_caucasian_male`) with the 52 ARKit face targets, built by
  `tools/make_human/make_human.sh`. Its two clips, `Idle_Loop` and `Talk_Loop`,
  are keyed in `tools/make_human/build_human.py`.
- Sources, all fetched 2026-12-22:
  - "MakeHuman system assets" pack,
    https://files.makehumancommunity.org/asset_packs/makehuman_system_assets/makehuman_system_assets_cc0.zip,
    CC0. sha256 b542127a8e25547c7c29c19f2d1d2adb9a664c80396ecd694095dbc8028a0107.
  - "faceunits01" target pack, https://files.makehumancommunity.org/functional/faceunits01.zip,
    CC0: the metadata of every target says `"license": "CC0"`. sha256
    d113107bd7eb59f3af4df6fc0ec29bfcc593f496d0b336aec14f086a80ce7146.
  - MPFB 2.0.18 from https://extensions.blender.org, the Blender add-on that
    builds the character from those files. sha256
    c075b3e9b94b8e5556a5f03f4653602d02ea306de08126e8f55ed6dee28a2dad. The add-on
    is GPL and is a build tool only: it is not in the repository or in the file.
- The licence of the output: MakeHuman exports are CC0, see
  https://static.makehumancommunity.org/oldsite/faq/what_changed_regarding_the_license_in_2020.html.
- Built with Blender 5.3.1 (glTF exporter, 8 influences, JPEG textures at 1024
  pixels, quality 85). The file has 8,422,536 bytes and sha256 6b3a477fd20c814a7af4a81733d902d2c317774593fd93aa9056a6ccd862b441.
