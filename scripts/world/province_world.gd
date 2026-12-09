extends RefCounted
## World generation for the province world (docs/level_views_plan.md, 7b).
## A new game generates the start province and the ring around it; each
## province is a County holding a few town sites (scored as in the fixed
## state: harbours, river crossings, valleys, lowland); counties group into
## Regions as they are generated. The player's start town is the best
## harbour or river site in the start province (or, failing that, one of
## its neighbours).

const RegionData = preload("res://scripts/simulation/region_data.gd")
const NeighborhoodData = preload("res://scripts/simulation/neighborhood_data.gd")
const JurisdictionData = preload("res://scripts/simulation/jurisdiction_data.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")
const TownSites = preload("res://scripts/world/town_sites.gd")
const LandQuery = preload("res://scripts/simulation/land_query.gd")
const Provinces = preload("res://scripts/world/province_grid.gd")
const WorldField = preload("res://scripts/world/world_field.gd")
const WorldTerrain = preload("res://scripts/world/world_terrain.gd")
const CityUnlocks = preload("res://scripts/world/city_unlocks.gd")

const SITE_SPACING_KM := 14.0
const SITE_SAMPLE_KM := 5.0
const KM2_PER_SITE := 260.0
const MIN_COUNTY_KM2 := 120.0
const PROVINCES_PER_REGION := 6
## Founding districts of the player's first town.
const START_DISTRICTS := 8
const CITY_NAMES := ["Harbor", "Midvale", "Northbank", "Eastport", "Westfield", "Cedar", "South Ridge", "Lakeside", "Port Union", "Oakview", "Sunvale", "Riverton", "Stonefield", "Brookhaven", "Clearwater", "Hillcrest", "Fairhaven", "Millbrook", "Ashford", "Kingsport", "Greenvale", "Redcliff", "Bayview", "Elmwood", "Granite Falls", "Westmere", "Pinecrest", "Silverton", "Maplewood", "Fox Hollow", "Highgate", "Seabrook", "Alder Bay", "Birchmont", "Coldwater", "Dunmore", "Eastbrook", "Fernhill", "Glenhaven", "Hartwell", "Ironbridge", "Juniper", "Kestrel", "Larkspur", "Marlow", "Newhaven", "Oldcastle", "Pembrook", "Quarry Hill", "Rosedale", "Saltmarsh", "Thornbury", "Upton", "Violet Bay", "Willowmere", "Yarrow", "Ambleside", "Bramley", "Castlerock", "Dovercourt", "Easton", "Foxley", "Greystone", "Hollins"]


## Builds the region (jurisdictions, terrain, towns and the start) up to the
## point where RegionGenerator seeds districts. Returns the region.
static func generate(seed_value: int, progress = null):
	var region = RegionData.new()
	region.generation_seed = seed_value
	region.is_large_scale = false
	var state = RegionGenerator._add_jurisdiction(region, JurisdictionData.STATE, region.state_name, -1)
	state.income_tax_rate = 0.10
	state.treasury = 500000000.0
	var field = WorldField.new(seed_value)
	region.terrain = WorldTerrain.create(field)
	region.terrain.world["field"] = field
	if progress != null: progress.report("Shaping terrain and placing cities", region)
	expand(region, Provinces.ring(Vector2i.ZERO, 1))
	if region.cities.is_empty():
		region.generation_errors.append("No town sites near the start.")
		return region
	# The start: the best harbour or river town near the centre.
	var start := -1
	var best := -INF
	for city in region.cities:
		if int(city.initial_neighborhood_count) == 0:
			continue
		# The centre province is preferred; its neighbours stand in when it
		# has no room for a town (a narrow headland, say).
		var score: float = float(city.attraction_score) + (0.5 if String(city.founding_reason) in ["Natural harbor", "River crossing"] else 0.0) - (0.0 if city.province == Vector2i.ZERO else 1.0)
		if score > best:
			best = score
			start = int(city.id)
	if start < 0:
		region.generation_errors.append("No province near the start has an inhabited town.")
		return region
	region.cities[start].initial_neighborhood_count = maxi(int(region.cities[start].initial_neighborhood_count), START_DISTRICTS)
	region.cities[start].core_clearance_km = TownSites.core_radius(int(region.cities[start].initial_neighborhood_count))
	region.cities[start].settlement_role = "Market town"
	region.start_city_id = start
	CityUnlocks.assign_start(region)
	# Generation runs one ring of provinces past every revealed town.
	var revealed: Array[Vector2i] = revealed_provinces(region)
	var missing: Array[Vector2i] = []
	for grid in revealed:
		for neighbour in Provinces.ring(grid, 1):
			if not region.provinces.has(neighbour) and not missing.has(neighbour):
				missing.append(neighbour)
	if not missing.is_empty():
		expand(region, missing)
	WorldTerrain.reveal(region.terrain, revealed)
	for city in region.cities:
		StateGeography.place_city_seed(region, city)
	return region


