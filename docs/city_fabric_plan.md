# City fabric plan

Make towns read like real towns: a dense core of offices and towers that
tapers to mid-rise apartments, row houses and then suburbs, instead of every
district holding the same random mix of block types (decided 2026-12-10).
Builds on `organic_growth_plan.md` (land value, densification, policies).

## 1. Why towns look mixed today

- Every block's use is a hash of its seed against its district's zone shares
  (`BuildingInventory.zone_for`), and founding districts all use the same
  shares (55% homes, 25% mixed, 10% shops, 5% offices, 5% industry). Offices
  and industry are sprinkled through every district.
- Density is per district and barely varies: only the central 14% of a
  regional centre's districts start dense.
- The building character (Garden, Courtyard, Fine grain) and detached lot
  sizes come from hashed fields that ignore distance to the centre.
- Densification upgrades single lots, so old areas get mixed heights.

## 2. Fabrics: a type per block

A **fabric** is what a block is built as. Each one sets the block's use, its
starting level and its lot character:

| Fabric | Use | Buildings | Lots |
|---|---|---|---|
| Downtown | 60% offices, 20% shops, 20% mixed use | offices that rise to towers, big stores, mixed-use towers | courtyard |
| Core | 35% offices, 30% shops, 35% mixed use | low offices, shop rows, shops below 5-floor flats | courtyard |
| Main street | mixed use | shops below 2–3 floors of flats | fine grain |
| Apartments | homes | apartment buildings, mid-rise complexes | 30 m lots |
| Row houses | homes | terraces | 9 m lots |
| Suburban | homes | detached houses | garden, wide lots |
| Shops | shops | shop rows | fine grain |
| Industry | industry | sheds, works | large plots |

Each block stores `fabric`, plus `fabric_auto`, which is true unless the player
chose the fabric. The buildings and the map read the fabric, not the
district's zone shares.

## 3. One urban intensity field

`UrbanFabric.intensity(point)` is a value from 0 to 1. It combines:

- distance to the town centre, scaled to the town's radius;
- closeness to arterials, so density reaches out along main roads in a
  star shape rather than rings;
- smooth low-frequency noise, so the edges between bands are uneven but
  still follow whole blocks.

Thresholds turn intensity into a fabric. Arterial frontage in the middle
bands becomes Main street. One sector at the town's edge, facing away from
the best housing land, becomes Industry. Town size caps the top band: only a
large town gets Downtown towers, and a small one tops out at Core or
Main street.

The same field is used for:
- founding towns;
- "Auto" in the district tool;
- organic growth (`GrowthDirector`).

A town that grows therefore keeps its gradient. New edges are suburban, and
the core stays dense.

## 4. Founding

`TownFounding` picks block sizes by ring:
- the core gets small 2×2 blocks;
- the inner ring gets 4×2 blocks;
- the outer ring gets 4×2 and 4×4 blocks;
- industry gets 8×4 blocks.

Blocks then take their fabric from the field. A district's population comes
from its actual buildings.

## 5. The district tool

Placing a district takes three steps:
1. **Click to place.** The outline freezes, and its real layout is computed.
   Every block starts as Auto, mapped from the intensity field.
2. **Change blocks (optional).** Click a block to select it, shift-click to
   add or remove blocks from the selection. A palette sets the selection's
   fabric, or returns it to Auto. A summary shows homes and jobs by fabric.
3. **Build or Cancel.** Esc goes back to moving the outline.

A chosen fabric is a **target and cap**. The block starts as that fabric,
and densification never takes it past the fabric's top level. Auto blocks
follow land value.

## 6. Densification that keeps blocks matching

Densification moves whole blocks, not single lots: a block whose land value
passes the next band moves up one fabric (Suburban → Row houses →
Apartments → Core) and rebuilds its lots over the following weeks. Chosen
fabrics stop at their cap.

## 7. Phases

1. **Fabrics and the intensity field.** Add the fabrics, `block.fabric`, and
   buildings and map rendering that read them. Auto assignment covers every
   layout, including founding and growth.
2. **Founding gradient.** Block sizes by ring, frontage shops, an industry
   sector, and town-size tiers.
3. **District tool.** The paint step after placing, shift-select, the
   palette, Build and Cancel, and saving chosen fabrics.
4. **Block-level densification**, with caps for chosen fabrics.

## 8. Results (2026-12-10)

All four phases are in. `tools/fabric_stats.gd` prints blocks, homes, jobs and
land value by fabric for each town.

- **Start town:** 3 founding units (`ProvinceWorld.START_DISTRICTS`, down
  from 4), so 3.3 km² with a radius of about 1.0 km. Towers are allowed from
  a 0.95 km radius. It has 13,000–15,000 people, up from about 8,400. Seed
  8752568 (Marlow) has 15 Downtown, 17 Core, 34 Apartments, 24 Main street,
  120 Row houses, 165 Suburban and 8 Industry blocks.
- **Small towns** top out at a main-street core with row houses and suburbs.
  Middling towns get a mixed-use core.
- **Join milestone:** `CityUnlocks.RESIDENTS_PER_JOINED_TOWN` went from
  20,000 to 30,000, about twice the new start town.
- **District tool:** staging a district takes about 15 ms. The blocks are
  built as previewed, and the chosen fabrics are kept
  (`district_placement_ui_smoke`).
- **Densification** (`densify_smoke`): in 60 days about 15% of blocks move up
  a step. Rows become main streets along arterials or apartments,
  apartments become core, and the suburbs hold. Step values sit just above
  each fabric's typical land value (`UrbanFabric.STEP_VALUE`).

- **Commercial downtowns** (2026-12-14): Downtown and Core used to be mostly
  mixed use, so the middle of town held more homes than jobs and no block was
  purely shops. They are now mostly offices and shops, and the Core band is
  wider. The four central districts of the start town have 3,400 residents and
  5,300 jobs (seed 1729; 5,450 and 4,800 before) and the town 15,600 people.
  A block stores the use it was laid out for (`lots_zone`). Blocks that grow
  into these fabrics stay mostly mixed (`GROWN_ZONES`), so growth does not
  clear homes; blocks of older saves keep the use they had.

**Not done:**
- Downtown towers on courtyard lots render as thin slabs.
- Blocks re-cut by a road change take Auto fabrics again; a chosen fabric is
  lost there.
- Re-fabricated blocks rebuild on their old lots (`lots_fabric`). Row houses
  that become apartments are therefore narrow 4-floor buildings rather than
  wide ones.
