extends VBoxContainer
## The street section editor in the Roads drawer, in two modes:
## - EDIT (Roads › Street section): click a road or a district street and
##   rebuild its strips; Apply builds it (SectionEdits), Undo takes it back.
## - DESIGN (Roads › Road): the section of the roads about to be drawn
##   (RoadDrawTool.section), and their role in the network.
##
## The diagram is the editor: the whole street across, one side mirroring the
## other. Click a strip to select it, drag its outer edge to resize it, drag
## it sideways to move it; drag the right of way's handles above to widen the
## land. Presets and Copy from road start from a known street; the palette
## adds a strip where it usually goes.

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const SectionEdits = preload("res://scripts/simulation/section_edits.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")

const TITLE := "Street section"
const ROAD := "Road"
const EDIT := "edit"
const DESIGN := "design"
## Strip colours in the diagram (and the palette).
const COLORS := {
	Section.MEDIAN: Color("9aa79a"), Section.CAR: Color("5d6670"), Section.BUS: Color("b8433a"), Section.TRAM: Color("8a6d3b"),
	Section.PARKING: Color("7f8a94"), Section.BIKE: Color("3f8f5a"), Section.KERB: Color("d8d6cf"), Section.VERGE: Color("8fbf73"),
	Section.SIDEWALK: Color("cfcabd"), Section.RESERVE: Color("b5d69b"),
}
const NAMES := {
	Section.MEDIAN: "Median", Section.CAR: "Car lane", Section.BUS: "Bus lane", Section.TRAM: "Tram track", Section.PARKING: "Parking",
	Section.BIKE: "Bike lane", Section.KERB: "Kerb", Section.VERGE: "Verge", Section.SIDEWALK: "Sidewalk", Section.RESERVE: "Reserve lawn",
}
## Short labels drawn inside wide enough strips.
const SHORT := {
	Section.MEDIAN: "Med", Section.CAR: "Car", Section.BUS: "Bus", Section.TRAM: "Tram", Section.PARKING: "P",
	Section.BIKE: "Bike", Section.KERB: "", Section.VERGE: "", Section.SIDEWALK: "Walk", Section.RESERVE: "",
}
## Width a new strip of each kind starts at, in metres.
const DEFAULT_M := {
	Section.MEDIAN: 0.35, Section.CAR: Section.LANE_M, Section.BUS: Section.LANE_M, Section.TRAM: Section.TRAM_M, Section.PARKING: Section.PARKING_M,
	Section.BIKE: Section.BIKE_M, Section.KERB: Section.KERB_M, Section.VERGE: 0.8, Section.SIDEWALK: 1.5, Section.RESERVE: 1.0,
}
const ROLES := [Roads.COLLECTOR, Roads.ARTERIAL]
const ROLE_NAMES := {Roads.COLLECTOR: "Collector (through street)", Roads.ARTERIAL: "Arterial (main road)"}
const MIN_M := 0.1
const MAX_M := 12.0
const SNAP_M := 0.05
const EDGE_PX := 5.0 # this close to a strip's outer edge, a drag resizes it
const DRAG_PX := 6.0 # a press moves this far before it drags a strip
const HANDLE_H := 14.0 # the right of way's handles above the strips
const FOOT_H := 14.0

## main.gd: provides region, set_street_section(target, id), road_design_changed(),
## begin_copy(), end_copy() and _format_count().
var host
var mode := EDIT
## EDIT: {"link_id": id} or {"neighborhood_id": n, "edge_id": e}; {} for none.
var target: Dictionary = {}
## The draft: [[kind, m], ...] from the centre out, and its right of way.
var strips: Array = []
var row_m := 0.0
var original := ""
## EDIT: the land the street holds now (its right of way, or the strips'
## width where an older street spills past it): widening past it takes land.
var held_m := 0.0
## DESIGN: the drawn roads' role.
var role: String = Roads.COLLECTOR
var selected := -1
## Waiting for a click on a road to copy its section.
var copying := false

