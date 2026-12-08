extends VBoxContainer
## The Transit drawer: draw a line stop by stop, see its predicted effect before
## building, then manage frequency or remove it from the line list.
##
## Controls: click the map to add stops; Backspace removes the last stop; Enter
## or "Build line" builds; Escape cancels. "Loop" closes the line into a circle.
## Bus stops go on any street, tram stops on arterials and collectors (tracks are
## laid where none run yet), metro stations anywhere, joined by tunnel or viaduct:
## each leg takes the construction chosen when its end station is placed.

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")


## main.gd: provides region, flow_profile, map_view, undo, _current_day_key() and edit gating.
var host
var drawing := false
var mode: String = TransitNetwork.BUS
var points: Array = []
## Metro: construction of the leg arriving at points[i + 1].
var segments: Array = []
var construction: String = TransitNetwork.TUNNEL
var planned: Dictionary = {}
var preview: Dictionary = {}
var plan_error := ""
## The city the line being drawn belongs to (set by its first stop).
var line_city := -1

var mode_buttons: Dictionary = {}
var construction_row: HBoxContainer
var construction_buttons: Dictionary = {}
var draw_button: Button
var loop_toggle: CheckBox
var headway_input: SpinBox
var hint_label: Label
var preview_label: RichTextLabel
var build_button: Button
var cancel_button: Button
var lines_box: VBoxContainer


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	var modes := HBoxContainer.new()
	modes.add_theme_constant_override("separation", 6)
	add_child(modes)
	for mode_name in [TransitNetwork.BUS, TransitNetwork.TRAM, TransitNetwork.METRO]:
		var button := Button.new()
		button.text = mode_name
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.button_pressed = mode_name == mode
		button.tooltip_text = MODE_TIPS[mode_name]
		button.pressed.connect(_choose_mode.bind(mode_name))
		modes.add_child(button)
		mode_buttons[mode_name] = button
	construction_row = HBoxContainer.new()
	construction_row.add_theme_constant_override("separation", 6)
	add_child(construction_row)
	var build_as := Label.new()
	build_as.text = "Next leg"
	build_as.add_theme_color_override("font_color", GameHUD.MUTED)
	construction_row.add_child(build_as)
	for kind in [TransitNetwork.TUNNEL, TransitNetwork.ELEVATED]:
		var kind_button := Button.new()
		kind_button.text = "Tunnel" if kind == TransitNetwork.TUNNEL else "Viaduct"
		kind_button.toggle_mode = true
		kind_button.focus_mode = Control.FOCUS_NONE
		kind_button.button_pressed = kind == construction
		kind_button.tooltip_text = "$%s per km, $%s per station" % [_count(TransitNetwork.METRO_BUILD[kind].km_cost), _count(TransitNetwork.METRO_BUILD[kind].stop_cost)]
		kind_button.pressed.connect(_choose_construction.bind(kind))
		construction_row.add_child(kind_button)
		construction_buttons[kind] = kind_button
	draw_button = Button.new()
	draw_button.text = "New line"
	draw_button.toggle_mode = true
	draw_button.focus_mode = Control.FOCUS_NONE
	draw_button.tooltip_text = "Click the map to place stops"
	draw_button.toggled.connect(func(on: bool): start() if on else cancel())
	add_child(draw_button)
	var options := HBoxContainer.new()
	options.add_theme_constant_override("separation", 8)
	add_child(options)
	loop_toggle = CheckBox.new()
	loop_toggle.text = "Loop"
	loop_toggle.focus_mode = Control.FOCUS_NONE
	loop_toggle.tooltip_text = "Close the line into a circle"
	loop_toggle.toggled.connect(func(_on: bool): _replan())
	options.add_child(loop_toggle)
	var every := Label.new()
	every.text = "Every"
	every.add_theme_color_override("font_color", GameHUD.MUTED)
	options.add_child(every)
	headway_input = SpinBox.new()
	headway_input.min_value = 2
	headway_input.max_value = 60
	headway_input.step = 1
	headway_input.value = TransitNetwork.DEFAULT_HEADWAY_MIN
	headway_input.suffix = "min"
	headway_input.tooltip_text = "Time between vehicles"
	headway_input.value_changed.connect(func(_value: float): _replan())
	options.add_child(headway_input)
	hint_label = Label.new()
	hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint_label.add_theme_color_override("font_color", GameHUD.MUTED)
	hint_label.add_theme_font_size_override("font_size", 13)
	add_child(hint_label)
	preview_label = RichTextLabel.new()
	preview_label.bbcode_enabled = true
	preview_label.fit_content = true
	preview_label.scroll_active = false
	preview_label.custom_minimum_size.x = 300
	add_child(preview_label)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 6)
	add_child(actions)
	build_button = Button.new()
	build_button.text = "Build line"
	build_button.focus_mode = Control.FOCUS_NONE
	build_button.pressed.connect(build)
	actions.add_child(build_button)
	cancel_button = Button.new()
	cancel_button.text = "Cancel"
	cancel_button.focus_mode = Control.FOCUS_NONE
	cancel_button.pressed.connect(cancel)
	actions.add_child(cancel_button)
	add_child(HSeparator.new())
	var heading := Label.new()
	heading.text = "LINES"
	heading.add_theme_font_size_override("font_size", 12)
	heading.add_theme_color_override("font_color", GameHUD.ACCENT)
	add_child(heading)
	lines_box = VBoxContainer.new()
	lines_box.add_theme_constant_override("separation", 6)
	add_child(lines_box)
	_refresh_controls()


