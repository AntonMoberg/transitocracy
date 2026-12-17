extends VBoxContainer
## The Transit drawer, in two steps like a real network: place stops, then
## connect them into lines.
##
## Place stops: click a street to put a stop there (bus and tram stops on any
## street, metro stations anywhere, underground or elevated). Clicking an existing stop selects it, to rename or remove it.
## Stops go on the side of the street clicked; the far side can have its own.
## New line: click stops of the chosen mode in order (all of them show as
## circles, and the pointer snaps to the nearest), or a street away from them
## to place a new stop there and take it; the way from the last stop to the
## pointer shows as it moves. Clicking the first stop again closes the loop and
## builds the line at once. A loop may turn back at a stop (a terminus at the end
## of a street): it runs on a little past the stop and reverses, a tram over a
## crossover onto the other track. Each metro leg is built as tunnel or viaduct,
## whichever is chosen when its end station is clicked. The preview shows the
## line's effect while it is drawn. A line left open runs back and forth: Build
## line, Enter or a double-click builds it. Backspace takes back the last
## click; Escape cancels.
##
## The line takes shape as it is drawn, and a built line is reshaped the same
## way (Edit in the list of lines): drag one of its stops onto another stop or
## street to move it there, drag a stretch of the line to add a stop on it, and
## right-click a stop (or its × in the strip) to take it out. The strip below
## the hint shows the line's stops in order, as on a transit map.

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const FlowTrace = preload("res://scripts/game/flow_trace.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")
const Transitways = preload("res://scripts/simulation/transitways.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")
const LineStrip = preload("res://scripts/ui/line_strip.gd")
const TransitGlyph = preload("res://scripts/ui/transit_glyph.gd")

const STOPS = "stops"
const LINE = "line"
const REMOVE = "remove"
const WAY = "way"
## Drawing a right of way: a click this near a street's centre line ends it
## there (or, the first, starts it there).
const WAY_JOIN_KM = 0.012
const PICK_PIXELS = 16.0
## A tool tile in the drawer.
const TILE = Vector2(64, 60)
## Drawing a line, stops are picked (and the marker snaps to them) from this
## much further away.
const LINE_PICK_SCALE = 1.6
## A stop clicked too near a junction for its platform slides along the
## street up to this far (m) to where it fits.
const SLIDE_M = 40.0
## A metro station's length: stations are at least this far apart (m).
const METRO_STATION_M = 120.0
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
## The built line being reshaped (-1: drawing a new one).
var editing_line_id := -1
## A drag under way: "stop" moves stop_ids[grab_index], "insert" adds a stop
## on the leg after it; "" none.
var grab_kind := ""
var grab_index := -1

var mode_buttons: Dictionary = {}
var construction_row: HBoxContainer
var construction_label: Label
var construction_buttons: Dictionary = {}
var stops_button: Button
var draw_button: Button
var remove_button: Button
var way_button: Button
## The right of way being drawn: its clicks (km), whether it has reached a
## street at its far end, what building it would take, and its city.
var way_clicks: Array = []
var way_done := false
var way_plan: Dictionary = {}
var way_city := -1
var way_sent := false # building it (RoadRebuild runs on a worker)
var headway_input: SpinBox
var options: HBoxContainer # the new line's frequency
var hint_label: Label
var preview_label: RichTextLabel
var strip: LineStrip
## What the tools show and set (the hint, the new line's frequency, the
## stop strip, the preview, the list of lines): main puts it in the HUD's side
## panel, the tools themselves in the toolbar drawer.
var info := VBoxContainer.new()
var stop_box: HBoxContainer
var stop_label: Label
var remove_stop_button: Button
var build_button: Button
var lines_box: VBoxContainer

