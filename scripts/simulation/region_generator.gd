extends RefCounted

const RegionData = preload("res://scripts/simulation/region_data.gd")
const NeighborhoodData = preload("res://scripts/simulation/neighborhood_data.gd")
const JurisdictionData = preload("res://scripts/simulation/jurisdiction_data.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")

const ARCHETYPES = [
	{"Residential": 45, "Commercial": 10, "Office": 5, "Mixed": 30, "Industry": 10},
	{"Residential": 20, "Commercial": 30, "Office": 20, "Mixed": 25, "Industry": 5},
	{"Residential": 20, "Commercial": 15, "Office": 35, "Mixed": 25, "Industry": 5},
	{"Residential": 20, "Commercial": 10, "Office": 5, "Mixed": 15, "Industry": 50},
]
const HOUSING_YIELDS = {"Residential": [10, 35, 85], "Mixed": [5, 18, 45]}
const JOB_YIELDS = {"Commercial": [18, 45, 90], "Office": [25, 75, 150], "Mixed": [12, 35, 70], "Industry": [12, 28, 55]}
const JOB_SKILL_MIX = {"Commercial": [0.55, 0.35, 0.10], "Office": [0.10, 0.35, 0.55], "Mixed": [0.30, 0.40, 0.30], "Industry": [0.40, 0.45, 0.15]}


## A new game: the province world, grown outward from one town.
static func generate_region(seed_value: int, progress=null):
	var region = load("res://scripts/world/province_world.gd").generate(seed_value, progress)
	if not region.generation_errors.is_empty():
		return region
	_seed_anchor_neighborhoods(region)
	if not region.generation_errors.is_empty():
		return region
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	for neighborhood in region.neighborhoods:
		_initial_zoning(region, neighborhood)
		_populate_capacity_and_occupancy(neighborhood, rng, region.cities[neighborhood.city_id]["density"])
	StateGeography.initialize_development(region)
	return region


static func _seed_anchor_neighborhoods(region) -> void:
	for city_id in region.starting_city_ids:
		seed_city_districts(region, city_id)
		if not region.generation_errors.is_empty():
			return


## Grow a town's single generated district into its founding districts on
## the cells around its centre. Returns the districts it added.
static func seed_city_districts(region, city_id: int) -> Array:
	var created: Array = []
	var target: int = int(region.cities[city_id]["initial_neighborhood_count"])
	var center: Vector2 = region.cities[city_id]["center_km"]
	var origin: Vector2i = StateGeography.cell_grid_at_point(region.generation_seed, center)
	var occupied: Dictionary = {}
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		occupied[region.neighborhoods[neighborhood_id].cell_grid] = true
	var added := 0
	for radius in range(1, 10):
		for offset_y in range(-radius, radius + 1):
			for offset_x in range(-radius, radius + 1):
				if maxi(absi(offset_x), absi(offset_y)) != radius or added >= target - 1:
					continue
				var grid := origin + Vector2i(offset_x, offset_y)
				if occupied.has(grid):
					continue
				var cell_center: Vector2 = StateGeography.cell_site(region.generation_seed, grid)
				if not region.jurisdictions[region.city_jurisdiction_ids[city_id]].contains_point(cell_center):
					continue
				var polygon: PackedVector2Array = StateGeography.cell_polygon(region, city_id, grid)
				if polygon.size() < 3 or StateGeography.polygon_area(polygon) < 0.4:
					continue
				created.append(append_neighborhood(region, city_id, polygon, grid, false))
				occupied[grid] = true
				added += 1
		if added >= target - 1:
			break
	if added!=target-1:
		region.generation_errors.append("Could not fit all %d starting districts for city %d." % [target,city_id])
	return created


