# Licenses

engineX and the example code are licensed under the Apache License 2.0, in
`LICENSE` at the root of the repository.

A game built with engineX contains third-party code, each package under its
own licence. `THIRD_PARTY_NOTICES` at the root of the repository holds the full
notice of every package in the table below. Ship that file with a binary
distribution of a game. The engine package that a game fetches carries it.

## Third-party packages

| Package | Licence | Where it comes from | In which builds |
| --- | --- | --- | --- |
| sokol | zlib | the `sokol` package, through the sokol-zig bindings | every build |
| Box2D 3.2.0 | MIT | the `box2d` package | every build |
| stb_image, stb_image_write, stb_truetype, stb_vorbis | MIT or public domain | vendored in `third_party/stb/` | every build |
| dr_mp3 | public domain (Unlicense) or MIT-0, with code from minimp3 under CC0 | vendored in `third_party/dr/` | every build |
| musl, FreeBSD msun, Arm optimized-routines | MIT and the Sun fdlibm notice | ported into `src/det/`, through Zig's compiler_rt | every build |
| Zig standard library and compiler_rt | MIT | the Zig compiler | every build |
| Dear ImGui | MIT | the `cimgui` package, floooh/dcimgui | builds with the editor |
| ImGuizmo | MIT | the `imguizmo` package | 3D builds with the editor |
| Jolt Physics 5.7 | MIT | the `jolt` package | 3D builds |
| joltc | MIT | the `joltc` package | 3D builds |
| cgltf | MIT | vendored in `third_party/cgltf/` | 3D builds |
| meshoptimizer | MIT | the `meshopt` package | 3D builds |
| Recast and Detour | zlib | the `recast` package | 3D builds |
| AMD FidelityFX Super Resolution 2.2 | MIT | the `fsr2` package | 3D builds |
| SMAA | MIT | the `smaa` package | builds of games that use SMAA |
| LLVM libc++, libc++abi, libunwind | Apache 2.0 with LLVM exceptions | linked by Zig for the C++ packages | 3D builds and builds with the editor |

`build.zig.zon` pins every fetched package by commit or release.

## Assets

The example assets carry their own licences, listed in
`examples/<name>/assets/LICENSES.md` in the engine repository. The art is CC0
1.0, the fonts are under the SIL Open Font License 1.1, and Courier's audio is
CC0 1.0. The game that `enginex init` writes has the font Cinzel, under the SIL
Open Font License 1.1 with its text in `assets/fonts/OFL.txt`, and its 2D art is
CC0 1.0.

The test models in `src/testdata/models` are made by the `tools/make_*.py`
scripts and fall under the Apache License 2.0 with the code. The test font in
`src/testdata/fonts` is Cinzel, under the SIL Open Font License 1.1.

## References

The effects follow these publications, as the comments in their code cite
them. Each entry gives only what that comment, or the package's own files,
states.

| Effect | Publication | Cited in |
| --- | --- | --- |
| FXAA | FXAA 3.11 by Timothy Lottes, written from the published description. | `src/shaders/fxaa.glsl` |
| SMAA | Jimenez et al., "Enhanced Subpixel Morphological Antialiasing", http://www.iryoku.com/smaa/. | `src/smaa.zig`, `SMAA.hlsl` of the `smaa` package |
| TAA | Karis, "High Quality Temporal Supersampling" (SIGGRAPH 2014). Salvi, "An Excursion in Temporal Supersampling" (GDC 2016), for the variance clipping. Pedersen (Playdead), "Temporal Reprojection Anti-Aliasing in INSIDE" (GDC 2016), for the closest depth velocity. The jitter is the Halton sequence in bases 2 and 3. | `src/shaders/taa.glsl` |
| FSR2 | AMD FidelityFX Super Resolution 2.2, the `fsr2` package. | `LICENSE.txt` of the `fsr2` package |
| Glow | Jimenez, "Next Generation Post Processing in Call of Duty: Advanced Warfare" (SIGGRAPH 2014), for the 13-tap downsample. | `src/shaders/glow.glsl` |
| Ambient occlusion | Intel's ASSAO, F. Strugar 2016. | `src/shaders/ssao.glsl` |
| Specular antialiasing | Tokuyoshi and Kaplanyan 2019. | `src/shaders/pbr.glsl` |
| Fog scattering | The Henyey Greenstein phase function. | `src/shaders/volfog.glsl` |
| Tonemap: ACES fit | Narkowicz's ACES fit. | `src/shaders/tonemap.glsl` |
| Tonemap: ACES reference | Stephen Hill's fit (BakingLab) of the ACES reference rendering and output transform. | `src/shaders/tonemap.glsl` |
| Tonemap: extended Reinhard | Reinhard et al. 2002, equation 4. | `src/shaders/tonemap.glsl` |
| Tonemap: filmic | The filmic curve of Hable (Uncharted 2). | `src/shaders/tonemap.glsl` |
| Tonemap: AgX | Blender's inset and outset matrices, with the toe and shoulder curve of allenwp, https://allenwp.com/blog/2025/05/29/allenwp-tonemapping-curve/. | `src/shaders/tonemap.glsl` |
| 2D navigation | Polyanya: Cui, Harabor, Grastien, "Compromise-free Pathfinding on a Navigation Mesh" (IJCAI 2017). | `src/nav2d/mesh.zig` |
| Steering | Optimal reciprocal collision avoidance, after van den Berg, Guy, Snape, Lin and Manocha (RVO2). | `src/steering/orca.zig` |
