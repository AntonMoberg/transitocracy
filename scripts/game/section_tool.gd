extends VBoxContainer
## The street section editor in the Roads drawer, in two modes:
## - EDIT (Roads › Street section): click a road or a district street and
##   rebuild its strips; Apply builds it (SectionEdits), Undo takes it back.
## - DESIGN (Roads › Road): the section of the roads about to be drawn
##   (RoadDrawTool.section), and their role in the network.
##
## The diagram is the editor: the whole street across. Drag a tile from Add
## onto it to add a strip there; drag a strip off it to take it away, or
## along it to move it; drag a strip's outer edge to resize it and the right
## of way's handles above to widen the land; click a strip to select it.
## With Mirror on the two sides are one; off, each side is its own (the
## right side, on the right, carries traffic along the street's direction).

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const SectionEdits = preload("res://scripts/simulation/section_edits.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")

const TITLE := "Street section"
const ROAD := "Road"
const EDIT := "edit"
const DESIGN := "design"
const RIGHT := Section.SIDE_RIGHT
const LEFT := Section.SIDE_LEFT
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
	Section.MEDIAN: 0.35, Section.CAR: Section.STREET_LANE_M, Section.BUS: Section.STREET_LANE_M, Section.TRAM: Section.TRAM_M, Section.PARKING: Section.PARKING_M,
	Section.BIKE: Section.BIKE_M, Section.KERB: Section.KERB_M, Section.VERGE: 0.8, Section.SIDEWALK: 1.5, Section.RESERVE: 1.0,
}
const ROLES := [Roads.COLLECTOR, Roads.ARTERIAL]
const ROLE_NAMES := {Roads.COLLECTOR: "Collector (through street)", Roads.ARTERIAL: "Arterial (main road)"}
## Right of way widths offered as buttons, in metres.
const ROW_PRESETS := [11.0, 12.5, 15.0, 20.0, 25.0, 30.0, 40.0]
const MIN_M := 0.1
const MAX_M := 12.0
const SNAP_M := 0.05
const EDGE_PX := 5.0 # this close to a strip's outer edge, a drag resizes it
const DRAG_PX := 6.0 # a press moves this far before it drags a strip
const OFF_PX := 22.0 # a strip dragged this far off the diagram is taken away
const HANDLE_H := 14.0 # the right of way's handles above the strips
const FOOT_H := 14.0

## main.gd: provides region, set_street_section(target, id), road_design_changed(),
## begin_copy(), end_copy() and _format_count().
var host
var mode := EDIT
## EDIT: {"link_id": id} or {"neighborhood_id": n, "edge_id": e}; {} for none.
var target: Dictionary = {}
## The draft: each side's strips [[kind, m], ...] from the centre out (RIGHT,
## LEFT), its right of way, and whether the sides mirror each other.
var sides: Array = [[], []]
var row_m := 0.0
var mirror := true
var original := ""
## EDIT: the land the street holds now (its right of way, or the strips'
## width where an older street spills past it): widening past it takes land.
var held_m := 0.0
## DESIGN: the drawn roads' role.
var role: String = Roads.COLLECTOR
## The selected strip: its index on its side, or -1.
var selected := -1
var selected_side := RIGHT
## Waiting for a click on a road to copy its section.
var copying := false
## The right side's strips (the whole section's when mirrored).
var strips: Array:
	get:
		return sides[RIGHT]

