extends RefCounted
## Fabrics (docs/city_fabric_plan.md): what a block is built as. A town's
## blocks take their fabric from one urban intensity field, so the town tapers
## from a dense core of offices and towers through apartments and row houses
## to suburbs. The player may choose a block's fabric instead (the district
## tool); a chosen fabric is a target and a cap for densification.
##
## A block stores "fabric" (an id below), "fabric_auto" (false once the
## player chose it), "lots_fabric" (the fabric its lots were laid out in;
## densification moves "fabric" up and rebuilds on the same lots) and
## "lots_zone" (the use they were laid out for; blocks of older saves have
## none and keep the use GROWN_ZONES gives them).

const Character = preload("res://scripts/simulation/neighborhood_character.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")

const AUTO := "Auto"
const DOWNTOWN := "Downtown"
const CORE := "Core"
const MAIN_STREET := "Main street"
const APARTMENTS := "Apartments"
const ROWS := "Row houses"
const SUBURBAN := "Suburban"
const SHOPS := "Shops"
const INDUSTRY := "Industry"
const OFFICE_PARK := "Office park"
const BIG_BOX := "Big box"

## Densest first: the order the intensity bands and densification step
## through (shops and industry stand apart).
const LADDER := [SUBURBAN, ROWS, APARTMENTS, CORE, DOWNTOWN]
const ORDER := [DOWNTOWN, CORE, MAIN_STREET, APARTMENTS, ROWS, SUBURBAN, SHOPS, BIG_BOX, OFFICE_PARK, INDUSTRY]

## zones: [zone, share %] drawn per block from its seed; level: the level new
## lots start at per zone; max: the highest level densification reaches when
## the fabric was chosen; density: the lot geometry (ParcelGeometry);
## character: the lot character.
const FABRICS := {
	DOWNTOWN: {"zones": [["Office", 60], ["Commercial", 20], ["Mixed", 20]], "level": {"Office": 2, "Commercial": 2, "Mixed": 4}, "max": 4, "density": 2, "character": Character.COURTYARD,
		"blurb": "Office towers and big stores, a few flats"},
	CORE: {"zones": [["Office", 35], ["Commercial", 30], ["Mixed", 35]], "level": {"Office": 1, "Commercial": 1, "Mixed": 3}, "max": 4, "density": 2, "character": Character.COURTYARD,
		"blurb": "Offices, shopping streets and some five-floor flats"},
	MAIN_STREET: {"zones": [["Mixed", 100]], "level": {"Mixed": 2}, "max": 3, "density": 1, "character": Character.FINE_GRAIN,
		"blurb": "Shops below two or three floors of flats"},
	APARTMENTS: {"zones": [["Residential", 100]], "level": {"Residential": 2}, "max": 3, "density": 2, "character": Character.FINE_GRAIN,
		"blurb": "Apartment buildings and mid-rise complexes"},
	ROWS: {"zones": [["Residential", 100]], "level": {"Residential": 1}, "max": 1, "density": 1, "character": Character.FINE_GRAIN,
		"blurb": "Terraced row houses"},
	SUBURBAN: {"zones": [["Residential", 100]], "level": {"Residential": 0}, "max": 0, "density": 0, "character": Character.GARDEN,
		"blurb": "Detached houses with gardens"},
	SHOPS: {"zones": [["Commercial", 100]], "level": {"Commercial": 1}, "max": 2, "density": 1, "character": Character.FINE_GRAIN,
		"blurb": "Shop rows"},
	OFFICE_PARK: {"zones": [["Office", 80], ["Commercial", 20]], "level": {"Office": 1, "Commercial": 1}, "max": 1, "density": 1, "character": Character.LARGE_PLOT,
		"blurb": "Low offices in a sea of parking"},
	BIG_BOX: {"zones": [["Commercial", 100]], "level": {"Commercial": 1}, "max": 1, "density": 1, "character": Character.LARGE_PLOT,
		"blurb": "A grocery or big-box store filling the block, parking in front"},
	INDUSTRY: {"zones": [["Industry", 100]], "level": {"Industry": 0}, "max": 1, "density": 0, "character": Character.LARGE_PLOT,
		"blurb": "Works and warehouses"},
}