const MODE_TIPS = {
	TransitNetwork.BUS: "Bus: cheap, stops on any street; slows in traffic",
	TransitNetwork.TRAM: "Tram: more seats and speed; lays tracks in the street",
	TransitNetwork.METRO: "Metro: fast and unaffected by traffic; tunnels or viaducts, may cross into neighboring cities",
}


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	info.add_theme_constant_override("separation", 8)
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var modes := HBoxContainer.new()
	modes.add_theme_constant_override("separation", 6)
	add_child(modes)
	var glyphs: Dictionary = {TransitNetwork.BUS: TransitGlyph.BUS, TransitNetwork.TRAM: TransitGlyph.TRAM, TransitNetwork.METRO: TransitGlyph.METRO}
	for mode_name in [TransitNetwork.BUS, TransitNetwork.TRAM, TransitNetwork.METRO]:
		var button := _icon_button(glyphs[mode_name], MODE_TIPS[mode_name])
		button.button_pressed = mode_name == mode
		button.pressed.connect(_choose_mode.bind(mode_name))
		modes.add_child(button)
		mode_buttons[mode_name] = button
	modes.add_child(VSeparator.new())
	var tasks := modes
	stops_button = _icon_button(TransitGlyph.STOP, "Place stops: click streets to place stops; click a stop to select it")
	stops_button.toggled.connect(func(on: bool): start_stops() if on else cancel())
	tasks.add_child(stops_button)
	draw_button = _icon_button(TransitGlyph.LINE, "New line: click stops in order (a street with no stop gets a new one); click the first one again to close a loop")
	draw_button.toggled.connect(func(on: bool): start() if on else cancel())
	tasks.add_child(draw_button)
	way_button = _icon_button(TransitGlyph.WAY, "Right of way: draw a busway or tramway of its own from a street to a street, across blocks; buildings in its way are cleared")
	way_button.toggled.connect(func(on: bool): start_way() if on else cancel())
	tasks.add_child(way_button)
	remove_button = _icon_button(TransitGlyph.REMOVE, "Remove: click a stop to remove it (lines that stop there go on without it), or a right of way no line uses")
	remove_button.toggled.connect(func(on: bool): start_removing() if on else cancel())
	tasks.add_child(remove_button)
	# Metro: how the next station or leg is built, on the same row.
	construction_row = HBoxContainer.new()
	construction_row.add_theme_constant_override("separation", 6)
	modes.add_child(construction_row)
	construction_row.add_child(VSeparator.new())
	construction_label = Label.new()
	construction_label.visible = false # named in the buttons' tooltips
	construction_row.add_child(construction_label)
	for kind in [TransitNetwork.TUNNEL, TransitNetwork.ELEVATED]:
		var kind_button := _icon_button(TransitGlyph.TUNNEL if kind == TransitNetwork.TUNNEL else TransitGlyph.VIADUCT, "")
		kind_button.button_pressed = kind == construction
		kind_button.pressed.connect(_choose_construction.bind(kind))
		construction_row.add_child(kind_button)
		construction_buttons[kind] = kind_button
	options = HBoxContainer.new()
	options.add_theme_constant_override("separation", 8)
	info.add_child(options)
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
	info.add_child(hint_label)
	strip = LineStrip.new()
	strip.visible = false
	strip.remove_requested.connect(func(index: int) -> void:
		_drop_from_draft(index)
		_replan())
	strip.hovered.connect(_strip_hovered)
	info.add_child(strip)
	stop_box = HBoxContainer.new()
	stop_box.add_theme_constant_override("separation", 6)
	info.add_child(stop_box)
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
	info.add_child(preview_label)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 6)
	info.add_child(actions)
	build_button = Button.new()
	build_button.text = "Build line"
	build_button.focus_mode = Control.FOCUS_NONE
	build_button.pressed.connect(build)
	actions.add_child(build_button)
	var separator := HSeparator.new()
	separator.name = "LinesSeparator"
	info.add_child(separator)
	var heading := Label.new()
	heading.text = "LINES"
	heading.add_theme_font_size_override("font_size", 12)
	heading.add_theme_color_override("font_color", GameHUD.ACCENT)
	info.add_child(heading)
	lines_box = VBoxContainer.new()
	lines_box.add_theme_constant_override("separation", 6)
	info.add_child(lines_box)
	_refresh_controls()


## A square toggle tile showing a TransitGlyph, as a city builder's tool
## palette; what it does is in its tooltip.
func _icon_button(kind: String, tip: String) -> Button:
	var button := Button.new()
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.tooltip_text = tip
	button.custom_minimum_size = TILE
	var glyph := TransitGlyph.new(kind)
	glyph.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	glyph.offset_left = 10
	glyph.offset_right = -10
	glyph.offset_top = 10
	glyph.offset_bottom = -10
	button.add_child(glyph)
	return button


func _choose_mode(mode_name: String) -> void:
	if mode_name == mode:
		mode_buttons[mode].set_pressed_no_signal(true)
		return
	mode = mode_name
	for key in mode_buttons:
		mode_buttons[key].set_pressed_no_signal(key == mode)
	# A line connects stops of one mode: start it over.
	_clear_line()
	way_button.disabled = mode == TransitNetwork.METRO
	if task == WAY and mode == TransitNetwork.METRO:
		cancel()
		return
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
	editing_line_id = -1
	_clear_line()
	stops_button.set_pressed_no_signal(task == STOPS)
	draw_button.set_pressed_no_signal(task == LINE)
	remove_button.set_pressed_no_signal(task == REMOVE)
	way_button.set_pressed_no_signal(task == WAY)
	_replan()


func cancel() -> void:
	task = ""
	drawing = false
	selected_stop = -1
	editing_line_id = -1
	_clear_line()
	stops_button.set_pressed_no_signal(false)
	draw_button.set_pressed_no_signal(false)
	remove_button.set_pressed_no_signal(false)
	way_button.set_pressed_no_signal(false)
	_replan()


func _clear_line() -> void:
	way_clicks.clear()
	way_done = false
	way_plan = {}
	way_city = -1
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
	elif task == REMOVE:
		var picked: int = TransitNetwork.stop_near(host.region, world, _pick_km(), mode, _px_km())
		var way_id: int = Transitways.near(host.region, world, maxf(_pick_km(), 0.006)) if picked < 0 else -1
		if picked >= 0:
			remove_stop(picked)
		elif way_id >= 0:
			remove_way(way_id)
		else:
			plan_error = "Click a %s stop or a right of way to remove it." % mode.to_lower()
			_refresh_controls()
	elif task == WAY:
		_click_way(world)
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
		plan_error = "Place %s on a street in a city." % _stop_word(true)
		return {}
	# Shift: exactly where clicked (fit_stop still keeps it off junctions).
	var fitted: Dictionary = fit_stop(host.region, mode, snapped, false) if _free() else line_up(host.region, mode, snapped)
	if fitted.is_empty():
		plan_error = platform_fit(host.region, mode, snapped)
		return {}
	var close: Dictionary = crowding(host.region, mode, fitted)
	if not close.is_empty():
		var away_m: int = roundi(close.point.distance_to(fitted.point) * 1000.0)
		plan_error = ("No room: station %s is %d m away." if mode == TransitNetwork.METRO else "No room: the platform of %s is there, %d m along.") % [close.name, away_m]
		return {}
	return fitted