var status: Label
var presets: HFlowContainer
var copy_button: Button
var role_line: HBoxContainer
var role_selector: OptionButton
var diagram: Control
var hint: Label
var strip_bar: HBoxContainer
var strip_swatch: ColorRect
var strip_kind: OptionButton
var strip_width: SpinBox
var palette: HFlowContainer
var summary: Label
var problem: Label
var buttons: HBoxContainer
var apply_button: Button
var reset_button: Button
var _building := false
## A drag on the diagram: {kind: "press"/"move"/"resize"/"row", index, start, scale}.
var _drag: Dictionary = {}


## The presets: [name, role, section id].
static func preset_list() -> Array:
	return [
		["Collector", Roads.COLLECTOR, Section.preset_id(Roads.COLLECTOR, 1)],
		["Arterial", Roads.ARTERIAL, Section.preset_id(Roads.ARTERIAL, 2)],
		["Bus lanes", Roads.ARTERIAL, Section.encode(26.0, [[Section.MEDIAN, 0.35], [Section.CAR, Section.LANE_M], [Section.BUS, Section.LANE_M], [Section.PARKING, Section.PARKING_M], [Section.KERB, Section.KERB_M], [Section.VERGE, 0.8], [Section.SIDEWALK, 2.5]])],
		["Tram avenue", Roads.ARTERIAL, Section.encode(28.0, [[Section.MEDIAN, 0.35], [Section.TRAM, Section.TRAM_M], [Section.CAR, Section.LANE_M], [Section.PARKING, Section.PARKING_M], [Section.BIKE, Section.BIKE_M], [Section.KERB, Section.KERB_M], [Section.VERGE, 0.8], [Section.SIDEWALK, 2.0]])],
		["Busway", Roads.COLLECTOR, Section.transitway(Section.BUS)],
		["Tramway", Roads.COLLECTOR, Section.transitway(Section.TRAM)],
	]


