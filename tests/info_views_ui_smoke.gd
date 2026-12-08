extends SceneTree
## Info views and the tram/metro tools in the running game: keys 4-7 colour the
## current level's areas with a legend, Traffic also colours the roads, Transit
## rings each stop's walking reach, the 3D view shows the same colouring, and a
## metro line with a viaduct leg can be drawn and built from the Transit drawer.
## Run with a graphical renderer to save screenshots.

const UiFixture = preload("res://tests/ui_fixture.gd")
const TransitLineSmoke = preload("res://tests/transit_line_smoke.gd")
const InfoViews = preload("res://scripts/game/info_views.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var levels = main.levels
	var region = main.region
	main.summaries.record(region, main.flow_profile, main.traffic_profile, main.traffic_state.day_key)

	# State level: regions are coloured.
	_press_key(KEY_6)
	await _settle()
	_check(main.info_view == InfoViews.COMMUTE, "key 6 opens the Commute view")
	_check(not main.map_view.info_overlay.is_empty() and main.map_view.info_overlay.fills.size() > 0, "the State view colours its regions (%d)" % main.map_view.info_overlay.get("fills", []).size())
	_check(main.hud.info_legend.get_parent().visible and main.hud.info_buttons[InfoViews.COMMUTE].button_pressed, "the legend shows and the Commute button is lit")

	var city_id: int = TransitLineSmoke.busiest_city(region)
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(levels.ancestor_of_kind(city_area, "Region"))
	await _settle()
	main._navigate_to(city_area)
	await _settle()
	var fills: Array = main.map_view.info_overlay.get("fills", [])
	_check(fills.size() >= 3, "the City view colours its neighborhoods (%d)" % fills.size())
	var kinds_ok := true
	for fill in fills:
		kinds_ok = kinds_ok and region.jurisdictions[int(fill.area_id)].kind == "Neighborhood"
	_check(kinds_ok, "City fills are neighborhoods")
	await _capture(main, "info_commute_city")

	_press_key(KEY_7)
	await _settle()
	_check(main.info_view == InfoViews.LAND_USE and main.map_view.info_overlay.fills.size() >= 3, "key 7 colours land use")
	await _capture(main, "info_land_use")

	_press_key(KEY_4)
	await _settle()
	_check(main.info_view == InfoViews.TRAFFIC and main.map_view.show_traffic_overlay, "Traffic colours areas and roads")
	_press_key(KEY_4)
	await _settle()
	_check(main.info_view == "" and main.map_view.info_overlay.is_empty() and not main.map_view.show_traffic_overlay, "pressing the key again turns the view and road colours off")
	_check(not main.hud.info_legend.get_parent().visible, "the legend hides with the view")

	# Metro with a viaduct leg, built from the drawer.
	main.hud.select_section("Transit")
	await _settle()
	var tool = main.transit_tool
	tool._choose_mode(TransitNetwork.METRO)
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 4)
	tool.start_stops()
	_check(tool.construction_row.visible, "metro stations can be underground or elevated")
	tool._choose_construction(TransitNetwork.ELEVATED)
	for point in points:
		main.map_view.transit_point_added.emit(point)
	_check(region.transit_stops.size() == 4 and region.transit_stops[0].construction == TransitNetwork.ELEVATED, "elevated metro stations are placed")
	tool._choose_construction(TransitNetwork.TUNNEL)
	tool.draw_button.button_pressed = true
	main.map_view.transit_point_added.emit(points[0])
	main.map_view.transit_point_added.emit(points[1])
	tool._choose_construction(TransitNetwork.ELEVATED)
	main.map_view.transit_point_added.emit(points[2])
	main.map_view.transit_point_added.emit(points[3])
	_check(not tool.planned.is_empty() and tool.planned.segments == [TransitNetwork.TUNNEL, TransitNetwork.ELEVATED, TransitNetwork.ELEVATED], "each leg keeps the construction chosen when its station was placed (%s)" % str(tool.planned.get("segments", [])))
	_check(tool.preview_label.get_parsed_text().contains("viaduct"), "the preview splits tunnel and viaduct")
	print(tool.preview_label.get_parsed_text())
	_press_key(KEY_ENTER)
	await _settle()
	_check(region.transit_lines.size() == 1 and region.transit_lines[0].mode == TransitNetwork.METRO, "the metro line is built")

	_press_key(KEY_5)
	await _settle()
	_check(main.info_view == InfoViews.TRANSIT and main.map_view.info_overlay.rings.size() == 4, "Transit rings each station's walking reach (%d)" % main.map_view.info_overlay.get("rings", []).size())
	await _capture(main, "info_transit_metro")

	main.set_3d_view(true)
	for frame in range(120):
		await process_frame
	_check(main.city_view.info_node != null and main.city_view.info_node.get_child_count() > 0, "the 3D view shows the info colouring")
	_check(main.city_view.transit_node != null and main.city_view.transit_node.get_child_count() > 0, "the 3D view shows the metro")
	await _capture(main, "info_transit_3d")
	main.set_3d_view(false)
	if failures == 0:
		print("Info views UI smoke checks passed.")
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
