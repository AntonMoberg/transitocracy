extends SceneTree
## The 3D City view: open it from the City level, let it fill in, zoom, rotate,
## pick a neighborhood, draw a bus line in 3D, and hand the camera back to the map.
## Run with a graphical renderer to save screenshots and measure frame times.

const UiFixture = preload("res://tests/ui_fixture.gd")
const TransitLineSmoke = preload("res://tests/transit_line_smoke.gd")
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
	var view = main.city_view
	var city_id: int = region.start_city_id # the player's town, where a new game opens
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(city_area)
	await _settle()
	_check(main.view_toggle.visible, "the City level offers the 3D view")
	# The 2D map turns too, and screen <-> world conversions stay exact.
	var map = main.map_view
	var probe: Vector2 = region.jurisdictions[city_area].center_km + Vector2(0.7, -0.4)
	var probe_center: Vector2 = map.view_center_world()
	map.set_map_rotation(0.6)
	_check(absf(map.map_rotation - 0.6) < 0.0001 and map.view_center_world().distance_to(probe_center) < 0.001, "the map turns about the centre of the view")
	_check(map._screen_to_world(map._world_to_screen(probe)).distance_to(probe) < 0.001, "screen and world positions round-trip on a turned map")
	_check(map._screen_transform() * probe == map._world_to_screen(probe) or (map._screen_transform() * probe).distance_to(map._world_to_screen(probe)) < 0.05, "the map's drawing transform includes the turn")
	for step in range(6):
		map._zoom_at(map._world_to_screen(region.jurisdictions[levels.children(city_area)[0]].center_km), 1.5)
	await _settle()
	if DisplayServer.get_name() != "headless":
		await UiFixture.settle_map(self, map, 8000)
	await _capture("city_map_turned")
	for step in range(6):
		map._zoom_at(map.size * 0.5, 1.0 / 1.5)
	await _settle()
	var map_center: Vector2 = main.map_view._screen_to_world(main.map_view.size * 0.5)
	var started: int = Time.get_ticks_msec()
	main.view_toggle.button_pressed = true
	_check(view.visible and not view.top_down and main.map_view.visible, "the toggle tilts the one camera; the map stays on top as the tool layer")
	_check(view.view_center_km().distance_to(map_center) < 0.05, "3D opens on the same place the map showed")
	_check(absf(view.yaw - 0.6) < 0.0001, "3D opens facing the way the map was turned")
	var deadline: int = Time.get_ticks_msec() + 120000
	var longest := 0
	var last: int = Time.get_ticks_msec()
	while not view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
		longest = maxi(longest, Time.get_ticks_msec() - last)
		last = Time.get_ticks_msec()
	print("3D city filled in after %d ms (longest frame %d ms), %d buildings in %d neighborhoods" % [Time.get_ticks_msec() - started, longest, view.built_buildings, view.chunks.size()])

	_check(view.is_ready() and view.built_buildings > 100, "the city's buildings are built in 3D")
	await _capture("city_3d_overview")
	print("Overview frame: %.1f ms" % await _frame_ms())

	# Zoom towards a neighborhood and rotate.
	var focus: int = levels.children(city_area)[0]
	var focus_point: Vector2 = region.jurisdictions[focus].center_km
	var distance_before: float = view.distance
	for step in range(10):
		view.zoom_at(view.screen_of(focus_point), 1.3)
	_check(view.distance < distance_before * 0.2, "the wheel zooms in")
	_check(view.view_center_km().distance_to(focus_point) < view.view_width_km(), "zooming keeps the pointed-at place in view")
	view.rotate_by(deg_to_rad(40.0))
	_check(absf(view.yaw - (0.6 + deg_to_rad(40.0))) < 0.001, "the camera rotates")
	await _capture("city_3d_close")
	for step in range(5):
		view.zoom_at(view.size * 0.5, 1.3)
	deadline = Time.get_ticks_msec() + 60000
	while not view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
	await _settle()
	_check(view.street_node != null and view.street_node.get_child_count() > 0, "3D streets come from the map's detailed features")
	_check(view.labels_node != null and view.labels_node.get_child_count() > 0, "street names appear close in")
	print("Street timings: %s" % view.timings)
	await _capture("city_3d_street")
	for step in range(5):
		view.zoom_at(view.size * 0.5, 1.0 / 1.3)
	print("Close-up frame: %.1f ms" % await _frame_ms())

	# Clicking the ground selects what is under it; the level does not change.
	main.set_3d_view(false)
	await _settle()
	await _click(main.map_view, focus_point, false)
	var flat_pick: int = main.selected_jurisdiction_id
	main._on_jurisdiction_selected(city_area, false)
	main.set_3d_view(true)
	await _settle()
	await _click(main.map_view, focus_point, false)
	_check(main.selected_jurisdiction_id == flat_pick and levels.level() == "City", "a click picks the same thing tilted as from above (%d, %d)" % [main.selected_jurisdiction_id, flat_pick])

	# Draw a bus line in 3D.
	view.rotate_by(-deg_to_rad(40.0) - 0.6)
	for step in range(10):
		view.zoom_at(view.size * 0.5, 1.0 / 1.3)
	main.hud.select_section("Transit")
	await _settle()
	_check(view.visible, "the Transit drawer keeps the 3D view")
	var tool = main.transit_tool
	tool.start_stops()
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 6, "Tram")
	for point in points:
		await _click(main.map_view, point, false)
	await _settle()
	_check(region.transit_stops.size() == points.size(), "stops are placed by clicking in 3D (%d)" % region.transit_stops.size())
	_check(view.transit_node != null and view.transit_node.get_child_count() == 1, "placed stops show in 3D before any line")
	tool.start()
	for point in points:
		await _click(main.map_view, point, false)
	_move(main.map_view, main.map_view._world_to_screen(points[points.size() - 1]))
	await _settle()
	_check(view.draft_node != null and view.draft_node.get_child_count() > 0, "the draft line shows in 3D")
	await _capture("city_3d_draft")
	await _click(main.map_view, points[points.size() - 1], true)
	await _settle()
	_check(region.transit_lines.size() == 1, "a double-click builds the line in 3D")
	await _settle()
	_check(view.transit_node != null and view.transit_node.get_child_count() == 2, "the built line and its stops show in 3D")
	await _capture("city_3d_line")
	# A tram line lays rails in the street.
	tool._choose_mode("Tram")
	tool.start_stops()
	var tram_points: Array = []
	for point in points:
		var snapped: Dictionary = TransitNetwork.snap_stop(region, point, -1, "Tram")
		if not snapped.is_empty() and (tram_points.is_empty() or snapped.point.distance_to(tram_points[tram_points.size() - 1]) > 0.4):
			tram_points.append(snapped.point)
	for point in tram_points:
		await _click(main.map_view, point, false)
	tool.start()
	for point in tram_points:
		await _click(main.map_view, point, false)
	tool.build()
	await _settle()
	_check(region.transit_lines.size() == 2 and region.transit_lines[1].mode == "Tram", "a tram line is built from tram stops (%d stops)" % tram_points.size())
	_check(view.transit_node != null and view.transit_node.get_child_count() == 4, "the tram line shows with its rails")
	tool.cancel()
	# Up close the stops and rails are street furniture.
	var look: Vector2 = tram_points[0] if not tram_points.is_empty() else points[0]
	view.show_city(city_id, look, 0.25)
	for frame in range(60):
		await process_frame
	await _capture("city_3d_stop_close")

	# Road tools work tilted too: the map draws them through the camera.
	view.rotate_by(-0.9)
	var yaw_3d: float = view.yaw
	var center_3d: Vector2 = view.view_center_km()
	main.hud.select_section("Roads")
	await _settle()
	_check(main.city_tilted and not view.top_down and main.hud.section == "Roads", "road tools keep the tilted view")
	var probe_tilted: Vector2 = view.view_center_km() + Vector2(0.05, 0.03)
	_check(main.map_view._world_to_screen(probe_tilted).distance_to(view.screen_of(probe_tilted) + view.global_position - main.map_view.global_position) < 0.5, "tilted, the map draws through the 3D camera")
	_check(main.map_view._screen_to_world(main.map_view._world_to_screen(probe_tilted)).distance_to(probe_tilted) < 0.001, "and picks through it")
	# From above it is the same camera looking straight down.
	main.set_3d_view(false)
	await _settle()
	_check(view.visible and view.top_down and main.map_view.visible, "the top view is the 3D camera looking straight down")
	_check(view.view_center_km().distance_to(center_3d) < 0.001 and absf(view.yaw - yaw_3d) < 0.0001, "keeping its place and heading")
	_check(main.map_view._screen_to_world(main.map_view.size * 0.5).distance_to(center_3d) < 0.002, "the map follows it exactly")
	_check(absf(main.map_view.map_rotation - yaw_3d) < 0.0001, "and its heading")
	# The map moves with the keys as the 3D view does: W up the screen.
	var key_center: Vector2 = main.map_view._screen_to_world(main.map_view.size * 0.5)
	var up_screen: Vector2 = main.map_view._screen_to_world(main.map_view.size * 0.5 - Vector2(0, 100)) - key_center
	main.get_viewport().gui_release_focus()
	_hold_key(KEY_W, true)
	for frame in range(10):
		await process_frame
	_hold_key(KEY_W, false)
	var moved_by: Vector2 = main.map_view._screen_to_world(main.map_view.size * 0.5) - key_center
	_check(moved_by.length() > 0.0 and moved_by.normalized().dot(up_screen.normalized()) > 0.95, "W moves the map up the screen (%s)" % moved_by)
	for joined_id in region.inhabited_city_ids: # open the Region level above
		region.city_status[joined_id] = main.CityUnlocks.JOINED
	main._navigate_up()
	await _settle()
	_check(not view.visible and main.map_view.visible and not main.view_toggle.visible, "leaving the City returns to the map")
	if failures == 0:
		print("City view smoke checks passed.")
	quit(1 if failures > 0 else 0)


func _move(map, at: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = at
	motion.global_position = at
	map._gui_input(motion)


## A click through the map (the tool layer over the 3D view), as a player's.
func _click(map, world: Vector2, double_click: bool = false) -> void:
	var at: Vector2 = map._world_to_screen(world)
	_move(map, at)
	for pressed in [true, false]:
		var button := InputEventMouseButton.new()
		button.button_index = MOUSE_BUTTON_LEFT
		button.pressed = pressed
		button.double_click = double_click and pressed
		button.position = at
		button.global_position = at
		map._gui_input(button)
	await process_frame


func _hold_key(keycode: Key, pressed: bool) -> void:
	var key := InputEventKey.new()
	key.keycode = keycode
	key.physical_keycode = keycode
	key.pressed = pressed
	Input.parse_input_event(key)
	Input.flush_buffered_events()


func _frame_ms() -> float:
	await _settle()
	var started: int = Time.get_ticks_usec()
	for step in range(30):
		await process_frame
	return float(Time.get_ticks_usec() - started) / 30000.0


func _settle() -> void:
	for step in range(20):
		await process_frame


func _capture(name: String) -> void:
	await _settle()
	if DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://%s.png" % name)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