func _ready() -> void:
	add_theme_constant_override("separation", 6)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.add_theme_color_override("font_color", GameHUD.MUTED)
	add_child(status)
	presets = HFlowContainer.new()
	presets.add_theme_constant_override("h_separation", 4)
	presets.add_theme_constant_override("v_separation", 4)
	for preset in preset_list():
		var button := _small_button(preset[0], "Start from a %s: %s" % [preset[0].to_lower(), _describe(preset[2])])
		button.pressed.connect(use_preset.bind(preset[2], preset[1]))
		presets.add_child(button)
	copy_button = _small_button("Copy from road…", "Click a road or street on the map to copy its section")
	copy_button.toggle_mode = true
	copy_button.toggled.connect(func(on: bool) -> void:
		if not _building:
			_set_copying(on))
	presets.add_child(copy_button)
	add_child(presets)
	role_line = HBoxContainer.new()
	var role_title := Label.new()
	role_title.text = "Role"
	role_line.add_child(role_title)
	role_selector = OptionButton.new()
	role_selector.focus_mode = Control.FOCUS_NONE
	role_selector.tooltip_text = "Where the road stands in the network: who goes first at junctions, its speed, and the land rules it is built by"
	for option in ROLES:
		role_selector.add_item(ROLE_NAMES[option])
	role_selector.item_selected.connect(func(index: int) -> void:
		if not _building:
			role = ROLES[index]
			_changed())
	role_line.add_child(role_selector)
	add_child(role_line)
	diagram = Control.new()
	diagram.custom_minimum_size = Vector2(0, 96)
	diagram.mouse_filter = Control.MOUSE_FILTER_STOP
	diagram.draw.connect(_draw_diagram)
	diagram.gui_input.connect(_diagram_input)
	diagram.mouse_exited.connect(func() -> void: hint.text = _default_hint())
	add_child(diagram)
	hint = Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size.y = 30
	hint.add_theme_color_override("font_color", GameHUD.MUTED)
	hint.add_theme_font_size_override("font_size", 11)
	add_child(hint)
	strip_bar = HBoxContainer.new()
	strip_bar.add_theme_constant_override("separation", 3)
	strip_swatch = ColorRect.new()
	strip_swatch.custom_minimum_size = Vector2(12, 12)
	strip_swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	strip_bar.add_child(strip_swatch)
	strip_kind = OptionButton.new()
	strip_kind.focus_mode = Control.FOCUS_NONE
	strip_kind.tooltip_text = "Change what this strip is"
	for option in Section.KINDS:
		strip_kind.add_item(NAMES[option])
	strip_kind.item_selected.connect(func(index: int) -> void:
		if not _building and selected >= 0:
			set_kind(selected, Section.KINDS[index]))
	strip_bar.add_child(strip_kind)
	var narrower := _small_button("−", "Narrower")
	narrower.pressed.connect(func() -> void: _nudge(-0.25))
	strip_bar.add_child(narrower)
	strip_width = SpinBox.new()
	strip_width.min_value = MIN_M
	strip_width.max_value = MAX_M
	strip_width.step = SNAP_M
	strip_width.suffix = "m"
	strip_width.custom_minimum_size.x = 82
	strip_width.value_changed.connect(func(value: float) -> void:
		if not _building and selected >= 0:
			set_width(selected, value))
	strip_bar.add_child(strip_width)
	var wider := _small_button("+", "Wider")
	wider.pressed.connect(func() -> void: _nudge(0.25))
	strip_bar.add_child(wider)
	var remove := _small_button("Remove", "Remove this strip, both sides")
	remove.pressed.connect(func() -> void:
		if selected >= 0:
			remove_strip(selected))
	strip_bar.add_child(remove)
	add_child(strip_bar)
	palette = HFlowContainer.new()
	palette.add_theme_constant_override("h_separation", 4)
	palette.add_theme_constant_override("v_separation", 4)
	var add_title := Label.new()
	add_title.text = "Add"
	add_title.add_theme_color_override("font_color", GameHUD.MUTED)
	palette.add_child(add_title)
	for kind in Section.KINDS:
		var tile := _small_button(NAMES[kind], "Add a %s each side, where it usually goes" % NAMES[kind].to_lower())
		tile.icon = _swatch(COLORS[kind])
		tile.pressed.connect(add_strip.bind(kind))
		palette.add_child(tile)
	add_child(palette)
	summary = Label.new()
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(summary)
	problem = Label.new()
	problem.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	problem.add_theme_color_override("font_color", Color("c0392b"))
	add_child(problem)
	buttons = HBoxContainer.new()
	apply_button = Button.new()
	apply_button.text = "Apply"
	apply_button.focus_mode = Control.FOCUS_NONE
	apply_button.pressed.connect(apply)
	buttons.add_child(apply_button)
	reset_button = Button.new()
	reset_button.text = "Reset"
	reset_button.focus_mode = Control.FOCUS_NONE
	reset_button.tooltip_text = "Back to the street as built"
	reset_button.pressed.connect(func() -> void: select(target))
	buttons.add_child(reset_button)
	add_child(buttons)
	use_preset(Section.preset_id(Roads.COLLECTOR, 1), Roads.COLLECTOR)
	mode = EDIT
	_refresh()


## Shows the editor in `as_mode` (EDIT or DESIGN), or hides it.
func set_active(on: bool, as_mode: String = EDIT) -> void:
	visible = on
	_set_copying(false)
	if mode != as_mode:
		mode = as_mode
		selected = -1
		if mode == EDIT:
			target = {}
		else:
			use_preset(Section.preset_id(Roads.COLLECTOR, 1), Roads.COLLECTOR)
	if not on and mode == EDIT:
		target = {}
	_refresh()


## Esc: stop copying, let go of the strip, then of the street. Whether there
## was anything to let go of.
func deselect() -> bool:
	if copying:
		_set_copying(false)
		return true
	if selected >= 0:
		selected = -1
		_refresh()
		return true
	if mode == EDIT and not target.is_empty():
		target = {}
		_refresh()
		return true
	return false


