# Organic growth plan

How towns should grow and how the player should shape them, replacing district
suggestions, countdowns and per-district zoning (decided 2026-12-09). This
plan follows `level_views_plan.md` Phase 7 and replaces the "zoning policy
paint" left open in its Phase 6.

## 1. Goals

- **The player builds the skeleton; the city fills in.** Arterials, transit and
  a few policies are the player's levers. Local streets, lots and buildings
  appear by themselves.
- **Growth looks natural.** Towns spread gradually and unevenly from where
  access is best. Edges are ragged, old cores densify, and street patterns
  record when and where a part of town was built. Nothing appears as a
  finished district all at once.
- **Cause and effect are readable.** A player can tell why something grew:
  "the tram stop made this dense", "the new arterial pulled houses out along
  it", "the height limit kept the old town low".
- **No manual zoning, no approval queue.** Policies are optional overlays with
  trade-offs, not a paint-every-block chore.

## 2. Today, and what changes

| Today | Becomes |
|---|---|
| An enclosed area becomes up to 4 district proposals (`AreaGrowthPlanner`), each counts down 3 days (`InfillDirector`), then gets a full street layout and blocks at once. | Streets grow outward from existing roads, a few blocks at a time, from the best-connected edge of enclosed land (§3.2). |
| Districts are the unit of growth, with zone shares and densities chosen per district. | Lots are the unit of building. Districts are drawn around grown streets, for statistics, the simulation and policy (§3.5). |
| Density is set up front (`zone_density`). | Buildings start small and upgrade in place as demand and access rise (§3.4). |
| Block variant 0–2 per district, chosen when it is founded. | The street pattern comes from terrain, the town's era and nearby roads (§3.3). |
| Approve / pause / countdown labels on the map. | A growth-pressure overlay and faint previews of the next streets (§5). |
| Zone shares and densities per district. | Policies: soft areas with effects and costs (§4). |

**Kept:** the raster of enclosed land in `DevelopmentAreas` (it defines where
growth may go), the town's street grid and direction field (`CityStreetPlan`,
`StreetDirectionField`), block and lot geometry (`ParcelGeometry`,
`BuildingInventory`), phased construction in `StreetLayout.phases` and
`DevelopmentPlan`, town founding through growth (`TownFounding`), and the road
tool with its guidelines.

## 3. The growth model

### 3.1 Land value field

One value per cell of a ~50 m raster per town, recomputed when roads, stops or
policies change, and cached like `DevelopmentAreas`:

- **access:** travel time to the town centre and to jobs (from the accessibility
  calculation), distance to an arterial, distance to a transit stop weighted by
  service frequency;
- **setting:** slope (flat is cheap), water and coast views, parks nearby,
  noise next to highways and industry;
- **momentum:** built neighbours (growth sticks to growth), and the age of the
  surroundings.

Each land use reads the field through its own weights:

- **shops** want junctions, arterials and footfall at stops;
- **offices** want stops and the centre;
- **industry** wants highways and the harbour, and pays little for views;
- **housing** wants quiet streets near access, and views.

Policies (§4) change these weights and caps locally.

### 3.2 Growth fronts: streets grow, districts don't

- **Fronts:** a front is an edge of built streets that faces open, enclosed
  land. Each day a town spends its growth budget (from demand, as
  `NeighborhoodDynamics` computes today) on its best fronts.
- **One step:** a step extends one or two streets by a block, or closes a loop,
  using the town grid or the local pattern (§3.3). Lots along the new street
  open for building.
- **Sequence:**
  1. A new arterial first gains lots along its frontage. This is ribbon
     development, also along roads between towns.
  2. Side streets then push inward from it.
  3. Those streets link up into blocks.
- **Pace:** an enclosed area fills over weeks of game time, from its
  best-connected corner.
- **Previews:** steps are planned a few ahead, so the map can show the next
  streets as faint dashes (§5).
- **Unenclosed land:** fronts never cross open land that isn't enclosed, so the
  player's roads still decide where a town may spread. Ribbons along roads
  between towns are the exception, and they stay one lot deep.

### 3.3 Street patterns from terrain and era

A front picks its pattern locally:

