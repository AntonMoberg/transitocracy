extends Polygon2D
## Fades everything outside the current level's area so neighbors read as context.

var map
var outline_halo := Line2D.new()
var outline := Line2D.new()


func _ready() -> void:
	name = "FocusMask"
	color = Color(0.93, 0.94, 0.92, 0.7)
	invert_enabled = true
	invert_border = 6000.0 # km; covers the whole view at every level
	z_index = 99 # above terrain and roads, below labels and interactive overlays
	visible = false
	# A dark outline with a light halo marks the edge of the current area.
	for line in [outline_halo, outline]:
		line.closed = true
		line.joint_mode = Line2D.LINE_JOINT_ROUND
		line.antialiased = true
		add_child(line)
	outline_halo.default_color = Color(1, 1, 1, 0.75)
	outline.default_color = Color("26363c")


func show_area(area) -> void:
	if area == null or area.kind == "State" or area.polygon_km.size() < 3:
		visible = false
		return
	polygon = area.polygon_km
	outline_halo.points = area.polygon_km
	outline.points = area.polygon_km
	visible = true
	_sync()


func _process(_delta: float) -> void:
	if visible:
		_sync()


func _sync() -> void:
	if map != null and map.region != null:
		transform = map._screen_transform()
		var pixels_per_km: float = maxf(0.0001, transform.x.length())
		outline.width = 3.0 / pixels_per_km
		outline_halo.width = 7.0 / pixels_per_km
