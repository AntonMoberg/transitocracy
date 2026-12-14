extends SceneTree
## The map keeps publishing its features while days pass faster than it can
## capture them (very fast play): a road added while the day changes every
## frame must reach the published source, which the City view builds its
## streets from. Each new day used to restart the capture, so nothing was
## published until the clock stopped.
const Fixture = preload("res://tests/ui_fixture.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var main = await Fixture.attach(self, 1729)
	main.playing = false
	var map = main.map_view
	await Fixture.settle_map(self, map)
	var region = map.region
	var renderer = map.chunk_renderer
	var before: int = int(renderer.source.get("epoch", -1))
	# A new street between two existing junctions near the start town.
	var city: int = region.start_city_id
	var center: Vector2 = region.cities[city].center_km
	var nodes: Array = []
	for node in region.road_nodes:
		if node.city_id == city and node.position_km.distance_to(center) < 1.5:
			nodes.append(node)
	var a = nodes[0]
	var b = nodes[nodes.size() - 1]
	var points := PackedVector2Array([a.position_km, b.position_km])
	RoadPlanner._append_link(region, a.id, b.id, "Local", 1, points, region.road_owner_for_points(points, "Local"))
	var added: String = "road:%d" % region.road_links[-1].id
	region.road_geometry_revision += 1
	var published := false
	var frames := 0
	var deadline: int = Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		region.current_day_key += 1
		await process_frame
		frames += 1
		if int(renderer.source.get("epoch", -1)) != before and renderer.source.get("features", []).any(func(feature) -> bool: return feature.identity == added):
			published = true
			break
	if published:
		print("Map features published after %d frames of new days: PASS" % frames)
		quit(0)
	else:
		push_error("The map published no features with the new road while the day changed every frame")
		quit(1)
