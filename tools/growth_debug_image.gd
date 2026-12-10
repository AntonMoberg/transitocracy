extends SceneTree
## Debug picture of growth inside a drawn arterial loop, independent of the
## map renderer: user://growth_debug_dayN.png shows open blocks (dark, by
## step), planned blocks (pale), open streets (black) and buildings (red when
## built, orange when under construction). Arguments: -- days=10,25,45

const Setup = preload("res://scripts/simulation/region_setup.gd")
const InfillTest = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

const SIZE := 520


func _initialize() -> void:
	var days: Array = [10, 25, 45]
	var seed_value := 8752568
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("days="):
			days = Array(argument.substr(5).split(",")).map(func(v): return int(v))
		elif argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
	var built: Dictionary = Setup.build(seed_value, 0.1)
	var region = built.region
	region.dev_mode = true
	var frame: Rect2 = InfillTest.frame_open_land(region, region.start_city_id, 0, 1.6)
	var view: Rect2 = frame.grow(0.15)
	var flow = built.flow
	var state = built.traffic_state
	var day := 0
	for target in days:
		while day < target:
			var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
			flow = result.flow
			state = result.traffic_state
			day += 1
		var image := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
		image.fill(Color("dfeedd"))
		for neighborhood in region.neighborhoods:
			var layout = neighborhood.street_layout
			if layout == null or not layout.bounds.intersects(view):
				continue
			var plan = neighborhood.development_plan
			var step: int = plan.completed_phase if plan != null else 99
			for block in layout.blocks:
				var open: bool = int(block.phase) <= step
				var color: Color = Color("b9b4aa").lerp(Color("6d675e"), float(block.phase) / maxf(1.0, float(layout.phase_count()))) if open else Color("f3f1ea")
				_fill(image, view, block.polygon, color)
			for building in neighborhood.buildings:
				if building.state == "Planned":
					continue
				for footprint in building.footprints:
					_fill(image, view, footprint, Color("c0392b") if building.state == "Complete" else Color("e67e22"))
			for edge_id in range(layout.edges.size()):
				if layout.phases[edge_id] > step or layout.closed_edges.has(edge_id):
					continue
				var edge: Vector2 = layout.edges[edge_id]
				_line(image, view, layout.nodes[int(edge.x)], layout.nodes[int(edge.y)], Color.BLACK)
		for link in region.road_links:
			for index in range(1, link.points.size()):
				_line(image, view, link.points[index - 1], link.points[index], Color("1f5f99"))
		var path := "user://growth_debug_day%d.png" % target
		image.save_png(path)
		print("SHOT %s" % ProjectSettings.globalize_path(path))
	quit(0)


static func _pixel(view: Rect2, point: Vector2) -> Vector2:
	return (point - view.position) / view.size * float(SIZE)


static func _fill(image: Image, view: Rect2, polygon: PackedVector2Array, color: Color) -> void:
	var screen := PackedVector2Array()
	for point in polygon:
		screen.append(_pixel(view, point))
	var box := Rect2(screen[0], Vector2.ZERO)
	for point in screen:
		box = box.expand(point)
	for y in range(maxi(0, floori(box.position.y)), mini(SIZE, ceili(box.end.y))):
		for x in range(maxi(0, floori(box.position.x)), mini(SIZE, ceili(box.end.x))):
			if Geometry2D.is_point_in_polygon(Vector2(x + 0.5, y + 0.5), screen):
				image.set_pixel(x, y, color)


static func _line(image: Image, view: Rect2, a: Vector2, b: Vector2, color: Color) -> void:
	var from: Vector2 = _pixel(view, a)
	var to: Vector2 = _pixel(view, b)
	var steps: int = maxi(1, ceili(from.distance_to(to)))
	for index in range(steps + 1):
		var point: Vector2 = from.lerp(to, float(index) / float(steps))
		if point.x >= 0 and point.y >= 0 and point.x < SIZE and point.y < SIZE:
			image.set_pixelv(Vector2i(point), color)