## Generates the ring of provinces around every revealed town that is still
## missing, with their counties and (hidden, dormant) towns. Run on a worker
## after towns are revealed; the caller gives the region its own terrain copy.
## Returns the provinces added.
static func grow_ring(region, stages: Dictionary = {}) -> Array[Vector2i]:
	var missing: Array[Vector2i] = []
	for grid in revealed_provinces(region):
		for neighbour in Provinces.ring(grid, 1):
			if not region.provinces.has(neighbour) and not missing.has(neighbour):
				missing.append(neighbour)
	if missing.is_empty():
		return missing
	var first_city: int = region.cities.size()
	var first_district: int = region.neighborhoods.size()
	var started: int = Time.get_ticks_usec()
	var terrain_stages: Dictionary = expand(region, missing)
	for key in terrain_stages:
		stages["new provinces: terrain " + key] = terrain_stages[key]
	stages["new provinces: counties and town sites"] = Time.get_ticks_usec() - started - terrain_stages.values().reduce(func(a, b): return a + b, 0)
	started = Time.get_ticks_usec()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([region.generation_seed, first_city])
	for city_id in range(first_city, region.cities.size()):
		StateGeography.place_city_seed(region, region.cities[city_id])
	for neighborhood_id in range(first_district, region.neighborhoods.size()):
		var neighborhood = region.neighborhoods[neighborhood_id]
		RegionGenerator._initial_zoning(region, neighborhood)
		RegionGenerator._populate_capacity_and_occupancy(neighborhood, rng, region.cities[neighborhood.city_id]["density"])
		StateGeography.initialize_neighborhood_development(region, neighborhood)
	load("res://scripts/simulation/road_network_generator.gd").add_place_nodes(region, first_district, first_city)
	stages["new provinces: town seeds"] = Time.get_ticks_usec() - started
	return missing


static func revealed_provinces(region) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	for city in region.cities:
		if CityUnlocks.status(region, int(city.id)) != CityUnlocks.HIDDEN and not result.has(city.province):
			result.append(city.province)
	return result


## Generates provinces: terrain, then a County with its town sites for each.
## Returns the terrain's timings per stage (microseconds).
static func expand(region, grids: Array[Vector2i]) -> Dictionary:
	var field = region.terrain.world.field
	var added: Array[Vector2i] = []
	for grid in grids:
		if not region.provinces.has(grid):
			added.append(grid)
	if added.is_empty():
		return {}
	var stages: Dictionary = WorldTerrain.grow(region.terrain, field, added)
	var state = region.jurisdictions[0]
	state.polygon_km = region.terrain.land_polygon
	state.land_query = region.terrain.land_query
	StateGeography.update_bounds(state)
	for grid in added:
		_add_province(region, field, grid)
	for status_index in range(region.city_status.size(), region.cities.size()):
		region.city_status.append(CityUnlocks.HIDDEN)
	return stages


static func _add_province(region, field, grid: Vector2i) -> void:
	var entry := {"county_id": -1, "region_id": -1}
	region.provinces[grid] = entry
	var cell: PackedVector2Array = Provinces.polygon(field.seed_value, grid)
	var land := PackedVector2Array()
	var largest := 0.0
	for part in Geometry2D.intersect_polygons(cell, region.terrain.land_polygon):
		if Geometry2D.is_polygon_clockwise(part):
			continue
		var area: float = StateGeography.polygon_area(part)
		if area > largest:
			largest = area
			land = part
	if largest < MIN_COUNTY_KM2:
		return
	var sites: Array[Dictionary] = _sites(region, field, grid, land, largest)
	if sites.is_empty():
		return
	var region_index: int = _region_for(region, grid)
	var planning_region = region.jurisdictions[region.region_ids[region_index]]
	var county_index: int = region.county_ids.size()
	var county = RegionGenerator._add_jurisdiction(region, JurisdictionData.COUNTY, "County", planning_region.id)
	county.income_tax_rate = 0.02
	county.property_tax_rate = 0.005
	county.sales_tax_rate = 0.02
	county.treasury = 50000000.0
	county.polygon_km = land
	StateGeography.update_bounds(county)
	region.county_ids.append(county.id)
	entry.county_id = county_index
	entry.region_id = region_index
	_merge_region_polygon(region, planning_region, land)
	# Town polygons: the sites' Voronoi cells within the county's land.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([field.seed_value, grid.x, grid.y, 77])
	for index in range(sites.size()):
		var site: Dictionary = sites[index]
		var area_polygon: PackedVector2Array = land
		for other in range(sites.size()):
			if other != index:
				area_polygon = Provinces._clip_to_bisector(area_polygon, site.point, sites[other].point)
		_add_city(region, county, county_index, region_index, site, area_polygon, index, rng, grid)
	if county.name == "County":
		county.name = "%s County" % region.cities[region.cities.size() - sites.size()].name
	if planning_region.name == "Region":
		planning_region.name = "%s Region" % region.cities[region.cities.size() - sites.size()].name


