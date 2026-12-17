extends VBoxContainer
## The Street section tool in the Roads drawer: click a road or a district
## street and edit its strips, from the centre out (the other side mirrors
## them), within its right of way: car lanes, bus lanes, a tram track pair,
## parking, bike lanes, verges, sidewalks and reserve lawn. The diagram, cost
## and capacity follow each change; Apply builds it (SectionEdits) and Undo
## takes it back. A road widened past its right of way takes land as a new
## road does.

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const SectionEdits = preload("res://scripts/simulation/section_edits.gd")

const TITLE := "Street section"
## Strip colours in the diagram (and the legend).
const COLORS := {
	Section.MEDIAN: Color("9aa79a"), Section.CAR: Color("5d6670"), Section.BUS: Color("b8433a"), Section.TRAM: Color("8a6d3b"),
	Section.PARKING: Color("7f8a94"), Section.BIKE: Color("3f8f5a"), Section.KERB: Color("d8d6cf"), Section.VERGE: Color("8fbf73"),
	Section.SIDEWALK: Color("cfcabd"), Section.RESERVE: Color("b5d69b"),
}
const NAMES := {
	Section.MEDIAN: "Median", Section.CAR: "Car lane", Section.BUS: "Bus lane", Section.TRAM: "Tram track", Section.PARKING: "Parking",
	Section.BIKE: "Bike lane", Section.KERB: "Kerb", Section.VERGE: "Verge", Section.SIDEWALK: "Sidewalk", Section.RESERVE: "Reserve lawn",
}
## Width a new strip of each kind starts at, in metres.
const DEFAULT_M := {
	Section.MEDIAN: 0.35, Section.CAR: Section.LANE_M, Section.BUS: Section.LANE_M, Section.TRAM: Section.TRAM_M, Section.PARKING: Section.PARKING_M,
	Section.BIKE: Section.BIKE_M, Section.KERB: Section.KERB_M, Section.VERGE: 0.8, Section.SIDEWALK: 1.5, Section.RESERVE: 1.0,
}

## main.gd: provides region, set_street_section(target, id) and _format_count().
var host
## {"link_id": id} or {"neighborhood_id": n, "edge_id": e}; {} for none.
var target: Dictionary = {}
## The draft: [[kind, m], ...] from the centre out, and its right of way.
var strips: Array = []
var row_m := 0.0
var original := ""

var status: Label
var diagram: Control
var list: VBoxContainer
var row_spin: SpinBox
var summary: Label
var apply_button: Button
var reset_button: Button
var add_selector: OptionButton
var _building := false


func _ready() -> void:
	add_theme_constant_override("separation", 6)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.add_theme_color_override("font_color", GameHUD.MUTED)
	add_child(status)
	diagram = Control.new()
	diagram.custom_minimum_size = Vector2(0, 54)
	diagram.draw.connect(_draw_diagram)
	add_child(diagram)
	var row_line := HBoxContainer.new()
	var row_title := Label.new()
	row_title.text = "Right of way"
	row_line.add_child(row_title)
	row_spin = SpinBox.new()
	row_spin.min_value = 6.0
	row_spin.max_value = 60.0
	row_spin.step = 0.5
	row_spin.suffix = "m"
	row_spin.tooltip_text = "The land the street holds. Strips must fit in it; past the land it holds now, a road takes land as a new road does."
	row_spin.value_changed.connect(func(value: float) -> void:
		if not _building:
			row_m = value
			_changed())
	row_line.add_child(row_spin)
	add_child(row_line)
	list = VBoxContainer.new()
	list.add_theme_constant_override("separation", 2)
	add_child(list)
	var add_line := HBoxContainer.new()
	add_selector = OptionButton.new()
	add_selector.focus_mode = Control.FOCUS_NONE
	for kind in Section.KINDS:
		add_selector.add_item(NAMES[kind])
	add_selector.select(Section.KINDS.find(Section.BUS))
	add_line.add_child(add_selector)
	var add_button := Button.new()
	add_button.text = "Add strip"
	add_button.focus_mode = Control.FOCUS_NONE
	add_button.tooltip_text = "Add a strip of this kind each side, where it usually goes"
	add_button.pressed.connect(func() -> void: add_strip(Section.KINDS[add_selector.selected]))
	add_line.add_child(add_button)
	add_child(add_line)
	summary = Label.new()
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(summary)
	var buttons := HBoxContainer.new()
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
	_refresh()