## The stop of `stop_mode` a new one at `fitted` would run into, or {}: on
## the same street served the same way, where the two platforms (with their
## ends, StopSites.reach_m) would overlap; for metro, a station within a
## station's length. Stops may otherwise go as close as you like: across the
## street, round the corner or on the next street over they never clash.
static func crowding(region, stop_mode: String, fitted: Dictionary) -> Dictionary:
	var travel: Vector2 = TransitNetwork.travel_vector(fitted)
	var mine: float = 0.0
	if stop_mode != TransitNetwork.METRO:
		var road_class: String = String(fitted.get("road_class", "Local"))
		mine = StopSites.reach_m(stop_mode, road_class, StopSites.lanes_at(region, fitted.point, road_class))
	var best: Dictionary = {}
	for stop in region.transit_stops:
		if String(stop.mode) != stop_mode:
			continue
		var away: Vector2 = stop.point - fitted.point
		if stop_mode == TransitNetwork.METRO:
			if away.length() * 1000.0 >= METRO_STATION_M:
				continue
		else:
			# Same way along the same street: its travel lines up, and it
			# lies on the street's line, not off to the side.
			if TransitNetwork.travel_vector(stop).dot(travel) < 0.8 or absf(away.cross(travel)) > 0.012:
				continue
			var road_class: String = String(stop.get("road_class", "Local"))
			var theirs: float = StopSites.reach_m(stop_mode, road_class, StopSites.lanes_at(region, stop.point, road_class))
			if absf(away.dot(travel)) * 1000.0 >= mine + theirs:
				continue
		if best.is_empty() or away.length() < (best.point - fitted.point).length():
			best = stop
	return best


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
	return "No room for the %s here: it is %d m long with its ends, and must fit between the crosswalks." % [_kind_word(StopSites.kind_for(stop_mode, road_class, lanes)), roundi(needed * 2000.0)]


## A snapped stop moved along its street, as little as it takes, to where
## its platform fits clear of junctions (platform_fit), on the same side; {}
## if there is no such place within SLIDE_M.
static func fit_stop(region, stop_mode: String, snapped: Dictionary, avoid_drives: bool = true) -> Dictionary:
	if platform_fit(region, stop_mode, snapped).is_empty():
		if avoid_drives and StopSites.street_stop(region, stop_mode, snapped):
			# A bulb would cover a drive: a spot near by where it does not,
			# else a street stop here.
			var clear: Dictionary = _slide(region, stop_mode, snapped, true)
			return clear if not clear.is_empty() else snapped
		return snapped
	var fitted: Dictionary = _slide(region, stop_mode, snapped, avoid_drives)
	if fitted.is_empty() and avoid_drives:
		fitted = _slide(region, stop_mode, snapped, false)
	return fitted


## The nearest spot along the street (within SLIDE_M) where a stop's platform
## fits clear of junctions, and with `clear_of_drives` of drives and lots'
## entrances too; {} if none.
static func _slide(region, stop_mode: String, snapped: Dictionary, clear_of_drives: bool) -> Dictionary:
	var heading := Vector2.from_angle(float(snapped.get("heading", 0.0)))
	var side := Vector2(-heading.y, heading.x) * float(snapped.get("side", 1))
	var step := 2.0
	while step <= SLIDE_M:
		for sign in [1.0, -1.0]:
			var moved: Dictionary = TransitNetwork.snap_stop(region, snapped.point + (heading * sign * step + side * 4.0) * 0.001, int(snapped.city_id), stop_mode)
			if not moved.is_empty() and TransitNetwork.travel_vector(moved).dot(TransitNetwork.travel_vector(snapped)) > 0.0 and String(moved.road_class) == String(snapped.road_class) and moved.point.distance_to(snapped.point) < (step + 3.0) * 0.001 and platform_fit(region, stop_mode, moved).is_empty() and not (clear_of_drives and StopSites.street_stop(region, stop_mode, moved)):
				return moved
		step += 2.0
	return {}


## Where a new bus or tram stop goes for a snapped click: onto a stop close
## by on the same street (StopSites.partner), where its platform fits: one of
## the other mode, so a bus shares a tram's platform, or one of its own across
## the street, so the two mirror each other; else fit_stop.
static func line_up(region, stop_mode: String, snapped: Dictionary) -> Dictionary:
	var other: Dictionary = StopSites.partner(region, stop_mode, snapped)
	if not other.is_empty():
		var moved: Dictionary = StopSites.onto(snapped, other)
		if platform_fit(region, stop_mode, moved).is_empty():
			return moved
	return fit_stop(region, stop_mode, snapped)


## Shift held: a new stop goes where clicked, not onto a stop beside it.
static func _free() -> bool:
	return Input.is_key_pressed(KEY_SHIFT)


static func _kind_word(kind: String) -> String:
	match kind:
		StopSites.BULB: return "platform bulb"
		StopSites.ISLAND: return "island platform"
		StopSites.STREET: return "street stop (a drive is in the way of a bulb; parking cleared)"
		StopSites.KERB: return "kerbside stop"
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


## Remove a stop (with undo): the lines that stop there go on without it,
## replanned along the streets. Refused, saying why, where a line would be
## left with fewer than two stops.
func remove_stop(stop_id: int) -> void:
	var stop: Dictionary = TransitNetwork.find_stop(host.region, stop_id)
	if stop.is_empty():
		return
	plan_error = ""
	var changed: Array = [] # [old line, new line]
	for old in TransitNetwork.lines_at_stop(host.region, stop_id):
		var shorter: Dictionary = without_stop(host.region, old, stop_id)
		if not shorter.ok:
			plan_error = "%s can't go on without %s: %s" % [old.name, stop.name, shorter.reason]
			_refresh_controls()
			return
		changed.append([old.duplicate(true), shorter.line])
	var restored: Dictionary = stop.duplicate(true)
	host.edit_transit(func() -> void:
		for pair in changed:
			TransitNetwork.replace_line(host.region, int(pair[0].id), pair[1], false)
		TransitNetwork.remove_stop(host.region, stop_id)
		host.record_transit_undo("Remove %s" % restored.name, func() -> void:
			host.region.transit_stops.append(restored.duplicate(true))
			for pair in changed:
				TransitNetwork.replace_line(host.region, int(pair[0].id), pair[0].duplicate(true), false)
			host.region.transit_revision += 1)
	)
	selected_stop = -1
	_refresh_controls()