var status: Label
var presets: HFlowContainer
var copy_button: Button
var role_line: HBoxContainer
var role_selector: OptionButton
var mirror_box: CheckBox
var diagram: Control
var hint: Label
var row_line: HFlowContainer
var row_buttons: Dictionary = {}
var strip_bar: HBoxContainer
var strip_swatch: ColorRect
var strip_side: Label
var strip_kind: OptionButton
var strip_width: SpinBox
var palette: HFlowContainer
var summary: Label
var problem: Label
var buttons: HBoxContainer
var apply_button: Button
var reset_button: Button
var _building := false
## A drag on the diagram: {kind: "press"/"move"/"resize"/"row", index, side,
## start, scale, off}.
var _drag: Dictionary = {}
## Where a tile dragged over the diagram would go: {side, index, kind}, or {}.
var _drop: Dictionary = {}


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
	mirror_box = CheckBox.new()
	mirror_box.text = "Mirror both sides"
	mirror_box.focus_mode = Control.FOCUS_NONE
	mirror_box.tooltip_text = "On: both sides are the same. Off: lay out each side on its own (the right side carries traffic along the road's direction)"
	mirror_box.button_pressed = true
	mirror_box.toggled.connect(func(on: bool) -> void:
		if not _building:
			set_mirror(on))
	add_child(mirror_box)
	diagram = Control.new()
	diagram.custom_minimum_size = Vector2(0, 96)
	diagram.mouse_filter = Control.MOUSE_FILTER_STOP
	diagram.draw.connect(_draw_diagram)
	diagram.gui_input.connect(_diagram_input)
	diagram.mouse_exited.connect(func() -> void:
		if _drag.is_empty() and _drop.is_empty():
			hint.text = _default_hint())
	diagram.set_drag_forwarding(Callable(), _can_drop, _drop_tile)
	add_child(diagram)
	hint = Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size.y = 30
	hint.add_theme_color_override("font_color", GameHUD.MUTED)
	hint.add_theme_font_size_override("font_size", 11)
	add_child(hint)
	row_line = HFlowContainer.new()
	row_line.add_theme_constant_override("h_separation", 3)
	row_line.add_theme_constant_override("v_separation", 3)
	var row_title := Label.new()
	row_title.text = "Right of way"
	row_title.add_theme_color_override("font_color", GameHUD.MUTED)
	row_line.add_child(row_title)
	for metres in ROW_PRESETS:
		var button := _small_button("%s m" % Section._number(metres), "Hold %s m of land" % Section._number(metres))
		button.toggle_mode = true
		button.pressed.connect(func() -> void: set_row(metres, false))
		row_line.add_child(button)
		row_buttons[metres] = button
	add_child(row_line)
	strip_bar = HBoxContainer.new()
	strip_bar.add_theme_constant_override("separation", 3)
	strip_swatch = ColorRect.new()
	strip_swatch.custom_minimum_size = Vector2(12, 12)
	strip_swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	strip_bar.add_child(strip_swatch)
	strip_side = Label.new()
	strip_side.add_theme_color_override("font_color", GameHUD.MUTED)
	strip_bar.add_child(strip_side)
	strip_kind = OptionButton.new()
	strip_kind.focus_mode = Control.FOCUS_NONE
	strip_kind.tooltip_text = "Change what this strip is"
	for option in Section.KINDS:
		strip_kind.add_item(NAMES[option])
	strip_kind.item_selected.connect(func(index: int) -> void:
		if not _building and selected >= 0:
			set_kind(selected, Section.KINDS[index], selected_side))
	strip_bar.add_child(strip_kind)
	var narrower := _small_button("−", "Narrower")
	narrower.pressed.connect(func() -> void: _nudge(-0.25))
	strip_bar.add_child(narrower)
	strip_width = SpinBox.new()
	strip_width.min_value = MIN_M
	strip_width.max_value = MAX_M
	strip_width.step = SNAP_M
	strip_width.suffix = "m"
	strip_width.custom_minimum_size.x = 78
	strip_width.value_changed.connect(func(value: float) -> void:
		if not _building and selected >= 0:
			set_width(selected, value, selected_side))
	strip_bar.add_child(strip_width)
	var wider := _small_button("+", "Wider")
	wider.pressed.connect(func() -> void: _nudge(0.25))
	strip_bar.add_child(wider)
	var remove := _small_button("✕", "Take this strip away (or drag it off the street)")
	remove.pressed.connect(func() -> void:
		if selected >= 0:
			remove_strip(selected, selected_side))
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
		var tile := _small_button(NAMES[kind], "Drag onto the street to add a %s there (a click adds it where it usually goes)" % NAMES[kind].to_lower())
		tile.icon = _swatch(COLORS[kind])
		tile.pressed.connect(func() -> void: add_strip(kind))
		tile.set_drag_forwarding(func(_at: Vector2) -> Variant: return _tile_drag(tile, kind), Callable(), Callable())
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


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END and not _drop.is_empty():
		_drop = {}
		if diagram != null:
			diagram.queue_redraw()
			hint.text = _default_hint()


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
	_take(original)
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
	if mode == DESIGN:
		role = info.road_class if info.road_class in ROLES else Roads.COLLECTOR
	_load(info.section)
	hint.text = "Copied %s." % info.get("name", "the street")