## Starts editing a street (a road link or a district street).
func select(chosen: Dictionary) -> void:
	target = chosen.duplicate()
	var info: Dictionary = SectionEdits.target_info(host.region, target) if not target.is_empty() else {"ok": false}
	selected = -1
	if not info.ok:
		target = {}
		_refresh()
		return
	original = info.section
	strips = Section.strips(original).duplicate(true)
	held_m = effective_row(original)
	row_m = held_m
	_refresh()


## Copies a street's section into the draft (Copy from road).
func copy_from(chosen: Dictionary) -> void:
	var info: Dictionary = SectionEdits.target_info(host.region, chosen)
	if not info.ok or info.get("highway", false):
		hint.text = "Highways keep their own section: pick another road." if info.get("highway", false) else String(info.get("reason", ""))
		return
	_set_copying(false)
	var copied: String = info.section
	if mode == DESIGN:
		role = info.road_class if info.road_class in ROLES else Roads.COLLECTOR
	_load(copied, mode == EDIT)
	hint.text = "Copied %s." % info.get("name", "the street")


## Starts the draft from a preset (in EDIT, the street keeps its land if the
## preset is narrower).
func use_preset(id: String, preset_role: String) -> void:
	if mode == DESIGN:
		role = preset_role
	_load(id, mode == EDIT)


## The draft as a section id.
func draft() -> String:
	if mode == EDIT:
		if target.is_empty():
			return ""
		var widened: bool = row_m > held_m + 0.01
		var id: String = Section.encode(row_m if widened else Section.row_m(original), strips)
		# Unchanged strips keep the street's own id (a preset stays a preset).
		if Section.strips(original) == Section.of(id).strips:
			return Section.with_row(original, row_m) if widened else original
		return id
	var id: String = Section.encode(row_m, strips)
	# A role's preset draws as that preset ("" for its usual lanes).
	for lanes in range(1, Section.max_lanes(role) + 1):
		var preset: String = Section.preset_id(role, lanes)
		if Section.strips(preset) == Section.of(id).strips:
			var same_row: bool = absf(row_m - effective_row(preset)) < 0.01
			if same_row and lanes == Roads.default_lanes(role):
				return ""
			return preset if same_row else Section.with_row(preset, row_m)
	return id


## DESIGN: why the drawn road could not be built with this section, or "".
func design_problem() -> String:
	var id: String = Section.encode(row_m, strips)
	var found: PackedStringArray = Section.problems(id)
	if not found.is_empty():
		return found[0]
	if role == Roads.ARTERIAL and Section.car_lanes(id) == 0:
		return "An arterial needs a car lane each way: make it a collector, or add a car lane."
	return ""


## Puts a strip of `kind` each side where it usually goes: lanes beside the
## other lanes (a bus lane at the kerb, a tram track beside the middle),
## parking and bike lanes at the kerb, the rest at the edge.
func add_strip(kind: String) -> void:
	if not _editing():
		return
	var at: int = strips.size()
	var kinds: Array = strips.map(func(strip: Array) -> String: return strip[0])
	match kind:
		Section.TRAM:
			at = 1 if kinds.size() > 0 and kinds[0] == Section.MEDIAN else 0
		Section.MEDIAN:
			at = 0
		Section.CAR, Section.BUS:
			at = _after_last(kinds, Section.MOVING)
		Section.PARKING, Section.BIKE:
			var kerb: int = kinds.find(Section.KERB)
			at = kerb if kerb >= 0 else _after_last(kinds, Section.MOVING + [Section.PARKING])
		Section.VERGE, Section.SIDEWALK:
			var reserve: int = kinds.find(Section.RESERVE)
			at = reserve if reserve >= 0 else strips.size()
	strips.insert(at, [kind, DEFAULT_M[kind]])
	selected = at
	_grow_row()
	_changed()


func remove_strip(index: int) -> void:
	strips.remove_at(index)
	selected = -1
	_changed()


func move_strip(index: int, step: int) -> void:
	var other: int = index + step
	if other < 0 or other >= strips.size():
		return
	var moved: Array = strips[index]
	strips[index] = strips[other]
	strips[other] = moved
	if selected == index:
		selected = other
	_changed()


