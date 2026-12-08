extends RefCounted
## Terrain helpers shared by the world terrain (scripts/world/world_terrain.gd):
## noise, lake shapes, a priority queue for flooding and river smoothing.

const TerrainData = preload("res://scripts/simulation/terrain_data.gd")
const RIVER_CATCHMENT_CELLS = 32.0


static func _noise(seed_value: int, frequency: float, octaves: int) -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = frequency
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = octaves
	return noise


static func _lake_polygon(center: Vector2, axes: Vector2, rotation: float, seed_value: int) -> PackedVector2Array:
	var bend_noise := _noise(seed_value, 0.00020, 2)
	var bank_noise := _noise(seed_value + 37, 0.00065, 3)
	var forward: Vector2 = Vector2.from_angle(rotation)
	var across: Vector2 = forward.orthogonal()
	var steps: int = maxi(28, ceili(axes.x * 4.0))
	var left := PackedVector2Array()
	var right := PackedVector2Array()
	for index in range(steps + 1):
		var t: float = float(index) / float(steps) * 2.0 - 1.0
		var middle: Vector2 = center + forward * axes.x * t
		var bend: float = bend_noise.get_noise_2d(middle.x * 1000.0, middle.y * 1000.0) * axes.y * 0.48
		middle += across * bend
		var half_width: float = axes.y * sqrt(maxf(0.0, 1.0 - t * t))
		var left_sample: Vector2 = middle + across * half_width
		var right_sample: Vector2 = middle - across * half_width
		var left_width: float = clampf(0.94 + bank_noise.get_noise_2d(left_sample.x * 1000.0, left_sample.y * 1000.0) * 0.48, 0.62, 1.3)
		var right_width: float = clampf(0.94 + bank_noise.get_noise_2d(right_sample.x * 1000.0 + 431.0, right_sample.y * 1000.0 - 257.0) * 0.48, 0.62, 1.3)
		left.append(middle + across * half_width * left_width)
		right.append(middle - across * half_width * right_width)
	var shore := left
	for index in range(steps - 1, 0, -1):
		shore.append(right[index])
	return shore


static func _lake_bounds_radius(center: Vector2, shore: PackedVector2Array) -> Vector2:
	var radius := Vector2.ZERO
	for point in shore:
		radius.x = maxf(radius.x, absf(point.x - center.x))
		radius.y = maxf(radius.y, absf(point.y - center.y))
	return radius


static func _priority_push(heap: Array[int], heights: PackedFloat32Array, id: int) -> void:
	heap.append(id)
	var child: int = heap.size() - 1
	while child > 0:
		var parent: int = (child - 1) / 2
		var other: int = heap[parent]
		if heights[other] < heights[id] or (heights[other] == heights[id] and other <= id):
			break
		heap[child] = other
		child = parent
	heap[child] = id


static func _priority_pop(heap: Array[int], heights: PackedFloat32Array) -> int:
	var result: int = heap[0]
	var last: int = heap.pop_back()
	if heap.is_empty():
		return result
	var parent := 0
	while parent * 2 + 1 < heap.size():
		var child: int = parent * 2 + 1
		if child + 1 < heap.size():
			var left: int = heap[child]
			var right: int = heap[child + 1]
			if heights[right] < heights[left] or (heights[right] == heights[left] and right < left):
				child += 1
		var other: int = heap[child]
		if heights[last] < heights[other] or (heights[last] == heights[other] and last <= other):
			break
		heap[parent] = other
		parent = child
	heap[parent] = last
	return result


# Flood inward from coast and lake outlets using each cell's original height.
# This keeps river directions in the valleys while breaching local DEM sinks.
static func _lake_at(terrain, point: Vector2) -> Dictionary:
	for lake in terrain._near_lakes(point):
		var offset: Vector2 = point - lake["center"]
		var radius: Vector2 = lake["radius"] * 1.25
		if absf(offset.x) <= radius.x and absf(offset.y) <= radius.y and Geometry2D.is_point_in_polygon(point, lake["polygon"]):
			return lake
	return {}


static func _first_lake_crossing(terrain, first: Vector2, last: Vector2) -> Dictionary:
	var nearest := INF
	var result: Dictionary = {}
	var candidates: Array[Dictionary] = terrain._near_lakes((first + last) * 0.5)
	for lake in terrain._near_lakes(last):
		if not candidates.has(lake):
			candidates.append(lake)
	for lake in candidates:
		var polygon: PackedVector2Array = lake["polygon"]
		for edge in range(polygon.size()):
			var crossing = Geometry2D.segment_intersects_segment(first, last, polygon[edge], polygon[(edge + 1) % polygon.size()])
			if crossing == null:
				continue
			var distance: float = first.distance_squared_to(crossing)
			if distance < nearest:
				nearest = distance
				result = {"lake": lake, "point": crossing}
	return result


static func _river_width(catchment_cells: float) -> float:
	return clampf(0.018 + sqrt(maxf(0.0, catchment_cells)) * 0.0065, 0.035, 0.32)


static func _smooth_river(line: PackedVector2Array, levels: PackedFloat32Array, widths: PackedFloat32Array, outlet: String) -> Dictionary:
	var curve := PackedVector2Array([line[0]])
	var curve_levels := PackedFloat32Array([levels[0]])
	var curve_widths := PackedFloat32Array([widths[0]])
	for index in range(line.size() - 1):
		var before: Vector2 = line[maxi(0, index - 1)]
		var start: Vector2 = line[index]
		var end: Vector2 = line[index + 1]
		var after: Vector2 = line[mini(line.size() - 1, index + 2)]
		for subdivision in range(1, 5):
			var fraction: float = float(subdivision) * 0.25
			var position: Vector2 = start.lerp(end, fraction)
			if subdivision < 4 and not (outlet == "lake" and index == line.size() - 2):
				var t2: float = fraction * fraction
				var t3: float = t2 * fraction
				var tangent_a: Vector2 = (end - before) * 0.5
				var tangent_b: Vector2 = (after - start) * 0.5
				var curved: Vector2 = start * (2.0 * t3 - 3.0 * t2 + 1.0) + tangent_a * (t3 - 2.0 * t2 + fraction) + end * (-2.0 * t3 + 3.0 * t2) + tangent_b * (t3 - t2)
				var offset: Vector2 = curved - position
				position += offset.limit_length(minf(0.55, start.distance_to(end) * 0.28))
			curve.append(position)
			curve_levels.append(lerpf(levels[index], levels[index + 1], fraction))
			curve_widths.append(lerpf(widths[index], widths[index + 1], fraction))
	return {"points": curve, "levels": curve_levels, "widths_km": curve_widths}
