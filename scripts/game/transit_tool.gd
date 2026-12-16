extends VBoxContainer
## The Transit drawer, in two steps like a real network: place stops, then
## connect them into lines.
##
## Place stops: click a street to put a stop there (bus stops on any street, tram
## stops on arterials and collectors, metro stations anywhere, underground or
## elevated). Clicking an existing stop selects it, to rename or remove it.
## Stops go on the side of the street clicked; the far side can have its own.
## New line: click stops of the chosen mode in order (all of them show as
## circles, and the pointer snaps to the nearest), or a street away from them
## to place a new stop there and take it; the way from the last stop to the
## pointer shows as it moves. Clicking the first stop again closes the loop. A loop may turn back at a stop (a terminus at the end
## of a street): it runs on a little past the stop and reverses, a tram over a
## crossover onto the other track. Each metro leg is built as tunnel or viaduct,
## whichever is chosen when its end station is clicked. The preview shows the
## line's effect before building. Backspace takes back the last click; Enter or a
## double-click builds; Escape cancels.

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const FlowTrace = preload("res://scripts/game/flow_trace.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")

const STOPS = "stops"
const LINE = "line"
const PICK_PIXELS = 16.0
## Drawing a line, stops are picked (and the marker snaps to them) from this
## much further away.
const LINE_PICK_SCALE = 1.6
## A stop clicked too near a junction for its platform slides along the
## street up to this far (m) to where it fits.
const SLIDE_M = 40.0
## The way to the pointer is routed again when it moves this far (km).
const GHOST_STEP_KM = 0.005

## main.gd: provides region, flow_profile, map_view, undo, _current_day_key(),
## transit_pick_km() and edit gating.
var host
## STOPS, LINE or "" (main routes map clicks here while one is active).
var task := ""
var drawing := false
var mode: String = TransitNetwork.BUS
## Line being drawn: the stops clicked so far, their positions, and per metro leg
## the construction of the leg arriving at stop_ids[i + 1].
var stop_ids: Array = []
var points: Array = []
var segments: Array = []
var loop := false
## Metro: tunnel/underground or elevated, for the next leg or station.
var construction: String = TransitNetwork.TUNNEL
var planned: Dictionary = {}
var preview: Dictionary = {}
var plan_error := ""
var selected_stop := -1
var ghost_key: Variant = null # what transit_ghost_path was routed for

var mode_buttons: Dictionary = {}
var construction_row: HBoxContainer
var construction_label: Label
var construction_buttons: Dictionary = {}
var stops_button: Button
var draw_button: Button
var headway_input: SpinBox
var hint_label: Label
var preview_label: RichTextLabel
var stop_box: HBoxContainer
var stop_label: Label
var remove_stop_button: Button
var build_button: Button
var cancel_button: Button
var lines_box: VBoxContainer

