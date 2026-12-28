# Decals

A decal projects a picture onto the surfaces inside its box. A decal can set
the colour, the normal, the occlusion, the roughness and the metalness of a
surface, and it can add emission. The lit passes apply decals as they shade,
so a graph needs no stage for them.

A decal is an entity with a `Decal` component and a `Transform3D`:

```zig
{{#include ../../../snippets/decals.scene:spawn}}
```

The box is the entity's `Transform3D` times `size`, in metres. The picture
lies on the box's local x and z axes. The projection runs along local y, from
the upper face down to the lower face. A decal on a floor, seen from above
with the top of the screen towards -z, is upright.

| `Decal` field | Default | Meaning |
| --- | --- | --- |
| `enabled` | true | Turns the decal off when false. |
| `size` | 2, 2, 2 | The box, in metres, before the entity's scale. |
| `texture_albedo` | none | An sRGB picture with opacity in its alpha. Without it the decal paints no colour. |
| `texture_normal` | none | A normal map. Its green channel points down the picture, as in DirectX normal maps. |
| `texture_orm` | none | Occlusion in red, roughness in green and metalness in blue. |
| `texture_emission` | none | An sRGB picture that adds light the surface gives off. |
| `emission_energy` | 1 | Multiplies the emission texture. |
| `modulate` | white | An sRGB colour that multiplies the albedo. Its alpha is the opacity. |
| `albedo_mix` | 1 | 0 keeps the surface colour under the decal, and 1 replaces it. |
| `normal_fade` | 0 | 0 projects onto every surface. Towards 1 it projects only onto surfaces that face the box's top. At 0.5, walls at a right angle get nothing. |
| `upper_fade`, `lower_fade` | 0.3, 0.3 | How soft the upper and the lower face are. 0 is a hard edge. |
| `distance_fade`, `distance_fade_begin`, `distance_fade_length` | false, 40 m, 10 m | From `distance_fade_begin` metres between the camera and the decal, the decal fades out over `distance_fade_length` metres. |
| `mask` | all 20 bits | The decal marks a mesh when the two share a bit of this mask and the `layers` of `Mesh3D` (1 by default). |

The textures are paths relative to the asset root. A scene can use up to 256
decal textures. Each texture is scaled to `decal_size`, which is 512 by
default and is an option of `app.Options`.

- A frame draws up to 512 decals. The rest are dropped in entity order, not
  by distance from the camera.
- Decals that overlap are applied in the order of their entities. The last
  one is on top.
- Ambient occlusion and indirect light do not see decals.
- Screen-space reflections use the surface's own normal and roughness,
  without the decal. A decal on a surface that is reflected does show in the
  reflection, since the reflection reads the lit picture.
- A decal without an albedo texture still blends its normal and ORM textures,
  by the opacity of `modulate`.
- A decal is applied to transparent meshes too.
- A scene without decals runs one extra uniform test per fragment.
- Decals exist only in 3D projects.
- A device without texture arrays draws no decals and logs one
  `gfx: warning:` line.
