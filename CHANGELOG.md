# Changelog

Every release lists its breaking changes here, each with the steps that move a
game to the new version. The first release starts the list; nothing before it
is recorded.

## Unreleased

- `shadow_filter` of `PointLight2D` and `DirectionalLight2D` is `.soft` or
  `.hard`. `.pcf5` and `.pcf13` drew the same soft edge, and a scene that
  names them fails to load. In scenes, prefabs and code, replace `.pcf5` and
  `.pcf13` with `.soft`, and `.none` with `.hard`. `gfx.ShadowFilter` and
  `gfx.Light.filter` take the same two values.