static func append_neighborhood(region, city_id: int, polygon: PackedVector2Array, grid: Vector2i, populate: bool = true):
	var city: Dictionary = region.cities[city_id]
	var local_id: int = city["neighborhood_ids"].size()
	var neighborhood = NeighborhoodData.new()
	neighborhood.id = region.neighborhoods.size()
	neighborhood.city_id = city_id
	neighborhood.county_id = city["county_id"]
	neighborhood.region_id = city["region_id"]
	neighborhood.name = "%s · %d" % [city["name"], local_id + 1]
	var district = _add_jurisdiction(region, JurisdictionData.NEIGHBORHOOD, neighborhood.name, city["jurisdiction_id"])
	district.polygon_km = polygon
	StateGeography.update_bounds(district)
	neighborhood.jurisdiction_id = district.id
	neighborhood.position_km = district.center_km
	neighborhood.cell_grid = grid
	neighborhood.land_area_ha = StateGeography.polygon_area(polygon) * 100.0
	neighborhood.developable_area_ha = minf(105.0, neighborhood.land_area_ha)
	if region.terrain != null:
		neighborhood.developable_area_ha *= region.terrain.buildable_fraction(polygon)
	var defaults: Dictionary = zone_defaults(region, city_id, grid)
	neighborhood.zone_shares = defaults["shares"]
	neighborhood.zone_density = defaults["density"]
	var local_rng := RandomNumberGenerator.new()
	local_rng.seed = absi(region.generation_seed * 1000003 + city_id * 9176 + grid.x * 7309 + grid.y * 1543 + 7919)
	region.neighborhoods.append(neighborhood)
	city["neighborhood_ids"].append(neighborhood.id)
	region.neighborhood_jurisdiction_ids.append(district.id)
	var parent_id: int = district.id
	while parent_id >= 0:
		region.jurisdictions[parent_id].neighborhood_ids.append(neighborhood.id)
		parent_id = region.jurisdictions[parent_id].parent_id
	if populate:
		_populate_capacity_and_occupancy(neighborhood, local_rng, int(city["density"]))
	return neighborhood


static func zone_defaults(region, city_id: int, grid: Vector2i) -> Dictionary:
	var shares: Dictionary = ARCHETYPES[posmod(city_id * 13 + grid.x * 7 + grid.y * 11, ARCHETYPES.size())].duplicate(true)
	var density: Dictionary = {}
	var urban_policy: Dictionary = region.cities[city_id].get("urban_policy", {})
	match int(urban_policy.get("land_use_focus", 0)):
		1:
			shares = {"Residential": 55, "Commercial": 8, "Office": 7, "Mixed": 25, "Industry": 5}
		2:
			shares = {"Residential": 25, "Commercial": 20, "Office": 20, "Mixed": 25, "Industry": 10}
		3:
			shares = {"Residential": 35, "Commercial": 10, "Office": 10, "Mixed": 40, "Industry": 5}
	var rng := RandomNumberGenerator.new()
	rng.seed = absi(region.generation_seed * 1000003 + city_id * 9176 + grid.x * 7309 + grid.y * 1543)
	for zone in RegionData.ZONE_TYPES:
		density[zone] = clampi(int(urban_policy.get("density", region.cities[city_id]["density"])) + rng.randi_range(-1, 1), 0, 2)
	return {"shares": shares, "density": density}


## Zoning, capacity and residents of a founding district generated after the
## world (when its town is discovered); seeded per district, not by world order.
static func populate_founding_district(region, neighborhood) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = absi(region.generation_seed * 7919 + neighborhood.city_id * 104729 + neighborhood.cell_grid.x * 31 + neighborhood.cell_grid.y * 1009)
	neighborhood.jobs = 0
	neighborhood.shopping_attraction = 0.0
	neighborhood.jobs_by_skill = {"Entry": 0, "Skilled": 0, "Professional": 0}
	_initial_zoning(region, neighborhood)
	_populate_capacity_and_occupancy(neighborhood, rng, int(region.cities[neighborhood.city_id]["density"]))


