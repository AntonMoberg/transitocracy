extends RefCounted

const JurisdictionData = preload("res://scripts/simulation/jurisdiction_data.gd")
const TerrainGenerator = preload("res://scripts/simulation/terrain_generator.gd")
const CELL_SIZE_KM = 1.6
const TRIANGLE_ROW_HEIGHT = 0.8660254


## Put a town's first district on the triangular cell at its centre (or the
## nearest usable cell inside the town).
static func place_city_seed(region, city: Dictionary) -> void:
		var area = region.jurisdictions[city["jurisdiction_id"]]
		var center: Vector2 = city.center_km
		city["center_km"] = center
		for neighborhood_id in city["neighborhood_ids"]:
			var neighborhood = region.neighborhoods[neighborhood_id]
			var district = region.jurisdictions[neighborhood.jurisdiction_id]
			var grid: Vector2i = cell_grid_at_point(region.generation_seed, center)
			var seed_polygon: PackedVector2Array = cell_polygon(region, city["id"], grid)
			if polygon_area(seed_polygon) < 0.4 or not area.contains_point(cell_site(region.generation_seed, grid)):
				for radius in range(1, 12):
					for offset_y in range(-radius, radius + 1):
						for offset_x in range(-radius, radius + 1):
							if maxi(absi(offset_x), absi(offset_y)) != radius:
								continue
							var trial_grid := grid + Vector2i(offset_x, offset_y)
							var trial_center: Vector2 = cell_site(region.generation_seed, trial_grid)
							if not area.contains_point(trial_center):
								continue
							var trial_polygon: PackedVector2Array = cell_polygon(region, city["id"], trial_grid)
							if polygon_area(trial_polygon) >= 0.4:
								seed_polygon = trial_polygon
								grid = trial_grid
								break
						if polygon_area(seed_polygon) >= 0.4:
							break
					if polygon_area(seed_polygon) >= 0.4:
						break
			district.polygon_km = seed_polygon
			_update_bounds(district)
			neighborhood.position_km = district.center_km
			neighborhood.cell_grid = grid
			neighborhood.land_area_ha = _area(district.polygon_km) * 100.0
			neighborhood.developable_area_ha = minf(neighborhood.developable_area_ha, neighborhood.land_area_ha)
			if region.terrain != null:
				neighborhood.developable_area_ha *= region.terrain.buildable_fraction(seed_polygon)


static func initialize_development(region) -> void:
	for neighborhood in region.neighborhoods:
		initialize_neighborhood_development(region, neighborhood)


## Development baselines of a generated district; districts of towns that are
## not inhabited yet start empty and dormant.
static func initialize_neighborhood_development(region, neighborhood) -> void:
	neighborhood.development_jobs_by_skill = neighborhood.jobs_by_skill.duplicate()
	neighborhood.development_retail_share = neighborhood.shopping_attraction / maxf(1.0, float(neighborhood.jobs))
	neighborhood.people_per_household = float(neighborhood.population) / maxf(1.0, float(neighborhood.households))
	neighborhood.baseline_monthly_rent = neighborhood.monthly_rent
	var local_id: int = region.cities[neighborhood.city_id]["neighborhood_ids"].find(neighborhood.id)
	# A town being founded (TownFounding) builds districts until its land is
	# used, however many that takes.
	var city: Dictionary = region.cities[neighborhood.city_id]
	neighborhood.initially_developed = region.starting_city_ids.has(neighborhood.city_id) and (city.get("founding", false) or local_id < int(city.get("initial_neighborhood_count", 4)))
	neighborhood.development_approved = neighborhood.initially_developed
	neighborhood.development_state = "Established" if neighborhood.initially_developed else "Dormant"
	if not neighborhood.initially_developed:
		neighborhood.households = 0
		neighborhood.population = 0
		neighborhood.jobs = 0
		neighborhood.jobs_by_skill = {"Entry": 0, "Skilled": 0, "Professional": 0}
		neighborhood.shopping_attraction = 0.0
		neighborhood.monthly_rent = 0


static func _rectangle(bounds: Rect2) -> PackedVector2Array:
	return PackedVector2Array([bounds.position, Vector2(bounds.end.x, bounds.position.y), bounds.end, Vector2(bounds.position.x, bounds.end.y)])


