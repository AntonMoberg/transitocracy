extends VBoxContainer
## The Signs & lights tool in the Roads drawer: click a junction in the city and
## choose how it is controlled, or hand it back to the automatic rules
## (JunctionTypes). Every junction shows as a disc in its control's colour;
## those the player chose have a dark ring. Works in both views of the city.

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")

const TITLE := "Signs & lights"
const PICK_PIXELS := 22.0
const COLORS := {
	Junctions.SIGNALS: Color("2f9e5b"), Junctions.ALL_STOP: Color("c8372d"), Junctions.STOP: Color("ea8a35"),
	Junctions.YIELD: Color("ecca3d"),
}
const TIPS := {
	Junctions.SIGNALS: "Traffic lights: best where two busy roads cross",
	Junctions.ALL_STOP: "Everyone stops, first come first served: fair, but slow when busy",
	Junctions.STOP: "The side road stops; the main road flows on",
	Junctions.YIELD: "The side road gives way without having to stop",
}

## main.gd: provides city_view, transit_pick_km() and set_junction_control().
var host
## Junctions in km; INF for none.
var selected_km := Vector2.INF
var hovered_km := Vector2.INF

var status: Label
var buttons: Dictionary = {}
var automatic: Button
var swap: Button
var shown_key := 0


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.add_theme_color_override("font_color", GameHUD.MUTED)
	add_child(status)
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 6)
	row.add_theme_constant_override("v_separation", 6)
	add_child(row)
	for control in Junctions.CHOICES:
		var button := Button.new()
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.icon = host._swatch(COLORS[control])
		button.tooltip_text = TIPS[control]
		button.pressed.connect(choose.bind(control))
		row.add_child(button)
		buttons[control] = button
	var more := HBoxContainer.new()
	more.add_theme_constant_override("separation", 6)
	add_child(more)
	automatic = Button.new()
	automatic.text = "Automatic"
	automatic.focus_mode = Control.FOCUS_NONE
	automatic.tooltip_text = "Let the town decide from the streets that meet here"
	automatic.pressed.connect(choose.bind(""))
	more.add_child(automatic)
	swap = Button.new()
	swap.text = "Swap priority"
	swap.focus_mode = Control.FOCUS_NONE
	swap.tooltip_text = "Let the other road go first (with lights: the longer green)"
	swap.pressed.connect(swap_priority)
	more.add_child(swap)
	_refresh()


func set_active(on: bool) -> void:
	visible = on
	selected_km = Vector2.INF
	hovered_km = Vector2.INF
	shown_key = 0


func _process(_delta: float) -> void:
	if visible:
		_refresh()


## The lanes of the city in view, which know its junctions; null until they are
## laid out.
func _lanes():
	var view = host.city_view
	if view == null or not view.visible or view.cars_node == null or not view.cars_node.visible:
		return null
	return view.cars_node.lanes


func _node_at(point_km: Vector2, reach_km: float) -> int:
	var lanes = _lanes()
	if lanes == null or not point_km.is_finite():
		return -1
	return lanes.pick((point_km - host.city_view.origin_km) * 1000.0, reach_km * 1000.0)


func _pick(world: Vector2) -> Vector2:
	var node: int = _node_at(world, maxf(0.012, host.transit_pick_km() * PICK_PIXELS))
	return Vector2.INF if node < 0 else host.city_view.origin_km + _lanes().node_points[node] * 0.001


func hover(world: Vector2) -> void:
	hovered_km = _pick(world)


func click(world: Vector2) -> void:
	selected_km = _pick(world)
	_refresh()


## Esc: let go of the junction first. Whether there was one.
func deselect() -> bool:
	var had: bool = selected_km.is_finite()
	selected_km = Vector2.INF
	return had


func choose(control: String) -> void:
	var node: int = _node_at(selected_km, Junctions.MATCH_KM)
	shown_key = 0 # the pressed button shows the junction's state again
	if node < 0:
		return
	var lanes = _lanes()
	if control.is_empty() and lanes.node_chosen[node] == 0 or control == lanes.node_control[node] and lanes.node_chosen[node] == 1:
		return
	# Keep a priority the player set when changing between signs.
	var main: Vector2 = Junctions.choice_at(host.region, selected_km).get("main", Vector2.ZERO)
	host.set_junction_control(selected_km, control, main if not control.is_empty() else Vector2.ZERO, "Junction: %s" % (control if not control.is_empty() else "Automatic"))


func swap_priority() -> void:
	var node: int = _node_at(selected_km, Junctions.MATCH_KM)
	if node < 0:
		return
	var lanes = _lanes()
	var other: Vector2 = lanes.side_direction(node)
	if other != Vector2.ZERO:
		host.set_junction_control(selected_km, lanes.node_control[node], other, "Junction: swap priority")


func _refresh() -> void:
	var lanes = _lanes()
	var node: int = _node_at(selected_km, Junctions.MATCH_KM)
	var wait: int = roundi(host.city_view.cars_node.node_wait(node)) if node >= 0 else -1
	var key: int = hash([lanes.get_instance_id() if lanes != null else 0, lanes.revision if lanes != null else 0, node, wait])
	if key == shown_key:
		return
	shown_key = key
	var tee: bool = node >= 0 and lanes.node_arms[node].size() == 3
	var names := {Junctions.SIGNALS: "Traffic lights", Junctions.ALL_STOP: "All-way stop" if not tee else "3-way stop", Junctions.STOP: "2-way stop" if not tee else "Side street stops", Junctions.YIELD: "2-way yield" if not tee else "Side street yields"}
	if node >= 0 and lanes.node_arms[node].size() == 4:
		names[Junctions.ALL_STOP] = "4-way stop"
	for control in buttons:
		buttons[control].text = names[control]
		buttons[control].disabled = node < 0
		buttons[control].set_pressed_no_signal(node >= 0 and lanes.node_control[node] == control)
	automatic.disabled = node < 0 or lanes.node_chosen[node] == 0
	swap.disabled = node < 0 or not lanes.node_control[node] in [Junctions.STOP, Junctions.YIELD, Junctions.SIGNALS] or lanes.side_direction(node) == Vector2.ZERO
	if lanes == null:
		status.text = "Finding the junctions…"
	elif node < 0:
		status.text = "Click a junction to choose its signs or lights. Dark rings: chosen by you."
	else:
		var text: String = "%s  •  %s" % [names[lanes.node_control[node]], "chosen by you" if lanes.node_chosen[node] == 1 else "automatic"]
		if not swap.disabled:
			text += "  •  %s goes first" % _compass(lanes.node_main[node])
		if wait >= 0:
			text += "  •  average wait now %d s" % wait
		status.text = text


static func _compass(direction: Vector2) -> String:
	var step: int = posmod(roundi(direction.angle() / (PI / 4.0)), 4)
	return ["East–west road", "Northwest–southeast road", "North–south road", "Northeast–southwest road"][step]
