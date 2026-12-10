# Transitocracy: level-based views and UX overhaul

Status: Phases 0–2 implemented on the `levels` branch (Phase 2 in two commits: 2a mode choice and area summaries, 2b gateway-linked layers with speed as time step only); Phase 3 in progress (3a bus lines with preview on the 2D map done; after playtesting, the Neighborhood level was folded into a deep-zooming City level and stops snap to any street; 3b 3D City view done as a switchable mode of the City level, which will also take over the close-up building detail planned for the old Neighborhood 3D view; 3c tram and metro lines (tracks on main streets, tunnel or viaduct per metro leg, congestion slowing street-running lines) and info views (Traffic, Transit, Commute, Land use on keys 4–7), stops placed first and connected into lines, done; and "who uses this" flows for roads and lines done: Phase 3 complete); Phase 4 frame-time work done (City level renders only through the 3D view; the remaining State/Region work moved to Phase 8). **2026-12-08: the gameplay loop was revised (§8)**: start in one city, generate the world lazily as cities unlock, data-driven biomes, and infill growth in areas enclosed by the player's roads. The roadmap (§9) was reordered to match · Author: planning sessions, 2026-12-07 and 2026-12-08

## 1. Goal

The player designs **transit, policy and main roads**. The game builds the city around those decisions. Today one map has to handle every scale, from the whole state down to individual sidewalks, with continuous zoom and streaming LOD. That approach has made both the code and the UX hard to work with.

Instead, the game moves to **four discrete levels**. You click into a lower level and back out to a higher one:

```
State    ›  Region   ›  City                    ›  Neighborhood
2D map      2D map      3D, free cam, fixed tilt    Free 3D
```

Counties still exist as jurisdictions, with their own budgets and policies. They appear as an overlay and a selection in the Region view rather than as a separate level (see §4.2).

Each level has:
- its own camera, its own renderer and its own tools,
- a bounded area, so it can be loaded completely with no streaming LOD,
- a clear set of things the player does there. A level that can't name its own actions should be merged into a neighbor.

The **simulation** has only **three layers** (inter-city, city and neighborhood), connected through **gateways**. Region and State (and counties) are governance and aggregation views over the inter-city layer. They are not separate simulations.

---

## 2. Current UX problems

These come from the code, the README and `probe_shot_A_default.png` (Oct 2026, which predates the bottom toolbar, so some layout details have since changed):

1. **Developer controls are mixed into the game HUD.** Seed, Detail (32/256/768 cities), New map and From seed sit next to gameplay controls (`main.gd:_build_interface`).
2. **The simulation implementation shows up in the UI.** `Second / Minute / Hour / Day` modes (`main.gd:441`) plus a separate speed selector and an "Actual --" rate label. A player only needs pause and 1×/2×/3× speed.
3. **The state view is empty of meaning.** Mostly green terrain with labels like "REGION 7", and very little visible activity. Nothing pulls you in.
4. **Inspectors are walls of text.** Lists of links ("Region 2 · 0 people · 0 jobs") and long prose instead of numbers, small charts and actions.
5. **You have to read the README to discover features.** Double-click to stage an arterial, middle-drag to pan, choosing Above/Below at crossings, and so on.
6. **Growth needs constant approval.** "Development always needs player approval" contradicts the core idea that the game builds the city for you.
7. **There's no undo.** Road and park edits are committed with no easy way back.
8. **Feedback stops at "what" and never gets to "why."** A road shows as red, but you can't see who uses it, where they're going, or what alternatives they have.
9. **Transit barely exists.** Mode share is a fixed formula, `car_share = clamp(0.20 + 0.035·distance, 0.20, 0.90)` (`compact_traffic_calculator.gd:89`, `road_traffic_calculator.gd:115`). Rail is only planning markers. The game is called *Transitocracy*, so transit has to be the core system.

---

## 3. UX patterns to borrow from other games

These are patterns, not copies. Each is linked to how it would apply here.

| Source | Pattern | Use in Transitocracy |
|---|---|---|
| **SimCity 4** | Region view made of city tiles: click a tile to enter it, and the region summary updates when you leave | The core navigation model. Hovering a child area shows a summary card; clicking enters it. |
| **Cities: Skylines** | **Info views**: single-key full-screen overlays (traffic, transit, land value, noise) with the base map muted | One overlay system shared by every level: Traffic, Transit coverage, Commute time, Land use, Growth pressure, Finances |
| **Cities: Skylines** | Transit line tool: click stops in order, click the first stop to close the loop, and get a line panel with ridership and vehicles | The City-level line tool. Every line gets a color, a name and a line card. |
| **Cities: Skylines** | Road upgrade by dragging over an existing road | **Upgrade brush** for widening, adding bus lanes or tram tracks, removing parking |
| **Mini Metro / Mini Motorways** | Very few buttons, color carries meaning, drag to draw with instant feedback, calm clean visuals | Styling for the State and Region views. Transit lines are thick colored strokes. Drawing gives immediate feedback. |
| **A/B Street** | Edit lanes and see before/after trip times for real trips | **Impact preview**: every edit shows its change in travel time, ridership and cost *before* you commit |
| **Transport Fever / NIMBY Rails** | Line manager with frequency, vehicles, ridership by hour and profit | Line card plus a **Lines** ledger panel |
| **Democracy / Frostpunk** | Policies as cards with visible trade-offs and lag time | Policy cards per jurisdiction, such as congestion pricing, parking caps, upzoning near stations and fares |
| **Anno** | Rich hover tooltips with breakdowns ("why is this number what it is?") | Every number in the UI can be hovered for its breakdown |
| **Islanders / Townscaper** | Tactile feel: snappy placement, soft animation, satisfying sound | Smooth transitions between levels, satisfying placement, buildings visibly rising |
| **Cities: Skylines (Chirper)**, **Tropico** advisors | A light stream of citizen and advisor messages | A **news ticker** for problems and wins, each with a "show me" button that jumps the camera there |

### UX principles for this project