static func cell_polygon(region, city_id: int, grid: Vector2i) -> PackedVector2Array:
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	var cell: PackedVector2Array = _cell_outline(region.generation_seed, grid)
	var parts: Array[PackedVector2Array] = Geometry2D.intersect_polygons(city.polygon_km, cell)
	var cell_center: Vector2 = cell_site(region.generation_seed, grid)
	var best := PackedVector2Array()
	var largest := 0.0
	for part in parts:
		if JurisdictionData.polygon_contains_point(cell_center, part):
			return part
		var area: float = _area(part)
		if area > largest:
			best = part
			largest = area
	return best


static func _cell_outline(seed_value: int, grid: Vector2i) -> PackedVector2Array:
	var site: Vector2 = cell_site(seed_value, grid)
	var reach: float = CELL_SIZE_KM * 2.0
	var polygon := _rectangle(Rect2(site - Vector2.ONE * reach, Vector2.ONE * reach * 2.0))
	for offset_y in range(-2, 3):
		for offset_x in range(-2, 3):
			if offset_x == 0 and offset_y == 0:
				continue
			var neighbor: Vector2 = cell_site(seed_value, grid + Vector2i(offset_x, offset_y))
			polygon = _clip_cell_to_bisector(polygon, site, neighbor)
			if polygon.is_empty():
				return polygon
	return polygon


static func cell_site(seed_value: int, grid: Vector2i) -> Vector2:
	var base := Vector2(float(grid.x) + float(grid.y) * 0.5, float(grid.y) * TRIANGLE_ROW_HEIGHT) * CELL_SIZE_KM
	var jitter := Vector2(_cell_random(seed_value, grid.x, grid.y, 0) - 0.5, _cell_random(seed_value, grid.x, grid.y, 1) - 0.5) * CELL_SIZE_KM * 0.75
	return base + jitter


static func cell_grid_at_point(seed_value: int, point: Vector2) -> Vector2i:
	var row: float = point.y / (CELL_SIZE_KM * TRIANGLE_ROW_HEIGHT)
	var column: float = point.x / CELL_SIZE_KM - row * 0.5
	var approximate := Vector2i(roundi(column), roundi(row))
	var best: Vector2i = approximate
	var best_distance := INF
	for offset_y in range(-1, 2):
		for offset_x in range(-1, 2):
			var grid := approximate + Vector2i(offset_x, offset_y)
			var distance: float = point.distance_squared_to(cell_site(seed_value, grid))
			if distance < best_distance:
				best_distance = distance
				best = grid
	return best


static func cell_axial_coordinates(point: Vector2) -> Vector2:
	var row: float = point.y / (CELL_SIZE_KM * TRIANGLE_ROW_HEIGHT)
	return Vector2(point.x / CELL_SIZE_KM - row * 0.5, row)


static func _clip_cell_to_bisector(polygon: PackedVector2Array, site: Vector2, neighbor: Vector2) -> PackedVector2Array:
	if polygon.is_empty():
		return polygon
	var midpoint: Vector2 = (site + neighbor) * 0.5
	var normal: Vector2 = neighbor - site
	var clipped := PackedVector2Array()
	var previous: Vector2 = polygon[-1]
	var previous_distance: float = (previous - midpoint).dot(normal)
	for current in polygon:
		var current_distance: float = (current - midpoint).dot(normal)
		var previous_inside: bool = previous_distance <= 0.0
		var current_inside: bool = current_distance <= 0.0
		if previous_inside != current_inside:
			clipped.append(previous.lerp(current, previous_distance / (previous_distance - current_distance)))
		if current_inside:
			clipped.append(current)
		previous = current
		previous_distance = current_distance
	return clipped


static func _cell_random(seed_value: int, x: int, y: int, salt: int) -> float:
	var value: int = posmod(seed_value * 1000003 + x * 73856093 + y * 19349663 + salt * 83492791, 2147483647)
	value = (((value >> 16) ^ value) * 0x45d9f3b) & 0x7fffffff
	value = (((value >> 16) ^ value) * 0x45d9f3b) & 0x7fffffff
	value = (value >> 16) ^ value
	return float(value) / 2147483647.0


static func polygon_area(polygon: PackedVector2Array) -> float:
	return _area(polygon) if polygon.size() >= 3 else 0.0


static func update_bounds(area) -> void:
	_update_bounds(area)


static func _bounds(polygon: PackedVector2Array) -> Rect2:
	var bounds := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		bounds = bounds.expand(point)
	return bounds