## Starts the draft from a preset (in EDIT, the street keeps its land if the
## preset is narrower).
func use_preset(id: String, preset_role: String) -> void:
	if mode == DESIGN:
		role = preset_role
	_load(id)


## The draft as a section id.
func draft() -> String:
	var id: String = _encoded(row_m)
	if mode == EDIT:
		if target.is_empty():
			return ""
		var widened: bool = row_m > held_m + 0.01
		# Unchanged strips keep the street's own id (a preset stays a preset).
		if _same_strips(original, id):
			return Section.with_row(original, row_m) if widened else original
		return id if widened else _encoded(Section.row_m(original))
	# A role's preset draws as that preset ("" for its usual lanes).
	for lanes in range(1, Section.max_lanes(role) + 1):
		var preset: String = Section.preset_id(role, lanes)
		if _same_strips(preset, id):
			var same_row: bool = absf(row_m - effective_row(preset)) < 0.01
			if same_row and lanes == Roads.default_lanes(role):
				return ""
			return preset if same_row else Section.with_row(preset, row_m)
	return id


## DESIGN: why the drawn road could not be built with this section, or "".
func design_problem() -> String:
	var id: String = _encoded(row_m)
	var found: PackedStringArray = Section.problems(id)
	if not found.is_empty():
		return found[0]
	if role == Roads.ARTERIAL and Section.transit_only(id):
		return "An arterial needs a car lane: make it a collector, or add a car lane."
	return ""


## Mirror on: the right side is both sides (the left takes its strips). Off:
## each side is its own, starting as they are.
func set_mirror(on: bool) -> void:
	mirror = on
	if on:
		sides[LEFT] = sides[RIGHT].duplicate(true)
		if selected_side == LEFT:
			selected_side = RIGHT
	_changed()


## Puts a strip of `kind` where it usually goes, on `side` (-1: the selected
## strip's side; both when mirrored): lanes beside the other lanes (a tram
## track beside the middle), parking and bike lanes at the kerb, the rest at
## the edge.
func add_strip(kind: String, side: int = -1) -> void:
	if not _editing():
		return
	side = (selected_side if selected >= 0 else RIGHT) if side < 0 else side
	var list: Array = sides[side]
	var at: int = list.size()
	var kinds: Array = list.map(func(strip: Array) -> String: return strip[0])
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
			at = reserve if reserve >= 0 else list.size()
	insert_strip(kind, side, at)


## Puts a strip of `kind` on `side` at `index` from the centre out.
func insert_strip(kind: String, side: int, index: int) -> void:
	if not _editing():
		return
	index = _allowed(sides[side], kind, index)
	var strip: Array = [kind, DEFAULT_M[kind]]
	sides[side].insert(index, strip)
	# The side's reserve lawn (land kept for widening) gives up the room.
	if kind != Section.RESERVE:
		_take_reserve(side, DEFAULT_M[kind])
		for at in range(sides[side].size()):
			if is_same(sides[side][at], strip):
				index = at
	selected = index
	selected_side = side
	_mirror_from(side)
	_grow_row()
	_changed()


## Where a strip of `kind` may go among `others` (the side without it),
## nearest `index`: lanes inside the parking, parking and medians inside the
## kerb, the kerb and
## what lies behind it outside them; bike lanes anywhere (a cycle track
## behind the kerb).
static func _allowed(others: Array, kind: String, index: int) -> int:
	var low := 0
	var high: int = others.size()
	if kind in Section.CARRIAGEWAY:
		high = Section.first_roadside(others)
		# Parking keeps outside the lanes, at the kerb.
		if kind == Section.PARKING:
			for at in range(high):
				if others[at][0] in Section.MOVING:
					low = at + 1
		# A lane stays inside the parking, which keeps to the kerb.
		if kind in Section.MOVING:
			for at in range(high):
				if others[at][0] == Section.PARKING:
					high = at
					break
	elif kind in Section.ROADSIDE:
		low = Section.after_carriageway(others)
	return clampi(index, low, maxi(low, high))