func set_kind(index: int, kind: String) -> void:
	strips[index] = [kind, DEFAULT_M[kind] if strips[index][0] != kind else strips[index][1]]
	_changed()


func set_width(index: int, metres: float) -> void:
	strips[index] = [strips[index][0], clampf(snappedf(metres, SNAP_M), MIN_M, MAX_M)]
	_changed()


## The land can grow, not shrink below what the street holds (EDIT) or what
## its strips need (DESIGN).
func set_row(metres: float) -> void:
	var least: float = held_m if mode == EDIT else _used() * 2.0
	row_m = clampf(snappedf(metres, 0.5), maxf(6.0, least), 80.0)
	_changed()


func apply() -> void:
	var preview: Dictionary = _preview()
	if preview.get("ok", false):
		host.set_street_section(target, draft())


func _editing() -> bool:
	return mode == DESIGN or not target.is_empty()


## The right of way a section holds as the editor shows it: at least the
## width of its strips.
static func effective_row(id: String) -> float:
	var used := 0.0
	for strip in Section.strips(id):
		if strip[0] != Section.RESERVE:
			used += float(strip[1])
	return maxf(Section.row_m(id), snappedf(used * 2.0, 0.01))


func _load(id: String, keep_land: bool) -> void:
	strips = Section.strips(id).duplicate(true)
	row_m = maxf(row_m, effective_row(id)) if keep_land and not target.is_empty() else effective_row(id)
	selected = -1
	_changed()


## The right of way widens to hold the strips (in DESIGN; a street being
## edited widens only when the player says so).
func _grow_row() -> void:
	if mode == DESIGN:
		row_m = maxf(row_m, ceilf(_used() * 2.0 * 2.0) / 2.0)


func _used() -> float:
	var used := 0.0
	for strip in strips:
		if strip[0] != Section.RESERVE:
			used += float(strip[1])
	return used


func _nudge(step: float) -> void:
	if selected >= 0:
		set_width(selected, float(strips[selected][1]) + step)
		_grow_row()
		_changed()


func _set_copying(on: bool) -> void:
	if copying == on:
		return
	copying = on
	_building = true
	if copy_button != null:
		copy_button.button_pressed = on
	_building = false
	if host != null:
		if on:
			host.begin_copy()
		else:
			host.end_copy()
	if hint != null:
		hint.text = "Click a road or street to copy its section  •  Esc cancels" if on else _default_hint()


func _after_last(kinds: Array, among: Array) -> int:
	var at := 0
	for index in range(kinds.size()):
		if kinds[index] in among or kinds[index] == Section.MEDIAN:
			at = index + 1
	return at


func _changed() -> void:
	if selected >= strips.size():
		selected = -1
	_refresh()
	if mode == DESIGN and host != null:
		host.road_design_changed()


func _preview() -> Dictionary:
	if mode != EDIT or target.is_empty() or host == null or host.region == null:
		return {}
	return SectionEdits.preview(host.region, target, draft())


func _refresh() -> void:
	if status == null:
		return
	_building = true
	var editing: bool = _editing()
	for part in [diagram, hint, palette, summary, problem]:
		part.visible = editing
	presets.visible = editing or mode == DESIGN
	role_line.visible = mode == DESIGN
	buttons.visible = mode == EDIT and editing
	strip_bar.visible = editing and selected >= 0
	if mode == DESIGN:
		status.text = "Design the road, then draw it on the map: click a road or junction to start."
		role_selector.select(ROLES.find(role))
	elif not editing:
		status.text = "Click a road or street to change its lanes: bus lanes, tram tracks, parking, bike lanes and walks."
	else:
		var info: Dictionary = SectionEdits.target_info(host.region, target)
		status.text = "%s  •  %s" % [info.get("name", ""), info.get("road_class", "")]
	if selected >= 0:
		strip_swatch.color = COLORS[strips[selected][0]]
		strip_kind.select(Section.KINDS.find(strips[selected][0]))
		strip_width.value = float(strips[selected][1])
	if not copying:
		hint.text = _default_hint()
	_building = false
	if editing:
		_refresh_summary()


