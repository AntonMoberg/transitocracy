extends Control

signal section_selected(section: String)
signal inspector_closed
signal safe_area_changed(insets: Vector4)
signal info_view_selected(view: String)

const PAPER = Color("f7f8f3")
const INK = Color("344957")
const MUTED = Color("667d83")
const ACCENT = Color("287b88")
const FOOTER_HEIGHT = 80.0

var section := ""
var footer: PanelContainer
var clock_slot: VBoxContainer
var status_slot: VBoxContainer
var population_label: Label
var funds_button: Button
var inspector_panel: PanelContainer
var inspector_body: VBoxContainer
var inspector_scroll: ScrollContainer
var drawers: Dictionary = {}
## Panels on the left for what an open section's tools show (add_side_panel).
var side_panels: Dictionary = {}
var layout_queued := false
var slots: Dictionary = {}
var section_buttons: Dictionary = {}
var tool_buttons: Dictionary = {}
var map_buttons: Dictionary = {}
var trips_toggle: CheckButton
var undo_button: Button
var breadcrumb: Control
var minimap: Control
var hover_card: Control
## Info view toggles under the breadcrumb, with the active view's legend.
var info_bar: VBoxContainer
var info_buttons: Dictionary = {}
var info_legend: VBoxContainer
## The district shapes strip above the footer while Zoning is open: main
## fills shape_row with buttons and puts its status in shape_status.
var shape_bar: PanelContainer
var shape_row: HBoxContainer
var shape_status: Label
## The Zoning drawer (parks, policies) opens from the shape bar.
var zoning_details_button: Button
var demand_meter: Control
const SHAPE_BAR_HEIGHT = 92.0
const SIDE_WIDTH = 410.0 # a side panel (add_side_panel)


## Demand for new homes and jobs (GrowthDirector.demand): two bars, 0..1.
class DemandMeter extends Control:
	var values: Dictionary = {}
	func _draw() -> void:
		var font := get_theme_default_font()
		var rows := [["Homes", "homes", Color("4f9a6e")], ["Jobs", "jobs", Color("c58a3a")]]
		for index in range(rows.size()):
			var top: float = 2.0 + float(index) * 18.0
			var value: float = clampf(float(values.get(rows[index][1], 0.0)), 0.0, 1.0)
			draw_string(font, Vector2(0, top + 12), rows[index][0] + " demand", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("344957"))
			var bar := Rect2(96, top + 2, size.x - 98, 12)
			draw_rect(bar, Color("e3e9e6"))
			draw_rect(Rect2(bar.position, Vector2(bar.size.x * value, bar.size.y)), rows[index][2])
			draw_rect(bar, Color("c9d5d1"), false, 1.0)


## A district shape on a toolbar button: its outline and a sketch of its
## streets, fitted to the button.
class ShapeGlyph extends Control:
	var outline := PackedVector2Array()
	var streets: Array = []
	var tint := Color("dbe9e1")
	func _draw() -> void:
		if outline.size() < 3: return
		var low := Vector2(INF, INF)
		var high := Vector2(-INF, -INF)
		for point in outline:
			low = low.min(point); high = high.max(point)
		var span: Vector2 = (high - low).max(Vector2(0.001, 0.001))
		var scale: float = minf((size.x - 4.0) / span.x, (size.y - 4.0) / span.y)
		var offset: Vector2 = (size - span * scale) * 0.5
		var fit := func(point: Vector2) -> Vector2: return offset + (point - low) * scale
		var shape := PackedVector2Array()
		for point in outline: shape.append(fit.call(point))
		draw_colored_polygon(shape, tint)
		for street in streets:
			var line := PackedVector2Array()
			for point in street: line.append(fit.call(point))
			draw_polyline(line, Color("8fb5b3"), 1.0, true)
		shape.append(shape[0])
		draw_polyline(shape, Color("287b88"), 1.6, true)


