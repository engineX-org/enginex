# Asset licenses

| Files | License |
|---|---|
| `character.glb` | CC0 1.0 (public domain dedication), https://creativecommons.org/publicdomain/zero/1.0/ |
| `fonts/Cormorant.ttf` | SIL Open Font License 1.1, copyright 2015 The Cormorant Project Authors. The license text in `fonts/OFL.txt` applies. |

## character.glb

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
  `Punch_Jab`) and dropped the last joint of the skin (`ball_r`'s leaf joint,
  `ball_leaf_r`, which no
  vertex uses) to fit the engine's 64 joints:

  ```sh
  python3 tools/trim_glb.py UAL1_Standard.glb examples/anim3d/assets/character.glb \
    --clips Idle_Loop,Walk_Loop,Jog_Fwd_Loop,Sprint_Loop,Jump_Start,Jump_Loop,Jump_Land,Interact,Spell_Simple_Shoot,Punch_Jab
  ```
