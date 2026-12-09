extends SceneTree
## Counts stair steps (short axis-aligned edges from the cell raster) in the
## outlines of development areas and founding districts. Arguments: -- seed=N

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Areas = preload("res://scripts/simulation/development_areas.gd")
const InfillTest = preload("res://tests/infill_growth_smoke.gd")


func _initialize() -> void:
	call_deferred("_run")


static func stairs(polygon: PackedVector2Array) -> int:
	var count := 0
	for index in range(polygon.size()):
		var edge: Vector2 = polygon[(index + 1) % polygon.size()] - polygon[index]
		if edge.length() < 0.075 and (absf(edge.x) < 0.002 or absf(edge.y) < 0.002):
			count += 1
			if OS.get_cmdline_user_args().has("verbose"):
				print("  step %s -> %s (prev %s, next %s)" % [polygon[index], polygon[(index + 1) % polygon.size()], polygon[index - 1], polygon[(index + 2) % polygon.size()]])
	return count


func _run() -> void:
	var seed_value := 8752568
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
	var region = Setup.build(seed_value, 0.1).region
	var city: int = region.start_city_id
	for side in range(4):
		InfillTest.frame_open_land(region, city, side, 1.6)
	var total := 0
	var areas := 0
	for area in Areas.compute(region, city):
		if area.qualifies:
			areas += 1
			total += stairs(area.polygon)
	var districts := 0
	var district_stairs := 0
	for n in region.neighborhoods:
		if n.street_layout != null:
			districts += 1
			district_stairs += stairs(n.street_layout.polygon)
	print("STAIRS areas %d: %d steps; districts %d: %d steps" % [areas, total, districts, district_stairs])
	quit(0)