class Glyph extends Control:
	var kind := ""
	func _draw() -> void:
		var c := Color("287b88")
		# Drawn on a 26 x 26 grid, scaled to fit and centred.
		var s: float = minf(size.x, size.y) / 26.0
		draw_set_transform((size - Vector2(26, 26) * s) * 0.5, 0.0, Vector2(s, s))
		match kind:
			"Roads":
				draw_line(Vector2(6,2),Vector2(2,23),c,2,true)
				draw_line(Vector2(18,2),Vector2(22,23),c,2,true)
				for y in [3,11,19]: draw_line(Vector2(12,y),Vector2(12,y+4),c,1.5,true)
			"Zoning":
				for i in range(3):
					for j in range(3): draw_rect(Rect2(2+i*8,2+j*8,5,5),c,false,1.3)
			"Map":
				for y in [4,10,16]: draw_polyline(PackedVector2Array([Vector2(2,y+3),Vector2(12,y-2),Vector2(23,y+3),Vector2(12,y+8),Vector2(2,y+3)]),c,1.5,true)
			"Transit":
				draw_rect(Rect2(4,3,18,16),c,false,1.6)
				draw_line(Vector2(4,11),Vector2(22,11),c,1.4,true)
				draw_circle(Vector2(8,22),2.2,c)
				draw_circle(Vector2(18,22),2.2,c)
			"Statistics":
				for i in range(3): draw_rect(Rect2(3+i*8,20-i*6,4,5+i*6),c)
				draw_line(Vector2(1,25),Vector2(25,25),c,1.2,true)


func _ready() -> void:
	name = "GameHUD"
	z_index = 300
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = make_theme()
	_build_footer()
	_build_shape_bar()
	for title in ["Roads","Transit","Zoning","Map","Statistics","Menu"]:
		_build_drawer(title)
	_build_inspector()
	resized.connect(_layout)
	_layout()


static func style(color: Color = PAPER, padding: int = 12) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.border_color = Color("d4dfdc")
	box.set_border_width_all(1)
	box.set_corner_radius_all(8)
	box.set_content_margin_all(padding)
	box.shadow_color = Color(0.15,0.23,0.25,0.08)
	box.shadow_size = 4
	return box


static func make_theme() -> Theme:
	var result := Theme.new()
	result.default_font_size = 14
	for kind in ["Label","Button","OptionButton","CheckBox","CheckButton","LineEdit","SpinBox","ItemList","RichTextLabel","PopupMenu"]:
		for key in ["font_color","font_hover_color","font_pressed_color","font_focus_color","default_color"]:
			result.set_color(key,kind,INK)
		result.set_color("font_disabled_color",kind,Color("8d9c9d"))
		result.set_color("font_selected_color",kind,INK)
	for kind in ["Button","OptionButton","LineEdit"]:
		for state in ["normal","hover","pressed","disabled"]:
			var box := style({"normal":Color("edf1ed"),"hover":Color("e1eeea"),"pressed":Color("cfe5df"),"disabled":Color("eff1ed")}[state],7)
			box.shadow_size = 0
			result.set_stylebox(state,kind,box)
		var focus := style(Color(0,0,0,0),7)
		focus.border_color = ACCENT
		result.set_stylebox("focus",kind,focus)
	for kind in ["PanelContainer","PopupPanel","PopupMenu","ItemList"]:
		result.set_stylebox("panel",kind,style())
	result.set_stylebox("selected", "ItemList", style(Color("d8eae4"),2))
	result.set_stylebox("selected_focus", "ItemList", style(Color("cfe5df"),2))
	result.set_color("selection_color","RichTextLabel",Color("cfe5df"))
	result.set_color("font_color","TooltipLabel",INK)
	result.set_stylebox("panel","TooltipPanel",style(PAPER,8))
	return result