func _default_hint() -> String:
	return "Click a strip to select it  •  drag its edge to resize  •  drag it to move  •  drag ▼ to widen the land"


func _refresh_summary() -> void:
	diagram.queue_redraw()
	var lines: Array = []
	problem.text = ""
	if mode == DESIGN:
		var id: String = Section.encode(row_m, strips)
		var capacity: Dictionary = SectionEdits.capacity(role, id)
		var line: String = "Cars %s an hour each way" % host._format_count(roundi(capacity.cars))
		if float(capacity.riders) > 0.0:
			line += "  •  own transit lanes %s riders" % host._format_count(roundi(capacity.riders))
		lines.append(line)
		lines.append("%.1f m of strips on a %.1f m right of way  •  about $%s a km" % [_used() * 2.0, row_m, host._format_count(_cost_per_km())])
		problem.text = design_problem()
		summary.text = "\n".join(lines)
		return
	var preview: Dictionary = _preview()
	if preview.is_empty():
		summary.text = ""
		apply_button.disabled = true
		return
	var before: Dictionary = preview.get("capacity_before", {})
	var after: Dictionary = preview.get("capacity_after", {})
	lines.append("Cars %s → %s an hour each way" % [host._format_count(roundi(before.get("cars", 0.0))), host._format_count(roundi(after.get("cars", 0.0)))])
	if float(before.get("riders", 0.0)) > 0.0 or float(after.get("riders", 0.0)) > 0.0:
		lines.append("Own transit lanes %s → %s riders an hour each way" % [host._format_count(roundi(before.get("riders", 0.0))), host._format_count(roundi(after.get("riders", 0.0)))])
	lines.append("%.1f m of strips on a %.1f m right of way" % [_used() * 2.0, row_m])
	if preview.get("ok", false):
		var land: Dictionary = preview.get("land", {})
		var text: String = "Cost $%s" % host._format_count(int(preview.cost))
		if not land.is_empty():
			var homes := 0
			for item in land.get("neighborhoods", []):
				homes += int(item.get("homes", 0))
			text += " (land $%s%s)" % [host._format_count(int(land.cost)), ", %d homes cleared" % homes if homes > 0 else ""]
		lines.append(text)
	elif String(preview.get("reason", "")) != "No change.":
		problem.text = String(preview.get("reason", ""))
	summary.text = "\n".join(lines)
	apply_button.disabled = not preview.get("ok", false)
	reset_button.disabled = draft() == original


func _cost_per_km() -> int:
	var id: String = draft()
	if id == "":
		return roundi(Roads.default_lanes(role) * Roads.construction_cost(role))
	return SectionEdits.build_cost(role, id, 1.0)


# --- The diagram ------------------------------------------------------------

## Pixels a metre, the middle and the strips' band, for the diagram as drawn.
func _frame(scale: float = -1.0) -> Dictionary:
	var size: Vector2 = diagram.size
	var half: float = maxf(_used(), row_m * 0.5) * 1.06
	return {"scale": scale if scale > 0.0 else (size.x - 8.0) / maxf(1.0, half * 2.0), "middle": size.x * 0.5, "top": HANDLE_H + 2.0, "height": size.y - HANDLE_H - FOOT_H - 4.0}


## [inner m, outer m] of each strip from the centre.
func _spans() -> Array:
	var result: Array = []
	var at := 0.0
	for strip in strips:
		result.append([at, at + float(strip[1])])
		at += float(strip[1])
	return result


