extends PanelContainer
## Small summary that follows the pointer over an area on the map.

const GameHUD = preload("res://scripts/ui/game_hud.gd")

var title: Label
var subtitle: Label
var stats: Label
var hint: Label


func _ready() -> void:
	name = "HoverCard"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	z_index = 50
	add_theme_stylebox_override("panel", GameHUD.style(GameHUD.PAPER, 10))
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 2)
	add_child(column)
	title = _label(column, 16, GameHUD.INK)
	subtitle = _label(column, 12, GameHUD.MUTED)
	stats = _label(column, 13, GameHUD.INK)
	hint = _label(column, 12, GameHUD.ACCENT)
	visible = false


func _label(parent: Control, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	parent.add_child(label)
	return label


func show_at(screen_position: Vector2, heading: String, kind: String, figures: String, action: String) -> void:
	title.text = heading
	subtitle.text = kind
	stats.text = figures
	stats.visible = not figures.is_empty()
	hint.text = action
	hint.visible = not action.is_empty()
	visible = true
	reset_size()
	var bounds: Vector2 = get_parent_area_size()
	var target := screen_position + Vector2(18, 18)
	if target.x + size.x > bounds.x - 8:
		target.x = screen_position.x - size.x - 18
	if target.y + size.y > bounds.y - 90:
		target.y = screen_position.y - size.y - 18
	position = target