func _build_footer() -> void:
	footer = PanelContainer.new()
	footer.name = "Toolbar"
	footer.add_theme_stylebox_override("panel",style(PAPER,10))
	footer.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(footer)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation",12)
	footer.add_child(row)
	clock_slot = VBoxContainer.new()
	clock_slot.custom_minimum_size.x = 250
	clock_slot.add_theme_constant_override("separation",4)
	row.add_child(clock_slot)
	row.add_child(VSeparator.new())
	var tools := HBoxContainer.new()
	tools.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tools.alignment = BoxContainer.ALIGNMENT_CENTER
	tools.add_theme_constant_override("separation",5)
	row.add_child(tools)
	for title in ["Roads","Transit","Zoning","Map","Statistics"]:
		var button := Button.new()
		button.name = title
		# Icons only, named in the tooltip, as a city builder's toolbar.
		button.custom_minimum_size = Vector2(58,54) # six fit a 1024 px window
		button.focus_mode = Control.FOCUS_NONE
		button.toggle_mode = true
		button.tooltip_text = title
		tools.add_child(button)
		var glyph := Glyph.new()
		glyph.kind = title
		glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		glyph.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		glyph.offset_left = 12
		glyph.offset_right = -12
		glyph.offset_top = 10
		glyph.offset_bottom = -10
		button.add_child(glyph)
		section_buttons[title] = button
		button.pressed.connect(func(): select_section("" if section==title else title))
	row.add_child(VSeparator.new())
	status_slot = VBoxContainer.new()
	status_slot.custom_minimum_size.x = 165
	row.add_child(status_slot)
	population_label = Label.new()
	population_label.text = "Population —"
	population_label.clip_text = true
	status_slot.add_child(population_label)
	funds_button = Button.new()
	funds_button.text = "Finances"
	funds_button.clip_text = true
	funds_button.focus_mode = Control.FOCUS_NONE
	status_slot.add_child(funds_button)
	undo_button = Button.new()
	undo_button.text = "Undo"
	undo_button.focus_mode = Control.FOCUS_NONE
	undo_button.disabled = true
	undo_button.tooltip_text = "Nothing to undo"
	row.add_child(undo_button)
	var menu := Button.new()
	menu.text = "Menu"
	menu.focus_mode = Control.FOCUS_NONE
	menu.toggle_mode = true
	row.add_child(menu)
	section_buttons.Menu = menu
	menu.pressed.connect(func(): select_section("" if section=="Menu" else "Menu"))


func _build_shape_bar() -> void:
	shape_bar = PanelContainer.new()
	shape_bar.name = "DistrictShapes"
	shape_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	shape_bar.add_theme_stylebox_override("panel", style(PAPER, 8))
	shape_bar.visible = false
	add_child(shape_bar)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	shape_bar.add_child(row)
	var scroll := ScrollContainer.new()
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(scroll)
	shape_row = HBoxContainer.new()
	shape_row.add_theme_constant_override("separation", 5)
	scroll.add_child(shape_row)
	# The demand meter above the status line, in one column.
	var side := VBoxContainer.new()
	side.add_theme_constant_override("separation", 0)
	side.custom_minimum_size.x = 220
	row.add_child(side)
	demand_meter = DemandMeter.new()
	demand_meter.custom_minimum_size = Vector2(150, 40)
	demand_meter.mouse_filter = Control.MOUSE_FILTER_PASS
	side.add_child(demand_meter)
	shape_status = Label.new()
	shape_status.custom_minimum_size.x = 220
	shape_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	shape_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	shape_status.add_theme_font_size_override("font_size", 12)
	shape_status.add_theme_color_override("font_color", MUTED)
	shape_status.max_lines_visible = 2
	side.add_child(shape_status)
	zoning_details_button = Button.new()
	zoning_details_button.text = "Parks &\npolicies"
	zoning_details_button.toggle_mode = true
	zoning_details_button.focus_mode = Control.FOCUS_NONE
	zoning_details_button.add_theme_font_size_override("font_size", 12)
	zoning_details_button.toggled.connect(func(_on: bool) -> void:
		drawers.Zoning.visible = section == "Zoning" and zoning_details_button.button_pressed
		_layout())
	row.add_child(zoning_details_button)


## A toolbar button for a district shape.
func add_shape_button(title: String, tooltip: String, outline: PackedVector2Array, streets: Array, tint: Color = Color("dbe9e1")) -> Button:
	var button := Button.new()
	button.custom_minimum_size = Vector2(62, 72)
	button.focus_mode = Control.FOCUS_NONE
	button.toggle_mode = true
	button.tooltip_text = tooltip
	shape_row.add_child(button)
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	column.offset_top = 4
	column.offset_left = 4
	column.offset_right = -4
	button.add_child(column)
	var glyph := ShapeGlyph.new()
	glyph.outline = outline
	glyph.streets = streets
	glyph.tint = tint
	glyph.name = "Glyph"
	glyph.custom_minimum_size = Vector2(50, 42)
	glyph.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(glyph)
	var label := Label.new()
	label.text = title
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.clip_text = true
	label.add_theme_font_size_override("font_size", 11)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(label)
	return button


