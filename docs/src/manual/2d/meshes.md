# 2D meshes

`enginex.mesh2d` draws triangle meshes in the canvas and cuts the transparent
part off a sprite.

## Meshes in the canvas

`gfx.Canvas.mesh(tex, wrap, vertices, indices)` takes `gfx.MeshVertex` values
(`pos`, `uv`, `color`) and a triangle list. The canvas draws it with an index
buffer, with its transform, `modulate` and `lit`, like a quad. It batches with
the meshes next to it that share texture, wrap, blend and z. A mesh over the
area of a quad, with the quad's UVs, draws the same bytes as the quad.

## The Mesh2D component

`mesh2d.Mesh2D` is a built-in scene component. Its fields are `vertices`,
`indices`, `art`, `normal_art`, `specular_art`, `specular_color`,
`specular_shininess`, `modulate`, `z`, `wrap`, `visible`, `lit` and
`light_layers`. The vertices are local to the entity and follow its
`Transform2D`. No render hook draws it: the game calls `mesh2d.draw` once per
canvas from its `render` callback.

```zig
{{#include ../../../snippets/meshes_2d.zig:draw}}
```

`normals` is the normals canvas of the [soft lights](lights.md), or null.
`speculars` is the specular canvas, or null. `lights2d.drawMesh` draws one lit
mesh by hand. `Mesh2D.bounds(global)` gives the world rectangle that the editor
outlines and picks. `ctx.assets.registerTexture(name, tex)` names a texture made
in code, so `art` can find it.

## Trim a sprite

A quad shades every pixel of its rectangle. A trimmed mesh shades only the part
around the opaque texels, which cuts the fill cost of a sprite with large
transparent areas, such as a parallax plate.

```zig
{{#include ../../../snippets/meshes_2d.zig:trim}}
```

`mesh2d.trim(alloc, rgba, w, h, .{})` turns an RGBA8 image into a mesh that
leaves out its transparent areas. Positions are in texels, UVs run from 0 to 1.
Free the mesh with `mesh.deinit(alloc)`. The positions are texels, so scale them
with `cv.xf`. The options:

| Option            | Default | Meaning                                                                                  |
| ----------------- | ------- | ---------------------------------------------------------------------------------------- |
| `alpha_threshold` | 0       | A texel with an alpha above this counts as opaque.                                       |
| `margin`          | 2       | Texels the opaque area grows by before it is outlined.                                   |
| `epsilon`         | 1       | The most the simplified outline may differ from the grown one, in texels. 0 keeps every step. |

Holes inside a piece are filled, and pieces never overlap where the texture is
not empty, so a translucent texel is blended once. A `margin` above
`epsilon + 0.5` keeps every texel a linear sampler reads, so the trimmed sprite
draws the same pixels as the quad. `mesh2d.coverageGaps` counts the texels a
mesh misses and the points two triangles cover.

In a clone of the engine, `zig build mesh2d` runs the example in
`examples/mesh2d`.
`zig build mesh2d-check -- --trim-report [file.png]` prints the vertices and the
kept area of a trim.
