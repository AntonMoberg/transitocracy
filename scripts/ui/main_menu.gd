extends Control
## Title screen and New Game setup. Owns the world-setup controls so they stay out of the gameplay HUD.

signal start_requested(seed_value: int)
signal continue_requested
signal quit_requested
signal save_requested
signal load_requested
signal delete_save_requested

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const MAX_SEED = 9999999
## Mini-map-style line colors for the decorative backdrop.
const LINE_COLORS = [Color("e0644f"), Color("287b88"), Color("e3a33b"), Color("6c8f3f"), Color("8a6bb8")]

var seed_input: SpinBox
var reroll_button: Button
var start_button: Button
var continue_button: Button
var replace_note: Label
var save_button: Button
var load_button: Button
var delete_save_button: Button
var save_note: Label
var can_continue := false
var rng := RandomNumberGenerator.new()
var _lines: Array = []


func _ready() -> void:
	name = "MainMenu"
	z_index = 500
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = GameHUD.make_theme()
	rng.randomize()
	resized.connect(_build_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", GameHUD.style(GameHUD.PAPER, 32))
	card.custom_minimum_size.x = 460
	center.add_child(card)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	card.add_child(column)

	var title := Label.new()
	title.text = "TRANSITOCRACY"
	title.add_theme_font_size_override("font_size", 38)
	title.add_theme_color_override("font_color", GameHUD.INK)
	column.add_child(title)
	var tagline := Label.new()
	tagline.text = "Design the transit, roads and policy. The state grows around them."
	tagline.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tagline.add_theme_color_override("font_color", GameHUD.MUTED)
	column.add_child(tagline)
	column.add_child(_spacer(10))

	continue_button = _primary("Continue")
	continue_button.pressed.connect(func(): continue_requested.emit())
	column.add_child(continue_button)
	var save_row := HBoxContainer.new()
	save_row.add_theme_constant_override("separation", 6)
	column.add_child(save_row)
	save_button = Button.new()
	save_button.text = "Save state"
	save_button.tooltip_text = "Save this state, as it has grown, to continue it later (Ctrl+S)"
	save_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save_button.pressed.connect(func(): save_requested.emit())
	save_row.add_child(save_button)
	load_button = Button.new()
	load_button.text = "Load saved state"
	load_button.tooltip_text = "Continue the state saved last"
	load_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	load_button.pressed.connect(func(): load_requested.emit())
	save_row.add_child(load_button)
	# Deleting cannot be undone: the first click asks, the second deletes.
	delete_save_button = Button.new()
	delete_save_button.text = "Delete save"
	delete_save_button.tooltip_text = "Delete the saved state"
	delete_save_button.pressed.connect(_on_delete_save_pressed)
	save_row.add_child(delete_save_button)
	save_note = _caption("")
	save_note.visible = false
	column.add_child(save_note)

	column.add_child(_section("NEW STATE"))
	column.add_child(_caption("Seed"))
	var seed_row := HBoxContainer.new()
	seed_row.add_theme_constant_override("separation", 6)
	column.add_child(seed_row)
	seed_input = SpinBox.new()
	seed_input.min_value = 1
	seed_input.max_value = MAX_SEED
	seed_input.step = 1
	seed_input.rounded = true
	seed_input.value = rng.randi_range(1, MAX_SEED)
	seed_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seed_input.tooltip_text = "The same seed always creates the same world"
	seed_row.add_child(seed_input)
	reroll_button = Button.new()
	reroll_button.text = "Random"
	reroll_button.tooltip_text = "Pick a new random seed"
	reroll_button.pressed.connect(reroll_seed)
	seed_row.add_child(reroll_button)
	column.add_child(_spacer(4))
	start_button = _primary("Create state")
	start_button.pressed.connect(func(): start_requested.emit(int(seed_input.value)))
	column.add_child(start_button)
	replace_note = _caption("Creating a new state replaces the current one.")
	column.add_child(replace_note)

	column.add_child(_spacer(8))
	var quit_button := Button.new()
	quit_button.text = "Quit to desktop"
	quit_button.pressed.connect(func(): quit_requested.emit())
	column.add_child(quit_button)
	set_can_continue(false)
	_build_backdrop()


func open(allow_continue: bool, can_load: bool = false) -> void:
	set_can_continue(allow_continue)
	set_can_load(can_load)
	show()
	(continue_button if allow_continue else start_button).grab_focus()


func set_can_continue(value: bool) -> void:
	can_continue = value
	if continue_button == null:
		return
	continue_button.visible = value
	replace_note.visible = value
	save_button.visible = value


## Shows the load and delete buttons while a save exists.
func set_can_load(value: bool) -> void:
	load_button.visible = value
	delete_save_button.visible = value
	_disarm_delete()


func _on_delete_save_pressed() -> void:
	if delete_save_button.get_meta("armed", false):
		_disarm_delete()
		delete_save_requested.emit()
		return
	delete_save_button.set_meta("armed", true)
	delete_save_button.text = "Click again to delete"


func _disarm_delete() -> void:
	delete_save_button.set_meta("armed", false)
	delete_save_button.text = "Delete save"


## A line under the save buttons ("Saved at 21:04", or why saving failed).
func show_save_note(text: String) -> void:
	save_note.text = text
	save_note.visible = not text.is_empty()


func set_busy(busy: bool) -> void:
	seed_input.editable = not busy
	reroll_button.disabled = busy
	start_button.disabled = busy
	save_button.disabled = busy
	load_button.disabled = busy
	delete_save_button.disabled = busy


func reroll_seed() -> void:
	var current := int(seed_input.value)
	var value := current
	while value == current:
		value = rng.randi_range(1, MAX_SEED)
	seed_input.value = value


func _unhandled_key_input(event: InputEvent) -> void:
	if not visible or not event.pressed or event.echo:
		return
	if event.keycode == KEY_ESCAPE and can_continue:
		continue_requested.emit()
		get_viewport().set_input_as_handled()


func _primary(text: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 44
	button.add_theme_font_size_override("font_size", 16)
	for state in ["normal", "hover", "pressed", "focus"]:
		var box := GameHUD.style({"normal": GameHUD.ACCENT, "hover": Color("2f8f9d"), "pressed": Color("216570"), "focus": GameHUD.ACCENT}[state], 8)
		box.shadow_size = 0
		button.add_theme_stylebox_override(state, box)
	for key in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		button.add_theme_color_override(key, Color.WHITE)
	return button


func _section(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 12)
	label.add_theme_color_override("font_color", GameHUD.ACCENT)
	return label


func _caption(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 12)
	label.add_theme_color_override("font_color", GameHUD.MUTED)
	return label


func _spacer(height: float) -> Control:
	var spacer := Control.new()
	spacer.custom_minimum_size.y = height
	return spacer


## Decorative transit lines: 45°/90° segments with station dots, regenerated on resize.
func _build_backdrop() -> void:
	var layout := RandomNumberGenerator.new()
	layout.seed = 7
	_lines.clear()
	var step := 64.0
	for color in LINE_COLORS:
		var point := Vector2(layout.randf_range(0, size.x), layout.randf_range(0, size.y)).snapped(Vector2(step, step))
		var direction := Vector2.from_angle(layout.randi_range(0, 7) * PI / 4).round()
		var points := PackedVector2Array([point])
		for segment in range(9):
			point += direction * step * layout.randi_range(2, 5)
			points.append(point)
			direction = direction.rotated(PI / 4 * (1 if layout.randf() < 0.5 else -1)).round()
		_lines.append([color, points])
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color("eef2ec"))
	for line in _lines:
		var color: Color = line[0]
		color.a = 0.35
		draw_polyline(line[1], color, 10.0, true)
		for index in range(0, line[1].size(), 2):
			draw_circle(line[1][index], 9.0, Color("eef2ec"))
			draw_arc(line[1][index], 9.0, 0, TAU, 24, color, 4.0, true)