## Redraws a shape button's glyph.
func set_shape_glyph(button: Button, outline: PackedVector2Array, streets: Array) -> void:
	var glyph = button.find_child("Glyph", true, false)
	if glyph != null:
		glyph.outline = outline
		glyph.streets = streets
		glyph.queue_redraw()


## The district settings beside the shapes: block size and district size in
## blocks, and the arm of an L or T. Returns {block: OptionButton, width,
## depth, arm: SpinBox}.
func add_shape_settings(block_labels: Array, max_blocks: int) -> Dictionary:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	grid.add_theme_constant_override("v_separation", 1)
	shape_row.add_child(grid)
	var block_title := Label.new()
	block_title.text = "Blocks"
	block_title.add_theme_font_size_override("font_size", 11)
	grid.add_child(block_title)
	var block := OptionButton.new()
	block.focus_mode = Control.FOCUS_NONE
	block.tooltip_text = "Block size: the street spacing inside the district."
	block.add_theme_font_size_override("font_size", 11)
	for text in block_labels:
		block.add_item(text)
	grid.add_child(block)
	var size_title := Label.new()
	size_title.text = "Size"
	size_title.add_theme_font_size_override("font_size", 11)
	grid.add_child(size_title)
	var size_row := HBoxContainer.new()
	size_row.add_theme_constant_override("separation", 2)
	grid.add_child(size_row)
	var spins: Array = []
	for index in range(2):
		var spin := SpinBox.new()
		spin.min_value = 1
		spin.max_value = max_blocks
		spin.step = 1
		spin.custom_minimum_size.x = 58
		spin.tooltip_text = "District size in blocks: %s." % ["width", "depth"][index]
		spin.get_line_edit().add_theme_font_size_override("font_size", 11)
		spin.get_line_edit().focus_mode = Control.FOCUS_CLICK
		size_row.add_child(spin)
		spins.append(spin)
		if index == 0:
			var times := Label.new()
			times.text = "×"
			size_row.add_child(times)
	# The arm on the size row: two rows fit the bar's height.
	var arm_title := Label.new()
	arm_title.text = "  Arm"
	arm_title.add_theme_font_size_override("font_size", 11)
	size_row.add_child(arm_title)
	var arm := SpinBox.new()
	arm.min_value = 1
	arm.max_value = max_blocks - 1
	arm.step = 1
	arm.custom_minimum_size.x = 58
	arm.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	arm.tooltip_text = "L and T: how many blocks thick the legs, stem and bar are."
	arm.get_line_edit().add_theme_font_size_override("font_size", 11)
	arm.get_line_edit().focus_mode = Control.FOCUS_CLICK
	size_row.add_child(arm)
	return {"block": block, "width": spins[0], "depth": spins[1], "arm": arm}


## Right of way for a district's streets, by role, in metres: `roles`
## [[role, title, smallest m, tooltip], ...]. Returns {role: SpinBox}.
## Rows of right-of-way choices in the shape bar, one per role:
## roles [[role, title, [metres, ...], tooltip], ...]. Returns
## {role: {metres: Button}}; the buttons toggle, one pressed per row.
func add_width_settings(roles: Array) -> Dictionary:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	grid.add_theme_constant_override("v_separation", 1)
	grid.add_theme_constant_override("h_separation", 6)
	shape_row.add_child(grid)
	var result: Dictionary = {}
	for role in roles:
		var title := Label.new()
		title.text = role[1]
		title.tooltip_text = role[3]
		title.mouse_filter = Control.MOUSE_FILTER_PASS
		title.add_theme_font_size_override("font_size", 11)
		grid.add_child(title)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 2)
		grid.add_child(row)
		var group := ButtonGroup.new()
		var buttons: Dictionary = {}
		for metres in role[2]:
			var button := Button.new()
			button.text = ("%d" % int(metres)) if is_equal_approx(metres, roundf(metres)) else ("%.1f" % metres)
			button.text += " m"
			button.toggle_mode = true
			button.button_group = group
			button.focus_mode = Control.FOCUS_NONE
			button.custom_minimum_size = Vector2(38, 0)
			button.add_theme_font_size_override("font_size", 10)
			row.add_child(button)
			# Three rows beside the 72 px shape buttons: thin padding.
			for state in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
				var box: StyleBox = button.get_theme_stylebox(state)
				if box != null:
					box = box.duplicate()
					box.content_margin_top = 1
					box.content_margin_bottom = 1
					box.content_margin_left = 3
					box.content_margin_right = 3
					button.add_theme_stylebox_override(state, box)
			button.tooltip_text = "%s on %s of right of way.\n%s" % [role[1], button.text, role[3]]
			buttons[metres] = button
		result[role[0]] = buttons
	return result