## Shrinks a side's reserve lawn by `metres`, from the outside in; a strip
## of it left narrower than a few centimetres goes.
func _take_reserve(side: int, metres: float) -> void:
	var list: Array = sides[side]
	for index in range(list.size() - 1, -1, -1):
		if metres <= 0.0:
			break
		if list[index][0] != Section.RESERVE:
			continue
		var left: float = float(list[index][1]) - metres
		metres = -left
		if left < 0.05:
			list.remove_at(index)
		else:
			list[index] = [Section.RESERVE, snappedf(left, SNAP_M)]


func remove_strip(index: int, side: int = RIGHT) -> void:
	sides[side].remove_at(index)
	selected = -1
	_mirror_from(side)
	_changed()


func move_strip(index: int, step: int, side: int = RIGHT) -> void:
	var list: Array = sides[side]
	var other: int = index + step
	if other < 0 or other >= list.size():
		return
	var moved: Array = list[index]
	list[index] = list[other]
	list[other] = moved
	if selected == index and selected_side == side:
		selected = other
	_mirror_from(side)
	_changed()


func set_kind(index: int, kind: String, side: int = RIGHT) -> void:
	var list: Array = sides[side]
	list[index] = [kind, DEFAULT_M[kind] if list[index][0] != kind else list[index][1]]
	_mirror_from(side)
	_changed()


func set_width(index: int, metres: float, side: int = RIGHT) -> void:
	sides[side][index] = [sides[side][index][0], clampf(snappedf(metres, SNAP_M), MIN_M, MAX_M)]
	_mirror_from(side)
	_changed()


## The land can grow, not shrink below what the street holds (EDIT) or what
## its strips need (DESIGN). `snap`: to half metres (dragging).
func set_row(metres: float, snap: bool = true) -> void:
	var least: float = held_m if mode == EDIT else _used()
	row_m = clampf(snappedf(metres, 0.5) if snap else metres, maxf(6.0, least), 80.0)
	_changed()


func apply() -> void:
	var preview: Dictionary = _preview()
	if preview.get("ok", false):
		host.set_street_section(target, draft())


## The right of way a section holds as the editor shows it: at least the
## width of its strips.
static func effective_row(id: String) -> float:
	return maxf(Section.row_m(id), snappedf(Section.used_m(id), 0.01))


static func _same_strips(a: String, b: String) -> bool:
	return Section.strips(a, 1, RIGHT) == Section.strips(b, 1, RIGHT) and Section.strips(a, 1, LEFT) == Section.strips(b, 1, LEFT)


func _encoded(row: float) -> String:
	return Section.encode(row, sides[RIGHT], [] if mirror else sides[LEFT])


func _editing() -> bool:
	return mode == DESIGN or not target.is_empty()


func _take(id: String) -> void:
	sides = [Section.strips(id, 1, RIGHT).duplicate(true), Section.strips(id, 1, LEFT).duplicate(true)]
	mirror = Section.mirrored(id)


## Takes a section into the draft (a street being edited keeps its land if
## the section is narrower).
func _load(id: String) -> void:
	_take(id)
	row_m = maxf(held_m, effective_row(id)) if mode == EDIT and not target.is_empty() else effective_row(id)
	selected = -1
	_changed()


## With Mirror on, the side just changed becomes both sides.
func _mirror_from(side: int) -> void:
	if mirror:
		sides[1 - side] = sides[side].duplicate(true)


## The right of way widens to hold the strips (in DESIGN; a street being
## edited widens only when the player says so).
func _grow_row() -> void:
	if mode == DESIGN:
		row_m = maxf(row_m, ceilf(_used() * 2.0) / 2.0)


## Metres of strips across the street (both sides), reserve lawn left out.
func _used() -> float:
	return _side_used(RIGHT) + _side_used(LEFT)


func _side_used(side: int) -> float:
	var used := 0.0
	for strip in sides[side]:
		if strip[0] != Section.RESERVE:
			used += float(strip[1])
	return used