const MODE_TIPS = {
	TransitNetwork.BUS: "Bus: cheap, stops on any street; slows in traffic",
	TransitNetwork.TRAM: "Tram: more seats and speed; lays tracks on arterials and collectors",
	TransitNetwork.METRO: "Metro: fast and unaffected by traffic; tunnels or viaducts, may cross into neighboring cities",
}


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
	var tasks := HBoxContainer.new()
	tasks.add_theme_constant_override("separation", 6)
	add_child(tasks)
	stops_button = Button.new()
	stops_button.text = "Place stops"
	stops_button.toggle_mode = true
	stops_button.focus_mode = Control.FOCUS_NONE
	stops_button.tooltip_text = "Click streets to place stops; click a stop to select it"
	stops_button.toggled.connect(func(on: bool): start_stops() if on else cancel())
	tasks.add_child(stops_button)
	draw_button = Button.new()
	draw_button.text = "New line"
	draw_button.toggle_mode = true
	draw_button.focus_mode = Control.FOCUS_NONE
	draw_button.tooltip_text = "Click stops in order (a street with no stop gets a new one); click the first one again to close a loop"
	draw_button.toggled.connect(func(on: bool): start() if on else cancel())
	tasks.add_child(draw_button)
	construction_row = HBoxContainer.new()
	construction_row.add_theme_constant_override("separation", 6)
	add_child(construction_row)
	construction_label = Label.new()
	construction_label.add_theme_color_override("font_color", GameHUD.MUTED)
	construction_row.add_child(construction_label)
	for kind in [TransitNetwork.TUNNEL, TransitNetwork.ELEVATED]:
		var kind_button := Button.new()
		kind_button.toggle_mode = true
		kind_button.focus_mode = Control.FOCUS_NONE
		kind_button.button_pressed = kind == construction
		kind_button.pressed.connect(_choose_construction.bind(kind))
		construction_row.add_child(kind_button)
		construction_buttons[kind] = kind_button
	var options := HBoxContainer.new()
	options.add_theme_constant_override("separation", 8)
	add_child(options)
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
	headway_input.tooltip_text = "Time between vehicles on the new line"
	headway_input.value_changed.connect(func(_value: float): _replan())
	options.add_child(headway_input)
	hint_label = Label.new()
	hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint_label.add_theme_color_override("font_color", GameHUD.MUTED)
	hint_label.add_theme_font_size_override("font_size", 13)
	add_child(hint_label)
	stop_box = HBoxContainer.new()
	stop_box.add_theme_constant_override("separation", 6)
	add_child(stop_box)
	stop_label = Label.new()
	stop_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stop_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	stop_box.add_child(stop_label)
	remove_stop_button = Button.new()
	remove_stop_button.text = "Remove stop"
	remove_stop_button.focus_mode = Control.FOCUS_NONE
	remove_stop_button.pressed.connect(func(): remove_stop(selected_stop))
	stop_box.add_child(remove_stop_button)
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


func _choose_mode(mode_name: String) -> void:
	if mode_name == mode:
		mode_buttons[mode].set_pressed_no_signal(true)
		return
	mode = mode_name
	for key in mode_buttons:
		mode_buttons[key].set_pressed_no_signal(key == mode)
	# A line connects stops of one mode: start it over.
	_clear_line()
	_replan()


## Metro: the next leg (line) or station (stops) underground or elevated.
func _choose_construction(kind: String) -> void:
	construction = kind
	for key in construction_buttons:
		construction_buttons[key].set_pressed_no_signal(key == construction)
	_refresh_controls()


func start_stops() -> void:
	_begin(STOPS)


func start() -> void:
	_begin(LINE)


func _begin(new_task: String) -> void:
	task = new_task
	drawing = true
	selected_stop = -1
	_clear_line()
	stops_button.set_pressed_no_signal(task == STOPS)
	draw_button.set_pressed_no_signal(task == LINE)
	_replan()


func cancel() -> void:
	task = ""
	drawing = false
	selected_stop = -1
	_clear_line()
	stops_button.set_pressed_no_signal(false)
	draw_button.set_pressed_no_signal(false)
	_replan()


func _clear_line() -> void:
	stop_ids.clear()
	points.clear()
	segments.clear()
	loop = false
	planned = {}
	preview = {}
	plan_error = ""


func _pick_km() -> float:
	return PICK_PIXELS * _px_km()


## Kilometres per screen pixel where the pointer is.
func _px_km() -> float:
	return host.transit_pick_km() if host.has_method("transit_pick_km") else 0.002


## Where a click would put a stop, and the direction its vehicles would travel
## (the side of the street clicked); metro stations have no side.
func _snapped_side(world: Vector2) -> Array:
	var snapped: Dictionary = TransitNetwork.snap_stop(host.region, world, -1, mode)
	var travel: Vector2 = Vector2.ZERO if snapped.is_empty() or mode == TransitNetwork.METRO else TransitNetwork.travel_vector(snapped)
	return [snapped, travel]


## A click on the map (2D or 3D).
func add_point(world: Vector2) -> void:
	if not drawing or host.region == null:
		return
	if task == STOPS:
		_click_stops(world)
	else:
		_click_line(world)


func _click_stops(world: Vector2) -> void:
	plan_error = ""
	# Only stops of the chosen mode are picked, so a tram stop can go beside a
	# bus stop; and only on the side clicked, so the far side of a street can
	# have its own stop.
	var side: Array = _snapped_side(world)
	var existing: int = TransitNetwork.stop_near(host.region, world, _pick_km(), mode, _px_km(), side[1])
	if existing >= 0:
		selected_stop = existing
		_refresh_controls()
		return
	selected_stop = -1
	var fitted: Dictionary = _placeable(side)
	if fitted.is_empty():
		_refresh_controls()
		return
	place_stop(fitted)