const MODE_TIPS = {
	TransitNetwork.BUS: "Bus: cheap, stops on any street; slows in traffic",
	TransitNetwork.TRAM: "Tram: more seats and speed; lays tracks on arterials and collectors",
	TransitNetwork.METRO: "Metro: fast and unaffected by traffic; tunnels or viaducts, may cross into neighboring cities",
}


func _choose_mode(mode_name: String) -> void:
	mode = mode_name
	for key in mode_buttons:
		mode_buttons[key].set_pressed_no_signal(key == mode)
	# Stops already placed are re-snapped for the new mode's streets.
	if mode != TransitNetwork.METRO and not points.is_empty():
		line_city = TransitNetwork.Streets.city_at(host.region, points[0])
	_replan()


## Metro: build the next leg (to the next station placed) in a tunnel or on a viaduct.
func _choose_construction(kind: String) -> void:
	construction = kind
	for key in construction_buttons:
		construction_buttons[key].set_pressed_no_signal(key == construction)
	_refresh_controls()


func start() -> void:
	drawing = true
	line_city = -1
	points.clear()
	segments.clear()
	planned = {}
	preview = {}
	plan_error = ""
	draw_button.set_pressed_no_signal(true)
	_sync_map()
	_refresh_controls()


func cancel() -> void:
	drawing = false
	line_city = -1
	points.clear()
	segments.clear()
	planned = {}
	preview = {}
	plan_error = ""
	draw_button.set_pressed_no_signal(false)
	_sync_map()
	_refresh_controls()


## A click on the map: the stop snaps to the nearest street (any street,
## local ones included) of the line's city.
func add_point(world: Vector2) -> void:
	if not drawing or host.region == null:
		return
	var stop: Dictionary = TransitNetwork.snap_stop(host.region, world, line_city, mode)
	if stop.is_empty():
		var streets: String = "an arterial or collector" if mode == TransitNetwork.TRAM else "a street"
		plan_error = "Place stops on %s in %s." % [streets, _city_name(line_city)] if line_city >= 0 and mode != TransitNetwork.METRO else "Place stops on %s in a city." % streets
		_refresh_controls()
		return
	if line_city < 0:
		line_city = int(stop.city_id)
	if not points.is_empty():
		segments.append(construction)
	points.append(stop.point)
	_replan()


## The pointer moved while drawing: show where a stop would go.
func hover(world: Vector2) -> void:
	if not drawing or host.region == null:
		return
	var stop: Dictionary = TransitNetwork.snap_stop(host.region, world, line_city, mode)
	host.map_view.transit_hover_point = stop.point if not stop.is_empty() else Vector2(NAN, NAN)
	host.map_view.queue_redraw()


func _city_name(city_id: int) -> String:
	return host.region.jurisdictions[host.region.city_jurisdiction_ids[city_id]].name


func remove_last_point() -> void:
	if drawing and not points.is_empty():
		points.pop_back()
		if not segments.is_empty():
			segments.pop_back()
		if points.is_empty():
			line_city = -1
		_replan()


## Recompute the draft line and its predicted effect on the city's trips.
func _replan() -> void:
	planned = {}
	preview = {}
	plan_error = ""
	if drawing and points.size() >= 2 and host.region != null:
		var result: Dictionary = TransitNetwork.plan_line(host.region, mode, points, loop_toggle.button_pressed, headway_input.value, segments)
		if result.ok:
			planned = result.line
			preview = predict(host.region, host.flow_profile, planned)
		else:
			plan_error = result.reason
	_sync_map()
	_refresh_controls()