func _nudge(step: float) -> void:
	if selected >= 0:
		set_width(selected, float(sides[selected_side][selected][1]) + step, selected_side)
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
	if selected >= sides[selected_side].size():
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
	for part in [diagram, hint, palette, summary, problem, mirror_box, row_line]:
		part.visible = editing
	presets.visible = editing or mode == DESIGN
	role_line.visible = mode == DESIGN
	buttons.visible = mode == EDIT and editing
	strip_bar.visible = editing and selected >= 0
	mirror_box.button_pressed = mirror
	if mode == DESIGN:
		status.text = "Design the road, then draw it on the map: click a road or junction to start."
		role_selector.select(ROLES.find(role))
	elif not editing:
		status.text = "Click a road or street to change its lanes: bus lanes, tram tracks, parking, bike lanes and walks."
	else:
		var info: Dictionary = SectionEdits.target_info(host.region, target)
		status.text = "%s  •  %s" % [info.get("name", ""), info.get("road_class", "")]
	if selected >= 0:
		var strip: Array = sides[selected_side][selected]
		strip_swatch.color = COLORS[strip[0]]
		strip_side.text = "" if mirror else ("Right" if selected_side == RIGHT else "Left")
		strip_kind.select(Section.KINDS.find(strip[0]))
		strip_width.value = float(strip[1])
	var least: float = held_m if mode == EDIT else _used()
	for metres in row_buttons:
		row_buttons[metres].set_pressed_no_signal(absf(row_m - metres) < 0.01)
		row_buttons[metres].disabled = metres < least - 0.01
	if not copying and _drag.is_empty() and _drop.is_empty():
		hint.text = _default_hint()
	_building = false
	if editing:
		_refresh_summary()


func _default_hint() -> String:
	return "Drag a tile onto the street to add it, a strip off it to take it away, or along it to move it  •  drag an edge to resize  •  drag ▼ to widen the land"


func _refresh_summary() -> void:
	diagram.queue_redraw()
	var lines: Array = []
	problem.text = ""
	if mode == DESIGN:
		lines.append(_capacity_line(SectionEdits.capacity_each_way(role, _encoded(row_m))))
		lines.append("%.1f m of strips on a %.1f m right of way  •  about $%s a km" % [_used(), row_m, host._format_count(_cost_per_km())])
		problem.text = design_problem()
		summary.text = "\n".join(lines)
		return
	var preview: Dictionary = _preview()
	if preview.is_empty():
		summary.text = ""
		apply_button.disabled = true
		return
	var info: Dictionary = SectionEdits.target_info(host.region, target)
	var before: Array = SectionEdits.capacity_each_way(info.road_class, original)
	var after: Array = SectionEdits.capacity_each_way(info.road_class, draft())
	lines.append(_capacity_line(after, before))
	lines.append("%.1f m of strips on a %.1f m right of way" % [_used(), row_m])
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


## Cars and own-lane riders an hour, each way (one figure when the ways are
## alike, else forward ↑ and back ↓), from `before` where given.
func _capacity_line(after: Array, before: Array = []) -> String:
	var parts: Array = []
	for name in ["cars", "riders"]:
		var values: Array = []
		for ways in ([before, after] if not before.is_empty() else [after]):
			var forward: int = roundi(ways[RIGHT][name])
			var back: int = roundi(ways[LEFT][name])
			values.append(host._format_count(forward) if forward == back else "%s ↑ %s ↓" % [host._format_count(forward), host._format_count(back)])
		if name == "riders" and values.all(func(value: String) -> bool: return value == "0"):
			continue
		parts.append("%s %s" % ["Cars" if name == "cars" else "Own transit lanes", " → ".join(values)])
	return "  •  ".join(parts) + " an hour each way"


func _cost_per_km() -> int:
	var id: String = draft()
	if id == "":
		return roundi(Roads.default_lanes(role) * Roads.construction_cost(role))
	return SectionEdits.build_cost(role, id, 1.0)


# --- The diagram ------------------------------------------------------------

## Pixels a metre, the middle and the strips' band, for the diagram as drawn.
func _frame(scale: float = -1.0) -> Dictionary:
	var size: Vector2 = diagram.size
	var half: float = maxf(maxf(_side_used(RIGHT), _side_used(LEFT)), row_m * 0.5) * 1.06
	return {"scale": scale if scale > 0.0 else (size.x - 8.0) / maxf(1.0, half * 2.0), "middle": size.x * 0.5, "top": HANDLE_H + 2.0, "height": size.y - HANDLE_H - FOOT_H - 4.0}


