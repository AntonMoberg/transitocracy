extends SceneTree
## Plan of a start town after N days of growth, drawn headless: blocks by
## district (grown ones darker), streets on top. Arguments: -- seed=N
## days=D. Saves user://growth_<seed>.png.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

const SIZE := 1400


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var seed_value := 7
	var days := 120
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
		elif argument.begins_with("days="):
			days = int(argument.substr(5))
	var built: Dictionary = Setup.build(seed_value, 0.1)
	var region = built.region
	var flow = built.flow
	var state = built.traffic_state
	for day in range(days):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
	var city: int = region.start_city_id
	var box := Rect2()
	var districts: Array = []
	for n in region.neighborhoods:
		if n.city_id == city and n.street_layout != null:
			districts.append(n)
			box = n.street_layout.bounds if not box.has_area() else box.merge(n.street_layout.bounds)
	print("%d districts after %d days" % [districts.size(), days])
	box = box.grow(0.1)
	var scale: float = float(SIZE) / maxf(box.size.x, box.size.y)
	var image := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	image.fill(Color("eef3ea"))
	var to_px := func(p: Vector2) -> Vector2: return (p - box.position) * scale
	for n in districts:
		var tint := Color("d9e3cf") if n.initially_developed else Color("e8d9c4")
		for block in n.street_layout.blocks:
			var polygon := PackedVector2Array()
			for p in block.polygon:
				polygon.append(to_px.call(p))
			_fill(image, polygon, Color("bfe3c4") if block.get("park", false) else tint)
	for link in region.road_links:
		for i in range(1, link.points.size()):
			_line(image, to_px.call(link.points[i - 1]), to_px.call(link.points[i]), Color("7d8fa3"), 2)
	for n in districts:
		var layout = n.street_layout
		for edge_id in range(layout.edges.size()):
			var edge: Vector2 = layout.edges[edge_id]
			var color := Color("9aa7b4") if layout.classes[edge_id] == "Local" else Color("6f7f91")
			if layout.closed_edges.has(edge_id):
				color = Color("d0d0d0")
			_line(image, to_px.call(layout.nodes[int(edge.x)]), to_px.call(layout.nodes[int(edge.y)]), color, 1)
		var outline: PackedVector2Array = layout.polygon
		for i in range(outline.size()):
			_line(image, to_px.call(outline[i]), to_px.call(outline[(i + 1) % outline.size()]), Color("333333"), 1)
	var path := "user://growth_%d.png" % seed_value
	image.save_png(path)
	print("SHOT %s" % ProjectSettings.globalize_path(path))
	quit(0)


func _fill(image: Image, polygon: PackedVector2Array, color: Color) -> void:
	var box := Rect2(polygon[0], Vector2.ZERO)
	for p in polygon:
		box = box.expand(p)
	for y in range(maxi(0, floori(box.position.y)), mini(SIZE, ceili(box.end.y))):
		for x in range(maxi(0, floori(box.position.x)), mini(SIZE, ceili(box.end.x))):
			if Geometry2D.is_point_in_polygon(Vector2(x + 0.5, y + 0.5), polygon):
				image.set_pixel(x, y, color)


func _line(image: Image, a: Vector2, b: Vector2, color: Color, width: int) -> void:
	var steps: int = ceili(a.distance_to(b)) + 1
	for i in range(steps + 1):
		var p: Vector2 = a.lerp(b, float(i) / float(steps))
		for dy in range(width):
			for dx in range(width):
				var x: int = roundi(p.x) + dx
				var y: int = roundi(p.y) + dy
				if x >= 0 and y >= 0 and x < SIZE and y < SIZE:
					image.set_pixel(x, y, color)
