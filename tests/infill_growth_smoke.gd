extends SceneTree
## Draw an arterial loop beside a town: the enclosed land becomes a
## development area split into growth sites, and the town starts growing on
## one by itself the next day it has demand (GrowthDirector, G4).

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Planner = preload("res://scripts/simulation/development_planner.gd")
const Growth = preload("res://scripts/simulation/growth_director.gd")
const Areas = preload("res://scripts/simulation/development_areas.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RoadNode = preload("res://scripts/simulation/road_node_data.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const Snapshot = preload("res://scripts/simulation/region_snapshot.gd")

const SEED = 8752568


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(SEED, 0.1)
	var region = built["region"]
	if not built["errors"].is_empty():
		return _fail("Starting region is invalid: %s" % built["errors"])
	for candidate in region.development_candidates:
		if candidate.has("urban_sector"):
			return _fail("Old sector proposals are still generated")
	var city: int = region.start_city_id
	var town: Rect2 = _built_bounds(region, city)
	var frame := Rect2()
	for side in range(4):
		frame = _side_frame(town, side, 1.4)
		if _dry(region, frame):
			break
	_draw_loop(region, frame)
	var started_ms: int = Time.get_ticks_msec()
	Planner.refresh_candidates(region)
	print("Refreshing suggestions for every city took %d ms" % (Time.get_ticks_msec() - started_ms))
	var area_found := false
	for area in Areas.compute(region, city):
		if area["qualifies"] and frame.grow(0.1).encloses(Rect2(area["polygon"][0], Vector2.ZERO)):
			area_found = true
			print("Enclosed area: %.2f km², %.0f%% enclosed" % [area["area_km2"], area["enclosure"] * 100.0])
	if not area_found:
		return _fail("The arterial loop did not create a development area")
	var inside: Array[Dictionary] = []
	for candidate in region.development_candidates:
		if candidate.has("area_piece") and frame.grow(0.1).has_point(candidate["center_km"]):
			inside.append(candidate)
	if inside.is_empty():
		return _fail("No district was suggested inside the new frame")
	print("Growth sites inside the frame: %d; first: %s" % [inside.size(), Growth.describe(region, inside[0])])
	# Make room for demand and money.
	_fill_city(region, city)
	var world = region
	region = Snapshot.copy_region(world)
	region.dev_mode = true
	var today: int = region.current_day_key
	var before: int = region.neighborhoods.size()
	var changed: Array[int] = []
	if not Growth.advance_day(region, today + 1, changed) or region.neighborhoods.size() <= before:
		return _fail("No district started the next day with demand")
	Planner.refresh_candidates(region, changed)
	for day in range(2, 8):
		changed.clear()
		if Growth.advance_day(region, today + day, changed):
			Planner.refresh_candidates(region, changed)
	# Other suggestions in town may start too; one must be the framed land.
	var district = null
	for candidate in region.neighborhoods.slice(before):
		if frame.grow(0.1).has_point(candidate.position_km):
			district = candidate
	if district == null or district.development_plan == null:
		return _fail("The started district is not a growing district inside the frame")
	if Growth._active_projects(region, city) > Growth.MAX_ACTIVE_PER_CITY:
		return _fail("More districts under construction than allowed")
	print("Started %d district(s) inside the frame" % (region.neighborhoods.size() - before))
	# The daily simulation step starts growth by itself.
	world.dev_mode = true
	var count: int = world.neighborhoods.size()
	var day_result: Dictionary = DayCalculator.advance_day(world, world.current_day_key + 1, built["flow"], built["traffic_state"])
	world = day_result.get("region", world)
	if world.neighborhoods.size() <= count:
		return _fail("The daily step did not start growing")
	if not world.validation_errors().is_empty():
		return _fail("The region is invalid after a simulated day: %s" % world.validation_errors())
	print("The daily step started %d district(s)" % (world.neighborhoods.size() - count))
	print("Enclosed land becomes growth sites, and the town grows into them by itself.")
	quit(0)


static func _built_bounds(region, city_id: int) -> Rect2:
	var bounds := Rect2()
	var found := false
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.street_layout == null:
			continue
		var box: Rect2 = region.jurisdictions[neighborhood.jurisdiction_id].bounds_km
		bounds = box if not found else bounds.merge(box)
		found = true
	return bounds


## Tests that approve districts need free land: new districts only appear on
## land the roads enclose. Frames a square of open land beside the town (side
## 0..3: east, west, south, north) with arterials and refreshes suggestions.
static func frame_open_land(region, city_id: int, side: int = 0, size_km: float = 2.2) -> Rect2:
	var town: Rect2 = _built_bounds(region, city_id)
	var frame: Rect2 = _side_frame(town, side, size_km)
	# The start town is often on the coast: prefer a side on dry land.
	for offset in range(4):
		var candidate: Rect2 = _side_frame(town, (side + offset) % 4, size_km)
		if _dry(region, candidate):
			frame = candidate
			break
	_draw_loop(region, frame)
	load("res://scripts/simulation/development_planner.gd").refresh_candidates(region)
	return frame


static func _side_frame(town: Rect2, side: int, size_km: float) -> Rect2:
	var corner: Vector2 = [
		Vector2(town.end.x + 0.15, town.get_center().y - size_km * 0.5),
		Vector2(town.position.x - 0.15 - size_km, town.get_center().y - size_km * 0.5),
		Vector2(town.get_center().x - size_km * 0.5, town.end.y + 0.15),
		Vector2(town.get_center().x - size_km * 0.5, town.position.y - 0.15 - size_km),
	][side]
	return Rect2(corner, Vector2(size_km, size_km))


static func _dry(region, frame: Rect2) -> bool:
	for y in range(5):
		for x in range(5):
			var point: Vector2 = frame.position + frame.size * Vector2(x, y) / 4.0
			if region.terrain.water_at(point) or not region.jurisdictions[0].contains_point(point):
				return false
	return true


## Four arterials around the frame, joined to the town's nearest junction.
static func _draw_loop(region, frame: Rect2) -> void:
	var corners := [frame.position, Vector2(frame.end.x, frame.position.y), frame.end, Vector2(frame.position.x, frame.end.y)]
	var ids: Array[int] = []
	for corner in corners:
		var node = RoadNode.new()
		node.id = region.road_nodes.size()
		node.position_km = corner
		node.city_id = region.city_id_at_point(corner)
		region.road_nodes.append(node)
		ids.append(node.id)
	for index in range(4):
		var a: Vector2 = corners[index]
		var b: Vector2 = corners[(index + 1) % 4]
		var points := PackedVector2Array([a, b])
		RoadPlanner._append_link(region, ids[index], ids[(index + 1) % 4], "Arterial", 1, points, region.road_owner_for_points(points, "Arterial"))
	var best := -1
	var best_distance := INF
	for link in region.road_links:
		if link.road_class != "Arterial" or link.from_node_id in ids:
			continue
		for node_id in [link.from_node_id, link.to_node_id]:
			var distance: float = region.road_nodes[node_id].position_km.distance_to(corners[3])
			if distance < best_distance:
				best_distance = distance
				best = node_id
	var spur := PackedVector2Array([region.road_nodes[best].position_km, corners[3]])
	RoadPlanner._append_link(region, best, ids[3], "Arterial", 1, spur, region.road_owner_for_points(spur, "Arterial"))
	region.road_geometry_revision += 1


static func _fill_city(region, city_id: int) -> void:
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city_id:
			neighborhood.households = neighborhood.housing_capacity
			neighborhood.jobs = neighborhood.job_capacity


func _fail(message: String) -> void:
	push_error(message)
	quit(1)
