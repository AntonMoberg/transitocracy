extends SceneTree
## The Transit drawer: draw a bus line on the City map, see the preview, build it,
## change its frequency and undo. Run with a graphical renderer to save screenshots.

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
	_check(not main.hud.section_buttons.Transit.visible, "the State level has no transit tools")
	var city_id: int = TransitLineSmoke.busiest_city(region)
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(levels.ancestor_of_kind(city_area, "Region"))
	await _settle()
	main._navigate_to(city_area)
	await _settle()
	_check(levels.level() == "City", "the busiest city opens")
	_check(main.hud.section_buttons.Transit.visible, "the City level offers transit tools")
	main.hud.select_section("Transit")
	await _settle()
	var tool = main.transit_tool
	tool.draw_button.button_pressed = true
	_check(tool.drawing and main.map_view.transit_drawing, "New line starts drawing on the map")
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 7)
	var started: int = Time.get_ticks_msec()
	for point in points:
		main.map_view.transit_point_added.emit(point)
	print("Placing %d stops took %d ms (street graph, routing and preview)" % [points.size(), Time.get_ticks_msec() - started])
	started = Time.get_ticks_msec()
	main.map_view.transit_hovered.emit(points[points.size() - 1] + Vector2(0.4, 0.1))
	print("Hover snap took %d ms" % (Time.get_ticks_msec() - started))
	_check(not is_nan(main.map_view.transit_hover_point.x), "hovering near a street shows where the stop would go")
	_check(not tool.planned.is_empty(), "clicked stops become a planned line")
	_check(tool.preview_label.visible and tool.preview_label.text.contains("riders a day"), "the preview shows the line's effect before building")
	print(tool.preview_label.get_parsed_text())
	await _capture(main, "transit_draft")
	var middle: Vector2 = points[points.size() / 2]
	for step in range(5):
		main.map_view._zoom_at(main.map_view._world_to_screen(middle), 1.35)
	await _capture(main, "transit_draft_close")
	for step in range(5):
		main.map_view._zoom_at(main.map_view._world_to_screen(middle), 1.0 / 1.35)
	var treasury: float = region.jurisdictions[city_area].treasury
	var undo_size: int = main.undo_stack.entries.size()
	_press_key(KEY_ENTER)
	await _settle()
	_check(region.transit_lines.size() == 1 and not tool.drawing, "Enter builds the line and stops drawing")
	_check(main.undo_stack.entries.size() == undo_size + 1, "building can be undone")
	_check(region.dev_mode or region.jurisdictions[city_area].treasury < treasury, "building charges the city")
	_check(tool.lines_box.get_child_count() == 1, "the line list shows the new line")
	await _capture(main, "transit_built")
	var line_id: int = int(region.transit_lines[0].id)
	tool.set_headway(line_id, 5.0)
	_check(is_equal_approx(float(region.transit_lines[0].headway_min), 5.0), "frequency can be changed")
	main._undo()
	_check(is_equal_approx(float(region.transit_lines[0].headway_min), 10.0), "undo restores the frequency")
	main._undo()
	await _settle()
	_check(region.transit_lines.is_empty(), "undo removes the line")
	_check(region.dev_mode or is_equal_approx(region.jurisdictions[city_area].treasury, treasury), "undo refunds the build cost")
	tool.start()
	main.map_view.transit_point_added.emit(points[0])
	_press_key(KEY_BACKSPACE)
	_check(tool.points.is_empty() and levels.level() == "City", "Backspace removes a stop instead of leaving the city")
	_press_key(KEY_ESCAPE)
	_check(not tool.drawing, "Escape cancels drawing")
	if failures == 0:
		print("Transit UI smoke checks passed.")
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