## [inner m, outer m] of each strip of a side from the centre.
func _spans(side: int = RIGHT) -> Array:
	var result: Array = []
	var at := 0.0
	for strip in sides[side]:
		result.append([at, at + float(strip[1])])
		at += float(strip[1])
	return result


## The side of the street under a point, and how far out from the centre it is.
func _place(point: Vector2, frame: Dictionary) -> Array:
	return [RIGHT if point.x >= frame.middle else LEFT, absf(point.x - frame.middle) / frame.scale]


## What is under a point of the diagram: {kind: "strip"/"edge"/"row"/"",
## index, side}.
func _hit(point: Vector2, frame: Dictionary) -> Dictionary:
	var place: Array = _place(point, frame)
	var side: int = place[0]
	var metres: float = place[1]
	if point.y < frame.top:
		if absf(metres - row_m * 0.5) * frame.scale <= EDGE_PX * 2.0:
			return {"kind": "row", "index": -1, "side": side}
		return {"kind": "", "index": -1, "side": side}
	var spans: Array = _spans(side)
	for index in range(spans.size()):
		# A narrow strip keeps most of itself for grabbing (moving).
		var reach: float = minf(EDGE_PX, (float(spans[index][1]) - float(spans[index][0])) * frame.scale * 0.25)
		var inside: float = (float(spans[index][1]) - metres) * frame.scale
		if inside <= reach and inside >= -minf(EDGE_PX, _outer_reach(spans, index, frame.scale)):
			return {"kind": "edge", "index": index, "side": side}
	for index in range(spans.size()):
		if metres >= float(spans[index][0]) and metres < float(spans[index][1]):
			return {"kind": "strip", "index": index, "side": side}
	return {"kind": "", "index": -1, "side": side}


## How far past a strip's outer edge its edge can be grabbed: into the next
## strip as far as that one lets go of, or freely past the last.
func _outer_reach(spans: Array, index: int, scale: float) -> float:
	if index + 1 >= spans.size():
		return EDGE_PX
	return (float(spans[index + 1][1]) - float(spans[index + 1][0])) * scale * 0.25


## Where a strip dropped at `metres` from the centre on `side` goes: the index
## it is put at (between the strips either side of the point).
func _insert_index(side: int, metres: float) -> int:
	var spans: Array = _spans(side)
	for index in range(spans.size()):
		if metres < (float(spans[index][0]) + float(spans[index][1])) * 0.5:
			return index
	return spans.size()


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
					selected_side = hit.side
					_drag = {"kind": "resize", "index": hit.index, "side": hit.side, "scale": frame.scale}
					_refresh()
				"strip":
					_drag = {"kind": "press", "index": hit.index, "side": hit.side, "start": event.position, "scale": frame.scale}
				_:
					selected = -1
					_refresh()
			diagram.accept_event()
		else:
			var drag: Dictionary = _drag
			_drag = {}
			match drag.get("kind", ""):
				"press":
					selected = int(drag.index)
					selected_side = int(drag.side)
				"move":
					if drag.get("off", false):
						var kind: String = sides[int(drag.side)][int(drag.index)][0]
						remove_strip(int(drag.index), int(drag.side))
						hint.text = "Took away the %s." % NAMES[kind].to_lower()
						return
			_refresh()
	elif event is InputEventMouseMotion:
		var frame: Dictionary = _frame(float(_drag.get("scale", -1.0)))
		var place: Array = _place(event.position, frame)
		match _drag.get("kind", ""):
			"row":
				set_row(float(place[1]) * 2.0)
			"resize":
				var inner: float = float(_spans(int(_drag.side))[int(_drag.index)][0])
				set_width(int(_drag.index), float(place[1]) - inner, int(_drag.side))
				_grow_row()
			"press":
				if event.position.distance_to(_drag.start) > DRAG_PX:
					_drag.kind = "move"
					selected = int(_drag.index)
					selected_side = int(_drag.side)
					_drag_strip(event.position, frame)
			"move":
				_drag_strip(event.position, frame)
			_:
				_hover(event.position)
		if _drag.get("kind", "") in ["move", "resize", "row"]:
			diagram.queue_redraw()