## What is under a point of the diagram: {kind: "strip"/"edge"/"row"/"", index}.
func _hit(point: Vector2, frame: Dictionary) -> Dictionary:
	var metres: float = absf(point.x - frame.middle) / frame.scale
	if point.y < frame.top:
		if absf(metres - row_m * 0.5) * frame.scale <= EDGE_PX * 2.0:
			return {"kind": "row", "index": -1}
		return {"kind": "", "index": -1}
	var spans: Array = _spans()
	for index in range(spans.size()):
		# A narrow strip keeps most of itself for grabbing (moving).
		var reach: float = minf(EDGE_PX, (float(spans[index][1]) - float(spans[index][0])) * frame.scale * 0.25)
		var inside: float = (float(spans[index][1]) - metres) * frame.scale
		if inside <= reach and inside >= -minf(EDGE_PX, _outer_reach(spans, index, frame.scale)):
			return {"kind": "edge", "index": index}
	for index in range(spans.size()):
		if metres >= float(spans[index][0]) and metres < float(spans[index][1]):
			return {"kind": "strip", "index": index}
	return {"kind": "", "index": -1}


## How far past a strip's outer edge its edge can be grabbed: into the next
## strip as far as that one lets go of, or freely past the last.
func _outer_reach(spans: Array, index: int, scale: float) -> float:
	if index + 1 >= spans.size():
		return EDGE_PX
	return (float(spans[index + 1][1]) - float(spans[index + 1][0])) * scale * 0.25


func _diagram_input(event: InputEvent) -> void:
	if not _editing():
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			var frame: Dictionary = _frame()
			var hit: Dictionary = _hit(event.position, frame)
			match hit.kind:
				"row":
					_drag = {"kind": "row", "scale": frame.scale}
				"edge":
					selected = hit.index
					_drag = {"kind": "resize", "index": hit.index, "scale": frame.scale}
					_refresh()
				"strip":
					_drag = {"kind": "press", "index": hit.index, "start": event.position, "scale": frame.scale}
				_:
					selected = -1
					_refresh()
			diagram.accept_event()
		else:
			if _drag.get("kind", "") == "press":
				selected = int(_drag.index)
				_refresh()
			_drag = {}
			diagram.queue_redraw()
	elif event is InputEventMouseMotion:
		var frame: Dictionary = _frame(float(_drag.get("scale", -1.0)))
		var metres: float = absf(event.position.x - frame.middle) / frame.scale
		match _drag.get("kind", ""):
			"row":
				set_row(metres * 2.0)
			"resize":
				var inner: float = float(_spans()[int(_drag.index)][0])
				set_width(int(_drag.index), metres - inner)
				_grow_row()
			"press":
				if event.position.distance_to(_drag.start) > DRAG_PX:
					_drag.kind = "move"
					selected = int(_drag.index)
					_drag_to(int(_drag.index), metres)
			"move":
				_drag_to(int(_drag.index), metres)
			_:
				_hover(event.position)
		if _drag.get("kind", "") in ["move", "resize", "row"]:
			diagram.queue_redraw()


## Moves the dragged strip to where the cursor is, one place at a time.
func _drag_to(index: int, metres: float) -> void:
	var spans: Array = _spans()
	var to := index
	for other in range(spans.size()):
		if metres >= float(spans[other][0]) and metres < float(spans[other][1]):
			to = other
	if metres >= float(spans[-1][1]):
		to = spans.size() - 1
	while to != index:
		var step: int = 1 if to > index else -1
		move_strip(index, step)
		index += step
	_drag.index = index


func _hover(point: Vector2) -> void:
	var frame: Dictionary = _frame()
	var hit: Dictionary = _hit(point, frame)
	match hit.kind:
		"row":
			diagram.mouse_default_cursor_shape = Control.CURSOR_HSIZE
			hint.text = "Right of way %.1f m  •  drag to change the land the street holds" % row_m
		"edge":
			diagram.mouse_default_cursor_shape = Control.CURSOR_HSIZE
			hint.text = "%s %.2f m  •  drag to resize" % [NAMES[strips[hit.index][0]], float(strips[hit.index][1])]
		"strip":
			diagram.mouse_default_cursor_shape = Control.CURSOR_MOVE
			hint.text = "%s %.2f m  •  click to select, drag to move" % [NAMES[strips[hit.index][0]], float(strips[hit.index][1])]
		_:
			diagram.mouse_default_cursor_shape = Control.CURSOR_ARROW
			hint.text = _default_hint()


