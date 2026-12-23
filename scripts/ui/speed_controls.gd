extends HBoxContainer
## Pause plus five game speeds (1×, 5×, 10×, 20×, 100×: Main.PACES), drawn as
## glyphs so they don't depend on font coverage: one arrow more for each.

signal pause_toggled
signal speed_chosen(level: int)

const ACCENT = Color("287b88")
const INK = Color("344957")
const DISABLED = Color("b3c0c0")
const SPEED_NAMES = ["Normal", "Fast", "Faster", "Very fast", "Fastest"]
## What each speed runs at, for its tooltip.
const SPEED_RATES = ["1 min a second", "5 min a second", "10 min a second", "20 min a second", "100 min a second: a day in 14 s"]

var pause_button: Button
var speed_buttons: Array[Button] = []


class Glyph extends Control:
	var triangles := 0 # 0 draws pause bars
	var color := Color("344957")

	func _draw() -> void:
		var h := size.y
		if triangles == 0:
			draw_rect(Rect2(size.x * 0.5 - 6, h * 0.2, 4, h * 0.6), color)
			draw_rect(Rect2(size.x * 0.5 + 2, h * 0.2, 4, h * 0.6), color)
			return
		var width := 7.0 if triangles < 4 else (6.0 if triangles == 4 else 5.0)
		var start := size.x * 0.5 - width * triangles * 0.5
		for i in range(triangles):
			var x := start + i * width
			draw_colored_polygon(PackedVector2Array([Vector2(x, h * 0.2), Vector2(x + width + 1, h * 0.5), Vector2(x, h * 0.8)]), color)


func _ready() -> void:
	add_theme_constant_override("separation", 3)
	pause_button = _make_button(0, "Pause • Space")
	pause_button.pressed.connect(func(): pause_toggled.emit())
	for level in range(SPEED_NAMES.size()):
		var button := _make_button(level + 1, _tip(level))
		button.pressed.connect(func(): speed_chosen.emit(level))
		speed_buttons.append(button)


func _make_button(triangles: int, tooltip: String) -> Button:
	var button := Button.new()
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.custom_minimum_size = Vector2(38, 30)
	button.tooltip_text = tooltip
	var glyph := Glyph.new()
	glyph.triangles = triangles
	glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	glyph.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	button.add_child(glyph)
	add_child(button)
	return button


## level: the active speed; limit: highest speed currently allowed (others are disabled).
func show_state(playing: bool, level: int, limit: int, limit_reason: String = "") -> void:
	pause_button.set_pressed_no_signal(not playing)
	_tint(pause_button, ACCENT if not playing else INK)
	for index in range(speed_buttons.size()):
		var button := speed_buttons[index]
		var allowed := index <= limit
		button.disabled = not allowed
		button.set_pressed_no_signal(playing and index == level)
		button.tooltip_text = _tip(index)
		if not allowed and not limit_reason.is_empty():
			button.tooltip_text += "\n" + limit_reason
		_tint(button, DISABLED if not allowed else (ACCENT if playing and index == level else INK))


func _tip(level: int) -> String:
	return "%s speed (%s) • %d" % [SPEED_NAMES[level], SPEED_RATES[level], level + 1]


func _tint(button: Button, color: Color) -> void:
	var glyph: Glyph = button.get_child(0)
	glyph.color = color
	glyph.queue_redraw()
