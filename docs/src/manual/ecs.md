# ECS

`enginex.ecs` is an archetype ECS with a worker pool. A world holds entities,
their components, resources and the systems that run on them:

```zig
{{#include ../../snippets/ecs.zig:world}}
```

`world.spawn(.{ Position{}, Velocity{ .x = 1 } })` makes an entity and returns
its handle. `world.update(dt)` runs the phases `.pre_update`, `.update`,
`.post_update` and `.render_extract` in that order. A game run by the runner
does not call it: the
runner updates the world after each `tick`.

## Components

Components are plain structs. A struct with no fields is a tag and takes no
storage. Rows live in chunks of 256 KiB, one column per component. Each
archetype, a set of component types, has its own chunks.

An entity handle is 20 bits of index and 12 bits of generation in a `u32`, so
a world holds 1048574 entities at once. The generation tells a stale handle
from the entity that reuses its slot: `world.isAlive(e)` is false for the
stale one.

## Systems and queries

A system is a function whose parameters say what it reads and writes:

- `ecs.Query(.{ *Position, Velocity })` matches the entities that have both.
  A pointer term is written and a value term is read. `ecs.With(T)` and
  `ecs.Without(T)` filter on a component without reading it.
- `ecs.Res(T)` reads the resource `T`, and `ecs.ResMut(T)` writes it.
  `world.insertResource(value)` adds one. `world.borrowResource(T, ptr)`
  makes a value the world does not own a resource: the world never frees it.
  The runner borrows the game into its world this way, as
  [the app loop](app-loop.md#game-state-rules-and-systems) shows. Every
  world has the resource `ecs.Time`, the time of the tick, as
  [Time, timers and pause](time.md) describes.
- `ecs.EventWriter(T)` sends events of type `T`, and `ecs.EventReader(T)`
  reads them, as [events](#events) describes.
- `ecs.Lookup(.{ *Health, Transform2D })` reads and writes those components
  of any entity by handle.
- A system that takes `*ecs.World` is exclusive: it runs alone, on the
  calling thread, as [exclusive systems](#exclusive-systems) describes.

`q.each(f)` calls `f` for every match on the calling thread. `q.eachCtx(ctx, f)`
passes a value of the caller first. `q.parEach(f)` splits the rows across the
workers in pieces of 16 KiB of rows, and a piece never spans two chunks.
`q.chunks()` iterates the chunks, and `ch.slice(T)` is one column of a chunk.
`world.query(terms)` makes the same queries outside a system.

Systems that touch the same component or resource in conflicting ways run in
the order they were added. The others run in parallel.

## Commands

A system and a `parEach` callback must not change the structure of the world
directly. They record spawns, destroys, adds and removes through
`*ecs.Commands`, as a parameter of the callback:

```zig
{{#include ../../snippets/ecs.zig:commands}}
```

The world applies the records after each phase, in system order and then in
chunk order. A run does not depend on thread timing.

`cmd.spawn(.{ ... })` gives an `ecs.Pending`, not an `ecs.Entity`: the sync
makes the entity, in that order, so its handle does not exist yet. The
`Pending` names it in the records that follow its spawn.
`pending.add(component)` and `pending.remove(T)` change its components, and
`pending.spawnChild(.{ ... })` spawns a child whose `ChildOf` names it, and
`pending.adopt(entity)` makes an entity that is alive its child. A system
spawns a whole tree in one run this way:

```zig
{{#include ../../snippets/ecs.zig:pending}}
```

A `Pending` has no field that gives the entity, and it does not convert to an
`ecs.Entity`, so a game cannot keep one in a component or a resource. A
`Pending` used on another thread than the one that recorded it, or after the
sync, panics. Code that needs the handle finds the entity after the sync, as
through a query. `cmd.instantiate(path)` records a prefab the same way, as
[prefabs](prefabs.md#instantiating-at-run-time) shows.

## Exclusive systems

A system that takes `*ecs.World` runs in a level of its own, on the calling
thread, so no other system runs beside it. It spawns, destroys, adds and
removes directly, as code outside the systems does, and calls
`scene.instantiate` itself. The systems after it in the phase see the new
entities. It still must not change the structure while a query of it
iterates.

```zig
{{#include ../../snippets/ecs.zig:exclusive}}
```

## Events

An event is a value that one system sends and others read.
`world.addEvents(T)` adds the queue of `T`, `ecs.Events(T)`, as a resource. A
system sends with an `ecs.EventWriter(T)` parameter and reads with an
`ecs.EventReader(T)`:

```zig
{{#include ../../snippets/ecs.zig:events}}
```

- Each `world.update` ends by dropping the events that were already there
  when the update before it ended. An event lives for the update it is sent in
  and the next one.
- A reader keeps its own cursor, so it reads each event once, and every reader
  reads every event. A reader that runs after the sender reads the event in
  the same tick. One that runs before the sender reads it in the next tick.
- Writers of one type run one after another in system order, so the order of
  the events does not depend on thread timing.
- An event sent between updates, as from the game's `tick`, is read by every
  reader in the next update.
- Code outside the systems keeps an `ecs.Events(T).Cursor` and reads with
  `world.resource(ecs.Events(T)).?.read(&cursor)`. It reads at least once
  between two updates, or it misses events.
- A world made again, by `ctx.reloadScene` or an editor rebuild, starts with
  no events, and a cursor kept from the old world reads the new world's
  queue from its oldest event. `ctx.scenes.change` keeps the world and its
  events.

## System sets

A set is a named group of systems in one phase, one of `ecs.Set`: `.time`,
`.transform`, `.assets`, `.nav`, `.steering`, `.anim`, `.skeleton`, `.game`,
`.physics`, `.react`, `.camera`, `.view` and `.ui`. Sets order whole groups of
systems, so the order a game installs its modules in does not matter.
`world.addSystem(phase, f)` puts a system in `.game`. `world.addSystemIn(phase,
set, "name", f)` puts it in another set, and `world.configureSet` declares the
order:

```zig
{{#include ../../snippets/ecs.zig:sets}}
```

The engine's modules declare their order in their `install`:

- `physics2d` and `physics3d` run after `.transform` and `.assets`.
- The cameras run after `.transform`, `.physics`, `.game` and `.react`, and
  before `.view`.
- `nav2d` and `nav3d` run before `.steering` and `.game`.
- `anim` runs after `.game` and before `.skeleton`, so a `.game` system
  reads the animation events of a tick on the next tick.
- The timers run in `.time`, before `.game`.
- The audio sources run in `.view`, after `.transform`.

A system that reads this tick's collision or animation events joins `.react`,
which runs after `.physics`, `.anim` and `.skeleton`. A system that reads the
view the cameras settled on joins `.view`. Systems of one set, and of sets with
no declared order, keep the order they were added in. An order that
contradicts itself panics at the call that closes the cycle and names both
systems and their sets. Every `install` of the engine is idempotent: a second
call on the same world does nothing.

## Systems in the editor's edit mode

While a scene is edited, the game does not tick and its systems do not run.
A system added with `edit = true` is the exception. The editor runs it once a
frame on the edited world, in its phase and set, with `world.updateEdit`. It
is for a system that makes what the game shows from what the scene holds,
such as grass it scatters over a ground entity:

```zig
{{#include ../../snippets/ecs.zig:edit}}
```

The same system runs in every tick of the running game, so one piece of code
makes the entities in the editor and in the game.

What an edit system can rely on:

- The entities of the scene with the values the Inspector shows, and every
  resource the game inserted in `install` or `create`.
- `ecs.Time` with a `dt` of 0. `real_dt` is the time of the editor's frame.
- The resource `ecs.EditMode`, whose `on` is true in the edit update and
  false in a tick of the running game. `world.editing()` is also true in a
  `world.update` while the editor has the scene in edit mode, which a game
  that makes its own world runs when it ticks the world it builds.
- The 3D physics bodies of the scene's colliders stand where their entities
  are, so a ray cast or a shape cast meets them. Nothing is simulated.
- The cameras show the scene from where their rigs put them. A rig does not
  write its camera's transform.
- The models of `Mesh3D` entities it spawns are loaded, because the
  renderer's own model loading is an edit system.

What it cannot rely on:

- The physics step, 2D physics, animation, navigation, timers, rules and
  scripts. They do not run in edit mode, so a collision event or an animated
  pose is not there. Read the scene's own data, such as a terrain's heights.
- Being called once. It runs every frame and again after every rebuild of
  the scene, so it checks what it made before it makes it again. A slow edit
  system slows the editor.
- Entities it spawned before a rebuild. Undo, a change of tab, Play and Stop
  build the world again, and the system makes its entities again on the next
  frame.

An edit system spawns entities and changes the entities it spawned. It must
not change a saved value of a scene entity. Every frame the editor compares
the saved fields of the scene's entities before and after the edit systems
and puts back each value a system changed, so Save, Play and a change of tab
read the scene's own values. The Console names the component, the field and
the entity of the first such change after each build of the scene. Fields
that are runtime state, such as the loaded model of a `Mesh3D`, are left to
the systems.

The same holds for the shape of a scene entity. When an edit system destroys
one, or adds a saved component to it or removes one from it, the world drops
the change and the Console reports it. This covers every entity with a scene
id, also the entities of another scene that the game loaded beside the open
one.
[Generated and runtime entities](editor.md#generated-and-runtime-entities)
describes how the editor shows what an edit system spawned.

## Scripts

A script is a component with `start`, `update` or `onDestroy` hooks. The hooks
run on the calling thread after the `.update` systems. Each hook gets an
`ecs.GameObject`, its entity:

- `get(T)`, `has(T)`, `add(comp)`, `remove(T)` and `destroy()` read and
  change its components. The changes wait for the sync after the phase.
- `pos2D()` and `setPos2D(pos)` read and write `Transform2D.pos`, and
  `pos3D()` and `setPos3D(pos)` the same of `Transform3D`. They panic on an
  entity without that transform.
- `spawn(.{ ... })` and `instantiate(path)` record on the world's commands, as
  a system does, and give a `Pending`.
- `sendEvent(T, event)` sends to the queue of `T`, as an `ecs.EventWriter(T)`
  does. A reader that runs after the hook reads it in the same update.
- `dt()` is the time of the tick, and `world()` the world.

```zig
{{#include ../../snippets/ecs.zig:script}}
```

## Worker threads

`World.init(.{ .gpa, .threads, .link })` takes the number of worker threads.
With `.threads = null` the world uses `ecs.defaultWorkers()`. On a CPU with
performance and efficiency cores that is the performance cores minus one, read
from `hw.perflevel0` on macOS, `cpu_capacity` on Linux and `EfficiencyClass` on
Windows, because a parallel job waits for its slowest piece. Elsewhere it is
the logical CPUs minus one. Every game takes `--workers=N`, and the runner logs
`ecs: N worker threads (reason)` at the `info` level.

## Render hooks

Render hooks draw a world. `world.addRenderHook(stage, f)` adds a
`fn (w: *World, alpha: f32) void`. The app loop runs the hooks of every world
the run draws once per rendered frame, after the ticks and before the game's
`render`, with the interpolation alpha. Each hook has a stage: `.views`, where
the cameras give the renderer their views, then `.gather` for the 2D lights,
then `.draw`. Hooks of one stage run in the order they were added.

A module registers its hook in its `install`, so a game that installs
`camera2d`, `sprite2d`, `lights2d`, `skel2d`, `particles2d` or `render3d`
needs no draw call of its own. A hook records what the world shows and writes
nothing a tick reads, so a run with every frame drawn has the same state as a
headless run.

The run draws the worlds in its `ecs.RunLink`, `ctx.run.link`, in the order
they got their first hook. The link also carries what the run owns that a
world's code reaches through it: the renderer, through `gfx.Gfx.of(world)`,
and the debug shapes. `World.init` takes the link with no default. A game that
makes its own world passes `&ctx.run.link`. A test, a headless tool or a
scratch world passes `null` and is not drawn. The world leaves the link in
`deinit`. A test draws a world with `world.runRenderHooks(alpha)`.

The ECS zones, named `ecs.*`, appear in profiler reports.
