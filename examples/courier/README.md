# Courier

Courier is a 2D metroidvania in ink and parallax art, and the largest example
of engineX. Chapter I, "The Seal of Veyra", follows Courier Seven, an imperial
messenger who carries a sealed order down into a rebel mine. The hero runs,
jumps, strikes forward, up and down, pogoes off enemies and swings from rings
with a scarf hook.

It uses most of the engine: the ECS, Box2D characters, the camera rig, the
render graph with lights and post effects, scenes and prefabs, styles, the
audio mixer and the scene editor.

## Run

From the repository root:

```sh
zig build courier                  # play
zig build courier -- --editor      # the scene editor on chapter1.scene
zig build -Doptimize=ReleaseFast courier
```

## Controls

| Action | Keyboard | Gamepad |
|---|---|---|
| Move | A D, arrow keys | Left stick, d-pad |
| Jump | Space, Z | A |
| Strike | J, X | X |
| Scarf hook | K, C, Shift | RB |
| Interact | E, Enter | Y |
| Heal | F, Q | B |
| Pause | Esc | Start |

Hold up or down while striking to strike up or down. A down strike in the air
pogoes off an enemy.

## Arguments

The game takes the engine's flags. The autopilot, the probes, the editor probe, the benches and the tick hash
belong to `check_main.zig`, which runs the game and drives it: `zig build courier-check -- <flags>` (the
steps `test`, `bench` and `test-courier-*` use it too).

| Argument | Effect |
|---|---|
| `--headless` | No window and no audio. |
| `--autopilot[=full]` | The autopilot plays Chapter I. It exits 1 when a step gets stuck. |
| `--sloppy` | The autopilot reacts slower, as a careless player would. |
| `--probe=mech_probe\|jump_probe` | Headless probes of the mechanics and of jump heights. |
| `--seed=N` | Fixes the random seed. |
| `--lockstep` | One tick per frame, so screenshot runs repeat byte for byte. |
| `--shots=<abs dir>` | Saves screenshots during an autopilot run. |
| `--log=<file>` | Writes the autopilot trace. |
| `--tick-hash=<file>` | One line of subsystem hashes per tick, to compare two machines. |
| `--bench=<out.json>` | Writes a profiler report. Takes `--frames=N` and `--warmup=N`. |
| `--editor`, `--editor-probe` | The scene editor, and its headless check. Both run from any working directory. |
| `--scene-fmt=<file>` | Rewrites a scene, prefab or style file in canonical form. |
| `--graph-fmt=<file>`, `--graph-check=<file>` | Rewrites the render graph in canonical form, or checks that it is. |
| `--graph=<file>` | Loads another render graph file. |
| `--res=WxH`, `--lowdpi`, `--no-vsync`, `--unthrottled`, `--pass-off=a,b` | Timing options. |
| `--assets=<dir>` | Another asset folder. |

Examples:

```sh
zig build courier-check -- --headless --autopilot=full       # one regression run
zig build courier-check -- --headless --probe=jump_probe     # jump heights
zig build courier-check -- --autopilot=full --seed=1 --lockstep --shots=/abs/dir
```

A passing run prints nothing and exits 0; a failing one prints its log and the step that failed.
With `--verbosity=debug`, a full autopilot run with seed 1 ends with
`done code=0 time=84.0 deaths=0 hp=4`.

## Folder

```
main.zig         the game: app config, editor hookup
check_main.zig   the checks: flags, autopilot and probe drivers, tick hash, editor probe and shots
game.zig         the game state, story and tick
player.zig       the hero: movement, strikes, pogo, scarf hook
enemy.zig        rebel, trooper and cave mite state machine
terrain.zig      rock, plank, beam and timber drawing
render.zig       world drawing for a frame
ui.zig           HUD, dialogue, menus and the end card
autopilot.zig    the autopilot and the probes
scene_load.zig   fills in what depends on the game after a scene loads
scenes/          chapter1.scene and the scenes it instances
prefabs/         entity trees: lanterns, enemies, props
styles/          terrain looks
materials/       the post-process material
render.zon       the render graph
assets/          art, audio and fonts
```

## Assets

`assets/` holds only the files Courier loads: about 24 MB of art, audio and
fonts. Paths in scenes and styles, such as `art/props/lantern.png`, are
relative to it. Licenses are in `assets/LICENSES.md`.

## How the game uses the ECS

Every object of the level is an entity (`components.zig`), loaded from
`scenes/chapter1.scene` and `prefabs/` (see "Scenes"; `scene_load.zig` fills in what
depends on the game). The game does not build entities, it finds them by component or name:

| File | Holds |
|---|---|
| `scenes/chapter1.scene` | four instances: `backdrop`, `outpost`, `mine` and `stage` (the hero's start is an override on `stage`) |
| `scenes/stage.scene` | the hero (`prefabs/hero.scene`) and the camera rig (`Camera` group: `title anchor`, `title camera`, `main camera`) |
| `scenes/outpost.scene`, `scenes/mine.scene` | a root and the groups `Terrain`, `Props`, `Lights`, `Enemies`, `NPCs`, `Story` (zones, spawn markers) below it; every entity has a name |
| `scenes/backdrop.scene` | the background: `Sprite2D` plates with `Parallax2D` and `Plate`, and `FogLayer` bands, under `Layers` |

- The hero is `prefabs/hero.scene`: a `character` body, a collider, the `Player` marker (the loader adds
  the hero's state, scarf and facing next to it, `finalize` fills them in) and three child lights
  (`eye glint`, `halo`, `heal glow`). The game adds the body when it builds the hero: a child entity with a
  `Sprite2D` and a `SpriteAnimator2D` on `anim/hero.anim2d`, whose clips are the `Anim` states and whose frames the
  build packs from `assets/art/hero/anim` (`sheetpack`, see "Tweens and timelines" of the main README). Enemies do the same
  with `anim/rebel.anim2d`, `anim/trooper.anim2d` and `anim/mite.anim2d`. A respawn moves the entity (`physics2d.teleport`); nothing is
  made again.
- The camera rig is entities: `Camera2D`, `CameraFollow2D` (the target is an entity reference to the hero),
  `CameraLookAhead2D`, `CameraConfiner2D` with its `regions` and `limits` as data in pixels (they replace the old
  `CameraRegion` entities, whose order mattered) and `CameraShake2D`. `Game` looks the cameras up by name.
  Entity references cannot cross scene files, so the rig lives in `stage.scene` with the hero.
- A scene that has no hero or camera rig (an editor tab on `outpost.scene`, a prefab tab) is left as it
  is: the hero's systems, the HUD and the camera work are skipped, and a test loads each sub-scene alone.
- Lanterns, lamps, crystals and the vessel are prefab trees that own their lights (`prefabs/lantern.scene`,
  `prop_lamp`, `prop_support`, `prop_glow`, `crystal`, `vessel`); the lantern's `Checkpoint.light` is its
  child node.
- A background plate is a `Sprite2D` on the `plates` layer (a world-space pass of `render.zon`) with a `Parallax2D`
  (`factor`, `repeat` the width of the picture, `cover_y = .low` for the tall ones) and a `Plate { tint, realm }`;
  `FogLayer { color, depth, realm, z }` is a fog band, drawn between the plates by `z` into the same layer. `realm`
  (`outpost`, `mine`, `always`) says which half of the level they fade in with.

`Game` keeps
the plain state
(story flags, dialogue, HUD, audio, random stream) and reaches the
systems through
the `GameRef` resource. A tick runs the plain code first (menus, dialogue,
story, camera target),
then `world.update`:

| Phase | Systems |
|---|---|
| `.pre_update` | `transform.savePrev2D` (`PrevTransform2D`, for render interpolation), `transform.propagate2D` |
| `.update` | checkpoints, hazards, pickups, rocks, flicker, light fades, `heroPre`, `enemyThink`, `holdDead`, then the engine's particles and `anim` (tweens); the engine's timers run first, in the set `.time` |
| `.post_update` | `transform.propagate2D`, the physics systems (and `propagate2D` again), then `heroPost`, `scarfStep`, `enemyPost`, planks, relic bob, the camera system, camera-following motes |

Game systems all take `ResMut(GameRef)`, so they run one after another in
registration order. The
physics systems are exclusive and registered first by `physics2d.install`, so a
system registered
after it in `.post_update` sees the moved bodies. The hero and the enemies set
`Body2D.velocity`
before the move and read `CharacterState2D` after it. Collision layers: `world`,
`one_way`, `player`,
`enemy`, `hazard`. `project.zon` says which touch: the hero and the enemies collide with `world` and `one_way`
and not with each other.
The screen fades, HUD alphas, music volumes and the flash are fields of the `ScreenFx` component on one entity, tweened by path with `anim`. Delayed actions (respawn, bridge collapse, hit-stop end) are timers made with `timer.Timers.after`, whose `timer.Fired` events the game handles after the world update, changing the world
directly; systems and the
story record changes through `ecs.Commands`. While the game is paused (Esc) the world is not updated, so anim and the timers stop with it: a fade or a hit-stop end that falls in a pause waits until the game resumes.

Draw order does not depend on the ECS. A query visits archetypes in the order they were made, which
shifts when a component gets its id or an entity changes shape, and draws at equal z keep
submission order. So every Courier draw loop whose result depends on order (terrain shapes,
hazards, planks, the cracked wall, rings, enemies, falling rocks) collects its items in an
`e.sprite2d.DrawList` under `e.sprite2d.orderKey`, the key the engine draws its own sprites by: the scene id
(file order), then the order entities made during play were made in. Tests build the chapter twice with
different archetypes and compare the order of the sprites.


## Terrain styles

A `Terrain` component names its style: `.Terrain = .{ .style = "styles/rock_mine.style" }`. The style
holds the palette (`fill`, `inner`, `rim`, `tuft`, `ink`), the textures (`rock`, `lip`, `edge`,
`walkway`, `rope`, `girder`, `post`, `crates`), the tints, the shape (`kind`: rock, plank, beam or
timber, `roughness`, `shade`), growth (`tufts`, `drips`) and which near-lens silhouettes the
foreground puts along it (`lens`). Files are embedded for release builds and read from disk in Debug.
A `Store` keeps what it read for the whole run, so an unsaved edit survives a rebuild of the scene.

## Tests

`zig build test` runs the autopilot (normal and sloppy), the mechanics and jump
probes, the scene tests on Courier's scene file, the render graph check and the
editor probe. `zig build test-scene` runs only the scene tests.