## Uses of blocks that grew into a fabric (and of blocks from older saves):
## mostly mixed, so a growing town keeps the homes it builds over.
const GROWN_ZONES := {
	DOWNTOWN: [["Office", 45], ["Mixed", 55]],
	CORE: [["Mixed", 80], ["Office", 20]],
}

## Intensity bands, from the top: a block at or above a band's floor takes it.
const BANDS := [[0.87, DOWNTOWN], [0.72, CORE], [0.60, APARTMENTS], [0.40, ROWS]]
## Main roads lift intensity within this reach, by up to ARTERIAL_LIFT.
const ARTERIAL_REACH_KM := 0.14
const ARTERIAL_LIFT := 0.12
## Blocks this close to an arterial in the middle bands are main streets.
const FRONTAGE_KM := 0.05
## ... and within this share of the town's radius of its centre.
const MAIN_STREET_REACH := 0.55
const MAIN_STREET_BAND := Vector2(0.50, 0.87)
## Office parks: at the very edge of town (past this share of its radius),
## within this reach of an arterial, in a sector this wide (radians) a
## quarter turn from the industrial one.
const OFFICE_PARK_REACH_KM := 0.15
const OFFICE_PARK_FROM := 0.75
const OFFICE_PARK_SECTOR := 1.6
## Big-box stores: one site per cell this wide, a store on the block
## nearest it within BIG_BOX_SITE_KM, where an arterial runs within reach;
## and RETAIL_SHARE of office park blocks (retail parks).
const BIG_BOX_CELL_KM := 0.7
const BIG_BOX_SITE_KM := 0.1
const BIG_BOX_REACH_KM := 0.06
const BIG_BOX_FROM := 0.3
const RETAIL_SHARE := 30
## Noise: the cell size of the smooth field and its strength.
const NOISE_KM := 0.55
const NOISE := 0.09
## Industry: a sector this wide (radians) at the edge of town, past this
## share of the town's radius.
const INDUSTRY_SECTOR := 0.55
const INDUSTRY_FROM := 0.72
## The intensity at the centre of a town of this radius (km): a village
## peaks at a main street, a large town at towers.
static func peak(radius: float) -> float:
	return clampf(0.42 + 0.46 * radius, 0.6, 1.0)


## Town radius (km) from which a town may have a downtown of towers, or a
## mixed-use core.
const DOWNTOWN_RADIUS_KM := 0.95
const CORE_RADIUS_KM := 0.75


static func spec(fabric: String) -> Dictionary:
	return FABRICS.get(fabric, FABRICS[ROWS])


## The use a new block of a fabric is laid out for: drawn from its seed by the
## fabric's shares, so a downtown has offices, shops and flats side by side.
static func new_zone(fabric: String, seed_value: int) -> String:
	return _draw(spec(fabric).zones, seed_value)


## The use a block holds in `fabric` (its own, or one it may rise to): the one
## its lots were laid out for while the fabric has that, else drawn anew.
static func zone(block: Dictionary, fabric: String) -> String:
	var laid_out: String = block.get("lots_zone", "")
	for option in spec(fabric).zones:
		if option[0] == laid_out:
			return laid_out
	return _draw(GROWN_ZONES.get(fabric, spec(fabric).zones), int(block.get("seed", 0)))


static func _draw(zones: Array, seed_value: int) -> String:
	var choice: int = posmod(seed_value, 100)
	for option in zones:
		choice -= int(option[1])
		if choice < 0:
			return option[0]
	return zones[0][0]


static func start_level(fabric: String, zone_name: String) -> int:
	return int(spec(fabric).level.get(zone_name, 1))