## `line` replanned without `stop_id` (each time it calls there): {ok, line}
## or {ok: false, reason}. A metro's legs either side merge, keeping the
## first's construction; a loop of fewer than three stops opens.
static func without_stop(region, line: Dictionary, stop_id: int) -> Dictionary:
	var ids: Array = []
	var segments: Array = Array(line.get("segments", [])).duplicate()
	var index := 0
	for one in line.get("stop_ids", []):
		if int(one) == stop_id:
			if index < segments.size():
				segments.remove_at(index if index > 0 else 0)
			continue
		ids.append(int(one))
		index += 1
	if ids.size() < 2:
		return {"ok": false, "reason": "a line needs at least two stops; remove the line instead."}
	var loop: bool = bool(line.get("loop", false)) and ids.size() >= 3
	var points: Array = ids.map(func(one: int) -> Vector2: return TransitNetwork.find_stop(region, one).point)
	var result: Dictionary = TransitNetwork.plan_line(region, String(line.mode), points, loop, float(line.headway_min), segments, ids)
	if not result.ok:
		return {"ok": false, "reason": String(result.get("reason", "no way between the stops either side."))}
	return {"ok": true, "line": result.line}


func start_removing() -> void:
	_begin(REMOVE)


# --- Rights of way --------------------------------------------------------------

func start_way() -> void:
	if mode == TransitNetwork.METRO:
		_choose_mode(TransitNetwork.BUS)
	_begin(WAY)


## Where a click lands on a street (or right of way) for a right of way's end:
## {point, city_id} on its centre line, or {}.
func _way_end_at(world: Vector2) -> Dictionary:
	var city_id: int = Streets.city_at(host.region, world) if way_city < 0 else way_city
	if city_id < 0:
		return {}
	var hit: Dictionary = Streets.snap(Streets.graph(host.region, city_id, Streets.ALL), world, maxf(WAY_JOIN_KM, _pick_km() * 0.6))
	if hit.is_empty():
		return {}
	return {"point": hit.point, "city_id": city_id}


## The path the right of way would take through its clicks and `more`.
func way_path(more: Array = []) -> PackedVector2Array:
	return Transitways.path_for(mode, way_clicks + more)


## A click while drawing a right of way: the first on a street starts it, a
## click off the streets bends it, one on a street ends it there.
func _click_way(world: Vector2) -> void:
	plan_error = ""
	if way_sent:
		return
	if way_done:
		plan_error = "It reaches a street. Enter builds it; Backspace takes the end back."
		_refresh_controls()
		return
	var end: Dictionary = _way_end_at(world)
	if way_clicks.is_empty():
		if end.is_empty():
			plan_error = "Start a right of way on a street: click its middle."
		else:
			way_city = int(end.city_id)
			way_clicks.append(end.point)
		_replan()
		return
	if not end.is_empty() and Vector2(end.point).distance_to(way_clicks[-1]) > Transitways.MIN_KM * 0.5:
		way_clicks.append(end.point)
		way_done = true
	else:
		way_clicks.append(world)
	_replan()


## What building the drawn right of way would take (once it reaches a street).
func _plan_way() -> void:
	way_plan = {}
	if not way_done or way_clicks.size() < 2:
		return
	way_plan = Transitways.preview(host.region, mode, way_path(), way_city)
	if not way_plan.ok:
		plan_error = String(way_plan.reason)


## Build it: on the region-edit worker (RoadRebuild), as roads are; undone as
## they are.
func build_way() -> bool:
	if way_plan.is_empty() or not way_plan.ok or way_sent or host.region == null:
		return false
	var treasury: float = host.region.jurisdictions[host.region.city_jurisdiction_ids[way_city]].treasury
	if not host.region.dev_mode and treasury < float(way_plan.cost):
		plan_error = "Not enough money: it costs $%s." % _count(way_plan.cost)
		_refresh_controls()
		return false
	way_sent = true
	host.edit_region({"kind": "transitway", "mode": mode, "points": way_path(), "city_id": way_city, "day_key": host._current_day_key()})
	_refresh_controls()
	return true


## Remove a right of way (on the region-edit worker, undoable). Refused while
## a line runs on it or a stop stands on it.
func remove_way(way_id: int) -> void:
	var way: Dictionary = Transitways.find(host.region, way_id)
	if way.is_empty():
		return
	var using: Array = Transitways.lines_on(host.region, way)
	if not using.is_empty():
		plan_error = "%s runs on this right of way: remove or reroute the line first." % using[0].name
		_refresh_controls()
		return
	plan_error = ""
	way_sent = true
	host.edit_region({"kind": "transitway_remove", "id": way_id})
	_refresh_controls()


## The region-edit worker is done with a right of way (built, removed or
## refused).
func way_edited(result: Dictionary) -> void:
	way_sent = false
	if result.get("edit_failed", false):
		plan_error = String(result.get("reason", "It could not be built."))
	elif String(result.get("edit_kind", "")) == "transitway":
		var outcome: Dictionary = result.get("edit_outcome", {})
		_clear_line()
		plan_error = ""
		_built_note = "Built: %s m of %s for $%s%s." % [roundi(float(outcome.get("km", 0.0)) * 1000.0), "tramway" if String(outcome.get("way", {}).get("mode", "")) == TransitNetwork.TRAM else "busway", _count(float(outcome.get("cost", 0.0))), (", %d homes and %d jobs moved out of its way" % [int(outcome.homes), int(outcome.jobs)]) if int(outcome.get("homes", 0)) + int(outcome.get("jobs", 0)) > 0 else ""]
	else:
		plan_error = ""
	_replan()


