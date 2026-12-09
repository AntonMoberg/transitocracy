extends SceneTree
## While an arterial or collector is being drawn, the land it would enclose
## lights up with a rough street pattern, before anything is built.

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const RoadNetworkGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const RoadDrawTool = preload("res://scripts/simulation/road_draw_tool.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")
const RoadProject = preload("res://scripts/simulation/road_project_data.gd")
const Areas = preload("res://scripts/simulation/development_areas.gd")
const Infill = preload("res://scripts/simulation/infill_director.gd")


func _initialize() -> void:
	var region = RegionGenerator.generate_region(1729)
	RoadNetworkGenerator.generate(region)
	var city_id: int = region.start_city_id
	var town: Rect2 = InfillSmoke._built_bounds(region, city_id)
	var frame := Rect2()
	for side in range(4):
		var candidate: Rect2 = InfillSmoke._side_frame(town, side, 1.6)
		if InfillSmoke._dry(region, candidate):
			frame = candidate
			break
	if not frame.has_area():
		_fail("No dry land beside the town for the test frame.")
		return
	var corners := [frame.position, Vector2(frame.end.x, frame.position.y), frame.end, Vector2(frame.position.x, frame.end.y)]
	var tool = RoadDrawTool.new()
	tool.road_class = "Arterial"
	tool.active = true
	tool.start = corners[0]
	tool.pending.append({"points": PackedVector2Array([corners[0], corners[1]])})
	var revision: int = region.road_geometry_revision
	var links: int = region.road_links.size()
	tool.refresh_enclosed(region)
	if not tool.enclosed.is_empty():
		_fail("One road through open land already counts as enclosed land.")
		return
	for index in range(1, 4):
		tool.pending.append({"points": PackedVector2Array([corners[index], corners[(index + 1) % 4]])})
	# While drawing, the map ticks the tool: it waits for the cursor to settle.
	tool._want_enclosed(region)
	if tool.tick(region) or not tool.enclosed.is_empty():
		_fail("The preview was recomputed before the drawing settled.")
		return
	var started := Time.get_ticks_usec()
	tool.refresh_enclosed(region)
	var ms: float = (Time.get_ticks_usec() - started) / 1000.0
	if region.road_geometry_revision != revision or region.road_links.size() != links:
		_fail("The preview changed the road network.")
		return
	var lit: Dictionary = {}
	for area in tool.enclosed:
		if frame.grow(0.1).has_point(_middle(area.polygon)) and (lit.is_empty() or area.area_km2 > lit.area_km2):
			lit = area # the frame's land, not a strip beside the town
	if lit.is_empty():
		_fail("A closed loop of arterials lights up no land (%d areas)." % tool.enclosed.size())
		return
	var expected: float = frame.get_area()
	if lit.area_km2 < expected * 0.6 or lit.area_km2 > expected * 1.3: # it runs on to the town's edge
		_fail("The lit land is %.2f km² inside a %.2f km² frame." % [lit.area_km2, expected])
		return
	if lit.lines.size() < 8:
		_fail("The lit land shows only %d street lines." % lit.lines.size())
		return
	for line in lit.lines:
		for point in line:
			if not frame.grow(0.25).has_point(point):
				_fail("A previewed street leaves the enclosed land.")
				return
	tool.road_class = "Highway"
	tool.refresh_enclosed(region)
	if not tool.enclosed.is_empty():
		_fail("Highways do not frame land for districts.")
		return
	print("A drawn loop lights up %.2f km² with %d street lines (%.0f ms)." % [lit.area_km2, lit.lines.size(), ms])
	# Placed: the loop is under construction and its land stays marked.
	for index in range(4):
		var project = RoadProject.new()
		project.id = 900 + index
		project.kind = RoadProject.NEW_LINK
		project.road_class = "Arterial"
		project.points = PackedVector2Array([corners[index], corners[(index + 1) % 4]])
		project.open_day_key = region.current_day_key + 5
		region.road_projects.append(project)
	var plots: Array = Areas.pending_road_plots(region)
	var marked := false
	for plot in plots:
		marked = marked or frame.grow(0.1).has_point(_middle(plot.polygon)) and int(plot.open_day_key) == region.current_day_key + 5
	if not marked:
		_fail("Land enclosed by roads under construction is not marked: %s" % [plots])
		return
	# Opened: the plot gives way to growth suggestions (no countdown since G1:
	# streets grow as soon as the town has demand).
	region.road_projects.clear()
	InfillSmoke._draw_loop(region, frame)
	load("res://scripts/simulation/development_planner.gd").refresh_candidates(region)
	if not Areas.pending_road_plots(region).is_empty():
		_fail("Plots of opened roads are still marked as waiting for them.")
		return
	var suggested := 0
	for candidate in region.development_candidates:
		if candidate.has("area_piece") and frame.grow(0.1).has_point(candidate["center_km"]) and not Infill.describe(region, candidate).is_empty():
			suggested += 1
	if suggested == 0:
		_fail("The opened loop offers no growth suggestion.")
		return
	print("Under construction the land is marked; once open, %d suggestion(s) appear." % suggested)
	quit(0)


func _middle(polygon: PackedVector2Array) -> Vector2:
	var sum := Vector2.ZERO
	for point in polygon:
		sum += point
	return sum / float(polygon.size())


func _fail(message: String) -> void:
	push_error(message)
	quit(1)
