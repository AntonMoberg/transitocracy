# Transitocracy: level-based views and UX overhaul

Status: Phases 0–2 implemented on the `levels` branch (Phase 2 in two commits: 2a mode choice and area summaries, 2b gateway-linked layers with speed as time step only); Phase 3 in progress (3a bus lines with preview on the 2D map done; after playtesting, the Neighborhood level was folded into a deep-zooming City level and stops snap to any street; 3b 3D City view done as a switchable mode of the City level, which will also take over the close-up building detail planned for the old Neighborhood 3D view; 3c tram and metro lines (tracks on main streets, tunnel or viaduct per metro leg, congestion slowing street-running lines) and info views (Traffic, Transit, Commute, Land use on keys 4–7), stops placed first and connected into lines, done; and "who uses this" flows for roads and lines done: Phase 3 complete); Phase 4 started (frame time fixes, see Phase 4 below) · Author: planning session, 2026-12-07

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
| `road_planner`, `road_land`, `road_build_plan`, `road_preview_job` | Keep the logic; restrict tools to the level that owns each road class; add undo records |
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

## 8. Phased roadmap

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

**Phase 4 progress and findings (2026-12-08).** `tests/level_frame_benchmark.gd` measures frame time per level while the camera moves (`--playing` keeps the clock running, `--bisect` hides map layers one at a time). The 2D map was not slow because of its renderer:
- The minimap refilled the whole state outline (~1,700 points, 6.4 ms to triangulate) on every camera move. Its view outline is now a separate layer.
- Level borders were redrawn as antialiased lines every frame. They are now a retained layer moved by a transform and redrawn only past ±25% zoom (info-view fills likewise).
- The simulation ran a full Minute step (~9 ms: 5.6 ms links, 3.2 ms local streets) on every frame, however few game seconds it covered. It now waits for a whole step (60 s in Minute mode, 15 min in Hour mode), and the clock shows the credit in between.

Result on the small map: p50 / p95 of 3.3 / 5.1 ms (State), 3.2 / 4.9 ms (Region), 3.8 / 6.9 ms (City 2D), 2.8 / 4.2 ms (City 3D); 2–3 ms while playing.

**Still to do in Phase 4:**
- ~~2D City view as the 3D view from above.~~ Done (2026-12-08): the City level renders only through `city_view_3d.gd`. Its top view is an orthographic camera looking straight down that follows the 2D map's camera, so the map's tools, borders, labels and selections draw on top in place, with the map's own world drawing turned off (`world_hidden`). V tilts it. Live traffic, colour per lane and direction from a texture, moved to the 3D view. Still on the old map at City level: its feature data (the 3D streets are built from it) and the tool overlays.
- **Split the first simulation step of each game hour** (~24 ms: it rebuilds the hour's demand) from the step itself, for example by building the hour in an idle frame before it is due, or by spreading link and local-street work over the frames between steps.
- State and Region views baked once on entering, the commuter rail tool, the highway and arterial tools at Region, and deleting the old renderer (as listed above).

### Phase 5: Neighborhood 3D view
- Free camera, extruded buildings, lanes and sidewalks from the cross-sections, stops, cosmetic agents spawned from flows.
- Cross-section editor (A/B Street style): reorder lanes, add a bus lane, bike lane or trees, with an impact preview.
- **Done when:** walking down a street matches the numbers (busy roads look busy, stops have riders).

### Phase 6: Automatic growth, policy and feedback
- `GrowthDirector`: districts grow automatically from demand, access and policy areas, with visible construction animation.
- Policy cards per jurisdiction: congestion pricing (already modeled as fees), parking caps, transit-oriented upzoning, fares, tax rates. Each shows its trade-offs and lag time.
- News ticker with "show me", advisor hints, an approval rating.
- Light onboarding: the first 10 minutes guide you to build one line and watch ridership grow.
- **Done when:** a player who never opens zoning still sees their city grow along the transit they build.

### Phase 7: Polish
Sound, transition timing, camera feel, accessibility (UI scale, colorblind-safe info views), save and load.

---

## 9. Decisions and risks

**Decisions (2026-12-07):**
1. **Four levels:** State › Region › City › Neighborhood. County is a jurisdiction overlay inside Region (§4.2).
2. **Cameras:** the City view uses a free camera with fixed tilt. The Neighborhood view uses a fully free 3D camera. State and Region are top-down 2D with no tilt.
3. **Transit modes at launch:** bus, tram, metro and commuter rail.
4. **Breaking changes are allowed** on the `levels` branch. Old saves, map tests and the current renderer may break or be deleted. Generation output may change.


| Risk | Mitigation |
|---|---|
| Aggregated numbers disagree between levels | One owner per quantity (§5.2); a debug check that children sum to their parent every tick |
| Features that cross boundaries (a highway through 6 counties) | Edit only at the owner level; read-only with a jump button elsewhere |
| Neighborhood 3D performance with many buildings | MultiMesh, merged meshes per block, simplified neighbor ring |
| Losing the existing test coverage | Keep generation and simulation tests; replace map tests with a per-level frame-budget test and navigation tests |
| Players miss the continuous zoom | Scrolling past a level's zoom limit changes level, with an animated transition, so it still feels like zooming |
| Automatic growth makes players feel less in control | Policy areas and growth corridors as strong levers, plus a "pin/block" option per district |
| Four transit modes at once is a lot of work for Phase 3 | All four share one line model (`transit_line.gd`) with per-mode parameters. Bus ships first within the phase; tram and metro add only their infrastructure rules. Commuter rail ships in Phase 4. |