static func _update_bounds(area) -> void:
	area.bounds_km = _bounds(area.polygon_km)
	var origin: Vector2 = area.polygon_km[0]
	var center := Vector2.ZERO
	var signed_area := 0.0
	for vertex in range(area.polygon_km.size()):
		var first: Vector2 = area.polygon_km[vertex] - origin
		var second: Vector2 = area.polygon_km[(vertex + 1) % area.polygon_km.size()] - origin
		var weight: float = first.cross(second)
		center += (first + second) * weight
		signed_area += weight
	center = origin + center / (3.0 * signed_area)
	var safe_center: bool = JurisdictionData.polygon_contains_point(center, area.polygon_km)
	if safe_center:
		for vertex in range(area.polygon_km.size()):
			var nearest: Vector2 = Geometry2D.get_closest_point_to_segment(center, area.polygon_km[vertex], area.polygon_km[(vertex + 1) % area.polygon_km.size()])
			if center.distance_to(nearest) < JurisdictionData.BOUNDARY_TOLERANCE_KM * 4.0:
				safe_center = false
				break
	if not safe_center:
		var triangles: PackedInt32Array = Geometry2D.triangulate_polygon(area.polygon_km)
		var largest_area := -1.0
		for triangle_index in range(0, triangles.size(), 3):
			var first: Vector2 = area.polygon_km[triangles[triangle_index]]
			var second: Vector2 = area.polygon_km[triangles[triangle_index + 1]]
			var third: Vector2 = area.polygon_km[triangles[triangle_index + 2]]
			var triangle_area: float = absf((second - first).cross(third - first))
			if triangle_area > largest_area:
				largest_area = triangle_area
				center = (first + second + third) / 3.0
	area.center_km = center


static func segment_on_land(polygon: PackedVector2Array, first: Vector2, second: Vector2, query=null) -> bool:
	if query!=null: return query.segment_on_land(first,second)
	var direction: Vector2 = second - first
	if direction.length_squared() < 0.000001:
		return JurisdictionData.polygon_contains_point(first, polygon)
	var crossings: Array[float] = [0.0, 1.0]
	for vertex in range(polygon.size()):
		var intersection = Geometry2D.segment_intersects_segment(first, second, polygon[vertex], polygon[(vertex + 1) % polygon.size()])
		if intersection != null:
			crossings.append(clampf((intersection - first).dot(direction) / direction.length_squared(), 0.0, 1.0))
	crossings.sort()
	for interval in range(1, crossings.size()):
		if crossings[interval] - crossings[interval - 1] < 0.000001:
			continue
		var midpoint: Vector2 = first + direction * (crossings[interval] + crossings[interval - 1]) * 0.5
		if not JurisdictionData.polygon_contains_point(midpoint, polygon):
			return false
	return true


static func land_route(polygon: PackedVector2Array, first: Vector2, second: Vector2) -> PackedVector2Array:
	if segment_on_land(polygon, first, second):
		return PackedVector2Array([first, second])
	var points := PackedVector2Array([first, second])
	points.append_array(polygon)
	var distances := PackedFloat64Array()
	distances.resize(points.size())
	distances.fill(INF)
	distances[0] = 0.0
	var previous := PackedInt32Array()
	previous.resize(points.size())
	previous.fill(-1)
	var visited := PackedByteArray()
	visited.resize(points.size())
	for step in range(points.size()):
		var nearest := -1
		var best_distance := INF
		for point_id in range(points.size()):
			if visited[point_id] == 0 and distances[point_id] < best_distance:
				nearest = point_id
				best_distance = distances[point_id]
		if nearest < 0 or nearest == 1:
			break
		visited[nearest] = 1
		for point_id in range(points.size()):
			if visited[point_id] != 0:
				continue
			var distance: float = best_distance + points[nearest].distance_to(points[point_id])
			if distance < distances[point_id] and segment_on_land(polygon, points[nearest], points[point_id]):
				distances[point_id] = distance
				previous[point_id] = nearest
	assert(previous[1] >= 0, "Starting roads need a route around the coast.")
	var route := PackedVector2Array([second])
	var cursor := 1
	while cursor != 0:
		cursor = previous[cursor]
		route.append(points[cursor])
	route.reverse()
	return route


static func _area(polygon: PackedVector2Array) -> float:
	var result := 0.0
	var origin: Vector2 = polygon[0]
	for vertex in range(polygon.size()):
		var first: Vector2 = polygon[vertex]
		var second: Vector2 = polygon[(vertex + 1) % polygon.size()]
		var first_x: float = float(first.x) - float(origin.x)
		var first_y: float = float(first.y) - float(origin.y)
		var second_x: float = float(second.x) - float(origin.x)
		var second_y: float = float(second.y) - float(origin.y)
		result += first_x * second_y - first_y * second_x
	return absf(result) * 0.5


