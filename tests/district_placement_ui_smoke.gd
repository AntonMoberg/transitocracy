extends SceneTree
## The district tool in the running game: hovering shows a snapped ghost
## quickly, R turns it, a click builds the district on the background worker,
## the step can be undone, and Esc stops placing.

const Fixture = preload("res://tests/ui_fixture.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = await Fixture.attach(self)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	main._on_map_mode_selected(2)
	main.district_buttons[Templates.TEMPLATES[0].id].emit_signal("pressed")
	if main.map_view.district_placing != Templates.TEMPLATES[0].id or not main.district_buttons[Templates.TEMPLATES[0].id].button_pressed:
		return _finish(["Pressing a shape did not start placing it"])
	if not main.hud.shape_bar.visible or main.hud.shape_row.get_child_count() != Templates.TEMPLATES.size():
		errors.append("The shape bar must show every district shape while Zoning is open")
	var city: int = main.region.start_city_id
	var center: Vector2 = main.region.cities[city].center_km
	# Find a spot where the selected template can be built.
	var spot := Vector2.INF
	var slowest := 0.0
	for ring in range(1, 10):
		for step in range(12):
			var cursor: Vector2 = center + Vector2.from_angle(TAU * float(step) / 12.0) * 0.3 * float(ring)
			var started: int = Time.get_ticks_usec()
			main.map_view.district_hovered.emit(cursor)
			slowest = maxf(slowest, (Time.get_ticks_usec() - started) / 1000.0)
			if main.map_view.district_ghost.get("ok", false):
				spot = cursor
				break
		if spot != Vector2.INF:
			break
	print("Slowest ghost update: %.2f ms" % slowest)
	if slowest > 33.4:
		errors.append("Updating the ghost blocked the frame for %.1f ms" % slowest)
	if spot == Vector2.INF:
		return _finish(["No valid spot for a district near the town"])
	if main.map_view.district_ghost.streets.is_empty():
		errors.append("The ghost shows no streets")
	var axis: Vector2 = main.map_view.district_ghost.placement.axis
	main._turn_district()
	if absf(main.map_view.district_ghost.placement.axis.dot(axis)) > 0.01 and main.map_view.district_ghost.placement.snapped.is_empty():
		errors.append("R did not turn the district")
	main._turn_district(); main._turn_district(); main._turn_district()
	main.map_view.district_hovered.emit(spot)
	var count: int = main.region.neighborhoods.size()
	main.map_view.district_clicked.emit(spot)
	var deadline: int = Time.get_ticks_msec() + 120000
	while main.road_rebuild_thread != null and Time.get_ticks_msec() < deadline:
		await process_frame
	await process_frame
	if main.region.neighborhoods.size() != count + 1:
		errors.append("Placing did not add a district (%s)" % main.district_status.text)
	else:
		var district = main.region.neighborhoods[-1]
		print("Placed %s: %d blocks; status: %s" % [district.name, district.street_layout.blocks.size(), main.district_status.text.split("\n")[0]])
		if district.development_plan == null or not district.development_plan.active:
			errors.append("The placed district is not growing")
		main._undo()
		deadline = Time.get_ticks_msec() + 60000
		while main.region.neighborhoods.size() != count and Time.get_ticks_msec() < deadline:
			await process_frame
		if main.region.neighborhoods.size() != count:
			errors.append("Undo did not remove the placed district")
	main._dismiss_hud()
	if not main.map_view.district_placing.is_empty() or main.district_buttons[Templates.TEMPLATES[0].id].button_pressed:
		errors.append("Esc must stop placing")
	_finish(errors)


func _finish(found) -> void:
	if found.is_empty():
		print("District placement UI: PASS")
	else:
		push_error("; ".join(found))
	quit(0 if found.is_empty() else 1)