## Trips in the line's city with and without it, on today's travel demand.
static func predict(region, flow_profile, line: Dictionary) -> Dictionary:
	var draft: Dictionary = line.duplicate(true)
	draft.id = region.next_transit_line_id
	var city: Array = TransitNetwork.line_cities(draft)
	var with_lines: Array = region.transit_lines.duplicate()
	with_lines.append(draft)
	var after_service = TransitNetwork.service(region, with_lines)
	# The neighborhoods within walking distance of the new line's stops.
	var focus: Dictionary = {}
	for neighborhood_id in after_service.access[after_service.lines.size() - 1]:
		focus[neighborhood_id] = true
	var before_choices: Dictionary = TripChoices.daily(region, flow_profile, TransitNetwork.service(region), city, focus)
	var before: Dictionary = TripChoices.totals(region, before_choices, city)
	var after_choices: Dictionary = TripChoices.daily(region, flow_profile, after_service, city, focus)
	var after: Dictionary = TripChoices.totals(region, after_choices, city)
	var served: Array = focus.keys()
	return {
		"before": before, "after": after,
		"served": served,
		"line_trips": before_choices.focus_modes.x + before_choices.focus_modes.y + before_choices.focus_modes.z,
		"line_before": _shares(before_choices.focus_modes),
		"line_after": _shares(after_choices.focus_modes),
		"riders": float(after_choices.line_riders.get(int(draft.id), 0.0)),
		"car_trips_delta": after.car_trips - before.car_trips,
		"transit_trips_delta": after.transit_trips - before.transit_trips,
		"commute_delta": after.commute_minutes - before.commute_minutes,
		"build_cost": TransitNetwork.build_cost(draft),
		"daily_cost": TransitNetwork.daily_operating_cost(draft, region),
		"vehicles": TransitNetwork.vehicles(draft, region),
		"speed": TransitNetwork.line_speed(region, draft),
		"capacity": TransitNetwork.daily_capacity(draft),
	}


static func _shares(modes: Vector3) -> Vector3:
	var total: float = modes.x + modes.y + modes.z
	return modes / total if total > 0.0 else Vector3.ZERO


func build() -> bool:
	if planned.is_empty() or host.region == null:
		return false
	var line: Dictionary = planned.duplicate(true)
	host.edit_transit(func() -> void:
		var stored: Dictionary = TransitNetwork.add_line(host.region, line, host._current_day_key())
		var line_id: int = int(stored.id)
		var refund: float = 0.0 if host.region.dev_mode else TransitNetwork.build_cost(stored)
		var city_area_id: int = host.region.city_jurisdiction_ids[stored.city_id]
		host.record_transit_undo("Build %s" % stored.name, func() -> void:
			TransitNetwork.remove_line(host.region, line_id)
			host.region.jurisdictions[city_area_id].treasury += refund)
	)
	cancel()
	return true


func remove_line(line_id: int) -> void:
	var line: Dictionary = TransitNetwork.find_line(host.region, line_id)
	if line.is_empty():
		return
	var restored: Dictionary = line.duplicate(true)
	host.edit_transit(func() -> void:
		TransitNetwork.remove_line(host.region, line_id)
		host.record_transit_undo("Remove %s" % restored.name, func() -> void:
			host.region.transit_lines.append(restored.duplicate(true))
			host.region.transit_revision += 1)
	)


func set_headway(line_id: int, minutes: float) -> void:
	var line: Dictionary = TransitNetwork.find_line(host.region, line_id)
	if line.is_empty() or is_equal_approx(float(line.headway_min), minutes):
		return
	var old: float = float(line.headway_min)
	host.edit_transit(func() -> void:
		TransitNetwork.set_headway(host.region, line_id, minutes)
		host.record_transit_undo("Change %s frequency" % line.name, func() -> void:
			TransitNetwork.set_headway(host.region, line_id, old))
	)


func _sync_map() -> void:
	if host == null or host.map_view == null:
		return
	host.map_view.transit_drawing = drawing
	host.map_view.transit_draft_points = PackedVector2Array(points)
	host.map_view.transit_draft_line = planned
	if not drawing:
		host.map_view.transit_hover_point = Vector2(NAN, NAN)
	host.map_view.queue_redraw()


func _refresh_controls() -> void:
	if build_button == null:
		return
	build_button.visible = drawing
	cancel_button.visible = drawing
	build_button.disabled = planned.is_empty()
	loop_toggle.disabled = not drawing
	construction_row.visible = mode == TransitNetwork.METRO
	if not drawing:
		hint_label.text = "Metro lines may cross into neighboring cities; bus and tram lines stay within one. Press New line, then click the map to place stops." if mode == TransitNetwork.METRO else "%s lines run within a city. Press New line, then click the map to place stops." % mode
	elif not plan_error.is_empty():
		hint_label.text = plan_error
	elif points.size() < 2:
		hint_label.text = "Click %s to place stops (%d so far); they snap to the nearest one. Backspace removes the last one; Escape cancels." % ["an arterial or collector" if mode == TransitNetwork.TRAM else "a street", points.size()]
	else:
		hint_label.text = "%d stops • %.1f km. Keep clicking to extend it; Enter or a double-click builds it." % [planned.stop_points.size(), planned.length_km]
	preview_label.text = _preview_text()
	preview_label.visible = not preview.is_empty()
	refresh_lines()