## Where a new stop would go for a click (`side` as _snapped_side gives it):
## the snapped place, slid along the street to where its platform fits;
## {} (with plan_error saying why) where none may go.
func _placeable(side: Array) -> Dictionary:
	var snapped: Dictionary = side[0]
	if snapped.is_empty():
		plan_error = "Place %s on %s in a city." % [_stop_word(true), "an arterial or collector" if mode == TransitNetwork.TRAM else "a street"]
		return {}
	var fitted: Dictionary = fit_stop(host.region, mode, snapped)
	if fitted.is_empty():
		plan_error = platform_fit(host.region, mode, snapped)
		return {}
	var close: int = TransitNetwork.stop_near(host.region, fitted.point, TransitNetwork.MODES[mode].min_gap_km * 0.5, mode, 0.0, side[1])
	if close >= 0:
		plan_error = "Too close to %s." % TransitNetwork.find_stop(host.region, close).name
		return {}
	return fitted


## The placed stop of the chosen mode at a fitted place (just placed), or -1.
func _stop_at(fitted: Dictionary) -> int:
	for index in range(host.region.transit_stops.size() - 1, -1, -1):
		var stop: Dictionary = host.region.transit_stops[index]
		if String(stop.mode) == mode and stop.point.distance_to(fitted.point) < 0.0005 and TransitNetwork.travel_vector(stop).dot(TransitNetwork.travel_vector(fitted)) > 0.0:
			return int(stop.id)
	return -1


## Why a bus or tram platform does not fit where a stop was snapped (its
## bulb or island and their tapers run into a junction), or "".
static func platform_fit(region, stop_mode: String, snapped: Dictionary) -> String:
	if not StopSites.PLATFORM_M.has(stop_mode):
		return ""
	var road_class: String = String(snapped.get("road_class", "Local"))
	var lanes: int = StopSites.lanes_at(region, snapped.point, road_class)
	var needed: float = StopSites.room_needed_km(stop_mode, road_class, lanes)
	if StopSites.junction_room_km(region, snapped) >= needed:
		return ""
	return "No room for the %s here: it needs %d m of street clear of junctions either side." % [_kind_word(StopSites.kind_for(stop_mode, road_class, lanes)), roundi(needed * 1000.0)]


## A snapped stop moved along its street, as little as it takes, to where
## its platform fits clear of junctions (platform_fit), on the same side; {}
## if there is no such place within SLIDE_M.
static func fit_stop(region, stop_mode: String, snapped: Dictionary) -> Dictionary:
	if platform_fit(region, stop_mode, snapped).is_empty():
		return snapped
	var heading := Vector2.from_angle(float(snapped.get("heading", 0.0)))
	var side := Vector2(-heading.y, heading.x) * float(snapped.get("side", 1))
	var step := 2.0
	while step <= SLIDE_M:
		for sign in [1.0, -1.0]:
			var moved: Dictionary = TransitNetwork.snap_stop(region, snapped.point + (heading * sign * step + side * 4.0) * 0.001, int(snapped.city_id), stop_mode)
			if not moved.is_empty() and TransitNetwork.travel_vector(moved).dot(TransitNetwork.travel_vector(snapped)) > 0.0 and String(moved.road_class) == String(snapped.road_class) and moved.point.distance_to(snapped.point) < (step + 3.0) * 0.001 and platform_fit(region, stop_mode, moved).is_empty():
				return moved
		step += 2.0
	return {}


static func _kind_word(kind: String) -> String:
	match kind:
		StopSites.BULB: return "platform bulb"
		StopSites.ISLAND: return "island platform"
	return "stop"


