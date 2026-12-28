# Math

`enginex.math` is the 2D math: `Vec2`, `Rect`, `Color`, scalar helpers and a
random source. `enginex.math3d` is the 3D math: `Vec3`, `Quat`, `Mat4` and
boxes. Their types are plain values with methods. A component field of type
`Vec2`, `Vec3`, `Color` or `Rect` is written in a scene file as the
[scene format](../reference/scene-format.md) shows.

## 2D vectors and rects

2D positions are in pixels, and y grows downward: `Vec2.up` is `.{ 0, -1 }`.
`m.v2(x, y)` makes a vector. `add`, `sub`, `scale`, `dot`, `length`, `dist`,
`normalized`, `lerp` and `limitLength` do what their names say. A `Rect` is a
position, its top left corner, and a size:

```zig
{{#include ../../snippets/math.zig:vec2}}
```

`Rect.hasPoint` counts the top and left edges as inside and the bottom and
right edges as outside. `intersects` is false for two rects that only touch.
`Vec2.angle` and `Vec2.fromAngle` use [`math.det`](determinism.md), so they
give the same bits on every machine.

The scalar helpers are `lerp`, `clamp`, `clamp01`, `moveToward`, `smoothstep`,
`sign`, `fposmod`, `angleDifference` and `lerpAngle`, plus `linearToDb` and
`dbToLinear` for audio volumes. `angleDifference(from, to)` is the shortest
signed angle between two headings.

## Colours

A `Color` holds four floats, sRGB as written, as in an image editor or a hex
code. 2D drawing shows a colour as it is. The 3D renderer lights with the
linear value, `toLinear()`, of the colours of lights, the sky, the ambient
light and fog, and converts each one once when it uploads it:

```zig
{{#include ../../snippets/math.zig:color}}
```

`Color.hex("14131a")` reads a hex code at compile time, and an invalid one is
a compile error. `Color.fromLinear(r, g, b)` stores the sRGB encoding of a
linear value. Channels above 1 follow the same curve, so an HDR colour keeps
its hue.

## 3D vectors, rotations and matrices

3D space is right-handed with y up and -z forward, as in glTF. Distances are
metres. A `Quat` is a rotation, and `Mat4` is a column-major matrix that
uploads to a GLSL `mat4` as it is:

```zig
{{#include ../../snippets/math.zig:vec3}}
```

`Quat.fromEuler(pitch, yaw, roll)` takes radians and applies roll, then pitch,
then yaw, the order of a camera. `toEuler` is its inverse. `a.mul(b)` rotates
by `b` first and then by `a`. `slerp` interpolates along the shortest arc, and
`lookRotation(dir, up)` faces a direction. A quaternion must have unit length.
`normalized` repairs the drift of many multiplications.

`Mat4.compose(pos, rot, scale)` is translate, then rotate, then scale.
`inverseAffine` inverts such a matrix, and `inverse` inverts any matrix.
`perspective` and `orthographic` map depth to 0 at the near plane and 1 at the
far plane. An `Aabb` is an axis-aligned box, a `min` and a `max` corner, in
whatever space its points are. `grow` adds a point. `transformed(matrix)`
gives the axis-aligned box around it after the matrix, such as the world
bounds of a mesh from its local bounds. `Frustum` tests boxes and spheres
against a view.

`axisAngle`, `fromEuler`, `slerp` and `toEuler` use `math.det`. The matrix
products and projections are plain float code.

## Random numbers

`m.Rng` is a seeded random source. The same seed gives the same numbers on
every machine:

```zig
{{#include ../../snippets/math.zig:rng}}
```

`randf` is in `[0, 1)`, `range(lo, hi)` in `[lo, hi)`, and `below(n)` an index
less than `n`. A game with replays stores the seed with each replay.
