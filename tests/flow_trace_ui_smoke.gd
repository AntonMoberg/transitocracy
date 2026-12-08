extends SceneTree
## "Who uses this": selecting a busy road shows where its rush-hour cars travel
## between (map, inspector and 3D); a line's Riders button shows where its riders
## travel between; Escape clears; removing the line clears its trace.
## Run with a graphical renderer to save screenshots.

const UiFixture = preload("res://tests/ui_fixture.gd")
const TransitLineSmoke = preload("res://tests/transit_line_smoke.gd")
const FlowTrace = preload("res://scripts/game/flow_trace.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	var main = await UiFixture.attach_small(self)
	var levels = main.levels
	var region = main.region
	var city_id: int = TransitLineSmoke.busiest_city(region)
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(levels.ancestor_of_kind(city_area, "Region"))
	await _settle()
	main._navigate_to(city_area)
	await _settle()
	# Let the simulation route the morning so roads carry traffic.
	main.playing = true
	var deadline: int = Time.get_ticks_msec() + 120000
	while (main.traffic_state.paths_by_mode.get(0, []).is_empty() or main.traffic_state.cached_links.is_empty()) and Time.get_ticks_msec() < deadline:
		await process_frame
	main.playing = false
	await _settle()
	var volumes: PackedVector2Array = main.traffic_state.cached_links
	var busiest := -1
	for index in range(volumes.size()):
		var link = region.road_links[index]
		if region.road_nodes[link.from_node_id].city_id != city_id:
			continue
		if busiest < 0 or volumes[index].length() > volumes[busiest].length():
			busiest = index
	_check(busiest >= 0, "the city has a road with traffic")
	if busiest >= 0:
		var link = region.road_links[busiest]
		var started: int = Time.get_ticks_msec()
		main._on_road_link_clicked(link.id, link.points[link.points.size() / 2])
		print("Who drives here took %d ms" % (Time.get_ticks_msec() - started))
		await _settle()
		var trace: Dictionary = main.map_view.flow_trace
		_check(String(trace.get("kind", "")) == "road" and not trace.pairs.is_empty(), "selecting a busy road shows where its cars travel between (%d pairs)" % trace.get("pairs", []).size())
		_check(main.inspector.text.contains("Who drives here"), "the inspector lists the biggest pairs")
		if not trace.is_empty():
			print(FlowTrace.summary_text(trace))
		await _capture(main, "flows_road")
		main.set_3d_view(true)
		for frame in range(90):
			await process_frame
		_check(main.city_view.flow_node != null and main.city_view.flow_node.get_child_count() > 0, "the 3D view shows the desire lines as arcs")
		await _capture(main, "flows_road_3d")
		main.set_3d_view(false)
		await _settle()
		_press_key(KEY_ESCAPE)
		await _settle()
		_check(main.map_view.flow_trace.is_empty(), "Escape clears the trace")

	# A bus line, then who rides it.
	main.hud.select_section("Transit")
	await _settle()
	var tool = main.transit_tool
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 6)
	tool.start_stops()
	for point in points:
		main.map_view.transit_point_added.emit(point)
	tool.start()
	for point in points:
		main.map_view.transit_point_added.emit(point)
	tool.build()
	tool.cancel()
	await _settle()
	_check(region.transit_lines.size() == 1, "a bus line is built")
	var line_id: int = int(region.transit_lines[0].id)
	main.toggle_line_riders(line_id)
	await _settle()
	var riders: Dictionary = main.map_view.flow_trace
	_check(String(riders.get("kind", "")) == "line" and not riders.pairs.is_empty(), "the Riders button shows where riders travel between (%d pairs)" % riders.get("pairs", []).size())
	var line_trips: float = float(FlowTrace.line_riders(region, main.flow_profile, line_id).total)
	var counted: float = float(TripChoices.daily(region, main.flow_profile, null, [city_id]).line_riders.get(line_id, 0.0))
	_check(absf(line_trips - counted) < 0.5, "traced riders add up to the line's riders")
	var summary_found := false
	for child in tool.lines_box.get_children():
		summary_found = summary_found or (child is RichTextLabel and child.text.contains("Who rides"))
	_check(summary_found, "the line list shows the biggest rider pairs")
	await _capture(main, "flows_line")
	main.toggle_line_riders(line_id)
	_check(main.map_view.flow_trace.is_empty(), "pressing Riders again hides the trace")
	main.toggle_line_riders(line_id)
	tool.remove_line(line_id)
	await _settle()
	_check(main.map_view.flow_trace.is_empty(), "removing the line clears its trace")
	if failures == 0:
		print("Flow trace UI smoke checks passed.")
	quit(1 if failures > 0 else 0)


func _press_key(keycode: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.pressed = true
	root.push_input(event)


func _settle() -> void:
	for step in range(30):
		await process_frame


func _capture(main, name: String) -> void:
	await _settle()
	if DisplayServer.get_name() == "headless":
		return
	await UiFixture.settle_map(self, main.map_view, 8000)
	root.get_texture().get_image().save_png("user://%s.png" % name)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
