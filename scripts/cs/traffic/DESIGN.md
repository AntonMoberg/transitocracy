# Animated streets in C#

The City view's moving cars, buses, trams, people and cyclists run in C#
(`TrafficCore`); GDScript keeps what is built once or rarely and what talks
to the rest of the game.

## Split

GDScript (built rarely, or talks to the game):
- `TrafficLanes` (scripts/simulation/traffic_lanes.gd): builds the lanes on a
  worker; the City view, signs and junction tool keep reading it.
- `Footways`: the sidewalks and crosswalks.
- `TransitFleet` planning (transit_fleet.gd): each line's round over the
  lanes (steps, stops, rails, tram zones), and `paths()` for parked cars.
- `ParkedCars`: the places trips start and end in. C# asks it through the
  layer's `p_*` bridge methods, on events only (a car pulls in or out).
- `TrafficLayer` (traffic_layer.gd): the node. Reads the simulation's
  samples per street (budgeted, only after the clock moved), the camera,
  and hands everything to the core; owns the MultiMeshes, which the core
  fills straight from its buffers.
- `PeopleLayer`, `BikeLayer`: their meshes, and the numbers the City view
  sets (forwarded to the core).

C# (every step, every frame):
- `Net`: the lanes as C# objects (`Lane`: way lanes, transit lanes and the
  curves through junctions, made when first driven), signs and lights,
  conflicts, turn shares.
- `TrafficCore`: cars (ids shared with buses, trams and cyclists), the
  counts from the simulation, trips, junction rules, parking moves, lots
  (yards), drawing and the motion blur.
- `Fleet`: buses and trams on the street (from the plans GDScript makes).
- `Walkers`: people; `Riders`: cyclists.
- `TrafficCore.Checks`: measurements the tests run through the core
  (junction rules, buses and trams, people), since they watch every step.

## Data in

- Lanes: `TrafficLayer.export_lanes` (on the build worker) flattens a
  TrafficLanes into packed arrays; `Net.From` reads them.
- Signs, lights and stop lines: `SetControls` when TrafficLanes' revision
  or stop lines change.
- Flows and queues: `SetSamples`, four floats per street (way pair).
- Footways: `TrafficLayer.export_footways`, read by `Footpaths.From`.
- Transit plans: `TransitFleet._export`, read by `Fleet.Sync`; new lanes
  hold the vehicles back (each keeps its place) till the next sync.

## Build

`dotnet build Transitocracy.csproj` (tests/run.sh does it first). The
editor builds it too.

## Identity across the boundary

- Way lanes: (way, lane); transit lanes have lane >= 100 (TrafficLanes
  TRANSIT_LANE). Curves: (from way, from lane, to way, to lane).
- Parking spots are GDScript Dictionaries, held by C# as Variants.

## Behaviour

Ported from the GDScript layer of commit d01a3e9 (perf/sim-scaling); the
same rules, similar not identical results (its own random numbers).