| Condition | Pattern |
|---|---|
| Founding core, or slope above ~6% | Organic: streets follow contours and old paths, short blocks, slight bends. |
| Flat land along a straight arterial | Grid aligned to the arterial (today's grid families). |
| Town past a size threshold ("later era"), edge of town, hills | Loops and cul-de-sacs, larger lots. |
| Next to industry, harbour or highway | Large blocks, wide streets. |
| A policy area (§4) | The policy's pattern (for example, a fine grid for a financial district). |

Where two patterns meet, they meet at a collector or along a block edge, never
mid-block. Over time a town shows its history: an organic core, a gridded
middle and looping suburbs.

### 3.4 Lots and buildings densify in place

- **Lots:** every lot has a use (from the land value field and policies) and a
  building level.
- **Levels:**

  | Use | 0 | 1 | 2 | 3 | 4 |
  |---|---|---|---|---|---|
  | Housing | house | terraced row | small apartments | mid-rise | tower |
  | Shops | kiosk | shop row | shopping street | — | — |
  | Offices | — | small office | office block | office tower | — |

- **Upgrades:** a lot upgrades when demand for its use is high, its land value
  passes the level's threshold, the policy cap allows it, and the building has
  stood long enough. Upgrades are rare per lot but steady across a town, so old
  cores densify visibly.
- **Change of use:** lots can change use slowly, for example housing to shops
  along a busy arterial, or industry to housing once a harbour district goes
  quiet. This gives redevelopment without manual rezoning.
- **What it replaces:** today's `template(zone, density, character)` becomes
  `template(use, level, pattern)`. Capacity, residents and jobs come from the
  sum over lots, as they do today from buildings.

### 3.5 Districts follow the streets

- **How they're drawn:** after growth, districts are drawn around the streets,
  like census tracts. A district closes when it reaches a target population or
  area, and is split along arterials when it grows past twice that.
- **What they're for:**
  - Districts stay the unit of the traffic and trip simulation and of
    statistics, so `TripFlowCalculator` and `MultiScaleTraffic` keep working.
  - The player can still name districts, inspect them and set policies on them.
- **Migration:** existing districts become the first tracts. Their lots and
  buildings carry over and start densifying.

## 4. Policies

Policies are areas the player draws or picks, attached to a district, a radius
around a stop, a corridor along a road, or a drawn shape. Each policy:

- changes the land value weights, the allowed uses and the level caps in its
  area;
- has a cost or revenue effect, and a lag (it acts on future growth and
  upgrades, not instantly);
- has a visible trade-off in the inspector, the policy cards of Phase 9.

| Policy | Area | Effect | Trade-off |
|---|---|---|---|
| **Height limit (max N floors)** | Any | Caps the building level; keeps an old town low. | Less housing; rents rise under demand. |
| **High-rise allowed (up to N floors)** | Any | Raises the cap to towers where land value is high enough. | Traffic, shade; needs transit to work. |
| **Transit-oriented development** | Radius around a stop (400–800 m) | Housing and offices upgrade faster; mixed use at ground level; parking minimums waived; fine-grain pattern. | Only pays off with frequent service; car traffic for residents is limited. |
| **Financial district** | District or drawn area | Offices weighted strongly; office towers allowed; fine grid; professional jobs. | Empty at night; peak-hour transit load; high tax base. |
| **Office park / business lots** | Near highways | Offices on large lots with parking; quick to fill. | Car-dependent; low density; long commutes. |
| **Industrial zone** | Near highway, harbour, rail | Industry allowed and protected from other uses; large blocks. | Noise lowers nearby housing value; freight traffic. |
| **Main street** | Corridor along a road | Shops at ground level along it; narrower lanes; slower traffic. | Less road capacity. |
| **Historic preservation** | Old core | No demolition or upgrades beyond the current level; character kept; tourism. | Housing shortage; rents rise. |
| **Low-density residential** | Any | Housing only, levels 0–1, large lots. | Sprawl; more roads per resident; poor transit economics. |
| **Green belt / protected land** | Drawn area | No growth at all; parks or farmland. | Pushes growth elsewhere; land value rises inside the belt. |
| **Parking cap / no parking minimums** | Any | Fewer parking lots, denser blocks, more people taking transit. | Unpopular with drivers until transit is good. |
| **Affordable housing requirement** | Any | Some lots stay at lower rents. | Slows upgrades; lower property-tax take. |

**Rules**
- **Overlaps:** policies stack where they overlap. The stricter cap wins, and
  weights multiply.
- **Defaults:** with no policy, a town uses default weights and caps set by its
  size, so it grows sensibly without any player input.
- **Unlocks:** policies unlock through the milestones of Phase 8, starting with
  height limit, transit-oriented development and green belt.

## 5. Roads, tools and feedback

- **Player-drawn roads:** arterials and highways, with the current guidelines
  and snapping, plus collectors when the player wants to steer an area's
  layout. Local streets are always automatic.
- **Widen when busy:** a congested road shows a badge with a one-click "widen"
  upgrade (a road project, as today).
- **Junctions:** designed automatically from the classes of the roads that meet
  (stop sign, signals, roundabout). Players can override them later.
- **Growth pressure overlay:** a soft heatmap of land value and demand. Fronts
  that are about to grow pulse gently.
- **Next-street previews:** faint dashes for the next 2–3 steps of each active
  front. They replace the "Starts in N days" countdowns.
- **Enclosed-land highlight while drawing:** kept, but it shows the growth
  front that the new road would open, not grid lines.
- **"Why here?" tooltip:** shows a lot's land value broken into access,
  setting, momentum and policy.

## 6. Phases

Each phase is playable on its own and ends with its tests and a screenshot tool.

**G1. Street growth fronts (the prototype).**
- Growth fronts inside enclosed land in one town. Each step extends streets by
  a block using the existing grid families; districts are still assigned as
  today.
- The countdown and approval for new districts are removed; growth is driven by
  the town's demand budget.
- **Done when:** a drawn arterial loop fills over weeks from its best-connected
  edge, the map shows the front advancing, and a screenshot sequence looks
  gradual rather than stamped.
- **Result (done):** `GrowthSteps.assign` orders a district's blocks along a
  connected front from its arterial frontage (street distance, Dijkstra) and
  splits them into about 12 steps of at least 3 blocks. A step opens when 75%
  of the open buildings are started; buildings start within the town's daily
  growth budget (`InfillDirector.growth_budgets`, scaled by households and
  desirability). Districts start without a countdown. Their outline follows
  the opened blocks, while the whole planned layout stays claimed. The map
  and the 3D ground draw only opened blocks. In `growth_front_smoke` a
  1.6 km loop grows 78 blocks in 11 steps, opening every 3–7 days, and is
  complete by about day 51. `tools/growth_sequence_shot.gd` (rendered) and
  `tools/growth_debug_image.gd` (plain raster) show the sequence.

**G2. Land value and growth feedback.**
- The land value raster (§3.1), with per-use weights; fronts and lot uses read
  it.
- The growth-pressure overlay, next-street previews and the "Why here?" tooltip.
- **Done when:** moving a tram stop visibly shifts where the next growth goes,
  and the overlay explains it.
- **Result (done):** `LandValue` keeps a 60 m raster per town, made from
  distance transforms of arterials, highways, stops (by mode), water, parks,
  built blocks and industry, plus distance to the centre and slope. Terrain
  parts are cached separately, so a rebuild after a change takes about 55 ms.
  It is used in three places: layouts rank their blocks by land value,
  `GrowthSteps.rerank` re-orders a district's unopened steps before each one
  opens (keeping open steps and their collector links), and towns start the
  best-valued suggestion first. In `land_value_smoke` a tram stop raises
  homes value from 20 to 38, and the unopened blocks near it move from
  step 5.4 to 4.5 on average. A new info view, Growth (key 8), shows a
  heatmap of the best value over all uses (also in the 3D city view).
  Hovering it gives "Why here?": the value split into access, setting,
  momentum and policy, and the best use. The Roads view draws the next two
  steps of each growing district as dashes. Fronts don't pulse yet.

**G3. Lots that densify.**
- Building levels and upgrades in place, and slow change of use (§3.4).
- `zone_density` and the per-district density controls are removed.
- **Done when:** an old core goes from houses to rows to apartments over a game
  year without player input, and capacity and simulation figures follow.
- **Result (done):** buildings have a `level`, and `template(use, level,
  character)` sets the type, floors and build time (house, row house,
  apartment, mid-rise, tower; kiosk to shopping street; small office to
  office tower). Every week a built-up district looks for lots that have
  stood 60 days and whose land value for their use passes the next level's
  threshold. It rebuilds the best ones in place, spending part of the town's
  growth budget: half while new streets grow, all of it otherwise. From
  house to flats, the building fills more of its lot. Homes on valuable
  shopping streets turn into mixed use, and quiet industry turns into flats.
  In `densify_smoke` the start town goes in 240 days from 847 detached
  houses and 6,416 rows to 3,504 apartment lots and the first mid-rises;
  homes rise from 7,924 to 10,774 and households follow. The player's
  density controls and labels are gone. The inspector lists the building
  mix instead. `zone_density` remains only as the level new lots start at,
  set by the town.

**G4. Districts follow streets.**
- Districts drawn from grown streets, as tracts (§3.5); old saves and worlds
  migrate.
- `AreaGrowthPlanner` proposals, `InfillDirector` and the district approval UI
  are deleted.
- **Done when:** traffic and trips run on tracts with no change in performance,
  and no gameplay path mentions proposals or approvals.
- **Result (done, except tract splitting):** `InfillDirector` is now
  `GrowthDirector`. It has no countdowns or statuses: a town with demand grows
  into its best-valued site through `DevelopmentPlanner.start_growth`.
  Removed:
  - the approval UI (district controls, approve/withdraw, start now, pause,
    reject, pause all growth);
  - the preparation job behind it and the "approval" edit kinds;
  - budget allocation, zoning queues, `infill_state` and `growth_paused`.

  The Zoning view is now read-only. It lists growth sites with what each is
  waiting for. Selecting one shows its land value and the reason it grows,
  and the Roads view shows next-street previews instead of labels. Old saves
  still load: fields that no longer exist are skipped. A district's area
  already follows its opened blocks (G1), and growth sites are split along
  arterials by `DevelopmentAreas`. **Not done:** splitting a grown district
  into new tracts once it passes twice a target population. That changes
  the number of districts, which every traffic array depends on, so it is
  left for a separate change. Tests that only exercised approval
  (`zoning_ui_smoke`, `zoning_camera_smoke`, `zoning_approval_regression`)
  were deleted.

**G5. Policies.**
- The policy area tool (district, stop radius, corridor, drawn shape) and the
  first five policies: height limit, high-rise allowed, transit-oriented
  development, financial district, green belt. Then the rest of §4.
- **Done when:** each policy shows its effect within a game month, and the
  inspector shows its trade-off.
- **Result (done):** `GrowthPolicies` holds all 12 policies of §4 as area
  polygons on the region (district, stop radius, corridor, or a 1 km circle
  in place of a free-drawn shape). They act through five levers:
  - per-use land value multipliers, built into the land value raster (so the
    Growth heatmap and "Why here?" show them, with a "policy" share);
  - level caps (the strictest wins) and raises above the town default, which
    is 2, 3 or 4 by town size;
  - upgrade threshold shifts;
  - change-of-use rules (main street and TOD favour shops below flats;
    industrial, historic and low-density keep uses);
  - freeze (historic, green belt) and no growth (green belt: no new
    districts, no new lots).

  Each policy charges a one-off cost to the town outside dev mode. The
  Zoning view has the tool: pick a policy and an area, "Place on map", click.
  The policy appears in a list, its card in the inspector shows the effect,
  trade-off, size and days in force, and its outline and name show on the
  map. In `policy_smoke`, within 30 days:
  - a financial district lifts office value from 42 to 67;
  - a height limit keeps lots at 4 floors;
  - high-rise allowed raises the cap to towers;
  - TOD lifts homes value near a new stop from 52 to 59, and 27 lots there
    start rebuilding;
  - a green belt keeps enclosed land empty.

  `policy_ui_smoke` drives the tool. **Card only, not simulated:** traffic
  effects (main street lanes, parking cap mode shift), rents (affordable
  housing, height limit), and tax and job-skill effects (financial district).
  Policies don't unlock through milestones yet; all are available.

**G6. Patterns by terrain and era, and ribbons.**
- Local pattern choice (§3.3) and seams between patterns.
- Ribbon growth along roads between towns.
- Automatic junction types.
- **Done when:** a grown town shows an organic core, a gridded middle and looping
  suburbs, and a road between two towns slowly gains a row of houses.
- **Result (done):** `StreetPatterns` picks each growth site's pattern:
  - a policy decides first (financial: fine grid; low density: loops;
    industrial or office park: large blocks);
  - otherwise slope above 6% gives organic streets (inner corners bend with
    smooth noise, about 16 m);
  - within 350 m of a highway, or next to industry: large blocks (every
    other street left out);
  - a town past 4,000 households grows loops beyond 1.3 km from its
    centre: every other cross street is left out, and about a fifth of the
    inner local streets become cul-de-sacs, keeping every block reachable;
  - else a grid on the chart.

  Sites are bounded by roads, so patterns meet at a road or a block edge.
  The pattern also picks the building character (loops and organic: garden;
  large blocks: large plots).

  `RibbonGrowth` lines the country roads leaving a growing town with single
  houses, one lot deep. Every 3 days, a town with budget adds a house next
  to its edge or to its ribbons' last house, up to 1.6 km out. Each house
  joins the nearest district of its town.

  `JunctionTypes` sets each junction's control from the roads that meet
  there: yield, two-way stop, all-way stop, signals or interchange (revised
  2026-12-14, when the City view began to show them; roundabouts, which were
  never drawn, became signals). Traffic keeps 70–85% of the approach
  capacity, by type (it was a flat 75%). The node inspector
  shows the type.

  In `street_patterns_smoke`:
  - the start town (past 4,000 households) grows loops at its edge;
  - organic streets bend;
  - loops have half the blocks of a fine grid, plus cul-de-sacs;
  - after 120 days, the roads out of town carry 50 finished ribbon houses,
    up to 12 on one road;
  - the region has 78 priority, 19 stop and 20 signal junctions.

  **Not done:**
  - The founding cores keep their generated street fabric; organic applies
    to hillside growth.
  - Junction types are not drawn on the map.
  - A district later built over a ribbon does not clear its houses.

**After G6: grid-city blocks.** Blocks and lots follow American grid cities
(Manhattan, San Francisco, Sacramento, Chicago, Portland):
- The streets across the blocks' short sides are collectors, like Manhattan's
  avenues. The streets along the long sides are local, and houses front them.
  Only shops take the ends of a long block, facing the collector.
- Lots are 9 m wide (16 m garden, 36 m courtyard) in two rows back to back.
  They are at most 38 m deep, and a deeper block keeps its middle as yards.
- Looping suburbs keep the town's block size and curve instead.
- Sliver blocks merge into their neighbour.
- A development area loses any strip narrower than 80 m, so a district stops
  at a road instead of running on along it.
- Each town is founded with a park: two blocks in its first district, and
  three more in its third district if it has one.
- Lots only front block sides that have a street, never water or open land.
  Homes step up with density: detached houses on 14-20 m lots (low), row
  houses on 9 m lots (medium), apartment buildings on 30 m lots (high).
- Road cuts that would leave a hole wait until the roads they join have cut
  the area. Before this, a town's main streets never cut its districts, and
  districts spilled across them. A road's dead end cuts on along its line.
- Founding no longer doubles blocks for outer districts. The start town has 4
  districts, a regional centre 4 and a market town 2.
- The city view draws each lot's yard, trees in back yards and in parks.

**Order and dependencies:** G1 comes first, because it carries most of the
visual payoff. G2 and G3 can follow in either order. G4 needs G1 and G3. G5
needs G2 (policies act on the field) and is best after G4, so policies attach
to tracts. G6 is polish on top of any of these.

## 7. Risks and open questions

- **Speed:** growth steps are small and frequent. Updates must touch only the
  front that's growing: a local street extension, the lots along it, and a
  partial land value update, never a whole area. The raster and layout code in
  `DevelopmentAreas` and `StreetLayout` needs incremental entry points.
- **Simulation units:** tracts must stay stable enough that trip matrices don't
  churn. They split only at thresholds and never merge.
- **Readability versus realism:** organic patterns must still read clearly at
  map zoom. Keep the main grid dominant and the bends gentle.
- **Country roads:** ribbon growth makes roads between towns valuable. Decide
  whether the game still builds them automatically on discovery (open from
  Phase 7).
- **Balance:** growth speed, upgrade thresholds and policy strength need a
  tuning pass with a sweep over seeds, as for world generation.
- **Saves:** the save format has a version. G3 and G4 change the world model, so
  they bump it, and older saves are refused rather than migrated, unless saves
  matter by then.

### Round 3: packed rows, varied suburbs, trees

- Lots take half their block's depth (up to 60 m), so row-house blocks are lots back to back with no empty middle band; row-house footprints fill each lot's full width.
- A long block's ends hold two or three wide lots facing the collector; every other lot fronts a local street along the block's long sides. Shops no longer line whole block ends.
- Detached-house lot widths vary by neighbourhood (a 450 m field), from tight 12 m lots to airy 28 m ones; garden suburbs lean wide. Houses sit centred with side yards and deeper setbacks on wide lots.
- Block fronts record each street's half-width, so setbacks are measured from the kerb, not the centre line.
- Collector and local streets reserve only their own width; the parcel buffer applies beside arterials and highways only.
- 3D trees: broadleaf (5–7 sided) and conifers in six greens. They never overlap (a per-district spatial index) and keep off houses. Wider lots get more trees, mostly in back yards. Park trees are denser and larger (spacing 8.5 m, size 0.9–1.9), with lawn clearings, and are inset 13 m from the park outline so none stand in the street.
- Yards and trees are built in slices of the 8 ms frame budget, so large districts no longer stall a frame.

### Round 4: square districts, street-free trees, lot fences

- Founding frame: the ring runs along the town grid, so every district corner is square. Main streets reach unevenly (±15% of the half side), and about a third of the quarters have their outer corner cut out (an L-shaped district) by a stepped arterial.
- Growth patterns: grids stay square. Only steep hills (slope above 12%) bend streets, and the bend fades out over the 150 m nearest the district's edge, so streets meet the edge (and the grid next door) square. Looping suburbs keep the grid and only add cul-de-sacs.
- Trees keep their trunks off streets and sidewalks (a per-district street index with each street's half-width); a crown may overhang the sidewalk. Sizes now include big trees (19% at 1.3–2.4) and old giants (6% at 2.4–3.4, up to ~27 m tall with 19 m crowns).
- Lot lines: low fences (1.2 m tall, 0.3 m thick) along lot edges, each shared edge drawn once and cut back from the kerb. They read as thin lines from above.
- tools/growth_shot.gd draws a start town's plan after N days of growth (headless); town_shot's `tilt` option also saves the close-up in 3D.

### Round 5: shared border streets, corners, ribbons in rows

- Two districts that meet without a road between them share one border street: a new layout skips grid edges that lie within 9 m of a neighbouring district's open street (GridFamily `_on_district_street`), and lots front the neighbour's streets too (StreetNetwork.mark_fronts). Districts founded in the same round are laid out again one after another so they see each other's streets. Proposals with fewer open streets than developable blocks (slivers whose streets are all their neighbours') are dropped.
- Area outlines grow a further 30 m into corners near roads (straightening could cut a corner between two roads by up to 65 m), so districts reach into intersections; open edges are unchanged.
- Ribbon houses tile the road one frontage (22 m) apart and may touch, so ribbons are rows of houses without gaps.
- Founded districts are all initially developed while their town is founding, however many it takes.
- Tried and reverted: quartering districts near the centre and founding by land. It left founded frames full and new towns without room to grow; district size will be the player's choice under the planned plopped-district mechanic. `split()` keeps the optional quartering (`_tile_cuts`).

### Round 6: placed districts (first prototype)

The player now places predefined districts; towns no longer start districts on land enclosed by roads (`GrowthDirector.AUTO_DISTRICTS` false). Growth inside a placed district is unchanged: it opens a few blocks at a time from its frontage as the town has demand.

- **Cells and templates** (`district_templates.gd`): a 40 m cell is the standard unit. A template is an outline in cells plus an interior: a grid whose blocks are so many cells (5×2 Sunset rows, 3×3 squares, 2×2 downtown, 8×4 industrial), or flowing organic streets (the hill warp, stronger, fading out at the edges so streets still meet the outline square). Shapes: squares, rectangles, L, T, hexagon, octagon and a crescent.
- **Snapping:** the ghost turns to the nearest district edge or arterial/collector (keeping the chosen quarter turn) and slides so its edges lie on up to two of them, preferring positions that do not overlap a district; a ghost over a district is pushed out to that district's edge. With nothing near, it sits on whole cells of the town grid.
- **Checks:** inside the town, no overlap with a district, no highway through it, no arterial or collector through its interior (along an edge is fine), at most a quarter water, and an arterial or collector along a side (its frontage).
- **Placing:** the Zoning panel's DISTRICTS list and Place button; left click places, R or right click turns, Esc stops. The ghost shows the outline and a sketch of its streets in about 3 ms per move; the real layout runs on the background worker as a `place_district` region edit (undoable), through `AreaGrowth.make_layout` with the template's chart, pattern and warp.
- **Ribbon houses removed** (`ribbon_growth.gd` and its inventory exceptions).
- `tools/growth_shot.gd place=N` draws a town with N placed districts.

### Round 7: towns founded from templates, shape toolbar

- **Founding** (`town_founding.gd`): a cross of arterials through the centre (turned to the driest of 12 angles), a downtown and three starter shapes fitted into its corners, then districts snapped on beside the town, nearest the centre first, until it covers about 1.1 km² per founding district (19–20 districts, 4.5 km², ~9,000 people). Every district goes through `DistrictTemplates.buildable`: its frontage must reach the town's centre by road.
- **No country roads** for now (`RoadNetworkGenerator.COUNTRY_ROADS`): towns start apart.
- **No automatic proposals:** enclosed land is no longer proposed, previewed while drawing roads, or listed in the Zoning panel.
- **Shape toolbar:** Zoning opens a strip of district shapes above the footer (outline and street sketch per button); parks and policies open from its "Parks & policies" button.
- **Snapping** uses only district edges along their district's grid, so a hexagon's slanted side no longer turns its neighbour off the town grid.
- **Street joins:** districts with different block sizes meet on a shared border at junctions only one side has. New streets now split at junctions they pass through, a district's junctions split neighbouring streets that run through them, and a path counts as covered by existing collectors only if one collector runs along each stretch of it.
- Known: a small organic district (octagon) can leave a piece of its collectors joined to the rest only by local streets; districts are never founded onto such a piece, but the piece itself remains.

### Round 8: demand meter, demand map, gap fills

- **Demand meter** (`GrowthDirector.demand`): the shape bar shows how much the town wants homes and jobs, 0–1 each, from vacancy. It is full when nothing stands empty and zero once twice the growth-stopping vacancy does (a desirable town tolerates more empty homes). The tooltip gives the numbers.
- **Where demand is:** while a shape or fill is being placed, the map shows the Growth view (land value) and the ghost reports the land's value and best use; the previous view returns afterwards.
- **Gap fills** (`gap_fill.gd`): Park, Plaza and Parking lot after the shapes. A gap is land inside the town's convex hull that no district or main road covers; the piece under the cursor, found in a 1.2 km window in about 2 ms. Gaps that reach the window are open land (place a district instead); gaps are 0.002–0.3 km². A fill becomes a one-block district without streets (`interior_style` "Fill"): parks are municipal parks (desirability within 500 m, land value), while plazas and parking are paved and drawn in their own colours. Each kind is priced per hectare, and fills are undoable region edits (`fill_gap`).

### Round 9: main roads keep to the town grid

- Inside a town (where the road being drawn starts), arterials and collectors run in 45° steps from the town's grid axis and in whole 40 m cells: a free end is moved onto the grid, a join to a road or junction must arrive within ~2° of a grid direction, and curved main roads are drawn outside towns only (`RoadDrawTool._keep_to_town_grid`). Highways, and roads outside towns, are drawn freely as before. Districts can then snap flush along any main road in town.

### Round 10: one configurable district, gapless founding

- The organic templates (hexagon, flowing, village, crescent) are gone, and the grid templates (rows, long rows, squares, downtown, industrial) are one: a **shape** (Rectangle, L-shape, T-shape) with a **block size** (in cells, from 2×2 to 8×4) and a **district size** (in blocks, up to 10×10), set beside the shapes in the toolbar. A template id spells all three, `rect:4x2:4x4`. The street pattern follows from the block size: 2×2 blocks are a fine downtown grid, blocks of 24 cells or more are industrial lots, the rest a plain grid. `DistrictTemplates.PRESETS` lists one of each kind for tests and tools.
- **Founding packs districts edge to edge** (`TownFounding`): the town is laid out on a lattice of 8-cell (320 m) squares from the arterial cross. The four squares at the cross are downtown (2×2 blocks), and the rest are filled nearest the centre first with rectangles of 1×1, 2×1 or 2×2 squares or L-shapes of three, turned any way, with 160×80 m, 160×160 m or 80×80 m blocks (industrial 320×160 m blocks 1 km out). Block sizes divide the square, so every district ends on the lattice and neighbours share their borders: no land between them. A square that has no road beside it yet is retried after the next ring.

### Round 11: full blocks, straight connectors, the arm

- **Lots fill their blocks** (`ParcelGeometry.kerb_polygon`): a block's outline runs along its streets' centre lines, so lots are now cut from the block moved in to the kerb on every side with a street, and they take half the block's depth with no 60 m cap, back to back. Before, corner houses reached into the side street and were dropped (their lot left bare), and 160 m blocks kept an empty strip down the middle. Lots beside an arterial start behind the land the arterial keeps for widening (its clearance, 17 m from the centre line), so no house stands in it. In a founded town lots cover all the land behind the kerbs and every lot but a handful has its building.
- **No diagonal connectors:** a street ending near an arterial is joined to it only by a connector that carries it on straight (within ~10°, `UrbanGraph._connect_local_arterials`); at 45° it cut across the block beside it to a junction 80 m along.
- **The arm:** L- and T-shapes take a third size, the arm (blocks thick): an L's legs, a T's stem and bar (`l:4x2:4x8x2`). Founding uses L-shapes only with square blocks, where one arm size gives both legs the lattice square's width.

### Round 12: street cross-sections

- **Kerbside parking** on every street but highways: a 2.4 m parking lane each side between the travel lanes and the sidewalk (`StreetCrossSection.parking`; `carriageway` is kerb to kerb, `travelway` the travel lanes alone). A local street is now 12 m kerb to kerb, a two-lane-each-way arterial 18.5 m; lots and houses stand back accordingly.
- **Markings** (`StreetDetailGeometry._markings`): local streets have no centre line; collectors and arterials keep theirs. Lane lines separate lanes going the same way. Parking is parallel to the kerb, in 6.5 m stalls marked by a T where two meet (a line along the lane edge, a short tick toward the kerb), and at each junction the kerb bulges out over the parking lane for 5 m, tapering back, before the crosswalk.
- **Lots run to the sidewalk; houses keep back for widening:** every street keeps the land it would need to reach its lane limit (three each way, `StreetCrossSection.widening`) behind its sidewalk, recorded per block side in `block["reserves"]`. Lots are cut from the back of the sidewalk, houses stand 1.5 m behind the reserve (also along a corner lot's side street), and the reserve strip of each lot (its "apron") is paved like the sidewalk on the map and in 3D, with no fence across it. An arterial's land (`RoadLand.ARTERIAL_WIDTH_KM`, 29 m) is now its three-lane section, and houses are kept off a reserved road's land rather than its wider building-site clearance.
- **Arterials are two lanes each way** by default (`RoadLinkData.default_lanes`): the founding cross, drawn arterials and generated ones. Highways stay two, collectors and local streets one.

### Round 13: markings between junctions, concrete sidewalks

- **Markings run from junction to junction on every street**, main roads included (`StreetDetailGeometry.prepare`): a main road is marked along its stretches through town (`_town_runs`, 50 m at a time by the town's blocks) instead of 100 m windows around each junction, which overlapped, doubled the parking marks and carried lane lines through neighbouring intersections.
- **Bulb-outs sit at the crosswalk:** the kerb bulges over the parking lane from the corner side of the crosswalk to 3 m past it, then tapers back over 2 m. The stalls' first and last Ts (against a bulb or a stretch's end) are left out.
- **Every lot gets its paved front:** block sides' inward normals now come from the block's winding (`ParcelGeometry._counter_clockwise`); a point-in-polygon test half a metre off a side, at world coordinates in 32-bit floats, got half the sides wrong, so 40% of lots had no reserve strip while their houses still stood back from it.
- **Sidewalks are warm concrete** (`MapStyle.SIDEWALK`, #dcd7cc) on the map and in 3D, as are the lots' paved fronts and the bulb-outs.

### Round 14: one street per line, raised bulb-outs, arterial-only widening, courtyard blocks

- **No doubled streets:** a district skips a border street its neighbours already have even when their streets are split at other junctions (`GridFamilyLayout._on_district_street` checks the edge's whole length against all of them together). Markings skip a street lying on one already marked.
- **Bulb-outs are raised kerb slabs** (a prism in 3D, a kerb rim on the map), drawn at every junction end; the crosswalk spans only the travel lanes between them.
- **Only arterials keep widening land** behind the sidewalk (to 3 lanes each way). Local streets and collectors widen into their parking lanes: at 2 lanes each way they have no parking (`StreetCrossSection.parking(class, lanes)`).
- **Lots are at most 45 m deep** (`ParcelGeometry.MAX_LOT_DEPTH_KM`): a deeper block is lined with lots on all four sides around a lawn courtyard (`MapStyle.COURTYARD`) instead of lots a hundred metres long.

### Round 15: corner bulb-outs

- **Bulb-outs join at the corner:** each reaches back to the crossing street's lanes (`StreetDetailGeometry._bulb_back`), so the two streets' bulbs meet as one corner, rounded 1.5 m (`CORNER_M`). They cover the kerb edge to join the sidewalk, and the kerb edge (`MapStyle.KERB`) runs around their road sides.
- **Main roads find their town across map cells:** block areas, grown 35 m, are filed under every cell they reach; and a run of a main road through town keeps its bulbs where it meets a junction despite rounding in the run's ends.
- **Rounder, slimmer corners:** bulb-outs stand 0.7 m short of the lanes (`BULB_INSET_M`) and both streets' bulbs are cut by one 4.5 m circle at the corner (`_corner_cut`), so they meet in a single curve; the kerb edge is the grown shape less the bulb.
- **One street edge everywhere:** kerb, a 2 m sidewalk, a 0.8 m grass verge (`StreetCrossSection.verge`, the block's own ground in `MapStyle.COURTYARD` grass), then the lots' paved front (`StreetCrossSection.front`: 2.5 m, or an arterial's widening land if more) with the house behind it. Lot fronts are kept in decimetres (`ParcelGeometry.FRONT_UNIT_KM`) so the verge is the same width along every street.
- **Corner kerbs:** each bulb's kerb ring is drawn whole in its street's kerb colour (`MapStyle.kerb_color`, the road casing's colour), over the junction patches and under every bulb, so the kerb runs all round the corner; round the corner's curve it fades from one street's colour to the other's in `CORNER_STEPS` slices.
- **Smaller bulbs, paved corners:** bulb-outs run 1.5 m past the crosswalk, taper over 1.5 m and stand 1 m short of the lanes. Behind each bulb the sidewalk is paved over its grass verge and round the corner (cut by the corner's circle). In 3D, kerb rings and their fading corners stand a little above the junction patches and concave pieces are triangulated, not fanned.
- **T junctions:** bulbs are worked out per side (`_bulb_back` gives [back, corner radius] for each). The straight side of a T, where no street crosses, gets no bulb: its parking runs on past the junction, its crosswalks reach the kerb, and the through street's kerb edge is drawn across the side street's mouth (over the side street's own kerb line, which ends at the junction's centre).
- **Half-lane bulbs:** a bulb covers half the parking lane (`BULB_SHARE`), the crossing street's bulb backing off to match. The bulb's raised slab keeps the sidewalk's own colour on top (`_prism`'s `top_light` 0), and past the taper its kerb ring is only as wide as the street's kerb edge, so no stub juts into the sidewalk.
- **No bulbs: red kerbs and L marks.** Bulb-outs are gone. Parking stops 5 m past each junction's stretch end (`NO_PARKING_M`); the last stall ends in a white L (`_l_mark`) and the kerb from the corner to it is painted red. On the straight side of a T, where no street crosses (`_kerb_backs` gives -1 for that side), parking runs on and the through street's kerb is drawn across the side street's mouth. Each junction arm has its own crosswalk position and clearance, just off the kerb of the streets crossing it, so an arterial's crosswalk no longer stands back as if another arterial crossed it; crosswalks run kerb to kerb. The last stretch before a street's end node is found by position, not by comparing single-precision gap stations.
- **No-parking zones by approach.** Only the side approaching a junction where a street crosses keeps clear of it: red from the crosswalk's far edge (not over the crosswalk) to where parking starts, 5 m on. The departing side, and the straight side of a T, park up to just past the crosswalk; every last stall ends in an L. Across the mouth of a T the through street's kerb is red from crosswalk to crosswalk. `_kerb_backs` now says per side what an end meets: 1 a crossing street, 0 the straight side of a T, -1 neither.
- **Real-sized blocks.** A block is at most about 100 m across its short side and 220 m along its long one (`GridFamily.MAX_BLOCK_SHORT_KM`/`MAX_BLOCK_LONG_KM`): the "Long across"/"Long along" designs skip a street only where the doubled block still fits (`block_variant`), industry keeps the town's blocks, and placed districts offer blocks up to 5 × 2 cells (200 × 80 m), older ids clamped to that.
- **Row houses need shallow blocks.** Row houses and rows of shops with flats stand only on lots up to 35 m deep (`ParcelGeometry.ROW_LOT_DEPTH_KM`); on a deeper block homes are detached houses and mixed blocks apartment buildings, so no wide empty middle is left. Detached lots widen and their houses grow with the lot's depth (`_roomy`), and vary in width along a row (`LOT_WIDTH_SHARES`). Mixed-use back yards get trees like homes'.