## Scored town sites in the province's land, best first, keeping a distance
## from each other and from towns in provinces generated earlier.
static func _sites(region, field, grid: Vector2i, land: PackedVector2Array, area_km2: float) -> Array[Dictionary]:
	var candidates: Array[Dictionary] = []
	for coast in region.terrain.shorelines:
		for index in range(4, coast.size() - 4, 6):
			var shore: Vector2 = coast[index]
			if not Geometry2D.is_point_in_polygon(shore, land) and not _near(shore, land, 12.0):
				continue
			var tangent: Vector2 = (coast[index + 2] - coast[index - 2]).normalized()
			var inward: Vector2 = tangent.orthogonal()
			if not region.terrain.land_query.contains(shore + inward * 3.0):
				inward = -inward
			var shelter: float = TownSites.harbor_score(coast, index, inward)
			for distance in [5.0, 8.0]:
				var point: Vector2 = shore + inward * distance
				if Geometry2D.is_point_in_polygon(point, land):
					var site: Dictionary = TownSites.score(region, point, "shore:%d:%d:%d" % [grid.x, grid.y, index * 10 + int(distance)], shelter)
					if not site.is_empty():
						candidates.append(site)
	var box := Rect2(land[0], Vector2.ZERO)
	for point in land:
		box = box.expand(point)
	for y in range(floori(box.position.y / SITE_SAMPLE_KM), ceili(box.end.y / SITE_SAMPLE_KM)):
		for x in range(floori(box.position.x / SITE_SAMPLE_KM), ceili(box.end.x / SITE_SAMPLE_KM)):
			var jitter := Vector2(Provinces.random(field.seed_value, Vector2i(x, y), 21) - 0.5, Provinces.random(field.seed_value, Vector2i(x, y), 22) - 0.5) * 3.0
			var point: Vector2 = (Vector2(x, y) + Vector2(0.5, 0.5)) * SITE_SAMPLE_KM + jitter
			if not Geometry2D.is_point_in_polygon(point, land):
				continue
			var site: Dictionary = TownSites.score(region, point, "land:%d:%d" % [x, y], 0.0)
			if not site.is_empty():
				candidates.append(site)
	candidates.sort_custom(func(a: Dictionary, b: Dictionary): return a.score > b.score if not is_equal_approx(a.score, b.score) else a.key < b.key)
	var wanted: int = clampi(roundi(area_km2 / KM2_PER_SITE), 1, 6)
	var chosen: Array[Dictionary] = []
	for site in candidates:
		if chosen.size() >= wanted:
			break
		# The first two sites become towns: their founding districts (up to
		# START_DISTRICTS for the player's town) must fit on dry, gentle land.
		var core: float = TownSites.core_radius(START_DISTRICTS) if chosen.is_empty() else (TownSites.core_radius(1) if chosen.size() == 1 else 0.0)
		if core > 0.0 and not (TownSites.core_fits(region, site, core) and _inside(site.point, land, core + 1.0)):
			continue
		var clear := true
		for other in chosen:
			clear = clear and site.point.distance_to(other.point) >= SITE_SPACING_KM
		for city in region.cities:
			clear = clear and site.point.distance_to(city.center_km) >= SITE_SPACING_KM
		if clear:
			chosen.append(site)
	return chosen


## Whether a circle lies inside the polygon (the town's founding streets must
## stay inside its county).
static func _inside(center: Vector2, polygon: PackedVector2Array, radius: float) -> bool:
	for index in range(16):
		if not Geometry2D.is_point_in_polygon(center + Vector2.from_angle(index * TAU / 16.0) * radius, polygon):
			return false
	return true


static func _near(point: Vector2, polygon: PackedVector2Array, distance: float) -> bool:
	for index in range(polygon.size()):
		if Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()]).distance_to(point) < distance:
			return true
	return false


## A new province joins the region of its largest generated neighbour unless
## that region is full; otherwise it starts a new region.
static func _region_for(region, grid: Vector2i) -> int:
	var sizes: Dictionary = {}
	for other in region.provinces:
		var index: int = region.provinces[other].region_id
		if index >= 0:
			sizes[index] = sizes.get(index, 0) + 1
	var best := -1
	var best_size := -1
	for offset in Provinces.NEIGHBOURS:
		var neighbour: Vector2i = grid + offset
		if not region.provinces.has(neighbour):
			continue
		var index: int = region.provinces[neighbour].region_id
		if index >= 0 and sizes.get(index, 0) < PROVINCES_PER_REGION and sizes.get(index, 0) > best_size:
			best = index
			best_size = sizes.get(index, 0)
	if best >= 0:
		return best
	var planning_region = RegionGenerator._add_jurisdiction(region, JurisdictionData.REGION, "Region", 0)
	planning_region.treasury = 300000000.0
	region.region_ids.append(planning_region.id)
	return region.region_ids.size() - 1


