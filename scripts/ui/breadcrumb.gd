extends PanelContainer
## "New Meridian › North Coast › Harbor › Old Port": click a crumb to go there,
## use its ▾ to jump to a sibling area.

signal area_chosen(area_id: int)

const GameHUD = preload("res://scripts/ui/game_hud.gd")

var row: HBoxContainer
var hint: Label
var levels


func _ready() -> void:
	name = "Breadcrumb"
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", GameHUD.style(GameHUD.PAPER, 6))
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 0)
	add_child(column)
	row = HBoxContainer.new()
	row.add_theme_constant_override("separation", 2)
	column.add_child(row)
	# Wheel zoom stays inside a level, so say how to move between levels.
	hint = Label.new()
	hint.add_theme_color_override("font_color", GameHUD.MUTED)
	hint.add_theme_font_size_override("font_size", 12)
	column.add_child(hint)


func refresh() -> void:
	for child in row.get_children():
		row.remove_child(child)
		child.queue_free()
	if levels == null or levels.region == null:
		return
	var crumbs: Array[int] = levels.path()
	for index in range(crumbs.size()):
		var id: int = crumbs[index]
		var area = levels.region.jurisdictions[id]
		var current := index == crumbs.size() - 1
		if index > 0:
			var separator := Label.new()
			separator.text = "›"
			separator.add_theme_color_override("font_color", GameHUD.MUTED)
			row.add_child(separator)
		var button := Button.new()
		button.text = area.name
		button.flat = true
		button.focus_mode = Control.FOCUS_NONE
		button.tooltip_text = "%s • %s" % [area.kind, "current view" if current else "open"]
		if current:
			button.add_theme_color_override("font_color", GameHUD.ACCENT)
			button.add_theme_font_size_override("font_size", 15)
		button.pressed.connect(func(): area_chosen.emit(id))
		row.add_child(button)
		var siblings: Array[int] = levels.siblings(id)
		if siblings.size() > 1:
			var menu := MenuButton.new()
			menu.text = "▾"
			menu.flat = true
			menu.focus_mode = Control.FOCUS_NONE
			menu.tooltip_text = "Other %ss" % area.kind.to_lower()
			var popup := menu.get_popup()
			for sibling_id in siblings:
				popup.add_item(levels.region.jurisdictions[sibling_id].name, sibling_id)
				if sibling_id == id:
					popup.set_item_disabled(popup.item_count - 1, true)
			popup.id_pressed.connect(func(chosen: int): area_chosen.emit(chosen))
			row.add_child(menu)
	hint.text = hint_text(levels.child_kind(), crumbs.size() > 1, levels.part_kind())
	size = Vector2.ZERO
	reset_size.call_deferred()


static func hint_text(child_kind: String, can_go_up: bool, part_kind: String = "") -> String:
	var parts: PackedStringArray = []
	if not child_kind.is_empty():
		parts.append("Double-click a %s to open it" % child_kind.to_lower())
	elif not part_kind.is_empty():
		parts.append("Scroll to zoom in · click a %s for details" % part_kind.to_lower())
	if can_go_up:
		parts.append("Backspace goes up")
	return "  ·  ".join(parts)
