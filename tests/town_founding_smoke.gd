extends SceneTree
## Towns are founded like the player grows them: a frame of arterials, then
## infill. Over two seeds every generated town gets districts with valid,
## non-overlapping street layouts reachable from the start town, and the start
## town gets all its founding districts.

const TestWorld = preload("res://tests/test_world.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const TownFounding = preload("res://scripts/world/town_founding.gd")
const ProvinceWorld = preload("res://scripts/world/province_world.gd")
const Fabric = preload("res://scripts/simulation/urban_fabric.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	for seed_value in [1729, 8752568]:
		_run(seed_value)
	_older_blocks()
	if errors.is_empty():
		print("Town founding passed.")
	else:
		push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)


func _run(seed_value: int) -> void:
	var built: Dictionary = TestWorld.build(seed_value)
	var region = built.region
	if not built.errors.is_empty():
		errors.append("seed %d: %s" % [seed_value, built.errors])
		return
	var start: Dictionary = region.cities[region.start_city_id]
	if start.neighborhood_ids.size() < ProvinceWorld.START_DISTRICTS:
		errors.append("seed %d: the start town has %d founding districts" % [seed_value, start.neighborhood_ids.size()])
	var rooted: PackedByteArray = RoadGraph.neighborhoods_connected_to_start(region)
	var counts: Array = []
	for city_id in region.starting_city_ids:
		var polygons: Array[PackedVector2Array] = []
		for neighborhood_id in region.cities[city_id].neighborhood_ids:
			var neighborhood = region.neighborhoods[neighborhood_id]
			if not neighborhood.initially_developed:
				continue
			var layout = neighborhood.street_layout
			if layout == null or layout.blocks.is_empty() or Geometry2D.triangulate_polygon(_local(layout.polygon)).is_empty():
				errors.append("seed %d: district %d of %s has no valid street layout" % [seed_value, neighborhood_id, region.cities[city_id].name])
				continue
			if rooted[neighborhood_id] == 0:
				errors.append("seed %d: district %d of %s is not reachable from the start town" % [seed_value, neighborhood_id, region.cities[city_id].name])
			# An industrial district or an office park at the town's edge
			# has jobs, not homes.
			var industrial: bool = layout.blocks.all(func(block: Dictionary) -> bool: return block.park or block.get("fabric", "") in ["Industry", "Office park", "Big box"])
			if neighborhood.population <= 0 and not industrial:
				errors.append("seed %d: founding district %d has no residents" % [seed_value, neighborhood_id])
			for other in polygons:
				for part in Geometry2D.intersect_polygons(layout.polygon, other):
					if absf(_area(part)) > 0.01:
						errors.append("seed %d: districts of %s overlap by %.3f km²" % [seed_value, region.cities[city_id].name, absf(_area(part))])
			polygons.append(layout.polygon)
		counts.append(polygons.size())
	# Downtown (the four districts at the cross) is where people work.
	var people := 0
	var jobs := 0
	for neighborhood_id in start.neighborhood_ids.slice(0, 4):
		people += region.neighborhoods[neighborhood_id].population
		jobs += region.neighborhoods[neighborhood_id].jobs
	print("seed %d: downtown has %d residents and %d jobs" % [seed_value, people, jobs])
	if jobs < people * 1.4:
		errors.append("seed %d: downtown has only %d jobs for %d residents" % [seed_value, jobs, people])
	print("seed %d: towns founded with %s districts" % [seed_value, counts])


## Blocks of saves from before downtowns had shops keep their use, and a block
## laid out for a use keeps it as it grows.
func _older_blocks() -> void:
	for value in range(100):
		var core: String = Fabric.block_plan({"fabric": "Core", "lots_fabric": "Core", "seed": value}).zone
		var downtown: String = Fabric.block_plan({"fabric": "Downtown", "lots_fabric": "Downtown", "seed": value}).zone
		if core != ("Mixed" if value < 80 else "Office") or downtown != ("Office" if value < 45 else "Mixed"):
			errors.append("a block of an older save changed use (seed %d: %s, %s)" % [value, core, downtown])
			return
		if Fabric.zone({"lots_fabric": "Core", "lots_zone": "Commercial", "seed": value}, "Downtown") != "Commercial":
			errors.append("shops changed use when their block grew into downtown")
			return


## Origin-shifted, so float32 coordinates near 1,200 km keep their precision.
func _area(polygon: PackedVector2Array) -> float:
	return preload("res://scripts/simulation/state_geography.gd").polygon_area(polygon)


## Relative to the first point: float32 world coordinates (around 1,200 km)
## are too coarse to triangulate metre-scale detail.
func _local(polygon: PackedVector2Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in polygon:
		result.append(point - polygon[0])
	return result
