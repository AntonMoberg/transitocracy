extends SceneTree
## Fused and joined placed districts. On open land framed by arterials
## beside the start town: a second shape added against a first (snapped as
## the tool snaps it, against the first) makes one placement whose layout
## has both shapes' grids, joined along their seam (one connected street
## graph, no street twice); it builds as one district. A shape built with
## "joins" onto it becomes part of that district (same name, fused_with).
## A triangle with streets along its long side keeps them running to its
## legs: its wedges there are green, no street is closed for them. In the
## corner of two arterials, such a triangle has a street from its tip square
## to its long side, as many cross streets either side; a square added
## against its long side by the end on the road ends exactly on it, and
## a triangle in R's road turns beside it snaps a leg flush on its edge.
const TestWorld = preload("res://tests/test_world.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Infill = preload("res://tests/infill_growth_smoke.gd")

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var region = TestWorld.build(1729).region
	region.dev_mode = true
	var city: int = region.start_city_id
	var frame: Rect2 = Infill.frame_open_land(region, city, 0, 1.2)
	var errors := PackedStringArray()
	# First shape in the frame's bottom-left corner, against two arterials.
	var first: Dictionary = Templates.snap(region, city, "rect:3x2:3x3", Vector2(frame.position.x + 0.2, frame.end.y - 0.15), 0)
	if not Templates.check(region, city, first).is_empty() or Templates.buildable(region, city, first).is_empty():
		errors.append("The first shape cannot be built: %s" % Templates.plan_for(region, city, first).get("reason", Templates.check(region, city, first)))
	var others: Array = [Templates.part_district(first)]
	var box: Rect2 = Rect2(Templates.outline(first)[0], Vector2.ZERO)
	for point in Templates.outline(first): box = box.expand(point)
	# The second, a triangle with streets along its long side, beside it.
	var second: Dictionary = Templates.snap(region, city, "tri:3x2:4x4", Vector2(box.end.x + 0.2, box.end.y - 0.15), 4, others)
	if not Templates.touches(Templates.outline(second), [Templates.outline(first)]):
		errors.append("The added shape did not snap against the first")
	if not Templates.check(region, city, second, others).is_empty():
		errors.append("The added shape is refused: %s" % Templates.check(region, city, second, others))
	var overlapping: Dictionary = Templates.snap(region, city, "rect:3x2:3x3", box.get_center(), 0, others)
	if Templates.check(region, city, overlapping, others).is_empty() and Templates.outline(overlapping) == Templates.outline(first):
		errors.append("A shape on top of the first was not refused or moved off it")
	var fused: Dictionary = Templates.fuse([first, second])
	var generated: Dictionary = Templates.plan_for(region, city, fused)
	if generated.has("reason"):
		errors.append("The fused district cannot be built: %s" % generated.reason)
	else:
		var layout = generated.layout
		var in_second := 0
		for block in layout.blocks:
			var middle: Vector2 = Vector2.ZERO
			for point in block.polygon: middle += point / float(block.polygon.size())
			if Geometry2D.is_point_in_polygon(middle, Templates.outline(second)): in_second += 1
		if in_second == 0 or in_second == layout.blocks.size():
			errors.append("The fused layout does not have both shapes' blocks (%d of %d in the second)" % [in_second, layout.blocks.size()])
		var pairs: Dictionary = {}
		var reach: Dictionary = {}
		var adjacency: Dictionary = {}
		for index in range(layout.edges.size()):
			if layout.closed_edges.has(index): continue
			var a: int = int(layout.edges[index].x)
			var b: int = int(layout.edges[index].y)
			var pair := "%d|%d" % [mini(a, b), maxi(a, b)]
			if pairs.has(pair): errors.append("A street is laid twice (%s)" % pair)
			pairs[pair] = true
			adjacency.get_or_add(a, []).append(b)
			adjacency.get_or_add(b, []).append(a)
		var start: int = adjacency.keys()[0]
		var queue: Array = [start]
		reach[start] = true
		while not queue.is_empty():
			for next in adjacency[queue.pop_back()]:
				if not reach.has(next):
					reach[next] = true
					queue.append(next)
		if reach.size() != adjacency.size():
			errors.append("The shapes' street grids are not joined: %d of %d junctions reached" % [reach.size(), adjacency.size()])
	# Diagonal triangle: no street closed for its wedges.
	var wedge_layout = Templates.layout_for(region, city, second).layout
	if not wedge_layout.closed_edges.is_empty():
		errors.append("%d streets of the long-side triangle were closed" % wedge_layout.closed_edges.size())
	if not wedge_layout.blocks.any(func(block) -> bool: return block.park):
		errors.append("The long-side triangle's wedges are not green")
	_corner_case(region, city, frame, errors)
	# Built, then a third shape joined to it.
	var built: Dictionary = Templates.apply(region, city, fused)
	if not built.get("ok", false):
		errors.append("Building the fused district failed: %s" % built.get("reason", ""))
	else:
		var root = region.neighborhoods[-1]
		var third: Dictionary = Templates.snap(region, city, "rect:3x2:3x2", Vector2(box.get_center().x, box.position.y - 0.1), 0)
		if not Templates.neighbours(region, Templates.outline(third)).has(root.id):
			errors.append("The third shape does not border the built district")
		third["joins"] = root.id
		var joined: Dictionary = Templates.apply(region, city, third)
		if not joined.get("ok", false):
			errors.append("Building the joined shape failed: %s" % joined.get("reason", ""))
		elif region.neighborhoods[-1].fused_with != root.id or region.neighborhoods[-1].name != root.name:
			errors.append("The joined shape is not part of %s" % root.name)
	if errors.is_empty():
		print("Fused districts: PASS")
		quit(0)
	else:
		for error in errors: push_error(error)
		quit(1)


## A long-side triangle in the frame's bottom-left corner (its tip where two
## arterials meet), and a square added against its long side at each end.
func _corner_case(region, city: int, frame: Rect2, errors: PackedStringArray) -> void:
	var tip: Vector2 = Vector2(frame.position.x, frame.end.y)
	var triangle: Dictionary = {}
	for quarter in range(4, 8):
		var turned: Dictionary = Templates.snap(region, city, "tri:2x2:4x4", tip + Vector2(0.1, -0.1), quarter)
		if Templates.check(region, city, turned).is_empty() and Array(Templates.outline(turned)).any(func(point: Vector2) -> bool: return point.distance_to(tip) < 0.002):
			triangle = turned
			break
	if triangle.is_empty() or not Templates.check(region, city, triangle).is_empty():
		errors.append("No long-side triangle fits the corner of two arterials: %s" % (Templates.check(region, city, triangle) if not triangle.is_empty() else "none"))
		return
	var chart: Dictionary = Templates._chart(triangle)
	var corners: PackedVector2Array = Templates.outline(triangle)
	var ends: Array = Array(corners).filter(func(point: Vector2) -> bool: return point.distance_to(tip) > 0.002)
	var foot: float = (tip - chart.origin).dot(chart.axis)
	if absf(foot - roundf(foot / chart.column_spacing) * chart.column_spacing) > 0.001:
		errors.append("No cross street runs into the triangle's tip")
	var sides := [0, 0]
	for line in Templates.preview_streets(triangle):
		var direction: Vector2 = (line[-1] - line[0]).normalized()
		if absf(direction.dot(chart.axis)) > 0.01:
			continue
		var at: float = (line[0] - tip).dot(chart.axis)
		if absf(at) > 0.001:
			sides[0 if at < 0.0 else 1] += 1
	if sides[0] != sides[1]:
		errors.append("The cross streets either side of the tip's are %d and %d" % sides)
	var others: Array = [Templates.part_district(triangle)]
	var hypotenuse: Vector2 = (ends[1] - ends[0]).normalized()
	var outward: Vector2 = hypotenuse.orthogonal()
	if outward.dot(ends[0] - tip) < 0.0:
		outward = -outward
	for end in ends:
		var inward: Vector2 = (ends[0] + ends[1]) * 0.5 - end
		var cursor: Vector2 = end + inward.normalized() * 0.06 + outward * 0.06
		var square: Dictionary = Templates.snap(region, city, "rect:2x2:2x2", cursor, 0, others)
		var reason: String = Templates.check(region, city, square, others)
		var outline: PackedVector2Array = Templates.outline(square)
		if not reason.is_empty() or not Templates.touches(outline, [corners]):
			errors.append("A square added by the triangle's end at %s cannot be placed: %s" % [end, reason])
			continue
		for point in outline:
			if point.y > frame.end.y + 0.001 or point.x < frame.position.x - 0.001:
				errors.append("A square added by the triangle's end reaches across the road (%s)" % point)
				break
		# Its legs of whole diagonal blocks put the square's corner exactly
		# on the road, not past it to be cut back.
		if not Array(outline).any(func(point: Vector2) -> bool: return point.distance_to(end) < 0.002):
			errors.append("A square added by the triangle's end at %s does not end on the road there" % end)
			continue
		# A triangle with its long side on the road beside the square, a
		# leg flush on the square's edge (R's road turns). Up the left road
		# the test land's spur arterial leaves no room: the bottom road only.
		if absf(end.y - frame.end.y) > 0.002:
			continue
		var with_square: Array = others + [Templates.part_district(square)]
		var on_road_side: Vector2 = Vector2(0, 1)
		var road: Vector2 = on_road_side.orthogonal()
		var away: Vector2 = road if road.dot(end - tip) > 0.0 else -road
		var filler: Dictionary = {}
		for turn in [8, 9]:
			var turned: Dictionary = Templates.snap(region, city, "tri:2x2:2x2", end + away * 0.12 - on_road_side * 0.05, turn, with_square)
			if Templates.check(region, city, turned, with_square).is_empty() and Templates.touches(Templates.outline(turned), [outline]):
				filler = turned
				break
		if filler.is_empty():
			errors.append("No road-turn triangle snaps flush against the square by %s" % end)

