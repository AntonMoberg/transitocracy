extends SceneTree
## Screenshots of land enclosed by a new arterial loop filling in over game
## days (needs a graphical renderer): user://growth_day_N.png.
## Arguments: -- seed=N days=10,20,35,60 strip=KM (instead of a square
## loop, a road around a strip KM deep along the town's north edge)

const Fixture = preload("res://tests/ui_fixture.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var seed_value := 8752568
	var days: Array[int] = [0, 10, 20, 35, 60]
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
		elif argument.begins_with("days="):
			days.assign(Array(argument.substr(5).split(",")).map(func(v): return int(v)))
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self, seed_value)
	main.playing = false
	main._on_map_mode_selected(0)
	var region = main.region
	region.dev_mode = true
	var town: Rect2 = InfillSmoke._built_bounds(region, region.start_city_id)
	# A side of the town whose frame lies on dry land inside the town's area.
	var area = region.jurisdictions[region.city_jurisdiction_ids[region.start_city_id]]
	var side := 0
	for size in [1.6, 1.2, 0.9]:
		for trial in range(4):
			var box: Rect2 = InfillSmoke._side_frame(town, trial, size)
			var inside := true
			for corner in [box.position, box.end, Vector2(box.end.x, box.position.y), Vector2(box.position.x, box.end.y)]:
				inside = inside and area.contains_point(corner)
			if inside and InfillSmoke._dry(region, box):
				side = trial + 10 * int(size * 10.0)
				break
		if side != 0:
			break
	var frame_size: float = float(side / 10) / 10.0 if side >= 10 else 1.6
	var frame: Rect2
	var strip := 0.0
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("strip="):
			strip = float(argument.substr(6))
	if strip > 0.0:
		frame = _strip(region, town, strip)
	else:
		frame = InfillSmoke.frame_open_land(region, region.start_city_id, side % 10, frame_size)
	print("Frame %s (side %d)" % [frame, side % 10])
	var flow = main.flow_profile
	var state = main.traffic_state
	var day := 0
	for target in days:
		while day < target:
			var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
			flow = result.flow
			state = result.traffic_state
			day += 1
		main.map_view.region = region
		if OS.get_cmdline_user_args().has("growth"):
			main.set_info_view("Growth")
			main.refresh_info_view()
		main.map_view.refresh_static()
		main.map_view.refresh_dynamic()
		var focus: Rect2 = frame.grow(0.25)
		if OS.get_cmdline_user_args().has("close"):
			focus = Rect2(frame.get_center() - Vector2(0.45, 0.3), Vector2(0.9, 0.6))
		main.map_view.focus_bounds(focus, false)
		main.map_view.chunk_renderer.invalidate()
		for i in range(3):
			await process_frame
		# At the City level settle_map waits for the 3D view; the map's own
		# road features are captured over many frames.
		var deadline: int = Time.get_ticks_msec() + 60000
		while not main.map_view.chunk_renderer.is_settled() and Time.get_ticks_msec() < deadline:
			await process_frame
		for i in range(10):
			await process_frame
		await RenderingServer.frame_post_draw
		if OS.get_cmdline_user_args().has("nomask"):
			main.focus_mask.visible = false
			for i in range(5):
				await process_frame
			await RenderingServer.frame_post_draw
		var path := "user://growth_%sday_%d.png" % ["view_" if OS.get_cmdline_user_args().has("growth") else "", target]
		root.get_texture().get_image().save_png(path)
		print("SHOT %s" % ProjectSettings.globalize_path(path))
	quit(0)


## A road from the town's north-west corner up, along, and back down to its
## north-east corner: the land between it and the town is a strip.
func _strip(region, town: Rect2, depth: float) -> Rect2:
	var RoadPlanner = load("res://scripts/simulation/road_planner.gd")
	var RoadNode = load("res://scripts/simulation/road_node_data.gd")
	var ends: Array[int] = []
	for corner in [town.position, Vector2(town.end.x, town.position.y)]:
		var best := -1
		for node in region.road_nodes:
			if node.is_urban_street or node.kind != "Junction":
				continue
			if best < 0 or node.position_km.distance_to(corner) < region.road_nodes[best].position_km.distance_to(corner):
				best = node.id
		ends.append(best)
	var a: Vector2 = region.road_nodes[ends[0]].position_km
	var b: Vector2 = region.road_nodes[ends[1]].position_km
	var points: Array = [a, a + Vector2(0, -depth), b + Vector2(0, -depth), b]
	var ids: Array[int] = [ends[0]]
	for point in [points[1], points[2]]:
		var node = RoadNode.new()
		node.id = region.road_nodes.size()
		node.position_km = point
		node.city_id = region.city_id_at_point(point)
		region.road_nodes.append(node)
		ids.append(node.id)
	ids.append(ends[1])
	for index in range(3):
		var line := PackedVector2Array([points[index], points[index + 1]])
		RoadPlanner._append_link(region, ids[index], ids[index + 1], "Collector", 1, line, region.road_owner_for_points(line, "Collector"))
	region.road_geometry_revision += 1
	load("res://scripts/simulation/development_planner.gd").refresh_candidates(region)
	print("Strip from %s to %s" % [a, b])
	return Rect2(points[1], Vector2.ZERO).expand(b)