static func _initial_zoning(region, neighborhood) -> void:
	var city: Dictionary=region.cities[neighborhood.city_id]
	if not region.starting_city_ids.has(neighborhood.city_id): return
	var index: int=city.neighborhood_ids.find(neighborhood.id)
	var primary: bool=region.primary_center_ids.has(neighborhood.city_id)
	var central: bool=index<ceili(float(city.initial_neighborhood_count)*(.25 if primary else .14))
	var density:=0
	if primary:
		density=2 if central else (1 if index<ceili(float(city.initial_neighborhood_count)*.6) else 0)
	elif city.settlement_role=="Regional center":
		density=2 if central else 1
	neighborhood.zone_shares={"Residential":35,"Commercial":15,"Office":20,"Mixed":25,"Industry":5} if central and primary else {"Residential":55,"Commercial":10,"Office":5,"Mixed":25,"Industry":5}
	# Founding downtowns stay compact even when their streets are organic.
	# Outside the core, the normal parcel character field still applies.
	if density==2: neighborhood.character_profile="Courtyard"
	for zone in RegionData.ZONE_TYPES:
		neighborhood.zone_density[zone]=density


static func _add_jurisdiction(region, kind: String, name: String, parent_id: int):
	var area = JurisdictionData.new()
	area.id = region.jurisdictions.size()
	area.kind = kind
	area.name = name
	area.parent_id = parent_id
	region.jurisdictions.append(area)
	if parent_id >= 0:
		region.jurisdictions[parent_id].child_ids.append(area.id)
	return area


static func _populate_capacity_and_occupancy(neighborhood, rng: RandomNumberGenerator, city_density: int) -> void:
	var housing_capacity := 0
	var job_capacity := 0
	var zone_job_capacity: Dictionary = {}
	for zone in RegionData.ZONE_TYPES:
		var hectares: float = neighborhood.developable_area_ha * float(neighborhood.zone_shares[zone]) / 100.0
		var density: int = neighborhood.zone_density[zone]
		if HOUSING_YIELDS.has(zone):
			housing_capacity += roundi(hectares * float(HOUSING_YIELDS[zone][density]))
		if JOB_YIELDS.has(zone):
			var capacity := roundi(hectares * float(JOB_YIELDS[zone][density]))
			zone_job_capacity[zone] = capacity
			job_capacity += capacity
	neighborhood.housing_capacity = housing_capacity
	neighborhood.job_capacity = job_capacity
	neighborhood.base_housing_capacity = housing_capacity
	neighborhood.base_job_capacity = job_capacity
	neighborhood.baseline_developable_area_ha = neighborhood.developable_area_ha
	neighborhood.households = roundi(housing_capacity * rng.randf_range(0.68, 0.88))
	neighborhood.population = roundi(neighborhood.households * rng.randf_range(2.0, 2.5))
	var job_occupancy := rng.randf_range(0.64, 0.86)
	for zone in zone_job_capacity.keys():
		var filled_jobs := roundi(int(zone_job_capacity[zone]) * job_occupancy)
		neighborhood.jobs += filled_jobs
		if zone == "Commercial":
			neighborhood.shopping_attraction += filled_jobs
		elif zone == "Mixed":
			neighborhood.shopping_attraction += filled_jobs * 0.5
		var mix: Array = JOB_SKILL_MIX[zone]
		var entry_jobs := roundi(filled_jobs * float(mix[0]))
		var professional_jobs := roundi(filled_jobs * float(mix[2]))
		neighborhood.jobs_by_skill["Entry"] += entry_jobs
		neighborhood.jobs_by_skill["Skilled"] += filled_jobs - entry_jobs - professional_jobs
		neighborhood.jobs_by_skill["Professional"] += professional_jobs
	var occupancy_ratio: float = float(neighborhood.households) / maxf(1.0, float(housing_capacity))
	neighborhood.monthly_rent = roundi(850.0 + city_density * 130.0 + occupancy_ratio * 400.0 + rng.randf_range(-80.0, 80.0))