## The whole street across: the strips mirrored about the centre, the right
## of way shaded with a handle at each edge.
func _draw_diagram() -> void:
	var frame: Dictionary = _frame(float(_drag.get("scale", -1.0)))
	var scale: float = frame.scale
	var middle: float = frame.middle
	var top: float = frame.top
	var height: float = frame.height
	var font: Font = get_theme_default_font()
	var row_half: float = row_m * 0.5 * scale
	diagram.draw_rect(Rect2(middle - row_half, top - 2.0, row_half * 2.0, height + 4.0), Color(0.85, 0.9, 0.8, 0.6))
	var spans: Array = _spans()
	for side in [-1.0, 1.0]:
		for index in range(strips.size()):
			var x0: float = middle + side * float(spans[index][0]) * scale
			var x1: float = middle + side * float(spans[index][1]) * scale
			var rect := Rect2(minf(x0, x1), top, absf(x1 - x0), height)
			diagram.draw_rect(rect, COLORS[strips[index][0]])
			var kind: String = strips[index][0]
			if kind == Section.TRAM and rect.size.x > 8.0:
				for rail in [-0.36, 0.36]:
					var x: float = rect.get_center().x + rail * Section.TRAM_M * 0.44 * scale
					diagram.draw_line(Vector2(x, top + 2.0), Vector2(x, top + height - 2.0), Color(0.25, 0.25, 0.27), 1.0)
			if kind in Section.MOVING and rect.size.x > 12.0:
				var arrow: String = "▲" if side > 0.0 else "▼"
				diagram.draw_string(font, Vector2(rect.get_center().x - 5.0, top + 14.0), arrow, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(1, 1, 1, 0.8))
			if rect.size.x > 26.0 and SHORT[kind] != "":
				diagram.draw_string(font, Vector2(rect.position.x, top + height * 0.5 + 6.0), SHORT[kind], HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, 11, Color(1, 1, 1, 0.92) if kind in [Section.CAR, Section.BUS, Section.TRAM, Section.BIKE, Section.MEDIAN, Section.PARKING] else Color(0.2, 0.22, 0.2, 0.9))
			if rect.size.x > 30.0:
				diagram.draw_string(font, Vector2(rect.position.x, top + height - 4.0), "%.2f" % float(strips[index][1]), HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, 9, Color(1, 1, 1, 0.7) if kind in [Section.CAR, Section.BUS, Section.TRAM, Section.BIKE] else Color(0.2, 0.22, 0.2, 0.7))
			if index == selected:
				diagram.draw_rect(rect.grow(-1.0), Color("ffd54a"), false, 2.0)
	for edge in [-1.0, 1.0]:
		var x: float = middle + edge * row_half
		diagram.draw_line(Vector2(x, top - 2.0), Vector2(x, top + height + 2.0), Color("3c4a3c"), 1.5)
		diagram.draw_colored_polygon(PackedVector2Array([Vector2(x - 6.0, 1.0), Vector2(x + 6.0, 1.0), Vector2(x, HANDLE_H - 1.0)]), Color("3c4a3c"))
	var used: float = _used() * 2.0
	var foot: String = "Right of way %.1f m  •  strips %.1f m" % [row_m, used]
	if used > row_m + 0.01:
		foot += "  •  %.1f m too wide" % (used - row_m)
	diagram.draw_string(font, Vector2(4.0, diagram.size.y - 2.0), foot, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color("c0392b") if used > row_m + 0.01 else GameHUD.MUTED)


# --- Small parts --------------------------------------------------------------

func _small_button(text: String, tooltip: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tooltip
	button.focus_mode = Control.FOCUS_NONE
	return button


static func _swatch(color: Color) -> ImageTexture:
	var image := Image.create(10, 10, false, Image.FORMAT_RGBA8)
	image.fill(color)
	return ImageTexture.create_from_image(image)


static func _describe(id: String) -> String:
	var parts: Array = []
	for strip in Section.strips(id):
		if strip[0] in Section.MOVING:
			parts.append(NAMES[strip[0]].to_lower())
	return "%s each way on %.0f m" % [", ".join(parts), Section.row_m(id)]