1. **Every level has its own actions.** One toolbar per level, at most about 6 primary tools.
2. **Preview before you commit.** Cost, travel time change, ridership change and people affected are shown for every edit.
3. **Undo everything** that happened in the last N actions or the last in-game day (refund while it's still unbuilt).
4. **Hover, then click.** Hovering shows a summary card; clicking opens the inspector or enters the area.
5. **Answer "why."** Every road, line and area can show "who uses this" as a selected-link flow display.
6. **Numbers over prose.** Inspectors use key figures, sparklines and actions, and put long text behind tooltips.
7. **Teach in context.** Tool hints appear in the toolbar while a tool is active, so the README isn't required.
8. **Menus are separate from gameplay.** Seed, map size and generation go on a New Game screen.

---

## 4. Level design

### 4.1 Navigation

- **Enter** a child area: click the area (or its card) and press Enter, double-click it, or scroll in past the level's minimum zoom. There's a short dead zone so you don't change level by accident.
- **Leave** to the parent: press Esc or Backspace, click the breadcrumb, or scroll out past the maximum zoom.
- **Breadcrumb** at top left: `New Meridian › Coastal Region › Harbor › Old Port`. Each crumb opens a dropdown of sibling areas so you can jump sideways.
- **Transition:** an animation of about 350 ms that zooms toward the clicked area and crossfades between the two renderers, so you always know where you are.
- **Context ring:** neighboring areas are drawn faded or desaturated at the edges, so a city never looks like an island. Clicking a neighbor jumps to it.
- **Minimap** in the corner shows where the current area sits within the state.
- Each level clamps zoom to a small range (roughly 3–4×) and supports panning within its area plus a margin.

### 4.2 The four levels

| Level | View | Shows | Player actions | Mostly automatic |
|---|---|---|---|---|
| **State** | 2D top-down map in a minimal style | Cities as circles sized by population, highways, commuter rail, region outlines; flows as desire-line bands | State budget and taxes, highway program, state policy cards, grants to regions | Settlement growth, region economies |
| **Region** | 2D top-down map | Built-up land-use fills, cities, highways, inter-town arterials, commuter rail, commuter flows; county borders as an overlay; no local streets | **Commuter rail** lines and stations, highways and interchanges, arterials between towns, growth corridors and urban boundaries, regional and county policy (click a county to open its inspector) | District placement |
| **City** | **3D, free camera with fixed tilt**: pan, zoom, free yaw rotation, perspective, pitch locked at about 55° | Building massing per parcel, arterials and collectors, transit lines and stops, flow particles on major roads | **Bus, tram and metro** lines, arterials and collectors, road upgrades (lanes, bus lanes, tram tracks), zoning policy areas (upzone or downzone, mixed use, parking caps), parks, fares | Individual districts, building growth |
| **Neighborhood** | **Free 3D camera** (orbit, WASD, ground-level option) | Full buildings from the building inventory, lanes, sidewalks, stops, cosmetic agents | Stop placement and design, street cross-sections (lanes, bike lanes, parking, trees), intersection control, local parks, plaza or pedestrian conversions | Parcels and buildings |

**Why four levels and not five:** a state has 16 regions and 64 counties, so a region is about 160 km across, which is metro scale. That's the natural scale for both commuter rail and highways. A separate County level would show the same map with the same tools, only clipped smaller. Counties keep their jurisdiction role: their fiscal data, policies and boundaries live in the Region view as an overlay and inspector. The 2D levels stay north-up with no tilt or rotation.

**Initial transit modes (all four from the start):**

| Mode | Edited at | Runs on | Notes |
|---|---|---|---|
| Bus | City | Existing roads; shares traffic unless it has a bus lane | Cheapest, flexible; slows in congestion |
| Tram | City | Tracks on streets (road upgrade) or own right-of-way | Higher capacity; takes road space |
| Metro | City (lines may continue into neighboring cities in the same region) | Grade-separated tunnel or elevated | Expensive; unaffected by traffic |
| Commuter rail | Region | Own corridor, routed over terrain with the existing corridor planner | Links towns to city centers; station sites become growth magnets |

### 4.3 Shared UI shell (all levels)

```
┌───────────────────────────────────────────────────────────────────────┐
│ Breadcrumb ›  ›  ›              Date · ⏸ ▶ ▶▶ ▶▶▶      $ Funds  ☺ Mood │ top bar
├───────────────────────────────────────────────────────────────────────┤
│ Info view toggles (keys 1–6)                         ┌─────────────┐   │
│                                                      │ Inspector / │   │
│                      Level view                      │ hover card  │   │
│                                                      └─────────────┘   │
│ ┌minimap┐                                    [news ticker · show me]  │
├───────────────────────────────────────────────────────────────────────┤
│  Level toolbar (≤6 tools)  │  tool options / live hint  │ Undo  Redo  │ bottom bar
└───────────────────────────────────────────────────────────────────────┘
```

- **Top bar:** breadcrumb, a single clock with pause and three speeds (the Second/Minute/Hour/Day modes go away), funds with a daily trend, approval rating.
- **Info views:** the same set at every level, each aggregated to that level's grain.
- **Inspector:** a header (name, type, key figures), three tabs (Overview · Flows · Policy), and a sparkline for every metric.
- **Ledgers:** separate panels for Lines, Budget, Policies and Projects (under construction), each sortable, with each row jumping the camera to its item.

---

## 5. Simulation architecture

### 5.1 Three simulation layers connected by gateways

```
Inter-city layer  (State/Region views)
  nodes: city gateways · links: highways, regional arterials, rail
  demand: city-to-city OD (gravity on aggregated pop/jobs + access)
  cadence: once per in-game hour band (AM peak, midday, PM peak, night)
        │  ▲
  boundary flows down: trips entering/leaving each city gateway, by mode & hour band
  summaries up:        city pop/jobs, gateway travel times, mode shares, congestion
        ▼  │
City layer  (City view)
  nodes: neighborhood gateways + city gateways · links: arterials, collectors, transit lines
  demand: neighborhood-to-neighborhood OD + external trips from the inter-city layer
  mode choice: car / transit / walk-bike via generalized cost (time, fare, parking, wait)
  cadence: hourly for all cities (cheap, aggregate); more often for the viewed city
        │  ▲
  boundary flows down: trips per neighborhood gateway and stop, by mode
  summaries up:        neighborhood capacity, access times, stop boardings
        ▼  │
Neighborhood layer  (Neighborhood view, only while viewed)
  local streets, stops, blocks; distributes flows to blocks
  cosmetic agents spawned from flows (cars, buses, pedestrians) for visuals only
```

### 5.2 Rules

- **One owner per quantity.** Population and jobs come from neighborhoods (`neighborhood_data.gd`). OD demand belongs to the layer that contains both ends. Link volumes belong to the layer that owns the link's road class. Higher levels only *sum* these values, and lower levels only *split* them.
- **Edit ownership follows road and transit class.** Highways, inter-town arterials and commuter rail are edited at Region (the State view shows the highway program but edits jump to Region). City arterials, collectors, bus, tram and metro at City. Local streets, stops and cross-sections at Neighborhood. Features owned by a higher level appear read-only at lower levels, with a "jump to owner level" button.
- **One clock.** The game time only advances, and each layer updates on its own cadence. This replaces the four mode-specific code paths in `multiscale_traffic.gd` (`change_mode`, `_advance_compact_day` and so on).
- **Mode choice is real from the start.** Every OD pair gets a generalized cost per mode; a logit split replaces the fixed `car_share` formula. Even before the transit tools exist, walking and a baseline bus give non-car shares meaning.

### 5.3 Data contract (new)

```gdscript
# scripts/sim/gateway.gd
class_name Gateway
var id: int
var layer: int            # INTERCITY / CITY / NEIGHBORHOOD
var inner_area_id: int    # jurisdiction id of the area it belongs to
var outer_area_id: int    # parent/neighbor area it connects to
var road_node_id: int     # -1 for transit-only gateways (stations)
var modes: int            # bitmask CAR | TRANSIT | WALK

# scripts/sim/gateway_flow.gd
var gateway_id: int
var band: int             # AM / MID / PM / NIGHT
var mode: int
var inbound: float
var outbound: float
var travel_time_s: float  # generalized cost seen across this gateway

# scripts/sim/area_summary.gd    (one per jurisdiction, every level)
var population: int
var jobs: int
var households: int
var mode_share: PackedFloat32Array      # car / transit / walk
var avg_commute_min: float
var congestion_index: float
var transit_coverage: float             # share of residents within 400 m of a stop
var fiscal: Dictionary                  # revenue / expense breakdown
var history: Dictionary                 # rolling 30-day sparkline series
```

The existing `neighborhood_gateway_node_ids`, `city_hub_node_ids` and `city_highway_access_node_ids` in `region_data.gd` become the starting point for gateway generation.

---

## 6. Rendering per level

| Level | Renderer | Source data | Approach |
|---|---|---|---|
| Neighborhood | `Node3D` scene | `building_inventory` footprints and floors, `street_cross_section`, `parcel_geometry`, terrain heights | Extrude footprints into low-poly stylized buildings, using MultiMesh for repeated elements (trees, lamps, cars). Load the whole neighborhood plus a ring of simplified neighbors. |
| City | Same 3D pipeline with a fixed-tilt perspective camera rig (pan, zoom, yaw; pitch locked) | Same, at a lower level of detail | Buildings as massing boxes per parcel or block, simple road ribbons, transit lines as raised colored ribbons. A single build of the whole city, rebuilt per block when something changes. |
| Region | 2D, top-down (`Node2D` or a single baked mesh) | `map_geometry` builders, area summaries | One bake per region when entering. Land-use fills, arterials and up, rail, county borders. No tiling. |
| State | 2D, top-down | Area summaries, road graph, transit network | Minimal style: area fills by metric, cities as circles, flows as bands, transit as thick lines |

Because every view is bounded, the **quadtree, tile streaming, GPU upload budget, cache eviction and LOD fade** are all no longer needed.

---

## 7. What happens to existing files

### Keep (core generation and data; light changes at most)
`terrain_generator`, `terrain_data`, `mainland_shape`, `river_geometry` (sim), `shore_query`, `land_query`, `water_exclusions`, `state_geography`, `settlement_generator`, `settlement_boundaries`, `region_generator`, `region_setup`, `road_network_generator`, `regional_route_plan`, `regional_road_cleanup`, `terrain_route_planner`, `road_graph`, `road_topology`, `road_terrain`, `road_node_data`, `road_link_data`, `urban_street_graph`, `grid_family_layout`, `city_street_plan`, `street_layout*`, `street_cross_section`, `parcel_geometry`, `building_inventory`, `municipal_parks`, `park_streets`, `jurisdiction_data`, `neighborhood_data`, `region_data`, `region_snapshot`, `fiscal_calculator`, `calendar_clock`, `generation_progress`.

### Adapt
| File(s) | Change |
|---|---|
| `multiscale_traffic*.gd`, `multiscale_day_calculator`, `multiscale_week_buffer`, `compact_*`, `road_traffic_calculator`, `trip_flow_calculator`, `local_street_traffic`, `urban_routing`, `accessibility_calculator` | Merge into the three gateway-linked layers in `scripts/sim/` with a single clock and mode choice |
| `development_planner`, `graph_growth_planner`, `development_budget` | **Automatic growth by default**, driven by demand, access and policy areas. Approval only for large projects or flagged conflicts. |
| `road_planner`, `road_land`, `road_build_plan`, `road_draw_tool` | Keep the logic; restrict tools to the level that owns each road class; add undo records |
| `main.gd` (2.9k lines) | Split into `GameController` (sim and workers), `LevelStack` and one controller per level |
| `game_hud.gd`, `development_controls.gd`, `flow_timeline.gd` | Rebuild into the shared shell (§4.3). The flow timeline becomes a sparkline component. |
| `map_geometry`, `map_style`, `street_detail_geometry`, `interchange_geometry`, `ui/river_geometry`, `street_labels` | Keep as geometry builders for the 2D and 3D views, without tiling |

### Retire (after replacement views ship)
`region_map.gd` (3.5k lines), `map_chunk_renderer`, `map_terrain_layer`, `terrain_detail_tile`, `cartographic_tile`, `urban_map_layer`, `generation_preview` (replaced by the new loading screen), and the tests tied to them: `map_*_smoke`, `map_render_frames`, `map_detail_latency`, `map_refinement_smoke` and others.

### New
```
scripts/levels/   level_stack.gd, level_view.gd (base), state_view.gd, region_view.gd,
                  city_view.gd, neighborhood_view.gd, level_transition.gd,
                  camera_2d_rig.gd, camera_tilt_rig.gd, camera_free_rig.gd
scripts/sim/      sim_clock.gd, gateway.gd, gateway_flow.gd, area_summary.gd,
                  intercity_layer.gd, city_layer.gd, neighborhood_layer.gd,
                  mode_choice.gd, transit_network.gd, transit_line.gd, transit_stop.gd,
                  growth_director.gd, policy_card.gd, undo_stack.gd
scripts/ui/       top_bar.gd, breadcrumb.gd, level_toolbar.gd, inspector.gd, hover_card.gd,
                  info_views.gd, impact_preview.gd, news_ticker.gd, minimap.gd,
                  ledgers/{lines,budget,policies,projects}.gd, main_menu.gd, new_game.gd
scenes/           main_menu.tscn, game.tscn, level views as scenes
```

---

## 8. Gameplay loop: start small, grow the world (revised 2026-12-08)

Up to now a new game has generated a whole state (32, 256 or 768 municipalities, about a minute of generation) and dropped the player into it. Phases 0–4 made the levels work, but this exposed the deeper version of problem 3 in §2: most of the map has nothing for the player to do yet. The revised loop:

1. **Start in one town** (about 20–50k people) in a forgiving biome (coastal plain or river valley). Only the City level exists. There is no Region or State view and no breadcrumb above the city.
2. **Neighbouring cities are visible but locked.** They grow on their own and exchange commuters with your town through gateways.
3. **Milestones unlock neighbours one city at a time,** in the same county or the next one. Unlocking generates more of the world beyond them.
4. **Milestones also unlock tools,** so the early game has few tools and few views.
5. **The player draws the frame and the city fills it in.** Arterials, collectors and transit decide where growth goes; areas enclosed by them develop by themselves, and the player can stop or change that.
6. **Higher levels appear when they have content.** Region appears with the first joined neighbour, State when the joined cities span two regions.

### 8.1 World model: provinces generated outward

**Two scales of generation.**

| Scale | What | How it is generated | Stored? |
|---|---|---|---|
| Fine | Local relief, gullies, ground and vegetation texture, small streams | Pure function of seed + position (noise), at any time | No, recomputed |
| Macro | Biome, base elevation, ridges and passes, drainage (rivers, lakes), coastline, settlement sites, jurisdictions | Per **province**, under constraints from provinces that already exist | Yes, in the save |

**Province:** the unit of macro generation, a cell of about 40 km on a jittered grid (the same seed + grid scheme as `state_geography.cell_site` / `cell_grid_at_point`). A province is also a **county**: one jurisdiction holding 2–6 settlement sites. The unit the player unlocks is a single **city** inside a province.

**Frontier rule:** macro generation always runs **one ring of provinces ahead** of what is revealed. Revealed provinces are those containing a joined or discovered city. When a city joins, its province and the provinces next to it are revealed, and the next ring is generated on a worker.

**Constraints a new province must meet** (taken from its generated neighbours):
- **Elevation:** shared border samples are fixed; the new province blends into them over a margin of about 4 km.
- **Biome adjacency:** see §8.2.
- **River obligations:** a river that leaves a generated province into an ungenerated one is recorded at the border (position, flow, water level). The new province must carry it downhill to the sea, a lake or a larger river. A river entering from an ungenerated province sets a minimum catchment that the upstream province must later supply (by merging tributaries before the border). Obligations are checked by a test across many seeds and unlock orders.
- **Coastline:** a low-frequency "continentalness" field, a pure function of seed + position, decides land and sea. Coasts therefore always continue across province borders. Each province's shoreline is then refined locally (bays, headlands, beaches or cliffs by biome).

**Unlock order may change the world.** Two players with the same seed who unlock in different orders can get different maps. This is accepted: the rules guarantee coherence, not reproducibility, and generated provinces are saved. Making it order-independent while keeping rivers coherent would be far more complex.

**Regions** are groups of 4–6 provinces formed as they are generated: a new province joins the region of its largest generated neighbour unless that region is full, in which case it starts a new region.

### 8.2 Biomes

A biome is **one row of data** (`scripts/world/biomes.gd`): terrain parameters, water rules, settlement rules, rendering palette and adjacency tags. Adding a biome means adding a row, not writing code.

| Biome | Terrain | Water | Settlements and gameplay |
|---|---|---|---|
| Coastal plain | Low, gentle | Estuaries, beaches, low cliffs | Large port cities; flat and cheap to build. **Start biome.** |
| River valley | Broad floodplain between low ridges | One major river, meanders and oxbows | Linear towns along the river; bridges matter. **Start biome.** |
| Rolling farmland | Low hills | Small streams, ponds | Sparse small towns; cheap rail |
| Prairie / steppe | Very flat, long horizons | Few, slow rivers | Widely spaced grid towns; long straight corridors |
| Wetland delta | Flat, barely above the sea | Braided channels, marsh, lagoons | Land is scarce and costly to drain; causeways and ferries |
| Forested uplands | Medium, dissected hills | Many creeks, reservoirs | Small towns in valleys; tunnels pay off |
| Lake district | Hummocky, glacial | Chains of lakes with outflows | Constrained land; causeways and ferries |
| Mountains | Ridged ranges with **passes** | Headwaters, gorges, snow | Few sites; corridors must use passes; viaducts and tunnels are expensive |
| Fjord coast | Steep walls dropping into the sea | Long sea inlets | Narrow shore towns; crossing an inlet is a major project |
| Arid mesa / canyon | Plateaus cut by canyons | Rare rivers in deep canyons | Towns on rims or canyon floors; bridges span canyons |

**Assignment rules** (a light constraint solver over the province graph, in generation order):
- Each biome has an **elevation band** (low, mid, high) and a **moisture band** (dry, temperate, wet). Neighbours may differ by at most one band on each axis. For example, mountains never touch the coast directly, except as a fjord coast.
- Some biomes have extra rules: a **fjord coast** needs mountains inland and sea; a **wetland delta** needs the sea and an incoming major river; an **arid mesa** needs the dry band.
- Within the allowed set, the pick is weighted by two pure noise fields (elevation tendency and moisture) and by the size of the river obligations entering the province.
- If nothing fits, the solver uses a **transition biome** (rolling farmland or forested uplands), which can sit next to most biomes.
- Biomes blend over the border margin. Elevation, palette and vegetation are interpolated so borders never show as lines.

### 8.3 Terrain quality for the 3D view

The terrain was built to read as a 2D map: a 2 km elevation grid, lakes stamped in as ellipses, rivers drawn as flat ribbons and mountain ranges stamped onto noise. In perspective these look flat. Changes:
- **Relief:** the macro drainage grid stays coarse (about 2 km). The visible surface adds position-pure detail at about 250 m: ridged and domain-warped noise for mountains, softer noise for hills, amplitude set by biome. The exact resolution is decided by measurement in Phase 5.
- **Passes:** placed on purpose as saddles between ranges; `terrain_route_planner` prefers them, so highways and rail visibly go through them.
- **Rivers carve their valleys.** The drainage network is computed first; the terrain is then lowered around each river (channel, banks, a floodplain whose width depends on stream order). Water surfaces slope downhill along the river instead of sitting at a fixed level.
- **Lakes come from depression filling** (the priority-flood code in `_make_drainage` already does this), so their shapes follow the terrain, each with an outflow river.
- **Light erosion:** a cheap erosion pass per province (or analytic erosion noise) gives slopes drainage texture.
- **Sea:** a depth gradient, shallow-water colour near the shore, and beaches or cliffs by biome and slope.
- **Shading:** slope-based rock, a snow line and vegetation by biome, and a water shader with depth tint and shoreline foam.

### 8.4 Cities: hidden, discovered, joined

| State | What the player sees | Simulation | Generated detail |
|---|---|---|---|
| Hidden | Nothing (fog) | None, or only a pending site | Macro only, if in the generated ring |
| Discovered | Faded on the edge of the City view and later on the Region map, with name, population and growth trend | **Aggregate growth** (below), trips through its gateway | Footprint and summary only, no streets |
| Joined | A full city you can enter and edit | Full city layer | Streets, parcels, buildings |

**Locked cities grow on their own.** They follow the same growth rules as joined ones, but in aggregate: the built-up footprint grows outward along their arterials, with population and jobs to match, and no streets or buildings are generated. Their growth rate rises with their **access to joined cities**, so connecting a neighbour by road or transit makes it grow, and that growth moves you towards its unlock milestone.

**Joining a city** runs on a worker with a progress bar: it generates its streets and buildings to fit the footprint it has reached (as `starter_fabric` does for starting cities today), stitches its border with the joined city next to it (`city_border_seams`), reveals its province, and generates the next ring.

**Unlock conditions** combine a connection and a milestone, for example "a road or transit line reaches Millbrook" plus "your network has 30% transit mode share" or "40k people". A city in another county is unlocked by milestones only for now. A political or budget step (the county agrees, you take on its budget) is a possible later addition.

### 8.5 Development: the player draws the frame, the city fills it

Today growth is **proposal → approval**: `graph_growth_planner` ranks candidate districts, and the player opens Zoning, reviews them, sets the grid, character and land use, and approves and funds them. This is problem 6 in §2, and it is busywork. The new model:

1. **Enclosed areas become development areas.** The city's arterials and collectors (generated or built by the player), water, steep slopes and the city boundary split the land into **areas** (faces of that planar network). An area **qualifies** for development once at least about 70% of its edge is road frontage or a natural edge, and at least one side has a built road. Open sides get a provisional edge street. Areas larger than about 1 km² are split by automatic collectors.
2. **Infill is opt-out.** When an area qualifies and there is demand, a suggestion appears on the map and in the news ticker ("Riverside: mid-density residential, ~2,400 people, $1.2M"). It **starts by itself after a few in-game days** unless the player pauses, edits or rejects it. A global **Pause growth** switch stops all of it. When funds run low, suggestions wait in a queue.
3. **Policy areas replace per-district plans.** The player paints zoning policy areas (density cap, use mix, neighbourhood character, parking rules); every infill inside them follows that policy. The existing plan editor stays as **Edit this area** for fine control.
4. **Transit drives demand.** Accessibility from stops and stations raises demand and the default density of nearby areas, so a new tram line makes the areas along it fill first.

The street lattice, stable block addresses, phased street construction and neighbourhood character system all stay. What changes is the **planning unit** (an area enclosed by the road network instead of a block cluster proposed by the planner) and the **default** (growth happens unless stopped).

### 8.6 Tools unlocked by milestones

| Stage (example milestone) | Unlocks |
|---|---|
| Start: one town | Arterials and collectors, bus lines, zoning policy paint, parks |
| Small city (30k people) | Tram, road upgrades (bus lanes, widening), Edit this area |
| Growing city (transit share 20%) | Upzoning near stations, parking caps, pedestrian zones |
| First neighbour joined | Region view, commuter rail, highways and interchanges |
| Larger metro (250k across joined cities) | Metro, congestion pricing, county policy |
| Second region | State view, intercity rail, state policy |

Numbers are placeholders for playtesting. Each unlock appears in the news ticker with a short "try it" hint (principle 7, teach in context).

### 8.7 What changes in existing code

| File(s) | Change |
|---|---|
| `mainland_shape`, `state_geography` | A fixed outline split top-down becomes a continentalness field plus provinces built bottom-up; `STATE_LAND_AREA_KM2` goes away |
| `terrain_generator`, `terrain_data` | Generation per province with border constraints and river obligations; biome parameters; carved rivers, filled lakes, finer visible relief. `land_polygon`, `bounds` and the global grids become a growable world extent made of provinces |
| `settlement_generator`, `settlement_boundaries`, `region_generator`, `region_setup` | Run per province; settlement sites by biome; regions formed as provinces are generated |
| `road_network_generator`, `regional_route_plan` | Highways and inter-town roads built only between joined cities; corridors to discovered cities reserved through passes |
| `development_planner`, `graph_growth_planner`, `development_budget` | Areas enclosed by the road network, opt-out suggestions, policy areas, queue when funds are low |
| `level_stack`, `main_menu` | Levels gated by progression; the World detail choice goes away (New Game takes only a seed) |
| `area_summaries`, `sim_layers` | Discovered cities as aggregate gateway sources with their own growth |
| New: `scripts/world/` | `biomes.gd`, `province.gd`, `province_generator.gd`, `world_frontier.gd`, `river_obligations.gd`, `city_unlocks.gd`, `milestones.gd` |

---

## 9. Phased roadmap

Every phase ends with a playable build. Work on a branch (`levels`) and keep `main` playable.

### Phase 0: Menus separated from gameplay (small, quick win)
- A main menu and New Game screen (seed, map size, preview). Remove Seed, Detail, New map and Quit from the in-game HUD.
- One clock: pause and three speeds. Hide the Second/Minute/Hour/Day modes and pick the mode automatically under the hood for now.
- **Done when:** a new player can start a game without seeing any developer controls.

### Phase 1: Navigation shell
- Add `LevelStack`, the `LevelView` base class, breadcrumb, transition, minimap, hover cards and the top and bottom bars.
- **Temporary:** each level wraps the existing `RegionMap`, clamped to the area's bounds and zoom range, with level-specific layers and tools. Discrete navigation works right away without new renderers.
- Undo stack for road, park and policy edits.
- **Done when:** you can go State → Neighborhood and back with only clicks, Esc and the breadcrumb, without getting lost.

### Phase 2: Simulation restructure
- Add `Gateway`, `GatewayFlow` and `AreaSummary`; the three layers; `SimClock`; logit mode choice (car, walk, baseline bus).
- Port the existing traffic results onto the layers, and compare against the old totals for three seeds (within ±10% of total vehicle-km).
- Compute `AreaSummary` for every jurisdiction and display it in the inspectors and hover cards.
- **Done when:** the old four-mode code paths are deleted, and inspectors at every level show mode share, commute time and congestion with sparklines.

### Phase 3: Transit and City view (the core gameplay)
- City view in 3D with the fixed-tilt camera (pan, zoom, free rotation; massing, road ribbons).
- Line tool for bus, tram and metro: click stops, close the loop, line card, frequency and vehicles, fare, ledger. Trams require a track upgrade on the street (or their own right-of-way); metro chooses tunnel or elevated per segment, with cost shown.
- Each mode has its own speed, capacity, cost and congestion behavior in mode choice.
- Impact preview for lines and roads: Δ commute time, Δ ridership, Δ car trips, cost.
- Info views: Traffic, Transit coverage, Commute time, Land use.
- Selected-link and selected-line "who uses this" flows.
- **Done when:** adding a bus line visibly shifts mode share, and the preview predicted that shift.

### Phase 4: 2D views for upper levels and retiring the old renderer
- State and Region views as bounded 2D bakes in a minimal style, with the county overlay and inspector in Region.
- Commuter rail tool at Region: draw the corridor over terrain (reusing `terrain_route_planner`), place stations, set frequency. Stations feed growth priority.
- Highway and inter-town arterial tools move to Region.
- Delete `region_map.gd`, the chunk renderer, terrain tiles and their tests.
- **Done when:** the old renderer is gone, and frame time at each level is < 8 ms p95 on the reference machine.

**Phase 4 progress and findings (2026-12-08).** `tools/level_frame_benchmark.gd` measures frame time per level while the camera moves (`--playing` keeps the clock running, `--bisect` hides map layers one at a time). The 2D map was not slow because of its renderer:
- The minimap refilled the whole state outline (~1,700 points, 6.4 ms to triangulate) on every camera move. Its view outline is now a separate layer.
- Level borders were redrawn as antialiased lines every frame. They are now a retained layer moved by a transform and redrawn only past ±25% zoom (info-view fills likewise).
- The simulation ran a full Minute step (~9 ms: 5.6 ms links, 3.2 ms local streets) on every frame, however few game seconds it covered. It now waits for a whole step (60 s in Minute mode, 15 min in Hour mode), and the clock shows the credit in between.

Result on the small map: p50 / p95 of 3.3 / 5.1 ms (State), 3.2 / 4.9 ms (Region), 3.8 / 6.9 ms (City 2D), 2.8 / 4.2 ms (City 3D); 2–3 ms while playing.

**Still to do in Phase 4:**
- ~~2D City view as the 3D view from above.~~ Done (2026-12-08): the City level renders only through `city_view_3d.gd`. Its top view is an orthographic camera looking straight down that follows the 2D map's camera, so the map's tools, borders, labels and selections draw on top in place, with the map's own world drawing turned off (`world_hidden`). V tilts it. Live traffic, colour per lane and direction from a texture, moved to the 3D view. Still on the old map at City level: its feature data (the 3D streets are built from it) and the tool overlays.
- ~~Split the first simulation step of each game hour.~~ Done (2026-12-08): the hour summary, the new hour's demand and loading local streets are spread over the frames between steps; the worst step is now ~16 ms.
- **Moved to Phase 8:** the State and Region views baked on entering, the commuter rail tool, and the highway and arterial tools at Region. With the revised loop (§8) those levels only appear once the player has joined neighbours, so they are built together with progression. Deleting the old renderer goes with them.

Phases 5 and 6 do not depend on each other. Phase 6 changes how the game feels the most, so it can go first.

### Phase 5: Terrain and biomes (in today's fixed world)
- Data-driven biomes (§8.2) assigned over today's map with the adjacency rules, blended at borders.
- Finer visible relief, passes, carved river valleys with sloping water, lakes from depression filling, coast by biome (§8.3).
- 3D shading by slope and biome, sea depth gradient, water shader.
- Done in the current fixed world so it can be judged and tested before generation becomes lazy.
- **Done when:** each biome appears on at least one of three test seeds, every river flows downhill to the sea or a lake, highways use passes, and the 3D City view still meets the 8 ms p95 frame budget.

### Phase 6: Infill development
- Areas enclosed by the road network, qualification rule, provisional edge streets, automatic collectors in large areas (§8.5).
- Opt-out suggestions with a countdown, Pause growth, a queue when funds are low.
- Zoning policy paint; the plan editor becomes Edit this area.
- Demand and default density raised by transit accessibility.
- **Done when:** a player who draws a loop of arterials sees the enclosed area develop without opening Zoning, and a tram line makes the areas along it fill first.

**Phase 6 progress (2026-12-08).** Areas enclosed by the road network, district pieces and opt-out infill are done; the old sector proposals (`graph_growth_planner.gd`) and their tests are removed. How it works:
- `development_areas.gd` rasterizes a window around each town's built-up land at 60 m (roads, built districts, water and steep ground as barriers), closes gaps under about 400 m, labels the open areas and measures each edge. An area qualifies at ≥ 70% enclosure, ≥ 10% access-road edge and ≤ 6 km². Its traced outline is grown to the road centrelines and cut by the roads and districts around it.
- `area_growth_planner.gd` picks a street chart (the city grid if the main frontage is within 8° of it, else a grid turned to that road), splits the area into chart-aligned pieces of 8 × 12 blocks (slivers join a neighbour) and lays each out with `GridFamily.fill`. Results are cached per city and stamped by the roads and districts in its window: an unchanged world refreshes in ~20 ms, a road edit in one town in ~0.5 s (was ~3 s for 19 towns).
- `infill_director.gd` gives each new suggestion a 3-day countdown, then starts it in the daily step when the city has demand (< 12% empty homes or jobs), funds and fewer than 2 districts under construction. Zoning lists suggestions with their status and offers Start now, Pause/Resume, Reject and Pause all growth.
- Finding: in a generated world most towns sit inside their own arterial frame, and the regional roads around them enclose large open areas, so about a third of towns have suggestions at the start and the rest grow once the player draws a frame.

**Still to do in Phase 6:** zoning policy paint (replacing per-district land-use settings as the main lever; superseded by policies in `organic_growth_plan.md`), transit accessibility raising demand and default density, and showing paused, rejected and counting-down suggestions differently on the map.

### Phase 7: Province world and a one-city start
- Continentalness field, provinces on a jittered grid, the frontier ring, border constraints, river obligations (§8.1).
- New Game generates the start province and one ring; the start city is in a coastal plain or river valley (§8.4).
- Discovered cities with aggregate growth and gateway trips; joining a city on a worker; next ring generated on join.
- Save and load of generated provinces (needed from here on, as the world now depends on play).
- **Done when:** a new game starts in one town in well under the current ~1 minute, joining a neighbour adds its province and ring without a pause in play, and a test of many seeds and unlock orders finds no broken rivers, coastlines or border seams.

**Phase 7 is done in two steps (decided 2026-12-08).** Measuring a 32-city world (50 s) showed where the time goes: terrain and settlement sites for the whole state take about 9 s; the rest is detail for 20 starting towns (regional and city roads 22 s, development suggestions 10 s, buildings 7 s).
- **7a: one-town start with lazy city detail.** Terrain and settlement sites are still generated for the fixed state. Each city gets a status: **Joined** (yours to edit), **Discovered** (visible, simulated, grows on its own, locked) or **Hidden** (a site only: no people, streets or roads). A new game joins one town in a coastal or river setting and discovers the inhabited towns near it. Only those get streets, buildings and roads; the countryside road network covers only the revealed area. Joining a discovered town (on a worker) discovers the towns around it, builds their streets and buildings and connects them by road. Region and State cannot be entered until joined cities span them.
- **7b: province world.** The fixed state outline is replaced by provinces generated outward with a continentalness field, border constraints and river obligations; save and load.

**7a result.** Done (c53d9d6): a 32-municipality world starts in ~20 s; joining takes ~13 s on a worker, mostly because towns in the fixed state are 70–200 km apart.

**7b design (2026-12-08).** Compared with §8.1, one simplification: **everything except drainage is a pure function of seed and position**, so province borders need no blending and generation order cannot change them.
- **Provinces** (`scripts/world/province_grid.gd`): jittered 40 km grid, cell polygons by the same bisector clipping as `state_geography.cell_polygon`. A province is a county; it holds the settlement sites inside it. Pure: site, polygon, neighbours, province at a point.
- **Land and sea** (`scripts/world/continent.gd`): continentalness `c(p)` from low-frequency noise plus a bias that keeps the start area coastal. Land is `c > 0`. A coastline is the `c = 0` contour, traced per province (marching squares at ~0.25 km), so coasts continue across borders exactly. Distance to the coast for the elevation ramp is approximated from `c` and its gradient.
- **Elevation**: today's broad/hills/ridges noise plus mountain ranges placed on their own jittered ~150 km grid (pure; ranges cross provinces freely), ramped to sea level by coast distance. Lakes are stamped per province, away from its border, so the field stays local.
- **Growable terrain**: `TerrainData` keeps its single grid, re-allocated to the bounding box of the generated provinces as the world grows. Old cells keep their values (pure), new cells are computed; cells of ungenerated provinces are marked unknown.
- **Rivers with obligations** (`scripts/world/drainage.gd`): flow directions are fixed once computed. A cell is **settled** when its path reaches the sea or a lake, or **pending** when it ends at the frontier (the river leaves into unexplored land). When provinces are added, priority-flood runs over the new cells only, seeded from the sea, settled old cells and the new frontier. Pending old cells flow into new cells, whose paths must reach a seed, so no cycle can form and every river ends at the sea, a lake or the frontier. Widths grow with catchment except inside revealed provinces, where river geometry is frozen (bridges and buildings depend on it).
- **Frontier**: generated = revealed + one ring. Revealed = provinces holding a joined or discovered town. The state polygon (`jurisdictions[0]`) becomes the generated land; it grows on join.
- **Jurisdictions and towns**: a province becomes a County with 2–6 sites scored as today (harbour, river crossing, valley junction, lowland); city polygons are the site Voronoi within the province's land. Regions group 4–6 provinces as they are generated (§8.1). The World detail menu choice goes away.
- **Joining** (7a's `CityUnlocks.join`) also generates the ring around newly revealed provinces, grows terrain, the state polygon and jurisdictions, and asks the map and 3D view to refresh their terrain.
- **Save and load**: last step of 7b. The world now depends on play order, so the save holds the whole `RegionData`.

**7b steps:** (1) province grid, continentalness and pure elevation, with a seam test; (2) growable terrain and drainage with obligations, with a test over many seeds and growth orders; (3) provinces as counties, sites and city polygons, replacing the fixed state in `RegionGenerator`; (4) growth on join, renderer refresh; (5) save and load.

**7b step 3 result:** a new game is the province world (`scripts/world/province_world.gd`). The start province and its ring are generated; each province with enough land is a County with up to 6 town sites (scored by `scripts/world/town_sites.gd`; the first two must fit a founding core inside the county); counties join Regions of up to 6 provinces. The start town (8 founding districts) is the best harbour or river town in the centre province, or a neighbour's if the centre has none. Generation then runs one ring past the revealed towns. 60 of 60 seeds generate, in about 5 s. The fixed state (mainland shape, state partition, settlement history, fixed terrain) and the World detail menu are gone; the game keeps the compact simulation (`large_scale`), tests the detailed one. Open: joining does not grow the world yet (step 4); the city-border seam test is parked in `tools/` until towns can meet; the join placeholder is 20,000 residents per joined town.

**7b steps 4 and 5 result (2026-12-09).** Joining a town grows the world: the worker copies the terrain (`WorldTerrain.copy`), reveals the new towns' provinces (freezing their river widths before streets and bridges are laid), founds the towns, then generates the ring of provinces around them (`ProvinceWorld.grow_ring`) with counties, hidden town sites and their road nodes. The live world, its renderers and the undo entry keep the old terrain until the grown world is published; the map swaps terrain textures without moving the view (`RegionMap.refresh_terrain`). Joining itself only marks the town joined (about 0.1 s), so it can be used at once; exploring around it (founding the next towns, about three quarters of the time, then growing the world) follows as a background region edit with no undo step of its own, and resumes after loading a save made in between. In the test seed exploring adds 6 provinces and takes 5–7 s on the worker; queued road drawing goes first. Save and load (`scripts/game/save_game.gd`): the whole world's object graph is encoded to plain values (shared objects stay shared) and written zstd-compressed to `user://saves/world.save`; noise, the world field, shore queries and water exclusions are rebuilt from the seed and the saved outlines, and traffic and flows are recomputed on load. A grown 7-town world is about 2 MB, saves in 0.6 s and loads in about 4 s. The main menu has Save state and Load saved state; Ctrl+S saves. Open: one save slot; the terrain textures blank for a moment while the map re-renders after a join.

### Phase 8: Progression and the upper levels
- Unlock conditions and milestones; tool unlocks (§8.6).
- Region view appears with the first joined neighbour, State view with the second region: bounded 2D bakes in a minimal style, county overlay and inspector (moved from Phase 4).
- Commuter rail at Region, highway and inter-town arterial tools at Region (moved from Phase 4). Delete the old renderer and its tests.
- **Done when:** a playthrough goes from one town to a two-region state using only milestones, and every new tool and level is introduced in the game rather than the README.

### Phase 9: Policy and feedback
- Policy cards per jurisdiction: congestion pricing (already modelled as fees), parking caps, transit-oriented upzoning, fares, tax rates. Each shows its trade-offs and lag time.
- News ticker with "show me", advisor hints, an approval rating.
- Light onboarding: the first 10 minutes guide you to build one line, draw one arterial loop, and watch both fill.
- Close-up building detail in the City view (what was planned for the Neighborhood 3D view): extruded buildings, lanes and sidewalks from the cross-sections, cosmetic agents spawned from flows, and the cross-section editor.
- **Done when:** a new player understands why their city grew where it did without reading the README.

### Phase 10: Polish
Sound, transition timing, camera feel, accessibility (UI scale, colorblind-safe info views).

---

## 10. Decisions and risks

**Decisions (2026-12-07):**
1. **Four levels:** State › Region › City › Neighborhood. County is a jurisdiction overlay inside Region (§4.2).
2. **Cameras:** the City view uses a free camera with fixed tilt. The Neighborhood view uses a fully free 3D camera. State and Region are top-down 2D with no tilt.
3. **Transit modes at launch:** bus, tram, metro and commuter rail.
4. **Breaking changes are allowed** on the `levels` branch. Old saves, map tests and the current renderer may break or be deleted. Generation output may change.

**Decisions (2026-12-08, §8):**
5. **Start in one town** in a forgiving biome (coastal plain or river valley); Region and State appear through progression.
6. **The world is generated lazily** in provinces, one ring ahead of what is revealed. Unlock order may change the map; generated provinces are saved.
7. **The player unlocks single cities**, not whole provinces. A province is also a county.
8. **About ten data-driven biomes**, each one row of data with adjacency bands.
9. **Locked neighbours grow on their own** in aggregate, faster with better access to joined cities.
10. **Growth is opt-out:** areas enclosed by the road network develop by themselves; the player steers with roads, transit and policy areas.


| Risk | Mitigation |
|---|---|
| Aggregated numbers disagree between levels | One owner per quantity (§5.2); a debug check that children sum to their parent every tick |
| Features that cross boundaries (a highway through 6 counties) | Edit only at the owner level; read-only with a jump button elsewhere |
| Neighborhood 3D performance with many buildings | MultiMesh, merged meshes per block, simplified neighbor ring |
| Losing the existing test coverage | Keep generation and simulation tests; replace map tests with a per-level frame-budget test and navigation tests |
| Players miss the continuous zoom | Scrolling past a level's zoom limit changes level, with an animated transition, so it still feels like zooming |
| Automatic growth makes players feel less in control | Roads, transit and policy areas as strong levers; a countdown before each infill starts with pause, edit and reject; a global Pause growth switch |
| Rivers, coasts or borders break where provinces meet | River obligations and fixed border samples (§8.1); a test generating many seeds in random unlock orders checks continuity |
| Much of the code assumes one fixed state (`land_polygon`, global `bounds`, top-down partition) | A growable world extent object introduced first in Phase 7; Phase 5 terrain work written per province even while the world is still fixed |
| Joining a city or generating a ring stalls play | Both run on workers against detached snapshots, as approvals do today; budget of a few seconds each, with a progress indicator |
| Biome rules produce dull or repetitive maps | Weighted picks from noise fields plus extra rules per biome; an overview capture across seeds as a review tool (like `settlement_world_smoke --overview`) |
| Four transit modes at once is a lot of work for Phase 3 | All four share one line model (`transit_line.gd`) with per-mode parameters. Bus ships first within the phase; tram and metro add only their infrastructure rules. Commuter rail ships in Phase 4. |
