extends PanelContainer
## Whole-state overview: regions, the open area and the camera's view. Click to jump.

signal point_chosen(world_point: Vector2)

const GameHUD = preload("res://scripts/ui/game_hud.gd")
const MAP_SIZE = Vector2(220, 150)

var levels
var map
var canvas: Control
## The view's outline on its own layer: moving the camera redraws only this,
## not the state outline (filling it triangulates ~1,700 points, ~6 ms).
var view_canvas: Control
var _last_view := Rect2()


func _ready() -> void:
	name = "Minimap"
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", GameHUD.style(GameHUD.PAPER, 6))
	canvas = Control.new()
	canvas.custom_minimum_size = MAP_SIZE
	canvas.mouse_filter = Control.MOUSE_FILTER_PASS
	canvas.draw.connect(_draw_map)
	canvas.gui_input.connect(_on_input)
	canvas.tooltip_text = "Click to jump there"
	add_child(canvas)
	view_canvas = Control.new()
	view_canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	view_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	view_canvas.draw.connect(_draw_view)
	canvas.add_child(view_canvas)


func _process(_delta: float) -> void:
	if map == null or map.region == null or not visible:
		return
	var view: Rect2 = _view_world_rect()
	if view != _last_view:
		_last_view = view
		view_canvas.queue_redraw()


func refresh() -> void:
	if canvas != null:
		canvas.queue_redraw()
		view_canvas.queue_redraw()


func _transform() -> Transform2D:
	var bounds: Rect2 = levels.region.jurisdictions[0].bounds_km
	var scale: float = minf((MAP_SIZE.x - 8) / bounds.size.x, (MAP_SIZE.y - 8) / bounds.size.y)
	var offset: Vector2 = (MAP_SIZE - bounds.size * scale) * 0.5 - bounds.position * scale
	return Transform2D(Vector2(scale, 0), Vector2(0, scale), offset)


func _view_world_rect() -> Rect2:
	var first: Vector2 = map._screen_to_world(Vector2.ZERO)
	var last: Vector2 = map._screen_to_world(map.size)
	return Rect2(first, last - first).abs()


func _draw_map() -> void:
	if levels == null or levels.region == null:
		return
	var region = levels.region
	var xform := _transform()
	canvas.draw_rect(Rect2(Vector2.ZERO, MAP_SIZE), Color("a9d8e0"))
	var state = region.jurisdictions[0]
	canvas.draw_colored_polygon(xform * state.polygon_km, Color("e4efe3"))
	var current = levels.area()
	if current.kind != "State":
		canvas.draw_colored_polygon(xform * current.polygon_km, Color(GameHUD.ACCENT, 0.35))
	for region_id in region.region_ids:
		var outline: PackedVector2Array = xform * region.jurisdictions[region_id].polygon_km
		outline.append(outline[0])
		canvas.draw_polyline(outline, Color("9fb3b0"), 1.0, true)
	for city_id in region.city_jurisdiction_ids:
		if levels.is_developed(city_id):
			canvas.draw_circle(xform * region.jurisdictions[city_id].center_km, 1.8, GameHUD.INK)


## The view's outline, turned with the map.
func _draw_view() -> void:
	if levels == null or levels.region == null or map == null:
		return
	var xform := _transform()
	var corners := PackedVector2Array()
	for corner in [Vector2.ZERO, Vector2(map.size.x, 0.0), map.size, Vector2(0.0, map.size.y), Vector2.ZERO]:
		corners.append(xform * map._screen_to_world(corner))
	view_canvas.draw_polyline(corners, Color("e0644f"), 1.5, true)


func _on_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT and levels != null and levels.region != null:
		point_chosen.emit(_transform().affine_inverse() * event.position)
		accept_event()