## A dragged strip follows the pointer: along its side (or, unmirrored, onto
## the other side), or off the street to be taken away on release.
func _drag_strip(point: Vector2, frame: Dictionary) -> void:
	var index: int = int(_drag.index)
	var side: int = int(_drag.side)
	var name: String = NAMES[sides[side][index][0]].to_lower()
	_drag.off = point.y < -OFF_PX or point.y > diagram.size.y + OFF_PX or point.x < -OFF_PX or point.x > diagram.size.x + OFF_PX
	if _drag.off:
		hint.text = "Release to take the %s away." % name
		return
	var place: Array = _place(point, frame)
	var metres: float = place[1]
	if place[0] != side and not mirror:
		# Across the centre line: onto the other side.
		var moved: Array = sides[side][index]
		sides[side].remove_at(index)
		side = place[0]
		index = _allowed(sides[side], moved[0], _insert_index(side, metres))
		sides[side].insert(index, moved)
		_drag.side = side
		_drag.index = index
		selected = index
		selected_side = side
		_changed()
	else:
		var spans: Array = _spans(side)
		var to := index
		for other in range(spans.size()):
			if metres >= float(spans[other][0]) and metres < float(spans[other][1]):
				to = other
		if not spans.is_empty() and metres >= float(spans[-1][1]):
			to = spans.size() - 1
		# No further than its kind may go (a lane stays inside the kerb).
		var others: Array = sides[side].duplicate()
		others.remove_at(index)
		to = _allowed(others, sides[side][index][0], to)
		while to != index:
			var step: int = 1 if to > index else -1
			move_strip(index, step, side)
			index += step
		_drag.index = index
	hint.text = "Release to put the %s here, or drag it off the street to take it away." % name


func _hover(point: Vector2) -> void:
	var frame: Dictionary = _frame()
	var hit: Dictionary = _hit(point, frame)
	match hit.kind:
		"row":
			diagram.mouse_default_cursor_shape = Control.CURSOR_HSIZE
			hint.text = "Right of way %.1f m  •  drag to change the land the street holds" % row_m
		"edge":
			diagram.mouse_default_cursor_shape = Control.CURSOR_HSIZE
			hint.text = "%s %.2f m  •  drag to resize" % [NAMES[sides[hit.side][hit.index][0]], float(sides[hit.side][hit.index][1])]
		"strip":
			diagram.mouse_default_cursor_shape = Control.CURSOR_MOVE
			hint.text = "%s %.2f m  •  click to select, drag to move, drag off the street to take away" % [NAMES[sides[hit.side][hit.index][0]], float(sides[hit.side][hit.index][1])]
		_:
			diagram.mouse_default_cursor_shape = Control.CURSOR_ARROW
			hint.text = _default_hint()


## A palette tile picked up: what it carries, with a swatch under the pointer.
func _tile_drag(tile: Control, kind: String) -> Variant:
	if not _editing():
		return null
	var preview := ColorRect.new()
	preview.color = COLORS[kind]
	preview.size = Vector2(24, 40)
	tile.set_drag_preview(preview)
	return {"section_strip": kind}


func _can_drop(at: Vector2, data: Variant) -> bool:
	if not (data is Dictionary and data.has("section_strip")) or not _editing():
		return false
	var place: Array = _place(at, _frame())
	var side: int = place[0]
	_drop = {"side": side, "index": _allowed(sides[side], data.section_strip, _insert_index(side, place[1])), "kind": data.section_strip}
	hint.text = "Release to add a %s here." % NAMES[data.section_strip].to_lower()
	diagram.queue_redraw()
	return true


func _drop_tile(at: Vector2, data: Variant) -> void:
	if not _can_drop(at, data):
		return
	var drop: Dictionary = _drop
	_drop = {}
	insert_strip(String(drop.kind), int(drop.side), int(drop.index))