## The block's zone, lot density, character and starting level, from its
## fabric: {zone, density, character, level, fabric}.
static func block_plan(block: Dictionary) -> Dictionary:
	# Lots keep the geometry of the fabric they were first laid out in; a
	# block that moved up since rebuilds on the same lots.
	var fabric: String = block.get("lots_fabric", block.get("fabric", ROWS))
	var data: Dictionary = spec(fabric)
	var zone_name: String = zone(block, fabric)
	return {"fabric": fabric, "zone": zone_name, "density": int(data.density), "character": data.character, "level": start_level(fabric, zone_name)}


## The level a block's buildings may densify to: a chosen fabric caps it.
static func level_cap(block: Dictionary) -> int:
	# Office parks stay low: their parking is their front yard.
	if block.get("fabric", "") in [OFFICE_PARK, BIG_BOX]:
		return int(spec(block.fabric).max)
	if block.get("fabric_auto", true) or not block.has("fabric"):
		return 99
	return int(spec(block.fabric).max)


## The town's radius (km) the gradient spans: set when the town is founded,
## growing with the land its districts cover.
static func town_radius(region, city_id: int) -> float:
	var city: Dictionary = region.cities[city_id]
	var radius: float = float(city.get("fabric_radius_km", 0.0))
	var land := 0.0
	for neighborhood_id in city.get("neighborhood_ids", []):
		var neighborhood = region.neighborhoods[neighborhood_id]
		if neighborhood.street_layout != null:
			land += Geography.polygon_area(neighborhood.street_layout.polygon)
	return maxf(maxf(radius, sqrt(land / PI)), 0.4)


## What the field needs about a town around `box`: its centre, radius, top
## fabric, nearby arterial segments and industry bearing. Built once per
## layout; read-only on the region, so worker threads may build it.
static func context(region, city_id: int, box: Rect2) -> Dictionary:
	# (Empty if the city is gone: a worker can outlive the region it read.)
	if city_id < 0 or city_id >= region.cities.size():
		return {}
	var city: Dictionary = region.cities[city_id]
	var radius: float = town_radius(region, city_id)
	var top: String = top_fabric(region, city_id, radius)
	var segments: Array = []
	var reach: Rect2 = box.grow(ARTERIAL_REACH_KM)
	for link in region.road_links:
		if link.road_class != Roads.ARTERIAL or link.points.size() < 2:
			continue
		for index in range(1, link.points.size()):
			var a: Vector2 = link.points[index - 1]
			var b: Vector2 = link.points[index]
			if Rect2(a, Vector2.ZERO).expand(b).intersects(reach):
				segments.append([a, b])
	return {"center": city.center_km, "radius": radius, "peak": peak(radius), "top": top, "arterials": segments, "industry": industry_bearing(region, city_id), "seed": int(region.generation_seed) + city_id * 7919}


## The densest fabric a town of this size builds: towers only in a large
## town, a mixed-use core in a middling one.
static func top_fabric(region, city_id: int, radius: float = -1.0) -> String:
	if radius < 0.0:
		radius = town_radius(region, city_id)
	var households := 0
	for neighborhood_id in region.cities[city_id].get("neighborhood_ids", []):
		households += int(region.neighborhoods[neighborhood_id].households)
	if radius >= DOWNTOWN_RADIUS_KM or households >= 4000:
		return DOWNTOWN
	if radius >= CORE_RADIUS_KM or households >= 1500:
		return CORE
	return MAIN_STREET


## Land value (for its main use, 0–100) a block needs before it moves up to
## this fabric.
const STEP_VALUE := {ROWS: 48.0, APARTMENTS: 55.0, MAIN_STREET: 62.0, CORE: 60.0, DOWNTOWN: 66.0}


## Arterial closeness (the land value's "arterial" factor) of a main
## street's frontage: a block centre about 40 m from the road.
const MAIN_STREET_FRONTAGE := 0.85


