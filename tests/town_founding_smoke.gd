extends SceneTree
## Towns are founded like the player grows them: a frame of arterials, then
## infill. Over several seeds every generated town gets districts with valid,
## non-overlapping street layouts reachable from the start town, and the start
## town gets all its founding districts.

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const RoadNetworkGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const TownFounding = preload("res://scripts/world/town_founding.gd")
const ProvinceWorld = preload("res://scripts/world/province_world.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	for seed_value in [1729, 42, 8752568]:
		_run(seed_value)
	if errors.is_empty():
		print("Town founding passed.")
	else:
		push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)


func _run(seed_value: int) -> void:
	var region = RegionGenerator.generate_region(seed_value)
	var started := Time.get_ticks_msec()
	RoadNetworkGenerator.generate(region)
	var ms: int = Time.get_ticks_msec() - started
	if not region.generation_errors.is_empty():
		errors.append("seed %d: %s" % [seed_value, region.generation_errors])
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
			if neighborhood.population <= 0:
				errors.append("seed %d: founding district %d has no residents" % [seed_value, neighborhood_id])
			for other in polygons:
				for part in Geometry2D.intersect_polygons(layout.polygon, other):
					if absf(_area(part)) > 0.01:
						errors.append("seed %d: districts of %s overlap by %.3f km²" % [seed_value, region.cities[city_id].name, absf(_area(part))])
			polygons.append(layout.polygon)
		counts.append(polygons.size())
	print("seed %d: towns founded with %s districts; streets and country roads in %d ms" % [seed_value, counts, ms])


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