func _build_drawer(title: String) -> void:
	var panel := PanelContainer.new()
	panel.name = title+"Drawer"
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.visible = false
	add_child(panel)
	drawers[title] = panel
	var column := VBoxContainer.new()
	panel.add_child(column)
	column.add_child(_heading(title,func(): select_section("")))
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(scroll)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation",8)
	scroll.add_child(body)
	slots[title] = body


func _build_inspector() -> void:
	inspector_panel = PanelContainer.new()
	inspector_panel.name = "Inspector"
	inspector_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	inspector_panel.visible = false
	add_child(inspector_panel)
	var column := VBoxContainer.new()
	inspector_panel.add_child(column)
	column.add_child(_heading("Details",func(): hide_inspector(); inspector_closed.emit()))
	inspector_body = VBoxContainer.new()
	inspector_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(inspector_body)


func _heading(title: String, close: Callable) -> HBoxContainer:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = title.to_upper()
	label.add_theme_font_size_override("font_size",12)
	label.add_theme_color_override("font_color",ACCENT)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	var button := Button.new()
	button.text = "×"
	button.tooltip_text = "Close • Escape"
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(close)
	row.add_child(button)
	return row


## A panel on the left, under the info buttons, for what a section's tools
## show and set, open while the section is; it is as tall as its content
## (scrolling past the screen). Returns its body.
func add_side_panel(title: String) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.name = title + "Side"
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.visible = false
	add_child(panel)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 8)
	scroll.add_child(body)
	body.minimum_size_changed.connect(_queue_layout)
	if slots.has(title):
		slots[title].minimum_size_changed.connect(_queue_layout)
	side_panels[title] = panel
	slots[title + "Side"] = body
	_layout()
	return body


## Whether a section's side panel shows: open with its section, while
## anything in it shows.
func _side_open(key: String) -> bool:
	return key == section and slots[key + "Side"].get_children().any(func(child: Node) -> bool: return child is Control and child.visible)


## Lay out again once this frame's changes are in (a panel's content grew).
func _queue_layout() -> void:
	if not layout_queued:
		layout_queued = true
		(func() -> void:
			layout_queued = false
			_layout()).call_deferred()


## Places the level navigation widgets (breadcrumb, minimap, hover card) on the HUD.
func attach_navigation(crumbs: Control, overview: Control, card: Control) -> void:
	breadcrumb = crumbs
	minimap = overview
	hover_card = card
	for widget in [crumbs, overview, card]:
		add_child(widget)
	crumbs.resized.connect(_layout)
	_layout()


## One toggle per info view (key hint in the tooltip); pressing the active one
## turns it off. The legend of the active view sits underneath.
func build_info_bar(views: Array, tips: Dictionary, keys: Array) -> void:
	info_bar = VBoxContainer.new()
	info_bar.name = "InfoViews"
	info_bar.add_theme_constant_override("separation", 6)
	info_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(info_bar)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	info_bar.add_child(row)
	for index in range(views.size()):
		var view: String = views[index]
		var button := Button.new()
		button.text = view
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.tooltip_text = "%s  •  key %s" % [tips[view], OS.get_keycode_string(keys[index])]
		button.add_theme_font_size_override("font_size", 13)
		button.pressed.connect(func() -> void: info_view_selected.emit(view if button.button_pressed else ""))
		row.add_child(button)
		info_buttons[view] = button
	var legend_panel := PanelContainer.new()
	legend_panel.add_theme_stylebox_override("panel", style(PAPER, 8))
	legend_panel.visible = false
	info_bar.add_child(legend_panel)
	info_legend = VBoxContainer.new()
	info_legend.add_theme_constant_override("separation", 3)
	legend_panel.add_child(info_legend)
	info_bar.resized.connect(_layout)
	_layout()


