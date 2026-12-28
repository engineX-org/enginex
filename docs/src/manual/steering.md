# Steering

`enginex.steering` moves agents toward goals and keeps them from running into
each other. It works in 2D, 3D and `both` projects. In a 2D project it compiles
without 3D physics or navigation.

```zig
{{#include ../../snippets/steering.zig:install}}
```

`install` takes the `seed` that `wander` uses and `debug_draw`. The system runs
in `.update`, in the set `.steering`, after `.nav` and before `.game`, so
agents read this tick's paths.

## Agents and goals

```zig
{{#include ../../snippets/steering.zig:goal}}
```

A `SteerAgent` is a disc on the ground plane: the x and y of a `Transform2D`,
or the x and z of a `Transform3D`. Steering never touches the y of a 3D agent.
Lengths are in the units of the transform, pixels in 2D and meters in 3D, and
speeds are in units per second. The defaults (`radius` 0.5, `max_speed` 3,
`max_acceleration` 20) are sized for meters, so a 2D agent sets its own.

Every tick the system does four things for all agents:

1. It takes the preferred velocity, from the first of these that applies: the
   `desired_velocity` of an active `NavAgent3D` or `NavAgent2D`, a `SteerGoal`
   that is not `.idle`, else `SteerAgent.desired`. The result is limited to
   `max_speed`.
2. It copies the position, velocity, radius, priority and layers of every
   agent into a neighbour grid.
3. Each agent solves avoidance against its nearest neighbours.
4. It writes the result. With a `Body2D` or `Body3D` the safe velocity goes to
   the body's `velocity`, x and z in 3D, keeping the body's y. Without a body
   the system moves the transform. `max_acceleration` limits the change per
   second, and 0 means no limit.

Physics reads the velocity in `.post_update`, so the agent moves in the same
tick. A game that steers by itself sets `desired` every tick:

```zig
{{#include ../../snippets/steering.zig:desired}}
```

| Goal     | Behaviour                                                                                                                                       |
| -------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| `idle`   | No preferred velocity. The agent still gives way.                                                                                               |
| `seek`   | Full speed at the target. It overshoots a point.                                                                                                |
| `arrive` | Slows inside `slowing_radius`, stops inside `stopping_distance`, and leaves again when the target moves away. `arrived()` tells.                |
| `flee`   | Full speed away. With `flee_distance` above 0 it runs only while the target is closer.                                                          |
| `wander` | Moves at `wander_speed` of the maximum and turns by up to `wander_turn` radians per second. Scene files hold `wander_turn_deg`, in degrees.   |

The target is `target` while that entity is alive and has a `Transform2D` or
`Transform3D`, else `point`. The point is on the ground plane: x and y in 2D,
x and z in 3D. `goal.goTo(point)` and `goal.goToEntity(entity)` switch a goal
to `arrive`. The turn of `wander` each tick is a hash of the seed, the entity
index and the tick, so every run and every worker count wanders the same way.

## Avoidance

Avoidance is optimal reciprocal collision avoidance (RVO2). Each neighbour
forbids a half plane of velocities for `time_horizon` seconds, and a small
linear program picks the allowed velocity nearest to the preferred one. The
`max_neighbors` nearest neighbours within `neighbor_distance` count, at most
32. In 3D, agents whose y differs by more than `height` do not see each other,
so agents on other floors pass.

- `priority` splits the effort. An agent takes `other / (own + other)` of every
  avoidance, so an agent with a high priority barely moves aside.
- `layers` and `mask` choose who avoids whom. An agent avoids the agents that
  have a bit of its `mask` in their `layers`.
- `avoid = false` makes an agent that never gives way. The others then take
  all the effort.

Two agents head-on on one exact line have no side to pass on. When a
neighbour sits nearly dead ahead and closes in, each agent gets a sideways
push of its share of half its speed, so the two pass on opposite sides. The
push follows from the geometry, not from a random number.

An agent that wants to move but stands still against its neighbours for
`queue_after` seconds, 4 by default, queues: it counts as arrived at a target
that is full and waits. It moves on once the way has been free for
`release_after` seconds. A game that sets `desired` itself reads
`rt.queued`.

Agents avoid each other, not walls. Steering knows no level geometry, and the
velocity it writes can push an agent into a wall, for example when a crowd
squeezes through a door. Keep agents off walls with navigation paths, which
are baked away from walls by the agent radius, or with physics bodies, which
stop at the wall. An agent without a body is moved by the transform alone and
nothing stops it.

## Neighbour range and cost

`neighbor_distance` is how far an agent looks for neighbours, and the
neighbour grid has cells of the largest value among the agents. The default,
0, uses `2 * radius + 2 * max_speed * time_horizon`, at most 12 radii, which
keeps the cells near the size of the agents. The cost of a tick grows with the
number of agents in the 3x3 cells around each agent. 10000 agents spaced four
radii apart take 4.5 ms with a range of 11 radii and 11.5 ms with 22 radii.
Set `neighbor_distance` yourself when agents are fast and must see far ahead,
or when the crowd is sparse and large. For a dense crowd, about 2.5 times the
typical spacing between agents finds `max_neighbors` neighbours.

`steering.Grid(D, T)` is the grid itself, generic over 2 or 3 dimensions, for a
game that needs a neighbour search of its own. The boids example uses it.

## Determinism

An agent reads a snapshot of all agents, writes only its own row, takes
neighbours in grid order and breaks distance ties by slot. The solve uses
add, subtract, multiply, divide and square root, and `math.det` does the trig.
The state is the same for 0 and N workers and for two runs.

## Debug drawing

With `debug_draw = true`, or `steering.Steering.debug_draw` at run time, every
agent draws its radius, its neighbour range, an arrow of the preferred velocity
and an arrow of the safe velocity. In the editor the Scene view draws the same
for the selected entity, and the arrows show while the game runs.
`zig build steering2d -- --debug-draw` shows it in the example.