## The fabric an Auto block moves up to once its land is worth it, or "":
## one step along the ladder, homes on a valuable shopping street to a main
## street, quiet industry to flats. `values` holds land values by use;
## "frontage" its arterial closeness; `top` is the town's densest fabric, `cap` the policy level cap, `shift`
## the policy threshold shift, `keep_use` whether policies keep uses.
static func next_fabric(fabric: String, values: Dictionary, top: String, cap: int, shift: float = 0.0, keep_use: bool = false, main_street: bool = false) -> String:
	var homes: float = float(values.get("Residential", 0.0))
	var shops: float = float(values.get("Commercial", 0.0))
	var offices: float = float(values.get("Office", 0.0))
	var next := ""
	match fabric:
		SUBURBAN:
			if homes >= STEP_VALUE[ROWS] + shift:
				next = ROWS
		ROWS, APARTMENTS:
			# Shops take over homes only on an arterial's frontage (or where a
			# main street policy asks for them).
			var frontage: bool = main_street or float(values.get("frontage", 0.0)) >= MAIN_STREET_FRONTAGE
			if fabric == ROWS and not keep_use and frontage and shops >= (STEP_VALUE[MAIN_STREET] - 8.0 if main_street else STEP_VALUE[MAIN_STREET]) + shift and shops > homes + (2.0 if main_street else 10.0):
				next = MAIN_STREET
			elif fabric == ROWS and homes >= STEP_VALUE[APARTMENTS] + shift:
				next = APARTMENTS
			elif fabric == APARTMENTS and float(values.get("Mixed", (homes + shops) * 0.5)) >= STEP_VALUE[CORE] + shift:
				next = CORE
		MAIN_STREET:
			if shops >= STEP_VALUE[CORE] + shift:
				next = CORE
		CORE:
			if offices >= STEP_VALUE[DOWNTOWN] + shift:
				next = DOWNTOWN
		INDUSTRY:
			if not keep_use and float(values.get("Industry", 0.0)) < 30.0 and homes >= 45.0:
				next = APARTMENTS
	if next.is_empty() or _capped(next, top) != next:
		return ""
	# The policy cap: the new fabric's buildings must fit under it.
	for level in spec(next).level.values():
		if int(level) > cap:
			return ""
	return next


## The bearing (radians) of the town's industrial sector: towards the
## nearest highway, else a direction drawn from the town's seed.
static func industry_bearing(region, city_id: int) -> float:
	var city: Dictionary = region.cities[city_id]
	if city.has("industry_bearing"):
		return float(city.industry_bearing)
	var center: Vector2 = city.center_km
	var best := 3.0
	var bearing: float = float(posmod(hash("%d:industry:%d" % [region.generation_seed, city_id]), 3600)) / 3600.0 * TAU
	for link in region.road_links:
		if link.road_class != Roads.HIGHWAY:
			continue
		for point in link.points:
			var distance: float = point.distance_to(center)
			if distance < best and distance > 0.2:
				best = distance
				bearing = (point - center).angle()
	return bearing


## Urban intensity at `point`, 0 (open country) to about 1 (the centre).
static func intensity(ctx: Dictionary, point: Vector2) -> float:
	var distance: float = point.distance_to(ctx.center) / float(ctx.radius)
	var value: float = float(ctx.peak) * (1.0 - distance * 0.82)
	var arterial: float = arterial_distance(ctx, point)
	value += ARTERIAL_LIFT * clampf(1.0 - arterial / ARTERIAL_REACH_KM, 0.0, 1.0)
	value += NOISE * (smooth_noise(point, int(ctx.seed)) * 2.0 - 1.0)
	return clampf(value, 0.0, 1.0)


static func arterial_distance(ctx: Dictionary, point: Vector2) -> float:
	var best := INF
	for segment in ctx.arterials:
		best = minf(best, point.distance_to(Geometry2D.get_closest_point_to_segment(point, segment[0], segment[1])))
	return best


