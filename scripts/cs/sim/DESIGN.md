# The simulation's number crunching in C#

The traffic model stays in GDScript; the loops over every pair of
neighbourhoods and every road link run in C#. The kernels are stateless
calls, arrays in and arrays out, apart from the link step's setup and the
route table, so the model's code reads the same as before. They give the
GDScript's results to the decimal (the PR that moved them checked travel
times, trip tables, demand, queues and revenue on the same save).

## Split

GDScript (the model, and what talks to the game):
- `MultiScaleTraffic` (scripts/simulation/multiscale_traffic.gd): the state,
  the day and hour edges (in pieces, `prepare_step`), revenue, layers.
- `TripFlowCalculator`: the day's targets (workers, jobs, visits) and the
  hour shares by purpose; hands the tables to `Trips`.
- `RoadGraph`: road speeds, capacities, costs and the routing view
  (`routing_net`); `route_pairs` hands the search to `Routing`.
- `JunctionDelays.survey`: the junctions' waits in usual traffic, and which
  links' traffic a wait depends on (rebuilt when streets, controls or busy
  junctions change; about 200 ms in a grown region).
- `LocalStreetTraffic`: the districts' own streets (cheap: 0.15 ms a minute).
- `NeighborhoodDynamics`, growth, fiscal rules: game logic, per building.

C# (scripts/cs/sim):
- `Routing`: the shortest routes between every pair of neighbourhoods
  (Dijkstra from each origin's trip junctions, origins in parallel), with
  times and, if asked, the routes; travel times weighted over the day's
  trips (`WeightedTimes`).
- `RouteTable`: those routes, flat (link << 1 | direction per step), read
  only once made so forks share it. It also walks them each hour: `Load`
  puts the hour's cars on the links, `Added` sums what queues add between
  groups. Readers ask for a route with `Path` or `Uses`.
- `Trips`: the commute table (gravity, balanced to homes and jobs), the
  shopping and social tables (`Gravity`), the 24 hourly tables (`DayTables`),
  mode choice (`Shares`, `CarShares`, once a day), each hour's car demand
  (`HourDemand`) and the day's split by mode for the area summaries
  (`Choices`; previews with a focus or a traced line keep the GDScript path).
- `LinkStep`: a minute (or quarter hour) of the main roads' queues, with the
  junction waits of the last step's traffic, tolls and congestion fees.
  `Setup` takes what holds through an hour; `MultiScaleTraffic._link_step`
  makes it again for a new hour, and drops it when junctions or policies
  change.

## Rules

- Godot objects are made on the calling thread only; `Parallel.For` bodies
  work on plain arrays.
- Typed GDScript arrays (`Array[PackedFloat32Array]`) are filled with
  `assign` from what C# returns.
- Garbage that survives is what makes a collection pause long, and Godot's
  wrappers (`Variant` holding a string, array or dictionary, `StringName`,
  `Godot.Collections.Array`/`Dictionary`) each carry a finalizer. So:
  parameters and results are typed (`float[]`, `Vector2[]`, `int[]`, which
  cross without wrappers); a `Variant` made or read is disposed (`using var
  value = table[i]`, `using var value = Variant.CreateFrom(span)` before
  `rows.Add(value)`); dictionary keys and method names are cached statically
  (`TrafficCore.Keys`, `TrafficCore.Calls`); buffers that live across calls
  are reused. `GcStats` reports collections and pauses; the scaling benchmark
  prints them per speed.
- A step whose inputs did not change is not sent them again
  (`link_step_sent` in MultiScaleTraffic): GDScript packed arrays are shared,
  not copied on write, so what was sent is kept as a `duplicate()`.
- A GDScript scene script that fails to compile never calls `quit`: a tool
  run that hangs at start has a parse error.

## Measured (region with every town grown: 176 neighbourhoods, 2,946 links)

| | GDScript | C# |
|---|---|---|
| Minute step | 6.0 ms | 0.5 ms |
| Next day | 2.2 s | 0.66 s |
| Route search with paths | 342 ms | 17 ms |
| 24 hours of car demand | 337 ms | 29 ms |

`tools/sim_profile.gd` measures these on a saved scaling level.