## Place a stop now (with undo).
func place_stop(snapped: Dictionary) -> void:
	var kind: String = construction
	var stop_mode: String = mode
	host.edit_transit(func() -> void:
		var stored: Dictionary = TransitNetwork.add_stop(host.region, stop_mode, snapped, kind)
		var stop_id: int = int(stored.id)
		var refund: float = 0.0 if host.region.dev_mode else TransitNetwork.stop_cost(stop_mode, stored.construction)
		var city_area_id: int = host.region.city_jurisdiction_ids[stored.city_id]
		host.record_transit_undo("Place %s" % stored.name, func() -> void:
			if TransitNetwork.remove_stop(host.region, stop_id):
				host.region.jurisdictions[city_area_id].treasury += refund)
	)
	_refresh_controls()


func remove_stop(stop_id: int) -> void:
	var stop: Dictionary = TransitNetwork.find_stop(host.region, stop_id)
	if stop.is_empty() or not TransitNetwork.lines_at_stop(host.region, stop_id).is_empty():
		return
	var restored: Dictionary = stop.duplicate(true)
	host.edit_transit(func() -> void:
		TransitNetwork.remove_stop(host.region, stop_id)
		host.record_transit_undo("Remove %s" % restored.name, func() -> void:
			host.region.transit_stops.append(restored.duplicate(true))
			host.region.transit_revision += 1)
	)
	selected_stop = -1
	_refresh_controls()


func _click_line(world: Vector2) -> void:
	plan_error = ""
	if loop:
		plan_error = "The loop is closed. Enter builds it; Backspace opens it again."
		_refresh_controls()
		return
	var stop_id: int = TransitNetwork.stop_near(host.region, world, _pick_km() * LINE_PICK_SCALE, mode, _px_km())
	if stop_id < 0:
		# A street away from every stop: a new stop there, on the side clicked.
		var fitted: Dictionary = _placeable(_snapped_side(world))
		if fitted.is_empty():
			_refresh_controls()
			return
		place_stop(fitted)
		stop_id = _stop_at(fitted)
		if stop_id < 0:
			plan_error = "The city is busy; click again in a moment."
			_refresh_controls()
			return
	if not stop_ids.is_empty() and stop_id == stop_ids[stop_ids.size() - 1]:
		return
	if stop_ids.size() >= 2 and stop_id == stop_ids[0]:
		loop = true
		_replan()
		return
	if stop_ids.has(stop_id):
		plan_error = "The line already stops there; click the first stop to close the loop."
		_refresh_controls()
		return
	if not stop_ids.is_empty():
		segments.append(construction)
	stop_ids.append(stop_id)
	points.append(TransitNetwork.find_stop(host.region, stop_id).point)
	_replan()


## The pointer moved: show where a stop would go, or which stop a click
## picks; drawing a line, also the way it would take there from its last
## stop.
func hover(world: Vector2) -> void:
	if not drawing or host.region == null:
		return
	var at := Vector2(NAN, NAN)
	var travel := Vector2.ZERO
	var line_task: bool = task == LINE
	# Drawing a line the marker snaps to the nearest stop within reach.
	var existing: int = TransitNetwork.stop_near(host.region, world, _pick_km() * LINE_PICK_SCALE, mode, _px_km()) if line_task else -1
	# (A closed loop takes no more stops.)
	var side: Array = _snapped_side(world) if existing < 0 and not (line_task and loop) else [{}, Vector2.ZERO]
	if not line_task:
		existing = TransitNetwork.stop_near(host.region, world, _pick_km(), mode, _px_km(), side[1])
	var target := Vector2(NAN, NAN)
	if existing >= 0:
		var stop: Dictionary = TransitNetwork.find_stop(host.region, existing)
		at = TransitNetwork.stop_marker(stop, _px_km())
		target = stop.point
	elif not side[0].is_empty():
		# The marker sits on the side of the street under the pointer, with an
		# arrow for the direction its vehicles will travel: a click places a
		# stop there.
		at = side[0].point
		travel = side[1]
		target = side[0].point
	host.map_view.transit_hover_point = at
	host.map_view.transit_hover_travel = travel
	host.map_view.transit_hover_stop = existing
	_ghost_to(target if line_task and not loop and not points.is_empty() else Vector2(NAN, NAN))
	host.map_view.queue_redraw()