## The fabric the field gives a block centred at `point`.
static func auto_fabric(ctx: Dictionary, point: Vector2) -> String:
	var value: float = intensity(ctx, point)
	var distance: float = point.distance_to(ctx.center) / float(ctx.radius)
	var offset: Vector2 = point - ctx.center
	if distance >= INDUSTRY_FROM and offset.length() > 0.01 and absf(angle_difference(offset.angle(), float(ctx.industry))) < INDUSTRY_SECTOR * 0.5:
		return INDUSTRY
	var fabric: String = SUBURBAN
	for band in BANDS:
		if value >= float(band[0]):
			fabric = band[1]
			break
	fabric = _capped(fabric, ctx.top)
	if fabric in [SUBURBAN, ROWS] and ctx.top != MAIN_STREET and distance >= OFFICE_PARK_FROM and offset.length() > 0.01 and absf(angle_difference(offset.angle(), office_park_bearing(ctx))) < OFFICE_PARK_SECTOR * 0.5 and arterial_distance(ctx, point) <= OFFICE_PARK_REACH_KM:
		# Some office park blocks hold big stores: a retail park.
		if posmod(hash(Vector2i(roundi(point.x * 100.0), roundi(point.y * 100.0))), 100) < RETAIL_SHARE:
			return BIG_BOX
		return OFFICE_PARK
	# A grocery store on an arterial now and then, among the suburbs.
	if fabric in [SUBURBAN, ROWS, APARTMENTS] and distance >= BIG_BOX_FROM and arterial_distance(ctx, point) <= BIG_BOX_REACH_KM and point.distance_to(big_box_site(point, int(ctx.seed))) <= BIG_BOX_SITE_KM:
		return BIG_BOX
	if value >= MAIN_STREET_BAND.x and value < MAIN_STREET_BAND.y and distance < MAIN_STREET_REACH and fabric != DOWNTOWN and fabric != CORE and arterial_distance(ctx, point) <= FRONTAGE_KM:
		return MAIN_STREET
	return fabric


## The bearing of the town's office park sector: a quarter turn from its
## industry, to one side or the other by the town's seed.
static func office_park_bearing(ctx: Dictionary) -> float:
	return float(ctx.industry) + PI * (0.5 if posmod(int(ctx.seed), 2) == 0 else -0.5)


## The spot a big-box store is drawn to in the cell around `point`.
static func big_box_site(point: Vector2, seed_value: int) -> Vector2:
	var cell := Vector2i(floori(point.x / BIG_BOX_CELL_KM), floori(point.y / BIG_BOX_CELL_KM))
	var value: int = hash([seed_value, cell.x, cell.y, "big box"])
	var offset := Vector2(float(posmod(value, 1000)) / 1000.0, float(posmod(value / 1000, 1000)) / 1000.0)
	return (Vector2(cell) + offset) * BIG_BOX_CELL_KM


## A fabric no denser than the town's top.
static func _capped(fabric: String, top: String) -> String:
	if fabric == DOWNTOWN and top != DOWNTOWN:
		return CORE if top == CORE else APARTMENTS
	if fabric == CORE and top == MAIN_STREET:
		return APARTMENTS
	return fabric


## Smooth value noise in [0, 1] on a NOISE_KM lattice.
static func smooth_noise(point: Vector2, seed_value: int) -> float:
	var scaled: Vector2 = point / NOISE_KM
	var cell := Vector2i(floori(scaled.x), floori(scaled.y))
	var t: Vector2 = scaled - Vector2(cell)
	t = t * t * (Vector2(3.0, 3.0) - 2.0 * t)
	var a: float = _lattice(cell, seed_value)
	var b: float = _lattice(cell + Vector2i(1, 0), seed_value)
	var c: float = _lattice(cell + Vector2i(0, 1), seed_value)
	var d: float = _lattice(cell + Vector2i(1, 1), seed_value)
	return lerpf(lerpf(a, b, t.x), lerpf(c, d, t.x), t.y)