var _built_note := ""


func _click_line(world: Vector2) -> void:
	plan_error = ""
	if loop:
		plan_error = "The loop is closed. Enter builds it; Backspace opens it again."
		_refresh_controls()
		return
	var stop_id: int = _stop_for(world)
	if stop_id < 0:
		_refresh_controls()
		return
	if not stop_ids.is_empty() and stop_id == stop_ids[stop_ids.size() - 1]:
		return
	if stop_ids.size() >= 2 and stop_id == stop_ids[0]:
		# Closing the loop finishes the line: it is built (or saved) at once.
		loop = true
		_replan()
		if not planned.is_empty():
			build()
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


## The stop a line click or drop at `world` takes: the nearest of the mode
## within reach, else a new one placed on the street there; -1 (plan_error
## says why) if none.
func _stop_for(world: Vector2) -> int:
	var stop_id: int = TransitNetwork.stop_near(host.region, world, _pick_km() * LINE_PICK_SCALE, mode, _px_km())
	if stop_id >= 0:
		return stop_id
	# A street away from every stop: a new stop there, on the side clicked.
	var fitted: Dictionary = _placeable(_snapped_side(world))
	if fitted.is_empty():
		return -1
	place_stop(fitted)
	stop_id = _stop_at(fitted)
	if stop_id < 0:
		plan_error = "The city is busy; click again in a moment."
	return stop_id


# --- Reshaping the line ------------------------------------------------------

## The draft's stop whose marker is under `world`, or -1.
func _draft_stop_at(world: Vector2) -> int:
	var best := -1
	var best_km: float = _pick_km() * LINE_PICK_SCALE
	for index in range(stop_ids.size()):
		var stop: Dictionary = TransitNetwork.find_stop(host.region, int(stop_ids[index]))
		var distance: float = world.distance_to(TransitNetwork.stop_marker(stop, _px_km()) if not stop.is_empty() else points[index])
		if distance <= best_km:
			best = index
			best_km = distance
	return best


## The leg of the planned line under `world` (leg i runs from stop i to the
## next), or -1.
func _draft_leg_at(world: Vector2) -> int:
	if planned.is_empty():
		return -1
	var path: PackedVector2Array = planned.path_points
	var best_km: float = _pick_km()
	var station := -1.0
	var along := 0.0
	for index in range(1, path.size()):
		var closest: Vector2 = Geometry2D.get_closest_point_to_segment(world, path[index - 1], path[index])
		var distance: float = world.distance_to(closest)
		if distance <= best_km:
			best_km = distance
			station = along + path[index - 1].distance_to(closest)
		along += path[index - 1].distance_to(path[index])
	if station < 0.0:
		return -1
	var offsets: PackedFloat32Array = planned.stop_offsets_km
	var leg := 0
	while leg + 1 < offsets.size() and offsets[leg + 1] <= station:
		leg += 1
	return mini(leg, stop_ids.size() - (1 if loop else 2))


## Pressed on the map (RegionMap/CityView3D grab_target): drawing or editing
## a line, a press on one of its stops or on its route starts a drag.
func grab(world: Vector2) -> bool:
	grab_kind = ""
	if not drawing or task != LINE or host.region == null or stop_ids.is_empty():
		return false
	var index: int = _draft_stop_at(world)
	if index >= 0:
		grab_kind = "stop"
		grab_index = index
		return true
	index = _draft_leg_at(world)
	if index >= 0:
		grab_kind = "insert"
		grab_index = index
		return true
	return false


## The drag moved: the marker where the stop would go, and the way the line
## would take through it.
func drag(world: Vector2) -> void:
	if grab_kind.is_empty():
		return
	hover(world, false)
	var target: Vector2 = host.map_view.transit_hover_point
	if host.map_view.transit_hover_stop >= 0:
		target = TransitNetwork.find_stop(host.region, host.map_view.transit_hover_stop).point
	var count: int = stop_ids.size()
	var before: int = grab_index - 1 if grab_kind == "stop" else grab_index
	var after: int = grab_index + 1
	var has_before: bool = before >= 0 or (loop and count > 1)
	var has_after: bool = after < count or (loop and count > 1)
	var key: Variant = ["drag", (target / GHOST_STEP_KM).round(), before, after] if not is_nan(target.x) else null
	if key == ghost_key:
		return
	ghost_key = key
	var ghost := PackedVector2Array()
	if key != null:
		if has_before:
			ghost.append_array(TransitNetwork.ghost_leg(host.region, mode, points[posmod(before, count)], target))
		if has_after:
			ghost.append_array(TransitNetwork.ghost_leg(host.region, mode, target, points[posmod(after, count)]))
	host.map_view.transit_ghost_path = ghost
	host.map_view.queue_redraw()


## The drag ended at `world`: the stop moved there, or a stop added there.
func drop(world: Vector2) -> void:
	var kind: String = grab_kind
	grab_kind = ""
	ghost_key = null
	host.map_view.transit_ghost_path = PackedVector2Array()
	if kind.is_empty() or not drawing:
		return
	plan_error = ""
	var stop_id: int = _stop_for(world)
	if stop_id >= 0:
		var point: Vector2 = TransitNetwork.find_stop(host.region, stop_id).point
		if kind == "stop":
			if int(stop_ids[grab_index]) != stop_id:
				if stop_ids.has(stop_id):
					plan_error = "The line already stops there."
				else:
					stop_ids[grab_index] = stop_id
					points[grab_index] = point
		elif stop_ids.has(stop_id):
			plan_error = "The line already stops there."
		else:
			var at: int = grab_index + 1
			stop_ids.insert(at, stop_id)
			points.insert(at, point)
			segments.insert(mini(at - 1, segments.size()), construction)
	_replan()


