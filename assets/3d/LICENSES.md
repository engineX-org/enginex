# Asset licenses

| Files | License |
|---|---|
| `fonts/Cormorant.ttf` | SIL Open Font License 1.1, copyright 2015 The Cormorant Project Authors. The license text in `fonts/OFL.txt` applies. |
| `fonts/Cinzel.ttf` | SIL Open Font License 1.1, copyright 2020 The Cinzel Project Authors. The license text in `fonts/OFL.txt` applies. A copy of the font of `tools/enginex/templates/common/assets/fonts`, for the game of the 3D character tutorial. |
| `hero.glb`, `wolf.glb`, `props/` | CC0 1.0 (public domain dedication), https://creativecommons.org/publicdomain/zero/1.0/ |
| `hero3d.navmesh` | Apache-2.0 with the code: a navigation mesh baked from the level by `zig build hero3d-nav-bake` |
| `white.png` | CC0 1.0 (public domain dedication), a 4 x 4 white image made for the SDFGI lamps |
| `props/leaf.glb`, `props/leaf_skinned.glb`, `props/leaf_blend.glb` | CC0 1.0 (public domain dedication), made by `tools/make_leaf.py` for the temporal antialiasing check of masked and blended surfaces |
| `decals/*.png` | CC0 1.0 (public domain dedication), made by `tools/make_decal_textures.py` for the decals check and demo |
| `checks/chain256.glb` | CC0 1.0 (public domain dedication), made by `tools/make_chain.py` for the 256 joint check: a ribbon on a chain of 256 joints, no outside art (no licensed model in reach has more than 65 joints) |
| `checks/double_sided_quad.gltf` | CC0 1.0 (public domain dedication), made by `tools/make_double_sided_quad.py` for the shadow bias check: a 1 m quad with a double-sided material |
| `checks/water_grid.gltf` | CC0 1.0 (public domain dedication), made by `tools/make_water_grid.py` for the water check: a 1 m plane of 48 x 48 squares whose vertices a shader moves |
| `checks/morph_sparse.glb`, `checks/morph_skinned.glb` | CC0 1.0 (public domain dedication), made by `tools/make_morph.py` for the morph target check: a grid with sparse targets and a ribbon on 9 joints |
| `checks/twoskin.glb` | CC0 1.0 (public domain dedication), made by `tools/make_two_skins.py` for the check of a file with two skins: two ribbons, one skin each, on one chain of four joints |
| `checks/textures/` | CC0 1.0 (public domain dedication), made by `tools/make_texture_check.py` for the textures check: a ramp, a grey texel, a checker and a Radiance sky of one colour |
| `checks/AnimatedMorphCube.glb` | CC0 1.0, see below |

## checks/AnimatedMorphCube.glb

- Work: Animated Morph Cube, a cube with two morph targets (`thin`, `angle`) and
  a clip `Square` that animates their weights.
- Author: Microsoft, 2017.
- Source: the Khronos glTF Sample Assets,
  https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/AnimatedMorphCube
  (`glTF-Binary/AnimatedMorphCube.glb`, 6752 bytes, unchanged, SHA-256
  214ee56160a50dbf22543a1d66dbf860986e87f0efac3d89feac1359d0e6aeab).
- Licence: Creative Commons Zero v1.0 Universal for the model files
  (https://creativecommons.org/publicdomain/zero/1.0/); the sample assets' own
  documentation is CC BY 4.0.
- Fetched: 2026-12-22.