static func _lattice(cell: Vector2i, seed_value: int) -> float:
	return float(posmod(hash([seed_value, cell.x, cell.y]), 10007)) / 10006.0


## Map colours for the district tool, one per fabric.
const COLORS := {
	DOWNTOWN: Color("4a5f8c"), CORE: Color("8a6bb0"), MAIN_STREET: Color("d4894a"), APARTMENTS: Color("c86f78"),
	ROWS: Color("d9b46c"), SUBURBAN: Color("8cbf7c"), SHOPS: Color("e3b23c"), BIG_BOX: Color("c9853a"), OFFICE_PARK: Color("6f73a8"), INDUSTRY: Color("8d8f9e"),
}


static func block_center(block: Dictionary) -> Vector2:
	return Geography._bounds(block.polygon).get_center()


## Gives every block of the layout without a fabric its Auto fabric, and
## the player's `chosen` ones ({block index: fabric}) theirs. `shown` are
## Auto fabrics already shown to the player ({block index: fabric}): they are
## kept as Auto. Returns whether any block changed.
static func assign(region, city_id: int, layout, chosen: Dictionary = {}, shown: Dictionary = {}) -> bool:
	if layout == null or layout.blocks.is_empty():
		return false
	var missing := false
	for block in layout.blocks:
		if not block.has("fabric"):
			missing = true
			break
	if not missing and chosen.is_empty():
		return false
	var ctx: Dictionary = context(region, city_id, layout.bounds)
	if ctx.is_empty():
		return false
	var changed := false
	for index in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[index]
		var wanted: String = String(chosen.get(index, chosen.get(str(index), AUTO)))
		var auto: String = String(shown.get(index, shown.get(str(index), AUTO)))
		if FABRICS.has(wanted):
			if block.get("fabric", "") != wanted or block.get("fabric_auto", true):
				block["fabric"] = wanted
				block["lots_fabric"] = wanted
				block["lots_zone"] = new_zone(wanted, int(block.get("seed", 0)))
				block["fabric_auto"] = false
				changed = true
		elif not block.has("fabric"):
			block["fabric"] = auto if FABRICS.has(auto) else auto_fabric(ctx, block_center(block))
			block["lots_fabric"] = block.fabric
			block["lots_zone"] = new_zone(block.fabric, int(block.get("seed", 0)))
			block["fabric_auto"] = true
			changed = true
		layout.blocks[index] = block
	return changed


## The fabric each block of a layout would get, without changing it:
## {index: fabric} for the tool's preview.
static func preview(region, city_id: int, layout) -> Dictionary:
	var ctx: Dictionary = context(region, city_id, layout.bounds)
	var result: Dictionary = {}
	if ctx.is_empty():
		return result
	for index in range(layout.blocks.size()):
		if not layout.blocks[index].park:
			result[index] = auto_fabric(ctx, block_center(layout.blocks[index]))
	return result


## Zone shares (whole percent) of a layout's blocks by area, for districts
## whose statistics still read shares.
static func zone_shares(layout) -> Dictionary:
	var areas: Dictionary = {"Residential": 0.0, "Commercial": 0.0, "Office": 0.0, "Mixed": 0.0, "Industry": 0.0}
	var total := 0.0
	for block in layout.blocks:
		if block.park or block.get("demolished", false) or not block.has("fabric"):
			continue
		var area: float = float(block.get("area_ha", 1.0))
		areas[zone(block, block.fabric)] += area
		total += area
	if total <= 0.0:
		return {}
	var shares: Dictionary = {}
	var given := 0
	for zone_name in areas:
		shares[zone_name] = roundi(areas[zone_name] / total * 100.0)
		given += shares[zone_name]
	shares["Residential"] = maxi(0, int(shares.Residential) + 100 - given)
	return shares