## Pressed and let go without moving: a click after all.
func let_go() -> void:
	grab_kind = ""


## A right click on the map: drawing or editing a line, the stop under it
## leaves the line.
func secondary(world: Vector2) -> void:
	if not drawing or task != LINE or host.region == null:
		return
	var index: int = _draft_stop_at(world)
	if index >= 0:
		plan_error = ""
		_drop_from_draft(index)
		_replan()


## Take the draft's stop at `index` out of the line (the stop stays).
func _drop_from_draft(index: int) -> void:
	if index < 0 or index >= stop_ids.size():
		return
	stop_ids.remove_at(index)
	points.remove_at(index)
	if not segments.is_empty():
		segments.remove_at(clampi(index - 1, 0, segments.size() - 1))
	if loop and stop_ids.size() < 3:
		loop = false


## Reshape a built line: it becomes the draft, and Save line puts it back.
func edit_line(line_id: int) -> void:
	var line: Dictionary = TransitNetwork.find_line(host.region, line_id)
	if line.is_empty():
		return
	var ids: Array = line.get("stop_ids", [])
	if ids.size() != line.stop_points.size() or ids.any(func(stop_id) -> bool: return TransitNetwork.find_stop(host.region, int(stop_id)).is_empty()):
		plan_error = "%s was built before lines had their own stops; build it again to change it." % line.name
		_refresh_controls()
		return
	if String(line.mode) != mode:
		_choose_mode(String(line.mode))
	_begin(LINE)
	editing_line_id = line_id
	for stop_id in ids:
		stop_ids.append(int(stop_id))
		points.append(TransitNetwork.find_stop(host.region, int(stop_id)).point)
	segments = Array(line.get("segments", [])).duplicate()
	loop = bool(line.get("loop", false))
	headway_input.set_value_no_signal(float(line.headway_min))
	_replan()


## Hovering a stop in the strip shows it on the map.
func _strip_hovered(index: int) -> void:
	if host == null or host.map_view == null or not drawing:
		return
	if index >= 0 and index < stop_ids.size():
		var stop: Dictionary = TransitNetwork.find_stop(host.region, int(stop_ids[index]))
		host.map_view.transit_hover_point = TransitNetwork.stop_marker(stop, _px_km())
		host.map_view.transit_hover_stop = int(stop_ids[index])
	else:
		host.map_view.transit_hover_point = Vector2(NAN, NAN)
		host.map_view.transit_hover_stop = -1
	host.map_view.transit_hover_travel = Vector2.ZERO
	host.map_view.queue_redraw()


## The strip's rows for the draft: names, platforms, changes to other lines
## and the distance on to the next stop.
func _strip_rows() -> Array:
	var rows: Array = []
	var offsets: PackedFloat32Array = planned.get("stop_offsets_km", PackedFloat32Array())
	var length: float = float(planned.get("length_km", 0.0))
	var sites: Dictionary = {}
	if StopSites.PLATFORM_M.has(mode) and not stop_ids.is_empty():
		var first: Dictionary = TransitNetwork.find_stop(host.region, int(stop_ids[0]))
		for one in StopSites.for_city(host.region, int(first.get("city_id", -1))):
			if not sites.has(int(one.stop_id)):
				sites[int(one.stop_id)] = one
	for index in range(stop_ids.size()):
		var stop_id: int = int(stop_ids[index])
		var stop: Dictionary = TransitNetwork.find_stop(host.region, stop_id)
		var transfers: Array = []
		var names: Array = []
		var calls: Array = [stop_id]
		var site: Dictionary = sites.get(stop_id, {})
		if site.has("shared"):
			calls.append(int(site.shared))
		for other in host.region.transit_lines:
			if int(other.id) == editing_line_id:
				continue
			var ids: Array = other.get("stop_ids", [])
			if calls.any(func(id: int) -> bool: return ids.has(id)):
				transfers.append(Color(String(other.color)))
				names.append(String(other.name))
		var next_km := -1.0
		if index + 1 < offsets.size():
			next_km = offsets[index + 1] - offsets[index]
		elif loop and index < offsets.size():
			next_km = length - offsets[index]
		var detail: String = ""
		if not site.is_empty():
			detail = "tram island" if site.has("shared") else String(site.kind)
		rows.append({
			"name": String(stop.get("name", "?")), "detail": detail, "transfers": transfers, "next_km": next_km,
			"tip": "%s%s" % [stop.get("name", "?"), ("\nChange to " + ", ".join(names)) if not names.is_empty() else ""],
		})
	return rows


## The pointer moved: show where a stop would go, or which stop a click
## picks; drawing a line, also the way it would take there from its last
## stop.
func hover(world: Vector2, ghost: bool = true) -> void:
	if not drawing or host.region == null or (ghost and not grab_kind.is_empty()):
		return
	if task == WAY:
		_hover_way(world)
		return
	var at := Vector2(NAN, NAN)
	var travel := Vector2.ZERO
	var line_task: bool = task == LINE
	# Drawing a line the marker snaps to the nearest stop within reach.
	var existing: int = TransitNetwork.stop_near(host.region, world, _pick_km() * LINE_PICK_SCALE, mode, _px_km()) if line_task else -1
	# (A closed loop takes no more stops.)
	var side: Array = _snapped_side(world) if existing < 0 and not (line_task and loop) and task != REMOVE else [{}, Vector2.ZERO]
	if task == REMOVE:
		# Only the stop a click would remove: no marker for a new one.
		existing = TransitNetwork.stop_near(host.region, world, _pick_km(), mode, _px_km())
	elif not line_task:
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
		# Beside a stop of the other mode it goes on that one's platform, and
		# across from one of its own it mirrors it.
		var other: Dictionary = {} if _free() else StopSites.partner(host.region, mode, side[0])
		at = side[0].point if other.is_empty() else other.point
		travel = side[1]
		target = at
	host.map_view.transit_hover_point = at
	host.map_view.transit_hover_travel = travel
	host.map_view.transit_hover_stop = existing
	if ghost:
		_ghost_to(target if line_task and not loop and not points.is_empty() else Vector2(NAN, NAN))
	host.map_view.queue_redraw()