## The whole street across, each side from the centre out, the right of way
## shaded with a handle at each edge.
func _draw_diagram() -> void:
	var frame: Dictionary = _frame(float(_drag.get("scale", -1.0)))
	var scale: float = frame.scale
	var middle: float = frame.middle
	var top: float = frame.top
	var height: float = frame.height
	var font: Font = get_theme_default_font()
	var row_half: float = row_m * 0.5 * scale
	diagram.draw_rect(Rect2(middle - row_half, top - 2.0, row_half * 2.0, height + 4.0), Color(0.85, 0.9, 0.8, 0.6))
	for side in [RIGHT, LEFT]:
		var sign: float = 1.0 if side == RIGHT else -1.0
		var spans: Array = _spans(side)
		for index in range(sides[side].size()):
			var x0: float = middle + sign * float(spans[index][0]) * scale
			var x1: float = middle + sign * float(spans[index][1]) * scale
			var rect := Rect2(minf(x0, x1), top, absf(x1 - x0), height)
			var kind: String = sides[side][index][0]
			var taken: bool = _drag.get("off", false) and int(_drag.get("index", -1)) == index and (mirror or int(_drag.get("side", -1)) == side)
			diagram.draw_rect(rect, Color(COLORS[kind], 0.3) if taken else COLORS[kind])
			if kind == Section.TRAM and rect.size.x > 8.0:
				for rail in [-0.36, 0.36]:
					var x: float = rect.get_center().x + rail * Section.TRAM_M * 0.44 * scale
					diagram.draw_line(Vector2(x, top + 2.0), Vector2(x, top + height - 2.0), Color(0.25, 0.25, 0.27), 1.0)
			if kind in Section.MOVING and rect.size.x > 12.0:
				diagram.draw_string(font, Vector2(rect.get_center().x - 5.0, top + 14.0), "▲" if side == RIGHT else "▼", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(1, 1, 1, 0.8))
			if rect.size.x > 26.0 and SHORT[kind] != "":
				diagram.draw_string(font, Vector2(rect.position.x, top + height * 0.5 + 6.0), SHORT[kind], HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, 11, Color(1, 1, 1, 0.92) if kind in [Section.CAR, Section.BUS, Section.TRAM, Section.BIKE, Section.MEDIAN, Section.PARKING] else Color(0.2, 0.22, 0.2, 0.9))
			if rect.size.x > 30.0:
				diagram.draw_string(font, Vector2(rect.position.x, top + height - 4.0), "%.2f" % float(sides[side][index][1]), HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, 9, Color(1, 1, 1, 0.7) if kind in [Section.CAR, Section.BUS, Section.TRAM, Section.BIKE] else Color(0.2, 0.22, 0.2, 0.7))
			if index == selected and side == selected_side:
				diagram.draw_rect(rect.grow(-1.0), Color("ffd54a"), false, 2.0)
			elif index == selected and mirror:
				diagram.draw_rect(rect.grow(-1.0), Color("ffd54a", 0.5), false, 1.0)
	if not _drop.is_empty():
		var spans: Array = _spans(int(_drop.side))
		var at: float = float(spans[int(_drop.index)][0]) if int(_drop.index) < spans.size() else (float(spans[-1][1]) if not spans.is_empty() else 0.0)
		for side in ([RIGHT, LEFT] if mirror else [int(_drop.side)]):
			var x: float = middle + (1.0 if side == RIGHT else -1.0) * at * scale
			diagram.draw_line(Vector2(x, top - 2.0), Vector2(x, top + height + 2.0), COLORS[_drop.kind].darkened(0.3), 4.0)
	diagram.draw_line(Vector2(middle, top - 4.0), Vector2(middle, top + height + 4.0), Color(1, 1, 1, 0.5), 1.0)
	for edge in [-1.0, 1.0]:
		var x: float = middle + edge * row_half
		diagram.draw_line(Vector2(x, top - 2.0), Vector2(x, top + height + 2.0), Color("3c4a3c"), 1.5)
		diagram.draw_colored_polygon(PackedVector2Array([Vector2(x - 6.0, 1.0), Vector2(x + 6.0, 1.0), Vector2(x, HANDLE_H - 1.0)]), Color("3c4a3c"))
	var used: float = _used()
	var foot: String = "Right of way %.1f m  •  strips %.1f m" % [row_m, used]
	if used > row_m + 0.01:
		foot += "  •  %.1f m too wide" % (used - row_m)
	if not mirror:
		foot += "  •  ◀ left  |  right ▶"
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