func _preview_text() -> String:
	if preview.is_empty():
		return ""
	var warning: String = ""
	if preview.riders > preview.capacity * 0.8:
		warning = "\n[color=#c0503f]Crowded: run it more often.[/color]"
	return "[b]If built[/b] (today's trips)\n%s riders a day • %d vehicles at %d km/h%s\nTrips between its %d neighborhoods: transit %d%% → [b]%d%%[/b], car %d%% → %d%%\n%s: car trips %s • transit trips %s • commute %s\n%sCost $%s now, $%s a day to run%s" % [
		_count(preview.riders), preview.vehicles, roundi(preview.speed),
		" (slowed by traffic)" if preview.speed < TransitNetwork.MODES[planned.mode].speed_kmh - 0.5 else "",
		preview.served.size(),
		roundi(preview.line_before.y * 100.0), roundi(preview.line_after.y * 100.0),
		roundi(preview.line_before.x * 100.0), roundi(preview.line_after.x * 100.0),
		host.region.jurisdictions[host.region.city_jurisdiction_ids[planned.city_id]].name,
		_signed(preview.car_trips_delta), _signed(preview.transit_trips_delta),
		_signed_minutes(preview.commute_delta),
		_construction_text(planned),
		_count(preview.build_cost), _count(preview.daily_cost), warning]


static func _construction_text(line: Dictionary) -> String:
	if line.mode == TransitNetwork.TRAM:
		var shared: float = maxf(0.0, float(line.length_km) - float(line.get("track_km", 0.0)))
		return "Lays %.1f km of new track%s\n" % [float(line.get("track_km", 0.0)), " (%.1f km shared with other trams)" % shared if shared > 0.05 else ""]
	if line.mode == TransitNetwork.METRO and line.has("segments"):
		var split: Dictionary = TransitNetwork.metro_cost(line)
		var parts: Array = []
		if split.tunnel_km > 0.0:
			parts.append("%.1f km tunnel" % split.tunnel_km)
		if split.elevated_km > 0.0:
			parts.append("%.1f km viaduct" % split.elevated_km)
		return "%s\n" % " + ".join(parts)
	return ""


func refresh_lines() -> void:
	if lines_box == null:
		return
	for child in lines_box.get_children():
		lines_box.remove_child(child)
		child.queue_free()
	if host == null or host.region == null or host.region.transit_lines.is_empty():
		var empty := Label.new()
		empty.text = "No lines yet."
		empty.add_theme_color_override("font_color", GameHUD.MUTED)
		lines_box.add_child(empty)
		return
	for line in host.region.transit_lines:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		var swatch := ColorRect.new()
		swatch.color = Color(String(line.color))
		swatch.custom_minimum_size = Vector2(10, 22)
		row.add_child(swatch)
		var label := Label.new()
		var riders: float = float(host.region.transit_riders.get(int(line.id), -1.0))
		label.text = "%s • %s" % [line.name, "%s riders/day" % _count(riders) if riders >= 0.0 else "opens today"]
		label.tooltip_text = "%s • %d stops • %.1f km • %d vehicles at %d km/h • $%s a day" % [line.mode, line.stop_points.size(), line.length_km, TransitNetwork.vehicles(line, host.region), roundi(TransitNetwork.line_speed(host.region, line)), _count(TransitNetwork.daily_operating_cost(line, host.region))]
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(label)
		var headway := SpinBox.new()
		headway.min_value = 2
		headway.max_value = 60
		headway.value = float(line.headway_min)
		headway.suffix = "min"
		headway.tooltip_text = "Time between vehicles"
		var line_id: int = int(line.id)
		headway.value_changed.connect(func(value: float): set_headway(line_id, value))
		row.add_child(headway)
		var remove := Button.new()
		remove.text = "×"
		remove.tooltip_text = "Remove line"
		remove.focus_mode = Control.FOCUS_NONE
		remove.pressed.connect(remove_line.bind(line_id))
		row.add_child(remove)
		lines_box.add_child(row)


static func _count(value: float) -> String:
	if absf(value) >= 1000000.0:
		return "%.1fM" % (value / 1000000.0)
	if absf(value) >= 10000.0:
		return "%.0fk" % (value / 1000.0)
	return "%d" % roundi(value)


static func _signed(value: float) -> String:
	return ("+" if value >= 0.0 else "−") + _count(absf(value))


static func _signed_minutes(value: float) -> String:
	return ("+" if value >= 0.0 else "−") + "%.1f min" % absf(value)
