extends SceneTree
## Triangle districts: dropped across a diagonal arterial, a triangle is its
## box cut at the road (like the blocks along Market Street), while other
## shapes are refused there. Frames open land beside the start town with
## arterials, runs one corner to corner, places a triangle over it beside
## the middle (snapped as the tool snaps it), opens and builds it, and checks
## that the grid kept the town's direction, that the district lies on the
## cursor's side only, that no block or building stands on the arterial's
## land and that streets meet it. Away from roads a triangle is a plain
## right triangle; a road along a leg does not cut it; R's turns 4..7 run
## its streets along its long side, its legs whole diagonal blocks; its two road turns lay its long side on
## the road. With --corner, builds and draws the diagonal triangle instead. Draws user://arterial_triangle.png (blocks, open streets
## black, arterials blue, buildings red). -- seed=N template=ID
const TestWorld = preload("res://tests/test_world.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Streets = preload("res://scripts/simulation/street_network.gd")
const Inventory = preload("res://scripts/simulation/building_inventory.gd")
const Infill = preload("res://tests/infill_growth_smoke.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
const Debug = preload("res://tools/growth_debug_image.gd")

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var seed_value := 1729
	var template_id := "tri:3x2:5x6"
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value = int(argument.substr(5))
		elif argument.begins_with("template="): template_id = argument.substr(9)
	var region = TestWorld.build(seed_value).region
	region.dev_mode = true
	var city: int = region.start_city_id
	var frame: Rect2 = Infill.frame_open_land(region, city, 0, 1.2)
	var ends: Array[int] = []
	for corner in [frame.position, frame.end]:
		for node in region.road_nodes:
			if node.position_km.distance_to(corner) < 0.001:
				ends.append(node.id)
				break
	var diagonal := PackedVector2Array([frame.position, frame.end])
	RoadPlanner._append_link(region, ends[0], ends[1], "Arterial", 1, diagonal, region.road_owner_for_points(diagonal, "Arterial"))
	for link in region.road_links:
		if link.road_class == "Arterial" and frame.grow(0.01).encloses(Rect2(link.points[0], Vector2.ZERO).expand(link.points[-1])):
			RoadLand.reserve_link(region, link)
	region.road_geometry_revision += 1
	var cursor: Vector2 = frame.get_center() + Vector2(-0.2, -0.12)
	var errors := PackedStringArray()
	var square: Dictionary = Templates.snap(region, city, "rect:3x2:5x6", frame.get_center(), 0)
	if Templates.check(region, city, square).is_empty():
		errors.append("A rectangle across the arterial was not refused")
	var plain: Dictionary = Templates.snap(region, city, template_id, region.cities[city].center_km + Vector2(30.0, 30.0), 0)
	if plain.has("cut") or Templates.outline(plain).size() != 3:
		errors.append("Away from roads a triangle is not a plain triangle")
	# A road along its legs does not cut its box (that left a rectangle).
	var along_road: Dictionary = Templates.snap(region, city, template_id, Vector2(frame.get_center().x + 0.2, frame.position.y + 0.1), 0)
	if along_road.has("cut") or Templates.outline(along_road).size() != 3:
		errors.append("A triangle over a road along its leg was cut to %d corners" % Templates.outline(along_road).size())
	# R's last two turns lay its long side on the road (the bottom arterial).
	for quarter in [8, 9]:
		var on_road: Dictionary = Templates.snap(region, city, "tri:3x2:4x4", Vector2(frame.position.x + 0.45, frame.end.y - 0.1), quarter)
		var corners: PackedVector2Array = Templates.outline(on_road)
		var on_line := 0
		var above := 0
		for corner in corners:
			if absf(corner.y - frame.end.y) < 0.001: on_line += 1
			elif corner.y < frame.end.y: above += 1
		if on_line != 2 or above != 1:
			errors.append("Turn %d did not lay the triangle's long side on the road (%s)" % [quarter, corners])
		elif not Templates.check(region, city, on_road).is_empty() or Templates.buildable(region, city, on_road).is_empty():
			errors.append("A triangle along the road cannot be built: %s" % Templates.plan_for(region, city, on_road).get("reason", Templates.check(region, city, on_road)))
	# Turns 4..7: the same outline, streets along the long side (into the
	# corner of two arterials: the frame's bottom-left).
	var corner_cursor: Vector2 = Vector2(frame.position.x + 0.3, frame.end.y - 0.25)
	for quarter in range(4):
		var plain_turn: Dictionary = Templates.snap(region, city, "tri:3x2:4x4", corner_cursor, quarter)
		var diagonal_turn: Dictionary = Templates.snap(region, city, "tri:3x2:4x4", corner_cursor, quarter + 4)
		# Its legs are whole diagonal blocks (Templates.diagonal_legs), the
		# right angle the same way round as turn `quarter`'s.
		var corners: PackedVector2Array = Templates.outline(diagonal_turn)
		var legs: Vector2 = Vector2(corners[0].distance_to(corners[1]), corners[0].distance_to(corners[2]))
		var block: float = 0.12 * sqrt(2.0)
		var turned_same: bool = (corners[1] - corners[0]).normalized().dot((Templates.outline(plain_turn)[1] - Templates.outline(plain_turn)[0]).normalized()) > 0.999
		if not diagonal_turn.get("diagonal", false) or not turned_same or absf(legs.x - legs.y) > 0.0005 or absf(legs.x / block - roundf(legs.x / block)) > 0.001:
			errors.append("Turn %d is not turn %d with streets along the long side and legs of whole diagonal blocks (%s)" % [quarter + 4, quarter, legs])
		if Templates.preview_streets(diagonal_turn).is_empty():
			errors.append("Turn %d previews no streets" % (quarter + 4))
	var diagonal_built: Dictionary = {}
	for quarter in range(4, 8):
		var trial: Dictionary = Templates.snap(region, city, "tri:3x2:4x4", corner_cursor, quarter)
		if Templates.check(region, city, trial).is_empty() and not Templates.buildable(region, city, trial).is_empty():
			diagonal_built = trial
			break
	if diagonal_built.is_empty():
		errors.append("No triangle with streets along its long side can be built in the corner")
	else:
		var corners: PackedVector2Array = Templates.outline(diagonal_built)
		var long_side := Vector2.ZERO
		for index in range(3):
			var edge: Vector2 = corners[(index + 1) % 3] - corners[index]
			if edge.length() > long_side.length(): long_side = edge
		var grid_axis: Vector2 = Templates.buildable(region, city, diagonal_built).layout.grid_axis.normalized()
		if absf(grid_axis.cross(long_side.normalized())) > 0.001 and absf(grid_axis.dot(long_side.normalized())) > 0.001:
			errors.append("The diagonal triangle's streets do not run along its long side")
		if OS.get_cmdline_user_args().has("--corner"):
			cursor = corner_cursor
			template_id = "tri:3x2:4x4"
	var placement: Dictionary = Templates.snap(region, city, template_id, cursor, 0) if diagonal_built.is_empty() or not OS.get_cmdline_user_args().has("--corner") else diagonal_built
	print("snapped to %s, axis %s, check '%s'" % [placement.snapped, placement.axis, Templates.check(region, city, placement)])
	var outcome: Dictionary = Templates.apply(region, city, placement)
	if not outcome.get("ok", false):
		print("NOT PLACED: %s" % outcome)
		quit(1)
		return
	var n = region.neighborhoods[-1]
	n.initially_developed = true
	for phase in range(1, n.street_layout.phase_count() + 1):
		Streets.open_phase(region, n, phase)
		n.development_plan.completed_phase = phase
	Inventory.rebuild(region, n, true)
	var masks: Array[PackedVector2Array] = RoadLand.masks_for_bounds(region, n.street_layout.bounds)
	var on_road := 0
	var live := 0
	for block in n.street_layout.blocks:
		if block.get("demolished", false): continue
		live += 1
		if RoadLand.polygon_intersects_masks(block.polygon, masks, 0.000002): on_road += 1
	var buildings_on_road := 0
	for building in n.buildings:
		for footprint in building.footprints:
			if RoadLand.polygon_intersects_masks(footprint, masks, 0.000001):
				buildings_on_road += 1
				break
	print("blocks %d live, %d on the arterial; streets %d (closed %d); arterial junctions %d; buildings %d, %d on the arterial" % [live, on_road, n.street_layout.edges.size(), n.street_layout.closed_edges.size(), n.street_layout.arterial_nodes.size(), n.buildings.size(), buildings_on_road])
	var view: Rect2 = n.street_layout.bounds.grow(0.08)
	view = Rect2(view.get_center() - Vector2.ONE * maxf(view.size.x, view.size.y) * 0.5, Vector2.ONE * maxf(view.size.x, view.size.y))
	var image := Image.create(Debug.SIZE, Debug.SIZE, false, Image.FORMAT_RGB8)
	image.fill(Color("dfeedd"))
	for block in n.street_layout.blocks:
		if not block.get("demolished", false):
			Debug._fill(image, view, block.polygon, Color("e8d9b5") if not block.park else Color("9fd39a"))
	for building in n.buildings:
		for footprint in building.footprints:
			Debug._fill(image, view, footprint, Color("c0392b"))
	var layout = n.street_layout
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id): continue
		var path: PackedVector2Array = layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(layout.edges[edge_id].x)], layout.nodes[int(layout.edges[edge_id].y)]]))
		for index in range(1, path.size()):
			Debug._line(image, view, path[index - 1], path[index], Color.BLACK)
	for link in region.road_links:
		if link.road_class != "Arterial": continue
		for index in range(1, link.points.size()):
			for offset in [-1, 0, 1]:
				Debug._line(image, view, link.points[index - 1] + Vector2(offset, offset) * view.size.x / Debug.SIZE, link.points[index] + Vector2(offset, offset) * view.size.x / Debug.SIZE, Color("1f5f99"))
	image.save_png("user://arterial_triangle.png")
	if not placement.has("cut") and not placement.get("diagonal", false):
		errors.append("The triangle was not cut at the arterial")
	var road: Vector2 = (frame.end - frame.position).normalized()
	var side: float = signf(road.cross(cursor - frame.position))
	var far_side := 0
	for block in layout.blocks:
		if block.get("demolished", false): continue
		var middle := Vector2.ZERO
		for point in block.polygon: middle += point
		middle /= block.polygon.size()
		if signf(road.cross(middle - frame.position)) != side: far_side += 1
	if far_side > 0:
		errors.append("%d blocks lie across the arterial from the cursor" % far_side)
	var town_axis: Vector2 = region.cities[city].get("street_axis", Vector2.RIGHT).normalized()
	if absf(placement.axis.cross(town_axis)) > 0.001 and absf(placement.axis.dot(town_axis)) > 0.001:
		errors.append("The district turned to the arterial crossing it")
	if on_road > 0 or buildings_on_road > 0:
		errors.append("%d blocks and %d buildings stand on the arterial" % [on_road, buildings_on_road])
	if layout.arterial_nodes.size() < 2:
		errors.append("Only %d streets meet the arterial" % layout.arterial_nodes.size())
	if errors.is_empty():
		print("Triangle districts: PASS")
	else:
		push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)