## Mark the active view and show its legend ({title, entries: [[colour, text]], note}).
func show_info_view(view: String, legend: Dictionary) -> void:
	if info_bar == null:
		return
	for key in info_buttons:
		info_buttons[key].set_pressed_no_signal(key == view)
	for child in info_legend.get_children():
		info_legend.remove_child(child)
		child.queue_free()
	info_legend.get_parent().visible = not view.is_empty() and not legend.is_empty()
	if legend.is_empty():
		return
	var title := Label.new()
	title.text = String(legend.title).to_upper()
	title.add_theme_font_size_override("font_size", 11)
	title.add_theme_color_override("font_color", ACCENT)
	info_legend.add_child(title)
	for entry in legend.entries:
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 6)
		var swatch := ColorRect.new()
		swatch.color = Color(entry[0], 1.0)
		swatch.custom_minimum_size = Vector2(14, 14)
		line.add_child(swatch)
		var text := Label.new()
		text.text = String(entry[1])
		text.add_theme_font_size_override("font_size", 12)
		line.add_child(text)
		info_legend.add_child(line)
	if not String(legend.get("note", "")).is_empty():
		var note := Label.new()
		note.text = legend.note
		note.add_theme_font_size_override("font_size", 11)
		note.add_theme_color_override("font_color", MUTED)
		note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		note.custom_minimum_size.x = 180
		info_legend.add_child(note)
	info_legend.get_parent().reset_size()
	info_bar.reset_size()


## Shows only the toolbar sections that belong to the current level.
func set_sections(available: Array) -> void:
	for key in section_buttons:
		if key != "Menu":
			section_buttons[key].visible = key in available
	if not section.is_empty() and section != "Menu" and section not in available:
		select_section("")


func set_tools(available: Array) -> void:
	for key in tool_buttons:
		tool_buttons[key].visible = key in available


func add_tool(title: String, index: int, group: String, callback: Callable) -> void:
	if not slots.has(group+"Tools"):
		var flow := HFlowContainer.new()
		flow.add_theme_constant_override("h_separation",6)
		flow.add_theme_constant_override("v_separation",6)
		slots[group].add_child(flow)
		slots[group+"Tools"] = flow
	var button := Button.new()
	button.text = title
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.pressed.connect(callback.bind(index))
	slots[group+"Tools"].add_child(button)
	tool_buttons[index] = button


func mark_tool(index: int) -> void:
	for key in tool_buttons: tool_buttons[key].set_pressed_no_signal(key==index)


func select_section(value: String, notify: bool = true) -> void:
	section = value
	for key in drawers: drawers[key].visible = key==value and (key!="Zoning" or zoning_details_button==null or zoning_details_button.button_pressed)
	for key in section_buttons: section_buttons[key].set_pressed_no_signal(key==value)
	if value=="Statistics": inspector_panel.hide()
	_layout()
	if notify: section_selected.emit(value)


func show_inspector() -> void:
	inspector_panel.show()
	if inspector_scroll!=null: inspector_scroll.scroll_vertical = 0
	_layout()


func hide_inspector() -> void:
	inspector_panel.hide()
	_layout()


