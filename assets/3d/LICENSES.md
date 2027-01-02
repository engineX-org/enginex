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
| `checks/detail/` | CC0 1.0 (public domain dedication), made by `tools/make_detail_check.py` for the detail texture check: a 4 x 4 base, a detail colour and a detail normal |
| `checks/terrain/` | CC0 1.0 (public domain dedication), made by `tools/make_terrain_check.py` for the terrain checks: 16-bit height images of a ridge with bumps and of a ridge with grooves, and two splat maps |
| `checks/AnimatedMorphCube.glb` | CC0 1.0, see below |
| `checks/AnimatedMorphCubeQuantized/` | CC0 1.0, see below |
| `checks/BoxAnimated.glb` | CC BY 4.0, see below |
| `checks/TextureTransformTest/` | CC0 1.0, see below |
| `checks/VertexColorTest.glb` | CC BY 4.0, see below |
| `checks/scene_child.gltf`, `checks/scene_child_fixed.gltf`, `checks/bind_pose.gltf`, `checks/node_scaled.gltf`, `checks/node_unscaled.gltf`, `checks/many_meshes.gltf`, `checks/split_mesh.gltf` | CC0 1.0 (public domain dedication), made by `tools/make_model_limits.py` for the model loading checks and tests: a scene that lists child nodes and its repaired twin, a skinned bar with a turned and scaled armature, a skinned bar whose mesh node has scale 100 and its twin at scale 1, 160 cubes that are each their own mesh, and one mesh of four coloured boxes, each its own primitive |
| `checks/uv1_quads.glb` | CC0 1.0 (public domain dedication), made by `tools/make_gltf_import.py` for the glTF import check: quads that read their texture through the second set of texture coordinates |
| `checks/two_surfaces.glb` | CC0 1.0 (public domain dedication), made by `tools/make_two_surfaces.py` for the surfaces check: one mesh of three white squares, the surfaces `Cloth`, `Trim` and one whose material has no name |
| `checks/knight.glb` | CC0 1.0 (public domain dedication), made by `tools/make_knight.py` for the hidden nodes check: a knight of boxes whose hands hold a sword, an axe, a shield and a lantern, and a plume on a node without a name |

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

## checks/AnimatedMorphCubeQuantized/

- Work: Animated Morph Cube, the `KHR_mesh_quantization` version of
  `checks/AnimatedMorphCube.glb`.
- Author: Microsoft, 2017.
- Source: the Khronos glTF Sample Assets,
  https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/AnimatedMorphCube
  (`glTF-Quantized/AnimatedMorphCube.gltf`, 4072 bytes, SHA-256
  ff514453beb4b2130fe4c0857a71f8af568a86258f814b4c7b9ac9a55722a850, and
  `glTF-Quantized/AnimatedMorphCube.bin`, 1700 bytes, SHA-256
  bde22d01f34dd8f5d83cfbb20a1a6d117ec48596157df5d484a58eba13cdff51), unchanged.
- Licence: Creative Commons Zero v1.0 Universal
  (https://creativecommons.org/publicdomain/zero/1.0/).
- Fetched: 2026-12-29.

## checks/BoxAnimated.glb

- Work: Box Animated, a box that rises out of an outer box and turns over, by
  a clip on nodes without a skin.
- Author: Cesium, 2017.
- Source: the Khronos glTF Sample Assets,
  https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/BoxAnimated
  (`glTF-Binary/BoxAnimated.glb`, 11944 bytes, unchanged, SHA-256
  ad0d18d9a21df0d7c2bd3890e60ce69d60d39a55d9b82bacea7e77ac9e583839).
- Licence: Creative Commons Attribution 4.0 International
  (https://creativecommons.org/licenses/by/4.0/).
- Fetched: 2026-12-30.

## checks/TextureTransformTest/

- Work: Texture Transform Test, six quads that test the offset, rotation and
  scale of `KHR_texture_transform`.
- Author: Microsoft, 2018.
- Source: the Khronos glTF Sample Assets,
  https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/TextureTransformTest
  (the seven files of `glTF/`, unchanged; `TextureTransformTest.gltf` has
  SHA-256 c22c8c6c96c0ea4bcbb9b47ea245a093c5ef59acc5fd425effa4c00da4cdf164).
- Licence: Creative Commons Zero v1.0 Universal
  (https://creativecommons.org/publicdomain/zero/1.0/).
- Fetched: 2026-12-29.

## checks/VertexColorTest.glb

- Work: Vertex Color Test, checkmarks multiplied by red, green and blue vertex
  colours above a row that shows how they should look.
- Author: Ed Mackey, Analytical Graphics, Inc., 2018.
- Source: the Khronos glTF Sample Assets,
  https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/VertexColorTest
  (`glTF-Binary/VertexColorTest.glb`, 26220 bytes, unchanged, SHA-256
  58006bdcff8084339da0f6e24400160890638c16dbcb83c362ccaf150e8c6e10).
- Licence: Creative Commons Attribution 4.0 International
  (https://creativecommons.org/licenses/by/4.0/).
- Fetched: 2026-12-29.