## The way the line would take from its last stop to `target` (km; NAN:
## none), routed again only when the target moves a few metres.
func _ghost_to(target: Vector2) -> void:
	var key: Variant = null if is_nan(target.x) else [points[points.size() - 1], (target / GHOST_STEP_KM).round(), mode]
	if key == ghost_key:
		return
	ghost_key = key
	host.map_view.transit_ghost_path = PackedVector2Array() if key == null else TransitNetwork.ghost_leg(host.region, mode, points[points.size() - 1], target)


func remove_last_point() -> void:
	if task != LINE:
		return
	if loop:
		loop = false
	elif not stop_ids.is_empty():
		stop_ids.pop_back()
		points.pop_back()
		if not segments.is_empty():
			segments.pop_back()
	_replan()


## Recompute the draft line and its predicted effect on the city's trips.
func _replan() -> void:
	planned = {}
	preview = {}
	if task == LINE and points.size() >= 2 and host != null and host.region != null:
		var result: Dictionary = TransitNetwork.plan_line(host.region, mode, points, loop, headway_input.value, segments, stop_ids)
		if result.ok:
			planned = result.line
			preview = predict(host.region, host.flow_profile, planned)
		else:
			plan_error = result.reason
	_sync_map()
	_refresh_controls()


func _stop_word(plural: bool) -> String:
	var word: String = {TransitNetwork.BUS: "bus stop", TransitNetwork.TRAM: "tram stop", TransitNetwork.METRO: "metro station"}[mode]
	return word + "s" if plural else word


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
	# Ready for the next line from the same stops.
	_clear_line()
	_replan()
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
	host.map_view.transit_task = task
	host.map_view.transit_mode = mode
	host.map_view.transit_draft_points = PackedVector2Array(points)
	host.map_view.transit_draft_stop_ids = stop_ids.duplicate()
	host.map_view.transit_draft_line = planned
	host.map_view.transit_selected_stop = selected_stop
	if not drawing or task != LINE or loop or points.is_empty() or (ghost_key != null and ghost_key[0] != points[points.size() - 1]):
		host.map_view.transit_ghost_path = PackedVector2Array()
		ghost_key = null
	if not drawing:
		host.map_view.transit_hover_point = Vector2(NAN, NAN)
		host.map_view.transit_hover_stop = -1
	host.map_view.queue_redraw()


func _refresh_controls() -> void:
	if build_button == null:
		return
	build_button.visible = task == LINE
	cancel_button.visible = drawing
	build_button.disabled = planned.is_empty()
	var metro: bool = mode == TransitNetwork.METRO
	construction_row.visible = metro and drawing
	construction_label.text = "New station" if task == STOPS else "Next leg"
	construction_buttons[TransitNetwork.TUNNEL].text = "Underground" if task == STOPS else "Tunnel"
	construction_buttons[TransitNetwork.ELEVATED].text = "Elevated" if task == STOPS else "Viaduct"
	for kind in construction_buttons:
		construction_buttons[kind].tooltip_text = ("$%s per station" % _count(TransitNetwork.METRO_BUILD[kind].stop_cost)) if task == STOPS else ("$%s per km" % _count(TransitNetwork.METRO_BUILD[kind].km_cost))
	var placed: int = 0
	if host != null and host.region != null:
		for stop in host.region.transit_stops:
			if stop.mode == mode:
				placed += 1
	if not plan_error.is_empty():
		hint_label.text = plan_error
	elif task == STOPS:
		hint_label.text = "Click %s to place %s ($%s each)%s; click a stop to select it. %d placed." % ["an arterial or collector" if mode == TransitNetwork.TRAM else "a street", _stop_word(true), _count(TransitNetwork.stop_cost(mode, construction)), "" if mode == TransitNetwork.METRO else " on the side you click (traffic keeps right; give a loop a stop on each side where it comes back the same way)", placed]
	elif task == LINE:
		if stop_ids.size() < 2:
			hint_label.text = "Click %s in order, or %s for a new one ($%s) on the side you click (%d so far). Backspace takes back the last; Escape cancels." % [_stop_word(true), "an arterial or collector" if mode == TransitNetwork.TRAM else "a street", _count(TransitNetwork.stop_cost(mode, construction)), stop_ids.size()]
		elif loop:
			hint_label.text = "Loop closed: %d stops • %.1f km. Enter or Build line builds it." % [stop_ids.size(), planned.get("length_km", 0.0)]
		else:
			hint_label.text = "%d stops • %.1f km. Keep clicking stops or streets, click the first stop to close the loop, or press Enter to build." % [stop_ids.size(), planned.get("length_km", 0.0)]
	else:
		hint_label.text = "New line: click stops or streets in order. Place stops lays out stops ahead.%s" % (" Metro lines may cross into neighboring cities." if metro else "")
	_refresh_stop_box()
	preview_label.text = _preview_text()
	preview_label.visible = not preview.is_empty()
	refresh_lines()


