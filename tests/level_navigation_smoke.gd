extends SceneTree
## Level navigation: the one-town start, joining a town, the City level's
## zoom limits, hover cards and undo.
## Run with a graphical renderer to also save screenshots of each level.

const UiFixture = preload("res://tests/ui_fixture.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var levels = main.levels
	var map = main.map_view
	var region = main.region
	var home: int = region.city_jurisdiction_ids[region.start_city_id]
	_check(levels.level() == "City" and levels.area_id == home and levels.path() == [home], "a new game opens in the start town with nothing above it")
	_check(main.hud.section_buttons.Zoning.visible and not main.hud.tool_buttons[3].visible, "City level offers zoning but not highways")
	var region_id: int = levels.ancestor_of_kind(home, "Region")
	_check(not levels.can_enter(0) and not levels.can_enter(region_id), "State and Region stay closed with one joined town")
	main._navigate_up()
	await _settle()
	_check(levels.area_id == home, "going up from the only joined town stays in it")
	main._navigate_to(0)
	_check(levels.area_id == home, "a closed level cannot be opened")
	await _capture(main, "level_city")

	# A discovered neighbour: visible, not editable, joinable.
	var discovered: int = -1
	for city_id in range(region.cities.size()):
		if main.CityUnlocks.status(region, city_id) == main.CityUnlocks.DISCOVERED:
			discovered = city_id
			break
	_check(discovered >= 0, "the start reveals neighbouring towns")
	var discovered_area: int = region.city_jurisdiction_ids[discovered]
	main._on_jurisdiction_selected(discovered_area)
	_check(not main.open_area_button.visible, "a discovered town offers no Open button")
	_check(main.join_city_button.visible and main.join_city_button.disabled, "a discovered town offers Join, waiting on residents")
	region.dev_mode = true
	main._on_jurisdiction_selected(discovered_area)
	_check(main.join_city_button.visible and not main.join_city_button.disabled, "Dev Mode allows joining right away")
	var cities_before: int = main.CityUnlocks.joined_ids(region).size()
	main.join_city_button.pressed.emit()
	var join_deadline: int = Time.get_ticks_msec() + 90000
	while main.CityUnlocks.joined_ids(main.region).size() == cities_before and Time.get_ticks_msec() < join_deadline:
		await process_frame
	_check(main.CityUnlocks.is_joined(main.region, discovered) and main.region.cities.size() == region.cities.size(), "Join makes the town the player's at once, before exploring")
	# Exploring around it follows in the background; it is not an undo step.
	var towns_before: int = main.region.cities.size()
	var undo_steps: int = main.undo_stack.entries.size()
	while (main.road_rebuild_thread != null or main.CityUnlocks.awaiting_exploration(main.region) >= 0) and Time.get_ticks_msec() < join_deadline:
		await process_frame
	_check(main.CityUnlocks.awaiting_exploration(main.region) < 0 and main.region.cities.size() > towns_before, "the game explores around a joined town in the background")
	_check(main.undo_stack.entries.size() == undo_steps, "exploring adds no undo step")
	region = main.region
	_check(main.CityUnlocks.is_joined(region, discovered), "Join makes the town the player's")
	_check(levels.can_enter(discovered_area) and not main.join_city_button.visible, "a joined town opens like the start town")
	_check(main.undo_stack.can_undo() and main.hud.undo_button.tooltip_text.contains("Join"), "joining is one undo step")

	# Back in the start town (State and Region are not part of the game).
	var city_id: int = home
	main._navigate_to(city_id)
	await _settle()
	_check(levels.level() == "City" and levels.area_id == city_id, "the start town is still open after joining")
	main._on_area_hovered(levels.children(city_id)[0], Vector2(500, 400))
	_check(main.hover_card.visible and main.hover_card.hint.text.contains("Click for details"), "hovering a neighborhood shows a card")
	main._on_area_hovered(city_id, Vector2(500, 400))
	_check(not main.hover_card.visible, "the current area shows no hover card")

	# The City is the deepest level: neighborhoods are picked, not entered, and
	# the wheel zooms from the whole city down to single streets.
	var neighborhood_id: int = levels.children(city_id)[0]
	_check(not levels.can_enter(neighborhood_id) and not levels.can_move_to(neighborhood_id), "neighborhoods are not a level")
	map.jurisdiction_activated.emit(neighborhood_id)
	await _settle()
	_check(levels.level() == "City", "double-clicking a neighborhood stays in the city")
	main._on_jurisdiction_selected(neighborhood_id)
	_check(not main.open_area_button.visible and main.summary_panel.visible, "a neighborhood shows its details without an Open button")
	_check(main.breadcrumb.hint.text.contains("click a neighborhood"), "the city hint explains neighborhoods")
	_check(map.zoom_max >= map.fit_zoom(main._focus_bounds(levels.area())) * 30.0, "the city zooms in to street detail")
	var street_point: Vector2 = main.region.jurisdictions[neighborhood_id].center_km
	for step in range(14):
		map._zoom_at(map._world_to_screen(street_point), 1.35)
	await _settle()
	_check(levels.level() == "City" and map.zoom > map.fit_zoom(main._focus_bounds(levels.area())) * 8.0, "zooming far into the city keeps the City level")
	# Every speed works at the city level; the map keeps drawing individual roads.
	main._set_speed(3)
	_check(main.speed_level == 3 and main.map_view.detail_level == "Neighborhood", "the fastest speed runs while zoomed into a city")
	# Days at a time (the developer's day steps; the region level's later).
	main._on_mode_selected(main.MultiScaleTraffic.DAY)
	var start_day: int = main.traffic_state.day_key
	var deadline: int = Time.get_ticks_msec() + 60000
	while main.traffic_state.day_key == start_day and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(main.traffic_state.day_key > start_day and main.summaries.last_day_key == main.traffic_state.day_key, "days pass in day steps and summaries record them")
	_check(main.summaries.series_for(levels.area_id, "population").size() >= 2, "summaries keep a daily history")
	main._set_speed(0)
	main.playing = false
	await _capture(main, "level_city_close")

	# The wheel never changes level: it stops at the level's zoom limits.
	var level_before: String = levels.level()
	for step in range(12):
		map._zoom_at(map.size * 0.5, 1.35)
	await _settle()
	# (At City level the 3D camera's closest distance is the limit.)
	var within: bool = map.zoom <= map.zoom_max + 0.001 if map.camera_3d == null else map.camera_3d.distance >= map.camera_3d.MIN_DISTANCE - 0.001
	_check(levels.level() == level_before and within, "zooming in stays within the current level")
	for step in range(12):
		map._zoom_at(map.size * 0.5, 1.0 / 1.35)
	await _settle()
	_check(levels.level() == level_before and map.zoom >= map.zoom_min - 0.001, "zooming out stays within the current level")
	# Undo a road edit (demolish) by republishing the pre-edit region.
	var links_before: int = main.region.road_links.size()
	var preview: Dictionary = {}
	for link in main.region.road_links:
		preview = RoadPlanner.demolish_preview(main.region, link.id)
		if preview.get("ok", false):
			break
	_check(preview.get("ok", false), "found a road that can be demolished")
	if preview.get("ok", false):
		main._start_region_edit({"kind": "road", "preview": preview, "day_key": main._current_day_key()})
		while main.road_rebuild_thread != null:
			await process_frame
		_check(main.region.road_links.size() == links_before - 1 and main.undo_stack.can_undo(), "demolition publishes with an undo step")
		main._refresh_undo_button()
		_check(not main.hud.undo_button.disabled and main.hud.undo_button.tooltip_text.contains("Demolish"), "the Undo button names the edit")
		main._undo()
		while main.road_rebuild_thread != null:
			await process_frame
		_check(main.region.road_links.size() == links_before, "undo restores the demolished road")
		_check(main.road_status_label.text.begins_with("Undid"), "undo reports what it reverted")

	if failures == 0:
		print("Level navigation smoke checks passed.")
	quit(1 if failures > 0 else 0)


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
