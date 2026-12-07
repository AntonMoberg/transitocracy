extends Polygon2D
## Fades everything outside the current level's area so neighbors read as context.

var map


func _ready() -> void:
	name = "FocusMask"
	color = Color(0.94, 0.95, 0.93, 0.62)
	invert_enabled = true
	invert_border = 6000.0 # km; covers the whole view at every level
	z_index = 99 # above terrain and roads, below labels and interactive overlays
	visible = false


func show_area(area) -> void:
	if area == null or area.kind == "State" or area.polygon_km.size() < 3:
		visible = false
		return
	polygon = area.polygon_km
	visible = true
	_sync()


func _process(_delta: float) -> void:
	if visible:
		_sync()


func _sync() -> void:
	if map != null and map.region != null:
		transform = map._screen_transform()
