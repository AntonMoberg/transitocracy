extends SceneTree
## Draw an arterial loop beside a town and place a district inside it
## (DistrictTemplates): it grows step by step by itself, and the town starts
## no district on its own.

const TestWorld = preload("res://tests/test_world.gd")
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
	var built: Dictionary = TestWorld.build(SEED)
	var region = built["region"]
	if not built["errors"].is_empty():
		return _fail("Starting region is invalid: %s" % built["errors"])
	var city: int = region.start_city_id
	var town: Rect2 = _built_bounds(region, city)
	var frame := Rect2()
	for side in range(4):
		frame = _side_frame(town, side, 1.4)
		if _dry(region, frame):
			break
	_draw_loop(region, frame)
	Planner.refresh_candidates(region)
	_fill_city(region, city)
	region.dev_mode = true
	# Towns no longer start districts by themselves: the player places them.
	var before: int = region.neighborhoods.size()
	var changed: Array[int] = []
	if Growth.advance_day(region, region.current_day_key + 1, changed) or region.neighborhoods.size() != before:
		return _fail("A town started a district by itself")
	var district = place_district(region, city, frame)
	if district == null:
		return _fail("No district could be placed inside the frame")
	if district.development_plan == null or not district.development_plan.active:
		return _fail("The placed district is not growing")
	print("Placed %s: %d blocks, %d steps" % [district.name, district.street_layout.blocks.size(), district.street_layout.phase_count()])
	# The daily simulation step grows it; no other district appears.
	var count: int = region.neighborhoods.size()
	var rebuilt: Dictionary = rebuild(region, built["traffic_state"])
	var flow = rebuilt["flow"]
	var state = rebuilt["traffic_state"]
	for day in range(6):
		var day_result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = day_result.get("region", region)
		flow = day_result.get("flow", flow)
		state = day_result.get("traffic_state", state)
	if region.neighborhoods.size() != count:
		return _fail("The daily step started a district by itself")
	if not region.validation_errors().is_empty():
		return _fail("The region is invalid after simulated days: %s" % region.validation_errors())
	district = region.neighborhoods[district.id]
	if district.development_plan.completed_phase < 1:
		return _fail("The placed district did not open its first step in 6 days")
	print("After 6 days it has opened %d of %d steps" % [district.development_plan.completed_phase, district.street_layout.phase_count()])
	print("Placed districts grow; towns start none by themselves.")
	quit(0)


## Places a district snapped into the frame's first corner. Returns the new
## district, or null.
static func place_district(region, city_id: int, frame: Rect2, template_id: String = "rect:5x2:4x5"):
	var Templates = load("res://scripts/simulation/district_templates.gd")
	var size: Vector2 = Templates.size_km(Templates.by_id(template_id))
	var was_dev: bool = region.dev_mode
	region.dev_mode = true
	for quarter in range(4):
		var cursor: Vector2 = frame.position + Vector2(size.x, size.y) * 0.5 + Vector2(0.04, 0.04)
		var placement: Dictionary = Templates.snap(region, city_id, template_id, cursor, quarter)
		if not Templates.check(region, city_id, placement).is_empty():
			continue
		var outcome: Dictionary = Templates.apply(region, city_id, placement)
		if outcome.get("ok", false):
			region.dev_mode = was_dev
			return region.neighborhoods[-1]
	region.dev_mode = was_dev
	return null


## Access, trips and traffic for the region after a district was placed
## outside the game's edit path: {flow, traffic_state}.
static func rebuild(region, previous_state = null) -> Dictionary:
	var cities: Array[int] = []
	return load("res://scripts/simulation/road_rebuild.gd").build(region, previous_state, region.current_day_key * 86400, cities, null, false, true)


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
	# The start town is often on the coast: prefer a side on dry land that no
	# road crosses yet.
	# (slid along the side, between the roads running out of town).
	var found := false
	for open_only in [true, false]:
		for offset in range(4):
			for shift in ([0.0, 0.3, -0.3, 0.6, -0.6, 0.9, -0.9] if open_only else [0.0]):
				var candidate: Rect2 = _side_frame(town, (side + offset) % 4, size_km, shift)
				if _dry(region, candidate) and (not open_only or _roadless(region, candidate)):
					frame = candidate
					found = true
					break
			if found:
				break
		if found:
			break
	_draw_loop(region, frame)
	load("res://scripts/simulation/development_planner.gd").refresh_candidates(region)
	return frame


static func _side_frame(town: Rect2, side: int, size_km: float, shift: float = 0.0) -> Rect2:
	var along: Vector2 = Vector2(0, shift) if side < 2 else Vector2(shift, 0)
	var corner: Vector2 = along + [
		Vector2(town.end.x + 0.15, town.get_center().y - size_km * 0.5),
		Vector2(town.position.x - 0.15 - size_km, town.get_center().y - size_km * 0.5),
		Vector2(town.get_center().x - size_km * 0.5, town.end.y + 0.15),
		Vector2(town.get_center().x - size_km * 0.5, town.position.y - 0.15 - size_km),
	][side]
	return Rect2(corner, Vector2(size_km, size_km))


static func _roadless(region, frame: Rect2) -> bool:
	var inside: Rect2 = frame.grow(-0.02)
	for link in region.road_links:
		for index in range(1, link.points.size()):
			var a: Vector2 = link.points[index - 1]
			var b: Vector2 = link.points[index]
			var steps: int = maxi(1, ceili(a.distance_to(b) / 0.02))
			for step in range(steps + 1):
				if inside.has_point(a.lerp(b, float(step) / float(steps))):
					return false
	return true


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