## Drawing a right of way: a marker where a click would start or end it on a
## street, and the way so far run on to the pointer.
func _hover_way(world: Vector2) -> void:
	var end: Dictionary = {} if way_done else _way_end_at(world)
	host.map_view.transit_hover_point = end.point if not end.is_empty() else Vector2(NAN, NAN)
	host.map_view.transit_hover_travel = Vector2.ZERO
	host.map_view.transit_hover_stop = -1
	if not way_clicks.is_empty() and not way_done:
		host.map_view.transit_ghost_path = way_path([end.point if not end.is_empty() else world])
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
	if task == WAY:
		if not way_clicks.is_empty():
			way_clicks.pop_back()
		way_done = false
		way_plan = {}
		plan_error = ""
		_replan()
		return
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
	if task == WAY and host != null and host.region != null:
		_plan_way()
	if task == LINE and points.size() >= 2 and host != null and host.region != null:
		var result: Dictionary = TransitNetwork.plan_line(host.region, mode, points, loop, headway_input.value, segments, stop_ids)
		if result.ok:
			planned = result.line
			preview = predict(host.region, host.flow_profile, planned, editing_line_id)
		else:
			plan_error = result.reason
	_sync_map()
	_refresh_controls()


func _stop_word(plural: bool) -> String:
	var word: String = {TransitNetwork.BUS: "bus stop", TransitNetwork.TRAM: "tram stop", TransitNetwork.METRO: "metro station"}[mode]
	return word + "s" if plural else word


## Trips in the line's city with and without it, on today's travel demand.
## `replaces`: the built line the draft would take the place of (-1: none).
static func predict(region, flow_profile, line: Dictionary, replaces: int = -1) -> Dictionary:
	var draft: Dictionary = line.duplicate(true)
	draft.id = region.next_transit_line_id
	var city: Array = TransitNetwork.line_cities(draft)
	var with_lines: Array = region.transit_lines.filter(func(other: Dictionary) -> bool: return int(other.id) != replaces)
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
		"build_cost": TransitNetwork.build_cost(draft) if replaces < 0 else TransitNetwork.edit_cost(TransitNetwork.find_line(region, replaces), draft),
		"daily_cost": TransitNetwork.daily_operating_cost(draft, region),
		"vehicles": TransitNetwork.vehicles(draft, region),
		"speed": TransitNetwork.line_speed(region, draft),
		"capacity": TransitNetwork.daily_capacity(draft),
	}


static func _shares(modes: Vector3) -> Vector3:
	var total: float = modes.x + modes.y + modes.z
	return modes / total if total > 0.0 else Vector3.ZERO


func build() -> bool:
	if task == WAY:
		return build_way()
	if planned.is_empty() or host.region == null:
		return false
	var line: Dictionary = planned.duplicate(true)
	if editing_line_id >= 0:
		_save_edit(line)
		cancel()
		return true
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


## Put the reshaped line in place of the built one (with undo).
func _save_edit(line: Dictionary) -> void:
	var line_id: int = editing_line_id
	var old: Dictionary = TransitNetwork.find_line(host.region, line_id).duplicate(true)
	if old.is_empty():
		return
	host.edit_transit(func() -> void:
		var charged: float = TransitNetwork.replace_line(host.region, line_id, line)
		var city_area_id: int = host.region.city_jurisdiction_ids[int(old.city_id)]
		host.record_transit_undo("Change %s" % old.name, func() -> void:
			TransitNetwork.replace_line(host.region, line_id, old, false)
			host.region.jurisdictions[city_area_id].treasury += charged)
	)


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
	host.map_view.transit_editing_line = editing_line_id if drawing and task == LINE else -1
	if task == WAY:
		# The right of way drawn so far (to the pointer, while it is open).
		host.map_view.transit_ghost_path = way_path() if way_clicks.size() >= 2 else PackedVector2Array()
		ghost_key = null
	elif not drawing or task != LINE or loop or points.is_empty() or (ghost_key != null and (ghost_key[0] is String or ghost_key[0] != points[points.size() - 1])):
		host.map_view.transit_ghost_path = PackedVector2Array()
		ghost_key = null
	if not drawing:
		host.map_view.transit_hover_point = Vector2(NAN, NAN)
		host.map_view.transit_hover_stop = -1
	host.map_view.queue_redraw()