func set_active(on: bool) -> void:
	visible = on
	if not on:
		target = {}
	_refresh()


## Esc: let go of the street. Whether there was one.
func deselect() -> bool:
	var had: bool = not target.is_empty()
	target = {}
	_refresh()
	return had


## Starts editing a street (a road link or a district street).
func select(chosen: Dictionary) -> void:
	target = chosen.duplicate()
	var info: Dictionary = SectionEdits.target_info(host.region, target) if not target.is_empty() else {"ok": false}
	if not info.ok:
		target = {}
		_refresh()
		return
	original = info.section
	strips = Section.strips(original).duplicate(true)
	row_m = Section.row_m(original)
	_refresh()


## The draft as a section id.
func draft() -> String:
	if target.is_empty():
		return ""
	var id: String = Section.encode(row_m, strips)
	# Unchanged strips keep the street's own id (a preset stays a preset).
	if Section.strips(original) == Section.of(id).strips:
		return original if is_equal_approx(row_m, Section.row_m(original)) else Section.with_row(original, row_m)
	return id


## Puts a strip of `kind` each side where it usually goes: lanes beside the
## other lanes (a bus lane at the kerb, a tram pair beside the middle),
## parking and bike lanes at the kerb, the rest at the edge.
func add_strip(kind: String) -> void:
	if target.is_empty():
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
	_changed()


func remove_strip(index: int) -> void:
	strips.remove_at(index)
	_changed()


func move_strip(index: int, step: int) -> void:
	var other: int = index + step
	if other < 0 or other >= strips.size():
		return
	var moved: Array = strips[index]
	strips[index] = strips[other]
	strips[other] = moved
	_changed()


func set_kind(index: int, kind: String) -> void:
	strips[index] = [kind, DEFAULT_M[kind] if strips[index][0] != kind else strips[index][1]]
	_changed()


func set_width(index: int, metres: float) -> void:
	strips[index] = [strips[index][0], metres]
	_changed(false)


func apply() -> void:
	var preview: Dictionary = _preview()
	if preview.get("ok", false):
		host.set_street_section(target, draft())


func _after_last(kinds: Array, among: Array) -> int:
	var at := 0
	for index in range(kinds.size()):
		if kinds[index] in among or kinds[index] == Section.MEDIAN:
			at = index + 1
	return at


func _changed(rebuild_list: bool = true) -> void:
	if rebuild_list:
		_refresh()
	else:
		_refresh_summary()


func _preview() -> Dictionary:
	if target.is_empty() or host.region == null:
		return {}
	return SectionEdits.preview(host.region, target, draft())


func _refresh() -> void:
	if status == null:
		return
	_building = true
	for child in list.get_children():
		child.queue_free()
	var editing: bool = not target.is_empty()
	diagram.visible = editing
	row_spin.get_parent().visible = editing
	add_selector.get_parent().visible = editing
	apply_button.get_parent().visible = editing
	if not editing:
		status.text = "Click a road or street to edit its section: lanes, bus lanes, tram tracks, parking, bike lanes and walks."
		summary.text = ""
		_building = false
		return
	var info: Dictionary = SectionEdits.target_info(host.region, target)
	status.text = "%s  •  %s  •  centre out, mirrored each side" % [info.get("name", ""), info.get("road_class", "")]
	row_spin.value = row_m
	for index in range(strips.size()):
		list.add_child(_strip_row(index))
	_building = false
	_refresh_summary()


