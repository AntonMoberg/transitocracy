extends RefCounted
## Which towns belong to the player. A new game joins one town; the inhabited
## towns nearest to it are discovered: generated in full and simulated (they
## grow on their own and trade commuters), but locked. Every other town site is
## hidden: no people, streets or roads until it is discovered. Joining a
## discovered town reveals the towns around it in turn.

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")
const RoadGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
const BuildingInventory = preload("res://scripts/simulation/building_inventory.gd")
const StreetNames = preload("res://scripts/simulation/street_names.gd")
const StreetIndex = preload("res://scripts/simulation/street_spatial_index.gd")
const NeighborhoodDynamics = preload("res://scripts/simulation/neighborhood_dynamics.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const FiscalCalculator = preload("res://scripts/simulation/fiscal_calculator.gd")

const JOINED := "Joined"
const DISCOVERED := "Discovered"
const HIDDEN := "Hidden"
## Towns revealed around the start, and around each town the player joins.
const NEIGHBOURS_REVEALED := 3
## The generated part of the world reaches this far past revealed towns.
const REVEAL_MARGIN_KM := 25.0
## Placeholder milestone until Phase 8: joined residents per joined town
## before another town can join.
const RESIDENTS_PER_JOINED_TOWN := 20000


static func status(region, city_id: int) -> String:
	# Worlds made before city status existed treat every town as joined.
	if city_id < 0 or city_id >= region.city_status.size():
		return JOINED
	return String(region.city_status[city_id])


static func is_joined(region, city_id: int) -> bool:
	return status(region, city_id) == JOINED


static func joined_ids(region) -> Array[int]:
	var result: Array[int] = []
	for city in region.cities:
		if is_joined(region, int(city["id"])):
			result.append(int(city["id"]))
	return result


## Run by world generation once settlement sites exist and before districts
## are seeded: choose the start town, reveal its neighbours, hide the rest.
static func assign_start(region) -> void:
	region.inhabited_city_ids.assign(region.starting_city_ids)
	region.city_status.clear()
	region.city_status.resize(region.cities.size())
	region.city_status.fill(HIDDEN)
	if region.inhabited_city_ids.is_empty():
		return
	var start: int = region.start_city_id if region.inhabited_city_ids.has(region.start_city_id) else choose_start(region)
	region.start_city_id = start
	region.city_status[start] = JOINED
	var revealed: Array[int] = [start]
	for city_id in nearest_hidden(region, start, NEIGHBOURS_REVEALED):
		region.city_status[city_id] = DISCOVERED
		revealed.append(city_id)
	# Generation treats revealed towns as the inhabited ones; the start comes
	# first (it is the network's reference town).
	region.starting_city_ids.assign(revealed)
	var centers: Array[int] = []
	for city_id in region.regional_center_ids:
		if revealed.has(city_id):
			centers.append(city_id)
	region.regional_center_ids.assign(centers)
	region.revealed_bounds = Rect2()
	for city_id in revealed:
		_reveal_around(region, city_id)


## A market town or town in a forgiving setting (harbour or river crossing),
## with inhabited neighbours close by.
static func choose_start(region) -> int:
	var best := -1
	var best_score := -INF
	for city_id in region.inhabited_city_ids:
		var city: Dictionary = region.cities[city_id]
		var score := 0.0
		match String(city.get("settlement_role", "")):
			"Market town":
				score += 2.0
			"Town":
				score += 1.0
			"Regional center":
				score += 0.5
		if String(city.get("founding_reason", "")) in ["Natural harbor", "River crossing"]:
			score += 1.5
		var near: Array[int] = nearest_hidden(region, city_id, NEIGHBOURS_REVEALED, true)
		var spread := 0.0
		for other in near:
			spread += region.cities[other]["center_km"].distance_to(city["center_km"])
		score -= spread / maxf(1.0, float(near.size())) / 40.0
		if score > best_score:
			best_score = score
			best = city_id
	return best if best >= 0 else region.inhabited_city_ids[0]


## The inhabited towns nearest to `city_id` that are still hidden.
static func nearest_hidden(region, city_id: int, count: int, ignore_status: bool = false) -> Array[int]:
	var center: Vector2 = region.cities[city_id]["center_km"]
	var others: Array[int] = []
	for other in region.inhabited_city_ids:
		if other != city_id and (ignore_status or status(region, other) == HIDDEN):
			others.append(other)
	others.sort_custom(func(a, b): return region.cities[a]["center_km"].distance_to(center) < region.cities[b]["center_km"].distance_to(center))
	return others.slice(0, count)


## Whether a discovered town may join now, and why not.
static func join_requirement(region, city_id: int) -> Dictionary:
	if status(region, city_id) != DISCOVERED:
		return {"ok": false, "reason": "Only a discovered town can join."}
	var joined: Array[int] = joined_ids(region)
	var residents := 0
	for joined_id in joined:
		for neighborhood_id in region.cities[joined_id]["neighborhood_ids"]:
			residents += int(region.neighborhoods[neighborhood_id].population)
	var needed: int = RESIDENTS_PER_JOINED_TOWN * joined.size()
	if residents < needed and not region.dev_mode:
		return {"ok": false, "reason": "Grow to %d residents first (now %d)." % [needed, residents], "residents": residents, "needed": needed}
	return {"ok": true, "reason": "", "residents": residents, "needed": needed}


## Make a discovered town the player's. It is generated already, so it can
## be used at once; exploring around it (founding the towns beyond and
## growing the world) follows as its own background step (`explore`).
static func join(region, city_id: int) -> Dictionary:
	var requirement: Dictionary = join_requirement(region, city_id)
	if not requirement.ok:
		return requirement
	region.city_status[city_id] = JOINED
	region.cities[city_id]["explored"] = false
	return {"ok": true, "reason": "", "joined": city_id}


## A joined town whose surroundings are not explored yet (-1 when none): the
## game explores around it next, also after loading a save made in between.
static func awaiting_exploration(region) -> int:
	for city_id in joined_ids(region):
		if not bool(region.cities[city_id].get("explored", true)):
			return city_id
	return -1


## Discover the towns around a joined town and grow the world past them.
## Runs on a worker against a detached world (RoadRebuild "explore").
static func explore(region, city_id: int) -> Dictionary:
	if not is_joined(region, city_id) or bool(region.cities[city_id].get("explored", true)):
		return {"ok": false, "reason": "Nothing left to explore around this town."}
	region.cities[city_id]["explored"] = true
	var stages: Dictionary = {}
	var clock: Array = [Time.get_ticks_usec()]
	var lap := func(name: String) -> void:
		var now: int = Time.get_ticks_usec()
		stages[name] = int(stages.get(name, 0)) + now - clock[0]
		clock[0] = now
	var found: Array[int] = []
	var districts: Array = []
	var targets: Array[int] = nearest_hidden(region, city_id, NEIGHBOURS_REVEALED)
	# The world grows on a copy of the terrain: the live one stays with the
	# renderers (and the undo entry) until this world is published.
	var province_world = load("res://scripts/world/province_world.gd")
	var world_terrain = load("res://scripts/world/world_terrain.gd")
	var newly_revealed: Array[Vector2i] = []
	if region.terrain != null and region.terrain.world.has("generated"):
		region.terrain = world_terrain.copy(region.terrain)
		lap.call("terrain copy")
		var revealed: Array[Vector2i] = province_world.revealed_provinces(region)
		for other in targets:
			var grid: Vector2i = region.cities[other].province
			if not revealed.has(grid) and not newly_revealed.has(grid):
				newly_revealed.append(grid)
		# River widths in the new towns' provinces freeze before their streets
		# and bridges are laid out.
		if not newly_revealed.is_empty():
			world_terrain.reveal(region.terrain, newly_revealed)
		lap.call("reveal rivers")
	for other in targets:
		var created: Array = discover(region, other, stages)
		clock[0] = Time.get_ticks_usec()
		if created.is_empty():
			continue
		found.append(other)
		districts.append_array(created)
	var grown: Array[Vector2i] = []
	if region.terrain != null and region.terrain.world.has("generated"):
		grown = province_world.grow_ring(region, stages)
		clock[0] = Time.get_ticks_usec()
	AccessibilityCalculator.recalculate(region)
	lap.call("accessibility")
	var max_access := 1.0
	for value in region.accessibility:
		max_access = maxf(max_access, value)
	for neighborhood in districts:
		NeighborhoodDynamics.initialize_neighborhood(region, neighborhood, max_access)
	FiscalCalculator.assess_homes(region)
	NeighborhoodDynamics.refresh_desirability(region)
	lap.call("residents and homes")
	return {"ok": true, "reason": "", "explored": city_id, "discovered": found, "provinces_added": grown.size(), "stages_us": stages}


## Generate a hidden town in full: founding districts, residents and jobs,
## streets, country roads to its neighbours, land and buildings. Returns its
## districts (empty when it could not be placed).
static func discover(region, city_id: int, stages: Dictionary = {}) -> Array:
	var clock: Array = [Time.get_ticks_usec()]
	var lap := func(name: String) -> void:
		var now: int = Time.get_ticks_usec()
		stages[name] = int(stages.get(name, 0)) + now - clock[0]
		clock[0] = now
	var first_link: int = region.next_road_link_id
	var errors_before: int = region.generation_errors.size()
	if not region.starting_city_ids.has(city_id):
		region.starting_city_ids.append(city_id)
	region.city_status[city_id] = DISCOVERED
	var districts: Array = RoadGenerator.build_city(region, city_id)
	lap.call("town founding (streets)")
	if region.generation_errors.size() > errors_before:
		# A town without room for its founding districts keeps what fitted.
		region.generation_errors.resize(errors_before)
	# Laying out streets plans the buildings and empties the districts; keep the
	# generated residents and jobs to fill the founding buildings with.
	var founding: Dictionary = {}
	for neighborhood in districts:
		founding[neighborhood.id] = [neighborhood.households, neighborhood.population, neighborhood.jobs, neighborhood.housing_capacity, neighborhood.job_capacity]
	RoadGenerator.connect_city(region, city_id)
	lap.call("country roads")
	for link in region.road_links:
		if link.id >= first_link:
			RoadLand.reserve_link(region, link)
	lap.call("road land")
	var index: Dictionary = StreetIndex.cache(region)
	for neighborhood in districts:
		RoadLand.prepare_neighborhood(region, neighborhood)
		if neighborhood.street_layout != null:
			var values: Array = founding[neighborhood.id]
			neighborhood.households = values[0]
			neighborhood.population = values[1]
			BuildingInventory.set_jobs(neighborhood, values[2])
			neighborhood.housing_capacity = values[3]
			neighborhood.job_capacity = values[4]
			# Founding buildings are complete, as in a newly generated world.
			neighborhood.buildings.clear()
			BuildingInventory._initialize_neighborhood(region, neighborhood, index)
	lap.call("land and buildings")
	StreetNames.assign(region)
	lap.call("street names")
	_reveal_around(region, city_id)
	return districts


static func _reveal_around(region, city_id: int) -> void:
	var area = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	var center: Vector2 = region.cities[city_id]["center_km"]
	var box := Rect2(center, Vector2.ZERO).grow(REVEAL_MARGIN_KM).intersection(area.bounds_km.grow(REVEAL_MARGIN_KM))
	if not box.has_area():
		box = Rect2(center, Vector2.ZERO).grow(REVEAL_MARGIN_KM)
	region.revealed_bounds = box if not region.revealed_bounds.has_area() else region.revealed_bounds.merge(box)
