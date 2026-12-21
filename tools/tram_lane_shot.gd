extends SceneTree
## Close-ups of a tram line on its own lane in the city view: the rails on
## the lane's red paint, and its stops, with a protected bike lane on the
## same roads (no parking left for the lanes beside an island to swing into).
## Run with a graphical renderer; saves user://tram_lane_*.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const TransitLineSmoke = preload("res://tests/transit_line_smoke.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1400, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	await _settle(40)
	var tool = main.transit_tool
	tool._choose_mode("Tram")
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 4, "Tram")
	tool.start_stops()
	for point in points:
		await _click(main.map_view, point)
	tool.start()
	for point in points:
		await _click(main.map_view, point)
	tool.build()
	await _settle(10)
	var line: Dictionary = region.transit_lines[-1]
	print("tram line %d: %d stops" % [int(line.id), line.get("stop_ids", []).size()])
	var with_bikes: bool = "--bikes" in OS.get_cmdline_user_args()
	if not "--no-tram" in OS.get_cmdline_user_args():
		main.enact_street_policy("tram_lane", {"line": int(line.id)})
	if with_bikes:
		main.enact_street_policy("bike_protected", {"line": int(line.id)})
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--treat="):
			main.enact_street_policy(arg.trim_prefix("--treat="), {"line": int(line.id)})
	var renderer = main.map_view.chunk_renderer
	for attempt in range(6000):
		if main.deferred_region_edits.is_empty() and not main._region_snapshot_busy() and renderer.requested_signature == renderer.signature() and not renderer._snapshot_running() and int(renderer.source.get("epoch", -1)) == renderer.epoch:
			break
		await process_frame
	for site in StopSites.for_city(region, city_id):
		print("site %d %s %s shift %.1f m, square end %d, section %s" % [int(site.stop_id), site.mode, site.kind, float(site.get("shift_m", 0.0)), int(site.get("square_end", 0)), site.section])
	print("island junctions: %s" % str(StopSites.island_junctions(region, city_id)))
	for jog in StopSites.lane_jogs(region, city_id):
		print("jog block %.1f m, opens %d" % [float(jog[8]), int(jog[9])])
	main.set_3d_view(true)
	await _settle(200)
	var view = main.city_view
	var stop: Dictionary = TransitNetwork.find_stop(region, int(line.stop_ids[1]))
	var at: Vector2 = stop.point
	for site in StopSites.for_city(region, city_id):
		if int(site.stop_id) == int(stop.id) and site.has("junction"):
			at = site.point
			break
	var lanes = view.cars_node.lanes if view.cars_node != null else null
	if lanes != null:
		for node in range(lanes.node_points.size()):
			if lanes._lit_here(lanes.node_points[node] * 0.001 + view.origin_km):
				print("lit junction %d: %s" % [node, lanes.node_control[node]])
	if lanes != null:
		# The car lanes of the ways round the stop, from where they start.
		for way in range(lanes.way_from.size()):
			var from: Vector2 = lanes.node_points[lanes.way_from[way]] * 0.001 + view.origin_km
			if from.distance_to(stop.point) < 0.12:
				if lanes.way_pocket[way] != 0:
					for out in lanes.node_out[lanes.way_to[way]]:
						print("   out %d bend %.2f lanes %d" % [out, lanes.way_tracks[way][0].heading_at_end().angle_to(lanes.way_tracks[out][0].heading_at_start()), lanes.way_tracks[out].size()])
				print("way %d from %s to %s: %d car lanes, %.0f m" % [way, str(lanes.node_points[lanes.way_from[way]].round()), str(lanes.node_points[lanes.way_to[way]].round()), lanes.way_tracks[way].size(), lanes.way_length[way]])
	main.playing = true
	view.show_city(city_id, stop.point, 0.07)
	await _settle(240)
	view.look_at_km(stop.point, 0.09)
	await _shot("stop")
	var count := 0
	for site in StopSites.for_city(region, city_id):
		if int(site.stop_id) == int(stop.id) and site.has("junction"):
			view.look_at_km(site.point, 0.04)
			view.distance = 45.0
			view._update_camera()
			await _settle(400)
			await _shot("island_%d" % count)
			count += 1
	# The way in to the west junction, an island just past it.
	view.look_at_km(Vector2(stop.point) + Vector2(-0.085, 0.0), 0.04)
	view.distance = 50.0
	view._update_camera()
	await _settle(300)
	await _shot("approach")
	lanes = view.cars_node.lanes if view.cars_node != null else null
	if lanes != null:
		for way in range(lanes.way_from.size()):
			var from: Vector2 = lanes.node_points[lanes.way_from[way]] * 0.001 + view.origin_km
			if from.distance_to(stop.point) < 0.12 and lanes.way_class[way] == "Arterial":
				if lanes.way_pocket[way] != 0:
					for out in lanes.node_out[lanes.way_to[way]]:
						print("   out %d bend %.2f lanes %d" % [out, lanes.way_tracks[way][0].heading_at_end().angle_to(lanes.way_tracks[out][0].heading_at_start()), lanes.way_tracks[out].size()])
				print("way %d %s -> %s: %d car lanes, %.0f m, pocket %d" % [way, str(lanes.node_points[lanes.way_from[way]].round()), str(lanes.node_points[lanes.way_to[way]].round()), lanes.way_tracks[way].size(), lanes.way_length[way], lanes.way_pocket[way]])
		for way in range(lanes.way_from.size()):
			if lanes.way_pocket[way] != 0 and (lanes.node_points[lanes.way_to[way]] * 0.001 + view.origin_km).distance_to(stop.point) < 0.15:
				var end: Vector2 = lanes.node_points[lanes.way_to[way]] * 0.001 + view.origin_km
				view.look_at_km(end - lanes.way_tracks[way][0].heading_at_end() * 0.02, 0.04)
				view.distance = 45.0
				view._update_camera()
				await _settle(400)
				await _shot("pocket_%d" % way)
	view.look_at_km(at, 0.03)
	view.distance = 30.0
	view._update_camera()
	await _shot("stop_close")
	# Along the line between its stops.
	var between: Vector2 = (Vector2(stop.point) + Vector2(TransitNetwork.find_stop(region, int(line.stop_ids[2])).point)) * 0.5
	view.look_at_km(between, 0.03)
	view.distance = 30.0
	view._update_camera()
	await _shot("rails")
	quit(0)


func _click(map_view, point: Vector2) -> void:
	var screen: Vector2 = map_view._world_to_screen(point)
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		event.position = screen
		map_view._gui_input(event)
	await _settle(2)


func _settle(frames: int) -> void:
	for frame in range(frames):
		await process_frame


func _shot(name: String) -> void:
	await _settle(150)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://tram_lane_%s.png" % name)
	print("saved tram_lane_%s" % name)