static func _merge_region_polygon(region, planning_region, land: PackedVector2Array) -> void:
	if planning_region.polygon_km.size() < 3:
		planning_region.polygon_km = land
	else:
		var merged: Array = Geometry2D.merge_polygons(planning_region.polygon_km, land)
		var outer := PackedVector2Array()
		var largest := 0.0
		for part in merged:
			if Geometry2D.is_polygon_clockwise(part):
				continue
			var area: float = StateGeography.polygon_area(part)
			if area > largest:
				largest = area
				outer = part
		if not outer.is_empty():
			planning_region.polygon_km = outer
	StateGeography.update_bounds(planning_region)


## Town roles: the best site in a province is a market town (sometimes a
## regional centre), the next a town; the rest are sites for later growth.
static func _add_city(region, county, county_index: int, region_index: int, site: Dictionary, polygon: PackedVector2Array, rank: int, rng: RandomNumberGenerator, grid: Vector2i) -> void:
	var city_id: int = region.cities.size()
	var name: String = CITY_NAMES[posmod(int(hash([region.generation_seed, city_id])) , CITY_NAMES.size())]
	var used: Dictionary = {}
	for other in region.cities:
		used[other.name] = true
	var attempt := 0
	while used.has(name):
		attempt += 1
		name = CITY_NAMES[posmod(int(hash([region.generation_seed, city_id, attempt])), CITY_NAMES.size())]
		if attempt > CITY_NAMES.size():
			name = "%s %d" % [name, city_id]
	var role := "Undeveloped"
	var count := 0
	if rank == 0:
		role = "Regional center" if site.score > 0.62 and rng.randf() < 0.25 else "Market town"
		count = 8 if role == "Regional center" else 3
	elif rank == 1 and rng.randf() < 0.6:
		role = "Town"
		count = 1
	var density: int = 1 if role == "Regional center" else 0
	var city = RegionGenerator._add_jurisdiction(region, JurisdictionData.CITY, name, county.id)
	city.treasury = 10000000.0
	city.polygon_km = polygon
	StateGeography.update_bounds(city)
	region.city_jurisdiction_ids.append(city.id)
	var neighborhood = NeighborhoodData.new()
	neighborhood.id = region.neighborhoods.size()
	neighborhood.city_id = city_id
	neighborhood.county_id = county_index
	neighborhood.region_id = region_index
	neighborhood.name = "%s · 1" % name
	var district = RegionGenerator._add_jurisdiction(region, JurisdictionData.NEIGHBORHOOD, neighborhood.name, city.id)
	district.treasury = 1000000.0
	neighborhood.jurisdiction_id = district.id
	region.neighborhood_jurisdiction_ids.append(district.id)
	neighborhood.developable_area_ha = float(rng.randi_range(80, 130))
	neighborhood.zone_shares = RegionGenerator.ARCHETYPES[city_id % RegionGenerator.ARCHETYPES.size()].duplicate(true)
	for zone in RegionData.ZONE_TYPES:
		neighborhood.zone_density[zone] = clampi(density + rng.randi_range(-1, 1), 0, 2)
	region.neighborhoods.append(neighborhood)
	var current_id: int = district.id
	while current_id >= 0:
		region.jurisdictions[current_id].neighborhood_ids.append(neighborhood.id)
		current_id = region.jurisdictions[current_id].parent_id
	region.cities.append({
		"id": city_id, "name": name, "center_km": site.point, "neighborhood_ids": [neighborhood.id] as Array[int],
		"county_id": county_index, "region_id": region_index, "jurisdiction_id": city.id, "density": density,
		"growth_policy": {"enabled": false, "allowance": 0, "last_month": -1},
		"urban_policy": {"growth_focus": 0, "block_design": 0, "land_use_focus": 0, "density": density},
		"site_id": site.key, "settlement_role": role, "settlement_pattern": role if count > 0 else "Undeveloped",
		"municipal_pattern": "Settlement", "municipal_anchor": "", "founding_reason": site.reason,
		"attraction_score": site.score, "cluster_id": 0, "initial_neighborhood_count": count,
		"core_clearance_km": TownSites.core_radius(count) if count > 0 else 0.1, "province": grid,
	})
	if count > 0:
		# Before the start is chosen every inhabited town is a candidate; towns
		# found later are inhabited but hidden.
		if region.city_status.is_empty():
			region.starting_city_ids.append(city_id)
			if role == "Regional center":
				region.regional_center_ids.append(city_id)
		else:
			region.inhabited_city_ids.append(city_id)