func _refresh_controls() -> void:
	if build_button == null:
		return
	# A loop builds when it closes; a line run back and forth needs telling.
	build_button.visible = (task == LINE and stop_ids.size() >= 2) or (task == WAY and way_done)
	options.visible = task == LINE
	build_button.text = "Save line" if editing_line_id >= 0 else ("Build right of way" if task == WAY else "Build line")
	var strip_rows: Array = _strip_rows() if task == LINE and host != null and host.region != null else []
	var strip_color: String = String(TransitNetwork.find_line(host.region, editing_line_id).get("color", "26363c")) if editing_line_id >= 0 else "26363c"
	strip.show_line(strip_rows, Color(strip_color), loop)
	build_button.disabled = (planned.is_empty() and task != WAY) or (task == WAY and (way_sent or not way_plan.get("ok", false)))
	var metro: bool = mode == TransitNetwork.METRO
	construction_row.visible = metro and drawing
	construction_label.text = "New station" if task == STOPS else "Next leg"
	for kind in construction_buttons:
		var word: String = ({TransitNetwork.TUNNEL: "Underground", TransitNetwork.ELEVATED: "Elevated"} if task == STOPS else {TransitNetwork.TUNNEL: "Tunnel", TransitNetwork.ELEVATED: "Viaduct"})[kind]
		construction_buttons[kind].tooltip_text = "%s: %s, %s" % [construction_label.text, word.to_lower(), ("$%s per station" % _count(TransitNetwork.METRO_BUILD[kind].stop_cost)) if task == STOPS else ("$%s per km" % _count(TransitNetwork.METRO_BUILD[kind].km_cost))]
	var placed: int = 0
	if host != null and host.region != null:
		for stop in host.region.transit_stops:
			if stop.mode == mode:
				placed += 1
	if not plan_error.is_empty():
		hint_label.text = plan_error
	elif task == WAY:
		hint_label.text = _way_hint()
	elif task == REMOVE:
		hint_label.text = "Click a %s stop to remove it; the lines that stop there go on without it. Click a right of way no line uses to remove it (no refund; its land can be built on again). Undo puts either back. Escape stops removing." % mode.to_lower()
	elif task == STOPS:
		hint_label.text = "Click %s to place %s ($%s each)%s; click a stop to select it. %d placed." % ["a street", _stop_word(true), _count(TransitNetwork.stop_cost(mode, construction)), "" if mode == TransitNetwork.METRO else " on the side you click (traffic keeps right; give a loop a stop on each side where it comes back the same way; hold Shift to place it exactly there, not opposite a stop just across)", placed]
	elif task == LINE and editing_line_id >= 0:
		hint_label.text = "Editing %s: drag a stop to move it, drag the line to add a stop, right-click a stop to take it out. Enter saves; Escape leaves it as it was." % TransitNetwork.find_line(host.region, editing_line_id).get("name", "the line")
	elif task == LINE:
		if stop_ids.size() < 2:
			hint_label.text = "Click %s in order, or %s for a new one ($%s) on the side you click (%d so far). Backspace takes back the last; Escape cancels." % [_stop_word(true), "a street", _count(TransitNetwork.stop_cost(mode, construction)), stop_ids.size()]
		elif loop:
			hint_label.text = "Loop closed: %d stops • %.1f km. Enter builds it." % [stop_ids.size(), planned.get("length_km", 0.0)]
		else:
			hint_label.text = "%d stops • %.1f km. Keep clicking stops or streets; click the first stop to close the loop and build it, or Build line (Enter) to run it back and forth. Drag a stop or the line to change it; Escape cancels." % [stop_ids.size(), planned.get("length_km", 0.0)]
	else:
		hint_label.text = "New line: click stops or streets in order. Place stops lays out stops ahead.%s" % (" Metro lines may cross into neighboring cities." if metro else "")
	_refresh_stop_box()
	preview_label.text = _way_text() if task == WAY else _preview_text()
	preview_label.visible = not preview.is_empty() or (task == WAY and way_plan.get("ok", false))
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
		var site: Dictionary = {}
		for one in StopSites.for_city(host.region, int(stop.city_id)):
			if int(one.stop_id) == selected_stop:
				site = one
				break
		if site.has("shared"):
			built += ", on the platform of %s" % TransitNetwork.find_stop(host.region, int(site.shared)).get("name", "a tram stop")
		elif not site.is_empty():
			built += ", " + _kind_word(String(site.kind))
	stop_label.text = "%s (%s)\n%s" % [stop.name, built, "Served by " + ", ".join(names) if not names.is_empty() else "No line stops here yet"]
	remove_stop_button.tooltip_text = "Remove this stop; the lines that stop here go on without it" if not serving.is_empty() else "Remove this stop"


func _way_word() -> String:
	return "tramway" if mode == TransitNetwork.TRAM else "busway"


func _way_hint() -> String:
	if way_sent:
		return "Clearing the land and building the %s…" % _way_word()
	if way_clicks.is_empty():
		var note: String = _built_note
		_built_note = ""
		return ("%s\n" % note if not note.is_empty() else "") + "Right of way: a %s for %s alone, with stops beside it. Click a street to start it, click off the streets to bend it, and click a street to end it; it crosses the streets between at grade. Escape cancels." % [_way_word(), "trams" if mode == TransitNetwork.TRAM else "buses"]
	if not way_done:
		return "Click off the streets to bend it, a street to end it there. Backspace takes back the last click; Escape cancels."
	return "It reaches a street. Enter builds it; Backspace takes the end back."


## What building the drawn right of way takes.
func _way_text() -> String:
	if not way_plan.get("ok", false):
		return ""
	var land: Dictionary = way_plan.land
	var moved: String = ""
	if int(way_plan.homes) + int(way_plan.jobs) > 0:
		moved = "\n[color=#c0503f]In its way: %s homes and %s jobs, moved out and paid off.[/color]" % [_count(way_plan.homes), _count(way_plan.jobs)]
	return "[b]%s[/b], %d m, %d street crossing%s at grade\nBuilding $%s • land and compensation $%s\n[b]Cost $%s[/b]%s\nLines of its mode take it where it saves them time; it is out of traffic but at its crossings." % [
		_way_word().capitalize(), roundi(float(way_plan.km) * 1000.0), int(way_plan.crossings), "" if int(way_plan.crossings) == 1 else "s",
		_count(way_plan.build_cost), _count(float(land.cost)), _count(way_plan.cost), moved]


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
		var edit := Button.new()
		edit.text = "Edit"
		edit.toggle_mode = true
		edit.button_pressed = line_id == editing_line_id
		edit.focus_mode = Control.FOCUS_NONE
		edit.tooltip_text = "Move, add or take out this line's stops"
		edit.pressed.connect(func(): cancel() if line_id == editing_line_id else edit_line(line_id))
		row.add_child(edit)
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