func _layout() -> void:
	if footer==null: return
	footer.position = Vector2(0,size.y-FOOTER_HEIGHT)
	footer.size = Vector2(size.x,FOOTER_HEIGHT)
	var inspector_width := 400.0 if size.x>=1440 else 360.0
	inspector_panel.position = Vector2(size.x-inspector_width-12,12)
	inspector_panel.size = Vector2(inspector_width,maxf(100,size.y-FOOTER_HEIGHT-36))
	var available_width: float = size.x-24-(inspector_width+12 if inspector_panel.visible else 0.0)
	for key in drawers:
		var width: float = minf(900.0 if key=="Statistics" else (340.0 if key=="Menu" else (440.0 if key=="Transit" else 760.0)),available_width)
		var height: float = minf({"Roads":240.0,"Transit":430.0,"Zoning":220.0,"Map":190.0,"Statistics":420.0,"Menu":340.0}[key],size.y-FOOTER_HEIGHT-24)
		if side_panels.has(key) and _side_open(key):
			# Only tools left in the drawer: as small as they are.
			var tools: Vector2 = slots[key].get_combined_minimum_size()
			width = minf(maxf(300.0, tools.x + 48.0), available_width)
			height = minf(tools.y + 70.0, size.y-FOOTER_HEIGHT-24)
		# Tool drawers open in the middle, over the toolbar's buttons, clear
		# of their side panel.
		var x: float = available_width-width+12 if key=="Menu" else 12.0+(available_width-width)*0.5
		if side_panels.has(key) and _side_open(key):
			x = clampf(x, 12.0 + SIDE_WIDTH + 12.0, maxf(12.0 + SIDE_WIDTH + 12.0, available_width + 12.0 - width))
		drawers[key].position = Vector2(x,size.y-FOOTER_HEIGHT-height-12)
		drawers[key].size = Vector2(width,height)
	var bottom: float = FOOTER_HEIGHT+12
	if shape_bar != null:
		shape_bar.visible = section == "Zoning"
		if shape_bar.visible:
			shape_bar.position = Vector2(12, size.y-FOOTER_HEIGHT-SHAPE_BAR_HEIGHT-12)
			shape_bar.size = Vector2(available_width, SHAPE_BAR_HEIGHT)
			drawers.Zoning.position.y -= SHAPE_BAR_HEIGHT+8
			bottom += SHAPE_BAR_HEIGHT+8
	if not section.is_empty() and section!="Menu" and drawers[section].visible: bottom += drawers[section].size.y+12
	var top := 12.0
	if breadcrumb != null:
		breadcrumb.position = Vector2(12, 12)
		top += breadcrumb.size.y + 8
	if info_bar != null:
		info_bar.position = Vector2(12, top)
		info_bar.size = info_bar.get_combined_minimum_size()
	var left := 12.0
	for key in side_panels:
		var panel: PanelContainer = side_panels[key]
		# Open with its section, while anything in it shows.
		panel.visible = _side_open(key)
		if panel.visible:
			var below: float = top + (info_bar.size.y + 8.0 if info_bar != null else 0.0)
			# Its frame's own margins, and a little more: a panel a pixel short
			# shows a scrollbar, which narrows and so lengthens its text, which
			# grows the panel, which hides the scrollbar, and so on forever.
			var frame: float = panel.get_theme_stylebox("panel").get_minimum_size().y if panel.has_theme_stylebox("panel") else 26.0
			var content: float = slots[key + "Side"].get_combined_minimum_size().y + frame + 4.0
			var room: float = size.y - FOOTER_HEIGHT - 12.0 - below
			var wanted := Vector2(SIDE_WIDTH, clampf(content, 60.0, maxf(60.0, room)))
			panel.position = Vector2(12.0, below)
			if not panel.size.is_equal_approx(wanted):
				panel.size = wanted
			left = 12.0 + SIDE_WIDTH + 12.0
	if minimap != null:
		minimap.position = Vector2(12, size.y - FOOTER_HEIGHT - 12 - minimap.size.y)
		minimap.visible = section.is_empty() or section == "Menu"
	safe_area_changed.emit(Vector4(left,top,inspector_width+24 if inspector_panel.visible else 12.0,bottom))


## Shows a town's demand (GrowthDirector.demand) in the shape bar.
func set_demand(values: Dictionary) -> void:
	if demand_meter == null:
		return
	demand_meter.values = values
	demand_meter.tooltip_text = "Homes: %d%% empty (%d of %d)\nJobs: %d%% of workplaces empty\n%s" % [
		roundi(float(values.get("empty_homes", 0.0)) * 100.0), int(values.get("home_count", 0)) - int(values.get("households", 0)), int(values.get("home_count", 0)),
		roundi(float(values.get("empty_jobs", 0.0)) * 100.0),
		"The town is growing: placed districts open new blocks." if values.get("growing", false) else "Few people want to move in: placed districts wait for demand."]
	demand_meter.queue_redraw()
