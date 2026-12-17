extends SceneTree
## The Transit drawer: place bus stops, connect them into a loop on the City map,
## see the preview, close it (which builds it), change its frequency and undo. Run with a graphical renderer to save screenshots.

const UiFixture = preload("res://tests/ui_fixture.gd")
const TransitLineSmoke = preload("res://tests/transit_line_smoke.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const WaysSmoke = preload("res://tests/transitways_smoke.gd")
const Ways = preload("res://scripts/simulation/transitways.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")
var failures := 0
var game


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	var main = await UiFixture.attach_small(self)
	game = main
	main.playing = false
	var levels = main.levels
	var region = main.region
	var city_id: int = region.start_city_id # the player's town, where a new game opens
	var city_area: int = region.city_jurisdiction_ids[city_id]
	main._navigate_to(city_area)
	await _settle()
	_check(levels.level() == "City", "the busiest city opens")
	_check(main.hud.section_buttons.Transit.visible, "the City level offers transit tools")
	main.hud.select_section("Transit")
	await _settle()
	var tool = main.transit_tool
	tool.stops_button.button_pressed = true
	_check(tool.drawing and tool.task == "stops" and main.map_view.transit_drawing, "Place stops takes map clicks")
	var points: Array = TransitLineSmoke.stop_points_across(region, city_id, 7)
	var treasury_before_stops: float = region.jurisdictions[city_area].treasury
	for point in points:
		main.map_view.transit_point_added.emit(point)
	_check(region.transit_stops.size() == points.size(), "each click places a stop (%d of %d)" % [region.transit_stops.size(), points.size()])
	_check(region.dev_mode or region.jurisdictions[city_area].treasury < treasury_before_stops, "stops are paid for when placed")
	main.map_view.transit_point_added.emit(points[2])
	_check(tool.selected_stop == int(region.transit_stops[2].id) and tool.stop_box.visible, "clicking a placed stop selects it")
	tool.draw_button.button_pressed = true
	_check(tool.drawing and tool.task == "line" and tool.selected_stop < 0, "New line connects stops")
	var started: int = Time.get_ticks_msec()
	for point in points:
		main.map_view.transit_point_added.emit(point + Vector2(0.004, -0.003))
	print("Connecting %d stops took %d ms (street graph, routing and preview)" % [points.size(), Time.get_ticks_msec() - started])
	_check(tool.stop_ids.size() == points.size() and not tool.loop, "clicks near stops pick them in order")
	started = Time.get_ticks_msec()
	main.map_view.transit_hovered.emit(points[points.size() - 1] + Vector2(0.006, 0.004))
	print("Hover snap took %d ms" % (Time.get_ticks_msec() - started))
	_check(not is_nan(main.map_view.transit_hover_point.x), "hovering near a stop shows which stop a click picks")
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
	# Closing the loop builds it.
	main.map_view.transit_point_added.emit(points[0])
	await _settle()
	_check(region.transit_lines.size() == 1 and region.transit_lines[0].loop, "clicking the first stop again closes the loop and builds it")
	_check(region.transit_lines.size() == 1 and region.transit_lines[0].stop_ids.size() == points.size(), "the line keeps its stop ids")
	_check(tool.stop_ids.is_empty() and tool.task == "line" and not tool.loop, "the tool is ready for the next line")
	tool.cancel()
	tool.start_stops()
	main.map_view.transit_point_added.emit(points[1])
	_check(not tool.remove_stop_button.disabled and "go on without it" in tool.remove_stop_button.tooltip_text, "a stop a line uses can be removed, its lines going on without it")
	tool.cancel()
	_check(main.undo_stack.entries.size() == undo_size + 1, "building can be undone")
	_check(region.dev_mode or is_equal_approx(region.jurisdictions[city_area].treasury, treasury - TransitNetwork.build_cost(region.transit_lines[0])), "building charges the line's cost, without paying for its stops again")
	_check(tool.lines_box.get_child_count() == 1, "the line list shows the new line")
	await _capture(main, "transit_built")
	var line_id: int = int(region.transit_lines[0].id)
	tool.set_headway(line_id, 5.0)
	_check(is_equal_approx(float(region.transit_lines[0].headway_min), 5.0), "frequency can be changed")
	main._undo()
	_check(is_equal_approx(float(region.transit_lines[0].headway_min), 10.0), "undo restores the frequency")
	main._undo()
	await _settle()
	_check(region.transit_lines.is_empty() and region.transit_stops.size() == points.size(), "undo removes the line and keeps the stops")
	_check(region.dev_mode or is_equal_approx(region.jurisdictions[city_area].treasury, treasury), "undo refunds the build cost")
	main._undo()
	await _settle()
	_check(region.transit_stops.size() == points.size() - 1, "undo removes the last placed stop")
	tool.start()
	main.map_view.transit_point_added.emit(points[0])
	_check(tool.stop_ids.size() == 1, "a stop is picked")
	# Away from every stop a click on a street places a new one and takes it;
	# the way there shows first.
	var between: Vector2 = points[0].lerp(points[1], 0.5)
	var stops_before: int = region.transit_stops.size()
	main.map_view.transit_hovered.emit(between)
	_check(main.map_view.transit_ghost_path.size() >= 2 and main.map_view.transit_hover_stop < 0 and not is_nan(main.map_view.transit_hover_point.x), "the way from the last stop to a street under the pointer shows while drawing")
	main.map_view.transit_point_added.emit(between)
	_check(region.transit_stops.size() == stops_before + 1 and tool.stop_ids.size() == 2, "clicking a street with no stop places one and takes it (%s)" % tool.plan_error)
	_check(main.map_view.transit_ghost_path.is_empty(), "the way to the pointer starts again from the new stop")
	_press_key(KEY_BACKSPACE)
	_press_key(KEY_BACKSPACE)
	_check(tool.points.is_empty() and levels.level() == "City", "Backspace takes back a stop instead of leaving the city")
	_press_key(KEY_ESCAPE)
	_check(not tool.drawing, "Escape cancels drawing")

	# A built line is reshaped: drag its route to add a stop, drag a stop to
	# move it, right-click one to take it out, then save (and undo).
	_check(main.map_view.grab_target == tool, "the map, the tool layer over both views, hands drags to the line tool")
	_check(not tool.grab(points[0]), "nothing is grabbed while not drawing")
	tool.start()
	for index in range(3):
		main.map_view.transit_point_added.emit(points[index])
	_press_key(KEY_ENTER)
	await _settle()
	tool.cancel()
	var edited: Dictionary = region.transit_lines[region.transit_lines.size() - 1]
	var edited_id: int = int(edited.id)
	var original_stops: Array = edited.stop_ids.duplicate()
	var line_count: int = region.transit_lines.size()
	tool.edit_line(edited_id)
	_check(tool.drawing and tool.editing_line_id == edited_id and tool.stop_ids == original_stops and tool.build_button.text == "Save line", "Edit makes a built line the draft")
	_check(main.map_view.transit_editing_line == edited_id, "the map draws the draft in its place")
	_check(tool.strip.visible and tool.strip.stops.size() == 3, "the strip shows the line's stops in order")
	var offsets: PackedFloat32Array = tool.planned.stop_offsets_km
	var on_leg: Vector2 = _path_point(tool.planned.path_points, (offsets[0] + offsets[1]) * 0.5)
	_check(tool.grab(on_leg) and tool.grab_kind == "insert" and tool.grab_index == 0, "pressing on the route grabs its leg")
	tool.drag(on_leg)
	_check(main.map_view.transit_ghost_path.size() >= 2, "dragging shows the way through the new stop")
	tool.drop(on_leg)
	_check(tool.stop_ids.size() == 4 and tool.stop_ids[0] == original_stops[0] and tool.stop_ids[2] == original_stops[1], "dropping adds a stop on that leg (%s)" % tool.plan_error)
	_check(main.map_view.transit_ghost_path.is_empty() and tool.grab_kind.is_empty(), "the drag ends with the drop")
	var moved_to: int = TransitNetwork.stop_near(region, points[3], 0.02, TransitNetwork.BUS)
	var last_marker: Vector2 = TransitNetwork.stop_marker(TransitNetwork.find_stop(region, int(tool.stop_ids[3])), tool._px_km())
	_check(tool.grab(last_marker) and tool.grab_kind == "stop" and tool.grab_index == 3, "pressing on a stop of the line grabs it")
	tool.drop(points[3])
	_check(moved_to >= 0 and int(tool.stop_ids[3]) == moved_to, "dropping it on another stop moves it there (%s)" % tool.plan_error)
	tool.secondary(TransitNetwork.stop_marker(TransitNetwork.find_stop(region, int(tool.stop_ids[1])), tool._px_km()))
	_check(tool.stop_ids.size() == 3 and tool.strip.stops.size() == 3, "a right click takes a stop out of the line")
	var undo_before: int = main.undo_stack.entries.size()
	_press_key(KEY_ENTER)
	await _settle()
	var saved: Dictionary = TransitNetwork.find_line(region, edited_id)
	_check(region.transit_lines.size() == line_count and not saved.is_empty() and int(saved.stop_ids[2]) == moved_to and String(saved.name) == String(edited.name), "Enter saves the line in place, keeping its name")
	_check(not tool.drawing and tool.editing_line_id < 0, "saving ends the edit")
	_check(main.undo_stack.entries.size() > undo_before, "the change can be undone")
	main._undo()
	await _settle()
	_check(TransitNetwork.find_line(region, edited_id).stop_ids == original_stops, "undo puts the line back as it was")

	# The same through the mouse, as a player does it: press on the route,
	# drag and let go, from above and tilted.
	for in_3d in [false, true]:
		main.set_3d_view(in_3d)
		await _settle()
		tool.edit_line(edited_id)
		var view: Control = main.map_view # on top in both, drawing through the one camera
		var stops_before_drag: int = tool.stop_ids.size()
		var leg_offsets: PackedFloat32Array = tool.planned.stop_offsets_km
		var grab_at: Vector2 = _path_point(tool.planned.path_points, (leg_offsets[0] + leg_offsets[1]) * 0.5)
		var from_screen: Vector2 = main.map_view._world_to_screen(grab_at)
		var to_screen: Vector2 = from_screen + Vector2(3.0, 9.0)
		_mouse_move(view, from_screen)
		_mouse_button(view, from_screen, true)
		_check(tool.grab_kind == "insert", "pressing the mouse on the route grabs it (%s)" % ("3D" if in_3d else "map"))
		_mouse_move(view, to_screen)
		_check(not main.map_view.transit_ghost_path.is_empty(), "dragging with the mouse shows the way (%s)" % ("3D" if in_3d else "map"))
		_mouse_button(view, to_screen, false)
		_check(tool.stop_ids.size() == stops_before_drag + 1 and tool.grab_kind.is_empty(), "letting go adds the stop there (%s: %s)" % ["3D" if in_3d else "map", tool.plan_error])
		_press_key(KEY_ESCAPE)
		_check(not tool.drawing and TransitNetwork.find_line(region, edited_id).stop_ids == original_stops, "Escape drops the edit, the line as it was")
	main.set_3d_view(false)

	# The Remove stops tool: a click takes a stop away, its lines going on
	# without it; Undo brings both back.
	await _settle()
	var serving: Dictionary = TransitNetwork.find_line(region, edited_id)
	var line_stops: Array = serving.stop_ids.duplicate()
	var middle_stop: int = int(line_stops[1])
	tool.start_removing()
	_check(tool.drawing and tool.task == tool.REMOVE and tool.remove_button.button_pressed, "the Remove stops tile starts removing")
	var stops_count: int = region.transit_stops.size()
	main.map_view.transit_point_added.emit(TransitNetwork.stop_marker(TransitNetwork.find_stop(region, middle_stop), tool._px_km()))
	await _settle()
	var after_removal: Dictionary = TransitNetwork.find_line(region, edited_id)
	_check(TransitNetwork.find_stop(region, middle_stop).is_empty() and region.transit_stops.size() == stops_count - 1, "clicking a stop removes it (%s)" % tool.plan_error)
	_check(after_removal.stop_ids.size() == line_stops.size() - 1 and not after_removal.stop_ids.has(middle_stop) and String(after_removal.name) == String(serving.name), "its line goes on without it, keeping its name")
	main._undo()
	await _settle()
	_check(not TransitNetwork.find_stop(region, middle_stop).is_empty() and TransitNetwork.find_line(region, edited_id).stop_ids == line_stops, "Undo puts the stop and the line back")
	# A two-stop line can't lose one: removing says why and keeps it.
	var pair: Array = line_stops.slice(0, 2)
	var short_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, pair.map(func(one) -> Vector2: return TransitNetwork.find_stop(region, int(one)).point), false, 10.0, [], pair)
	var short_line: Dictionary = TransitNetwork.add_line(region, short_plan.line, 0) if short_plan.ok else {}
	if not short_line.is_empty():
		tool.remove_stop(int(pair[0]))
		_check(not TransitNetwork.find_stop(region, int(pair[0])).is_empty() and "two stops" in tool.plan_error, "a stop a line can't do without stays, and the hint says why (%s)" % tool.plan_error)
		TransitNetwork.remove_line(region, int(short_line.id))
	# A stop no line uses simply goes.
	var lone: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, TransitNetwork.snap_stop(region, points[3], -1, TransitNetwork.BUS))
	if not lone.is_empty() and TransitNetwork.lines_at_stop(region, int(lone.id)).is_empty():
		tool.remove_stop(int(lone.id))
		_check(TransitNetwork.find_stop(region, int(lone.id)).is_empty(), "a stop no line uses is removed")
	_press_key(KEY_ESCAPE)
	_check(not tool.drawing and not tool.remove_button.button_pressed, "Escape stops removing")

	# Right of way: click a street, bend it off the streets, click a street;
	# Enter builds it on the region-edit worker, as roads are; Undo takes it
	# away; the Remove tool removes it.
	var ends: Array = WaysSmoke.shortcut(main.region, city_id)
	_check(not ends.is_empty(), "the town has a short cut for a right of way")
	if not ends.is_empty():
		tool._choose_mode(TransitNetwork.TRAM)
		tool.way_button.button_pressed = true
		_check(tool.drawing and tool.task == tool.WAY, "the Right of way tile starts drawing one")
		var bend: Vector2 = (Vector2(ends[0]) + Vector2(ends[1])) * 0.5
		main.map_view.transit_point_added.emit(Vector2(ends[0]) + Vector2(0.002, 0.0).rotated((Vector2(ends[1]) - Vector2(ends[0])).angle() + PI * 0.5))
		_check(tool.way_clicks.size() == 1 and Vector2(tool.way_clicks[0]).distance_to(ends[0]) < 0.003, "a click on a street starts it there, on the street's middle")
		main.map_view.transit_hovered.emit(bend)
		_check(main.map_view.transit_ghost_path.size() >= 2, "the way so far runs on to the pointer")
		main.map_view.transit_point_added.emit(bend)
		_check(tool.way_clicks.size() == 2 and not tool.way_done or Streets.snap(Streets.graph(main.region, city_id), bend, tool.WAY_JOIN_KM).size() > 0, "a click off the streets bends it")
		if not tool.way_done:
			main.map_view.transit_point_added.emit(ends[1])
		_check(tool.way_done and tool.way_plan.get("ok", false) and tool.build_button.visible, "a click on a street ends it, and it is priced (%s)" % tool.plan_error)
		_check("Cost $" in tool.preview_label.text, "the panel says what it costs")
		var ways_before: int = main.region.transitways.size()
		main.region.jurisdictions[city_area].treasury = 1.0e9
		_press_key(KEY_ENTER)
		var deadline: int = Time.get_ticks_msec() + 120000
		while main.region.transitways.size() == ways_before and Time.get_ticks_msec() < deadline:
			await process_frame
		await _settle()
		_check(main.region.transitways.size() == ways_before + 1, "Enter builds it (%s)" % tool.plan_error)
		_check(tool.way_clicks.is_empty() and not tool.way_sent and "Built:" in tool.hint_label.text, "the tool is ready for the next, saying what was built (%s)" % tool.hint_label.text)
		await _capture(main, "transit_right_of_way")
		main._undo()
		deadline = Time.get_ticks_msec() + 120000
		while main.region.transitways.size() != ways_before and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(main.region.transitways.size() == ways_before, "Undo takes it away again")
		# Built again, then removed with the Remove tool.
		main.region.jurisdictions[city_area].treasury = 1.0e9
		main.edit_region({"kind": "transitway", "mode": TransitNetwork.TRAM, "points": Ways.path_for(TransitNetwork.TRAM, ends), "city_id": city_id, "day_key": main._current_day_key()})
		deadline = Time.get_ticks_msec() + 120000
		while main.region.transitways.size() == ways_before and Time.get_ticks_msec() < deadline:
			await process_frame
		await _settle()
		tool.start_removing()
		main.map_view.transit_point_added.emit(Ways._point_at(main.region.transitways[-1].points, Ways.length_km(main.region.transitways[-1].points) * 0.5))
		deadline = Time.get_ticks_msec() + 120000
		while main.region.transitways.size() != ways_before and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(main.region.transitways.size() == ways_before, "the Remove tool removes a right of way no line uses (%s)" % tool.plan_error)
		tool.cancel()
	if failures == 0:
		print("Transit UI smoke checks passed.")
	quit(1 if failures > 0 else 0)


static func _path_point(path: PackedVector2Array, station: float) -> Vector2:
	var along := 0.0
	for index in range(1, path.size()):
		var step: float = path[index - 1].distance_to(path[index])
		if along + step >= station:
			return path[index - 1].lerp(path[index], (station - along) / maxf(step, 0.000001))
		along += step
	return path[path.size() - 1]


func _mouse_move(view: Control, at: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = at
	motion.global_position = at
	motion.relative = Vector2(3.0, 9.0)
	view._gui_input(motion)


func _mouse_button(view: Control, at: Vector2, pressed: bool) -> void:
	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_LEFT
	button.pressed = pressed
	button.position = at
	button.global_position = at
	view._gui_input(button)


func _press_key(keycode: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.pressed = true
	root.push_input(event)


## Some frames, then until the camera flight (0.35 s) has landed: frames are
## fast enough that 30 of them can end mid-flight.
func _settle() -> void:
	for step in range(30):
		await process_frame
	var map = game.map_view if game != null else null
	var deadline: int = Time.get_ticks_msec() + 3000
	while map != null and map.camera_tween != null and map.camera_tween.is_running() and Time.get_ticks_msec() < deadline:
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
