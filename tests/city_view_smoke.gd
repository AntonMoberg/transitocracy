extends SceneTree
## The 3D City view: open it from the City level, let it fill in, zoom, rotate,
## pick a neighborhood, draw a bus line in 3D, and hand the camera back to the map.
## Run with a graphical renderer to save screenshots and measure frame times.

const UiFixture = preload("res://tests/ui_fixture.gd")
const TransitLineSmoke = preload("res://tests/transit_line_smoke.gd")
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
	_check(not main.view_toggle.visible, "the State level has no 3D view")
	main.set_3d_view(true)
	_check(not view.visible, "3D is only offered at the City level")
	var city_id: int = TransitLineSmoke.busiest_city(region)
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(levels.ancestor_of_kind(city_area, "Region"))
	await _settle()
	main._navigate_to(city_area)
	await _settle()
	_check(main.view_toggle.visible, "the City level offers the 3D view")
	var map_center: Vector2 = main.map_view._screen_to_world(main.map_view.size * 0.5)
	var started: int = Time.get_ticks_msec()
	main.view_toggle.button_pressed = true
	_check(view.visible and not main.map_view.visible, "the toggle switches to the 3D view")
	_check(view.view_center_km().distance_to(map_center) < 0.05, "3D opens on the same place the map showed")
	var deadline: int = Time.get_ticks_msec() + 120000
	var longest := 0
	var last: int = Time.get_ticks_msec()
	while not view.is_ready() and Time.get_ticks_msec() < deadline:
		await process_frame
		longest = maxi(longest, Time.get_ticks_msec() - last)
		last = Time.get_ticks_msec()
	print("3D city filled in after %d ms (longest frame %d ms), %d buildings in %d neighborhoods" % [Time.get_ticks_msec() - started, longest, view.built_buildings, view.chunks.size()])
	print("Synchronous parts: %s" % view.timings)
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
	_check(absf(view.yaw - deg_to_rad(40.0)) < 0.001, "the camera rotates")
	await _capture("city_3d_close")
	for step in range(5):
		view.zoom_at(view.size * 0.5, 1.3)
	await _capture("city_3d_street")
	for step in range(5):
		view.zoom_at(view.size * 0.5, 1.0 / 1.3)
	print("Close-up frame: %.1f ms" % await _frame_ms())

	# Clicking the ground selects what is under it; the level does not change.
	view.point_clicked.emit(focus_point, false)
	_check(main.selected_jurisdiction_id == levels.area_at(focus_point) and levels.level() == "City", "clicking in 3D selects the neighborhood")

	# Draw a bus line in 3D.
	view.rotate_by(-deg_to_rad(40.0))
	for step in range(10):
		view.zoom_at(view.size * 0.5, 1.0 / 1.3)
	main.hud.select_section("Transit")
	await _settle()
	_check(view.visible, "the Transit drawer keeps the 3D view")
	main.transit_tool.start()
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 6)
	for point in points:
		view.point_clicked.emit(point, false)
	view.point_hovered.emit(points[points.size() - 1] + Vector2(0.3, 0.2), Vector2(900, 500))
	await _settle()
	_check(view.draft_node != null and view.draft_node.get_child_count() > 0, "the draft line shows in 3D")
	await _capture("city_3d_draft")
	view.point_clicked.emit(points[points.size() - 1], true)
	await _settle()
	_check(region.transit_lines.size() == 1, "a double-click builds the line in 3D")
	await _settle()
	_check(view.transit_node != null and view.transit_node.get_child_count() == 1, "the built line shows in 3D")
	await _capture("city_3d_line")

	# Road tools return to the map, which keeps the 3D camera's place.
	var center_3d: Vector2 = view.view_center_km()
	main.hud.select_section("Roads")
	await _settle()
	_check(not view.visible and main.map_view.visible, "road tools switch back to the map")
	_check(main.map_view._screen_to_world(main.map_view.size * 0.5).distance_to(center_3d) < 0.3, "the map opens where the 3D camera was")
	main.set_3d_view(true)
	_check(view.visible and main.hud.section != "Roads", "the 3D view closes road tools")
	main._navigate_up()
	await _settle()
	_check(not view.visible and main.map_view.visible and not main.view_toggle.visible, "leaving the City returns to the map")
	if failures == 0:
		print("City view smoke checks passed.")
	quit(1 if failures > 0 else 0)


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