func _strip_row(index: int) -> Control:
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 3)
	var swatch := ColorRect.new()
	swatch.color = COLORS[strips[index][0]]
	swatch.custom_minimum_size = Vector2(10, 10)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(swatch)
	var kind := OptionButton.new()
	kind.focus_mode = Control.FOCUS_NONE
	for option in Section.KINDS:
		kind.add_item(NAMES[option])
	kind.select(Section.KINDS.find(strips[index][0]))
	kind.item_selected.connect(func(chosen: int) -> void: set_kind(index, Section.KINDS[chosen]))
	line.add_child(kind)
	var width := SpinBox.new()
	width.min_value = 0.1
	width.max_value = 12.0
	width.step = 0.05
	width.suffix = "m"
	width.value = float(strips[index][1])
	width.custom_minimum_size.x = 82
	width.value_changed.connect(func(value: float) -> void:
		if not _building:
			set_width(index, value))
	line.add_child(width)
	for step in [-1, 1]:
		var move := Button.new()
		move.text = "◀" if step < 0 else "▶"
		move.focus_mode = Control.FOCUS_NONE
		move.tooltip_text = "Move towards the middle" if step < 0 else "Move towards the edge"
		move.disabled = index + step < 0 or index + step >= strips.size()
		move.pressed.connect(move_strip.bind(index, step))
		line.add_child(move)
	var remove := Button.new()
	remove.text = "✕"
	remove.focus_mode = Control.FOCUS_NONE
	remove.tooltip_text = "Remove this strip"
	remove.pressed.connect(remove_strip.bind(index))
	line.add_child(remove)
	return line


func _refresh_summary() -> void:
	diagram.queue_redraw()
	var preview: Dictionary = _preview()
	if preview.is_empty():
		summary.text = ""
		apply_button.disabled = true
		return
	var before: Dictionary = preview.get("capacity_before", {})
	var after: Dictionary = preview.get("capacity_after", {})
	var lines: Array = []
	lines.append("Cars: %s → %s an hour each way" % [host._format_count(roundi(before.get("cars", 0.0))), host._format_count(roundi(after.get("cars", 0.0)))])
	if float(before.get("riders", 0.0)) > 0.0 or float(after.get("riders", 0.0)) > 0.0:
		lines.append("Own transit lanes: %s → %s riders an hour each way" % [host._format_count(roundi(before.get("riders", 0.0))), host._format_count(roundi(after.get("riders", 0.0)))])
	var used := 0.0
	for strip in strips:
		if strip[0] != Section.RESERVE:
			used += float(strip[1])
	lines.append("Strips %.1f m of %.1f m" % [used * 2.0, row_m])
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
		lines.append(String(preview.get("reason", "")))
	summary.text = "\n".join(lines)
	apply_button.disabled = not preview.get("ok", false)
	reset_button.disabled = draft() == original


## The whole street across: the strips mirrored about the centre, the
## right of way's edges marked.
func _draw_diagram() -> void:
	var size: Vector2 = diagram.size
	var used := 0.0
	for strip in strips:
		used += float(strip[1])
	var half: float = maxf(used, row_m * 0.5)
	if half <= 0.0:
		return
	var scale: float = (size.x - 8.0) / (half * 2.0)
	var middle: float = size.x * 0.5
	var top := 6.0
	var height: float = size.y - 18.0
	diagram.draw_rect(Rect2(middle - row_m * 0.5 * scale, top - 3.0, row_m * scale, height + 6.0), Color(0.85, 0.9, 0.8, 0.5))
	for side in [-1.0, 1.0]:
		var at := 0.0
		for strip in strips:
			var width: float = float(strip[1])
			var x0: float = middle + side * at * scale
			var x1: float = middle + side * (at + width) * scale
			diagram.draw_rect(Rect2(minf(x0, x1), top, absf(x1 - x0), height), COLORS[strip[0]])
			if strip[0] in Section.MOVING and absf(x1 - x0) > 6.0:
				var arrow: String = "▲" if side > 0.0 else "▼"
				if strip[0] == Section.TRAM:
					arrow = "═"
				diagram.draw_string(get_theme_default_font(), Vector2((x0 + x1) * 0.5 - 4.0, top + height * 0.5 + 5.0), arrow, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(1, 1, 1, 0.85))
			at += width
	for edge in [-1.0, 1.0]:
		var x: float = middle + edge * row_m * 0.5 * scale
		diagram.draw_line(Vector2(x, top - 4.0), Vector2(x, top + height + 4.0), Color("3c4a3c"), 1.5)
	diagram.draw_string(get_theme_default_font(), Vector2(4.0, size.y - 1.0), "Right of way %.1f m" % row_m, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, GameHUD.MUTED)
