extends RefCounted

# Street families belong to the city, not to a candidate neighborhood.  The
# coordinates below remain stable when candidates are refreshed or approved in
# a different order. An arterial can establish a separate grid family on
# undeveloped land, but individual city-grid junctions must never drift.
static func guide(region, city_id: int, _point: Vector2) -> Dictionary:
	if city_id < 0 or city_id >= region.cities.size():
		return {}
	var city: Dictionary = region.cities[city_id]
	var base: Dictionary = city.get("street_plan", {})
	if base.is_empty():
		var pattern := RandomNumberGenerator.new()
		pattern.seed = hash("%d:block-pattern:starter-city:%d" % [region.generation_seed, city_id])
		var long_spacing: float = [0.16, 0.18, 0.20, 0.22][pattern.randi_range(0, 3)]
		var short_spacing: float = [0.08, 0.09, 0.10][pattern.randi_range(0, 2)]
		var long_along: bool = pattern.randf() < 0.8
		base = {
			"axis": city.get("street_axis", Vector2.RIGHT),
			"origin": city["center_km"],
			"column_spacing": long_spacing if long_along else short_spacing,
			"row_spacing": short_spacing if long_along else long_spacing,
		}
	var result: Dictionary = base.duplicate(true)
	var axis: Vector2 = result["axis"]
	if axis.length_squared() < 0.5:
		axis = Vector2.RIGHT
	# A district boundary cannot start a new lattice. Arterials affect the
	# direction field used to trace unbuilt streets, not this city's addresses.
	result["axis"] = axis.normalized()
	result["plan_key"] = "city:%d" % city_id
	return result


static func address(point: Vector2, plan: Dictionary) -> Vector2i:
	var axis: Vector2 = plan.get("axis", Vector2.RIGHT).normalized()
	var offset: Vector2 = point - plan.get("origin", Vector2.ZERO)
	return Vector2i(roundi(offset.dot(axis) / maxf(0.01, float(plan.get("column_spacing", 0.18)))), roundi(offset.dot(axis.orthogonal()) / maxf(0.01, float(plan.get("row_spacing", 0.09)))))


static func base_junction(plan: Dictionary, cell: Vector2i) -> Vector2:
	var axis: Vector2 = plan.get("axis", Vector2.RIGHT).normalized()
	return plan.get("origin", Vector2.ZERO) + axis * (float(cell.x) * float(plan.get("column_spacing", 0.18))) + axis.orthogonal() * (float(cell.y) * float(plan.get("row_spacing", 0.09)))


## The plan's street lines clipped to a polygon: a rough picture of the blocks
## the land would get (the real layout bends to terrain and its frontage).
static func grid_lines(plan: Dictionary, polygon: PackedVector2Array) -> Array[PackedVector2Array]:
	var lines: Array[PackedVector2Array] = []
	if polygon.size() < 3 or plan.is_empty():
		return lines
	var axis: Vector2 = Vector2(plan.get("axis", Vector2.RIGHT)).normalized()
	var across: Vector2 = axis.orthogonal()
	var origin: Vector2 = plan.get("origin", polygon[0])
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in polygon:
		var local := Vector2((point - origin).dot(axis), (point - origin).dot(across))
		low = low.min(local)
		high = high.max(local)
	for family in [[axis, across, float(plan.get("column_spacing", 0.18)), low.x, high.x, low.y, high.y], [across, axis, float(plan.get("row_spacing", 0.09)), low.y, high.y, low.x, high.x]]:
		var step: float = maxf(0.04, family[2])
		for index in range(ceili(family[3] / step), floori(family[4] / step) + 1):
			var base: Vector2 = origin + family[0] * (index * step)
			var line := PackedVector2Array([base + family[1] * (family[5] - 0.1), base + family[1] * (family[6] + 0.1)])
			for piece in Geometry2D.intersect_polyline_with_polygon(line, polygon):
				lines.append(piece)
	return lines