func _refresh_stop_box() -> void:
	var stop: Dictionary = TransitNetwork.find_stop(host.region, selected_stop) if host != null and host.region != null and selected_stop >= 0 else {}
	stop_box.visible = task == STOPS and not stop.is_empty()
	if stop.is_empty():
		return
	var serving: Array = TransitNetwork.lines_at_stop(host.region, selected_stop)
	var names: Array = []
	for line in serving:
		names.append(line.name)
	var built: String = stop.mode.to_lower()
	if StopSites.PLATFORM_M.has(String(stop.mode)):
		var road_class: String = String(stop.get("road_class", "Local"))
		built += ", " + _kind_word(StopSites.kind_for(stop.mode, road_class, StopSites.lanes_at(host.region, stop.point, road_class))).replace("stop", "kerbside stop")
	stop_label.text = "%s (%s)\n%s" % [stop.name, built, "Served by " + ", ".join(names) if not names.is_empty() else "No line stops here yet"]
	remove_stop_button.disabled = not serving.is_empty()
	remove_stop_button.tooltip_text = "Remove the lines that stop here first" if not serving.is_empty() else "Remove this stop"


func _preview_text() -> String:
	if preview.is_empty():
		return ""
	var warning: String = ""
	if preview.riders > preview.capacity * 0.8:
		warning = "\n[color=#c0503f]Crowded: run it more often.[/color]"
	return "[b]If built[/b] (today's trips)\n%s riders a day • %d vehicles at %d km/h%s\nTrips between its %d neighborhoods: transit %d%% → [b]%d%%[/b], car %d%% → %d%%\n%s: car trips %s • transit trips %s • commute %s\n%sCost $%s now, $%s a day to run%s" % [
		_count(preview.riders), preview.vehicles, roundi(preview.speed),
		" (slowed by traffic)" if TransitNetwork.MODES[planned.mode].congestion * (TransitNetwork.road_use(host.region, int(planned.city_id)) - TransitNetwork.CONGESTION_FREE_USE) > 0.03 else "",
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
	var trace: Dictionary = host.map_view.flow_trace if host.map_view != null else {}
	var traced_line: int = int(trace.get("line_id", -1)) if String(trace.get("kind", "")) == "line" else -1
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
		label.clip_text = true
		row.add_child(label)
		var line_id: int = int(line.id)
		var who := Button.new()
		who.text = "Riders"
		who.toggle_mode = true
		who.button_pressed = line_id == traced_line
		who.focus_mode = Control.FOCUS_NONE
		who.tooltip_text = "Show where this line's riders travel from and to"
		who.pressed.connect(func(): host.toggle_line_riders(line_id))
		row.add_child(who)
		var headway := SpinBox.new()
		headway.min_value = 2
		headway.max_value = 60
		headway.value = float(line.headway_min)
		headway.suffix = "min"
		headway.tooltip_text = "Time between vehicles"
		headway.value_changed.connect(func(value: float): set_headway(line_id, value))
		row.add_child(headway)
		var remove := Button.new()
		remove.text = "×"
		remove.tooltip_text = "Remove line"
		remove.focus_mode = Control.FOCUS_NONE
		remove.pressed.connect(remove_line.bind(line_id))
		row.add_child(remove)
		lines_box.add_child(row)
		if line_id == traced_line:
			var summary := RichTextLabel.new()
			summary.bbcode_enabled = true
			summary.fit_content = true
			summary.scroll_active = false
			summary.add_theme_font_size_override("normal_font_size", 12)
			summary.add_theme_font_size_override("bold_font_size", 12)
			summary.text = FlowTrace.summary_text(trace) if not trace.pairs.is_empty() else "No riders yet today."
			lines_box.add_child(summary)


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
